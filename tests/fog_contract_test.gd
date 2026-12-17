extends SceneTree
# Fog-of-war contract: rival blocks expose only public data, snapshots hold only
# basic Variant types, and network intents are sanitized before reaching the sim.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")
const NetServiceScript = preload("res://src/net/net_service.gd")

const FORBIDDEN_TOP_KEYS: Array[String] = ["shared_pipe_pressure"]
const FORBIDDEN_RIVAL_WORDS: Array[String] = ["still", "stash", "valve", "elixir_lab", "dirty", "steam_pressure", "bottom", "alibi", "suspicion", "legal", "failed_audits", "sealed", "disabled"]


static func check_snapshot(snap: Dictionary, viewer_id: int) -> String:
	var type_err: String = _check_basic_types(snap, "snap")
	if type_err != "":
		return type_err
	for key in FORBIDDEN_TOP_KEYS:
		if snap.has(key):
			return "top-level key leaks rival info: " + key
	var levels: int = int(snap.get("visible_steam_levels", 0))
	for p_var in snap.get("players", []):
		var p_snap: Dictionary = p_var
		if int(p_snap.get("player_id", -1)) == viewer_id:
			continue
		for k in p_snap.keys():
			if not Snapshot.RIVAL_KEYS.has(str(k)):
				return "rival block has forbidden key: " + str(k)
		var text: String = JSON.stringify(p_snap)
		for word in FORBIDDEN_RIVAL_WORDS:
			if text.contains(word):
				return "rival block mentions '" + word + "': " + text
		for vent_var in p_snap.get("visible_vents", []):
			var vent: Dictionary = vent_var
			var lvl: int = int(vent.get("level", -1))
			if lvl < 0 or lvl > levels:
				return "vent level out of range: " + str(lvl)
	return ""


static func _check_basic_types(value: Variant, path: String) -> String:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING:
			return ""
		TYPE_ARRAY:
			var arr: Array = value
			for i in range(arr.size()):
				var err: String = _check_basic_types(arr[i], "%s[%d]" % [path, i])
				if err != "":
					return err
			return ""
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			for k in dict.keys():
				if typeof(k) != TYPE_STRING:
					return "non-string key at " + path + ": " + str(k)
				var err2: String = _check_basic_types(dict[k], path + "." + str(k))
				if err2 != "":
					return err2
			return ""
	return "non-basic Variant type %d at %s" % [typeof(value), path]


func _fail(msg: String) -> void:
	printerr("FAIL: ", msg)
	quit(1)


func _initialize() -> void:
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize():
		_fail("WorldState initialization failed")
		return
	for pid in range(2):
		state.players[pid].legal_money = 5000
		state.players[pid].dirty_money = 5000
		var setup: Array[Dictionary] = [
			{"action": "build", "layer": "top", "x": 1, "y": 1, "building_id": "vent_shaft"},
			{"action": "build", "layer": "top", "x": 2, "y": 1, "building_id": "bakery"},
			{"action": "build", "layer": "bottom", "x": 1, "y": 1, "building_id": "still"},
			{"action": "build", "layer": "bottom", "x": 2, "y": 2, "building_id": "stash"},
			{"action": "build", "layer": "bottom", "x": 3, "y": 3, "building_id": "valve"},
		]
		for cmd in setup:
			cmd["player_id"] = pid
			var res: Dictionary = Commands.apply_command(state, cmd)
			if not bool(res.get("ok", false)):
				_fail("setup command failed: %s -> %s" % [cmd, res])
				return

	for t in range(60):
		Commands.apply_command(state, {"player_id": 1, "action": "sabotage_vent_steam"})
		TickEngine.tick(state)
		for viewer in range(2):
			var err: String = check_snapshot(Snapshot.build_snapshot(state, viewer), viewer)
			if err != "":
				_fail("tick %d viewer %d: %s" % [t, viewer, err])
				return

	# Quantization: different rival pressures in the same bucket must be indistinguishable.
	state.players[1].steam_pressure = 70.0
	var a: String = JSON.stringify(Snapshot.build_snapshot(state, 0)["players"][1])
	state.players[1].steam_pressure = 80.0
	var b: String = JSON.stringify(Snapshot.build_snapshot(state, 0)["players"][1])
	if a != b:
		_fail("rival steam_pressure reconstructable from visible_vents")
		return

	# Own block must still carry the owner's private data.
	var own: Dictionary = Snapshot.build_snapshot(state, 1)["players"][1]
	if not own.has("bottom_grid") or not own.has("dirty_money") or (own["valve_states"] as Array).is_empty():
		_fail("own block lost private data: " + JSON.stringify(own))
		return

	# Intent sanitizing: identity and junk never pass, wrong types are rejected.
	var clean: Dictionary = NetServiceScript._sanitize_intent("build", {"building_id": "still", "layer": "bottom", "x": 3.0, "y": 4, "player_id": 0, "evil": [1]})
	if clean.has("player_id") or clean.has("evil") or int(clean.get("x", -1)) != 3:
		_fail("sanitize kept forbidden keys: " + str(clean))
		return
	if not NetServiceScript._sanitize_intent("build", {"building_id": "still", "layer": "bottom", "x": [1], "y": 0}).is_empty():
		_fail("sanitize accepted Array coordinate")
		return
	if not NetServiceScript._sanitize_intent("give_money", {}).is_empty():
		_fail("sanitize accepted unknown action")
		return

	# Sim must not crash on malformed payloads that bypass sanitizing.
	var bad: Dictionary = Commands.apply_command(state, {"player_id": [0], "action": "build", "x": {}, "y": [], "layer": 5})
	if bool(bad.get("ok", true)):
		_fail("malformed command accepted")
		return

	print("SUCCESS: fog contract test passed.")
	quit(0)
