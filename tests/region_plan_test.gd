extends SceneTree
# Planning mode, copying a quarter with the mouse and the tutorial, in the real scene. Needs a window.
# "-- --shots=DIR" saves pictures. The player's settings file is put back at the end.

const SETTINGS: String = "user://ui_settings.cfg"

var _failed: bool = false
var _shots: String = ""
var _net: Node
var _view: Node3D
var _hud: Node
var _home: Vector2i


func _check(ok: bool, what: String) -> void:
	print(("ok: " if ok else "FAIL: ") + what)
	_failed = _failed or not ok


func _wait(seconds: float) -> void:
	var end: int = Time.get_ticks_msec() + roundi(seconds * 1000.0) # real time: a slow frame must not shorten it
	while Time.get_ticks_msec() < end:
		await process_frame


func _shot(name: String) -> void:
	if _shots != "":
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(_shots + "/" + name + ".png")


func _move(t: Vector2i) -> void:
	var at: Vector2 = root.get_camera_3d().unproject_position(_view.call("tile_to_world", Vector2(t)))
	_view.set("test_mouse", at)
	var e: InputEventMouseMotion = InputEventMouseMotion.new()
	e.position = root.get_final_transform() * at
	e.global_position = e.position
	Input.parse_input_event(e)
	for _i in range(3):
		await process_frame


func _left(down: bool, t: Vector2i) -> void:
	var e: InputEventMouseButton = InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = down
	e.position = root.get_final_transform() * root.get_camera_3d().unproject_position(_view.call("tile_to_world", Vector2(t)))
	e.global_position = e.position
	Input.parse_input_event(e)
	for _i in range(3):
		await process_frame


func _drag(a: Vector2i, b: Vector2i) -> void:
	await _move(a)
	await _left(true, a)
	await _move(b)
	await _left(false, b)
	await _wait(0.5)


func _mine(type_id: String, plans: bool) -> int:
	var n: int = 0
	for e in (_view.get("_buildings_by_id") as Dictionary).values():
		if str(e["type"]) == type_id and bool(e.get("blueprint", false)) == plans:
			n += 1
	return n


func _do(action: String, args: Dictionary) -> void:
	_net.call("submit_intent", action, args)
	await _wait(0.3)


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots="):
			_shots = a.trim_prefix("--shots=")
	var had: bool = FileAccess.file_exists(SETTINGS)
	var kept: PackedByteArray = FileAccess.get_file_as_bytes(SETTINGS) if had else PackedByteArray()
	await _run()
	if had:
		var f: FileAccess = FileAccess.open(SETTINGS, FileAccess.WRITE)
		f.store_buffer(kept)
		f.close()
	if _failed:
		quit(1)
		return
	print("SUCCESS: region plan test passed.")
	quit(0)


func _run() -> void:
	var scene: Node = (load("res://scenes/game_main.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	current_scene = scene
	for _i in range(5):
		await process_frame
	_net = root.get_node("NetService")
	_view = scene.get_node("RegionView")
	_hud = scene.get_node("RegionHUD")
	var guide: Control = _hud.get("_tutorial")
	guide.call("set_enabled", true, false)
	_net.call("begin_solo", "regions")
	var until: int = Time.get_ticks_msec() + 40000
	while Time.get_ticks_msec() < until and (not bool(_view.call("is_active")) or scene.get_node("LoadingScreen").visible):
		await process_frame
	await _wait(0.5)
	_hud.call("toggle_map", false)
	_check(str(guide.call("current")) == "hall", "the tutorial starts with the town hall")
	var map: Object = (_net.get("_world_state") as Object).get("map")
	for y in range(30, int(map.get("height")) - 30, 2): # flat, dry land
		for x in range(30, int(map.get("width")) - 30, 2):
			if _home != Vector2i.ZERO:
				break
			var fine: bool = true
			for yy in range(-9, 13):
				for xx in range(-14, 15):
					var t: Vector2i = Vector2i(x + xx, y + yy)
					if not map.call("is_land", t) or map.call("is_mountain", t) or map.call("trader_at", t) >= 0 or map.call("district_at", t) != map.call("district_at", Vector2i(x, y)):
						fine = false
			if fine:
				_home = Vector2i(x, y)
	await _do("found_town", {"x": _home.x, "y": _home.y})
	await _wait(0.5)
	_check(str(guide.call("current")) == "road", "then the road")
	var y0: int = _home.y + 3
	_view.call("focus_tile", _home + Vector2i(0, 5))
	await _wait(1.2)
	await _shot("tutorial")
	await _do("build_road", {"x": _home.x - 5, "y": y0, "x2": _home.x + 5, "y2": y0})
	_check(str(guide.call("current")) == "wood" and _hud.call("_tutorial_button") != null, "then the boards, its button pulses")

	# B: planning. A road and houses on paper, for free.
	_hud.call("handle_key", KEY_B)
	_check(bool(_view.get("planning")), "B turns planning on")
	var state: Object = _net.get("_world_state")
	var money: int = int((state.get("players") as Array)[0].money)
	_view.call("set_mode", "road", "")
	await _wait(0.4)
	await _drag(Vector2i(_home.x - 5, y0 + 3), Vector2i(_home.x - 1, y0 + 3))
	_check((_view.get("road_plans") as Dictionary).size() == 5, "a road on paper: %d" % (_view.get("road_plans") as Dictionary).size())
	_view.call("set_mode", "build", "house")
	await _wait(0.4)
	await _drag(Vector2i(_home.x - 5, y0 + 1), Vector2i(_home.x - 2, y0 + 2))
	_check(_mine("house", true) == 8, "houses on paper: %d" % _mine("house", true))
	_check(int((state.get("players") as Array)[0].money) >= money - 5, "plans cost nothing")

	# Copy the quarter: a frame, then one click.
	_view.call("set_mode", "copy", "")
	await _wait(0.4)
	await _drag(Vector2i(_home.x - 5, y0 + 1), Vector2i(_home.x - 2, y0 + 3))
	_check(str(_view.get("mode")) == "stamp", "the frame picks the quarter up")
	var to: Vector2i = Vector2i(_home.x + 3, y0 + 2)
	await _move(to)
	await _shot("plan_stamp")
	await _wait(0.4)
	await _left(true, to)
	await _left(false, to)
	await _wait(0.6)
	_check(_mine("house", true) == 16 and (_view.get("road_plans") as Dictionary).size() == 9, "copied as plans: %d houses, %d road" % [_mine("house", true), (_view.get("road_plans") as Dictionary).size()])
	_view.call("set_mode", "select", "")
	await _wait(0.4)
	print(_view.get("plan_text"))
	_check(str(_view.get("plan_text")).contains("16") and str(_view.get("plan_text")).contains("$516"), "the whole price is shown")
	await _shot("plan_mode")

	_net.connect("command_rejected", func(r: String) -> void: print("rejected: ", r))
	# Build one half in one frame, started on a planned road.
	_view.call("set_mode", "upgrade", "")
	await _wait(0.4)
	await _move(Vector2i(_home.x - 5, y0 + 3))
	await _left(true, Vector2i(_home.x - 5, y0 + 3))
	await _move(Vector2i(_home.x - 1, y0 + 1))
	await _left(false, Vector2i(_home.x - 1, y0 + 1))
	await _wait(0.6)
	_check(_mine("house", false) == 8 and (_view.get("road_plans") as Dictionary).size() == 4, "built: %d houses, road plans left %d" % [_mine("house", false), (_view.get("road_plans") as Dictionary).size()])
	_hud.call("handle_key", KEY_B)
	_check(not bool(_view.get("planning")), "B turns it off")

	# A house card with must-haves and needs by choice; the goal in the statistics; hiding the tutorial.
	_view.call("set_mode", "select", "")
	_view.call("select_tile", Vector2i(_home.x - 5, y0 + 1))
	await _wait(0.5)
	await _shot("needs_card")
	_hud.call("open_stats", -1, "finance")
	await _wait(1.0)
	_check(str((_hud.get("_stats") as Object).get("_goal").text).begins_with("Цель матча"), "the goal is in the statistics")
	await _shot("stats_goal")
	(_hud.get("_stats") as Object).call("close")
	guide.call("set_enabled", false)
	await _wait(0.3)
	_check(not guide.visible, "the tutorial can be hidden")
