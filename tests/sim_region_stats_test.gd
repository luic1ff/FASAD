extends SceneTree
# «Регионы» statistics: every building belongs to one town hall, money and goods add up to what the
# simulation really pays and stores, a sample a minute, and a report never tells about another player.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Regions = preload("res://src/sim/regions.gd")
const RegionsStats = preload("res://src/sim/regions_stats.gd")

var _state: WorldStateScript = null
var _failed: bool = false


func _check(ok: bool, msg: String) -> void:
	if not ok:
		_failed = true
		printerr("FAIL: ", msg)


func _cmd(pid: int, action: String, args: Dictionary) -> bool:
	var cmd: Dictionary = args.duplicate()
	cmd["player_id"] = pid
	cmd["action"] = action
	return bool(Commands.apply_command(_state, cmd).get("ok", false))


func _build_near(pid: int, type_id: String, near: Vector2i) -> bool:
	for r in range(2, 16):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				for rot in range(4):
					if _cmd(pid, "build", {"building_id": type_id, "x": near.x + dx, "y": near.y + dy, "rot": rot}):
						return true
	return false


func _initialize() -> void:
	_state = WorldStateScript.new()
	if not _state.initialize("regions"):
		printerr("FAIL: init")
		quit(1)
		return
	for pid in range(2):
		_state.players[pid].active = true
		_state.players[pid].money = 100000
		var site: Vector2i = _state.map.town_sites[pid * 3]
		_check(_cmd(pid, "found_town", {"x": site.x, "y": site.y}), "player %d founds a town" % pid)
		(_state.building(_state.players[pid].hq_id)).stock["wood"] = 200
	var site0: Vector2i = _state.map.town_sites[0]
	for x in range(-9, 13):
		_cmd(0, "build_road", {"x": site0.x + x, "y": site0.y + 4, "x2": site0.x + x, "y2": site0.y + 4})
	for type_id in ["house", "house", "house", "house", "market", "lumberjack", "lumber_camp"]:
		_check(_build_near(0, type_id, site0), "build " + type_id)
	for _i in range(_state.data.tick_rate * 185):
		TickEngine.tick(_state)

	var hq: int = _state.players[0].hq_id
	var rep: Dictionary = RegionsStats.report(_state, 0, -1)
	_check((rep["halls"] as Array).size() == 1 and int(rep["halls"][0]["id"]) == hq, "own town hall only")
	_check((rep["econ"] as Dictionary).keys() == [hq], "economy of the own hall only")
	var houses: int = 0
	var taxes: float = 0.0
	var upkeep: float = 0.0
	var wood: int = 0
	for b_var in _state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != 0:
			continue
		upkeep += float(_state.data.building_def(b.type_id).get("upkeep_per_min", 0.0))
		if Regions.is_house(_state, b):
			houses += 1
			taxes += b.tax_per_min
		if bool(_state.data.building_def(b.type_id).get("storage_all", false)):
			wood += b.stock_of("wood")
	var e: Dictionary = rep["econ"][hq]
	_check(int(e["tiers"][0][0]) == houses and houses == 4, "all houses counted")
	_check(is_equal_approx(float(e["tiers"][0][6]), taxes) and taxes > 0.0, "taxes add up")
	_check(absf(taxes - _state.stat_last_minute(0, "taxes")) < 4.0, "taxes match the money that came in: %.1f / %.1f" % [taxes, _state.stat_last_minute(0, "taxes")])
	var up: float = 0.0
	for row in (e["upkeep"] as Dictionary).values():
		up += float(row[1])
	_check(is_equal_approx(up, upkeep), "upkeep adds up")
	_check(absf(up + float(rep["trucks"][1]) - _state.stat_last_minute(0, "upkeep")) < 2.0, "upkeep matches the money spent")
	_check(int(e["goods"]["wood"][4]) == wood, "stock adds up")
	_check((e["makers"] as Array).size() == 2, "two workshops listed")
	var hist: Array = rep["history"]
	_check(hist.size() == 3 and int(hist[2]["m"]) == 3, "a sample a minute: %d" % hist.size())
	_check((RegionsStats.report(_state, 0, 2)["history"] as Array).size() == 1, "only the minutes the window lacks")
	var other: Dictionary = RegionsStats.report(_state, 1, -1)
	_check((other["econ"] as Dictionary).keys() == [_state.players[1].hq_id], "the rival sees only their own town")
	print("report: %d bytes" % var_to_bytes(rep).size())
	if _failed:
		quit(1)
		return
	print("SUCCESS: region statistics test passed.")
	quit(0)
