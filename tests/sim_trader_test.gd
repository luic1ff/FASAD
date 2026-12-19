extends SceneTree
# «Регионы»: the trader's settlements (same map, same places, off the town sites) and a truck driven by
# hand: road, two slots, loading, selling, buying, handing it back, saving, and what rivals see.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const CityMapScript = preload("res://src/sim/city_map.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")
const SaveGame = preload("res://src/sim/save_game.gd")
const Trader = preload("res://src/sim/trader.gd")

var _state: WorldStateScript = null
var _failed: bool = false


func _check(ok: bool, what: String) -> void:
	if not ok:
		printerr("FAIL: ", what)
		_failed = true


func _cmd(action: String, args: Dictionary, pid: int = 0) -> Dictionary:
	var cmd: Dictionary = args.duplicate()
	cmd["player_id"] = pid
	cmd["action"] = action
	return Commands.apply_command(_state, cmd)


func _ok(action: String, args: Dictionary) -> Dictionary:
	var res: Dictionary = _cmd(action, args)
	_check(bool(res.get("ok", false)), "%s %s: %s" % [action, args, res])
	return res


func _drive(t: WorldStateScript.TruckState) -> int:
	var ticks: int = 0
	while t.phase != "" and ticks < 20000:
		TickEngine.tick(_state)
		ticks += 1
	return ticks


func _initialize() -> void:
	for s in range(1, 13):
		var st: WorldStateScript = WorldStateScript.new()
		st.initialize("regions", s * 37)
		var m: CityMapScript = st.map
		_check(m.traders.size() >= 2 and m.traders.size() <= 4, "map %d: %d settlements" % [s * 37, m.traders.size()])
		var nearest: float = INF
		for i in range(m.traders.size()):
			for site in m.town_sites:
				nearest = minf(nearest, Vector2(site).distance_to(Vector2(m.traders[i])))
			for j in range(i):
				_check(Vector2(m.traders[i]).distance_to(Vector2(m.traders[j])) > 40.0, "map %d: settlements side by side" % (s * 37))
		_check(nearest >= 17.0, "map %d: a settlement %.0f tiles from a town site" % [s * 37, nearest])
		var copy: CityMapScript = CityMapScript.new()
		_check(copy.from_blob(m.to_blob()) and copy.traders == m.traders, "players get the settlements with the map")
		if s == 1:
			print("settlements: ", m.traders, ", nearest town site ", roundi(nearest))
	_state = WorldStateScript.new()
	_state.initialize("regions", 222)
	_state.activate_player(0)
	_state.activate_player(1)
	_trade()
	if _failed:
		quit(1)
		return
	print("SUCCESS: trader test passed.")
	quit(0)


# Shortest way round the sea, the settlement and buildings.
func _way(a: Vector2i, b: Vector2i) -> Array[Vector2i]:
	var from: Dictionary = {a: a}
	var queue: Array[Vector2i] = [a]
	var i: int = 0
	while i < queue.size() and not from.has(b):
		for d in CityMapScript.DIRS:
			var n: Vector2i = queue[i] + d
			if not from.has(n) and _state.map.in_bounds(n) and _state.map.terrain_at(n) != CityMapScript.SEA and _state.map.trader_at(n) < 0 and not _state.tile_to_building.has(n):
				from[n] = queue[i]
				queue.append(n)
		i += 1
	var out: Array[Vector2i] = []
	var t: Vector2i = b
	while from.has(t) and from[t] != t:
		out.append(t)
		t = from[t]
	out.append(a)
	return out


func _trade() -> void:
	# The town nearest to a settlement.
	var c: Vector2i = _state.map.traders[0]
	var home: Vector2i = _state.map.town_sites[0]
	for site in _state.map.town_sites:
		if Vector2(site).distance_to(Vector2(c)) < Vector2(home).distance_to(Vector2(c)):
			home = site
	_ok("found_town", {"x": home.x, "y": home.y})
	var p: WorldStateScript.PlayerState = _state.players[0]
	var hall: WorldStateScript.BuildingState = _state.building(p.hq_id)
	p.money = 100000
	hall.stock["brick"] = 9000
	_check(not bool(_cmd("build_road", {"x": c.x, "y": c.y, "x2": c.x, "y2": c.y})["ok"]), "no road through a settlement")
	var t: WorldStateScript.TruckState = null
	for t_var in _state.trucks.values():
		if (t_var as WorldStateScript.TruckState).owner == 0:
			t = t_var
	# A road from the hall to the settlement's west or east side, an L.
	var a: Vector2i = Vector2i(hall.tile.x, hall.tile.y + hall.size.y)
	var b: Vector2i = Vector2i(c.x + (2 if a.x > c.x else -2), c.y)
	for tile in _way(a, b):
		_cmd("build_road", {"x": tile.x, "y": tile.y, "x2": tile.x, "y2": tile.y})
	_check(_state.map.same_network(a, b), "the road reaches the settlement")
	if _failed:
		return
	hall.stock.clear()
	hall.stock["wood"] = 50
	hall.stock["bread"] = 30
	# Load two goods at the hall.
	_ok("truck_go", {"truck": t.id, "x": hall.tile.x, "y": hall.tile.y})
	_drive(t)
	_check(t.manual and Trader.stop_of(_state, t).has("store"), "the truck waits at the hall")
	_check(int(_ok("truck_cargo", {"truck": t.id, "good": "wood", "n": 99})["count"]) == 20, "a slot holds 20")
	_ok("truck_cargo", {"truck": t.id, "good": "bread", "n": 5})
	_check(hall.stock_of("wood") == 30 and hall.stock_of("bread") == 25 and t.slots == [["wood", 20], ["bread", 5]], "two slots: %s" % [t.slots])
	hall.stock["coal"] = 5
	_check(not bool(_cmd("truck_cargo", {"truck": t.id, "good": "coal", "n": 5})["ok"]), "a third good does not fit")
	_check(not bool(_cmd("truck_back", {"truck": t.id})["ok"]), "a loaded truck is not handed back")
	_check(not bool(_cmd("truck_go", {"truck": t.id, "x": c.x, "y": c.y}, 1)["ok"]), "a rival cannot drive it")
	for tr in Snapshot.build_snapshot(_state, 1)["trucks"]:
		_check(not (tr as Dictionary).has("slots"), "a rival does not see the load")
	# Drive off; on the way nothing can be loaded and the town does not take the truck.
	_ok("truck_go", {"truck": t.id, "x": c.x, "y": c.y})
	for _i in range(40):
		TickEngine.tick(_state)
	_check(t.phase == "manual" and not bool(_cmd("truck_cargo", {"truck": t.id, "good": "wood", "n": -5})["ok"]), "no unloading on the way")
	var again: WorldStateScript = SaveGame.load_world(SaveGame.save(_state))
	var t2: WorldStateScript.TruckState = again.trucks[t.id]
	_check(t2.manual and t2.slots == t.slots and again.map.traders == _state.map.traders, "a saved match keeps the trip")
	print("trip: ", _drive(t) / _state.data.tick_rate, " s, road ", _state.map.path_length(a, b))
	_check(Trader.stop_of(_state, t).has("trader"), "the truck arrives at the trader")
	# Sell everything, the price falls for all; then buy something else.
	var money: int = p.money
	var rate: float = float(_state.market["wood"])
	_ok("truck_cargo", {"truck": t.id, "good": "wood", "n": -99})
	_check(p.money - money >= 80 and float(_state.market["wood"]) < rate, "20 boards sold for $%d" % (p.money - money))
	_check(t.slots[0] == ["", 0], "the slot is free again")
	money = p.money
	_ok("truck_cargo", {"truck": t.id, "good": "steel", "n": 10})
	_check(money - p.money >= 230 and t.slots[0] == ["steel", 10], "10 steel for $%d" % (money - p.money))
	_check(not bool(_cmd("truck_cargo", {"truck": t.id, "good": "moonshine", "n": -1})["ok"]), "no moonshine here")
	p.money = 3
	_check(not bool(_cmd("truck_cargo", {"truck": t.id, "good": "steel", "n": 1})["ok"]), "no buying without money")
	p.money = 50000
	# Home, unload, back to work.
	_ok("truck_go", {"truck": t.id, "x": hall.tile.x, "y": hall.tile.y})
	_drive(t)
	_ok("truck_cargo", {"truck": t.id, "good": "steel", "n": -99})
	_ok("truck_cargo", {"truck": t.id, "good": "bread", "n": -99})
	_check(hall.stock_of("steel") == 10 and hall.stock_of("bread") >= 25, "unloaded at home")
	_ok("truck_back", {"truck": t.id})
	_check(not t.manual and t.is_idle(), "the town has its truck back")
	_check(_state.stat_last_minute(0, "trade") >= 0.0, "sales are counted")
	_routes(t, hall, p)


func _route(args: Dictionary, id: int = -1) -> Dictionary:
	return _cmd("route_save", {"route": id, "data": JSON.stringify(args)})


# The same trip on its own: boards out, steel back, again and again.
func _routes(t: WorldStateScript.TruckState, hall: WorldStateScript.BuildingState, p: WorldStateScript.PlayerState) -> void:
	var town: Dictionary = {"kind": "town", "at": hall.id, "keep": 10, "load": [["wood", 20]], "unload": ["steel"]}
	var shop: Dictionary = {"kind": "trader", "at": 0, "load": [["steel", 5]], "unload": ["wood"]}
	for bad in [[town, town], [town], [town, {"kind": "trader", "at": 9, "load": [], "unload": ["wood"]}],
			[town, {"kind": "trader", "at": 0, "load": [], "unload": []}], [{"kind": "town", "at": hall.id, "load": [], "unload": []}, {"kind": "trader", "at": 0, "load": [], "unload": []}],
			[{"kind": "town", "at": hall.id, "load": [["moonshine", 5]], "unload": []}, shop]]:
		_check(not bool(_route({"stops": bad, "trucks": []})["ok"]), "refused: %s" % [bad])
	_check(not bool(_cmd("route_save", {"route": -1, "data": "[1,"})["ok"]), "broken text refused")
	var res: Dictionary = _route({"name": "К купцу", "stops": [town, shop], "trucks": [t.id, 999999]})
	_check(bool(res["ok"]), "route saved: %s" % res)
	var id: int = int(res.get("route", -1))
	_check(t.manual and t.route == id, "the truck is on the route")
	hall.stock["wood"] = 50
	hall.stock["steel"] = 0
	var money: int = p.money
	for _i in range(_state.data.tick_rate * 150):
		TickEngine.tick(_state)
	_check(hall.stock_of("wood") == 10, "the town keeps its 10 boards: %d" % hall.stock_of("wood"))
	_check(hall.stock_of("steel") >= 5, "steel came back: %d" % hall.stock_of("steel"))
	_check(int(p.routes[0]["earned"]) != 0 and p.money != money, "the route counts its money: %d" % int(p.routes[0]["earned"]))
	# Rivals see nothing of it; a saved match goes on.
	_check(not str(Snapshot.build_snapshot(_state, 1)).contains("К купцу"), "a rival does not see the route")
	_check((Snapshot.build_snapshot(_state, 0)["players"][0]["routes"][0]["trucks"] as Array).size() == 1, "the owner sees its truck")
	_check(not bool(_cmd("route_delete", {"route": id}, 1)["ok"]), "a rival cannot delete it")
	var again: WorldStateScript = SaveGame.load_world(SaveGame.save(_state))
	_check(again.players[0].routes.size() == 1 and (again.trucks[t.id] as WorldStateScript.TruckState).route == id, "the route is saved")
	# Pause holds it at the next stop; an order by hand takes the truck off; deleting frees the rest.
	_cmd("route_pause", {"route": id, "on": 1})
	for _j in range(_state.data.tick_rate * 60):
		TickEngine.tick(_state)
	_check(t.phase == "" and t.route_issue == "paused", "paused: %s" % t.route_issue)
	_cmd("route_pause", {"route": id, "on": 0})
	_check(bool(_cmd("truck_go", {"truck": t.id, "x": hall.tile.x, "y": hall.tile.y})["ok"]) and t.route == -1, "an order by hand takes it off the route")
	_route({"name": "К купцу", "stops": [town, shop], "trucks": [t.id]}, id)
	_check(p.routes.size() == 1 and t.route == id, "changed, not doubled")
	_check(bool(_cmd("route_delete", {"route": id})["ok"]) and p.routes.is_empty() and t.route == -1, "deleted")
