extends SceneTree
## Exercise the actual scene and settings page; optional screenshot under a rendered run.
func _initialize() -> void:
	await process_frame
	var scene: Node = load("res://scenes/game_main.tscn").instantiate()
	root.add_child(scene)
	current_scene = scene
	await process_frame
	await process_frame
	var menu: Control = scene.get_node("HUD").get("_menu_panel")
	var settings: Control = menu.get("_audio_settings")
	menu.call("_show_page", settings, settings)
	await process_frame
	var sliders: int = 0
	for child in settings.get_children():
		if child is HSlider:
			sliders += 1
	if not settings.is_visible_in_tree() or sliders != 5:
		printerr("FAIL: audio settings are not visible or missing sliders")
		quit(1)
		return
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--audio-screenshot=") and DisplayServer.get_name() != "headless":
			await RenderingServer.frame_post_draw
			root.get_texture().get_image().save_png(arg.trim_prefix("--audio-screenshot="))
	menu.call("_show_page", menu.get("_audio_credits"), menu.get("_audio_credits"))
	await process_frame
	menu.call("back")
	if not settings.visible:
		printerr("FAIL: credits back navigation")
		quit(1)
		return
	menu.call("back")
	if not (menu.get("_settings") as Control).visible:
		printerr("FAIL: audio settings back navigation")
		quit(1)
		return
	print("Audio UI: 5 sliders, credits and back navigation PASS")
	var mode: String = "city"
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--audio-mode="):
			mode = arg.trim_prefix("--audio-mode=")
	var net: Node = root.get_node("NetService")
	if net.call("start_solo", mode) != OK:
		printerr("FAIL: start real scene mode ", mode)
		quit(1)
		return
	await process_frame
	await process_frame
	var audio: Node = scene.get_node("Audio")
	var view: Node = scene.get_node("RegionView" if mode == "regions" else "CityView")
	if audio.get("_view") != view or bool(audio.get("_menu")):
		printerr("FAIL: audio did not follow the active view / menu")
		quit(1)
		return
	view.call("set_underground", true)
	if not bool(audio.get("_under")) or str(audio.get("_music_state")) != "underground":
		printerr("FAIL: underground music transition")
		quit(1)
		return
	view.call("set_underground", false)
	var heard: Array[String] = []
	audio.connect("cue_played", func(cue: String, _path: String) -> void: heard.append(cue))
	net.call("submit_intent", "buy_truck", {})
	net.call("_server_step")
	if not heard.has("command.buy_truck"):
		printerr("FAIL: actual scene did not play the acknowledged command")
		quit(1)
		return
	print("Audio scene ", mode, ": view binding, layer music and command sound PASS")
	net.call("disconnect_peer")
	scene.queue_free()
	await process_frame
	quit(0)
