extends SceneTree
# «Регионы» mode (DESIGN.md §4.1): founding a town, radii that never overlap, roads, zones, deposits,
# a village fed through a market, taxes, manual house upgrades, the 2×2 hatch rule and fog.
# Pass --verbose (after --) for a per-minute report.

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


# First tile (spiral from `near`) and rotation where `type_id` may be built right now.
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
		var why: Dictionary = {}
		for dy in range(-3, 4):
			for dx in range(-3, 4):
				why[Commands.build_block_reason(_state, pid, type_id, near + Vector2i(dx, dy), 0)] = true
		_fail("no site for %s near %s: %s" % [type_id, near, why.keys()])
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


# Goods go to the storehouse nearest BY ROAD: a warehouse close as the crow flies but at the end of a
# long detour loses to the town hall just down the street.
func _nearest_by_road() -> bool:
	var keep: WorldStateScript = _state
	_state = WorldStateScript.new()
	_state.initialize("regions")
	_state.activate_player(0)
	var h: Vector2i = _land_near(_state.map.start_tiles[0])
	_ok(0, "found_town", {"x": h.x, "y": h.y})
	var hall: WorldStateScript.BuildingState = _state.building(_state.players[0].hq_id)
	var y: int = hall.tile.y + 2
	_ok(0, "build_road", {"x": h.x, "y": y, "x2": h.x + 40, "y2": y}) # main street, east
	_ok(0, "build_road", {"x": h.x + 40, "y": y - 1, "x2": h.x + 40, "y2": y - 5}) # far turn north
	_ok(0, "build_road", {"x": h.x + 39, "y": y - 5, "x2": h.x + 11, "y2": y - 5}) # and all the way back west
	if _failed:
		_state = keep
		return false
	var jack: WorldStateScript.BuildingState = null
	var res: Dictionary = _cmd(0, "build", {"building_id": "lumberjack", "x": h.x + 10, "y": y + 1, "rot": 0})
	jack = _state.building(int(res.get("building_id", -1)))
	var wh_res: Dictionary = _cmd(0, "build", {"building_id": "warehouse", "x": h.x + 11, "y": y - 7, "rot": 2})
	var wh: WorldStateScript.BuildingState = _state.building(int(wh_res.get("building_id", -1)))
	if jack == null or wh == null:
		_fail("detour test: could not build (%s / %s)" % [res, wh_res])
		_state = keep
		return false
	for k in range(3): # hands for the lumberjack
		if _build(0, "house", Vector2i(h.x + 2 + k, y + 1)) == null:
			_state = keep
			return false
	var straight_wh: int = _state.map.road_distance(jack.access, wh.access)
	var straight_hall: int = _state.map.road_distance(jack.access, hall.access)
	var road_wh: int = _state.map.path_length(jack.access, wh.access)
	var road_hall: int = _state.map.path_length(jack.access, hall.access)
	if not (straight_wh < straight_hall and road_wh > road_hall):
		_fail("detour test layout is wrong: straight %d/%d, by road %d/%d" % [straight_wh, straight_hall, road_wh, road_hall])
		_state = keep
		return false
	var detours: int = 0 # hall and warehouse share one stock: only the place to unload differs
	for _i in range(_state.data.tick_rate * 120):
		TickEngine.tick(_state)
		for t_var in _state.trucks.values():
			if (t_var as WorldStateScript.TruckState).source_id == jack.id and (t_var as WorldStateScript.TruckState).dest_id == wh.id:
				detours += 1
	var ok: bool = hall.stock_of("logs") > 0 and detours == 0
	if not ok:
		_fail("logs went to the far warehouse (hall %d, trips there %d)" % [hall.stock_of("logs"), detours])
	_state = keep
	return ok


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


func _initialize() -> void:
	var verbose: bool = OS.get_cmdline_user_args().has("--verbose")
	var t0: int = Time.get_ticks_msec()
	_state = WorldStateScript.new()
	if not _state.initialize("regions"):
		_fail("regions init failed")
		return
	var gen_ms: int = Time.get_ticks_msec() - t0
	var map: Object = _state.map
	if _state.districts.size() < 10 or _state.districts.size() > 12:
		_fail("expected 10..12 regions, got %d" % _state.districts.size())
		return
	var land: int = 0
	for i in range(_state.map.width * _state.map.height):
		if _state.map.terrain[i] == 1:
			land += 1
	var min_size: int = 1 << 30
	var max_size: int = 0
	for k in range(_state.map.district_count()):
		min_size = mini(min_size, _state.map.district_sizes[k])
		max_size = maxi(max_size, _state.map.district_sizes[k])
	# Mountains: ore (iron, coal, limestone) lies only at their foot; roads cross them only as brick tunnels.
	var mountains: int = 0
	var far_ore: int = 0
	for i2 in range(_state.map.width * _state.map.height):
		var t2: Vector2i = Vector2i(i2 % _state.map.width, i2 / _state.map.width)
		if _state.map.is_mountain(t2):
			mountains += 1
		if _state.map.deposit_at(t2) in ["iron", "coal", "stone"]:
			var near: bool = false
			for dy2 in range(-2, 3):
				for dx2 in range(-2, 3):
					if _state.map.is_mountain(t2 + Vector2i(dx2, dy2)):
						near = true
			if not near:
				far_ore += 1
	if mountains < 500 or far_ore > 0:
		_fail("mountains %d, ore tiles away from a mountain %d" % [mountains, far_ore])
		return
	if not _state.activate_player(0) or not _state.activate_player(1):
		_fail("activate failed")
		return

	# No town yet: nothing else can be built.
	var home: Vector2i = _land_near(_state.map.start_tiles[0])
	var res: Dictionary = _cmd(0, "build", {"building_id": "house", "x": home.x + 3, "y": home.y + 3})
	if bool(res.get("ok", false)) or not str(res.get("reason", "")).contains("основайте"):
		_fail("built before founding a town: %s" % res)
		return
	if not _ok(0, "found_town", {"x": home.x, "y": home.y}):
		return
	if bool(_cmd(0, "found_town", {"x": home.x + 40, "y": home.y}).get("ok", false)):
		_fail("a second town hall was founded")
		return
	var hall: WorldStateScript.BuildingState = _state.building(_state.players[0].hq_id)
	if hall == null or hall.stock_of("wood") <= 0 or _state.trucks_of(0) != _state.data.reg_i("start_trucks"):
		_fail("town hall should hold the start wood and trucks")
		return

	# Radii of different players never overlap.
	var r_out: float = Regions.hall_radii(_state.data, "town_hall", 1).y
	var near_rival: Vector2i = home + Vector2i(roundi(r_out * 1.5), 0)
	if bool(_cmd(1, "found_town", {"x": near_rival.x, "y": near_rival.y}).get("ok", false)):
		_fail("rival town accepted inside overlapping radii")
		return
	var far: Vector2i = _land_near(_state.map.start_tiles[1])
	if not _ok(1, "found_town", {"x": far.x, "y": far.y}):
		return

	# Roads: a street east and west of the hall, side streets every 4 tiles.
	var hy: int = hall.tile.y + 2
	if not _ok(0, "build_road", {"x": home.x - 13, "y": hy, "x2": home.x + 14, "y2": hy}):
		return
	for sx in [-12, -8, -4, 5, 9, 13]:
		_cmd(0, "build_road", {"x": home.x + int(sx), "y": hy - 7, "x2": home.x + int(sx), "y2": hy + 7})
	# Tunnels: a road over a mountain takes bricks from the storehouses of the region it starts in.
	var tunnel_tile: Vector2i = Vector2i(-1, -1)
	for i3 in range(_state.map.width * _state.map.height):
		var mt: Vector2i = Vector2i(i3 % _state.map.width, i3 / _state.map.width)
		if _state.map.is_mountain(mt) and _state.map.district_at(mt) == hall.district:
			tunnel_tile = mt
			break
	if tunnel_tile.x >= 0:
		var no_bricks: Dictionary = _cmd(0, "build_road", {"x": tunnel_tile.x, "y": tunnel_tile.y, "x2": tunnel_tile.x, "y2": tunnel_tile.y})
		if bool(no_bricks.get("ok", false)) or not str(no_bricks.get("reason", "")).contains("туннель"):
			_fail("a tunnel was laid without bricks: %s" % no_bricks)
			return
		hall.stock["brick"] = 20
		if not _ok(0, "build_road", {"x": tunnel_tile.x, "y": tunnel_tile.y, "x2": tunnel_tile.x, "y2": tunnel_tile.y}):
			return
		if hall.stock_of("brick") != 20 - _state.data.reg_i("tunnel_bricks"):
			_fail("the tunnel should take %d bricks, %d left" % [_state.data.reg_i("tunnel_bricks"), hall.stock_of("brick")])
			return
		_state.map.set_road(tunnel_tile, -1)
		Regions.refresh_access(_state)
		hall.stock.erase("brick")
	if hall.access.x < 0:
		_fail("town hall should touch the new road")
		return
	var idle_on_road: int = 0
	for t_var in _state.trucks.values():
		var tr: WorldStateScript.TruckState = t_var
		if tr.owner == 0 and _state.map.is_road(tr.tile):
			idle_on_road += 1
	if idle_on_road != _state.trucks_of(0):
		_fail("trucks should drive out onto the road once it exists")
		return

	# Zones: houses only in the inner radius, fields anywhere inside the outer one.
	var r_in: float = Regions.hall_radii(_state.data, "town_hall", 1).x
	var outer_tile: Vector2i = Vector2i(home.x + roundi(r_in) + 2, hy - 1)
	if Commands.build_block_reason(_state, 0, "house", outer_tile, 2) == "":
		_fail("house allowed outside the inner radius")
		return
	var out_of_town: Vector2i = home + Vector2i(roundi(r_out) + 6, 0)
	if Commands.build_block_reason(_state, 0, "lumber_camp", out_of_town, 0) == "":
		_fail("building allowed outside every radius")
		return
	if Commands.build_block_reason(_state, 1, "house", home + Vector2i(1, 3), 0) == "":
		_fail("a rival may build in my town")
		return

	# A village: market, bread, clothes, wood and a dozen houses.
	var jack: WorldStateScript.BuildingState = _build(0, "lumberjack", home + Vector2i(12, 4))
	var lumber: WorldStateScript.BuildingState = _build(0, "lumber_camp", home + Vector2i(10, 4))
	var market: WorldStateScript.BuildingState = _build(0, "market", home + Vector2i(0, 3))
	var farm: WorldStateScript.BuildingState = _build(0, "wheat_farm", home + Vector2i(-10, 5))
	var bakery: WorldStateScript.BuildingState = _build(0, "bakery", home + Vector2i(-6, 4))
	var sheep: WorldStateScript.BuildingState = _build(0, "sheep_farm", home + Vector2i(10, -5))
	var tailor: WorldStateScript.BuildingState = _build(0, "tailor", home + Vector2i(6, -4))
	if _failed or jack == null or lumber == null or market == null or farm == null or bakery == null or sheep == null or tailor == null:
		return
	var houses: Array[WorldStateScript.BuildingState] = []
	for i in range(10):
		var waited: int = 0
		while int(Regions.goods_in(_state, 0, hall.district).get("wood", 0)) < 2 and waited < 600:
			for _k in range(_state.data.tick_rate * 10): # wait for the sawmill's planks
				TickEngine.tick(_state)
			waited += 10
		var h: WorldStateScript.BuildingState = _build(0, "house", home + Vector2i(-2 + i % 5, 1 + i / 5 * 2))
		if h == null:
			return
		houses.append(h)
	var money_start: int = _state.players[0].money
	var tr_rate: int = _state.data.tick_rate
	var t_sim: int = Time.get_ticks_msec()
	for minute in range(12):
		for _i in range(tr_rate * 60):
			TickEngine.tick(_state)
		if verbose:
			var happy: float = 0.0
			var people: float = 0.0
			for h2 in houses:
				happy += h2.happiness
				people += h2.residents
			print("min %2d  money %5d  taxes/min %3d  people %.0f  happiness %.2f  bread %.2f clothes %.2f  wf %d/%d  wood %d" % [
				minute + 1, _state.players[0].money, roundi(_state.stat_last_minute(0, "taxes")), people, happy / float(houses.size()),
				Regions.pool_satisfaction(_state, 0, hall.district, "bread"), Regions.pool_satisfaction(_state, 0, hall.district, "clothes"),
				_state.players[0].workforce_used[0], _state.players[0].workforce[0], Regions.goods_in(_state, 0, hall.district).get("wood", 0)])
	var sim_ms: int = Time.get_ticks_msec() - t_sim
	var fed: int = 0
	for h3 in houses:
		if h3.covered and float(h3.needs.get("bread", 0.0)) > 0.5 and float(h3.needs.get("clothes", 0.0)) > 0.5:
			fed += 1
	if fed < houses.size() / 2:
		_fail("most houses should get bread and clothes through the market (fed %d/%d)" % [fed, houses.size()])
		return
	if _state.stat_last_minute(0, "taxes") <= 0.0:
		_fail("houses should pay taxes")
		return
	if houses[0].residents <= 1.5:
		_fail("residents should move in (%.1f)" % houses[0].residents)
		return

	# Manual upgrade: a fed, full house of Селяне becomes Рабочие for planks (bricks are Рабочие's own trade).
	if Commands.build_block_reason(_state, 0, "brickworks", home + Vector2i(6, 6), 0).find("Рабочие") < 0:
		_fail("brickworks should wait for Рабочие")
		return
	var ready: WorldStateScript.BuildingState = null
	for h4 in houses:
		if Regions.upgrade_reason(_state, h4) == "":
			ready = h4
			break
	if ready == null:
		_fail("a fed, full house should be ready to move up: %s" % Regions.upgrade_reason(_state, houses[0]))
		return
	if not _ok(0, "upgrade_house", {"x": ready.tile.x, "y": ready.tile.y}):
		return
	if ready.tier != 1 or _state.unlocked_tier(0) < 2:
		_fail("house should be Рабочие now")
		return
	if bool(_cmd(0, "upgrade_hall", {"x": hall.tile.x, "y": hall.tile.y}).get("ok", false)):
		_fail("town hall upgraded without enough Рабочие")
		return

	# 2×2 hatch rule: under a lone house nothing; under a square of four houses a tunnel may start.
	var lone: WorldStateScript.BuildingState = null
	for h5 in houses:
		if not _state.can_be_hatch(h5):
			lone = h5
			break
	var square: WorldStateScript.BuildingState = _build_square(home)
	if _failed:
		return
	_state.players[0].dirty = 1000
	if lone != null and _state.dig_block_reason(0, lone.tile) == "":
		_fail("a tunnel may start under a lone house")
		return
	if square == null:
		_fail("ten houses in two rows should form a 2×2 square")
		return
	if not _ok(0, "dig", {"x": square.tile.x, "y": square.tile.y}):
		return
	_state.refresh_networks()
	if square.net < 0:
		_fail("the square house should open into the tunnel")
		return
	if not _ok(0, "demolish", {"x": square.tile.x, "y": square.tile.y}):
		return

	# Planning: a blueprint costs nothing, does nothing, is hidden from rivals, then gets built.
	var money_before: int = _state.players[0].money
	var bp_site: Dictionary = _site(0, "lumberjack", home + Vector2i(9, -6))
	if bp_site.is_empty():
		_fail("no site for a blueprint")
		return
	var bp_res: Dictionary = _cmd(0, "build", {"building_id": "lumberjack", "x": bp_site["x"], "y": bp_site["y"], "rot": bp_site["rot"], "blueprint": 1})
	var bp: WorldStateScript.BuildingState = _state.building(int(bp_res.get("building_id", -1)))
	if bp == null or not bp.blueprint or _state.players[0].money != money_before:
		_fail("blueprint should be free: %s" % bp_res)
		return
	for _k in range(_state.data.tick_rate * 30):
		TickEngine.tick(_state)
	if bp.stock_of("logs") > 0 or bp.staff > 0:
		_fail("a blueprint must not work")
		return
	for e0 in Snapshot.build_snapshot(_state, 1)["buildings"]:
		if int((e0 as Dictionary)["id"]) == bp.id:
			_fail("a rival sees my blueprint")
			return
	if not _ok(0, "realize_blueprints", {"x": bp.tile.x, "y": bp.tile.y, "all": 0}):
		return
	if bp.blueprint:
		_fail("blueprint should be built now")
		return
	# Moving: the sawmill moves (and turns) for free; the town hall stays.
	var to: Dictionary = _site(0, "lumberjack", home + Vector2i(-10, -5))
	var money_mid: int = _state.players[0].money
	if to.is_empty() or not _ok(0, "move_building", {"x": bp.tile.x, "y": bp.tile.y, "x2": to["x"], "y2": to["y"], "rot": to["rot"]}):
		return
	if _state.building_at(Vector2i(int(to["x"]), int(to["y"]))) != bp or _state.players[0].money != money_mid:
		_fail("building should stand at the new place for free")
		return
	if bool(_cmd(0, "move_building", {"x": hall.tile.x, "y": hall.tile.y, "x2": hall.tile.x + 3, "y2": hall.tile.y, "rot": 0}).get("ok", false)):
		_fail("the town hall was moved")
		return

	# Fog: a rival sees houses and their tier, never residents, needs or storehouses.
	var snap: Dictionary = Snapshot.build_snapshot(_state, 1)
	for e_var in snap["buildings"]:
		var e: Dictionary = e_var
		if int(e["owner"]) == 0:
			for k in e.keys():
				if not Snapshot.PUBLIC_BUILDING_KEYS.has(str(k)):
					_fail("rival sees '%s' of my building" % k)
					return
	var rival: Dictionary = (snap["players"] as Array)[0]
	if rival.has("storage") or rival.has("money"):
		_fail("rival sees my storehouses or money")
		return
	if (snap["roads"] as PackedInt32Array).is_empty():
		_fail("roads should be public")
		return
	if not _nearest_by_road():
		return
	print("mountains %d tiles" % mountains)
	print("world %dx%d, land %d, regions %d..%d tiles, generated in %d ms; 12 sim min in %d ms" % [
		_state.map.width, _state.map.height, land, min_size, max_size, gen_ms, sim_ms])
	print("money %d -> %d, fed houses %d/%d" % [money_start, _state.players[0].money, fed, houses.size()])
	print("SUCCESS: regions test passed.")
	quit(0)
