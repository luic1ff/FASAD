extends RefCounted
# Validates and applies player intents. Identity (player_id) is set by the server, never by the client.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Underworld = preload("res://src/sim/underworld.gd")
const Trader = preload("res://src/sim/trader.gd")
const Regions = preload("res://src/sim/regions.gd")


static func apply_command(state: WorldStateScript, cmd: Dictionary) -> Dictionary:
	var pid: int = _int_arg(cmd, "player_id", -1)
	if not state.is_valid_player(pid):
		return _no("invalid player")
	match _str_arg(cmd, "action"):
		"build":
			return _cmd_build(state, pid, cmd)
		"build_area":
			return _cmd_build_area(state, pid, cmd)
		"demolish_area":
			return _cmd_demolish_area(state, pid, cmd)
		"copy_area":
			return _cmd_copy_area(state, pid, cmd)
		"upgrade_area":
			return _cmd_upgrade_area(state, pid, cmd)
		"demolish":
			return _cmd_demolish(state, pid, cmd)
		"toggle_building":
			return _cmd_toggle_building(state, pid, cmd)
		"dig":
			return _cmd_dig(state, pid, cmd)
		"build_under":
			return _cmd_build_under(state, pid, cmd)
		"toggle_under":
			return _cmd_toggle_under(state, pid, cmd)
		"burn_under":
			return _cmd_burn_under(state, pid, cmd)
		"set_launder":
			return _cmd_set_launder(state, pid, cmd)
		"bribe":
			return Underworld.bribe(state, pid, _int_arg(cmd, "district", -1))
		"lawyer":
			return Underworld.lawyer(state, pid, _int_arg(cmd, "district", -1))
		"scapegoat":
			return Underworld.scapegoat(state, pid, _int_arg(cmd, "district", -1))
		"buy_truck":
			return _cmd_buy_truck(state, pid)
		"truck_go":
			return Trader.go(state, pid, _int_arg(cmd, "truck", -1), _tile_arg(cmd)) if state.is_regions() else _no("только в режиме «Регионы»")
		"truck_cargo":
			return Trader.cargo(state, pid, _int_arg(cmd, "truck", -1), _str_arg(cmd, "good"), clampi(_int_arg(cmd, "n", 0), -999, 999))
		"truck_back":
			return Trader.hand_back(state, pid, _int_arg(cmd, "truck", -1))
		"found_town":
			return _cmd_found_town(state, pid, cmd)
		"build_road":
			return _cmd_build_road(state, pid, cmd)
		"demolish_road":
			return _cmd_demolish_road(state, pid, cmd)
		"upgrade_house":
			return _cmd_upgrade_house(state, pid, cmd)
		"upgrade_hall":
			return _cmd_upgrade_hall(state, pid, cmd)
		"move_building":
			return _cmd_move_building(state, pid, cmd)
		"realize_blueprints":
			return _cmd_realize_blueprints(state, pid, cmd)
		"set_trade":
			return _cmd_set_trade(state, pid, cmd)
		"set_route":
			return _cmd_set_route(state, pid, cmd)
		"plant_crate":
			return _cmd_plant_crate(state, pid, cmd)
		_:
			return _no("unknown action")


static func _no(reason: String) -> Dictionary:
	return {"ok": false, "reason": reason}


# Type-safe payload readers: never crash on Array/Dictionary/NaN from the network.
static func _int_arg(cmd: Dictionary, key: String, fallback: int) -> int:
	var v: Variant = cmd.get(key, null)
	if typeof(v) == TYPE_INT:
		return int(v)
	if typeof(v) == TYPE_FLOAT and is_finite(float(v)):
		return int(v)
	return fallback


static func _str_arg(cmd: Dictionary, key: String) -> String:
	var v: Variant = cmd.get(key, null)
	if typeof(v) == TYPE_STRING or typeof(v) == TYPE_STRING_NAME:
		return str(v)
	return ""


static func _tile_arg(cmd: Dictionary) -> Vector2i:
	return Vector2i(_int_arg(cmd, "x", -1), _int_arg(cmd, "y", -1))


# Shared with the client for the build ghost: "" when allowed, else a reason.
static func build_block_reason(state: WorldStateScript, pid: int, type_id: String, tile: Vector2i, rot: int) -> String:
	var def: Dictionary = state.data.building_def(type_id)
	if def.is_empty() or not bool(def.get("buildable", true)):
		return "это здание нельзя построить"
	var reason: String = state.unlock_block_reason(pid, type_id)
	if reason != "":
		return reason
	if state.is_regions():
		return _region_build_reason(state, pid, type_id, tile, rot)
	reason = state.placement_block_reason(type_id, tile, rot)
	if reason != "":
		return reason
	if state.players[pid].money < build_cost(state, type_id, tile, pid):
		return "не хватает денег"
	return ""


static func _region_build_reason(state: WorldStateScript, pid: int, type_id: String, tile: Vector2i, rot: int, pay: bool = true) -> String:
	if rot < 0 or rot > 3 or not state.map.in_bounds(tile):
		return "здесь нельзя строить"
	var halls: Array = Regions.halls_of_state(state) if pay else Regions.plan_halls(state, pid)
	if not Regions.has_town(halls, pid):
		return "сначала основайте город: поставьте ратушу"
	var rect: Rect2i = state.map.footprint(tile, state.data.building_size(type_id), rot)
	var reason: String = Regions.site_reason(state.map, state.data, halls, pid, type_id, rect, rot, not pay)
	if reason != "":
		return reason
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			if state.tile_to_building.has(Vector2i(x, y)):
				return "участок занят"
			if not pay and state.players[pid].road_plans.has(Vector2i(x, y)):
				return "здесь проект дороги"
	if not pay:
		return ""
	if state.players[pid].money < build_cost(state, type_id, tile, pid):
		return "не хватает денег"
	return Regions.materials_reason(state, pid, Regions.pay_region(state.map, state.data, halls, pid, type_id, tile), state.data.materials_of(type_id))


# Building price plus the land under every tile of the footprint.
static func build_cost(state: WorldStateScript, type_id: String, tile: Vector2i, pid: int = -1) -> int:
	if state.is_regions(): # no land prices: the land inside your radius is yours
		return roundi(float(state.data.building_def(type_id).get("cost", 0)))
	var d: int = state.map.district_at(tile)
	var land: int = state.districts[d].land_price if d >= 0 else 0
	if d >= 0 and state.districts[d].controller == pid: # your district: friends sell you land cheap
		land = roundi(float(land) * (1.0 - state.data.bal_f("control_land_discount")))
	var area: int = state.data.building_size(type_id).x * state.data.building_size(type_id).y
	return roundi(float(state.data.building_def(type_id).get("cost", 0))) + land * area


static func _cmd_build(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var type_id: String = _str_arg(cmd, "building_id")
	var tile: Vector2i = _tile_arg(cmd)
	var rot: int = _int_arg(cmd, "rot", -1)
	if rot < 0: # no rotation given: the first one that faces a street
		rot = maxi(0, state.auto_rotation(type_id, tile))
	var plan: bool = state.is_regions() and _int_arg(cmd, "blueprint", 0) == 1
	if plan: # a blueprint: the same site rules, nothing paid yet
		if not bool(state.data.building_def(type_id).get("buildable", true)):
			return _no("это здание нельзя построить")
		var why: String = _region_build_reason(state, pid, type_id, tile, rot, false)
		if why != "":
			return _no(why)
		var bp: WorldStateScript.BuildingState = state.add_building(pid, type_id, tile, rot)
		bp.blueprint = true
		bp.district = maxi(0, Regions.town_region(state.map, Regions.plan_halls(state, pid), pid, bp.tile))
		return {"ok": true, "building_id": bp.id, "blueprint": true}
	var reason: String = build_block_reason(state, pid, type_id, tile, rot)
	if reason != "":
		return _no(reason)
	var cost: int = build_cost(state, type_id, tile, pid)
	state.players[pid].money -= cost
	state.add_stat(pid, "construction", float(cost))
	if state.is_regions():
		Regions.take(state, pid, Regions.pay_region(state.map, state.data, Regions.halls_of_state(state), pid, type_id, tile), state.data.materials_of(type_id))
	var b: WorldStateScript.BuildingState = state.add_building(pid, type_id, tile, rot)
	if state.is_regions():
		_clear_road_plans(state, pid, b)
		Regions.settle(state, b)
		if Regions.is_house(state, b):
			b.residents = 1.0
	return {"ok": true, "building_id": b.id}


# ---------------------------------------------------------------- «Регионы»

static func _cmd_found_town(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	if not state.is_regions():
		return _no("только в режиме «Регионы»")
	var tile: Vector2i = _tile_arg(cmd)
	var reason: String = Regions.found_reason(state.map, state.data, Regions.halls_of_state(state), pid, tile)
	if reason != "":
		return _no(reason)
	var rect: Rect2i = state.map.footprint(tile, state.data.building_size("town_hall"), 0)
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			if state.tile_to_building.has(Vector2i(x, y)):
				return _no("участок занят")
	var hall: WorldStateScript.BuildingState = state.add_building(pid, "town_hall", tile, 0)
	Regions.refresh_access(state)
	var p: WorldStateScript.PlayerState = state.players[pid]
	p.hq_id = hall.id
	for g in (state.data.regions.get("start_goods", {}) as Dictionary).keys():
		hall.stock[g] = roundi(float(state.data.regions["start_goods"][g]))
	for _i in range(state.data.reg_i("start_trucks")):
		state.add_truck(pid)
	state.push_event(pid, "town_founded", {"region": state.map.district_names[hall.district]})
	return {"ok": true, "building_id": hall.id}


static func _cmd_build_road(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	if not state.is_regions():
		return _no("дороги здесь уже проложены")
	var a: Vector2i = _tile_arg(cmd)
	var b: Vector2i = Vector2i(_int_arg(cmd, "x2", a.x), _int_arg(cmd, "y2", a.y))
	if not state.map.in_bounds(a) or not state.map.in_bounds(b):
		return _no("за краем карты")
	var path: Array[Vector2i] = Regions.road_path(a, b)
	if path.size() > state.data.reg_i("road_max_per_command"):
		return _no("за раз не больше %d клеток дороги" % state.data.reg_i("road_max_per_command"))
	if _int_arg(cmd, "blueprint", 0) == 1:
		return _plan_road(state, pid, path)
	var res: Dictionary = _lay_road(state, pid, path, true)
	if int(res["laid"]) == 0:
		return _no(str(res["reason"]))
	Regions.refresh_access(state)
	return {"ok": true, "laid": res["laid"]}


# A road on paper: free, over whatever ground a real one could take.
static func _plan_road(state: WorldStateScript, pid: int, path: Array[Vector2i]) -> Dictionary:
	if not Regions.has_town(Regions.halls_of_state(state), pid):
		return _no("сначала основайте город: поставьте ратушу")
	var drawn: int = 0
	var why: String = "здесь уже есть проект дороги"
	for t in path:
		var reason: String = Regions.road_tile_reason(state.map, t)
		if reason == "" and state.tile_to_building.has(t):
			reason = "на пути здание"
		if reason != "":
			why = reason
		elif not state.players[pid].road_plans.has(t):
			state.players[pid].road_plans[t] = true
			drawn += 1
	return {"ok": true, "count": drawn} if drawn > 0 else _no(why)


static func _clear_road_plans(state: WorldStateScript, pid: int, b: WorldStateScript.BuildingState) -> void:
	for y in range(b.tile.y, b.tile.y + b.size.y):
		for x in range(b.tile.x, b.tile.x + b.size.x):
			state.players[pid].road_plans.erase(Vector2i(x, y))


# Lays the tiles in order, paying for each. `stop` = a road under one drag ends at the first obstacle;
# otherwise (plans) bad tiles are skipped. Call refresh_access afterwards.
static func _lay_road(state: WorldStateScript, pid: int, path: Array[Vector2i], stop: bool) -> Dictionary:
	if path.is_empty():
		return {"laid": 0, "reason": "нечего строить"}
	var a: Vector2i = path[0]
	var laid: int = 0
	var last_reason: String = "нечего строить"
	# Tunnels take bricks from the storehouses of the region the road starts in: all of them up front.
	var region: int = state.map.district_at(a)
	var bricks: int = 0
	for t0 in path:
		if not state.map.is_road(t0):
			bricks += Regions.road_tile_bricks(state.data, state.map, t0)
	var why_bricks: String = ""
	if bricks > 0: # short of bricks: the road runs up to the mountain and stops there
		why_bricks = Regions.materials_reason(state, pid, region, {"brick": bricks})
	var bricks_used: int = 0
	for t in path:
		if state.map.is_road(t):
			continue
		var reason: String = Regions.road_tile_reason(state.map, t)
		if reason == "" and why_bricks != "" and state.map.is_mountain(t):
			reason = "туннель через горы: " + why_bricks
		if reason == "" and state.tile_to_building.has(t):
			reason = "на пути здание"
		if reason != "":
			last_reason = reason
			if not stop:
				continue
			break
		var cost: int = Regions.road_tile_cost(state.data, state.map, t)
		if state.players[pid].money < cost:
			last_reason = "не хватает денег"
			break
		state.players[pid].money -= cost
		state.add_stat(pid, "construction", float(cost))
		state.map.set_road(t, pid)
		state.players[pid].road_plans.erase(t)
		bricks_used += Regions.road_tile_bricks(state.data, state.map, t)
		laid += 1
	if bricks_used > 0:
		Regions.take(state, pid, region, {"brick": bricks_used})
	return {"laid": laid, "reason": last_reason}


static func _cmd_demolish_road(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	if not state.is_regions():
		return _no("городские улицы не сносят")
	var t: Vector2i = _tile_arg(cmd)
	if not state.map.is_road(t) or state.map.road_owner_at(t) != pid:
		return _no("здесь нет вашей дороги")
	var refund: int = _remove_road(state, pid, t)
	Regions.refresh_access(state)
	return {"ok": true, "refund": refund}


# One road tile gone; part of its price comes back, the bricks of a tunnel too.
static func _remove_road(state: WorldStateScript, pid: int, t: Vector2i) -> int:
	var share: float = state.data.reg_f("road_demolish_refund")
	var back: int = roundi(float(Regions.road_tile_cost(state.data, state.map, t)) * share)
	var bricks: int = roundi(float(Regions.road_tile_bricks(state.data, state.map, t)) * share)
	state.map.set_road(t, -1)
	state.players[pid].money += back
	if bricks > 0:
		Regions.give(state, pid, Regions.town_region(state.map, Regions.halls_of_state(state), pid, t), {"brick": bricks})
	return back


static func _cmd_upgrade_house(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	if b == null or not state.is_regions() or not Regions.is_house(state, b):
		return _no("здесь нет вашего дома")
	if _int_arg(cmd, "all", 0) == 0:
		var reason: String = Regions.upgrade_reason(state, b)
		if reason != "":
			return _no(reason)
		Regions.upgrade_house(state, b)
		return {"ok": true, "upgraded": 1}
	# Every house of this tier in the region that is ready, oldest first, while materials last.
	var done: int = 0
	var last_reason: String = ""
	for h_var in state.buildings.values():
		var h: WorldStateScript.BuildingState = h_var
		if h.owner != pid or h.district != b.district or h.tier != b.tier or not Regions.is_house(state, h):
			continue
		var r: String = Regions.upgrade_reason(state, h)
		if r != "":
			last_reason = r
			continue
		Regions.upgrade_house(state, h)
		done += 1
	if done == 0:
		return _no(last_reason if last_reason != "" else "нечего повышать")
	return {"ok": true, "upgraded": done}


# Move one of your buildings (free, like picking it up): x, y = a tile of it; x2, y2, rot = where to.
static func _cmd_move_building(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	if b == null or not state.is_regions():
		return _no("здесь нет вашего здания")
	var to: Vector2i = Vector2i(_int_arg(cmd, "x2", -1), _int_arg(cmd, "y2", -1))
	var rot: int = _int_arg(cmd, "rot", b.rot)
	var reason: String = Regions.move_reason(state, b, to, rot)
	if reason != "":
		return _no(reason)
	Regions.move_building(state, b, to, rot)
	return {"ok": true}


# Turn blueprints into buildings, paying money and materials: the one at x, y, or (all = 1) every
# blueprint you can afford, oldest first.
static func _cmd_realize_blueprints(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var only: WorldStateScript.BuildingState = null
	if _int_arg(cmd, "all", 0) == 0:
		only = _own_building_at(state, pid, cmd)
		if only == null or not only.blueprint:
			return _no("здесь нет вашего проекта")
	var plans: Array[WorldStateScript.BuildingState] = []
	for b_var in state.buildings.values():
		if only == null or b_var == only:
			plans.append(b_var)
	return _realize(state, pid, plans)


static func _realize(state: WorldStateScript, pid: int, plans: Array[WorldStateScript.BuildingState]) -> Dictionary:
	var done: int = 0
	var last: String = "проектов нет"
	plans.sort_custom(func(a: WorldStateScript.BuildingState, c: WorldStateScript.BuildingState) -> bool: # halls first
		var ha: bool = state.data.building_def(a.type_id).has("hall")
		var hc: bool = state.data.building_def(c.type_id).has("hall")
		return a.id < c.id if ha == hc else ha)
	for b in plans:
		if b.owner != pid or not b.blueprint:
			continue
		var halls: Array = Regions.halls_of_state(state)
		var site: String = state.unlock_block_reason(pid, b.type_id)
		if site == "":
			site = Regions.site_reason(state.map, state.data, halls, pid, b.type_id, Rect2i(b.tile, b.size), b.rot)
		if site != "":
			last = site
			continue
		var from: int = Regions.pay_region(state.map, state.data, halls, pid, b.type_id, b.tile)
		var cost: int = build_cost(state, b.type_id, b.tile, pid)
		if state.players[pid].money < cost:
			last = "не хватает денег"
			continue
		var why: String = Regions.materials_reason(state, pid, from, state.data.materials_of(b.type_id))
		if why != "":
			last = why
			continue
		state.players[pid].money -= cost
		state.add_stat(pid, "construction", float(cost))
		Regions.take(state, pid, from, state.data.materials_of(b.type_id))
		b.blueprint = false
		b.access = state.map.any_access(Rect2i(b.tile, b.size), b.rot)
		_clear_road_plans(state, pid, b)
		Regions.settle(state, b)
		if Regions.is_house(state, b):
			b.residents = 1.0
		b.last_sale_tick = state.tick_number
		state.nets_dirty = true
		done += 1
	if done == 0:
		return _no(last)
	return {"ok": true, "built": done}


static func _cmd_upgrade_hall(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	if b == null or not state.is_regions():
		return _no("здесь нет вашей ратуши")
	var reason: String = Regions.hall_upgrade_reason(state, b)
	if reason != "":
		return _no(reason)
	Regions.take(state, pid, b.district, state.data.hall_level(b.level).get("upgrade", {}))
	b.level += 1
	state.push_event(pid, "hall_upgraded", {"level": b.level})
	return {"ok": true, "level": b.level}


static func _own_building_at(state: WorldStateScript, pid: int, cmd: Dictionary) -> WorldStateScript.BuildingState:
	var b: WorldStateScript.BuildingState = state.building_at(_tile_arg(cmd))
	if b == null or b.owner != pid:
		return null
	return b


static func _cmd_demolish(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	if b == null:
		return _no("здесь нет вашего здания")
	var def: Dictionary = state.data.building_def(b.type_id)
	if not bool(def.get("demolishable", true)):
		return _no("это здание нельзя снести")
	if state.is_regions():
		var back: int = _raze(state, pid, b)
		Regions.refresh_access(state)
		return {"ok": true, "refund": back}
	var refund: int = roundi(float(def.get("cost", 0)) * state.data.bal_f("demolish_refund_ratio"))
	state.players[pid].money += refund
	state.remove_building(b.id) # trucks heading here notice it on arrival
	return {"ok": true, "refund": refund}


# «Регионы»: a building gone, half its price and materials back. Call refresh_access afterwards.
static func _raze(state: WorldStateScript, pid: int, b: WorldStateScript.BuildingState) -> int:
	var back: Dictionary = {"money": 0, "materials": {}} if b.blueprint else Regions.refund_of(state.data, b.type_id, b.tier)
	var region: int = b.district
	Regions.redirect_trucks(state, b)
	state.remove_building(b.id)
	if b.pool == b.id: # the head of a shared stock: somebody else takes it over before the refund
		Regions.refresh_pools(state)
	state.players[pid].money += int(back["money"])
	Regions.give(state, pid, region, back["materials"])
	return int(back["money"])


# ---------------------------------------------------------------- dragging a frame («Регионы»)

# The frame x, y .. x2, y2; everything below acts on one kind of thing, the kind at x, y.
static func _frame(state: WorldStateScript, cmd: Dictionary) -> Rect2i:
	var a: Vector2i = _tile_arg(cmd)
	var r: Rect2i = Regions.drag_rect(a, Vector2i(_int_arg(cmd, "x2", a.x), _int_arg(cmd, "y2", a.y)))
	return r.intersection(Rect2i(0, 0, state.map.width, state.map.height))


static func _own_in_frame(state: WorldStateScript, pid: int, frame: Rect2i) -> Array[WorldStateScript.BuildingState]:
	var out: Array[WorldStateScript.BuildingState] = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and not b.under and frame.intersects(Rect2i(b.tile, b.size)):
			out.append(b)
	return out


static func _is_plan(state: WorldStateScript, pid: int, cmd: Dictionary) -> bool:
	var b: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	return b.blueprint if b != null else state.players[pid].road_plans.has(_tile_arg(cmd))


static func _road_plans_in(state: WorldStateScript, pid: int, frame: Rect2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for t in state.players[pid].road_plans.keys():
		if frame.has_point(t):
			out.append(t)
	return out


# Everything on paper in the frame becomes real while money and materials last: roads first, then halls,
# because the rest needs them.
static func _build_plans(state: WorldStateScript, pid: int, frame: Rect2i) -> Dictionary:
	var roads: Dictionary = _lay_road(state, pid, _road_plans_in(state, pid, frame), false)
	if int(roads["laid"]) > 0:
		Regions.refresh_access(state)
	var res: Dictionary = _realize(state, pid, _own_in_frame(state, pid, frame))
	var built: int = int(res.get("built", 0))
	if built + int(roads["laid"]) == 0:
		return _no(str(res["reason"]) if str(res["reason"]) != "проектов нет" else str(roads["reason"]))
	return {"ok": true, "built": built, "laid": roads["laid"]}


# Copies your buildings and roads inside the frame x, y .. x2, y2 as plans, moved by dx, dy.
static func _cmd_copy_area(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	if not state.is_regions():
		return _no("только в режиме «Регионы»")
	var frame: Rect2i = _frame(state, cmd)
	if frame.get_area() > state.data.reg_i("copy_max_tiles"):
		return _no("слишком большая рамка")
	var by: Vector2i = Vector2i(_int_arg(cmd, "dx", 0), _int_arg(cmd, "dy", 0))
	var sources: Array[WorldStateScript.BuildingState] = _own_in_frame(state, pid, frame)
	sources.sort_custom(func(a: WorldStateScript.BuildingState, c: WorldStateScript.BuildingState) -> bool: # halls first: they open the land
		var ha: bool = state.data.building_def(a.type_id).has("hall")
		var hc: bool = state.data.building_def(c.type_id).has("hall")
		return a.id < c.id if ha == hc else ha)
	var roads: Array[Vector2i] = _road_plans_in(state, pid, frame)
	for y in range(frame.position.y, frame.end.y):
		for x in range(frame.position.x, frame.end.x):
			if state.map.is_road(Vector2i(x, y)) and state.map.road_owner_at(Vector2i(x, y)) == pid:
				roads.append(Vector2i(x, y))
	var count: int = 0
	var why: String = "в рамке нечего копировать"
	for b in sources:
		if not bool(state.data.building_def(b.type_id).get("buildable", true)):
			continue
		var at: Vector2i = b.tile + Vector2i((b.size.x - 1) >> 1, (b.size.y - 1) >> 1) + by
		var res: Dictionary = _cmd_build(state, pid, {"building_id": b.type_id, "x": at.x, "y": at.y, "rot": b.rot, "blueprint": 1})
		if bool(res["ok"]):
			count += 1
		else:
			why = str(res["reason"])
	var moved: Array[Vector2i] = []
	for r in roads:
		moved.append(r + by)
	if not moved.is_empty():
		count += int(_plan_road(state, pid, moved).get("count", 0))
	return {"ok": true, "count": count} if count > 0 else _no(why)


static func _cmd_demolish_area(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	if not state.is_regions():
		return _no("только в режиме «Регионы»")
	var frame: Rect2i = _frame(state, cmd)
	var first: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	var count: int = 0
	if _is_plan(state, pid, cmd):
		for b0 in _own_in_frame(state, pid, frame):
			if b0.blueprint:
				_raze(state, pid, b0)
				count += 1
		for t0 in _road_plans_in(state, pid, frame):
			state.players[pid].road_plans.erase(t0)
			count += 1
		return {"ok": true, "count": count}
	if first != null:
		if not bool(state.data.building_def(first.type_id).get("demolishable", true)):
			return _no("это здание нельзя снести")
		for b in _own_in_frame(state, pid, frame):
			if not b.blueprint and b.type_id == first.type_id:
				_raze(state, pid, b)
				count += 1
	else:
		if not state.map.is_road(_tile_arg(cmd)) or state.map.road_owner_at(_tile_arg(cmd)) != pid:
			return _no("начните рамку со своего здания или дороги")
		for y in range(frame.position.y, frame.end.y):
			for x in range(frame.position.x, frame.end.x):
				var t: Vector2i = Vector2i(x, y)
				if state.map.is_road(t) and state.map.road_owner_at(t) == pid:
					_remove_road(state, pid, t)
					count += 1
	Regions.refresh_access(state)
	return {"ok": true, "count": count}


static func _cmd_build_area(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var type_id: String = _str_arg(cmd, "building_id")
	var def: Dictionary = state.data.building_def(type_id)
	if not state.is_regions() or def.is_empty():
		return _no("это здание нельзя построить")
	var a: Vector2i = _tile_arg(cmd)
	var b: Vector2i = Vector2i(_int_arg(cmd, "x2", a.x), _int_arg(cmd, "y2", a.y))
	if not state.map.in_bounds(a) or not state.map.in_bounds(b):
		return _no("за краем карты")
	var size: Vector2i = state.data.building_size(type_id)
	var rot: int = clampi(_int_arg(cmd, "rot", 0), 0, 3)
	var built: int = 0
	var why: String = ""
	for t in Regions.strip_anchors(state.map, size, rot, a, b, 1 if def.has("hall") else state.data.reg_i("build_max_per_command")):
		var one: Dictionary = {"building_id": type_id, "x": t.x, "y": t.y, "rot": Regions.strip_rotation(state.map, size, rot, t), "blueprint": _int_arg(cmd, "blueprint", 0)}
		var res: Dictionary = _cmd_build(state, pid, one)
		if bool(res["ok"]):
			built += 1
		elif why == "":
			why = str(res["reason"])
	if built == 0:
		return _no(why)
	return {"ok": true, "count": built}


# Houses of the first one's tier, or every plan in the frame, as far as money and materials go.
static func _cmd_upgrade_area(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	if not state.is_regions():
		return _no("только в режиме «Регионы»")
	if _is_plan(state, pid, cmd):
		return _build_plans(state, pid, _frame(state, cmd))
	var first: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	if first == null:
		return _no("начните рамку со своего дома или проекта")
	if state.data.building_def(first.type_id).has("hall"):
		return _cmd_upgrade_hall(state, pid, cmd)
	var found: Array[WorldStateScript.BuildingState] = _own_in_frame(state, pid, _frame(state, cmd))
	if not Regions.is_house(state, first):
		return _no("улучшаются только дома и ратуша")
	var tier: int = first.tier
	var done: int = 0
	var why: String = ""
	for h in found:
		if not Regions.is_house(state, h) or h.tier != tier:
			continue
		var r: String = Regions.upgrade_reason(state, h)
		if r == "":
			Regions.upgrade_house(state, h)
			done += 1
		elif why == "":
			why = r
	if done == 0:
		return _no(why)
	return {"ok": true, "count": done}


static func _cmd_toggle_building(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	if b == null:
		return _no("здесь нет вашего здания")
	if state.data.is_storage(b.type_id):
		return _no("склад нельзя остановить")
	if state.is_sealed(b):
		return _no("здание опечатано полицией")
	b.paused = not b.paused
	return {"ok": true, "paused": b.paused}


static func _cmd_buy_truck(state: WorldStateScript, pid: int) -> Dictionary:
	if state.trucks_of(pid) >= state.data.bal_i("max_trucks"):
		return _no("достигнут предел грузовиков")
	var cost: int = state.data.bal_i("truck_cost")
	if state.players[pid].money < cost:
		return _no("не хватает денег")
	state.players[pid].money -= cost
	state.add_stat(pid, "construction", float(cost))
	var t: WorldStateScript.TruckState = state.add_truck(pid)
	return {"ok": true, "truck_id": t.id}


# ---------------------------------------------------------------- the underground

# Dirty money pays first (nobody asks for receipts), then clean. False if both together fall short.
static func _pay_dirty_first(state: WorldStateScript, pid: int, cost: int) -> bool:
	var p: WorldStateScript.PlayerState = state.players[pid]
	if p.money + p.dirty < cost:
		return false
	var from_dirty: int = mini(cost, p.dirty)
	p.dirty -= from_dirty
	p.money -= cost - from_dirty
	state.add_stat(pid, "construction", float(cost - from_dirty))
	return true


# Dig one tile, or a straight line / rectangle up to (x2, y2): tiles are dug in reach order, each
# must touch your tunnels or lie under your own building.
static func _cmd_dig(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var a: Vector2i = _tile_arg(cmd)
	var b: Vector2i = Vector2i(_int_arg(cmd, "x2", a.x), _int_arg(cmd, "y2", a.y))
	var lo: Vector2i = Vector2i(mini(a.x, b.x), mini(a.y, b.y))
	var hi: Vector2i = Vector2i(maxi(a.x, b.x), maxi(a.y, b.y))
	var cap: int = state.data.bal_i("dig_max_per_command")
	if (hi.x - lo.x + 1) * (hi.y - lo.y + 1) > cap:
		return _no("за раз можно вырыть не больше %d клеток" % cap)
	var todo: Array[Vector2i] = []
	for y in range(lo.y, hi.y + 1):
		for x in range(lo.x, hi.x + 1):
			if state.dug_by(Vector2i(x, y)) != pid:
				todo.append(Vector2i(x, y))
	var cost: int = state.data.bal_i("dig_cost_per_tile")
	var dug: int = 0
	var last_reason: String = "нечего копать"
	var progress: bool = true
	while progress and not todo.is_empty():
		progress = false
		for i in range(todo.size() - 1, -1, -1):
			var reason: String = state.dig_block_reason(pid, todo[i])
			if reason != "":
				last_reason = reason
				continue
			if not _pay_dirty_first(state, pid, cost):
				return {"ok": dug > 0, "dug": dug, "reason": "не хватает денег"}
			state.dig(pid, todo[i])
			todo.remove_at(i)
			dug += 1
			progress = true
	if dug == 0:
		return _no(last_reason)
	return {"ok": true, "dug": dug}


static func under_build_reason(state: WorldStateScript, pid: int, type_id: String, tile: Vector2i, rot: int) -> String:
	if not state.data.is_basement(type_id):
		return "это строится не под землёй"
	if not state.data.under_rooms().has(type_id):
		return "в этом режиме такое помещение не построить"
	var reason: String = state.unlock_block_reason(pid, type_id)
	if reason != "":
		return reason
	reason = state.under_block_reason(pid, type_id, tile, rot)
	if reason != "":
		return reason
	var p: WorldStateScript.PlayerState = state.players[pid]
	if p.money + p.dirty < basement_cost(state, type_id):
		return "не хватает денег"
	return ""


static func basement_cost(state: WorldStateScript, type_id: String) -> int:
	return roundi(float(state.data.building_def(type_id).get("cost", 0)))


static func _cmd_build_under(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var type_id: String = _str_arg(cmd, "building_id")
	var tile: Vector2i = _tile_arg(cmd)
	var rot: int = clampi(_int_arg(cmd, "rot", 0), 0, 3)
	var reason: String = under_build_reason(state, pid, type_id, tile, rot)
	if reason != "":
		return _no(reason)
	_pay_dirty_first(state, pid, basement_cost(state, type_id))
	var b: WorldStateScript.BuildingState = state.add_under(pid, type_id, tile, rot)
	return {"ok": true, "building_id": b.id}


static func _own_under_at(state: WorldStateScript, pid: int, cmd: Dictionary) -> WorldStateScript.BuildingState:
	var b: WorldStateScript.BuildingState = state.under_at(_tile_arg(cmd))
	if b == null or b.owner != pid:
		return null
	return b


static func _cmd_toggle_under(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_under_at(state, pid, cmd)
	if b == null:
		return _no("здесь нет вашего подвала")
	if state.data.is_storage(b.type_id):
		return _no("тайник нельзя остановить")
	b.paused = not b.paused
	return {"ok": true, "paused": b.paused}


# Burn it before the police get in: the room, its stock and its crew are gone, nothing to find.
static func _cmd_burn_under(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_under_at(state, pid, cmd)
	if b == null:
		return _no("здесь нет вашего подвала")
	state.remove_building(b.id)
	return {"ok": true}


# «Регионы»: put a good on sale at your trade post (keep = units to leave in your storehouses), or
# take it off sale (keep < 0).
static func _cmd_set_trade(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	if b == null or not bool(state.data.building_def(b.type_id).get("trader", false)):
		return _no("здесь нет вашего торгового поста")
	var good: String = _str_arg(cmd, "good")
	if not state.market.has(good):
		return _no("торговец это не покупает")
	var keep: int = _int_arg(cmd, "keep", -1)
	b.trade.erase(good)
	b.trade_buy.erase(good)
	if keep >= 0 and _int_arg(cmd, "buy", 0) == 1: # buy until your storehouses here hold `keep`
		b.trade_buy[good] = mini(keep, 9999)
	elif keep >= 0: # sell what lies above `keep`
		b.trade[good] = mini(keep, 9999)
	return {"ok": true}


# «Регионы»: a standing route from one of your storehouses (x, y) to another (x2, y2): trucks keep the
# destination at `target` units of `good`. target <= 0 removes the route.
static func _cmd_set_route(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	if not state.is_regions():
		return _no("маршруты есть только в «Регионах»")
	var src: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	var dst: WorldStateScript.BuildingState = state.building_at(Vector2i(_int_arg(cmd, "x2", -1), _int_arg(cmd, "y2", -1)))
	if src == null or dst == null or dst.owner != pid or src.id == dst.id:
		return _no("маршрут идёт между двумя вашими складами")
	if not bool(state.data.building_def(src.type_id).get("storage_all", false)) or not bool(state.data.building_def(dst.type_id).get("storage_all", false)):
		return _no("маршрут идёт между двумя вашими складами")
	var good: String = _str_arg(cmd, "good")
	if not state.data.goods.has(good) or state.data.is_illegal(good):
		return _no("такой товар не возят")
	if src.pool >= 0 and src.pool == dst.pool and _int_arg(cmd, "target", 0) > 0:
		return _no("у них уже общее хранилище: маршрут нужен только между регионами")
	var target: int = mini(_int_arg(cmd, "target", 0), state.capacity(dst))
	var p: WorldStateScript.PlayerState = state.players[pid]
	for i in range(p.routes.size()):
		var r: Dictionary = p.routes[i]
		if int(r["src"]) == src.id and int(r["dst"]) == dst.id and str(r["good"]) == good:
			if target <= 0:
				p.routes.remove_at(i)
			else:
				r["target"] = target
			return {"ok": true}
	if target <= 0:
		return _no("такого маршрута нет")
	if p.routes.size() >= state.data.reg_i("routes_max"):
		return _no("не больше %d маршрутов" % state.data.reg_i("routes_max"))
	p.routes.append({"src": src.id, "dst": dst.id, "good": good, "target": target, "issue": ""})
	return {"ok": true}


# «Регионы»: an anonymous crate of booze in a rival's building. Dirty money only; the victim's heat in
# that region jumps, nobody is told who did it.
static func _cmd_plant_crate(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var cfg: Dictionary = state.data.reg_dict("crate")
	if cfg.is_empty():
		return _no("подбросить ящик можно только в «Регионах»")
	var b: WorldStateScript.BuildingState = state.building_at(_tile_arg(cmd))
	if b == null or b.blueprint or b.owner == pid or b.owner < 0:
		return _no("подбросить можно только в чужое здание")
	var p: WorldStateScript.PlayerState = state.players[pid]
	if state.tick_number < p.crate_ready_tick:
		return _no("следующий ящик через %d с" % ceili(float(p.crate_ready_tick - state.tick_number) / float(state.data.tick_rate)))
	var cost: int = int(cfg.get("cost", 300))
	if p.dirty < cost:
		return _no("нужно $%d грязными" % cost)
	p.dirty -= cost
	p.crate_ready_tick = state.tick_number + state.data.tick_rate * int(cfg.get("cooldown_sec", 240))
	var d: WorldStateScript.DistrictState = state.districts[b.district]
	Underworld.add_heat(d, b.owner, float(cfg.get("heat", 40)), "crate")
	state.push_event(b.owner, "crate", {"district": d.name, "building": b.type_id, "x": b.tile.x, "y": b.tile.y})
	state.push_event(pid, "crate_planted", {"district": d.name, "building": b.type_id})
	return {"ok": true}


static func _cmd_set_launder(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	if b == null:
		return _no("здесь нет вашего здания")
	if float(state.data.building_def(b.type_id).get("launder_base_per_min", 0.0)) <= 0.0:
		return _no("через это здание не отмыть")
	b.launder = clampi(_int_arg(cmd, "level", 0), 0, 2)
	b.launder_acc = 0.0
	return {"ok": true, "level": b.launder}
