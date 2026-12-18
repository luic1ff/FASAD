extends SceneTree
# Match settings of «Регионы» (src/sim/match_options.gd): bad values fall back to defaults, and every
# option really changes the world: number of regions, start money and wood, police, goal.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const MatchOptions = preload("res://src/sim/match_options.gd")
const Commands = preload("res://src/sim/commands.gd")
const RegionsTrade = preload("res://src/sim/regions_trade.gd")


func _initialize() -> void:
	var errors: Array[String] = []
	var plain: WorldStateScript = WorldStateScript.new()
	if not plain.initialize("regions", 1927):
		_done(["default world failed"])
		return
	var bad: Dictionary = MatchOptions.clean(plain.data.regions, {"start_money": 123, "regions": 99, "police": "x", "goal": "forever", "hack": 1})
	if bad != MatchOptions.defaults(plain.data.regions):
		errors.append("bad options not reset to defaults: %s" % bad)
	var opts: Dictionary = {"start_money": 8000, "start_wood": 150, "regions": 5, "police": 1.5, "goal": "none"}
	var s: WorldStateScript = WorldStateScript.new()
	if not s.initialize("regions", 1927, opts):
		_done(["world with options failed"])
		return
	if s.map.district_count() != 5:
		errors.append("regions: %d, want 5" % s.map.district_count())
	if s.map.width >= plain.map.width:
		errors.append("a 5-region map should be smaller: %d vs %d" % [s.map.width, plain.map.width])
	if s.map.start_tiles.size() < 4:
		errors.append("start tiles: %d" % s.map.start_tiles.size())
	if not is_equal_approx(s.districts[0].police, plain.districts[0].police * 1.5):
		errors.append("police %s, want x1.5 of %s" % [s.districts[0].police, plain.districts[0].police])
	s.activate_player(0)
	if s.players[0].money != 8000:
		errors.append("start money %d" % s.players[0].money)
	if not RegionsTrade.goal_progress(s, 0).is_empty():
		errors.append("sandbox match should have no goal")
	var home: Vector2i = s.map.town_sites[s.map.district_at(s.map.start_tiles[0])]
	var res: Dictionary = Commands.apply_command(s, {"player_id": 0, "action": "found_town", "x": home.x, "y": home.y})
	if not bool(res.get("ok", false)):
		errors.append("found_town: %s" % res)
	else:
		var hall: WorldStateScript.BuildingState = s.building(s.players[0].hq_id)
		if int(hall.stock.get("wood", 0)) != 150:
			errors.append("start wood %d" % int(hall.stock.get("wood", 0)))
	var long_w: WorldStateScript = WorldStateScript.new()
	long_w.initialize("regions", 1927, {"goal": "long", "regions": 4})
	long_w.activate_player(0)
	var g: Dictionary = RegionsTrade.goal_progress(long_w, 0)
	if int(g.get("need_level", 0)) != 3 or int(g.get("need_money", 0)) != 30000:
		errors.append("long goal: %s" % g)
	print("MATCH OPTIONS: 5 regions %dx%d (default %dx%d)" % [s.map.width, s.map.height, plain.map.width, plain.map.height])
	_done(errors)


func _done(errors: Array) -> void:
	if errors.is_empty():
		print("SUCCESS: match options test passed.")
		quit(0)
	else:
		for e in errors:
			printerr("FAIL: ", e)
		quit(1)
