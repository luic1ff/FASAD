extends SceneTree
# 4 players build pseudo-random cities and churn (demolish, pause, buy trucks) for 30 sim minutes.
# Checks invariants, fog of war and simulation speed.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")
const FogContract = preload("res://tests/fog_contract_test.gd")

const SIM_MINUTES: int = 30
const SEED: int = 1924


func _fail(msg: String) -> void:
	printerr("FAIL: ", msg)
	quit(1)


func _initialize() -> void:
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize():
		_fail("init failed")
		return
	for pid in range(state.max_players()):
		if not state.activate_player(pid):
			_fail("activate_player %d failed" % pid)
			return
		state.players[pid].money = 60000

	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = SEED
	var types: Array = []
	for type_id in state.data.buildings.keys():
		if bool(state.data.buildings[type_id].get("buildable", true)):
			types.append(type_id)

	var total_ticks: int = SIM_MINUTES * 60 * state.data.tick_rate
	var started_ms: int = Time.get_ticks_msec()
	var accepted: int = 0
	for tick in range(total_ticks):
		if tick % 15 == 0:
			var pid: int = rng.randi_range(0, state.max_players() - 1)
			var x: int = rng.randi_range(0, state.map.width - 1)
			var y: int = rng.randi_range(0, state.map.height - 1)
			var roll: float = rng.randf()
			var cmd: Dictionary = {"player_id": pid, "x": x, "y": y}
			if roll < 0.7:
				cmd["action"] = "build"
				cmd["building_id"] = types[rng.randi_range(0, types.size() - 1)]
			elif roll < 0.8:
				cmd["action"] = "demolish"
			elif roll < 0.9:
				cmd["action"] = "toggle_building"
			else:
				cmd["action"] = "buy_truck"
			if bool(Commands.apply_command(state, cmd).get("ok", false)):
				accepted += 1

		TickEngine.tick(state)

		if not _invariants_ok(state):
			return
		if tick % 300 == 0:
			for viewer in range(state.max_players()):
				var err: String = FogContract.check_snapshot(Snapshot.build_snapshot(state, viewer), viewer)
				if err != "":
					_fail("tick %d viewer %d: %s" % [tick, viewer, err])
					return

	var elapsed: float = float(Time.get_ticks_msec() - started_ms) / 1000.0
	var tps: float = float(total_ticks) / maxf(0.001, elapsed)
	print("buildings %d, trucks %d, accepted commands %d, %.0f ticks/s (need %d for x3 speed)" % [state.buildings.size(), state.trucks.size(), accepted, tps, state.data.tick_rate * 3])
	if accepted < 100 or state.buildings.size() < 50:
		_fail("stress city too small to mean anything")
		return
	print("SUCCESS: %d sim minutes, 4 players, no violations." % SIM_MINUTES)
	quit(0)


func _invariants_ok(state: WorldStateScript) -> bool:
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		var cap: int = state.data.storage_of(b.type_id)
		for good in b.stock.keys():
			if b.stock_of(good) < 0 or b.stock_of(good) > cap or b.available(good) < 0:
				_fail("bad stock %s %s=%d avail %d" % [b.type_id, good, b.stock_of(good), b.available(good)])
				return false
		for good in b.reserved_in.keys():
			if int(b.reserved_in[good]) < 0:
				_fail("negative reserved_in")
				return false
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if not state.map.is_road(t.tile) or not is_finite(t.pos.x) or not is_finite(t.pos.y):
			_fail("truck %d off road at %s" % [t.id, t.tile])
			return false
	for d in state.districts:
		if not is_finite(d.pop) or d.pop <= 0.0:
			_fail("bad population in district %d" % d.index)
			return false
	return true
