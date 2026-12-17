extends RefCounted

const WorldStateScript = preload("res://src/sim/world_state.gd")

static func apply_command(state: WorldStateScript, cmd: Dictionary) -> Dictionary:
	if state.match_over:
		return {"ok": false, "reason": "match is over"}
	var player_id: int = _int_arg(cmd, "player_id", -1)
	if player_id < 0 or player_id >= state.players.size():
		return {"ok": false, "reason": "invalid player_id"}

	var player: WorldStateScript.PlayerState = state.players[player_id]
	var action: String = _str_arg(cmd, "action")

	match action:
		"build":
			return _cmd_build(state, player, cmd)
		"toggle_building":
			return _cmd_toggle_building(state, player, cmd)
		"toggle_valve":
			return _cmd_toggle_valve(state, player, cmd)
		"sabotage_vent_steam":
			return _cmd_sabotage_vent_steam(state, player, cmd)
		"bribe":
			return _cmd_bribe(state, player, cmd)
		_:
			return {"ok": false, "reason": "unknown action: " + action}


# Type-safe payload readers: never crash on Array/Dictionary/NaN coming from the network.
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


static func _money_amount(value: Variant) -> int:
	# JSON numbers arrive as float: round instead of truncating 0.5 -> 0.
	return roundi(float(value))


static func _cell_in_bounds(state: WorldStateScript, x: int, y: int) -> bool:
	var width: int = int(state.balance_data.get("grid_width", 12))
	var height: int = int(state.balance_data.get("grid_height", 12))
	return x >= 0 and x < width and y >= 0 and y < height


static func _cmd_build(state: WorldStateScript, player: WorldStateScript.PlayerState, cmd: Dictionary) -> Dictionary:
	var building_id: String = _str_arg(cmd, "building_id")
	if not state.buildings_data.has(building_id):
		return {"ok": false, "reason": "unknown building_id: " + building_id}

	var b_def: Dictionary = state.buildings_data[building_id]
	var required_layer: String = str(b_def.get("layer", "top"))
	var layer_name: String = _str_arg(cmd, "layer")
	if layer_name != required_layer:
		return {"ok": false, "reason": "layer mismatch for building " + building_id}

	var x: int = _int_arg(cmd, "x", -1)
	var y: int = _int_arg(cmd, "y", -1)
	if not _cell_in_bounds(state, x, y):
		return {"ok": false, "reason": "coordinates out of bounds"}

	var grid: Array = player.top_grid if layer_name == "top" else player.bottom_grid
	if str(grid[y][x]) != "":
		return {"ok": false, "reason": "cell already occupied"}
	if state.is_building_sealed(player, layer_name, x, y):
		return {"ok": false, "reason": "cell is sealed"}

	var cost: Dictionary = b_def.get("cost", {})
	for currency in cost.keys():
		var amt: int = _money_amount(cost[currency])
		if currency == "legal_money":
			if player.legal_money < amt:
				return {"ok": false, "reason": "insufficient legal_money"}
		elif currency == "dirty_money":
			if player.dirty_money < amt:
				return {"ok": false, "reason": "insufficient dirty_money"}

	for currency in cost.keys():
		var amt: int = _money_amount(cost[currency])
		if currency == "legal_money":
			player.legal_money -= amt
		elif currency == "dirty_money":
			player.dirty_money -= amt

	grid[y][x] = building_id
	player.disabled_buildings.erase(WorldStateScript.building_key(layer_name, x, y))

	if building_id == "valve":
		player.valve_states[Vector2i(x, y)] = {"open": true, "target_player": (player.player_id + 1) % state.players.size()}

	return {"ok": true}


static func _cmd_toggle_building(state: WorldStateScript, player: WorldStateScript.PlayerState, cmd: Dictionary) -> Dictionary:
	var layer_name: String = _str_arg(cmd, "layer")
	if layer_name != "top" and layer_name != "bottom":
		return {"ok": false, "reason": "invalid layer"}
	var x: int = _int_arg(cmd, "x", -1)
	var y: int = _int_arg(cmd, "y", -1)
	if not _cell_in_bounds(state, x, y):
		return {"ok": false, "reason": "invalid grid coordinates"}
	var grid: Array = player.top_grid if layer_name == "top" else player.bottom_grid
	if str(grid[y][x]) == "":
		return {"ok": false, "reason": "no building at cell"}
	var key: String = WorldStateScript.building_key(layer_name, x, y)
	if player.disabled_buildings.has(key):
		player.disabled_buildings.erase(key)
	else:
		player.disabled_buildings[key] = true
	return {"ok": true, "enabled": not player.disabled_buildings.has(key)}


static func _cmd_toggle_valve(state: WorldStateScript, player: WorldStateScript.PlayerState, cmd: Dictionary) -> Dictionary:
	var x: int = _int_arg(cmd, "x", -1)
	var y: int = _int_arg(cmd, "y", -1)
	if not _cell_in_bounds(state, x, y) or str(player.bottom_grid[y][x]) != "valve":
		return {"ok": false, "reason": "no valve at coordinates"}
	if state.is_building_sealed(player, "bottom", x, y):
		return {"ok": false, "reason": "valve is sealed"}
	var pos: Vector2i = Vector2i(x, y)
	if not player.valve_states.has(pos):
		player.valve_states[pos] = {"open": true, "target_player": (player.player_id + 1) % state.players.size()}
	var v_state: Dictionary = player.valve_states[pos]
	v_state["open"] = not bool(v_state.get("open", true))
	return {"ok": true}


# NOTE: sabotage/bribe effects (cooldowns, delivery to rival, inspector distraction)
# are balance/inspector work and intentionally unchanged here.
static func _cmd_sabotage_vent_steam(state: WorldStateScript, player: WorldStateScript.PlayerState, _cmd: Dictionary) -> Dictionary:
	var cost_dirty: int = _money_amount(state.balance_data.get("sabotage_cost_dirty", 50))
	if player.dirty_money < cost_dirty:
		return {"ok": false, "reason": "insufficient dirty_money for sabotage"}
	player.dirty_money -= cost_dirty
	var transfer: float = float(state.balance_data.get("sabotage_steam_transfer", 15.0))
	player.steam_pressure = maxf(0.0, player.steam_pressure - transfer)
	state.shared_pipe_pressure += transfer
	return {"ok": true}


static func _cmd_bribe(state: WorldStateScript, player: WorldStateScript.PlayerState, _cmd: Dictionary) -> Dictionary:
	var cost_legal: int = _money_amount(state.balance_data.get("bribe_cost_legal", 100))
	if player.legal_money < cost_legal:
		return {"ok": false, "reason": "insufficient legal_money for bribe"}
	player.legal_money -= cost_legal
	var reduction: float = float(state.balance_data.get("bribe_suspicion_reduction", 20.0))
	player.suspicion = maxf(0.0, player.suspicion - reduction)
	return {"ok": true}
