extends SceneTree

const AudioScript = preload("res://src/client/game_audio.gd")
const NetScript = preload("res://src/net/net_service.gd")
var _failures: int = 0
var _heard: Array[String] = []

class FakeView extends Node3D:
	signal selection_changed(tile: Vector2i)
	signal mode_changed(mode: String, building: String)
	signal layer_changed(under: bool)
	var underground: bool = false
	func tile_to_world(tile: Variant) -> Vector3:
		return Vector3(tile.x, 0.0, tile.y)

class FakeRig extends Node3D:
	var _current_zoom: float = 35.0

func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		printerr("FAIL: ", message)

func _snapshot(tick: int, events: Array, buildings: Array = []) -> Dictionary:
	return {"viewer": 0, "tick": tick, "mode": "city", "phase": "day", "players": [{"player_id": 0, "events": events}], "buildings": buildings}

func _initialize() -> void:
	await process_frame
	var audio: Node = AudioScript.new()
	root.add_child(audio)
	audio.set_process(false)
	audio.connect("cue_played", func(cue: String, _path: String) -> void: _heard.append(cue))
	var catalog: Dictionary = audio.get("catalog")
	var paths: Dictionary = {}
	for group: Array in catalog["groups"].values():
		for path: String in group:
			paths[path] = true
	for path: String in catalog["loops"].values():
		paths[path] = true
	for group: Array in catalog["music"].values():
		for path: String in group:
			paths[path] = true
	for path: String in paths:
		var stream: AudioStream = audio.call("stream_for", path)
		_check(stream != null, "Audio decodes: " + path)
		if stream != null:
			_check(stream.get_length() > 0.01, "Nonempty audio: " + path)
	for action: String in NetScript.INTENT_SCHEMA:
		_check(catalog["cues"].has("command." + action), "Covered command: " + action)
	_check((catalog["cues"] as Dictionary).size() >= 60, "At least 60 distinct cues")
	for cue: String in catalog["cues"]:
		audio.call("reset_session")
		_heard.clear()
		audio.call("play_cue", cue)
		_check(_heard == [cue], "Cue plays a valid sample: " + cue)

	audio.call("reset_session")
	_heard.clear()
	audio.call("_on_snapshot", _snapshot(10, [{"seq": 1, "kind": "raid"}]))
	_check(_heard.is_empty(), "First snapshot does not replay history")
	var fresh: Dictionary = _snapshot(11, [{"seq": 1, "kind": "raid"}, {"seq": 2, "kind": "case_check"}])
	audio.call("_on_snapshot", fresh)
	_check(_heard == ["event.case_check"], "New event plays exactly once")
	audio.call("_on_snapshot", fresh)
	_check(_heard.size() == 1, "Repeated snapshot stays silent")
	audio.call("reset_session")
	_heard.clear()
	audio.call("_on_snapshot", fresh)
	_check(_heard.is_empty(), "Reconnect does not replay event history")
	audio.call("_on_snapshot", _snapshot(0, [{"seq": 1, "kind": "raid"}]))
	_check(_heard.is_empty(), "Tick rewind resets baseline")
	audio.call("_on_snapshot", {"viewer": 0, "tick": 1, "players": [{"player_id": 1, "events": [{"seq": 50, "kind": "raid"}]}]})
	_check(_heard.is_empty(), "Another player's events never produce audio")
	audio.call("reset_session")
	audio.call("play_cue", "command.dig")
	audio.call("play_cue", "command.dig")
	_check(_heard == ["command.dig"], "Rapid repeated action is rate limited")

	var world: Node3D = Node3D.new()
	root.add_child(world)
	var city: FakeView = FakeView.new()
	city.name = "CityView"
	world.add_child(city)
	var rig: FakeRig = FakeRig.new()
	rig.name = "CameraRig"
	world.add_child(rig)
	audio.call("setup_views", world)
	audio.call("set_menu_open", false)
	var building: Dictionary = {"type": "steel_mill", "owner": 0, "x": 0, "y": 0, "running": true}
	audio.call("_on_snapshot", _snapshot(20, [], [building]))
	audio.call("_refresh_ambience")
	_check(float(audio.get("_loop_targets")[1]) > 0.0, "Nearby running own factory is audible")
	building["owner"] = 1
	audio.call("_refresh_ambience")
	_check(float(audio.get("_loop_targets")[1]) == 0.0, "Rival factory state is not inferred")
	building["owner"] = 0
	building["paused"] = true
	audio.call("_refresh_ambience")
	_check(float(audio.get("_loop_targets")[1]) == 0.0, "Stopped factory is silent")
	building["paused"] = false
	building["layer"] = "basement"
	audio.call("_refresh_ambience")
	_check(float(audio.get("_loop_targets")[1]) == 0.0, "Basement is silent on surface")
	building.erase("layer")
	rig.position = Vector3(100, 0, 100)
	audio.call("_refresh_ambience")
	_check(float(audio.get("_loop_targets")[1]) == 0.0, "Distant factory is silent")
	audio.call("set_menu_open", true)
	audio.call("_refresh_ambience")
	_check(audio.get("_loop_targets") == [0.0, 0.0, 0.0], "Menu silences world ambience")
	audio.call("set_volume", "SFX", 0.0)
	_check(AudioServer.is_bus_mute(AudioServer.get_bus_index("SFX")), "Zero volume mutes bus")
	audio.call("set_volume", "SFX", 0.8)
	audio.set("_save_timer", -1.0) # Do not overwrite the user's settings from a test.

	var net: Node = root.get_node("NetService")
	var successes: Array[String] = []
	var failures: Array[String] = []
	net.connect("command_succeeded", func(action: String, _detail: Dictionary) -> void: successes.append(action))
	net.connect("command_rejected", func(reason: String) -> void: failures.append(reason))
	for mode: String in ["city", "regions"]:
		var started: bool = net.call("start_solo", mode) == OK
		_check(started, "Solo starts: " + mode)
		if not started:
			continue
		successes.clear()
		failures.clear()
		net.call("submit_intent", "buy_truck", {})
		net.call("_server_step")
		_check(successes == ["buy_truck"], "Server confirms successful command: " + mode)
		net.call("submit_intent", "demolish", {"x": -999, "y": -999})
		net.call("_server_step")
		_check(successes.size() == 1 and not failures.is_empty(), "Rejected command never emits success: " + mode)
	net.call("disconnect_peer", false)
	audio.queue_free()
	world.queue_free()
	await process_frame
	print("Audio: ", paths.size(), " decodable files; command coverage, event deduplication, privacy, ambience, mixer and solo acknowledgements checked; failures=", _failures)
	quit(0 if _failures == 0 else 1)
