extends RefCounted

const WorldState = preload("res://src/sim/world_state.gd")

static func apply_command(state: WorldState, cmd: Dictionary) -> Dictionary:
	var player_id: int = int(cmd.get("player_id", -1))
	if player_id < 0 or player_id >= state.players.size():
		return {"ok": false, "reason": "invalid player_id"}
		
	var player: WorldState.PlayerState = state.players[player_id]
	var action: String = str(cmd.get("action", ""))
	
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

static func _cmd_build(state: WorldState, player: WorldState.PlayerState, cmd: Dictionary) -> Dictionary:
	var building_id: String = str(cmd.get("building_id", ""))
	if not state.buildings_data.has(building_id):
		return {"ok": false, "reason": "unknown building_id: " + building_id}
		
	var b_def: Dictionary = state.buildings_data[building_id]
	var required_layer: String = str(b_def.get("layer", "top"))
	var layer: String = str(cmd.get("layer", ""))
	if layer != required_layer:
		return {"ok": false, "reason": "layer mismatch for building " + building_id}
		
	var x: int = int(cmd.get("x", -1))
	var y: int = int(cmd.get("y", -1))
	var width: int = int(state.balance_data.get("grid_width", 12))
	var height: int = int(state.balance_data.get("grid_height", 12))
	if x < 0 or x >= width or y < 0 or y >= height:
		return {"ok": false, "reason": "coordinates out of bounds"}
		
	var grid: Array = player.top_grid if layer == "top" else player.bottom_grid
	if str(grid[y][x]) != "":
		return {"ok": false, "reason": "cell already occupied"}
		
	var cost: Dictionary = b_def.get("cost", {})
	for currency in cost.keys():
		var amt: int = int(cost[currency])
		if currency == "legal_money":
			if player.legal_money < amt:
				return {"ok": false, "reason": "insufficient legal_money"}
		elif currency == "dirty_money":
			if player.dirty_money < amt:
				return {"ok": false, "reason": "insufficient dirty_money"}
				
	# Deduct cost
	for currency in cost.keys():
		var amt: int = int(cost[currency])
		if currency == "legal_money":
			player.legal_money -= amt
		elif currency == "dirty_money":
			player.dirty_money -= amt
			
	grid[y][x] = building_id
	
	if building_id == "valve":
		player.valve_states[Vector2i(x, y)] = {"open": true, "target_player": (player.player_id + 1) % 2}
		
	return {"ok": true}

static func _cmd_toggle_building(state: WorldState, player: WorldState.PlayerState, cmd: Dictionary) -> Dictionary:
	var layer: String = str(cmd.get("layer", ""))
	var x: int = int(cmd.get("x", -1))
	var y: int = int(cmd.get("y", -1))
	var grid: Array = player.top_grid if layer == "top" else (player.bottom_grid if layer == "bottom" else [])
	if grid.is_empty() or x < 0 or x >= grid[0].size() or y < 0 or y >= grid.size():
		return {"ok": false, "reason": "invalid grid coordinates"}
	var building_id: String = str(grid[y][x])
	if building_id == "":
		return {"ok": false, "reason": "no building at cell"}
	return {"ok": true}

static func _cmd_toggle_valve(state: WorldState, player: WorldState.PlayerState, cmd: Dictionary) -> Dictionary:
	var x: int = int(cmd.get("x", -1))
	var y: int = int(cmd.get("y", -1))
	var pos: Vector2i = Vector2i(x, y)
	if not player.valve_states.has(pos):
		return {"ok": false, "reason": "no valve at coordinates"}
	var v_state: Dictionary = player.valve_states[pos]
	v_state["open"] = not bool(v_state.get("open", true))
	return {"ok": true}

static func _cmd_sabotage_vent_steam(state: WorldState, player: WorldState.PlayerState, cmd: Dictionary) -> Dictionary:
	var cost_dirty: int = int(state.balance_data.get("sabotage_cost_dirty", 50))
	if player.dirty_money < cost_dirty:
		return {"ok": false, "reason": "insufficient dirty_money for sabotage"}
	player.dirty_money -= cost_dirty
	var transfer: float = float(state.balance_data.get("sabotage_steam_transfer", 15.0))
	player.steam_pressure = max(0.0, player.steam_pressure - transfer)
	state.shared_pipe_pressure += transfer
	return {"ok": true}

static func _cmd_bribe(state: WorldState, player: WorldState.PlayerState, cmd: Dictionary) -> Dictionary:
	var cost_legal: int = int(state.balance_data.get("bribe_cost_legal", 100))
	if player.legal_money < cost_legal:
		return {"ok": false, "reason": "insufficient legal_money for bribe"}
	player.legal_money -= cost_legal
	var reduction: float = float(state.balance_data.get("bribe_suspicion_reduction", 20.0))
	player.suspicion = max(0.0, player.suspicion - reduction)
	return {"ok": true}
