extends Node
## Client-only sound mixer. Reads filtered snapshots; never reads server world state.

signal cue_played(cue: String, path: String)

const SETTINGS: String = "user://audio_settings.cfg"
const BUSES: Array[String] = ["Music", "Ambience", "SFX", "UI"]
const DEFAULTS: Dictionary = {"Master": 0.8, "Music": 0.55, "Ambience": 0.5, "SFX": 0.8, "UI": 0.65}
const EVENT_COMMANDS: Array[String] = ["bribe", "found_town", "upgrade_hall", "plant_crate"]
var catalog: Dictionary = {}
var _streams: Dictionary = {}
var _last_choice: Dictionary = {}
var _last_played: Dictionary = {}
var _voices: Array[AudioStreamPlayer] = []
var _music: Array[AudioStreamPlayer] = []
var _loops: Array[AudioStreamPlayer] = []
var _loop_keys: Array[String] = ["", "", ""]
var _loop_targets: Array[float] = [0.0, 0.0, 0.0]
var _levels: Dictionary = DEFAULTS.duplicate()
var _net: Node
var _root: Node
var _view: Node3D
var _snap: Dictionary = {}
var _seq: int = 0
var _baseline: bool = false
var _viewer: int = -1
var _last_tick: int = -1
var _under: bool = false
var _menu: bool = true
var _phase: String = "day"
var _paused: bool = false
var _speed: int = 1
var _music_state: String = ""
var _music_slot: int = 0
var _music_wait: float = 0.0
var _last_track: String = ""
var _ambience_timer: float = 0.0
var _save_timer: float = -1.0


func _enter_tree() -> void:
	add_to_group("game_audio")


func _ready() -> void:
	catalog = JSON.parse_string(FileAccess.get_file_as_string("res://data/audio.json")) as Dictionary
	for bus in BUSES:
		if AudioServer.get_bus_index(bus) < 0:
			AudioServer.add_bus()
			var index: int = AudioServer.bus_count - 1
			AudioServer.set_bus_name(index, bus)
			AudioServer.set_bus_send(index, "Master")
	var cfg: ConfigFile = ConfigFile.new()
	if cfg.load(SETTINGS) == OK:
		for bus in DEFAULTS:
			_levels[bus] = clampf(float(cfg.get_value("volume", bus, DEFAULTS[bus])), 0.0, 1.0)
	for bus in _levels:
		_apply_volume(str(bus))
	for i in range(16):
		_voices.append(_player("SFX"))
	for i in range(2):
		_music.append(_player("Music"))
	for i in range(3):
		_loops.append(_player("Ambience"))
	_net = get_node_or_null("/root/NetService")
	if _net != null:
		_net.connect("snapshot_received", _on_snapshot)
		_net.connect("command_succeeded", _on_command)
		_net.connect("command_rejected", _on_rejected)
		_net.connect("connection_status_changed", _on_connection)
		_net.connect("match_restarted", reset_session)
	get_tree().node_added.connect(_on_node_added)
	_bind_buttons(get_tree().root)
	_update_music()


func _player(bus: String) -> AudioStreamPlayer:
	var player: AudioStreamPlayer = AudioStreamPlayer.new()
	player.bus = bus
	player.volume_db = -80.0
	add_child(player)
	return player


func setup_views(root: Node) -> void:
	_root = root
	for name in ["CityView", "RegionView"]:
		var view: Node = root.get_node_or_null(name)
		if view == null:
			continue
		view.connect("selection_changed", _on_selection.bind(view))
		view.connect("mode_changed", _on_mode.bind(view))
		view.connect("layer_changed", _on_layer.bind(view))
	_update_view()


func get_volume(bus: String) -> float:
	return float(_levels.get(bus, 1.0))


func set_volume(bus: String, value: float) -> void:
	if not DEFAULTS.has(bus):
		return
	_levels[bus] = clampf(value, 0.0, 1.0)
	_apply_volume(bus)
	_save_timer = 0.4


func _apply_volume(bus: String) -> void:
	var index: int = AudioServer.get_bus_index(bus)
	if index < 0:
		return
	var level: float = get_volume(bus)
	AudioServer.set_bus_mute(index, level <= 0.001)
	AudioServer.set_bus_volume_db(index, linear_to_db(maxf(level, 0.0001)))


func save_settings() -> void:
	var cfg: ConfigFile = ConfigFile.new()
	for bus in _levels:
		cfg.set_value("volume", bus, _levels[bus])
	cfg.save(SETTINGS)
	_save_timer = -1.0


func _exit_tree() -> void:
	if _save_timer >= 0.0:
		save_settings()


func stream_for(path: String) -> AudioStream:
	if _streams.has(path):
		return _streams[path] as AudioStream
	var stream: AudioStream
	if ResourceLoader.exists(path):
		stream = load(path) as AudioStream
	elif path.ends_with(".ogg"):
		stream = AudioStreamOggVorbis.load_from_file(path)
	elif path.ends_with(".wav"):
		stream = AudioStreamWAV.load_from_file(path)
	elif path.ends_with(".mp3"):
		stream = AudioStreamMP3.load_from_file(path)
	if stream != null:
		_streams[path] = stream
	return stream


func play_cue(id: String) -> void:
	var cues: Dictionary = catalog.get("cues", {})
	if not cues.has(id):
		return
	var spec: Dictionary = cues[id]
	var now: float = Time.get_ticks_msec() / 1000.0
	if now - float(_last_played.get(id, -100.0)) < float(spec.get("cooldown", 0.15)):
		return
	var pool: String = str(spec["pool"])
	var choices: Array = catalog["groups"][pool]
	var index: int = randi_range(0, choices.size() - 1)
	if choices.size() > 1 and index == int(_last_choice.get(pool, -1)):
		index = (index + randi_range(1, choices.size() - 1)) % choices.size()
	var path: String = str(choices[index])
	var stream: AudioStream = stream_for(path)
	if stream == null:
		return
	var player: AudioStreamPlayer = null
	for voice in _voices:
		if not voice.playing:
			player = voice
			break
	if player == null: # Bounded voices: alerts may replace an old effect, UI never does.
		if str(spec.get("bus", "SFX")) == "UI":
			return
		player = _voices[0]
		player.stop()
	_last_played[id] = now
	_last_choice[pool] = index
	player.stream = stream
	player.bus = str(spec.get("bus", "SFX"))
	player.volume_db = float(spec.get("db", -16.0))
	player.pitch_scale = 1.0
	player.play()
	cue_played.emit(id, path)


func _on_node_added(node: Node) -> void:
	if node is BaseButton:
		_bind_button.call_deferred(node)


func _bind_buttons(node: Node) -> void:
	if node is BaseButton:
		_bind_button(node)
	for child in node.get_children():
		_bind_buttons(child)


func _bind_button(node: Node) -> void:
	if not is_instance_valid(node) or node.is_queued_for_deletion() or node.has_meta("audio_bound"):
		return
	node.set_meta("audio_bound", true)
	(node as BaseButton).pressed.connect(play_cue.bind("ui.click"))


func _on_rejected(_reason: String) -> void:
	play_cue("ui.error")


func _on_command(action: String, detail: Dictionary) -> void:
	# These commands already produce an authoritative, sequenced notification.
	if EVENT_COMMANDS.has(action):
		return
	var cue: String = "command." + action
	if action == "build" or action == "build_area":
		cue = "command.build"
		if int(detail.get("blueprint", 0)) == 1:
			cue = "build.blueprint"
		else:
			var type: String = str(detail.get("building_id", ""))
			if type.contains("farm") or type == "orchard":
				cue = "build.farm"
			elif type.contains("house") or type.contains("lumber"):
				cue = "build.wood"
			elif type.contains("glass") or type == "bottling":
				cue = "build.glass"
			elif type.contains("mine") or type.contains("steel"):
				cue = "build.metal"
	play_cue(cue)


func reset_session() -> void:
	_snap = {}
	_seq = 0
	_baseline = false
	_viewer = -1
	_last_tick = -1
	_under = false
	_paused = false
	_speed = 1
	_last_played.clear()
	for voice in _voices:
		voice.stop()
	for i in range(_loops.size()):
		_loops[i].stop()
		_loop_keys[i] = ""
		_loop_targets[i] = 0.0


func _on_connection(_status: String, connected: bool, _hosting: bool, player: int) -> void:
	if not connected:
		var was_playing: bool = _baseline
		reset_session()
		set_menu_open(true)
		if was_playing:
			play_cue("ui.disconnected")
	elif player >= 0 and player != _viewer:
		reset_session()
		_viewer = player
		play_cue("ui.connected")


func _on_snapshot(snap: Dictionary) -> void:
	var viewer: int = int(snap.get("viewer", -1))
	var tick: int = int(snap.get("tick", 0))
	if viewer != _viewer or tick < _last_tick:
		reset_session()
	_viewer = viewer
	_last_tick = tick
	_snap = snap
	_phase = str(snap.get("phase", "day"))
	var paused: bool = bool(snap.get("is_paused", false))
	var speed: int = int(snap.get("sim_speed", 1))
	if _baseline and (paused != _paused or speed != _speed):
		play_cue("ui.toggle")
	_paused = paused
	_speed = speed
	var events: Array = []
	for p: Dictionary in snap.get("players", []):
		if int(p.get("player_id", -2)) == viewer:
			events = p.get("events", [])
			break
	var fresh: Array[Dictionary] = []
	for event: Dictionary in events:
		var seq: int = int(event.get("seq", 0))
		if seq > _seq:
			_seq = seq
			if _baseline:
				fresh.append(event)
	# First snapshot/reconnect establishes the baseline silently. Catch-up is bounded.
	for i in range(maxi(0, fresh.size() - 3), fresh.size()):
		play_cue("event." + str(fresh[i].get("kind", "")))
	_baseline = true
	_update_view()
	_update_music()


func _update_view() -> void:
	if _root == null:
		return
	_view = _root.get_node_or_null("RegionView" if str(_snap.get("mode", "city")) == "regions" else "CityView") as Node3D
	if _view != null:
		_under = bool(_view.get("underground"))


func _on_selection(tile: Vector2i, view: Node) -> void:
	if view != _view or _menu:
		return
	var cue: String = "ui.select"
	for b: Dictionary in _snap.get("buildings", []):
		if Rect2i(int(b["x"]), int(b["y"]), int(b.get("w", 1)), int(b.get("h", 1))).has_point(tile):
			if (str(b.get("layer", "")) == "basement") != _under:
				continue
			var type: String = str(b["type"])
			if _under:
				cue = "selection.under"
			elif type.contains("farm") or type == "orchard":
				cue = "selection.farm"
			elif type in ["grocery", "diner", "saloon", "market", "general_store"]:
				cue = "selection.shop"
			elif type.contains("house"):
				cue = "selection.house"
			elif type.contains("hall") or type in ["hq", "trade_post", "school"]:
				cue = "selection.office"
			else:
				cue = "selection.industrial"
			break
	play_cue(cue)


func _on_mode(mode: String, _building: String, view: Node) -> void:
	if view == _view and not _menu:
		play_cue("ui.cancel" if mode == "select" else "ui.tab")


func _on_layer(under: bool, view: Node) -> void:
	if view != _view:
		return
	_under = under
	play_cue("layer.down" if under else "layer.up")
	_update_music()
	_ambience_timer = 0.0


func set_menu_open(open: bool) -> void:
	if _menu != open:
		play_cue("ui.open" if open else "ui.close")
	_menu = open
	_update_music()
	_ambience_timer = 0.0


func _update_music() -> void:
	var state: String = "menu" if _menu else ("underground" if _under else ("night" if _phase in ["night", "dusk"] else "day"))
	if state == _music_state:
		return
	_music_state = state
	_start_music()


func _start_music() -> void:
	if _music.is_empty():
		return
	var tracks: Array = catalog.get("music", {}).get(_music_state, [])
	if tracks.is_empty():
		return
	var index: int = randi_range(0, tracks.size() - 1)
	if tracks.size() > 1 and str(tracks[index]) == _last_track:
		index = (index + 1) % tracks.size()
	var path: String = str(tracks[index])
	if path == _last_track and _music[_music_slot].playing:
		return
	var stream: AudioStream = stream_for(path)
	if stream == null:
		return
	_music_slot = 1 - _music_slot
	var player: AudioStreamPlayer = _music[_music_slot]
	player.stop()
	player.stream = stream
	player.volume_db = -60.0
	player.play()
	_last_track = path
	_music_wait = 3.0


func _loop_family(type: String) -> String:
	if type.contains("lumber"):
		return "wood"
	if type.contains("mine") or type in ["steel_mill", "quarry", "cement_works", "clay_pit", "sand_pit"]:
		return "metal"
	if type in ["bottling", "glassworks", "cannery", "brickworks"]:
		return "machine"
	if type.contains("still") or type.contains("vat") or type.contains("distill") or type == "liquor_room":
		return "water"
	if type in ["tailor", "bakery", "cigar_factory"]:
		return "workshop"
	return ""


func _refresh_ambience() -> void:
	_loop_targets.fill(0.0)
	if _menu or _paused or _view == null or _snap.is_empty():
		return
	_set_loop(0, "underground" if _under else "surface", 0.08 if _under else 0.025)
	var rig: Node3D = _root.get_node_or_null("CameraRig") as Node3D
	if rig == null:
		return
	var zoom: float = float(rig.get("_current_zoom"))
	var zoom_gain: float = clampf(1.0 - (zoom - 35.0) / 160.0, 0.0, 1.0)
	var nearest: Array[Dictionary] = []
	for b: Dictionary in _snap.get("buildings", []):
		# Only owned, confirmed-running buildings: no hidden state or guessed activity.
		if int(b.get("owner", -1)) != _viewer or not bool(b.get("running", false)) or bool(b.get("paused", false)) or bool(b.get("blueprint", false)):
			continue
		if (str(b.get("layer", "")) == "basement") != _under:
			continue
		var family: String = _loop_family(str(b.get("type", "")))
		if family.is_empty():
			continue
		var point: Vector3
		if str(_snap.get("mode", "city")) == "regions":
			point = _view.call("tile_to_world", Vector2i(int(b["x"]), int(b["y"])))
		else:
			point = _view.call("tile_to_world", Vector2(float(b["x"]), float(b["y"])))
		var distance: float = Vector2(point.x - rig.global_position.x, point.z - rig.global_position.z).length()
		if distance < 35.0:
			nearest.append({"family": family, "distance": distance})
	nearest.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["distance"]) < float(b["distance"]))
	var used: Array[String] = []
	for item in nearest:
		var family: String = str(item["family"])
		if used.has(family):
			continue
		used.append(family)
		_set_loop(used.size(), family, 0.13 * (1.0 - float(item["distance"]) / 35.0) * zoom_gain)
		if used.size() == 2:
			break


func _set_loop(index: int, key: String, gain: float) -> void:
	var player: AudioStreamPlayer = _loops[index]
	if _loop_keys[index] != key:
		# Fade the old source to silence before replacing it.
		if player.playing and player.volume_db > -55.0:
			return
		player.stop()
		var source: AudioStream = stream_for(str(catalog["loops"][key]))
		if source == null:
			return
		var loop: AudioStreamOggVorbis = source.duplicate() as AudioStreamOggVorbis
		loop.loop = true
		player.stream = loop
		player.volume_db = -60.0
		_loop_keys[index] = key
	_loop_targets[index] = gain
	if not player.playing and gain > 0.001:
		player.play()


func _process(delta: float) -> void:
	if _save_timer >= 0.0:
		_save_timer -= delta
		if _save_timer <= 0.0:
			save_settings()
	for i in range(_music.size()):
		var target: float = -15.0 if i == _music_slot else -60.0
		_music[i].volume_db = move_toward(_music[i].volume_db, target, delta * 18.0)
		if i != _music_slot and _music[i].volume_db <= -60.0:
			_music[i].stop()
	if not _music.is_empty() and not _music[_music_slot].playing:
		_music_wait -= delta
		if _music_wait <= 0.0:
			_start_music()
	_ambience_timer -= delta
	if _ambience_timer <= 0.0:
		_ambience_timer = 0.5
		_refresh_ambience()
	for i in range(_loops.size()):
		var target: float = linear_to_db(maxf(_loop_targets[i], 0.001))
		_loops[i].volume_db = move_toward(_loops[i].volume_db, target, delta * 30.0)
		if _loop_targets[i] <= 0.001 and _loops[i].volume_db <= -59.0:
			_loops[i].stop()
