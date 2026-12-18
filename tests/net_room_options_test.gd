extends SceneTree
# Online room settings: a room server starts with default settings; the player in slot 0 sends theirs once
# seated and the server remakes the map with them. A second player (or a second try) cannot change them.

const NetScript = preload("res://src/net/net_service.gd")

var _failed: bool = false


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failed = true
		printerr("FAIL: ", message)


func _wait_for(check: Callable, ms: int = 30000) -> bool:
	var deadline: int = Time.get_ticks_msec() + ms
	while not check.call() and Time.get_ticks_msec() < deadline:
		await process_frame
	return bool(check.call())


func _client(name: String) -> Node:
	var holder: Node = Node.new()
	holder.name = name
	root.add_child(holder)
	set_multiplayer(MultiplayerAPI.create_default_interface(), holder.get_path())
	var c: Node = NetScript.new()
	c.name = "NetService" # RPCs travel by node path
	holder.add_child(c)
	return c


func _initialize() -> void:
	await process_frame
	var host: Node = root.get_node("NetService")
	var port: int = 29000 + (OS.get_process_id() % 9000)
	if host.call("start_server", port, true, "regions") != OK:
		printerr("FAIL: test server could not bind")
		quit(1)
		return
	var default_regions: int = int(host.get("_world_state").map.district_count())
	var a: Node = _client("RoomCreator")
	a.set("room_options_to_send", {"regions": 4, "start_money": 15000, "goal": "none", "police": 1.5})
	a.call("join_server", "127.0.0.1", port)
	_check(await _wait_for(func() -> bool: return int(a.get("local_player_id")) == 0), "creator gets slot 0")
	_check(await _wait_for(func() -> bool: return int(host.get("_world_state").map.district_count()) == 4 and not bool(host.get("is_loading"))), "server remade the map with 4 regions (was %d)" % default_regions)
	var ws: Object = host.get("_world_state")
	_check(ws.players[0].active and ws.players[0].money == 15000, "creator starts with $15000, has %d" % ws.players[0].money)
	_check(ws.options.get("goal") == "none", "goal none on the server")
	var b: Node = _client("SecondPlayer")
	b.call("join_server", "127.0.0.1", port)
	_check(await _wait_for(func() -> bool: return int(b.get("local_player_id")) == 1), "second player gets slot 1")
	(b as Object).call("rpc_id", 1, "_rpc_set_match_options", {"regions": 12})
	a.call("rpc_id", 1, "_rpc_set_match_options", {"regions": 12})
	for _i in range(60):
		await process_frame
	_check(int(host.get("_world_state").map.district_count()) == 4 and not bool(host.get("is_loading")), "settings cannot change a second time")
	print("ROOM OPTIONS: default %d regions -> 4, money %d" % [default_regions, ws.players[0].money])
	if _failed:
		quit(1)
	else:
		print("SUCCESS: room options test passed.")
		quit(0)
