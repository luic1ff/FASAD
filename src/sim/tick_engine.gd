extends RefCounted

const WorldStateScript = preload("res://src/sim/world_state.gd")

static func tick(state: WorldStateScript) -> void:
	if state.match_over or state.players.is_empty():
		return
	state.tick_number += 1
	state.purge_expired_seals()

	var damping: float = float(state.balance_data.get("steam_damping_factor", 0.95))
	var max_pressure: float = float(state.balance_data.get("max_steam_pressure", 100.0))
	var max_suspicion: float = float(state.balance_data.get("max_suspicion", 100.0))
	var threshold: float = float(state.balance_data.get("audit_suspicion_threshold", 80.0))
	var fine: int = roundi(float(state.balance_data.get("audit_fine_legal", 300)))
	var reset_suspicion: float = float(state.balance_data.get("audit_suspicion_reset", 20.0))

	for p_var in state.players:
		var p: WorldStateScript.PlayerState = p_var
		_process_player_buildings(state, p)

		var steam_gen: float = 0.0
		var steam_exhaust: float = 0.0
		var alibi_total: float = 0.0
		var suspicion_reduction_total: float = 0.0

		for y in range(p.bottom_grid.size()):
			var row: Array = p.bottom_grid[y]
			for x in range(row.size()):
				var b_id: String = str(row[x])
				if b_id != "" and state.buildings_data.has(b_id) and state.is_building_active(p, "bottom", x, y):
					var b_def: Dictionary = state.buildings_data[b_id]
					if b_def.has("steam_generation"):
						steam_gen += float(b_def["steam_generation"])

		for y in range(p.top_grid.size()):
			var row: Array = p.top_grid[y]
			for x in range(row.size()):
				var b_id: String = str(row[x])
				if b_id != "" and state.buildings_data.has(b_id) and state.is_building_active(p, "top", x, y):
					var b_def: Dictionary = state.buildings_data[b_id]
					if b_def.has("steam_exhaust"):
						steam_exhaust += float(b_def["steam_exhaust"])
					if b_def.has("alibi_gain"):
						alibi_total += float(b_def["alibi_gain"])
					if b_def.has("suspicion_reduction"):
						suspicion_reduction_total += float(b_def["suspicion_reduction"])

		p.alibi_total = alibi_total
		p.steam_pressure = p.steam_pressure * damping + steam_gen - steam_exhaust
		if not is_finite(p.steam_pressure):
			p.steam_pressure = 0.0
		p.steam_pressure = clampf(p.steam_pressure, 0.0, max_pressure)

		var net_steam_exposure: float = maxf(0.0, p.steam_pressure - alibi_total)
		var susp_gain: float = net_steam_exposure * float(state.balance_data.get("suspicion_gain_rate", 0.1))
		p.suspicion += susp_gain - suspicion_reduction_total
		if not is_finite(p.suspicion):
			p.suspicion = 0.0
		p.suspicion = clampf(p.suspicion, 0.0, max_suspicion)

	state.inspector_timer -= 1
	if state.inspector_timer <= 0:
		state.inspector_timer = maxi(1, int(state.balance_data.get("inspector_interval_ticks", 60)))
		state.inspector_active = true
		state.inspector_target_player = (state.inspector_target_player + 1) % state.players.size()

		var audited_player: WorldStateScript.PlayerState = state.players[state.inspector_target_player]
		if audited_player.suspicion >= threshold:
			audited_player.legal_money = maxi(0, audited_player.legal_money - fine)
			audited_player.suspicion = reset_suspicion
			audited_player.failed_audits += 1

	_evaluate_match_end(state)

static func _evaluate_match_end(state: WorldStateScript) -> void:
	if state.players.size() < 2:
		return
	var p0: WorldStateScript.PlayerState = state.players[0]
	var p1: WorldStateScript.PlayerState = state.players[1]
	var max_audits: int = int(state.balance_data.get("max_failed_audits", 3))
	var target_cap: int = int(state.balance_data.get("target_total_capital", 12000))

	if p0.failed_audits >= max_audits or p1.failed_audits >= max_audits:
		state.match_over = true
		state.match_end_reason = "audit_limit"
		if p0.failed_audits >= max_audits and p1.failed_audits >= max_audits:
			state.winner_player_id = -1
		elif p0.failed_audits >= max_audits:
			state.winner_player_id = 1
		else:
			state.winner_player_id = 0
		return

	var cap0: int = p0.legal_money + p0.dirty_money
	var cap1: int = p1.legal_money + p1.dirty_money
	if cap0 >= target_cap or cap1 >= target_cap:
		state.match_over = true
		state.match_end_reason = "target_capital"
		if cap0 > cap1:
			state.winner_player_id = 0
		elif cap1 > cap0:
			state.winner_player_id = 1
		else:
			state.winner_player_id = -1
		return

	state.match_remaining_ticks = maxi(0, state.match_remaining_ticks - 1)
	if state.match_remaining_ticks <= 0:
		state.match_over = true
		state.match_end_reason = "time_up"
		if cap0 > cap1:
			state.winner_player_id = 0
		elif cap1 > cap0:
			state.winner_player_id = 1
		else:
			state.winner_player_id = -1

static func _process_player_buildings(state: WorldStateScript, p: WorldStateScript.PlayerState) -> void:
	for layer_name in ["top", "bottom"]:
		var grid: Array = p.top_grid if layer_name == "top" else p.bottom_grid
		for y in range(grid.size()):
			var row: Array = grid[y]
			for x in range(row.size()):
				var b_id: String = str(row[x])
				if b_id == "" or not state.buildings_data.has(b_id):
					continue
				var b_def: Dictionary = state.buildings_data[b_id]
				# Upkeep is paid even while switched off or sealed.
				var upkeep: Dictionary = b_def.get("upkeep", {})
				for currency in upkeep.keys():
					var amt: int = roundi(float(upkeep[currency]))
					if currency == "legal_money":
						p.legal_money = maxi(0, p.legal_money - amt)
					elif currency == "dirty_money":
						p.dirty_money = maxi(0, p.dirty_money - amt)

				if not state.is_building_active(p, layer_name, x, y):
					continue
				if b_def.has("recipe_id"):
					var r_id: String = str(b_def["recipe_id"])
					if state.recipes_data.has(r_id):
						var r_def: Dictionary = state.recipes_data[r_id]
						var outputs: Dictionary = r_def.get("outputs", {})
						for out_curr in outputs.keys():
							var out_amt: int = roundi(float(outputs[out_curr]))
							if out_curr == "legal_money":
								p.legal_money += out_amt
							elif out_curr == "dirty_money":
								p.dirty_money += out_amt
