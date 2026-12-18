extends RefCounted
# The underworld, once per second: laundering through legal shops, heat from basements and
# contraband trucks, and the police case it drives (rumours -> check -> search -> raid).
# Pure logic on WorldState, no scene tree.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")

const REVENUE_SMOOTH_SEC: float = 30.0


static func update(state: WorldStateScript) -> void:
	_revenue(state)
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
			d.heat[b.owner] = minf(100.0, d.heat[b.owner] + over * data.bal_f("heat_launder_over_per_dollar") * d.police)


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
			d.heat[b.owner] = minf(100.0, d.heat[b.owner] + per_min / 60.0 * d.police * phase_f)
	var truck_sec: float = data.bal_f("heat_truck_per_min") / 60.0
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.cargo <= 0 or not data.is_illegal(t.good):
			continue
		var di: int = state.map.district_at(t.tile)
		if di >= 0: # a truck that smells of booze, seen by whoever is on the street
			var d2: WorldStateScript.DistrictState = state.districts[di]
			d2.heat[t.owner] = minf(100.0, d2.heat[t.owner] + truck_sec * d2.police * phase_f)
	var decay: float = data.bal_f("heat_decay_per_min") / 60.0
	var ratio: float = data.bal_f("heat_decay_ratio_per_min") / 60.0
	for d3 in state.districts:
		for p in range(d3.heat.size()):
			d3.heat[p] = clampf(d3.heat[p] - decay - ratio * d3.heat[p], 0.0, 100.0)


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
					if heat >= data.bal_f("case_warrant_heat"): # too hot to wait for the paperwork
						var hot: int = pick_target(state, d, p)
						if hot >= 0 and (state.building(hot) as WorldStateScript.BuildingState).basement_id >= 0:
							_set_case(state, d, p, WorldStateScript.CASE_SEARCH, data.bal_i("case_search_sec"), hot)
							continue
					if checked == null or d.case_timer[p] <= 0:
						if checked != null and _working_basement(state, checked):
							_set_case(state, d, p, WorldStateScript.CASE_SEARCH, data.bal_i("case_search_sec"), checked.id)
						else:
							d.heat[p] = maxf(0.0, d.heat[p] - data.bal_f("check_clean_heat"))
							_set_case(state, d, p, WorldStateScript.CASE_RUMORS, 0, -1)
							state.push_event(p, "case_check_clean", {"district": d.name})
				WorldStateScript.CASE_SEARCH:
					d.case_timer[p] -= 1
					var searched: WorldStateScript.BuildingState = state.building(d.case_target[p])
					if searched == null or searched.basement_id < 0:
						if searched == null or d.case_timer[p] <= 0:
							d.heat[p] = maxf(0.0, d.heat[p] - data.bal_f("search_clean_heat"))
							_set_case(state, d, p, WorldStateScript.CASE_RUMORS, 0, -1)
							state.push_event(p, "case_search_clean", {"district": d.name})
					elif d.case_timer[p] <= 0:
						_raid(state, d, p, searched)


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


# The police go where it smells: a working still first, then a bar, then any of your buildings here.
static func pick_target(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int) -> int:
	var best: int = -1
	var best_score: int = -1
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != p or b.district != d.index or b.is_basement():
			continue
		var score: int = 0
		var under: WorldStateScript.BuildingState = state.building(b.basement_id)
		if under != null:
			score = 1
			if state.data.building_def(under.type_id).has("sells"):
				score = 2
			if float(state.data.building_def(under.type_id).get("heat_per_min", 0.0)) > 0.0:
				score = 3
		if score > best_score:
			best_score = score
			best = b.id
	return best


# Evidence the inspector can find: a basement that is not shut down at the moment of the visit.
static func _working_basement(state: WorldStateScript, host: WorldStateScript.BuildingState) -> bool:
	var under: WorldStateScript.BuildingState = state.building(host.basement_id)
	return under != null and not under.paused


static func _raid(state: WorldStateScript, d: WorldStateScript.DistrictState, p: int, host: WorldStateScript.BuildingState) -> void:
	var data: GameDataScript = state.data
	var player: WorldStateScript.PlayerState = state.players[p]
	var under: WorldStateScript.BuildingState = state.building(host.basement_id)
	var goods: int = 0
	var basement_type: String = ""
	if under != null:
		basement_type = under.type_id
		for g in under.stock.keys():
			goods += under.stock_of(str(g))
		state.remove_building(under.id)
	host.sealed_until = state.tick_number + data.seconds_to_ticks(data.bal_f("raid_seal_sec"))
	var seized: int = floori(float(player.dirty) * data.bal_f("raid_dirty_seize"))
	player.dirty -= seized
	var fine: int = data.bal_i("raid_fine")
	player.money -= fine
	d.heat[p] = data.bal_f("raid_heat_after")
	_set_case(state, d, p, WorldStateScript.CASE_NONE, 0, -1)
	state.push_event(p, "raid", {"district": d.name, "building": host.type_id, "basement": basement_type, "seized": seized, "fine": fine, "goods": goods, "sec": data.bal_i("raid_seal_sec")})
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
