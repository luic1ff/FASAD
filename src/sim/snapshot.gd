extends RefCounted

const WorldState = preload("res://src/sim/world_state.gd")

static func build_snapshot(state: WorldState, player_id: int) -> Dictionary:
	var snapshot: Dictionary = {}
	snapshot["tick_number"] = state.tick_number
	snapshot["shared_pipe_pressure"] = state.shared_pipe_pressure
	snapshot["inspector_active"] = state.inspector_active
	snapshot["inspector_timer"] = state.inspector_timer
	snapshot["inspector_target_player"] = state.inspector_target_player
	
	var players_snap: Array = []
	for i in range(state.players.size()):
		var p: WorldState.PlayerState = state.players[i]
		var p_snap: Dictionary = {}
		p_snap["player_id"] = p.player_id
		
		if i == player_id:
			p_snap["legal_money"] = p.legal_money
			p_snap["dirty_money"] = p.dirty_money
			p_snap["suspicion"] = p.suspicion
			p_snap["steam_pressure"] = p.steam_pressure
			p_snap["top_grid"] = _deep_copy_grid(p.top_grid)
			p_snap["bottom_grid"] = _deep_copy_grid(p.bottom_grid)
			p_snap["valve_states"] = p.valve_states.duplicate(true)
		else:
			p_snap["steam_pressure"] = p.steam_pressure
			p_snap["top_grid"] = _deep_copy_grid(p.top_grid)
			
		players_snap.append(p_snap)
		
	snapshot["players"] = players_snap
	return snapshot

static func _deep_copy_grid(grid: Array) -> Array:
	var copy: Array = []
	for row in grid:
		var new_row: Array = []
		for cell in row:
			new_row.append(cell)
		copy.append(new_row)
	return copy
