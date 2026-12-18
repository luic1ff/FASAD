extends SceneTree
# Stage 2: basements, dirty money, laundering, heat and the police case (rumours -> check ->
# search -> raid), bribes, and that none of it leaks to a rival.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Underworld = preload("res://src/sim/underworld.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")


func _fail(msg: String) -> void:
	printerr("FAIL: " + msg)
	quit(1)


func _run(state: WorldStateScript, seconds: float) -> void:
	for _i in range(roundi(seconds * float(state.data.tick_rate))):
		TickEngine.tick(state)


func _cmd(state: WorldStateScript, pid: int, action: String, args: Dictionary) -> Dictionary:
	var c: Dictionary = args.duplicate()
	c["player_id"] = pid
	c["action"] = action
	return Commands.apply_command(state, c)


func _build(state: WorldStateScript, pid: int, type_id: String) -> WorldStateScript.BuildingState:
	var site: Dictionary = state.find_site(type_id, state.map.start_tiles[pid])
	if site.is_empty():
		return null
	var res: Dictionary = _cmd(state, pid, "build", {"building_id": type_id, "x": site["x"], "y": site["y"]})
	return state.building(int(res.get("building_id", -1)))


func _at(b: WorldStateScript.BuildingState) -> Dictionary:
	return {"x": b.tile.x, "y": b.tile.y}


func _has_event(state: WorldStateScript, pid: int, kind: String) -> bool:
	for e in state.players[pid].events:
		if str(e["kind"]) == kind:
			return true
	return false


# Jumps the clock to the evening, when the bars fill up.
func _set_evening(state: WorldStateScript) -> void:
	var day: int = state.day_ticks()
	var hour: float = 20.0
	var raw_ticks: int = roundi((hour - state.data.bal_f("start_hour")) / 24.0 * float(day))
	state.tick_number = (raw_ticks + day) % day


func _initialize() -> void:
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize() or not state.activate_player(0) or not state.activate_player(1):
		_fail("init failed")
		return
	state.players[0].money = 100000
	state.players[1].money = 100000

	# Contraband never sits in a legal warehouse; a stash keeps it.
	if state.data.accepts_good("warehouse", "moonshine") or not state.data.accepts_good("stash", "moonshine"):
		_fail("storage rules for moonshine")
		return

	var farm: WorldStateScript.BuildingState = _build(state, 0, "farm")
	var shop: WorldStateScript.BuildingState = _build(state, 0, "grocery")
	var rival_shop: WorldStateScript.BuildingState = _build(state, 1, "grocery")
	if farm == null or shop == null or rival_shop == null:
		_fail("could not build farm / grocery")
		return

	# Basements: only under your own building, only the right kind, one per building.
	if bool(_cmd(state, 0, "build_basement", {"basement_id": "still", "x": shop.tile.x, "y": shop.tile.y}).get("ok", false)):
		_fail("a still fitted under a grocery")
		return
	if bool(_cmd(state, 0, "build_basement", {"basement_id": "speakeasy", "x": rival_shop.tile.x, "y": rival_shop.tile.y}).get("ok", false)):
		_fail("built a basement under a rival's shop")
		return
	if bool(_cmd(state, 0, "build", {"building_id": "still", "x": farm.tile.x + 3, "y": farm.tile.y}).get("ok", false)):
		_fail("a basement was built on the street")
		return
	var money_before: int = state.players[0].money
	var r1: Dictionary = _cmd(state, 0, "build_basement", {"basement_id": "still", "x": farm.tile.x, "y": farm.tile.y})
	var r2: Dictionary = _cmd(state, 0, "build_basement", {"basement_id": "speakeasy", "x": shop.tile.x, "y": shop.tile.y})
	if not bool(r1.get("ok", false)) or not bool(r2.get("ok", false)):
		_fail("basement builds: %s %s" % [str(r1), str(r2)])
		return
	if bool(_cmd(state, 0, "build_basement", {"basement_id": "still", "x": farm.tile.x, "y": farm.tile.y}).get("ok", false)):
		_fail("two basements under one farm")
		return
	var still: WorldStateScript.BuildingState = state.building(farm.basement_id)
	var bar: WorldStateScript.BuildingState = state.building(shop.basement_id)
	if still == null or bar == null or still.host_id != farm.id or state.building_at(farm.tile) != farm:
		_fail("basement wiring")
		return
	if state.players[0].money != money_before - Commands.basement_cost(state, "still") - Commands.basement_cost(state, "speakeasy"):
		_fail("basements were not paid for")
		return

	# Fog of war: the rival sees the farm and the shop, never what is under them.
	var rsnap: Dictionary = Snapshot.build_snapshot(state, 1)
	for e in rsnap["buildings"]:
		if int(e["owner"]) == 0 and (str(e["type"]) == "still" or str(e["type"]) == "speakeasy" or e.has("basement") or e.has("layer")):
			_fail("rival sees a basement: %s" % str(e))
			return
	var mysnap: Dictionary = Snapshot.build_snapshot(state, 0)
	var seen_still: bool = false
	for e2 in mysnap["buildings"]:
		if str(e2["type"]) == "still" and str(e2.get("layer", "")) == "basement" and int(e2["host"]) == farm.id:
			seen_still = true
	if not seen_still:
		_fail("owner does not see their still")
		return

	# The still takes corn from the farm above, trucks carry the moonshine to the bar, evening drinkers pay dirty cash.
	_set_evening(state)
	_run(state, 150.0)
	if still.sold_total != 0 or bar.sold_total <= 0 or state.players[0].dirty <= 0:
		_fail("no moonshine trade: bar sold %d, dirty %d (still %s, bar %s)" % [bar.sold_total, state.players[0].dirty, still.status, bar.status])
		return
	var dirty_heat: float = state.districts[farm.district].heat[0] + state.districts[shop.district].heat[0]
	if dirty_heat <= 0.0:
		_fail("a working still and bar left no heat")
		return
	var snap0: Dictionary = Snapshot.build_snapshot(state, 0)
	var snap1: Dictionary = Snapshot.build_snapshot(state, 1)
	if not (snap0["players"][0] as Dictionary).has("dirty") or (snap1["players"][0] as Dictionary).has("dirty"):
		_fail("dirty money visibility")
		return
	if not (snap1["districts"][farm.district] as Dictionary).has("my_heat") or float(snap1["districts"][farm.district]["my_heat"]) != 0.0:
		_fail("rival heat leaks into another player's view")
		return

	# Laundering through the grocery: dirty turns clean minus the fee, within the plausible limit.
	var dirty0: int = state.players[0].dirty
	var clean0: int = state.players[0].money
	if not bool(_cmd(state, 0, "set_launder", {"x": shop.tile.x, "y": shop.tile.y, "level": 1}).get("ok", false)):
		_fail("set_launder refused")
		return
	if bool(_cmd(state, 0, "set_launder", {"x": farm.tile.x, "y": farm.tile.y, "level": 1}).get("ok", false)):
		_fail("a farm launders money")
		return
	bar.paused = true # stop new dirty money so the change is laundering alone
	still.paused = true
	_run(state, 30.0)
	var washed: float = state.stat_last_minute(0, "laundered")
	if state.players[0].dirty >= dirty0 or washed <= 0.0 or shop.launder_limit <= 0.0:
		_fail("laundering: dirty %d -> %d, washed %.0f, limit %.0f" % [dirty0, state.players[0].dirty, washed, shop.launder_limit])
		return
	var expected_max: float = shop.launder_limit * 0.5 + 2.0 # 30 s at the limit
	if float(dirty0 - state.players[0].dirty) > expected_max + 1.0:
		_fail("laundered over the limit at level 1: %d > %.0f" % [dirty0 - state.players[0].dirty, expected_max])
		return
	if state.players[0].money <= clean0 - 400: # upkeep and wages run meanwhile; laundering must show up
		_fail("no clean money from laundering")
		return
	_cmd(state, 0, "set_launder", {"x": shop.tile.x, "y": shop.tile.y, "level": 0})
	bar.paused = false
	still.paused = false

	# The case: rumours, then an inspector at the still's farm.
	var d: WorldStateScript.DistrictState = state.districts[farm.district]
	d.heat[0] = 40.0
	Underworld.update(state)
	if d.case_stage[0] != WorldStateScript.CASE_RUMORS or not _has_event(state, 0, "case_rumors"):
		_fail("no rumours at heat 40: stage %d" % d.case_stage[0])
		return
	d.heat[0] = 70.0
	Underworld.update(state)
	if d.case_stage[0] != WorldStateScript.CASE_CHECK or d.case_target[0] != farm.id:
		_fail("no check on the farm: stage %d target %d" % [d.case_stage[0], d.case_target[0]])
		return
	# Shutting the still down for the visit: the inspector finds nothing.
	still.paused = true
	for _i in range(state.data.bal_i("case_check_sec")):
		d.heat[0] = 70.0
		Underworld.update(state)
	if d.case_stage[0] != WorldStateScript.CASE_RUMORS or not _has_event(state, 0, "case_check_clean"):
		_fail("paused still was found: stage %d" % d.case_stage[0])
		return
	# A working still is found: warrant, then the judge can be bought with dirty money only.
	still.paused = false
	d.heat[0] = 70.0
	Underworld.update(state)
	for _i in range(state.data.bal_i("case_check_sec")):
		d.heat[0] = 70.0
		Underworld.update(state)
	if d.case_stage[0] != WorldStateScript.CASE_SEARCH or d.case_target[0] != farm.id or not _has_event(state, 0, "case_search"):
		_fail("working still not found: stage %d" % d.case_stage[0])
		return
	state.players[0].dirty = 10
	if bool(_cmd(state, 0, "bribe", {"district": d.index}).get("ok", false)):
		_fail("bribed the judge without the cash")
		return
	state.players[0].dirty = state.data.bal_i("bribe_judge") + 5
	if not bool(_cmd(state, 0, "bribe", {"district": d.index}).get("ok", false)) or d.case_stage[0] != WorldStateScript.CASE_RUMORS or state.players[0].dirty != 5:
		_fail("judge bribe: stage %d dirty %d" % [d.case_stage[0], state.players[0].dirty])
		return

	# The raid: the warrant runs out with the still in place.
	d.heat[0] = 90.0
	Underworld.update(state)
	Underworld.update(state)
	if d.case_stage[0] != WorldStateScript.CASE_SEARCH:
		_fail("heat 90 gave no warrant: stage %d" % d.case_stage[0])
		return
	state.players[0].dirty = 1000
	var money_raid: int = state.players[0].money
	for _i in range(state.data.bal_i("case_search_sec") + 1):
		Underworld.update(state)
	if farm.basement_id >= 0 or state.building(still.id) != null:
		_fail("raid left the still in place")
		return
	if not state.is_sealed(farm) or not _has_event(state, 0, "raid") or not _has_event(state, 1, "raid_news"):
		_fail("raid effects: sealed %s" % str(state.is_sealed(farm)))
		return
	if state.players[0].dirty != 1000 - floori(1000.0 * state.data.bal_f("raid_dirty_seize")) or state.players[0].money != money_raid - state.data.bal_i("raid_fine"):
		_fail("raid seizure: dirty %d money %d" % [state.players[0].dirty, state.players[0].money - money_raid])
		return
	if bool(_cmd(state, 0, "toggle_building", _at(farm)).get("ok", false)):
		_fail("unsealed a sealed farm")
		return
	_run(state, 1.0)
	if farm.status != "sealed":
		_fail("sealed farm status %s" % farm.status)
		return

	# Burning a bar before the police come: gone, nothing to find.
	if not bool(_cmd(state, 0, "burn_basement", _at(shop)).get("ok", false)) or shop.basement_id >= 0 or state.building(bar.id) != null:
		_fail("burn_basement")
		return
	# Demolishing a house takes its cellar along.
	_cmd(state, 0, "build_basement", {"basement_id": "speakeasy", "x": shop.tile.x, "y": shop.tile.y})
	var bar2: int = shop.basement_id
	_cmd(state, 0, "demolish", _at(shop))
	if state.building(bar2) != null:
		_fail("cellar outlived its house")
		return

	print("dirty earned, laundered %.0f/min, raid ok" % washed)
	print("SUCCESS: underworld test passed.")
	quit(0)
