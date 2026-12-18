extends SceneTree
# «Регионы» MVP (REGIONS_MVP.md): tunnels from a 2×2 square of houses, a speakeasy only under your
# saloon, moonshine sold to nearby houses for dirty money, laundering through the saloon, a general
# store, the neutral trader with one price for everybody, a route between storehouses, an anonymous
# crate, heat sources, the match goal, and fog for all of it.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Regions = preload("res://src/sim/regions.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")

var _state: WorldStateScript = null
var _failed: bool = false


func _fail(msg: String) -> void:
	if not _failed:
		printerr("FAIL: ", msg)
		_failed = true
	quit(1)


func _cmd(pid: int, action: String, args: Dictionary) -> Dictionary:
	var cmd: Dictionary = args.duplicate()
	cmd["player_id"] = pid
	cmd["action"] = action
	return Commands.apply_command(_state, cmd)


func _ok(pid: int, action: String, args: Dictionary) -> bool:
	var res: Dictionary = _cmd(pid, action, args)
	if not bool(res.get("ok", false)):
		_fail("%s %s: %s" % [action, args, res])
		return false
	return true


func _run(seconds: int) -> void:
	for _i in range(_state.data.tick_rate * seconds):
		TickEngine.tick(_state)


func _land_near(near: Vector2i) -> Vector2i:
	for r in range(60):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				var t: Vector2i = near + Vector2i(dx, dy)
				var ok: bool = true
				for yy in range(-6, 7):
					for xx in range(-6, 7):
						if not _state.map.is_land(t + Vector2i(xx, yy)):
							ok = false
				if ok:
					return t
	return near


func _site(pid: int, type_id: String, near: Vector2i, max_r: int = 30) -> Dictionary:
	for r in range(max_r):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				var t: Vector2i = near + Vector2i(dx, dy)
				for rot in range(4):
					if Commands.build_block_reason(_state, pid, type_id, t, rot) == "":
						return {"x": t.x, "y": t.y, "rot": rot}
	return {}


func _build(pid: int, type_id: String, near: Vector2i) -> WorldStateScript.BuildingState:
	var site: Dictionary = _site(pid, type_id, near)
	if site.is_empty():
		_fail("no site for %s near %s: %s" % [type_id, near, Commands.build_block_reason(_state, pid, type_id, near, 0)])
		return null
	var res: Dictionary = _cmd(pid, "build", {"building_id": type_id, "x": site["x"], "y": site["y"], "rot": site["rot"]})
	if not bool(res.get("ok", false)):
		_fail("build %s: %s" % [type_id, res])
		return null
	return _state.building(int(res["building_id"]))


# Four houses in a 2×2 block with a road along its top and bottom; returns the top-left house.
func _build_square(home: Vector2i) -> WorldStateScript.BuildingState:
	var halls: Array = Regions.halls_of_state(_state)
	for r in range(2, 9):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				var c: Vector2i = home + Vector2i(dx, dy)
				var fits: bool = true
				for yy in range(-1, 3):
					for xx in range(0, 2):
						var t: Vector2i = c + Vector2i(xx, yy)
						var lot: bool = yy == 0 or yy == 1
						if _state.tile_to_building.has(t) or not _state.map.is_land(t) or (lot and (_state.map.is_road(t) or Regions.zone_at(halls, 0, t) != Regions.ZONE_INNER)):
							fits = false
				if not fits:
					continue
				_cmd(0, "build_road", {"x": c.x, "y": c.y - 1, "x2": c.x + 1, "y2": c.y - 1})
				_cmd(0, "build_road", {"x": c.x, "y": c.y + 2, "x2": c.x + 1, "y2": c.y + 2})
				var first: WorldStateScript.BuildingState = null
				for yy2 in range(2):
					for xx2 in range(2):
						var res: Dictionary = _cmd(0, "build", {"building_id": "house", "x": c.x + xx2, "y": c.y + yy2, "rot": 0 if yy2 == 0 else 2})
						if not bool(res.get("ok", false)):
							_fail("square house: %s" % res)
							return null
						if first == null:
							first = _state.building(int(res["building_id"]))
				return first
	_fail("no room for a 2×2 block of houses")
	return null


func _build_under(pid: int, type_id: String, near: Vector2i) -> WorldStateScript.BuildingState:
	for r in range(6):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				var t: Vector2i = near + Vector2i(dx, dy)
				for rot in range(4):
					if Commands.under_build_reason(_state, pid, type_id, t, rot) == "":
						var res: Dictionary = _cmd(pid, "build_under", {"building_id": type_id, "x": t.x, "y": t.y, "rot": rot})
						if bool(res.get("ok", false)):
							return _state.building(int(res["building_id"]))
	_fail("no room for %s under %s: %s" % [type_id, near, Commands.under_build_reason(_state, pid, type_id, near, 0)])
	return null


func _events(pid: int, kind: String) -> Array:
	var out: Array = []
	for ev in _state.players[pid].events:
		if str(ev["kind"]) == kind:
			out.append(ev)
	return out


func _initialize() -> void:
	_state = WorldStateScript.new()
	if not _state.initialize("regions"):
		_fail("regions init failed")
		return
	if not _state.activate_player(0) or not _state.activate_player(1):
		_fail("activate failed")
		return
	var home: Vector2i = _land_near(_state.map.start_tiles[0])
	if not _ok(0, "found_town", {"x": home.x, "y": home.y}):
		return
	var far: Vector2i = _land_near(_state.map.start_tiles[1])
	if not _ok(1, "found_town", {"x": far.x, "y": far.y}):
		return
	var hall: WorldStateScript.BuildingState = _state.building(_state.players[0].hq_id)
	var region: int = hall.district
	hall.stock["wood"] = 400 # materials for everything below
	hall.stock["bread"] = 300
	hall.stock["clothes"] = 300
	_state.players[0].money = 20000
	var hy: int = hall.tile.y + 2
	if not _ok(0, "build_road", {"x": home.x - 13, "y": hy, "x2": home.x + 14, "y2": hy}):
		return
	for sx in [-12, -8, -4, 5, 9, 13]:
		_cmd(0, "build_road", {"x": home.x + int(sx), "y": hy - 7, "x2": home.x + int(sx), "y2": hy + 7})

	# A village around a market: two 2×2 squares of houses, fed from the town hall.
	var market: WorldStateScript.BuildingState = _build(0, "market", home + Vector2i(0, 3))
	var square: WorldStateScript.BuildingState = _build_square(home)
	var square2: WorldStateScript.BuildingState = _build_square(home + Vector2i(-3, -3))
	if _failed or market == null or square == null or square2 == null:
		return
	_run(40)

	# Rooms: only the MVP set, and a speakeasy only under your own saloon.
	if Commands.under_build_reason(_state, 0, "liquor_room", square.tile, 0).find("режиме") < 0:
		_fail("liquor room should be closed in this mode: %s" % Commands.under_build_reason(_state, 0, "liquor_room", square.tile, 0))
		return
	var saloon: WorldStateScript.BuildingState = _build(0, "saloon", square.tile + Vector2i(3, 0))
	if saloon == null:
		return
	# Dig from the square to the saloon: along the square's row, then down/up its column.
	var a: Vector2i = square.tile
	var b: Vector2i = saloon.tile
	if not _ok(0, "dig", {"x": a.x, "y": a.y, "x2": b.x, "y2": a.y}):
		return
	if a.y != b.y and not _ok(0, "dig", {"x": b.x, "y": a.y, "x2": b.x, "y2": b.y}):
		return
	var beside: Vector2i = square.tile
	var why: String = Commands.under_build_reason(_state, 0, "speakeasy", beside, 0)
	if why.find("вход") < 0:
		_fail("a speakeasy away from a saloon should need a door: '%s'" % why)
		return
	var bar_res: Dictionary = _cmd(0, "build_under", {"building_id": "speakeasy", "x": b.x, "y": b.y, "rot": 0})
	if not bool(bar_res.get("ok", false)):
		_fail("speakeasy under the saloon: %s" % bar_res)
		return
	var bar: WorldStateScript.BuildingState = _state.building(int(bar_res["building_id"]))
	_state.refresh_networks()

	# The real chain, nothing put by hand: corn from a surface farm → down the hatch → mash vat →
	# still → speakeasy. Trucks bring the corn to the hatch, the tunnels do the rest.
	_cmd(0, "dig", {"x": a.x - 6, "y": a.y + 1, "x2": b.x, "y2": a.y + 1})
	_cmd(0, "dig", {"x": a.x - 6, "y": a.y, "x2": a.x, "y2": a.y})
	var farm: WorldStateScript.BuildingState = _build(0, "corn_farm", home + Vector2i(-10, 6))
	var vat: WorldStateScript.BuildingState = _build_under(0, "mash_vat", a + Vector2i(-6, 0))
	var still: WorldStateScript.BuildingState = _build_under(0, "still", a + Vector2i(-3, 0))
	if farm == null or vat == null or still == null:
		return
	# Every building wants hands: two more blocks of houses for the farm and the still.
	if _build_square(home + Vector2i(4, -4)) == null or _build_square(home + Vector2i(-4, 5)) == null:
		return
	_state.refresh_networks()
	var dirty_chain0: int = _state.players[0].dirty
	var made: int = 0
	for _m in range(8):
		_run(60)
		made = maxi(made, bar.stock_of("moonshine") + bar.sold_total)
	print("CHAIN hands %d/%d | corn farm %d | vat %s %s | still %s %s | bar %d sold %d | dirty +%d" % [_state.players[0].workforce_used[0], _state.players[0].workforce[0], farm.stock_of("corn"), vat.stock, vat.status, still.stock, still.status, bar.stock_of("moonshine"), bar.sold_total, _state.players[0].dirty - dirty_chain0])
	if made <= 0 or _state.players[0].dirty <= dirty_chain0:
		_fail("corn never became moonshine sold in the bar: vat %s (%s, hatch %s), still %s (%s), bar %s" % [vat.stock, vat.status, _state.has_hatch(vat), still.stock, still.status, bar.stock])
		return

	# Moonshine: houses near the bar drink it, pay dirty money, and the region heats up from sales.
	bar.stock["moonshine"] = 40
	var dirty0: int = _state.players[0].dirty
	_run(90)
	var drank: float = 0.0
	for h_var in _state.buildings.values():
		var h: WorldStateScript.BuildingState = h_var
		if h.owner == 0 and bool(_state.data.building_def(h.type_id).get("house", false)):
			drank = maxf(drank, float(h.needs.get("moonshine", 0.0)))
	var d0: WorldStateScript.DistrictState = _state.districts[region]
	if _state.players[0].dirty <= dirty0 or bar.stock_of("moonshine") >= 40 or drank < 0.3:
		_fail("moonshine not sold: dirty %d -> %d, stock %d, best house %.2f, bar staff %d" % [dirty0, _state.players[0].dirty, bar.stock_of("moonshine"), drank, bar.staff])
		return
	if float((d0.heat_src[0] as Dictionary).get("sales", 0.0)) <= 0.0:
		_fail("speakeasy sales should show up as a heat source: %s" % d0.heat_src[0])
		return

	# Laundering through the saloon.
	_state.players[0].dirty = 2000
	if not _ok(0, "set_launder", {"x": saloon.tile.x, "y": saloon.tile.y, "level": 1}):
		return
	var money0: int = _state.players[0].money
	_run(60)
	if _state.stat_last_minute(0, "laundered") <= 0.0 or _state.players[0].money <= money0:
		_fail("saloon should launder: laundered %.0f, staff %d, limit %.0f" % [_state.stat_last_minute(0, "laundered"), saloon.staff, saloon.launder_limit])
		return

	# A general store sells surplus bread and clothes to the residents for clean money.
	var store: WorldStateScript.BuildingState = _build(0, "general_store", home + Vector2i(2, -2))
	if store == null:
		return
	_run(60)
	if store.sold_total <= 0 or _state.stat_last_minute(0, "sales") <= 0.0:
		_fail("general store sold nothing: staff %d status %s" % [store.staff, store.status])
		return

	# The neutral trader: only what you put on sale, a reserve stays in the storehouse, the price
	# drops for everyone.
	var post: WorldStateScript.BuildingState = _build(0, "trade_post", home + Vector2i(11, -6))
	if post == null:
		return
	if bool(_cmd(0, "set_trade", {"x": post.tile.x, "y": post.tile.y, "good": "moonshine", "keep": 0}).get("ok", false)):
		_fail("the trader must not buy moonshine")
		return
	hall.stock["wood"] = 200
	if not _ok(0, "set_trade", {"x": post.tile.x, "y": post.tile.y, "good": "wood", "keep": 150}):
		return
	var price0: int = int((Snapshot.build_snapshot(_state, 1)["market"] as Dictionary).get("wood", 0))
	_run(120)
	var price1: int = int((Snapshot.build_snapshot(_state, 1)["market"] as Dictionary).get("wood", 0))
	if _state.stat_last_minute(0, "trade") <= 0.0 or post.sold_total <= 0:
		_fail("trade post sold nothing: staff %d, stock %s, hall wood %d" % [post.staff, post.stock, hall.stock_of("wood")])
		return
	if hall.stock_of("wood") < 150 - 10:
		_fail("trade post should leave 150 wood, hall has %d" % hall.stock_of("wood"))
		return
	if price1 >= price0 + 0 and float(_state.market["wood"]) >= 1.0:
		_fail("a glut should lower the trader's price for the rival too: %d -> %d (factor %.2f)" % [price0, price1, float(_state.market["wood"])])
		return

	# A route: trucks keep a second storehouse stocked from the town hall.
	var wh: WorldStateScript.BuildingState = _build(0, "warehouse", home + Vector2i(-10, 5))
	if wh == null:
		return
	if not _ok(0, "set_route", {"x": hall.tile.x, "y": hall.tile.y, "x2": wh.tile.x, "y2": wh.tile.y, "good": "bread", "target": 12}):
		return
	_run(60)
	if wh.stock_of("bread") < 6:
		_fail("route should carry bread to the warehouse, it has %d" % wh.stock_of("bread"))
		return
	if not _ok(0, "set_route", {"x": hall.tile.x, "y": hall.tile.y, "x2": wh.tile.x, "y2": wh.tile.y, "good": "bread", "target": 0}) or not _state.players[0].routes.is_empty():
		_fail("target 0 should remove the route")
		return

	# A crate in a rival's building: dirty money, heat for the victim, no name, a cooldown.
	if bool(_cmd(1, "plant_crate", {"x": wh.tile.x, "y": wh.tile.y}).get("ok", false)):
		_fail("a crate without dirty money")
		return
	_state.players[1].dirty = 1000
	if bool(_cmd(0, "plant_crate", {"x": wh.tile.x, "y": wh.tile.y}).get("ok", false)):
		_fail("a crate in your own building")
		return
	var heat0: float = d0.heat[0]
	if not _ok(1, "plant_crate", {"x": wh.tile.x, "y": wh.tile.y}):
		return
	if d0.heat[0] < heat0 + 30.0 or _events(0, "crate").is_empty():
		_fail("crate should heat the victim up: %.1f -> %.1f" % [heat0, d0.heat[0]])
		return
	if (_events(0, "crate")[0]["params"] as Dictionary).has("player"):
		_fail("the victim must not learn who planted the crate")
		return
	if bool(_cmd(1, "plant_crate", {"x": wh.tile.x, "y": wh.tile.y}).get("ok", false)):
		_fail("second crate ignored the cooldown")
		return

	# Fog: the rival sees prices, never my trade orders, routes, dirty money or heat sources.
	var rival: Dictionary = Snapshot.build_snapshot(_state, 1)
	for e in rival["buildings"]:
		var ed: Dictionary = e
		if int(ed["owner"]) == 0 and (ed.has("trade") or ed.has("stock") or str(ed.get("layer", "")) == "basement"):
			_fail("rival sees my private building data: %s" % ed)
			return
	var mine_in_rival: Dictionary = (rival["players"] as Array)[0]
	for k in ["routes", "dirty", "goal", "crate_sec", "trade_min"]:
		if mine_in_rival.has(k):
			_fail("rival sees my '%s'" % k)
			return
	var rival_region: Dictionary = (rival["districts"] as Array)[region]
	if float(rival_region.get("my_heat", 0.0)) > 0.0 and (rival_region.get("my_heat_src", {}) as Dictionary).has("crate"):
		_fail("the crate heat must be mine, not the rival's")
		return

	# The goal: a level 2 town hall and $10 000.
	_state.players[0].money = 10000
	hall.level = 2
	_run(2)
	if _state.winner != 0 or _events(1, "goal").is_empty():
		_fail("player 0 should have reached the goal (winner %d)" % _state.winner)
		return
	print("SUCCESS: regions MVP test passed.")
	quit(0)
