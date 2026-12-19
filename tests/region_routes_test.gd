extends SceneTree
# The trade routes screen in the real scene: places picked on the map, blocks filled in the picker, the
# truck added, the route accepted and driven. Needs a window. "-- --shots=DIR" saves pictures.

const CityMapScript = preload("res://src/sim/city_map.gd")
const Commands = preload("res://src/sim/commands.gd")

var _failed: bool = false
var _shots: String = ""
var _win: Control
var _state: Object


func _check(ok: bool, what: String) -> void:
	print(("ok: " if ok else "FAIL: ") + what)
	_failed = _failed or not ok


func _wait(seconds: float) -> void:
	var end: int = Time.get_ticks_msec() + roundi(seconds * 1000.0)
	while Time.get_ticks_msec() < end:
		await process_frame


func _shot(name: String) -> void:
	if _shots != "":
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(_shots + "/" + name + ".png")


func _click(at: Vector2) -> void:
	for down in [true, false]:
		var e: InputEventMouseButton = InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.pressed = down
		e.position = root.get_final_transform() * at
		e.global_position = e.position
		Input.parse_input_event(e)
		for _i in range(3):
			await process_frame
	await _wait(0.2)


# Clicks a button of the window by its caption, its "block" mark or the good's name it shows.
func _press(caption: String) -> bool:
	for b_var in _win.find_children("*", "Button", true, false):
		var b: Button = b_var
		var hit: bool = b.text.begins_with(caption) or str(b.get_meta("block", "")) == caption
		for l in b.get_children():
			hit = hit or (l is Label and (l as Label).text == caption)
		if hit and b.is_visible_in_tree() and not b.disabled:
			await _click(b.get_global_rect().get_center())
			return true
	return false


func _map_point(tile: Vector2i) -> Vector2:
	var m: Control = _win.get("_map")
	var r: Rect2 = m.call("_fit")
	return m.global_position + (m.call("_to_screen", r, Vector2(tile)) as Vector2)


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
	var net: Node = root.get_node("NetService")
	var view: Node = scene.get_node("RegionView")
	var hud: Node = scene.get_node("RegionHUD")
	net.call("begin_solo", "regions")
	var until: int = Time.get_ticks_msec() + 40000
	while Time.get_ticks_msec() < until and (not bool(view.call("is_active")) or scene.get_node("LoadingScreen").visible):
		await process_frame
	hud.call("toggle_map", false)
	_state = net.get("_world_state")
	var map: CityMapScript = _state.get("map")
	var c: Vector2i = map.traders[0]
	var home: Vector2i = map.town_sites[0]
	for site in map.town_sites:
		if Vector2(site).distance_to(Vector2(c)) < Vector2(home).distance_to(Vector2(c)):
			home = site
	net.call("submit_intent", "found_town", {"x": home.x, "y": home.y})
	await _wait(0.8)
	var p: Object = (_state.get("players") as Array)[0]
	var hall: Object = _state.call("building", p.get("hq_id"))
	p.set("money", 50000)
	hall.get("stock")["brick"] = 9000
	for t in _way(hall.get("tile") + Vector2i(0, (hall.get("size") as Vector2i).y), c + Vector2i(2 if home.x > c.x else -2, 0)):
		Commands.apply_command(_state, {"player_id": 0, "action": "build_road", "x": t.x, "y": t.y, "x2": t.x, "y2": t.y})
	hall.get("stock").erase("brick")
	hall.get("stock")["wood"] = 50
	await _wait(0.5)

	_win = hud.get("_routes_win")
	hud.call("handle_key", KEY_T)
	await _wait(0.4)
	_check(_win.visible, "T opens the routes")
	await _shot("routes_empty")
	_check(await _press("＋  Новый маршрут"), "new route")
	await _click(_map_point(hall.get("tile")))
	await _click(_map_point(c))
	var draft: Dictionary = _win.get("_draft")
	_check(str(draft["stops"][0].get("kind", "")) == "town" and str(draft["stops"][1].get("kind", "")) == "trader", "two places from the map: %s" % [draft["stops"]])
	_check(await _press("0/load/0"), "open the load block")
	await _shot("routes_picker")
	_check(await _press("Доски"), "choose boards")
	_check(draft["stops"][0]["load"] == [["wood", 20]] and draft["stops"][1]["unload"] == ["wood"], "loaded here, sold there by itself: %s" % [draft["stops"]])
	_check(await _press("1/load/0") and await _press("Сталь"), "buy steel there")
	_check(draft["stops"][0]["unload"] == ["steel"], "and unload it at home")
	await _press("Принять")
	_check(bool(_win.get("_editing")) and str(_win.get("_error").text) != "", "no truck: it says so")
	_check(await _press("＋") and (draft["trucks"] as Array).size() == 1, "a truck added")
	await _shot("routes_editor")
	await _press("Принять")
	await _wait(0.6)
	_check(not bool(_win.get("_editing")) and (view.call("my_player")["routes"] as Array).size() == 1, "accepted")
	net.call("request_set_speed", 3)
	await _wait(14.0)
	await _shot("routes_list")
	var r: Dictionary = view.call("my_player")["routes"][0]
	_check(int(hall.get("stock").get("steel", 0)) > 0 and int(r["earned"]) != 0, "it drives: steel %d, money %d" % [int(hall.get("stock").get("steel", 0)), int(r["earned"])])
	_check(await _press("Пауза"), "pause")
	await _wait(0.5)
	_check(bool(view.call("my_player")["routes"][0]["paused"]), "paused")
	_check(await _press("Удалить"), "delete")
	await _wait(0.5)
	_check((view.call("my_player")["routes"] as Array).is_empty(), "deleted")
	hud.call("close_overlays")
	_check(not _win.visible, "Esc closes the window")
	if _failed:
		quit(1)
		return
	print("SUCCESS: region routes test passed.")
	quit(0)
