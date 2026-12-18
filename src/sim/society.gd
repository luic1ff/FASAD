extends RefCounted
# People of the city, once per second: who works where (and for what wage), and who holds sway in each district.
# Pure logic on WorldState, no scene tree.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")


static func update(state: WorldStateScript) -> void:
	_hire(state)
	_pay_wages(state)
	_influence(state)


# Every district offers workers_per_1000_pop hands per 1000 residents. Buildings hire from the
# nearest districts in commute range; older buildings keep their people first (stable, deterministic).
static func _hire(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var per_1000: float = data.bal_f("workers_per_1000_pop")
	for d in state.districts:
		d.labor = floori(d.pop * per_1000 / 1000.0)
		d.employed = 0
		d.jobs.fill(0)
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		var need: int = data.workers_of(b.type_id)
		b.staff = 0
		b.wage_per_min = 0.0
		if b.paused or need <= 0 or state.is_sealed(b):
			continue
		for di in b.labor_sources:
			var d: WorldStateScript.DistrictState = state.districts[di]
			var take: int = mini(need - b.staff, d.labor - d.employed)
			if take <= 0:
				continue
			d.employed += take
			d.jobs[b.owner] += take
			b.staff += take
			b.wage_per_min += float(take) * d.wage
			if b.staff >= need:
				break


static func _pay_wages(state: WorldStateScript) -> void:
	var per_player: Array[float] = []
	per_player.resize(state.players.size())
	per_player.fill(0.0)
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		per_player[b.owner] += b.wage_per_min / 60.0
	for p in state.players:
		if not p.active:
			continue
		p.wage_debt += per_player[p.player_id]
		var whole: int = floori(p.wage_debt)
		if whole > 0:
			p.wage_debt -= float(whole)
			p.money -= whole
			state.add_stat(p.player_id, "wages", float(whole))


# Influence drifts towards each player's share of the district's life: the people they employ,
# the businesses they run there and what they sell to its residents. Holding control_threshold
# makes the district theirs.
static func _influence(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var w_job: float = data.bal_f("influence_job_weight")
	var w_building: float = data.bal_f("influence_building_weight")
	var w_sale: float = data.bal_f("influence_sale_weight")
	var resistance: float = data.bal_f("influence_base_resistance")
	var step: float = data.bal_f("influence_rate_per_min") / 60.0
	var threshold: float = data.bal_f("control_threshold")
	var sale_to_min: float = 60.0 / data.bal_f("satisfaction_window_sec")
	var n: int = state.players.size()
	var buildings_in: Array = [] # district -> PackedInt32Array per player
	for _d in state.districts:
		var counts: PackedInt32Array = PackedInt32Array()
		counts.resize(n)
		buildings_in.append(counts)
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if data.building_def(b.type_id).get("buildable", true) and not b.is_basement(): # hidden cellars earn no respect
			var c: PackedInt32Array = buildings_in[b.district]
			c[b.owner] += 1
			buildings_in[b.district] = c
	for d in state.districts:
		var scores: PackedFloat32Array = PackedFloat32Array()
		scores.resize(n)
		var total: float = resistance
		for p in range(n):
			var s: float = float(d.jobs[p]) * w_job + float((buildings_in[d.index] as PackedInt32Array)[p]) * w_building + d.sales_acc[p] * sale_to_min * w_sale
			scores[p] = s
			total += s
		var leader: int = -1
		for p2 in range(n):
			var target: float = 100.0 * scores[p2] / total if state.players[p2].active else 0.0
			d.influence[p2] = move_toward(d.influence[p2], target, step)
			if d.influence[p2] >= threshold and (leader < 0 or d.influence[p2] > d.influence[leader]):
				leader = p2
		if leader != d.controller:
			if d.controller >= 0:
				state.push_event(d.controller, "district_lost", {"district": d.name})
			if leader >= 0:
				state.push_event(leader, "district_won", {"district": d.name})
			d.controller = leader
