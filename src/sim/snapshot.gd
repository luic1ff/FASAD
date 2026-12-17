extends RefCounted

const WorldStateScript = preload("res://src/sim/world_state.gd")

# Keys allowed in a rival's block. Anything else is a fog-of-war leak.
const RIVAL_KEYS: Array[String] = ["player_id", "top_grid", "visible_vents"]

static func build_snapshot(state: WorldStateScript, player_id: int) -> Dictionary:
	var snapshot: Dictionary = {}
	snapshot["tick_number"] = state.tick_number
	snapshot["inspector_active"] = state.inspector_active
	snapshot["inspector_timer"] = state.inspector_timer
	snapshot["inspector_target_player"] = state.inspector_target_player
	snapshot["match_over"] = state.match_over
	snapshot["winner_player_id"] = state.winner_player_id
	snapshot["match_end_reason"] = state.match_end_reason
	snapshot["match_remaining_ticks"] = state.match_remaining_ticks
	snapshot["max_failed_audits"] = int(state.balance_data.get("max_failed_audits", 3))
	snapshot["target_total_capital"] = int(state.balance_data.get("target_total_capital", 12000))
	snapshot["visible_steam_levels"] = _steam_level_count(state)
	# shared_pipe_pressure is NOT sent: it is fed only by sabotage and reveals rival dirty spending.

	var players_snap: Array = []
	for i in range(state.players.size()):
		var p: WorldStateScript.PlayerState = state.players[i]
		var p_snap: Dictionary = {}
		p_snap["player_id"] = p.player_id
		p_snap["top_grid"] = _deep_copy_grid(p.top_grid)
		p_snap["visible_vents"] = _visible_vents(state, p)

		if i == player_id:
			p_snap["legal_money"] = p.legal_money
			p_snap["dirty_money"] = p.dirty_money
			p_snap["suspicion"] = p.suspicion
			p_snap["steam_pressure"] = p.steam_pressure
			p_snap["alibi_total"] = p.alibi_total
			p_snap["failed_audits"] = p.failed_audits
			p_snap["bottom_grid"] = _deep_copy_grid(p.bottom_grid)
			p_snap["valve_states"] = _valve_states_to_array(p)
			p_snap["disabled_buildings"] = _dict_keys_as_strings(p.disabled_buildings)
			p_snap["sealed_buildings"] = _dict_keys_as_strings(p.sealed_buildings)

		players_snap.append(p_snap)

	snapshot["players"] = players_snap
	return snapshot


static func _steam_level_count(state: WorldStateScript) -> int:
	return maxi(1, int(state.balance_data.get("fog_visible_steam_levels", 3)))


# Public plume per vent_shaft, quantized to a few levels so the exact
# steam_pressure of the rival cannot be reconstructed from the snapshot.
static func _visible_vents(state: WorldStateScript, p: WorldStateScript.PlayerState) -> Array:
	var vents: Array = []
	var max_pressure: float = maxf(0.001, float(state.balance_data.get("max_steam_pressure", 100.0)))
	var levels: int = _steam_level_count(state)
	var ratio: float = clampf(p.steam_pressure / max_pressure, 0.0, 1.0)
	var level: int = clampi(ceili(ratio * float(levels)), 0, levels)
	for y in range(p.top_grid.size()):
		var row: Array = p.top_grid[y]
		for x in range(row.size()):
			if str(row[x]) != "vent_shaft":
				continue
			var vent_level: int = level if state.is_building_active(p, "top", x, y) else 0
			vents.append({"x": x, "y": y, "level": vent_level})
	return vents


static func _valve_states_to_array(p: WorldStateScript.PlayerState) -> Array:
	var out: Array = []
	for pos_var in p.valve_states.keys():
		var pos: Vector2i = pos_var
		var v_state: Dictionary = p.valve_states[pos_var]
		out.append({"x": pos.x, "y": pos.y, "open": bool(v_state.get("open", true))})
	return out


static func _dict_keys_as_strings(dict: Dictionary) -> Array:
	var out: Array = []
	for k in dict.keys():
		out.append(str(k))
	return out


static func _deep_copy_grid(grid: Array) -> Array:
	var copy: Array = []
	for row in grid:
		var new_row: Array = []
		for cell in row:
			new_row.append(str(cell))
		copy.append(new_row)
	return copy
