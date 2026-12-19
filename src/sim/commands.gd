extends RefCounted
# Validates and applies player intents. Identity (player_id) is set by the server, never by the client.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Underworld = preload("res://src/sim/underworld.gd")
const Regions = preload("res://src/sim/regions.gd")


static func apply_command(state: WorldStateScript, cmd: Dictionary) -> Dictionary:
	var pid: int = _int_arg(cmd, "player_id", -1)
	if not state.is_valid_player(pid):
		return _no("invalid player")
	match _str_arg(cmd, "action"):
		"build":
			return _cmd_build(state, pid, cmd)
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
	var halls: Array = Regions.halls_of_state(state)
	if not Regions.has_town(halls, pid):
		return "сначала основайте город: поставьте ратушу"
	var rect: Rect2i = state.map.footprint(tile, state.data.building_size(type_id), rot)
	var reason: String = Regions.site_reason(state.map, state.data, halls, pid, type_id, rect, rot)
	if reason != "":
		return reason
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			if state.tile_to_building.has(Vector2i(x, y)):
				return "участок занят"
	if not pay:
		return ""
	if state.players[pid].money < build_cost(state, type_id, tile, pid):
		return "не хватает денег"
	return Regions.materials_reason(state, pid, state.map.district_at(tile), state.data.materials_of(type_id))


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
		if str(state.data.building_def(type_id).get("hall", "")) != "":
			return _no("ратушу проектом не поставить")
		var why: String = _region_build_reason(state, pid, type_id, tile, rot, false)
		if why != "":
			return _no(why)
		var bp: WorldStateScript.BuildingState = state.add_building(pid, type_id, tile, rot)
		bp.blueprint = true
		return {"ok": true, "building_id": bp.id, "blueprint": true}
	var reason: String = build_block_reason(state, pid, type_id, tile, rot)
	if reason != "":
		return _no(reason)
	var cost: int = build_cost(state, type_id, tile, pid)
	state.players[pid].money -= cost
	state.add_stat(pid, "construction", float(cost))
	if state.is_regions():
		Regions.take(state, pid, state.map.district_at(tile), state.data.materials_of(type_id))
	var b: WorldStateScript.BuildingState = state.add_building(pid, type_id, tile, rot)
	if state.is_regions() and Regions.is_house(state, b):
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
			break
		var cost: int = Regions.road_tile_cost(state.data, state.map, t)
		if state.players[pid].money < cost:
			last_reason = "не хватает денег"
			break
		state.players[pid].money -= cost
		state.add_stat(pid, "construction", float(cost))
		state.map.set_road(t, pid)
		bricks_used += Regions.road_tile_bricks(state.data, state.map, t)
		laid += 1
	if bricks_used > 0:
		Regions.take(state, pid, region, {"brick": bricks_used})
	if laid == 0:
		return _no(last_reason)
	Regions.refresh_access(state)
	return {"ok": true, "laid": laid}


static func _cmd_demolish_road(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	if not state.is_regions():
		return _no("городские улицы не сносят")
	var t: Vector2i = _tile_arg(cmd)
	if not state.map.is_road(t) or state.map.road_owner_at(t) != pid:
		return _no("здесь нет вашей дороги")
	state.map.set_road(t, -1)
	Regions.refresh_access(state)
	return {"ok": true}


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
	var done: int = 0
	var last: String = "проектов нет"
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != pid or not b.blueprint or (only != null and b != only):
			continue
		var cost: int = build_cost(state, b.type_id, b.tile, pid)
		if state.players[pid].money < cost:
			last = "не хватает денег"
			continue
		var why: String = Regions.materials_reason(state, pid, b.district, state.data.materials_of(b.type_id))
		if why != "":
			last = why
			continue
		state.players[pid].money -= cost
		state.add_stat(pid, "construction", float(cost))
		Regions.take(state, pid, b.district, state.data.materials_of(b.type_id))
		b.blueprint = false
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
	var refund: int = 0 if b.blueprint else roundi(float(def.get("cost", 0)) * state.data.bal_f("demolish_refund_ratio"))
	state.players[pid].money += refund
	state.remove_building(b.id) # trucks heading here notice it on arrival
	if state.is_regions():
		Regions.refresh_access(state)
	return {"ok": true, "refund": refund}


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
	var target: int = mini(_int_arg(cmd, "target", 0), state.data.storage_of(dst.type_id))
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
