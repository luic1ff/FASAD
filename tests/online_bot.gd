extends SceneTree
# A second player for testing online rooms (needs a running lobby; not part of the offline suite):
#   godot --headless --path . -s res://tests/online_bot.gd -- --lobby=https://game.kykyrudza.com --code=ABC123 --seconds=60
# Joins the room, founds a town near its start tile and keeps laying roads and houses like a busy player.

const NetServiceScript = preload("res://src/net/net_service.gd")


func _initialize() -> void:
	var lobby: String = "https://game.kykyrudza.com"
	var code: String = ""
	var seconds: float = 60.0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--lobby="):
			lobby = a.trim_prefix("--lobby=")
		elif a.begins_with("--code="):
			code = a.trim_prefix("--code=")
		elif a.begins_with("--seconds="):
			seconds = float(a.trim_prefix("--seconds="))
	await process_frame
	var net: Node = root.get_node_or_null("NetService")
	if net == null:
		net = NetServiceScript.new()
		net.name = "NetService"
		root.add_child(net)
	var snaps: Array = []
	net.connect("snapshot_received", func(s: Dictionary) -> void: snaps.append(s))
	net.call("join_url", lobby.replace("https://", "wss://").replace("http://", "ws://") + "/play/" + code, code)
	var t: float = 0.0
	while snaps.is_empty() and t < 20.0:
		await create_timer(0.2).timeout
		t += 0.2
	if snaps.is_empty():
		printerr("BOT: no snapshot")
		quit(1)
		return
	var pid: int = int(net.get("local_player_id"))
	var data: Object = load("res://src/sim/game_data.gd").new()
	data.call("load_all", "regions")
	var map: Object = load("res://src/sim/city_map.gd").new()
	map.call("setup_regions", data.get("city"), (data.get("regions")["deposits"] as Dictionary).keys())
	var home: Vector2i = (map.get("start_tiles") as Array)[pid % 4]
	net.call("submit_intent", "found_town", {"x": home.x, "y": home.y})
	print("BOT: player ", pid, " founding at ", home)
	var step: int = 0
	t = 0.0
	while t < seconds:
		await create_timer(1.5).timeout
		t += 1.5
		var y: int = home.y + 2 + (step % 6) * 3
		net.call("submit_intent", "build_road", {"x": home.x - 6, "y": y, "x2": home.x + 6, "y2": y})
		net.call("submit_intent", "build", {"building_id": "house", "x": home.x - 5 + step % 10, "y": y - 1, "rot": 2})
		step += 1
	print("BOT: done, snapshots ", snaps.size())
	net.call("disconnect_peer", false)
	quit(0)
