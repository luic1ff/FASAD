extends RefCounted
# The underworld, once per second: laundering through legal shops, heat from basements and
# contraband trucks, and the police case it drives (rumours -> watch -> check -> warrant -> raid).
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


# The case, per player per district (DESIGN: police): rumours while the heat is up, then a detective
# tails one of your street buildings and writes down what he sees (evidence, rooms on file), an
# inspector checks a door once he has enough, and at warrant_evidence a judge signs a warrant. The raid
# takes only the rooms on file. Every step gives the player a way out: go quiet, burn a room, pay.
static func _cases(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	for d in state.districts:
		for p in range(state.players.size()):
			if not state.players[p].active:
				continue
			var heat: float = d.heat[p]
			match d.case_stage[p]:
				WorldStateScript.CASE_NONE:
					_cool_evidence(state, d, p)
					if heat >= data.bal_f("case_rumor_heat"):
						d.case_stage[p] = WorldStateScript.CASE_RUMORS
						state.push_event(p, "case_rumors", {"district": d.name})
				WorldStateScript.CASE_RUMORS:
					_cool_evidence(state, d, p)
					if heat < data.bal_f("case_drop_heat"):
						d.case_stage[p] = WorldStateScript.CASE_NONE
						(d.case_file[p] as Dictionary).clear()
						state.push_event(p, "case_dropped", {"district": d.name})
					elif heat >= data.bal_f("case_check_heat"):
						_start_watch(state, d, p)
				WorldStateScript.CASE_WATCH:
					d.case_timer[p] -= 1
					var watched: WorldStateScript.BuildingState = state.building(d.case_target[p])
					if watched != null:
						_watch(state, d, p, watched)
					if watched != null and d.evidence[p] >= data.bal_f("case_check_evidence"):
						_set_case(state, d, p, WorldStateScript.CASE_CHECK, data.bal_i("case_check_sec"), watched.id)
					elif watched == null or d.case_timer[p] <= 0:
						if heat < data.bal_f("case_drop_heat"):
							_set_case(state, d, p, WorldStateScript.CASE_RUMORS, 0, -1)
							state.push_event(p, "case_watch_over", {"district": d.name})
						else:
							_start_watch(state, d, p)
				WorldStateScript.CASE_CHECK:
					d.case_timer[p] -= 1
					var checked: WorldStateScript.BuildingState = state.building(d.case_target[p])
					if checked == null or d.case_timer[p] <= 0:
						var found: Array[WorldStateScript.BuildingState] = [] as Array[WorldStateScript.BuildingState]
						if checked != null:
							found = evidence(state, p, checked, data.bal_i("check_radius"), false)
						if found.is_empty():
							d.evidence[p] = maxf(0.0, d.evidence[p] - data.bal_f("check_clean_evidence"))
							d.heat[p] = maxf(0.0, d.heat[p] - data.bal_f("check_clean_heat"))
							_set_case(state, d, p, WorldStateScript.CASE_RUMORS, 0, -1)
							state.push_event(p, "case_check_clean", {"district": d.name})
						else:
							for room in found:
								(d.case_file[p] as Dictionary)[room.id] = true
							d.evidence[p] = minf(100.0, d.evidence[p] + data.bal_f("check_found_evidence"))
							if d.evidence[p] >= data.bal_f("case_warrant_evidence"):
								d.case_lawyer[p] = 0
								_set_case(state, d, p, WorldStateScript.CASE_SEARCH, data.bal_i("case_search_sec"), checked.id)
							else:
								state.push_event(p, "case_check_found", {"district": d.name, "rooms": found.size()})
								_start_watch(state, d, p)
				WorldStateScript.CASE_SEARCH:
					d.case_timer[p] -= 1
					var address: WorldStateScript.BuildingState = state.building(d.case_target[p])
					if address == null or d.case_timer[p] <= 0:
						var on_file: Array[WorldStateScript.BuildingState] = file_rooms(state, d, p)
						if on_file.is_empty() or address == null:
							d.evidence[p] *= data.bal_f("search_clean_keep")
							d.heat[p] = maxf(0.0, d.heat[p] - data.bal_f("search_clean_heat"))
							(d.case_file[p] as Dictionary).clear()
							_set_case(state, d, p, WorldStateScript.CASE_RUMORS, 0, -1)
							state.push_event(p, "case_search_clean", {"district": d.name})
						else:
							_raid(state, d, p, address, on_file)


# Evidence fades while nobody works the case.
static func _cool_evidence(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int) -> void:
	d.evidence[p] = maxf(0.0, d.evidence[p] - state.data.bal_f("evidence_decay_per_min") / 60.0)


static func _start_watch(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int) -> void:
	var target: int = pick_target(state, d, p)
	if target < 0:
		_set_case(state, d, p, WorldStateScript.CASE_RUMORS, 0, -1)
		return
	_set_case(state, d, p, WorldStateScript.CASE_WATCH, state.data.bal_i("case_watch_sec"), target)


# One second of a detective outside `watched`: every running room of yours within watch_radius and
# every truck of booze driving past go into his notebook. Fewer eyes at night; a working legal business
# at the address (the façade) makes him doubt what he sees.
static func _watch(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int, watched: WorldStateScript.BuildingState) -> void:
	var data: GameDataScript = state.data
	var radius: int = data.bal_i("watch_radius")
	var area: Rect2i = Rect2i(watched.tile, watched.size)
	var gain: float = 0.0
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != p or not b.under or b.paused or not b.running or data.is_storage(b.type_id):
			continue
		if rect_gap(area, Rect2i(b.tile, b.size)) <= radius:
			gain += data.bal_f("watch_room_per_min")
			(d.case_file[p] as Dictionary)[b.id] = true
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.owner == p and t.cargo > 0 and data.is_illegal(t.good) and rect_gap(area, Rect2i(t.tile, Vector2i.ONE)) <= radius:
			gain += data.bal_f("watch_truck_per_min")
	if gain <= 0.0:
		return
	if has_facade(watched):
		gain *= data.bal_f("facade_evidence_mult")
	d.evidence[p] = minf(100.0, d.evidence[p] + gain / 60.0 * heat_phase_factor(state) * d.police)


# A legal business that works and earns: the cover the game is named after.
static func has_facade(b: WorldStateScript.BuildingState) -> bool:
	return not b.under and not b.paused and b.revenue_rate >= 1.0


# Rooms on file that still exist (burnt ones drop out).
static func file_rooms(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int) -> Array[WorldStateScript.BuildingState]:
	var out: Array[WorldStateScript.BuildingState] = []
	var file: Dictionary = d.case_file[p]
	for id in file.keys():
		var b: WorldStateScript.BuildingState = state.building(int(id))
		if b == null or b.owner != p:
			file.erase(id)
		else:
			out.append(b)
	return out


static func _set_case(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int, stage: int, timer: int, target: int) -> void:
	d.case_stage[p] = stage
	d.case_timer[p] = timer
	d.case_target[p] = target
	var b: WorldStateScript.BuildingState = state.building(target)
	if b == null:
		return
	var params: Dictionary = {"district": d.name, "building": b.type_id, "x": b.tile.x, "y": b.tile.y, "sec": timer}
	if stage == WorldStateScript.CASE_WATCH:
		state.push_event(p, "case_watch", params)
	elif stage == WorldStateScript.CASE_CHECK:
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
# closest to your smelliest underground room in this district that is not on file yet; with no rooms
# here, any of your buildings here.
static func pick_target(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int) -> int:
	var source: WorldStateScript.BuildingState = null
	var source_heat: float = -1.0
	var file: Dictionary = d.case_file[p] if p < d.case_file.size() else {}
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != p or not b.under or b.district != d.index:
			continue
		var def: Dictionary = state.data.building_def(b.type_id)
		var smell: float = float(def.get("heat_per_min", 0.0)) + float(def.get("heat_per_sale", 0.0)) * 10.0 + 0.1
		if file.has(b.id):
			smell *= 0.25 # they already know that one: look for the next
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


# The warrant ran out: every room on file goes, the tunnels around them cave in, the address is sealed.
static func _raid(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int, address: WorldStateScript.BuildingState, found: Array[WorldStateScript.BuildingState]) -> void:
	var data: GameDataScript = state.data
	var player: WorldStateScript.PlayerState = state.players[p]
	var goods: int = 0
	var rooms: int = found.size()
	var cave: int = data.bal_i("raid_collapse_radius")
	var spots: Array[Rect2i] = []
	for room in found:
		for g in room.stock.keys():
			goods += room.stock_of(str(g))
		spots.append(Rect2i(room.tile, room.size))
		state.remove_building(room.id)
	for r in spots:
		for y in range(r.position.y - cave, r.end.y + cave):
			for x in range(r.position.x - cave, r.end.x + cave):
				if not state.under_to_building.has(Vector2i(x, y)): # rooms not on file stand; the tunnels to them fall in
					state.collapse(Vector2i(x, y))
	address.sealed_until = state.tick_number + data.seconds_to_ticks(data.bal_f("raid_seal_sec"))
	var seized: int = floori(float(player.dirty) * data.bal_f("raid_dirty_seize"))
	player.dirty -= seized
	var fine: int = data.bal_i("raid_fine")
	player.money -= fine
	d.heat[p] = data.bal_f("raid_heat_after")
	d.evidence[p] = 0.0
	(d.case_file[p] as Dictionary).clear()
	_set_case(state, d, p, WorldStateScript.CASE_NONE, 0, -1)
	state.push_event(p, "raid", {"district": d.name, "building": address.type_id, "rooms": rooms, "seized": seized, "fine": fine, "goods": goods, "sec": data.bal_i("raid_seal_sec")})
	for other in state.players:
		if other.active and other.player_id != p: # the papers print the raid, not the owner's name
			state.push_event(other.player_id, "raid_news", {"district": d.name})


# Pay the inspector (during a check) or the judge (during a warrant) with dirty money. A judge will not
# touch a case that is too loud (evidence above bribe_judge_max_evidence).
static func bribe(state: WorldStateScript, pid: int, district: int) -> Dictionary:
	if district < 0 or district >= state.districts.size():
		return {"ok": false, "reason": "нет такого района"}
	var data: GameDataScript = state.data
	var d: WorldStateScript.DistrictState = state.districts[district]
	var cost: int = 0
	var cool: float = 0.0
	var forget: float = 0.0
	match d.case_stage[pid]:
		WorldStateScript.CASE_CHECK:
			cost = data.bal_i("bribe_inspector")
			cool = data.bal_f("bribe_inspector_heat")
			forget = data.bal_f("bribe_inspector_evidence")
		WorldStateScript.CASE_SEARCH:
			if d.evidence[pid] > data.bal_f("bribe_judge_max_evidence"):
				return {"ok": false, "reason": "дело слишком громкое — судья не возьмёт"}
			cost = data.bal_i("bribe_judge")
			cool = data.bal_f("bribe_judge_heat")
			forget = data.bal_f("bribe_judge_evidence")
		_:
			return {"ok": false, "reason": "здесь некому давать взятку"}
	var p: WorldStateScript.PlayerState = state.players[pid]
	if p.dirty < cost:
		return {"ok": false, "reason": "не хватает грязных денег"}
	p.dirty -= cost
	d.heat[pid] = maxf(0.0, d.heat[pid] - cool)
	d.evidence[pid] = maxf(0.0, d.evidence[pid] - forget)
	_set_case(state, d, pid, WorldStateScript.CASE_RUMORS, 0, -1)
	state.push_event(pid, "bribed", {"district": d.name, "cost": cost})
	return {"ok": true, "cost": cost}


# A lawyer (clean money) drags the warrant out by lawyer_sec, at most lawyer_max times per warrant:
# time to burn rooms, move stock or find the cash for the judge.
static func lawyer(state: WorldStateScript, pid: int, district: int) -> Dictionary:
	if district < 0 or district >= state.districts.size():
		return {"ok": false, "reason": "нет такого района"}
	var data: GameDataScript = state.data
	var d: WorldStateScript.DistrictState = state.districts[district]
	if d.case_stage[pid] != WorldStateScript.CASE_SEARCH:
		return {"ok": false, "reason": "адвокат нужен, когда подписывают ордер"}
	if d.case_lawyer[pid] >= data.bal_i("lawyer_max"):
		return {"ok": false, "reason": "адвокат больше ничего не выиграет"}
	var cost: int = data.bal_i("lawyer_cost")
	var p: WorldStateScript.PlayerState = state.players[pid]
	if p.money < cost:
		return {"ok": false, "reason": "не хватает чистых денег"}
	p.money -= cost
	d.case_lawyer[pid] += 1
	d.case_timer[pid] += data.bal_i("lawyer_sec")
	state.push_event(pid, "lawyer", {"district": d.name, "cost": cost, "sec": data.bal_i("lawyer_sec")})
	return {"ok": true, "cost": cost}


# Hand the police a fall guy: the loudest room on file is given up with its manager, a fine is paid in
# clean money, and the case is closed. The rest of the network stays.
static func scapegoat(state: WorldStateScript, pid: int, district: int) -> Dictionary:
	if district < 0 or district >= state.districts.size():
		return {"ok": false, "reason": "нет такого района"}
	var data: GameDataScript = state.data
	var d: WorldStateScript.DistrictState = state.districts[district]
	if d.case_stage[pid] != WorldStateScript.CASE_CHECK and d.case_stage[pid] != WorldStateScript.CASE_SEARCH:
		return {"ok": false, "reason": "сдавать некого: дела ещё нет"}
	var rooms: Array[WorldStateScript.BuildingState] = file_rooms(state, d, pid)
	if rooms.is_empty():
		return {"ok": false, "reason": "у копов в папке нет ни одного вашего подвала"}
	var fine: int = data.bal_i("scapegoat_fine")
	var p: WorldStateScript.PlayerState = state.players[pid]
	if p.money < fine:
		return {"ok": false, "reason": "не хватает чистых денег на штраф"}
	var loudest: WorldStateScript.BuildingState = rooms[0]
	var loud: float = -1.0
	for r in rooms:
		var def: Dictionary = data.building_def(r.type_id)
		var smell: float = float(def.get("heat_per_min", 0.0)) + float(def.get("heat_per_sale", 0.0)) * 10.0
		if smell > loud:
			loud = smell
			loudest = r
	var room_type: String = loudest.type_id
	state.remove_building(loudest.id)
	p.money -= fine
	d.evidence[pid] *= data.bal_f("scapegoat_keep")
	d.heat[pid] = minf(d.heat[pid], data.bal_f("raid_heat_after"))
	(d.case_file[pid] as Dictionary).clear()
	_set_case(state, d, pid, WorldStateScript.CASE_RUMORS, 0, -1)
	state.push_event(pid, "scapegoat", {"district": d.name, "building": room_type, "fine": fine})
	return {"ok": true, "fine": fine}
