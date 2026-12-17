extends RefCounted

const WorldStateScript = preload("res://src/sim/world_state.gd")


static func tick_inspector(state: WorldStateScript) -> void:
	var insp: WorldStateScript.InspectorState = state.inspector
	if insp == null:
		return

	var width: int = int(state.balance_data.get("grid_width", 12))
	var height: int = int(state.balance_data.get("grid_height", 12))
	var inv_threshold: float = float(state.balance_data.get("inspector_investigate_threshold", 25.0))
	var inspect_ticks: int = maxi(1, int(state.balance_data.get("inspector_inspect_ticks", 16)))
	var raid_threshold: float = float(state.balance_data.get("inspector_raid_threshold", 35.0))
	var raid_seal_ticks: int = maxi(1, int(state.balance_data.get("inspector_raid_seal_ticks", 40)))
	var distract_ticks: int = maxi(1, int(state.balance_data.get("inspector_distract_ticks", 30)))
	var patrol_speed: float = float(state.balance_data.get("inspector_patrol_speed", 0.35))
	var inv_speed: float = float(state.balance_data.get("inspector_investigate_speed", 0.65))

	# Keep legacy fields synchronized for compatibility
	state.inspector_active = true
	state.inspector_target_player = insp.target_player
	state.inspector_timer = maxi(0, insp.state_timer)

	match insp.state:
		"PATROL":
			# Strict Fog of War: ONLY read public heat_grid (never bottom_grid)
			var hottest: Dictionary = _find_hottest_cell(state, width, height)
			if float(hottest["heat"]) >= inv_threshold:
				insp.state = "INVESTIGATE"
				insp.target_player = int(hottest["player_id"])
				insp.target_x = int(hottest["x"])
				insp.target_y = int(hottest["y"])
				var r: String = str(hottest["reason"])
				insp.reason = r if r != "" else "steam_leak"
				insp.progress = 0.0
				return

			var pois: Array = _collect_patrol_pois(state, width, height)
			if pois.is_empty():
				var interval: int = maxi(1, int(state.balance_data.get("inspector_interval_ticks", 60)))
				insp.target_player = floori(float(state.tick_number) / float(interval)) % maxi(1, state.players.size())
				insp.target_x = int(float(width) * 0.5)
				insp.target_y = int(float(height) * 0.5)
			else:
				var poi: Dictionary = pois[insp.patrol_index % pois.size()]
				insp.target_player = int(poi["player_id"])
				insp.target_x = int(poi["x"])
				insp.target_y = int(poi["y"])

			insp.reason = "patrol"
			var arrived: bool = _move_toward_target(insp, patrol_speed, width)
			insp.progress = 0.0
			if arrived:
				insp.patrol_index = (insp.patrol_index + 1) % maxi(1, pois.size())

		"INVESTIGATE":
			var hottest_now: Dictionary = _find_hottest_cell(state, width, height)
			var cur_heat: float = _get_heat(state, insp.target_player, insp.target_x, insp.target_y)
			if float(hottest_now["heat"]) > cur_heat + 15.0 and float(hottest_now["heat"]) >= inv_threshold:
				insp.target_player = int(hottest_now["player_id"])
				insp.target_x = int(hottest_now["x"])
				insp.target_y = int(hottest_now["y"])
				var r2: String = str(hottest_now["reason"])
				insp.reason = r2 if r2 != "" else "steam_leak"

			var dist: float = _distance_to_target(insp)
			insp.progress = clampf(1.0 - dist / float(maxi(width, height)), 0.0, 1.0)
			if _move_toward_target(insp, inv_speed, width):
				insp.state = "INSPECT"
				insp.state_timer = inspect_ticks
				insp.evidence_score = 0.0
				insp.progress = 0.0

		"INSPECT":
			insp.state_timer -= 1
			insp.evidence_score += _scan_area_evidence(state, insp.target_player, insp.target_x, insp.target_y, width, height) / float(inspect_ticks)
			insp.progress = clampf(1.0 - float(insp.state_timer) / float(inspect_ticks), 0.0, 1.0)

			if insp.state_timer <= 0:
				if insp.evidence_score >= raid_threshold:
					insp.state = "RAID"
					insp.state_timer = raid_seal_ticks
					insp.reason = "raid"
					insp.progress = 0.0
					_execute_raid(state, insp.target_player, insp.target_x, insp.target_y, width, height, raid_seal_ticks)
				else:
					_cool_area(state, insp.target_player, insp.target_x, insp.target_y, width, height, 0.4)
					insp.state = "PATROL"
					insp.reason = "patrol"
					insp.progress = 0.0

		"RAID":
			insp.state_timer -= 1
			insp.progress = clampf(1.0 - float(insp.state_timer) / float(raid_seal_ticks), 0.0, 1.0)
			if insp.state_timer <= 0:
				insp.state = "PATROL"
				insp.reason = "patrol"
				insp.progress = 0.0

		"DISTRACTED":
			insp.state_timer -= 1
			insp.reason = "bribed"
			insp.progress = clampf(1.0 - float(insp.state_timer) / float(distract_ticks), 0.0, 1.0)
			_move_toward_target(insp, patrol_speed * 0.6, width)
			if insp.state_timer <= 0:
				insp.state = "PATROL"
				insp.reason = "patrol"
				insp.progress = 0.0


static func distract_by_bribe(state: WorldStateScript, bribing_player_id: int) -> void:
	var insp: WorldStateScript.InspectorState = state.inspector
	if insp == null or state.players.is_empty():
		return
	var other_pid: int = (bribing_player_id + 1) % state.players.size()
	var width: int = int(state.balance_data.get("grid_width", 12))
	var height: int = int(state.balance_data.get("grid_height", 12))
	var distract_ticks: int = maxi(1, int(state.balance_data.get("inspector_distract_ticks", 30)))

	# Lower heat in bribing player's district
	if bribing_player_id >= 0 and bribing_player_id < state.heat_grid.size():
		for y in range(height):
			for x in range(width):
				state.heat_grid[bribing_player_id][y][x] = float(state.heat_grid[bribing_player_id][y][x]) * 0.45

	insp.state = "DISTRACTED"
	insp.state_timer = distract_ticks
	insp.player_id = other_pid
	insp.target_player = other_pid
	insp.target_x = int(float(width) * 0.5)
	insp.target_y = int(float(height) * 0.5)
	insp.reason = "bribed"
	insp.progress = 0.0


static func _find_hottest_cell(state: WorldStateScript, width: int, height: int) -> Dictionary:
	var best_heat: float = -1.0
	var best_pid: int = 0
	var best_x: int = 0
	var best_y: int = 0
	var best_reason: String = "patrol"

	for pid in range(state.heat_grid.size()):
		var grid: Array = state.heat_grid[pid]
		var rgrid: Array = state.heat_reason_grid[pid]
		for y in range(height):
			var row: Array = grid[y]
			var rrow: Array = rgrid[y]
			for x in range(width):
				var h: float = float(row[x])
				if h > best_heat:
					best_heat = h
					best_pid = pid
					best_x = x
					best_y = y
					best_reason = str(rrow[x])

	return {
		"heat": best_heat,
		"player_id": best_pid,
		"x": best_x,
		"y": best_y,
		"reason": best_reason
	}


static func _collect_patrol_pois(state: WorldStateScript, width: int, height: int) -> Array:
	var district_heat: Array[float] = [0.0, 0.0]
	for pid in range(mini(2, state.heat_grid.size())):
		var total: float = 0.0
		for y in range(height):
			for x in range(width):
				total += float(state.heat_grid[pid][y][x])
		district_heat[pid] = total

	var first_pid: int = 0 if district_heat[0] >= district_heat[1] else 1
	var order: Array[int] = [first_pid, (first_pid + 1) % 2]
	var pois: Array = []

	for pid in order:
		if pid >= state.players.size():
			continue
		var p: WorldStateScript.PlayerState = state.players[pid]
		for y in range(height):
			for x in range(width):
				var b_id: String = str(p.top_grid[y][x])
				if b_id == "bakery" or b_id == "jazz_club" or b_id == "vent_shaft":
					pois.append({"player_id": pid, "x": x, "y": y})
	return pois


static func _move_toward_target(insp: WorldStateScript.InspectorState, speed: float, width: int) -> bool:
	if insp.player_id != insp.target_player:
		# Cross between districts smoothly via nearest edge
		var bridge_x: float = float(width - 1) if insp.player_id == 0 else 0.0
		var dx_b: float = bridge_x - insp.x
		var dy_b: float = float(insp.target_y) - insp.y
		var d_b: float = sqrt(dx_b * dx_b + dy_b * dy_b)
		if d_b <= speed:
			insp.player_id = insp.target_player
			insp.x = 0.0 if insp.player_id == 1 else float(width - 1)
			insp.y = float(insp.target_y)
		elif d_b > 0.001:
			insp.x += (dx_b / d_b) * speed
			insp.y += (dy_b / d_b) * speed
			insp.facing = atan2(-dx_b, -dy_b)
		return false

	var dx: float = float(insp.target_x) - insp.x
	var dy: float = float(insp.target_y) - insp.y
	var dist: float = sqrt(dx * dx + dy * dy)
	if dist <= maxf(0.35, speed):
		insp.x = float(insp.target_x)
		insp.y = float(insp.target_y)
		return true

	insp.x += (dx / dist) * speed
	insp.y += (dy / dist) * speed
	insp.facing = atan2(-dx, -dy)
	return false


static func _distance_to_target(insp: WorldStateScript.InspectorState) -> float:
	var dx: float = float(insp.target_x) - insp.x
	var dy: float = float(insp.target_y) - insp.y
	var dist: float = sqrt(dx * dx + dy * dy)
	if insp.player_id != insp.target_player:
		dist += 4.0
	return dist


static func _scan_area_evidence(state: WorldStateScript, pid: int, cx: int, cy: int, width: int, height: int) -> float:
	if pid < 0 or pid >= state.players.size():
		return 0.0
	var p: WorldStateScript.PlayerState = state.players[pid]
	var evidence: float = 0.0

	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var nx: int = cx + dx
			var ny: int = cy + dy
			if nx < 0 or nx >= width or ny < 0 or ny >= height:
				continue

			# Real underground activity (only visible during active INSPECT!)
			var b_bot: String = str(p.bottom_grid[ny][nx])
			if b_bot != "" and not state.is_building_sealed(p, "bottom", nx, ny):
				if b_bot == "still":
					evidence += 28.0
				elif b_bot == "valve":
					evidence += 14.0
				elif b_bot == "stash":
					evidence += 10.0

			# Residual visible steam, anomaly, and heat
			evidence += float(p.visible_vent_steam_grid[ny][nx]) * 0.8
			evidence += float(p.surface_anomalies[ny][nx]) * 0.7
			evidence += float(state.heat_grid[pid][ny][nx]) * 0.35

			# Local alibi masks evidence
			evidence -= float(p.local_alibi_grid[ny][nx]) * 0.45

	return maxf(0.0, evidence)


static func _execute_raid(state: WorldStateScript, pid: int, cx: int, cy: int, width: int, height: int, seal_ticks: int) -> void:
	if pid < 0 or pid >= state.players.size():
		return
	var p: WorldStateScript.PlayerState = state.players[pid]
	var sealed_any: bool = false

	# Prefer sealing underground building first in 3x3
	for layer in ["bottom", "top"]:
		if sealed_any:
			break
		var grid: Array = p.bottom_grid if layer == "bottom" else p.top_grid
		for dy in range(-1, 2):
			if sealed_any:
				break
			for dx in range(-1, 2):
				var nx: int = cx + dx
				var ny: int = cy + dy
				if nx < 0 or nx >= width or ny < 0 or ny >= height:
					continue
				var b_id: String = str(grid[ny][nx])
				if b_id != "" and not state.is_building_sealed(p, layer, nx, ny):
					var key: String = "%s:%d,%d" % [layer, nx, ny]
					p.sealed_buildings[key] = state.tick_number + seal_ticks
					sealed_any = true
					break

	# Confiscate portion of dirty money
	var ratio: float = float(state.balance_data.get("raid_confiscation_ratio", 0.35))
	var confiscated: int = int(floor(float(p.dirty_money) * ratio))
	p.dirty_money = maxi(0, p.dirty_money - confiscated)
	p.failed_audits += 1
	p.suspicion = float(state.balance_data.get("audit_suspicion_reset", 20.0))
	_cool_area(state, pid, cx, cy, width, height, 0.2)


static func _cool_area(state: WorldStateScript, pid: int, cx: int, cy: int, width: int, height: int, factor: float) -> void:
	if pid < 0 or pid >= state.heat_grid.size():
		return
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var nx: int = cx + dx
			var ny: int = cy + dy
			if nx >= 0 and nx < width and ny >= 0 and ny < height:
				state.heat_grid[pid][ny][nx] = float(state.heat_grid[pid][ny][nx]) * factor
				if float(state.heat_grid[pid][ny][nx]) < 1.0:
					state.heat_reason_grid[pid][ny][nx] = ""


static func _get_heat(state: WorldStateScript, pid: int, x: int, y: int) -> float:
	if pid < 0 or pid >= state.heat_grid.size():
		return 0.0
	if y < 0 or y >= state.heat_grid[pid].size():
		return 0.0
	if x < 0 or x >= state.heat_grid[pid][y].size():
		return 0.0
	return float(state.heat_grid[pid][y][x])
