extends SceneTree
# Workers, wages, district influence and the day clock.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")


func _fail(msg: String) -> void:
	printerr("FAIL: " + msg)
	quit(1)


func _run(state: WorldStateScript, seconds: float) -> void:
	for _i in range(roundi(seconds * float(state.data.tick_rate))):
		TickEngine.tick(state)


func _build(state: WorldStateScript, pid: int, type_id: String) -> WorldStateScript.BuildingState:
	var site: Dictionary = state.find_site(type_id, state.map.start_tiles[pid])
	if site.is_empty():
		return null
	var res: Dictionary = Commands.apply_command(state, {"player_id": pid, "action": "build", "building_id": type_id, "x": site["x"], "y": site["y"]})
	return state.building(int(res.get("building_id", -1)))


func _initialize() -> void:
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize() or not state.activate_player(0) or not state.activate_player(1):
		_fail("init failed")
		return
	state.players[0].money = 100000

	# A grocery hires its full crew from nearby districts and pays them.
	var shop: WorldStateScript.BuildingState = _build(state, 0, "grocery")
	if shop == null:
		_fail("no grocery site")
		return
	shop.stock["canned"] = 16
	_run(state, 2.0)
	if shop.staff != state.data.workers_of("grocery") or shop.wage_per_min <= 0.0:
		_fail("grocery staff %d, wage %.1f" % [shop.staff, shop.wage_per_min])
		return
	_run(state, 60.0)
	if state.stat_last_minute(0, "wages") <= 0.0:
		_fail("no wages paid in a minute")
		return

	# Nobody left to hire: the grocery stops and says why (stock refilled so only the crew is missing).
	shop.stock["canned"] = 16
	var saved_pop: Array[float] = []
	for d in state.districts:
		saved_pop.append(d.pop)
		d.pop = 0.0
		d.base_pop = 0.0
	_run(state, 1.5)
	if shop.staff != 0 or shop.status != "no_workers":
		_fail("empty city: staff %d status %s" % [shop.staff, shop.status])
		return
	for i in range(state.districts.size()):
		state.districts[i].pop = saved_pop[i]
		state.districts[i].base_pop = saved_pop[i]

	# Shops and jobs in a district build influence; holding it makes land there cheaper.
	var home_d: int = state.map.district_at(shop.tile)
	var cost_before: int = Commands.build_cost(state, "diner", shop.tile, 0)
	for type_id in ["diner", "grocery", "warehouse", "diner"]:
		_build(state, 0, str(type_id))
	_run(state, 300.0)
	var infl: float = state.districts[home_d].influence[0]
	if infl < state.data.bal_f("control_threshold") or state.districts[home_d].controller != 0:
		_fail("home influence %.1f, controller %d" % [infl, state.districts[home_d].controller])
		return
	if Commands.build_cost(state, "diner", shop.tile, 0) >= cost_before:
		_fail("control gave no land discount")
		return
	var won: bool = false
	for e in state.players[0].events:
		won = won or str(e["kind"]) == "district_won"
	if not won:
		_fail("no district_won event")
		return

	# The rival sees only its own (zero) standing in that district.
	var rival_view: Dictionary = (Snapshot.build_snapshot(state, 1)["districts"] as Array)[home_d]
	if float(rival_view.get("my_influence", -1.0)) != 0.0 or bool(rival_view.get("mine", true)):
		_fail("rival snapshot shows player 0 influence: %s" % rival_view)
		return

	# The clock walks through every phase in one day and counts days.
	var seen: Dictionary = {}
	var day0: int = state.day_number()
	var day_ticks: int = roundi(state.data.bal_f("day_length_min") * 60.0 * float(state.data.tick_rate))
	for t in range(day_ticks + 10):
		state.tick_number += 1
		if t % 50 == 0:
			seen[state.day_phase()] = true
	if seen.size() != 4 or state.day_number() != day0 + 1:
		_fail("phases %s, day %d -> %d" % [seen.keys(), day0, state.day_number()])
		return
	if state.data.demand_factor("canned", "night") >= state.data.demand_factor("canned", "day"):
		_fail("canned food should sell less at night")
		return

	print("influence %.1f, wages %.0f/min" % [infl, state.stat_last_minute(0, "wages")])
	print("SUCCESS: people test passed.")
	quit(0)
