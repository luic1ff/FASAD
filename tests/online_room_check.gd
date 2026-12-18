extends SceneTree
# Manual check of an online room through the lobby (not part of the offline suite: needs a running lobby).
#   godot --headless --path . -s res://tests/online_room_check.gd -- --lobby=https://game.kykyrudza.com
# Creates a «Регионы» room, joins it over WebSocket, founds a town, then a second client joins with the
# same code and must see that town but not the first player's money. quit(0) on success.

const NetServiceScript = preload("res://src/net/net_service.gd")

var _lobby: String = "http://127.0.0.1:8090"


func _fail(msg: String) -> void:
	printerr("FAIL: ", msg)
	quit(1)


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--lobby="):
			_lobby = a.trim_prefix("--lobby=")
	await process_frame # the tree must be running before HTTPRequest can be used
	var code: String = await _create_room()
	if code == "":
		return
	print("room ", code)
	var ws_base: String = _lobby.replace("https://", "wss://").replace("http://", "ws://")
	# RPCs travel by node path: each client must be "NetService" under its own multiplayer root.
	var a: Node = root.get_node_or_null("NetService")
	if a == null:
		a = NetServiceScript.new()
		a.name = "NetService"
		root.add_child(a)
	var snaps_a: Array = []
	a.connect("snapshot_received", func(s: Dictionary) -> void: snaps_a.append(s))
	a.call("join_url", "%s/play/%s" % [ws_base, code], code)
	if not await _wait(func() -> bool: return not snaps_a.is_empty(), 20.0):
		_fail("first client got no snapshot")
		return
	var first: Dictionary = snaps_a[-1]
	if str(first.get("mode", "")) != "regions":
		_fail("room is not in regions mode: %s" % first.get("mode", ""))
		return
	var pid: int = int(a.get("local_player_id"))
	var home: Vector2i = await _land_tile()
	a.call("submit_intent", "found_town", {"x": home.x, "y": home.y})
	var founded: Callable = func() -> bool:
		for p in (snaps_a[-1] as Dictionary).get("players", []):
			if int(p["player_id"]) == pid and bool((p as Dictionary).get("has_town", false)):
				return true
		return false
	if not await _wait(founded, 15.0):
		_fail("town was not founded over the network")
		return
	var second: Node = Node.new()
	second.name = "Second"
	root.add_child(second)
	set_multiplayer(MultiplayerAPI.create_default_interface(), second.get_path())
	var b: Node = NetServiceScript.new()
	b.name = "NetService"
	second.add_child(b)
	var snaps_b: Array = []
	b.connect("snapshot_received", func(s: Dictionary) -> void: snaps_b.append(s))
	b.call("join_url", "%s/play/%s" % [ws_base, code], code)
	if not await _wait(func() -> bool: return not snaps_b.is_empty(), 20.0):
		_fail("second client got no snapshot")
		return
	var seen_hall: bool = false
	for e in (snaps_b[-1] as Dictionary).get("buildings", []):
		if str(e["type"]) == "town_hall" and int(e["owner"]) == pid:
			seen_hall = true
	var leak: bool = ((snaps_b[-1] as Dictionary)["players"] as Array)[pid].has("money")
	if not seen_hall or leak:
		_fail("second client: sees rival hall %s, sees rival money %s" % [seen_hall, leak])
		return
	print("players %d and %d in room %s; snapshots %d / %d" % [pid, int(b.get("local_player_id")), code, snaps_a.size(), snaps_b.size()])
	print("SUCCESS: online room works.")
	a.call("disconnect_peer", false)
	b.call("disconnect_peer", false)
	quit(0)


func _create_room() -> String:
	var http: HTTPRequest = HTTPRequest.new()
	root.add_child(http)
	http.request(_lobby + "/api/rooms", ["content-type: application/json"], HTTPClient.METHOD_POST, JSON.stringify({"mode": "regions"}))
	var res: Array = await http.request_completed
	if int(res[1]) != 201:
		_fail("lobby answered %d: %s" % [int(res[1]), (res[3] as PackedByteArray).get_string_from_utf8()])
		return ""
	return str((JSON.parse_string((res[3] as PackedByteArray).get_string_from_utf8()) as Dictionary).get("code", ""))


# A dry tile near player 0's start (the client builds the same world from the same seed).
func _land_tile() -> Vector2i:
	var data: Object = load("res://src/sim/game_data.gd").new()
	data.call("load_all", "regions")
	var map: Object = load("res://src/sim/city_map.gd").new()
	map.call("setup_regions", data.get("city"), (data.get("regions")["deposits"] as Dictionary).keys())
	var s: Vector2i = (map.get("start_tiles") as Array)[0]
	for r in range(40):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				var t: Vector2i = s + Vector2i(dx, dy)
				var ok: bool = true
				for k in [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
					if not bool(map.call("is_land", t + k)):
						ok = false
				if ok:
					return t
	return s


func _wait(cond: Callable, seconds: float) -> bool:
	var t: float = 0.0
	while t < seconds:
		if bool(cond.call()):
			return true
		await process_frame
		t += 1.0 / 60.0
		await create_timer(0.05).timeout
		t += 0.05
	return bool(cond.call())
