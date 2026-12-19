extends SceneTree
# A truck driven by hand in the real scene: picked with the mouse, loaded from the panel, sent to the
# trader, sold, sent home and handed back. Needs a window. "-- --shots=DIR" saves pictures.

const CityMapScript = preload("res://src/sim/city_map.gd")
const Commands = preload("res://src/sim/commands.gd")

var _failed: bool = false
var _shots: String = ""
var _net: Node
var _view: Node3D
var _hud: Node
var _state: Object


func _check(ok: bool, what: String) -> void:
	print(("ok: " if ok else "FAIL: ") + what)
	_failed = _failed or not ok


func _wait(seconds: float) -> void:
	await create_timer(seconds).timeout


func _shot(name: String) -> void:
	if _shots != "":
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(_shots + "/" + name + ".png")


func _click(world: Vector3, index: MouseButton = MOUSE_BUTTON_LEFT) -> void:
	var at: Vector2 = root.get_camera_3d().unproject_position(world)
	_view.set("test_mouse", at)
	var m: InputEventMouseMotion = InputEventMouseMotion.new()
	m.position = root.get_final_transform() * at
	m.global_position = m.position
	Input.parse_input_event(m)
	for down in [true, false]:
		var e: InputEventMouseButton = InputEventMouseButton.new()
		e.button_index = index
		e.pressed = down
		e.position = m.position
		e.global_position = m.position
		Input.parse_input_event(e)
		for _i in range(3):
			await process_frame
	await _wait(0.4)


# Presses a button of the info panel by its caption.
func _press(caption: String) -> bool:
	for b in (_hud.get("_info_col") as Node).find_children("*", "Button", true, false):
		if (b as Button).text.begins_with(caption) and not (b as Button).disabled:
			(b as Button).pressed.emit()
			await _wait(0.5)
			return true
	return false


func _way(a: Vector2i, b: Vector2i) -> Array[Vector2i]:
	var map: CityMapScript = _state.get("map")
	var from: Dictionary = {a: a}
	var queue: Array[Vector2i] = [a]
	var i: int = 0
	while i < queue.size() and not from.has(b):
		for d in CityMapScript.DIRS:
			var n: Vector2i = queue[i] + d
			if not from.has(n) and map.in_bounds(n) and map.terrain_at(n) != CityMapScript.SEA and map.trader_at(n) < 0 and not (_state.get("tile_to_building") as Dictionary).has(n):
				from[n] = queue[i]
				queue.append(n)
		i += 1
	var out: Array[Vector2i] = []
	var t: Vector2i = b
	while from.has(t) and from[t] != t:
		out.append(t)
		t = from[t]
	out.append(a)
	return out


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots="):
			_shots = a.trim_prefix("--shots=")
	var scene: Node = (load("res://scenes/game_main.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	current_scene = scene
	for _i in range(5):
		await process_frame
	_net = root.get_node("NetService")
	_view = scene.get_node("RegionView")
	_hud = scene.get_node("RegionHUD")
	_net.call("begin_solo", "regions")
	var until: int = Time.get_ticks_msec() + 40000
	while Time.get_ticks_msec() < until and (not bool(_view.call("is_active")) or scene.get_node("LoadingScreen").visible):
		await process_frame
	_hud.call("toggle_map", true)
	await _wait(0.5)
	await _shot("trader_map")
	_hud.call("toggle_map", false)
	_state = _net.get("_world_state")
	var map: CityMapScript = _state.get("map")
	var c: Vector2i = map.traders[0]
	var home: Vector2i = map.town_sites[0]
	for site in map.town_sites:
		if Vector2(site).distance_to(Vector2(c)) < Vector2(home).distance_to(Vector2(c)):
			home = site
	_net.call("submit_intent", "found_town", {"x": home.x, "y": home.y})
	await _wait(0.8)
	var p: Object = (_state.get("players") as Array)[0]
	var hall: Object = _state.call("building", p.get("hq_id"))
	p.set("money", 50000)
	hall.get("stock")["brick"] = 9000
	var start: Vector2i = hall.get("tile") + Vector2i(0, (hall.get("size") as Vector2i).y)
	for t in _way(start, c + Vector2i(2 if home.x > c.x else -2, 0)):
		Commands.apply_command(_state, {"player_id": 0, "action": "build_road", "x": t.x, "y": t.y, "x2": t.x, "y2": t.y})
	hall.get("stock").erase("brick")
	hall.get("stock")["wood"] = 45
	_view.call("focus_tile", home + Vector2i(2, 4))
	await _wait(1.5)

	# The trucks wait by the hall; click one.
	var node: Node3D = null # mine: the computer players have trucks of their own
	for tid in (_view.get("_truck_nodes") as Dictionary).keys():
		if not (_view.call("truck_data", tid) as Dictionary).is_empty():
			node = (_view.get("_truck_nodes") as Dictionary)[tid]
	await _click(node.position)
	var id: int = int(_view.get("selected_truck"))
	_check(id >= 0 and (_hud.get("_info") as Control).visible, "a click picks the truck")
	await _click(_view.call("rect_center", Rect2i(hall.get("tile"), hall.get("size"))))
	await _wait(1.0)
	var truck: Dictionary = _view.call("truck_data", id)
	_check(int(_view.get("selected_truck")) == id and truck.has("store"), "a click on the hall brings it there: %s" % truck)
	_check(await _press("+20"), "load 20")
	truck = _view.call("truck_data", id)
	_check(truck["slots"][0] == ["wood", 20] and int(hall.get("stock")["wood"]) == 25, "20 boards on board: %s" % [truck["slots"]])
	await _shot("truck_load")
	_net.call("request_set_speed", 3)
	_check(await _press("К купцу"), "send to the trader")
	_view.call("focus_tile", c + Vector2i(1, 1))
	until = Time.get_ticks_msec() + 40000
	while Time.get_ticks_msec() < until and not (_view.call("truck_data", id) as Dictionary).has("trader"):
		await process_frame
	_check((_view.call("truck_data", id) as Dictionary).has("trader"), "it reaches the trader")
	await _wait(1.5)
	await _shot("truck_trade")
	var money: int = int(p.get("money"))
	_check(await _press("Продать"), "sell")
	_check(int(p.get("money")) > money + 60, "money came: %d" % (int(p.get("money")) - money))
	_check(await _press("К хранилищу"), "send home")
	until = Time.get_ticks_msec() + 40000
	while Time.get_ticks_msec() < until and not (_view.call("truck_data", id) as Dictionary).has("store"):
		await process_frame
	_check(await _press("Вернуть"), "handed back")
	_check(not (_view.call("truck_data", id) as Dictionary).has("slots"), "the town has it again")
	# Right button drops the choice; a settlement shows its prices.
	_view.call("focus_tile", c + Vector2i(1, 1))
	await _wait(1.2)
	await _click(_view.call("tile_to_world", Vector2(c + Vector2i(0, 3))), MOUSE_BUTTON_RIGHT)
	_check(int(_view.get("selected_truck")) < 0, "right button drops the truck")
	await _click(_view.call("tile_to_world", Vector2(c)))
	_check(_view.get("selected_tile") == c, "the settlement can be picked")
	await _shot("trader_prices")
	if _failed:
		quit(1)
		return
	print("SUCCESS: region truck test passed.")
	quit(0)
