extends RefCounted
# Validates and applies player intents. Identity (player_id) is set by the server, never by the client.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Underworld = preload("res://src/sim/underworld.gd")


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
		"build_basement":
			return _cmd_build_basement(state, pid, cmd)
		"toggle_basement":
			return _cmd_toggle_basement(state, pid, cmd)
		"burn_basement":
			return _cmd_burn_basement(state, pid, cmd)
		"set_launder":
			return _cmd_set_launder(state, pid, cmd)
		"bribe":
			return Underworld.bribe(state, pid, _int_arg(cmd, "district", -1))
		"buy_truck":
			return _cmd_buy_truck(state, pid)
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
	var reason: String = state.placement_block_reason(type_id, tile, rot)
	if reason != "":
		return reason
	if state.players[pid].money < build_cost(state, type_id, tile, pid):
		return "не хватает денег"
	return ""


# Building price plus the land under every tile of the footprint.
static func build_cost(state: WorldStateScript, type_id: String, tile: Vector2i, pid: int = -1) -> int:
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
	var reason: String = build_block_reason(state, pid, type_id, tile, rot)
	if reason != "":
		return _no(reason)
	var cost: int = build_cost(state, type_id, tile, pid)
	state.players[pid].money -= cost
	state.add_stat(pid, "construction", float(cost))
	var b: WorldStateScript.BuildingState = state.add_building(pid, type_id, tile, rot)
	return {"ok": true, "building_id": b.id}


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
	var refund: int = roundi(float(def.get("cost", 0)) * state.data.bal_f("demolish_refund_ratio"))
	state.players[pid].money += refund
	state.remove_building(b.id) # trucks heading here notice it on arrival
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


# ---------------------------------------------------------------- the underworld

static func basement_block_reason(state: WorldStateScript, pid: int, host: WorldStateScript.BuildingState, type_id: String) -> String:
	if host == null or host.owner != pid or host.is_basement():
		return "здесь нет вашего здания"
	if not state.data.is_basement(type_id):
		return "это не подвал"
	if not (state.data.building_def(type_id).get("hosts", []) as Array).has(host.type_id):
		return "под этим зданием такое не спрятать"
	if host.basement_id >= 0:
		return "подвал уже занят"
	if state.is_sealed(host):
		return "здание опечатано полицией"
	var p: WorldStateScript.PlayerState = state.players[pid]
	if p.money + p.dirty < basement_cost(state, type_id):
		return "не хватает денег"
	return ""


static func basement_cost(state: WorldStateScript, type_id: String) -> int:
	return roundi(float(state.data.building_def(type_id).get("cost", 0)))


# Cash for the cellar: dirty money first (nobody asks for receipts), then clean.
static func _cmd_build_basement(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var host: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	var type_id: String = _str_arg(cmd, "basement_id")
	var reason: String = basement_block_reason(state, pid, host, type_id)
	if reason != "":
		return _no(reason)
	var cost: int = basement_cost(state, type_id)
	var p: WorldStateScript.PlayerState = state.players[pid]
	var from_dirty: int = mini(cost, p.dirty)
	p.dirty -= from_dirty
	p.money -= cost - from_dirty
	state.add_stat(pid, "construction", float(cost - from_dirty))
	var b: WorldStateScript.BuildingState = state.add_basement(host, type_id)
	return {"ok": true, "building_id": b.id}


static func _own_basement_at(state: WorldStateScript, pid: int, cmd: Dictionary) -> WorldStateScript.BuildingState:
	var host: WorldStateScript.BuildingState = _own_building_at(state, pid, cmd)
	if host == null:
		return null
	return state.building(host.basement_id)


static func _cmd_toggle_basement(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_basement_at(state, pid, cmd)
	if b == null:
		return _no("здесь нет вашего подвала")
	b.paused = not b.paused
	return {"ok": true, "paused": b.paused}


# Burn it before the police get in: the cellar, its stock and its crew are gone, nothing to find.
static func _cmd_burn_basement(state: WorldStateScript, pid: int, cmd: Dictionary) -> Dictionary:
	var b: WorldStateScript.BuildingState = _own_basement_at(state, pid, cmd)
	if b == null:
		return _no("здесь нет вашего подвала")
	state.remove_building(b.id)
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
