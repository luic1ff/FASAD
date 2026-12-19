extends Node
# Root of the game scene. "--autostart" (after "--") starts a solo game with a demo city,
# used for headless screenshots: godot --path . --write-movie shot.png --quit-after 300 -- --autostart

const AtmosphereScript = preload("res://src/client/atmosphere.gd")
const RegionViewScript = preload("res://src/client/region_view.gd")
const RegionHudScript = preload("res://src/client/ui/region_hud.gd")
const LoadingScreenScript = preload("res://src/client/ui/loading_screen.gd")
const Regions = preload("res://src/sim/regions.gd")
# Demo city: each building goes to the free site nearest the player's HQ, like a player would place it.
const DEMO_BUILDS: Array[String] = ["farm", "farm", "cannery", "grocery", "grocery"]


func _ready() -> void:
	# Day/night and mist run in every mode, the start menu included.
	var atmo: Node = AtmosphereScript.new()
	atmo.name = "Atmosphere"
	add_child(atmo)
	atmo.call("setup", (get_node("WorldEnvironment") as WorldEnvironment).environment, get_node("Moon"), get_node("CityView"))
	# «Регионы»: its own world view and HUD; the city HUD keeps the menu and hands the screen over.
	var region_view: Node3D = RegionViewScript.new()
	region_view.name = "RegionView"
	add_child(region_view)
	var region_hud: CanvasLayer = RegionHudScript.new()
	region_hud.name = "RegionHUD"
	add_child(region_hud)
	region_hud.call("setup", region_view, get_node("HUD"))
	get_node("HUD").call("set_regions", region_view, region_hud)
	get_node("Audio").call("setup_views", self)
	var hud: Node = get_node("HUD")
	var loading: CanvasLayer = LoadingScreenScript.new()
	loading.name = "LoadingScreen"
	add_child(loading)
	loading.call("setup", get_node("/root/NetService"), region_view, get_node("CityView"), hud.call("_make_theme"), hud.get("_font_title"), hud.get("_menu_panel").get("_art"))
	for arg in OS.get_cmdline_user_args(): # "--join=CODE": enter an online room straight away (testing)
		if arg.begins_with("--join="):
			await get_tree().create_timer(0.5).timeout
			get_node("HUD").get("_menu_panel").call("_enter_room", arg.trim_prefix("--join="))
			return
		if arg.begins_with("--lan="): # "--lan=ADDR:PORT": join a LAN server straight away and found a town (testing)
			await get_tree().create_timer(0.5).timeout
			var net: Node = get_node("/root/NetService")
			var parts: PackedStringArray = arg.trim_prefix("--lan=").split(":")
			net.connect("command_rejected", func(r: String) -> void: print("LAN rejected: ", r))
			net.connect("command_succeeded", func(c: String, _d: Dictionary) -> void: print("LAN ok: ", c))
			net.call("join_server", parts[0], int(parts[1]) if parts.size() > 1 else 7777)
			while int(net.get("local_player_id")) < 0 or (net.get("world_blob") as PackedByteArray).is_empty():
				await get_tree().process_frame
			await get_tree().create_timer(1.0).timeout
			var map: Object = preload("res://src/sim/city_map.gd").new()
			map.call("from_blob", net.get("world_blob"))
			var home: Vector2i = (map.get("start_tiles") as Array)[int(net.get("local_player_id"))]
			net.call("submit_intent", "found_town", {"x": home.x, "y": home.y})
			return
	if OS.get_cmdline_user_args().has("--regions"):
		await _demo_regions(region_view)
		return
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
		elif arg == "--under":
			view.call("set_underground", true)
		elif arg == "--journal": # screenshots: open the journal window
			await get_tree().create_timer(1.5).timeout
			get_node("HUD").call("_toggle_journal", true)
		elif arg == "--underworld":
			var btn: Button = get_node("HUD").get("_heat_btn")
			btn.button_pressed = true
		elif arg.begins_with("--pick="):
			var q: PackedStringArray = arg.trim_prefix("--pick=").split(",")
			await get_tree().create_timer(0.3).timeout
			view.call("select_tile", Vector2i(int(q[0]), int(q[1])))


# Screenshots of the regions mode: "-- --regions [--village] [--look=x,y,zoom] [--pick=x,y]".
func _demo_regions(view: Node) -> void:
	var net: Node = get_node("/root/NetService")
	net.call("begin_solo", "regions")
	while not bool(view.call("is_active")):
		await get_tree().process_frame
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var ws: Object = net.get("_world_state")
	var map: Object = ws.get("map")
	var home: Vector2i = (map.get("start_tiles") as Array)[0]
	if args.has("--hall"): # screenshots: a fresh town hall with no road yet
		net.call("submit_intent", "found_town", {"x": home.x, "y": home.y})
		await _frames(3)
	if args.has("--village"):
		net.call("submit_intent", "found_town", {"x": home.x, "y": home.y})
		await _frames(3)
		var hy: int = home.y + 2
		net.call("submit_intent", "build_road", {"x": home.x - 12, "y": hy, "x2": home.x + 13, "y2": hy})
		await _frames(2)
		for sx in [-9, -4, 5, 10]:
			net.call("submit_intent", "build_road", {"x": home.x + int(sx), "y": hy - 6, "x2": home.x + int(sx), "y2": hy + 6})
			await _frames(2)
		net.call("submit_intent", "build_road", {"x": home.x - 9, "y": hy + 4, "x2": home.x + 10, "y2": hy + 4})
		await _frames(2)
		var plan: Array = [["lumberjack", Vector2i(11, -3)], ["lumber_camp", Vector2i(8, -3)], ["market", Vector2i(0, 3)], ["wheat_farm", Vector2i(-12, 6)],
			["bakery", Vector2i(-7, 4)], ["sheep_farm", Vector2i(13, 6)], ["tailor", Vector2i(7, 4)]]
		for i in range(12):
			plan.append(["house", Vector2i(-3 + i % 6, 1 + (i / 6) * 2)])
		var hall_stock: Object = ws.call("building", int((ws.get("players") as Array)[0].get("hq_id")))
		(hall_stock.get("stock") as Dictionary)["wood"] = 60
		for item in plan:
			var site: Dictionary = _region_site(ws, str(item[0]), home + (item[1] as Vector2i))
			if not site.is_empty():
				net.call("submit_intent", "build", {"building_id": str(item[0]), "x": site["x"], "y": site["y"], "rot": site["rot"]})
				await _frames(2)
		net.call("request_set_speed", 3)
	for arg in args:
		if arg.begins_with("--look="):
			var p: PackedStringArray = arg.trim_prefix("--look=").split(",")
			await get_tree().create_timer(0.3).timeout
			view.call("focus_tile", Vector2i(int(p[0]), int(p[1])) if int(p[0]) >= 0 else home)
			get_node("CameraRig").set("_target_zoom", float(p[2]))
			get_node("CameraRig").set("_current_zoom", float(p[2]))
		elif arg.begins_with("--tunnel="): # screenshots: a road through the mountain on row y near x ("--tunnel=x,y")
			var tp: PackedStringArray = arg.trim_prefix("--tunnel=").split(",")
			var tmap: Object = ws.get("map")
			var ty: int = int(tp[1])
			var run_a: int = -1
			var run_b: int = -1
			for tx in range(int(tp[0]) - 70, int(tp[0]) + 70):
				var m: bool = bool(tmap.call("is_mountain", Vector2i(tx, ty)))
				if m and run_a < 0 and bool(tmap.call("is_land", Vector2i(tx - 1, ty))):
					run_a = tx
				elif not m and run_a >= 0 and bool(tmap.call("is_land", Vector2i(tx, ty))):
					run_b = tx
					break
			if run_b > run_a and run_a >= 0:
				for tx2 in range(run_a - 4, run_b + 4):
					tmap.call("set_road", Vector2i(tx2, ty), 0)
				print("TUNNEL ", run_a, "..", run_b, " row ", ty)
			else:
				print("TUNNEL none on row ", ty, " ", run_a)
		elif arg.begins_with("--yaw="):
			get_node("CameraRig").set("_target_yaw", float(arg.trim_prefix("--yaw=")))
		elif arg.begins_with("--pitch="):
			get_node("CameraRig").set("_target_pitch", float(arg.trim_prefix("--pitch=")))
		elif arg.begins_with("--pick="):
			var q: PackedStringArray = arg.trim_prefix("--pick=").split(",")
			await get_tree().create_timer(2.0).timeout
			view.call("select_tile", home + Vector2i(int(q[0]), int(q[1])))
		elif arg.begins_with("--stats="): # screenshots: the statistics window on a tab (production / storage / finance / people)
			await get_tree().create_timer(3.0).timeout
			get_node("RegionHUD").call("open_stats", -1, arg.trim_prefix("--stats="))
		elif arg == "--upgrade": # screenshots: bricks in the hall, then every ready house becomes Рабочие
			await get_tree().create_timer(20.0).timeout
			var hall2: Object = ws.call("building", int((ws.get("players") as Array)[0].get("hq_id")))
			(hall2.get("stock") as Dictionary)["brick"] = 40
			for _try in range(12):
				for h_var in (ws.get("buildings") as Dictionary).values():
					if str((h_var as Object).get("type_id")) == "house" and int((h_var as Object).get("tier")) == 0:
						net.call("submit_intent", "upgrade_house", {"x": int((h_var as Object).get("tile").x), "y": int((h_var as Object).get("tile").y), "all": 1})
						break
				await get_tree().create_timer(4.0).timeout
		elif arg.begins_with("--group="): # screenshots: open a chain's flyout in the build menu
			await get_tree().create_timer(1.5).timeout
			get_node("RegionHUD").call("_toggle", "group:" + arg.trim_prefix("--group="))
		elif arg == "--nomap": # screenshots: close the start region map
			await get_tree().create_timer(1.0).timeout
			get_node("RegionHUD").call("toggle_map", false)
		elif arg == "--plan": # screenshots: two blueprints next to the village and the planning tool on
			await get_tree().create_timer(2.0).timeout
			for k in range(2):
				var site2: Dictionary = _region_site(ws, "wheat_farm", home + Vector2i(-12 + k * 3, -6))
				if not site2.is_empty():
					net.call("submit_intent", "build", {"building_id": "wheat_farm", "x": site2["x"], "y": site2["y"], "rot": site2["rot"], "blueprint": 1})
					await _frames(2)
			view.set("planning", true)
		elif arg.begins_with("--mode="):
			await get_tree().create_timer(0.5).timeout
			view.call("set_mode", "build", arg.trim_prefix("--mode="))
		elif arg == "--mafia": # screenshots: a saloon with a speakeasy below, a still, tunnels, dirty money and heat
			await _demo_mafia(net, ws, home)
		elif arg == "--under":
			await get_tree().create_timer(1.0).timeout
			view.call("set_underground", true)
			var bar_front: Object = _first_of(ws, "saloon")
			if bar_front != null: # screenshots: frame the cellars
				view.call("focus_tile", (bar_front.get("tile") as Vector2i) + Vector2i(-3, 1))
		elif arg.begins_with("--select="):
			var s2: PackedStringArray = arg.trim_prefix("--select=").split(",")
			await get_tree().create_timer(1.0).timeout
			var saloon: Object = _first_of(ws, "saloon")
			var base: Vector2i = (saloon.get("tile") as Vector2i) if saloon != null else home
			view.call("select_tile", base + Vector2i(int(s2[0]), int(s2[1])))


func _first_of(ws: Object, type_id: String) -> Object:
	for b_var in (ws.get("buildings") as Dictionary).values():
		if str((b_var as Object).get("type_id")) == type_id and int((b_var as Object).get("owner")) == 0:
			return b_var
	return null


func _demo_mafia(net: Node, ws: Object, home: Vector2i) -> void:
	await get_tree().create_timer(2.0).timeout
	var site: Dictionary = _region_site(ws, "saloon", home + Vector2i(2, -2))
	if site.is_empty():
		return
	net.call("submit_intent", "build", {"building_id": "saloon", "x": site["x"], "y": site["y"], "rot": site["rot"]})
	await _frames(3)
	var saloon: Object = _first_of(ws, "saloon")
	if saloon == null:
		return
	var t0: Vector2i = saloon.get("tile")
	for dx in range(-6, 2):
		ws.call("dig", 0, t0 + Vector2i(dx, 0))
		ws.call("dig", 0, t0 + Vector2i(dx, 1))
	for dy in range(1, 5):
		ws.call("dig", 0, t0 + Vector2i(-6, dy))
	ws.set("dig_version", int(ws.get("dig_version")) + 1)
	var bar: Object = ws.call("add_under", 0, "speakeasy", t0, 0)
	var still_room: Object = ws.call("add_under", 0, "still", t0 + Vector2i(-2, 0), 0)
	var vat_room: Object = ws.call("add_under", 0, "mash_vat", t0 + Vector2i(-4, 0), 0)
	ws.call("add_under", 0, "stash", t0 + Vector2i(-6, 1), 0)
	(bar.get("stock") as Dictionary)["moonshine"] = 14
	ws.set("nets_dirty", true)
	var p0: Object = (ws.get("players") as Array)[0]
	p0.set("dirty", 1450)
	saloon.set("launder", 1)
	var d: Object = (ws.get("districts") as Array)[int(saloon.get("district"))]
	(d.get("heat") as PackedFloat32Array)[0] = 42.0
	var heat: PackedFloat32Array = d.get("heat")
	heat[0] = 42.0
	d.set("heat", heat)
	((d.get("heat_src") as Array)[0] as Dictionary)["still"] = 14.0
	((d.get("heat_src") as Array)[0] as Dictionary)["sales"] = 6.0
	get_node("RegionHUD").set("_cases_open", true)
	# "--police=watch|check|search|raid": screenshots of the visible police (police_view.gd); "--board" opens the case board.
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--police="):
			var stage: int = {"watch": 4, "check": 2, "search": 3, "raid": 3}.get(arg.trim_prefix("--police="), 2)
			var ev: PackedFloat32Array = d.get("evidence")
			ev[0] = 28.0 if stage == 4 else (52.0 if stage == 2 else 81.0)
			d.set("evidence", ev)
			var file: Dictionary = (d.get("case_file") as Array)[0]
			if still_room != null:
				file[int(still_room.get("id"))] = true
			if vat_room != null and stage != 4:
				file[int(vat_room.get("id"))] = true
			if bar != null and stage == 3:
				file[int(bar.get("id"))] = true
			heat[0] = 75.0 if stage == 3 else 55.0
			d.set("heat", heat)
			var st: PackedInt32Array = d.get("case_stage")
			var tm: PackedInt32Array = d.get("case_timer")
			var tg: PackedInt32Array = d.get("case_target")
			st[0] = stage
			tm[0] = 6 if arg.ends_with("raid") else 55
			tg[0] = int(saloon.get("id"))
			d.set("case_stage", st)
			d.set("case_timer", tm)
			d.set("case_target", tg)
			var rv: Node = get_node_or_null("RegionView")
			if rv != null:
				rv.call("focus_tile", t0 + Vector2i(1, 0))
				get_node("CameraRig").set("_target_zoom", 34.0)
				get_node("CameraRig").set("_current_zoom", 34.0)
				net.call("request_set_speed", 1)
			if OS.get_cmdline_user_args().has("--board"):
				await get_tree().create_timer(1.5).timeout
				var board: Control = get_node("RegionHUD").get("_board")
				board.call("open", int(saloon.get("district")))


func _frames(n: int) -> void: # the server steps at the tick rate: give each intent time to land
	await get_tree().create_timer(0.12 * float(n)).timeout


func _region_site(ws: Object, type_id: String, near: Vector2i) -> Dictionary:
	var commands: GDScript = load("res://src/sim/commands.gd")
	for r in range(12):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				for rot in range(4):
					if str(commands.call("build_block_reason", ws, 0, type_id, near + Vector2i(dx, dy), rot)) == "":
						return {"x": near.x + dx, "y": near.y + dy, "rot": rot}
	return {}


func _demo_underworld(net: Node, view: Node) -> void:
	# A tunnel from the farm, a vat and a still beside it; a bar under the grocery; hot streets.
	var pid: int = int(net.get("local_player_id"))
	var ws: Object = net.get("_world_state")
	var farm: Dictionary = {}
	var shop: Dictionary = {}
	for b_var in (view.get("snapshot") as Dictionary).get("buildings", []):
		var b: Dictionary = b_var
		if int(b["owner"]) != pid:
			continue
		if str(b["type"]) == "farm" and farm.is_empty():
			farm = b
		elif str(b["type"]) == "grocery" and shop.is_empty():
			shop = b
	var ps: Object = (ws.get("players") as Array)[pid]
	ps.set("dirty", int(ps.get("dirty")) + 4000)
	if not farm.is_empty():
		var fx: int = int(farm["x"])
		var fy: int = int(farm["y"])
		net.call("submit_intent", "dig", {"x": fx, "y": fy, "x2": fx + 3, "y2": fy + 1})
		await get_tree().create_timer(0.3).timeout
		net.call("submit_intent", "build_under", {"building_id": "mash_vat", "x": fx + 2, "y": fy, "rot": 0})
		net.call("submit_intent", "build_under", {"building_id": "still", "x": fx + 3, "y": fy, "rot": 0})
		net.call("submit_intent", "build_under", {"building_id": "stash", "x": fx + 2, "y": fy + 1, "rot": 0})
	if not shop.is_empty():
		var sx: int = int(shop["x"])
		var sy: int = int(shop["y"])
		net.call("submit_intent", "dig", {"x": sx, "y": sy, "x2": sx + 1, "y2": sy})
		await get_tree().create_timer(0.3).timeout
		net.call("submit_intent", "build_under", {"building_id": "speakeasy", "x": sx, "y": sy, "rot": 0})
	var home: Vector2i = (view.get("map") as Object).get("start_tiles")[0]
	var di: int = int((view.get("map") as Object).call("district_at", home))
	var d: Object = (ws.get("districts") as Array)[di]
	var heat: PackedFloat32Array = d.get("heat")
	heat[pid] = 62.0
	d.set("heat", heat)
	for _i in range(20):
		await get_tree().process_frame

