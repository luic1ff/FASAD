extends RefCounted

const WorldState = preload("res://src/sim/world_state.gd")

static func tick(state: WorldState) -> void:
	state.tick_number += 1
	
	var damping: float = float(state.balance_data.get("steam_damping_factor", 0.95))
	var max_pressure: float = float(state.balance_data.get("max_steam_pressure", 100.0))
	var max_suspicion: float = float(state.balance_data.get("max_suspicion", 100.0))
	var threshold: float = float(state.balance_data.get("audit_suspicion_threshold", 80.0))
	var fine: int = int(state.balance_data.get("audit_fine_legal", 300))
	var reset_suspicion: float = float(state.balance_data.get("audit_suspicion_reset", 20.0))
	
	for p in state.players:
		_process_player_buildings(state, p)
		
		var steam_gen: float = 0.0
		var steam_exhaust: float = 0.0
		var alibi_total: float = 0.0
		var suspicion_reduction_total: float = 0.0
		
		for y in range(p.bottom_grid.size()):
			var row: Array = p.bottom_grid[y]
			for x in range(row.size()):
				var b_id: String = str(row[x])
				if b_id != "" and state.buildings_data.has(b_id):
					var b_def: Dictionary = state.buildings_data[b_id]
					if b_def.has("steam_generation"):
						steam_gen += float(b_def["steam_generation"])
						
		for y in range(p.top_grid.size()):
			var row: Array = p.top_grid[y]
			for x in range(row.size()):
				var b_id: String = str(row[x])
				if b_id != "" and state.buildings_data.has(b_id):
					var b_def: Dictionary = state.buildings_data[b_id]
					if b_def.has("steam_exhaust"):
						steam_exhaust += float(b_def["steam_exhaust"])
					if b_def.has("alibi_gain"):
						alibi_total += float(b_def["alibi_gain"])
					if b_def.has("suspicion_reduction"):
						suspicion_reduction_total += float(b_def["suspicion_reduction"])
						
		p.steam_pressure = p.steam_pressure * damping + steam_gen - steam_exhaust
		p.steam_pressure = clamp(p.steam_pressure, 0.0, max_pressure)
		if is_nan(p.steam_pressure) or is_inf(p.steam_pressure):
			p.steam_pressure = 0.0
			
		var net_steam_exposure: float = max(0.0, p.steam_pressure - alibi_total)
		var susp_gain: float = net_steam_exposure * float(state.balance_data.get("suspicion_gain_rate", 0.1))
		p.suspicion += susp_gain - suspicion_reduction_total
		p.suspicion = clamp(p.suspicion, 0.0, max_suspicion)
		if is_nan(p.suspicion) or is_inf(p.suspicion):
			p.suspicion = 0.0
			
	state.inspector_timer -= 1
	if state.inspector_timer <= 0:
		state.inspector_timer = int(state.balance_data.get("inspector_interval_ticks", 60))
		state.inspector_active = true
		state.inspector_target_player = (state.inspector_target_player + 1) % state.players.size()
		
		var audited_player: WorldState.PlayerState = state.players[state.inspector_target_player]
		if audited_player.suspicion >= threshold:
			audited_player.legal_money = max(0, audited_player.legal_money - fine)
			audited_player.suspicion = reset_suspicion

static func _process_player_buildings(state: WorldState, p: WorldState.PlayerState) -> void:
	for layer_name in ["top", "bottom"]:
		var grid: Array = p.top_grid if layer_name == "top" else p.bottom_grid
		for y in range(grid.size()):
			var row: Array = grid[y]
			for x in range(row.size()):
				var b_id: String = str(row[x])
				if b_id != "" and state.buildings_data.has(b_id):
					var b_def: Dictionary = state.buildings_data[b_id]
					var upkeep: Dictionary = b_def.get("upkeep", {})
					for currency in upkeep.keys():
						var amt: int = int(upkeep[currency])
						if currency == "legal_money":
							p.legal_money = max(0, p.legal_money - amt)
						elif currency == "dirty_money":
							p.dirty_money = max(0, p.dirty_money - amt)
							
					if b_def.has("recipe_id"):
						var r_id: String = str(b_def["recipe_id"])
						if state.recipes_data.has(r_id):
							var r_def: Dictionary = state.recipes_data[r_id]
							var outputs: Dictionary = r_def.get("outputs", {})
							for out_curr in outputs.keys():
								var out_amt: int = int(outputs[out_curr])
								if out_curr == "legal_money":
									p.legal_money += out_amt
								elif out_curr == "dirty_money":
									p.dirty_money += out_amt
