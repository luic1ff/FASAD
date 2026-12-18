extends SceneTree
# Stage 1 economy: a canned food chain near the HQ must deliver by truck, sell, and pay back.
# Pass --verbose (after --) to print a per-minute report useful for balancing.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")

const SIM_MINUTES: int = 15


func _fail(msg: String) -> void:
	printerr("FAIL: ", msg)
	quit(1)


func _build(state: WorldStateScript, type_id: String, x: int, y: int) -> bool:
	var res: Dictionary = Commands.apply_command(state, {"player_id": 0, "action": "build", "building_id": type_id, "x": x, "y": y})
	if not bool(res.get("ok", false)):
		_fail("build %s at (%d,%d): %s" % [type_id, x, y, res])
		return false
	return true


func _initialize() -> void:
	var verbose: bool = OS.get_cmdline_user_args().has("--verbose")
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize() or not state.activate_player(0):
		_fail("init failed")
		return
	var tr: int = state.data.tick_rate

	var home: Vector2i = state.map.start_tiles[0]
	var shop_site: Dictionary = state.find_site("grocery", home)
	var shop_tile: Vector2i = Vector2i(int(shop_site["x"]), int(shop_site["y"]))
	var road_tile: Vector2i = state.building(state.players[0].hq_id).access
	var water_tile: Vector2i = Vector2i(0, 0)

	# Rules: farms only on farmland; roads, water and taken lots are rejected.
	if bool(Commands.apply_command(state, {"player_id": 0, "action": "build", "building_id": "farm", "x": shop_tile.x, "y": shop_tile.y}).get("ok", false)):
		_fail("farm accepted in a residential district")
		return
	for bad in [road_tile, water_tile]:
		if bool(Commands.apply_command(state, {"player_id": 0, "action": "build", "building_id": "grocery", "x": (bad as Vector2i).x, "y": (bad as Vector2i).y}).get("ok", false)):
			_fail("building accepted on road/water at %s" % bad)
			return
	if bool(Commands.apply_command(state, {"player_id": 1, "action": "build", "building_id": "grocery", "x": shop_tile.x, "y": shop_tile.y}).get("ok", false)):
		_fail("inactive player was allowed to build")
		return

	# A lone grocery must explain why it is idle: no canned food and nobody to supply it.
	if not _build(state, "grocery", shop_tile.x, shop_tile.y):
		return
	for _i in range(tr * 2):
		TickEngine.tick(state)
	var lone: WorldStateScript.BuildingState = state.building_at(shop_tile)
	if lone.status != "no_input" or lone.status_good != "canned" or lone.logistics_issue != "no_source":
		_fail("lone grocery status: %s/%s issue %s" % [lone.status, lone.status_good, lone.logistics_issue])
		return

	# Full chain: 2 farms -> cannery -> 2 groceries (one already built), plus a third truck.
	# Every building is placed at the free site nearest home, the way a player would.
	for type_id in ["farm", "farm", "cannery", "grocery"]:
		var site: Dictionary = state.find_site(str(type_id), home)
		if site.is_empty() or not _build(state, str(type_id), int(site["x"]), int(site["y"])):
			_fail("no site for %s" % type_id)
			return
	# A 2x2 farm must block all four of its tiles.
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.type_id == "farm" and (state.building_at(b.tile + Vector2i(1, 1)) != b or b.size != Vector2i(2, 2)):
			_fail("farm footprint not registered on all tiles")
			return
	if not bool(Commands.apply_command(state, {"player_id": 0, "action": "buy_truck"}).get("ok", false)):
		_fail("buy_truck rejected")
		return

	var money_after_build: int = state.players[0].money
	var money_at_5: int = 0
	for minute in range(1, SIM_MINUTES + 1):
		for _i in range(60 * tr):
			TickEngine.tick(state)
			if not _invariants_ok(state):
				return
		if minute == 5:
			money_at_5 = state.players[0].money
		if verbose:
			_report(state, minute)

	var sold: int = 0
	for b_var in state.buildings.values():
		sold += (b_var as WorldStateScript.BuildingState).sold_total
	var p0: WorldStateScript.PlayerState = state.players[0]
	print("money: after build %d, at 5 min %d, at %d min %d; canned sold %d" % [money_after_build, money_at_5, SIM_MINUTES, p0.money, sold])
	if sold < 200:
		_fail("canned chain sold only %d units in %d minutes" % [sold, SIM_MINUTES])
		return
	if p0.money <= money_at_5:
		_fail("chain is not profitable: %d -> %d" % [money_at_5, p0.money])
		return
	print("SUCCESS: economy test passed.")
	quit(0)


func _invariants_ok(state: WorldStateScript) -> bool:
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		var cap: int = state.data.storage_of(b.type_id)
		for good in b.stock.keys():
			if b.stock_of(good) < 0 or b.stock_of(good) > cap:
				_fail("stock out of range: %s %s=%d" % [b.type_id, good, b.stock_of(good)])
				return false
			if b.available(good) < 0:
				_fail("over-reserved: %s %s" % [b.type_id, good])
				return false
		for good in b.reserved_in.keys():
			if int(b.reserved_in[good]) < 0:
				_fail("negative reserved_in")
				return false
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if not state.map.is_road(t.tile):
			_fail("truck off road at %s" % t.tile)
			return false
	return true


func _report(state: WorldStateScript, minute: int) -> void:
	var p: WorldStateScript.PlayerState = state.players[0]
	var line: String = "min %2d money %6d | +%4d sales -%4d upkeep" % [minute, p.money, roundi(state.stat_last_minute(0, "sales")), roundi(state.stat_last_minute(0, "upkeep"))]
	var busy: int = 0
	for t_var in state.trucks.values():
		if not (t_var as WorldStateScript.TruckState).is_idle():
			busy += 1
	line += " | trucks busy %d/%d" % [busy, state.trucks_of(0)]
	var d: WorldStateScript.DistrictState = state.districts[0]
	line += " | Норт-Сайд pop %d canned sat %.2f" % [roundi(d.pop), d.satisfaction("canned")]
	print(line)
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		print("    %-8s %-12s %-10s %s sold=%d" % [b.type_id, b.status + ":" + b.status_good, b.logistics_issue, str(b.stock), b.sold_total])
