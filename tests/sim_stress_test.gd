extends SceneTree

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")
const FogContract = preload("res://tests/fog_contract_test.gd")

const TOTAL_TICKS: int = 5000
const FOG_CHECK_EVERY: int = 50


func _fail(msg: String) -> void:
	printerr("FAIL: ", msg)
	quit(1)


func _new_match() -> WorldStateScript:
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize():
		return null
	state.players[0].legal_money = 5000
	state.players[0].dirty_money = 2000
	state.players[1].legal_money = 5000
	state.players[1].dirty_money = 2000
	var setup: Array[Dictionary] = [
		{"player_id": 0, "action": "build", "layer": "top", "x": 0, "y": 0, "building_id": "bakery"},
		{"player_id": 1, "action": "build", "layer": "bottom", "x": 5, "y": 5, "building_id": "still"},
		{"player_id": 1, "action": "build", "layer": "bottom", "x": 6, "y": 5, "building_id": "valve"},
		{"player_id": 1, "action": "build", "layer": "top", "x": 5, "y": 5, "building_id": "vent_shaft"},
	]
	for cmd in setup:
		if not bool(Commands.apply_command(state, cmd).get("ok", false)):
			printerr("setup failed: ", cmd)
			return null
	return state


func _initialize() -> void:
	print("Starting Sim Stress Test (%d live ticks)..." % TOTAL_TICKS)
	var state: WorldStateScript = _new_match()
	if state == null:
		_fail("WorldState initialization/setup failed.")
		return

	var matches: int = 1
	var live_ticks: int = 0
	var match_tick: int = 0
	while live_ticks < TOTAL_TICKS:
		if state.match_over:
			# Restart so every one of TOTAL_TICKS actually simulates something.
			state = _new_match()
			if state == null:
				_fail("re-initialization failed")
				return
			matches += 1
			match_tick = 0
		match_tick += 1

		if match_tick % 10 == 0:
			Commands.apply_command(state, {"player_id": 0, "action": "bribe"})
			Commands.apply_command(state, {"player_id": 0, "action": "sabotage_vent_steam"})
			var valve_res: Dictionary = Commands.apply_command(state, {"player_id": 1, "action": "toggle_valve", "x": 6, "y": 5})
			if not bool(valve_res.get("ok", false)):
				_fail("valid toggle_valve rejected at tick %d: %s" % [match_tick, valve_res])
				return
			if bool(Commands.apply_command(state, {"player_id": 0, "action": "toggle_valve", "x": 6, "y": 5}).get("ok", false)):
				_fail("toggle_valve accepted on a cell without own valve")
				return

		if match_tick == 100:
			if bool(Commands.apply_command(state, {"player_id": 0, "action": "build", "layer": "top", "x": 0, "y": 0, "building_id": "bakery"}).get("ok", false)):
				_fail("Invalid command (building on occupied cell) was accepted!")
				return
			# Switching the still off must stop steam generation.
			if not bool(Commands.apply_command(state, {"player_id": 1, "action": "toggle_building", "layer": "bottom", "x": 5, "y": 5}).get("ok", false)):
				_fail("toggle_building rejected")
				return
		if match_tick == 130:
			if state.players[1].steam_pressure > 5.0:
				_fail("still kept producing steam while switched off: %f" % state.players[1].steam_pressure)
				return
			Commands.apply_command(state, {"player_id": 1, "action": "toggle_building", "layer": "bottom", "x": 5, "y": 5})

		TickEngine.tick(state)
		live_ticks += 1

		for p_var in state.players:
			var p: WorldStateScript.PlayerState = p_var
			if not is_finite(p.steam_pressure) or p.steam_pressure < 0.0:
				_fail("Invalid steam_pressure at tick %d player %d: %f" % [match_tick, p.player_id, p.steam_pressure])
				return
			if not is_finite(p.suspicion) or p.suspicion < 0.0:
				_fail("Invalid suspicion at tick %d player %d: %f" % [match_tick, p.player_id, p.suspicion])
				return
			if p.legal_money < 0 or p.dirty_money < 0:
				_fail("Negative money at tick %d player %d" % [match_tick, p.player_id])
				return

		if live_ticks % FOG_CHECK_EVERY == 0:
			for viewer in range(2):
				var err: String = FogContract.check_snapshot(Snapshot.build_snapshot(state, viewer), viewer)
				if err != "":
					_fail("fog leak at tick %d viewer %d: %s" % [match_tick, viewer, err])
					return

		if live_ticks % 1000 == 0:
			print("Completed ", live_ticks, " live ticks (match #", matches, ").")

	print("SUCCESS: %d live ticks over %d matches, no violations or fog leaks." % [live_ticks, matches])
	quit(0)
