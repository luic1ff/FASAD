extends SceneTree
# «Регионы»: one stock per town (hall + warehouses), a warehouse only as a nearer place to unload, stock
# size by town hall level, a road on any side, a second region through a mini hall and a route, frames
# for building / tearing down / upgrading, refunds, and money that moves only by the net flow.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Regions = preload("res://src/sim/regions.gd")
const SaveGame = preload("res://src/sim/save_game.gd")

var _state: WorldStateScript = null
var _failed: bool = false
var _home: Vector2i = Vector2i.ZERO


func _check(ok: bool, what: String) -> void:
	if not ok:
		printerr("FAIL: ", what)
		_failed = true


func _cmd(action: String, args: Dictionary) -> Dictionary:
	var cmd: Dictionary = args.duplicate()
	cmd["player_id"] = 0
	cmd["action"] = action
	return Commands.apply_command(_state, cmd)


func _ok(action: String, args: Dictionary) -> Dictionary:
	var res: Dictionary = _cmd(action, args)
	_check(bool(res.get("ok", false)), "%s %s: %s" % [action, args, res])
	return res


func _run(seconds: int) -> void:
	for _i in range(_state.data.tick_rate * seconds):
		TickEngine.tick(_state)


func _build(type_id: String, x: int, y: int, rot: int = 0) -> WorldStateScript.BuildingState:
	return _state.building(int(_ok("build", {"building_id": type_id, "x": x, "y": y, "rot": rot}).get("building_id", -1)))


# An open, flat site: 41 x 31 tiles of plain land inside one region.
func _open_land() -> Vector2i:
	for y in range(20, _state.map.height - 20, 2):
		for x in range(25, _state.map.width - 25, 2):
			var d: int = _state.map.district_at(Vector2i(x, y))
			var ok: bool = d >= 0
			var yy: int = -12
			while ok and yy <= 12:
				for xx in range(-16, 17):
					var t: Vector2i = Vector2i(x + xx, y + yy)
					if not _state.map.is_land(t) or _state.map.is_mountain(t) or _state.map.district_at(t) != d:
						ok = false
						break
				yy += 1
			if ok:
				return Vector2i(x, y)
	return Vector2i(-1, -1)


func _count(type_id: String) -> int:
	var n: int = 0
	for b_var in _state.buildings.values():
		if (b_var as WorldStateScript.BuildingState).type_id == type_id:
			n += 1
	return n


func _roads() -> int:
	var n: int = 0
	for r in _state.map.road_owner:
		if r == 0:
			n += 1
	return n


func _initialize() -> void:
	for seed_try in [222, 7, 31, 90, 1500]:
		_state = WorldStateScript.new()
		_state.initialize("regions", seed_try)
		_home = _open_land()
		if _home.x >= 0:
			break
	_check(_home.x >= 0, "no open land on any test map")
	if _failed:
		quit(1)
		return
	_state.activate_player(0)
	_ok("found_town", {"x": _home.x, "y": _home.y})
	var p: WorldStateScript.PlayerState = _state.players[0]
	var hall: WorldStateScript.BuildingState = _state.building(p.hq_id)
	p.money = 100000
	var y: int = _home.y + 3 # the main street, below the hall
	_ok("build_road", {"x": _home.x - 14, "y": y, "x2": _home.x + 14, "y2": y})
	_ok("build_road", {"x": _home.x, "y": hall.tile.y + 2, "x2": _home.x, "y2": y})
	_stock(hall, y)
	_frames(hall, y)
	_money(p)
	_plans(p, hall)
	_second_region(p, hall)
	_save(hall)
	if _failed:
		quit(1)
		return
	print("SUCCESS: regions town test passed.")
	quit(0)


func _stock(hall: WorldStateScript.BuildingState, y: int) -> void:
	_check(_state.capacity(hall) == 50, "a level 1 town holds 50 of each good, not %d" % _state.capacity(hall))
	hall.stock["wood"] = 50
	for i in range(4): # hands for the lumberjack: the older workplace hires first
		_build("house", _home.x + 2 + i, y + 1)
	var jack: WorldStateScript.BuildingState = _build("lumberjack", _home.x + 13, y + 1)
	var wh: WorldStateScript.BuildingState = _build("warehouse", _home.x + 10, y + 1)
	if wh == null:
		return
	_check(is_same(wh.stock, hall.stock) and _state.capacity(wh) == 50, "warehouse and hall share one stock of the same size")
	_check(int(Regions.goods_in(_state, 0, hall.district).get("wood", 0)) == hall.stock_of("wood"), "shared goods are counted once")
	# A sawmill beside the warehouse unloads there, and the goods are in the hall at once.
	hall.stock["wood"] = 10
	var to_wh: int = 0
	var to_hall: int = 0
	for _i in range(_state.data.tick_rate * 200):
		TickEngine.tick(_state)
		for t_var in _state.trucks.values():
			var t: WorldStateScript.TruckState = t_var
			if t.source_id == jack.id:
				to_wh += 1 if t.dest_id == wh.id else 0
				to_hall += 1 if t.dest_id == hall.id else 0
	_check(to_wh > 0 and to_hall == 0, "logs go to the nearest place to unload (%d / %d)" % [to_wh, to_hall])
	_check(hall.stock_of("logs") > 0, "what the warehouse got is in the hall")
	# Cut the road: the warehouse is out, the stock stays with the hall; join it again.
	var logs: int = hall.stock_of("logs")
	_ok("demolish_road", {"x": _home.x + 6, "y": y})
	_check(wh.pool == -1 and wh.stock_of("logs") == 0 and hall.stock_of("logs") == logs, "a cut-off warehouse has no stock")
	_ok("build_road", {"x": _home.x + 6, "y": y, "x2": _home.x + 6, "y2": y})
	_check(wh.pool == hall.id and hall.stock_of("logs") == logs, "joined again, nothing doubled")
	# Tear it down with a truck on its way: goods stay, half the price comes back.
	hall.stock["wood"] = 10
	var money: int = _state.players[0].money
	_ok("demolish", {"x": wh.tile.x, "y": wh.tile.y})
	_check(_state.players[0].money == money + 75 and hall.stock_of("wood") == 13, "warehouse refund: $%d, wood %d" % [_state.players[0].money - money, hall.stock_of("wood")])
	_check(hall.stock_of("logs") == logs, "the stock outlives the warehouse")
	for t_var2 in _state.trucks.values():
		_check((t_var2 as WorldStateScript.TruckState).dest_id != wh.id, "a truck still heads for the demolished warehouse")


func _frames(hall: WorldStateScript.BuildingState, y: int) -> void:
	# A back street behind a double row: every house between the streets has a road.
	var by: int = y + 3
	_ok("build_road", {"x": _home.x - 14, "y": by, "x2": _home.x + 14, "y2": by})
	_ok("build_road", {"x": _home.x - 14, "y": y, "x2": _home.x - 14, "y2": by})
	hall.stock["wood"] = 50
	var before: int = _count("house")
	# Three rows asked for, two given; both rows turn to their own street.
	var res: Dictionary = _ok("build_area", {"building_id": "house", "x": _home.x - 6, "y": y + 1, "x2": _home.x - 3, "y2": y + 3, "rot": 0})
	_check(int(res.get("count", 0)) == 8 and _count("house") == before + 8, "a strip two houses wide: %s" % res)
	_check(_state.building_at(Vector2i(_home.x - 6, y + 1)).rot == 0 and _state.building_at(Vector2i(_home.x - 6, y + 2)).rot == 2, "each row faces its street")
	# The frame takes only the kind it starts on.
	var houses: int = _count("house")
	var roads: int = _roads()
	var all: Dictionary = {"x": _home.x - 14, "y": y, "x2": _home.x + 14, "y2": by + 8}
	res = _ok("demolish_area", {"x": _home.x + 14, "y": y, "x2": _home.x + 8, "y2": y + 2})
	_check(_roads() == roads - 7 and _count("house") == houses, "a frame started on a road takes roads only")
	_ok("build_road", {"x": _home.x + 8, "y": y, "x2": _home.x + 14, "y2": y})
	var none: Dictionary = all.duplicate()
	none["x"] = _home.x + 12
	none["y"] = y + 5
	_check(not bool(_cmd("demolish_area", none)["ok"]), "a frame started on empty ground does nothing")
	_check(not bool(_cmd("demolish_area", {"x": _home.x, "y": _home.y, "x2": _home.x + 9, "y2": _home.y + 9})["ok"]), "the town hall cannot be torn down")
	# Plans: drawn in a frame, built by the upgrade frame.
	var money: int = _state.players[0].money
	hall.stock["wood"] = 50
	res = _ok("build_area", {"building_id": "house", "x": _home.x + 2, "y": y + 2, "x2": _home.x + 5, "y2": y + 2, "rot": 0, "blueprint": 1})
	_check(int(res.get("count", 0)) == 4 and _state.players[0].money == money and hall.stock_of("wood") == 50, "plans cost nothing: %s" % res)
	res = _ok("upgrade_area", {"x": _home.x + 2, "y": y + 2, "x2": _home.x + 14, "y2": y - 2})
	_check(int(res.get("built", 0)) == 4 and hall.stock_of("wood") == 42 and _state.players[0].money == money - 120, "plans built by the frame: %s wood %d" % [res, hall.stock_of("wood")])
	houses = _count("house")
	_ok("demolish_area", {"x": _home.x + 2, "y": y + 2, "x2": _home.x + 5, "y2": y + 3})
	_check(_count("house") == houses - 4, "a frame started on a house takes houses")
	_check(_state.players[0].money == money - 60 and hall.stock_of("wood") == 46, "half the price back: %d, wood %d" % [_state.players[0].money - money, hall.stock_of("wood")])
	# A side road is enough: the house looks away from it.
	var side: WorldStateScript.BuildingState = _build("house", _home.x - 1, y + 1, 2)
	_check(side != null and side.access == Vector2i(_home.x - 1, y), "a road behind the house serves it")


func _money(p: WorldStateScript.PlayerState) -> void:
	_run(120)
	var flow: Dictionary = Regions.flow(_state, 0)
	_check(int(flow["taxes"]) > 0 and int(flow["trucks"]) < 0, "flow: %s" % flow)
	_ok("build", {"building_id": "bakery", "x": _home.x + 7, "y": _home.y + 4, "rot": 0})
	var after: Dictionary = Regions.flow(_state, 0)
	var bakery: int = roundi(float(_state.data.building_def("bakery")["upkeep_per_min"]))
	_check(int(after["net"]) == int(flow["net"]) - bakery, "a bakery shows in the flow at once: %d -> %d" % [flow["net"], after["net"]])
	var money: int = p.money
	var want: int = int(after["net"])
	var back_steps: int = 0
	var last: int = money
	for _s in range(60):
		_run(1)
		if (want > 0 and p.money < last) or (want < 0 and p.money > last):
			back_steps += 1
		last = p.money
	_check(absi(p.money - money - want) <= 4, "a minute brings the shown flow: %d, shown %d" % [p.money - money, want])
	_check(back_steps == 0, "money went the wrong way %d times" % back_steps)


# A quarter on paper: roads, houses, a mini hall with its own land, copied, dropped, built.
func _plans(p: WorldStateScript.PlayerState, hall: WorldStateScript.BuildingState) -> void:
	var x: int = _home.x - 12
	var y: int = _home.y - 9
	var money: int = p.money
	_ok("build_road", {"x": x, "y": y, "x2": x + 8, "y2": y, "blueprint": 1})
	_check(p.road_plans.size() == 9 and not _state.map.is_road(Vector2i(x, y)) and p.money == money, "a road on paper is free and not a road")
	_check(not bool(_cmd("build", {"building_id": "bakery", "x": x + 2, "y": y, "rot": 0, "blueprint": 1})["ok"]), "no plan on top of a planned road")
	_ok("build", {"building_id": "bakery", "x": x + 4, "y": y + 1, "rot": 0, "blueprint": 1})
	_ok("build", {"building_id": "lumberjack", "x": x + 7, "y": y + 1, "rot": 0, "blueprint": 1})
	var plans: int = 0
	for b_var in _state.buildings.values():
		plans += 1 if (b_var as WorldStateScript.BuildingState).blueprint else 0
	_check(plans == 2, "plans need no road yet")
	var res: Dictionary = _ok("copy_area", {"x": x + 3, "y": y, "x2": x + 8, "y2": y + 1, "dx": 0, "dy": 3})
	_check(int(res.get("count", 0)) == 8 and p.road_plans.size() == 15, "a quarter copied: %s, %d road tiles" % [res, p.road_plans.size()])
	res = _ok("demolish_area", {"x": x + 3, "y": y + 3, "x2": x + 8, "y2": y + 4})
	_check(int(res.get("count", 0)) == 8 and p.road_plans.size() == 9 and p.money == money, "plans dropped for nothing: %s" % res)
	# A plan far from any road waits; with its road it is built in one frame.
	hall.stock["wood"] = 50
	_check(str(_cmd("upgrade_area", {"x": x + 4, "y": y + 1, "x2": x + 4, "y2": y + 1}).get("reason", "")).find("дорога") >= 0, "a plan without a road says so")
	res = _ok("upgrade_area", {"x": x, "y": y, "x2": x + 8, "y2": y + 1})
	_check(int(res.get("laid", 0)) == 9 and int(res.get("built", 0)) == 2 and p.road_plans.is_empty(), "the frame builds roads, then buildings: %s" % res)
	_ok("demolish_area", {"x": x, "y": y, "x2": x + 8, "y2": y})
	# A mini hall on paper opens its land for more plans, not for building.
	var far: Vector2i = Vector2i(_home.x - 15, _home.y - 11)
	if bool(_cmd("build", {"building_id": "mini_hall", "x": far.x, "y": far.y, "rot": 0, "blueprint": 1})["ok"]):
		var out: Vector2i = far + Vector2i(-3, 0)
		if not _state.map.is_land(out) or _state.map.is_mountain(out) or Vector2(out).distance_to(Vector2(_home)) < 17.0:
			out = far + Vector2i(0, -3)
		_check(bool(_cmd("build", {"building_id": "house", "x": out.x, "y": out.y, "rot": 0, "blueprint": 1})["ok"]), "houses planned round a planned mini hall")
		_check(not bool(_cmd("build", {"building_id": "house", "x": out.x, "y": out.y - 1, "rot": 0})["ok"]), "but not built there yet")
		_ok("demolish_area", {"x": far.x, "y": far.y, "x2": out.x, "y2": out.y})
	_check(p.road_plans.is_empty(), "paper is clean")


func _second_region(p: WorldStateScript.PlayerState, hall: WorldStateScript.BuildingState) -> void:
	# A road to the nearest land of another region, whatever lies between.
	var target: Vector2i = Vector2i(-1, -1)
	var best: int = 1 << 30
	for y in range(10, _state.map.height - 10):
		for x in range(10, _state.map.width - 10):
			var t: Vector2i = Vector2i(x, y)
			var d: int = _state.map.district_at(t)
			if d < 0 or d == hall.district:
				continue
			var free: bool = true
			for yy in range(-2, 4):
				for xx in range(-2, 4):
					var n: Vector2i = t + Vector2i(xx, yy)
					if not _state.map.is_land(n) or _state.map.is_mountain(n) or _state.map.district_at(n) != d:
						free = false
			if free and _state.map.road_distance(t, _home) < best:
				best = _state.map.road_distance(t, _home)
				target = t
	var at: Vector2i = Vector2i(_home.x - 14, _home.y + 3)
	for leg in [Vector2i(target.x, at.y), target]:
		while at != leg:
			var step: Vector2i = (leg - at).clamp(Vector2i(-40, -40), Vector2i(40, 40))
			hall.stock["brick"] = 5000
			_cmd("build_road", {"x": at.x, "y": at.y, "x2": at.x + step.x, "y2": at.y + step.y})
			at += step
	hall.stock.erase("brick")
	if not _state.map.same_network(hall.access, target):
		print("second region: no road over this map, skipped")
		return
	hall.stock["wood"] = 50
	var mini: WorldStateScript.BuildingState = null
	for off in [Vector2i(1, -1), Vector2i(-1, -1), Vector2i(1, 1), Vector2i(-2, 1), Vector2i(0, 1), Vector2i(0, -1)]:
		for rot in range(4):
			if mini == null:
				var r: Dictionary = _cmd("build", {"building_id": "mini_hall", "x": target.x + off.x, "y": target.y + off.y, "rot": rot})
				if bool(r["ok"]):
					mini = _state.building(int(r["building_id"]))
	_check(mini != null, "a mini town hall in another region")
	if mini == null:
		return
	_check(hall.stock_of("wood") == 38 and mini.district != hall.district, "its 12 boards came from the town hall: %d left" % hall.stock_of("wood"))
	_check(mini.pool == mini.id and mini.stock_of("wood") == 0, "another region keeps its own stock")
	hall.stock["wood"] = 50
	for _i in range(4):
		_state.add_truck(0)
	p.money = 100000
	var spare: int = int(_state.trucks.keys()[_state.trucks.size() - 1])
	var stops: Array = [{"kind": "town", "at": hall.id, "keep": 5, "load": [["wood", 20]], "unload": []}, {"kind": "town", "at": mini.id, "load": [], "unload": ["wood"]}]
	_ok("route_save", {"route": -1, "data": JSON.stringify({"name": "Доски", "trucks": [spare], "stops": stops})})
	_run(240)
	_check(mini.stock_of("wood") >= 12, "the route brings boards to the other region: %d" % mini.stock_of("wood"))


func _save(hall: WorldStateScript.BuildingState) -> void:
	var y: int = _home.y + 3
	hall.stock["wood"] = 50
	var wh: WorldStateScript.BuildingState = _build("warehouse", _home.x + 10, y + 1)
	var wood: int = hall.stock_of("wood")
	var again: WorldStateScript = SaveGame.load_world(SaveGame.save(_state))
	_check(again != null, "the match loads")
	if again == null or wh == null:
		return
	var h2: WorldStateScript.BuildingState = again.building(hall.id)
	_check(h2.stock_of("wood") == wood and is_same(h2.stock, again.building(wh.id).stock), "loaded towns share their stock, once: %d of %d" % [h2.stock_of("wood"), wood])
