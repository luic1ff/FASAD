extends SceneTree
# The loading screen in the real scene: solo start, rematch, cancel and the old city. Run with a window
# ("-- --shots=DIR" saves pictures) or headless.

var _failed: bool = false
var _shots: String = ""
var _net: Node
var _view: Node
var _screen: CanvasLayer


func _check(ok: bool, what: String) -> void:
	print(("ok: " if ok else "FAIL: ") + what)
	_failed = _failed or not ok


func _wait(cond: Callable, seconds: float) -> bool:
	var end: int = Time.get_ticks_msec() + roundi(seconds * 1000.0)
	while Time.get_ticks_msec() < end:
		if bool(cond.call()):
			return true
		await process_frame
	return false


func _shot(name: String) -> void:
	if _shots != "":
		await process_frame
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(_shots + "/" + name + ".png")


# Waits for the match; returns the longest frame in msec.
func _until_ready(name: String) -> int:
	var worst: int = 0
	var last: int = Time.get_ticks_msec()
	var frames: int = 0
	var start: int = last
	while Time.get_ticks_msec() - start < 30000 and not (bool(_view.call("is_active")) and not _screen.visible):
		await process_frame
		worst = maxi(worst, Time.get_ticks_msec() - last)
		last = Time.get_ticks_msec()
		frames += 1
		if frames == 40:
			await _shot(name)
			last = Time.get_ticks_msec()
	print("%s: %d ms, %d frames, longest %d ms" % [name, Time.get_ticks_msec() - start, frames, worst])
	return worst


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
	_screen = scene.get_node("LoadingScreen")
	_check(not _screen.visible, "hidden in the menu")

	_net.call("begin_solo", "regions")
	_check(_screen.visible, "shown at once")
	await _until_ready("solo")
	_check(bool(_view.call("is_active")) and not _screen.visible, "solo: the match is open, the screen is gone")
	_check(bool(scene.get_node("RegionHUD").call("is_open")), "solo: regions HUD is open")
	var first: int = int((_view.get("map") as Object).get("world_seed"))

	_net.call("request_rematch")
	_check(_screen.visible and bool(_net.get("is_loading")), "rematch: shown")
	await _until_ready("rematch")
	_check(not _screen.visible and int((_view.get("map") as Object).get("world_seed")) == int((_net.get("_world_state") as Object).get("map").get("world_seed")), "rematch: the new map is on the screen")
	print("maps %d -> %d" % [first, int((_view.get("map") as Object).get("world_seed"))])

	_net.call("disconnect_peer")
	await _wait(func() -> bool: return false, 0.5)
	_net.call("begin_solo", "regions")
	await _wait(func() -> bool: return false, 0.3)
	_screen.call("_on_cancel") # while the map is made
	await _wait(func() -> bool: return false, 4.0)
	_check(not _screen.visible and int(_net.get("local_player_id")) < 0, "cancel: back in the menu, no match")

	_net.call("begin_solo", "regions")
	await _wait(func() -> bool: return bool(_view.get("_building")), 20.0)
	_net.call("disconnect_peer") # while the 3D world is built
	await _wait(func() -> bool: return false, 2.0)
	_check(not _screen.visible and not bool(_view.call("is_active")) and not bool(_view.get("_building")), "leaving in the middle of the build")

	_net.call("begin_solo", "regions")
	await _until_ready("again")
	_check(bool(_view.call("is_active")), "a match after the cancelled ones")

	_net.call("disconnect_peer")
	_net.call("begin_solo", "city")
	var city: Node = scene.get_node("CityView")
	await _wait(func() -> bool: return not _screen.visible and int(_net.get("local_player_id")) >= 0, 10.0)
	_check(not _screen.visible and bool(city.get("visible")), "city: open, the screen is gone")
	if _failed:
		quit(1)
		return
	print("SUCCESS: loading screen test passed.")
	quit(0)
