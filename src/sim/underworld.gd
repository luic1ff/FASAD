extends RefCounted
# The underworld, once per second: laundering through legal shops, heat from basements and
# contraband trucks, and the police case it drives (rumours -> check -> search -> raid).
# Pure logic on WorldState, no scene tree.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")

const REVENUE_SMOOTH_SEC: float = 30.0
const HEAT_SRC_WINDOW_SEC: float = 60.0 # «откуда жар» remembers about the last minute


static func update(state: WorldStateScript) -> void:
	_revenue(state)
	_tunnels(state)
	_launder(state)
	_heat(state)
	_cases(state)


# ---------------------------------------------------------------- laundering

static func _revenue(state: WorldStateScript) -> void:
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.is_basement():
			continue
		b.revenue_rate = lerpf(b.revenue_rate, b.revenue_sec * 60.0, 1.0 / REVENUE_SMOOTH_SEC)
		b.revenue_sec = 0.0


# Dollars per minute a shop can pass off as takings without raising eyebrows.
static func launder_limit(state: WorldStateScript, b: WorldStateScript.BuildingState) -> float:
	var base: float = float(state.data.building_def(b.type_id).get("launder_base_per_min", 0.0))
	if base <= 0.0 or b.is_basement():
		return 0.0
	return base * state.districts[b.district].wealth + state.data.bal_f("launder_sales_share") * b.revenue_rate


static func _launder(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var fee: float = data.bal_f("launder_fee")
	var over_factor: float = maxf(1.0, data.bal_f("launder_over_factor"))
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		b.launder_limit = launder_limit(state, b)
		b.launder_rate = 0.0
		if b.launder <= 0 or b.launder_limit <= 0.0 or b.paused or state.is_sealed(b) or b.staff <= 0:
			continue
		var p: WorldStateScript.PlayerState = state.players[b.owner]
		var rate_min: float = b.launder_limit * (over_factor if b.launder >= 2 else 1.0)
		b.launder_acc += rate_min / 60.0
		var amount: int = mini(floori(b.launder_acc), p.dirty)
		if amount <= 0:
			b.launder_acc = minf(b.launder_acc, 1.0) # nothing to wash: do not bank a burst for later
			continue
		b.launder_acc -= float(amount)
		p.dirty -= amount
		var clean: int = roundi(float(amount) * (1.0 - fee))
		p.money += clean
		state.add_stat(b.owner, "laundered", float(clean))
		b.launder_rate = float(amount) * 60.0
		if b.launder >= 2: # the part above the limit is what the books cannot explain
			var over: float = float(amount) * (1.0 - 1.0 / over_factor)
			var d: WorldStateScript.DistrictState = state.districts[b.district]
			add_heat(d, b.owner, over * data.bal_f("heat_launder_over_per_dollar") * d.police, "launder")


# ---------------------------------------------------------------- heat

static func heat_phase_factor(state: WorldStateScript) -> float:
	return float((state.data.balance.get("heat_phase", {}) as Dictionary).get(state.day_phase(), 1.0))


static func _heat(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var phase_f: float = heat_phase_factor(state)
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		var per_min: float = float(data.building_def(b.type_id).get("heat_per_min", 0.0))
		if per_min > 0.0 and b.running and not b.paused: # the smell of a working still
			var d: WorldStateScript.DistrictState = state.districts[b.district]
			add_heat(d, b.owner, per_min / 60.0 * d.police * phase_f, "still")
	var truck_sec: float = data.bal_f("heat_truck_per_min") / 60.0
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.cargo <= 0 or not data.is_illegal(t.good):
			continue
		var di: int = state.map.district_at(t.tile)
		if di >= 0: # a truck that smells of booze, seen by whoever is on the street
			var d2: WorldStateScript.DistrictState = state.districts[di]
			add_heat(d2, t.owner, truck_sec * d2.police * phase_f, "trucks")
	var decay: float = data.bal_f("heat_decay_per_min") / 60.0
	var ratio: float = data.bal_f("heat_decay_ratio_per_min") / 60.0
	var src_keep: float = exp(-1.0 / HEAT_SRC_WINDOW_SEC)
	for d3 in state.districts:
		for p in range(d3.heat.size()):
			d3.heat[p] = clampf(d3.heat[p] - decay - ratio * d3.heat[p], 0.0, 100.0)
			if p < d3.heat_src.size():
				var srcs: Dictionary = d3.heat_src[p]
				for k in srcs.keys():
					srcs[k] = float(srcs[k]) * src_keep
					if float(srcs[k]) < 0.01:
						srcs.erase(k)


# Heat for one player in one district, remembered by source ("still", "sales", "trucks", "launder", "crate")
# so the panel can say where it comes from.
static func add_heat(d: WorldStateScript.DistrictState, pid: int, amount: float, source: String) -> void:
	if pid < 0 or pid >= d.heat.size() or amount <= 0.0:
		return
	d.heat[pid] = minf(100.0, d.heat[pid] + amount)
	if pid < d.heat_src.size():
		var srcs: Dictionary = d.heat_src[pid]
		srcs[source] = float(srcs.get(source, 0.0)) + amount


# ---------------------------------------------------------------- tunnels

# Inside one tunnel network goods move without trucks: every consumer (an underground room or a
# hatch above) pulls what it needs from producers and stashes in the same network, then producers
# push surplus into stashes. Nothing on the street sees it.
static func _tunnels(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var carry: int = data.bal_i("tunnel_carry_per_sec")
	var by_net: Dictionary = {} # net -> Array[BuildingState]
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.net < 0 or state.is_sealed(b):
			continue
		if not by_net.has(b.net):
			by_net[b.net] = [] as Array[WorldStateScript.BuildingState]
		(by_net[b.net] as Array[WorldStateScript.BuildingState]).append(b)
	for net in by_net.keys():
		var members: Array[WorldStateScript.BuildingState] = by_net[net]
		if members.size() < 2:
			continue
		for dest in members:
			if dest.paused:
				continue
			for good in data.requests_of(dest.type_id):
				var want: int = mini(carry, state.free_space(dest, good))
				for src in members:
					if want <= 0:
						break
					if src.id == dest.id or not data.offers_of(src.type_id).has(good):
						continue
					if data.is_storage(src.type_id) and data.is_storage(dest.type_id):
						continue
					var moved: int = mini(want, src.available(good))
					if moved <= 0:
						continue
					src.stock[good] = src.stock_of(good) - moved
					dest.stock[good] = dest.stock_of(good) + moved
					want -= moved
		for src2 in members: # surplus into the network's stashes
			if data.is_storage(src2.type_id):
				continue
			for good2 in data.offers_of(src2.type_id):
				var spare: int = mini(carry, src2.available(good2))
				if spare < ceili(float(data.storage_of(src2.type_id)) * data.bal_f("push_fraction")):
					continue
				for dest2 in members:
					if spare <= 0:
						break
					if not data.is_storage(dest2.type_id) or not data.accepts_good(dest2.type_id, good2):
						continue
					var room: int = mini(spare, state.free_space(dest2, good2))
					if room <= 0:
						continue
					src2.stock[good2] = src2.stock_of(good2) - room
					dest2.stock[good2] = dest2.stock_of(good2) + room
					spare -= room


# ---------------------------------------------------------------- the police case

static func _cases(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	for d in state.districts:
		for p in range(state.players.size()):
			if not state.players[p].active:
				continue
			var heat: float = d.heat[p]
			match d.case_stage[p]:
				WorldStateScript.CASE_NONE:
					if heat >= data.bal_f("case_rumor_heat"):
						d.case_stage[p] = WorldStateScript.CASE_RUMORS
						state.push_event(p, "case_rumors", {"district": d.name})
				WorldStateScript.CASE_RUMORS:
					if heat < data.bal_f("case_drop_heat"):
						d.case_stage[p] = WorldStateScript.CASE_NONE
						state.push_event(p, "case_dropped", {"district": d.name})
					elif heat >= data.bal_f("case_check_heat"):
						var target: int = pick_target(state, d, p)
						if target >= 0:
							_set_case(state, d, p, WorldStateScript.CASE_CHECK, data.bal_i("case_check_sec"), target)
				WorldStateScript.CASE_CHECK:
					d.case_timer[p] -= 1
					var checked: WorldStateScript.BuildingState = state.building(d.case_target[p])
					if heat >= data.bal_f("case_warrant_heat") and checked != null: # too hot to wait for the paperwork
						if not evidence(state, p, checked, data.bal_i("search_radius"), true).is_empty():
							_set_case(state, d, p, WorldStateScript.CASE_SEARCH, data.bal_i("case_search_sec"), checked.id)
							continue
					if checked == null or d.case_timer[p] <= 0:
						if checked != null and not evidence(state, p, checked, data.bal_i("check_radius"), false).is_empty():
							_set_case(state, d, p, WorldStateScript.CASE_SEARCH, data.bal_i("case_search_sec"), checked.id)
						else:
							d.heat[p] = maxf(0.0, d.heat[p] - data.bal_f("check_clean_heat"))
							_set_case(state, d, p, WorldStateScript.CASE_RUMORS, 0, -1)
							state.push_event(p, "case_check_clean", {"district": d.name})
				WorldStateScript.CASE_SEARCH:
					d.case_timer[p] -= 1
					var searched: WorldStateScript.BuildingState = state.building(d.case_target[p])
					if searched == null or d.case_timer[p] <= 0:
						var found: Array[WorldStateScript.BuildingState] = [] as Array[WorldStateScript.BuildingState]
						if searched != null:
							found = evidence(state, p, searched, data.bal_i("search_radius"), true)
						if found.is_empty():
							d.heat[p] = maxf(0.0, d.heat[p] - data.bal_f("search_clean_heat"))
							_set_case(state, d, p, WorldStateScript.CASE_RUMORS, 0, -1)
							state.push_event(p, "case_search_clean", {"district": d.name})
						else:
							_raid(state, d, p, searched, found)


static func _set_case(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int, stage: int, timer: int, target: int) -> void:
	d.case_stage[p] = stage
	d.case_timer[p] = timer
	d.case_target[p] = target
	var b: WorldStateScript.BuildingState = state.building(target)
	if b == null:
		return
	var params: Dictionary = {"district": d.name, "building": b.type_id, "x": b.tile.x, "y": b.tile.y, "sec": timer}
	if stage == WorldStateScript.CASE_CHECK:
		state.push_event(p, "case_check", params)
	elif stage == WorldStateScript.CASE_SEARCH:
		state.push_event(p, "case_search", params)


# Tiles between two footprints (0 when they overlap).
static func rect_gap(a: Rect2i, b: Rect2i) -> int:
	var dx: int = maxi(0, maxi(a.position.x - b.end.x + 1, b.position.x - a.end.x + 1))
	var dy: int = maxi(0, maxi(a.position.y - b.end.y + 1, b.position.y - a.end.y + 1))
	return dx + dy


# Illegal rooms of `p` within `radius` tiles of the address: what an inspector (running ones only)
# or a search warrant (everything) turns up.
static func evidence(state: WorldStateScript, p: int, address: WorldStateScript.BuildingState, radius: int, include_paused: bool) -> Array[WorldStateScript.BuildingState]:
	var out: Array[WorldStateScript.BuildingState] = []
	var ar: Rect2i = Rect2i(address.tile, address.size)
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != p or not b.under:
			continue
		if not include_paused and (b.paused or state.data.is_storage(b.type_id)): # a quiet stash only turns up in a search
			continue
		if rect_gap(ar, Rect2i(b.tile, b.size)) <= radius:
			out.append(b)
	return out


# The police knock where it smells: the street building of yours (any district: they follow the trail)
# closest to your hottest underground room in this district; with no rooms here, any of your buildings here.
static func pick_target(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int) -> int:
	var source: WorldStateScript.BuildingState = null
	var source_heat: float = -1.0
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != p or not b.under or b.district != d.index:
			continue
		var def: Dictionary = state.data.building_def(b.type_id)
		var smell: float = float(def.get("heat_per_min", 0.0)) + float(def.get("heat_per_sale", 0.0)) * 10.0 + 0.1
		if smell > source_heat:
			source_heat = smell
			source = b
	var best: int = -1
	var best_score: int = 1 << 30
	for b_var2 in state.buildings.values():
		var s: WorldStateScript.BuildingState = b_var2
		if s.owner != p or s.under:
			continue
		var score: int
		if source != null:
			score = rect_gap(Rect2i(s.tile, s.size), Rect2i(source.tile, source.size))
		elif s.district == d.index:
			score = 0
		else:
			continue
		if score < best_score:
			best_score = score
			best = s.id
	return best


static func _raid(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int, address: WorldStateScript.BuildingState, found: Array[WorldStateScript.BuildingState]) -> void:
	var data: GameDataScript = state.data
	var player: WorldStateScript.PlayerState = state.players[p]
	var goods: int = 0
	var rooms: int = found.size()
	for room in found:
		for g in room.stock.keys():
			goods += room.stock_of(str(g))
		state.remove_building(room.id)
	var cave: int = data.bal_i("raid_collapse_radius")
	for y in range(address.tile.y - cave, address.tile.y + address.size.y + cave):
		for x in range(address.tile.x - cave, address.tile.x + address.size.x + cave):
			state.collapse(Vector2i(x, y))
	address.sealed_until = state.tick_number + data.seconds_to_ticks(data.bal_f("raid_seal_sec"))
	var seized: int = floori(float(player.dirty) * data.bal_f("raid_dirty_seize"))
	player.dirty -= seized
	var fine: int = data.bal_i("raid_fine")
	player.money -= fine
	d.heat[p] = data.bal_f("raid_heat_after")
	_set_case(state, d, p, WorldStateScript.CASE_NONE, 0, -1)
	state.push_event(p, "raid", {"district": d.name, "building": address.type_id, "rooms": rooms, "seized": seized, "fine": fine, "goods": goods, "sec": data.bal_i("raid_seal_sec")})
	for other in state.players:
		if other.active and other.player_id != p: # the papers print the raid, not the owner's name
			state.push_event(other.player_id, "raid_news", {"district": d.name})


# Pay the inspector (during a check) or the judge (during a search) with dirty money.
static func bribe(state: WorldStateScript, pid: int, district: int) -> Dictionary:
	if district < 0 or district >= state.districts.size():
		return {"ok": false, "reason": "нет такого района"}
	var data: GameDataScript = state.data
	var d: WorldStateScript.DistrictState = state.districts[district]
	var cost: int = 0
	var cool: float = 0.0
	match d.case_stage[pid]:
		WorldStateScript.CASE_CHECK:
			cost = data.bal_i("bribe_inspector")
			cool = data.bal_f("bribe_inspector_heat")
		WorldStateScript.CASE_SEARCH:
			cost = data.bal_i("bribe_judge")
			cool = data.bal_f("bribe_judge_heat")
		_:
			return {"ok": false, "reason": "здесь некому давать взятку"}
	var p: WorldStateScript.PlayerState = state.players[pid]
	if p.dirty < cost:
		return {"ok": false, "reason": "не хватает грязных денег"}
	p.dirty -= cost
	d.heat[pid] = maxf(0.0, d.heat[pid] - cool)
	_set_case(state, d, pid, WorldStateScript.CASE_RUMORS, 0, -1)
	state.push_event(pid, "bribed", {"district": d.name, "cost": cost})
	return {"ok": true, "cost": cost}
