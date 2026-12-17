extends SceneTree

const WorldState = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")

func _initialize() -> void:
	print("Starting Sim Stress Test (5000 ticks)...")
	var state: WorldState = WorldState.new()
	if not state.initialize():
		printerr("FAIL: WorldState initialization failed.")
		quit(1)
		return
		
	state.players[0].legal_money = 5000
	state.players[0].dirty_money = 2000
	state.players[1].legal_money = 5000
	state.players[1].dirty_money = 2000
	
	var res0 = Commands.apply_command(state, {"player_id": 0, "action": "build", "layer": "top", "x": 0, "y": 0, "building_id": "bakery"})
	var res1 = Commands.apply_command(state, {"player_id": 1, "action": "build", "layer": "bottom", "x": 5, "y": 5, "building_id": "still"})
	var res2 = Commands.apply_command(state, {"player_id": 1, "action": "build", "layer": "bottom", "x": 6, "y": 5, "building_id": "valve"})
	
	if not res0.get("ok", false) or not res1.get("ok", false) or not res2.get("ok", false):
		printerr("FAIL: Initial setup commands failed: ", res0, " ", res1, " ", res2)
		quit(1)
		return
		
	var snap_p0: Dictionary = Snapshot.build_snapshot(state, 0)
	var p1_snap_in_p0 = snap_p0["players"][1]
	var p1_snap_str = JSON.stringify(p1_snap_in_p0)
	if p1_snap_str.contains("still") or p1_snap_str.contains("dirty_money") or p1_snap_in_p0.has("bottom_grid"):
		printerr("FAIL: Fog of war leak detected! Player 0 can see Player 1's secret bottom layer data.")
		quit(1)
		return
	print("Fog of war check passed: Player 1's bottom layer is fully hidden from Player 0.")
	
	for tick in range(1, 5001):
		if tick % 10 == 0:
			Commands.apply_command(state, {"player_id": 0, "action": "bribe"})
			Commands.apply_command(state, {"player_id": 1, "action": "toggle_valve", "x": 6, "y": 5})
			Commands.apply_command(state, {"player_id": 0, "action": "toggle_valve", "x": 6, "y": 5})
			Commands.apply_command(state, {"player_id": 0, "action": "sabotage_vent_steam", "target_player_id": 1})
			
		if tick == 100:
			var inv_res = Commands.apply_command(state, {"player_id": 0, "action": "build", "layer": "top", "x": 0, "y": 0, "building_id": "bakery"})
			if inv_res.get("ok", false):
				printerr("FAIL: Invalid command (building on occupied cell) was accepted!")
				quit(1)
				return
				
		TickEngine.tick(state)
		
		for p in state.players:
			if is_nan(p.steam_pressure) or is_inf(p.steam_pressure) or p.steam_pressure < 0.0:
				printerr("FAIL: Invalid steam_pressure at tick ", tick, " player ", p.player_id, ": ", p.steam_pressure)
				quit(1)
				return
			if is_nan(p.suspicion) or is_inf(p.suspicion) or p.suspicion < 0.0:
				printerr("FAIL: Invalid suspicion at tick ", tick, " player ", p.player_id, ": ", p.suspicion)
				quit(1)
				return
			if p.legal_money < 0 or p.dirty_money < 0:
				printerr("FAIL: Negative money at tick ", tick, " player ", p.player_id, ": legal=", p.legal_money, ", dirty=", p.dirty_money)
				quit(1)
				return
				
		if tick % 1000 == 0:
			print("Completed ", tick, " ticks successfully.")
			
	print("SUCCESS: Sim Stress Test completed 5000 ticks without errors or violations.")
	quit(0)
