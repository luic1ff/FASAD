extends Node
# Root of the game scene. "--autostart" (after "--") starts a solo game with a demo city,
# used for headless screenshots: godot --path . --write-movie shot.png --quit-after 300 -- --autostart

const AtmosphereScript = preload("res://src/client/atmosphere.gd")
# Demo city: each building goes to the free site nearest the player's HQ, like a player would place it.
const DEMO_BUILDS: Array[String] = ["farm", "farm", "cannery", "grocery", "grocery"]


func _ready() -> void:
	# Day/night and mist run in every mode, the start menu included.
	var atmo: Node = AtmosphereScript.new()
	atmo.name = "Atmosphere"
	add_child(atmo)
	atmo.call("setup", (get_node("WorldEnvironment") as WorldEnvironment).environment, get_node("Moon"), get_node("CityView"))
	if not OS.get_cmdline_user_args().has("--autostart"):
		return
	var net: Node = get_node("/root/NetService")
	var view: Node = get_node("CityView")
	net.call("start_solo")
	while (view.get("snapshot") as Dictionary).is_empty():
		await get_tree().process_frame
	var home: Vector2i = (view.get("map") as Object).get("start_tiles")[0]
	var last: Vector2i = home
	for type_id in DEMO_BUILDS:
		var site: Dictionary = view.call("find_site", type_id, home)
		if site.is_empty():
			continue
		net.call("submit_intent", "build", {"building_id": type_id, "x": site["x"], "y": site["y"], "rot": site["rot"]})
		last = Vector2i(int(site["x"]), int(site["y"]))
		for _i in range(4): # wait for the snapshot so the next site sees this building
			await get_tree().process_frame
	net.call("request_set_speed", 3)
	view.call("select_tile", last)
	# "--look=x,y,zoom": point the camera at a tile (for screenshots). "--yaw=deg": turn the camera.
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--look="):
			var p: PackedStringArray = arg.trim_prefix("--look=").split(",")
			await get_tree().create_timer(0.5).timeout
			view.call("focus_tile", Vector2i(int(p[0]), int(p[1])))
			var rig: Node = get_node("CameraRig")
			rig.set("_target_zoom", float(p[2]))
			rig.set("_current_zoom", float(p[2]))
		elif arg.begins_with("--hour="): # screenshots: jump the solo clock to an hour of day
			var ws: Object = net.get("_world_state")
			var want: float = float(arg.trim_prefix("--hour="))
			var day_ticks: float = float(ws.call("day_ticks"))
			ws.set("tick_number", int(ws.get("tick_number")) + roundi(fposmod(want - float(ws.call("clock_hour")), 24.0) / 24.0 * day_ticks))
		elif arg.begins_with("--pitch="):
			get_node("CameraRig").set("_target_pitch", float(arg.trim_prefix("--pitch=")))
		elif arg.begins_with("--yaw="):
			get_node("CameraRig").set("_target_yaw", float(arg.trim_prefix("--yaw=")))
		elif arg.begins_with("--build="):
			await get_tree().create_timer(1.0).timeout
			view.call("set_mode", "build", arg.trim_prefix("--build="))
		elif arg == "--demo2": # screenshots: a still under the farm, a speakeasy under the shop, hot streets
			await _demo_underworld(net, view)
		elif arg == "--underworld":
			var btn: Button = get_node("HUD").get("_under_btn")
			btn.button_pressed = true
		elif arg.begins_with("--pick="):
			var q: PackedStringArray = arg.trim_prefix("--pick=").split(",")
			await get_tree().create_timer(0.3).timeout
			view.call("select_tile", Vector2i(int(q[0]), int(q[1])))


func _demo_underworld(net: Node, view: Node) -> void:
	var pid: int = int(net.get("local_player_id"))
	var hosts: Dictionary = {"farm": "still", "grocery": "speakeasy"}
	for b_var in (view.get("snapshot") as Dictionary).get("buildings", []):
		var b: Dictionary = b_var
		if int(b["owner"]) == pid and hosts.has(str(b["type"])):
			net.call("submit_intent", "build_basement", {"basement_id": hosts[str(b["type"])], "x": b["x"], "y": b["y"]})
			hosts.erase(str(b["type"]))
	var ws: Object = net.get("_world_state")
	var home: Vector2i = (view.get("map") as Object).get("start_tiles")[0]
	var di: int = int((view.get("map") as Object).call("district_at", home))
	var d: Object = (ws.get("districts") as Array)[di]
	var heat: PackedFloat32Array = d.get("heat")
	heat[pid] = 62.0
	d.set("heat", heat)
	for _i in range(20):
		await get_tree().process_frame
