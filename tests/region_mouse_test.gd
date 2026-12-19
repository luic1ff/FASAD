extends SceneTree
# The building tools of «Регионы» driven by a real mouse in the real scene: strips of houses, frames
# that take one kind, the right button as a way out, dragging a building, plans. Needs a window.
# "-- --shots=DIR" saves pictures.

const Regions = preload("res://src/sim/regions.gd")

var _failed: bool = false
var _shots: String = ""
var _net: Node
var _view: Node3D
var _hud: Node
var _home: Vector2i


func _check(ok: bool, what: String) -> void:
	print(("ok: " if ok else "FAIL: ") + what)
	_failed = _failed or not ok


func _frames(n: int) -> void:
	for _i in range(n):
		await process_frame


func _shot(name: String) -> void:
	if _shots != "":
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(_shots + "/" + name + ".png")


func _spot(t: Vector2i) -> Vector2:
	return root.get_camera_3d().unproject_position(_view.call("tile_to_world", Vector2(t)))


func _move(t: Vector2i) -> void:
	var at: Vector2 = _spot(t)
	_view.set("test_mouse", at)
	var e: InputEventMouseMotion = InputEventMouseMotion.new()
	e.position = root.get_final_transform() * at # events come in window pixels
	e.global_position = e.position
	Input.parse_input_event(e)
	await _frames(3)


func _button(index: MouseButton, down: bool, t: Vector2i) -> void:
	var e: InputEventMouseButton = InputEventMouseButton.new()
	e.button_index = index
	e.pressed = down
	e.position = root.get_final_transform() * _spot(t)
	e.global_position = e.position
	Input.parse_input_event(e)
	await _frames(3)


func _drag(a: Vector2i, b: Vector2i, shot: String = "", cancel: bool = false) -> void:
	await _move(a)
	await _button(MOUSE_BUTTON_LEFT, true, a)
	await _move(b)
	if shot != "":
		await _shot(shot)
	if cancel:
		await _button(MOUSE_BUTTON_RIGHT, true, b)
		await _button(MOUSE_BUTTON_RIGHT, false, b)
	await _button(MOUSE_BUTTON_LEFT, false, b)
	await create_timer(0.5).timeout


func _mode(m: String, type_id: String = "") -> void:
	_view.call("set_mode", m, type_id)
	await create_timer(0.4).timeout # the view ignores clicks right after a tool change


func _mine(type_id: String, plans: bool = false) -> int:
	var n: int = 0
	for e in (_view.get("_buildings_by_id") as Dictionary).values():
		if str(e["type"]) == type_id and bool(e.get("blueprint", false)) == plans:
			n += 1
	return n


func _roads() -> int:
	return (_view.get("map") as Object).get("road_owner").count(0)


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots="):
			_shots = a.trim_prefix("--shots=")
	var scene: Node = (load("res://scenes/game_main.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	current_scene = scene
	await _frames(5)
	_net = root.get_node("NetService")
	_view = scene.get_node("RegionView")
	_hud = scene.get_node("RegionHUD")
	_net.call("begin_solo", "regions")
	var until: int = Time.get_ticks_msec() + 40000
	while Time.get_ticks_msec() < until and (not bool(_view.call("is_active")) or scene.get_node("LoadingScreen").visible):
		await process_frame
	await create_timer(0.5).timeout
	_hud.call("toggle_map", false)
	var state: Object = _net.get("_world_state")
	var map: Object = state.get("map")
	for y in range(20, int(map.get("height")) - 20, 2): # flat, dry land
		for x in range(25, int(map.get("width")) - 25, 2):
			if _home != Vector2i.ZERO:
				break
			var fine: bool = true
			for yy in range(-9, 10):
				for xx in range(-14, 15):
					var t: Vector2i = Vector2i(x + xx, y + yy)
					if not map.call("is_land", t) or map.call("is_mountain", t) or map.call("district_at", t) != map.call("district_at", Vector2i(x, y)):
						fine = false
			if fine:
				_home = Vector2i(x, y)
	_net.call("submit_intent", "found_town", {"x": _home.x, "y": _home.y})
	await create_timer(0.8).timeout
	var y0: int = _home.y + 3
	_net.call("submit_intent", "build_road", {"x": _home.x - 8, "y": y0, "x2": _home.x + 8, "y2": y0})
	_net.call("submit_intent", "build_road", {"x": _home.x - 8, "y": y0 + 3, "x2": _home.x + 8, "y2": y0 + 3})
	_net.call("submit_intent", "build_road", {"x": _home.x, "y": _home.y + 2, "x2": _home.x, "y2": y0})
	_view.call("focus_tile", _home + Vector2i(4, 8)) # the town above the build menu
	(state.call("building", state.get("players")[0].hq_id) as Object).get("stock")["wood"] = 50
	await create_timer(1.2).timeout

	await _mode("build", "house")
	await _drag(Vector2i(_home.x - 6, y0 + 1), Vector2i(_home.x - 3, y0 + 2), "drag_build")
	_check(_mine("house") == 8, "a strip of 2 x 4 houses: %d" % _mine("house"))
	await _drag(Vector2i(_home.x + 1, y0 + 1), Vector2i(_home.x + 4, y0 + 2), "", true)
	_check(_mine("house") == 8 and str(_view.get("mode")) == "build", "right button drops the frame, the tool stays (%d, %s)" % [_mine("house"), _view.get("mode")])
	_view.set("planning", true)
	await _drag(Vector2i(_home.x + 1, y0 + 1), Vector2i(_home.x + 4, y0 + 2), "drag_plan")
	_check(_mine("house", true) == 8, "plans: %d" % _mine("house", true))
	_view.set("planning", false)

	await _mode("upgrade")
	await _drag(Vector2i(_home.x + 1, y0 + 1), Vector2i(_home.x + 4, y0 + 1), "drag_upgrade")
	_check(_mine("house", true) == 4 and _mine("house") == 12, "the frame builds the plans inside it (%d plans, %d houses)" % [_mine("house", true), _mine("house")])

	var roads: int = _roads()
	await _mode("demolish")
	await _drag(Vector2i(_home.x - 2, y0 + 3), Vector2i(_home.x + 6, y0 - 3), "", true)
	_check(_roads() == roads and _mine("house") == 12, "cancelled demolition takes nothing (%d of %d roads, %d houses)" % [_roads(), roads, _mine("house")])
	await _drag(Vector2i(_home.x + 4, y0 + 3), Vector2i(_home.x + 1, y0 - 3), "drag_demolish")
	_check(_roads() == roads - 8 and _mine("house") == 12, "a frame from a road takes only roads: %d" % (roads - _roads()))

	await _mode("select")
	var from: Vector2i = Vector2i(_home.x - 3, y0 + 1)
	var to: Vector2i = Vector2i(_home.x - 1, y0 + 1)
	await _drag(from, to, "drag_move")
	_check((_view.call("building_at", from) as Dictionary).is_empty() and str((_view.call("building_at", to) as Dictionary).get("type", "")) == "house", "a house dragged with the left button")
	_check(str(_view.get("mode")) == "select", "back to the pointer after the move")
	await _move(to)
	await _button(MOUSE_BUTTON_LEFT, true, to)
	await _button(MOUSE_BUTTON_LEFT, false, to)
	_check(_view.get("selected_tile") == to, "a plain click still selects (%s, %s, hover %s)" % [_view.get("selected_tile"), to, _view.get("hovered_tile")])

	# A group opens right over its card.
	for k in (_hud.get("_order") as Array):
		if str(k).begins_with("chain:") or not _hud.get("_data").buildings.has(k) and str(k) != "road":
			_hud.call("_toggle", k)
			break
	await _frames(5)
	var popup: Control = _hud.get("_popup")
	if popup != null:
		_check(popup.visible, "a group opens")
	await _shot("menu_group")
	_hud.call("_close_popup")

	# Deposits from above.
	var marks: Array = _view.get("_deposit_marks")
	_check(marks.size() > 10, "deposit icons: %d" % marks.size())
	var near: Node3D = marks[0]
	for m in marks:
		if (m as Node3D).position.distance_to(_view.call("tile_to_world", Vector2(_home))) < near.position.distance_to(_view.call("tile_to_world", Vector2(_home))):
			near = m
	_view.call("focus_tile", near.get_meta("tile"))
	await create_timer(1.5).timeout
	await _shot("deposits")
	_view.call("select_tile", _home)
	await create_timer(0.5).timeout
	await _shot("hall_info")
	if _failed:
		quit(1)
		return
	print("SUCCESS: region mouse test passed.")
	quit(0)
