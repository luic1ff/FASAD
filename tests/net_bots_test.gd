extends SceneTree
# Bots on a server: a «Регионы» server with three bots keeps seat 0 for the first person; the next
# person, with no free seat left, takes over a bot's seat and its town; snapshots say who is a bot.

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
	c.name = "NetService"
	holder.add_child(c)
	return c


func _initialize() -> void:
	await process_frame
	var host: Node = root.get_node("NetService")
	host.set("match_options", {"bots": 3, "regions": 4})
	var port: int = 30000 + (OS.get_process_id() % 9000)
	if host.call("start_server", port, false, "regions") != OK: # a host plays seat 0
		printerr("FAIL: test server could not bind")
		quit(1)
		return
	var ws: Object = host.get("_world_state")
	_check((ws.get("bots") as Dictionary).size() == 3 and not (ws.get("bots") as Dictionary).has(0), "three bots, the host in seat 0: %s" % ws.get("bots"))
	for _i in range(40): # the bots found their towns
		host.call("_server_step")
	for seat in [1, 2, 3]:
		_check(int(ws.get("players")[seat].get("hq_id")) >= 0, "bot in seat %d founded a town" % seat)
	var a: Node = _client("Guest")
	var snaps: Array = []
	a.connect("snapshot_received", func(s: Dictionary) -> void: snaps.append(s))
	a.call("join_server", "127.0.0.1", port)
	_check(await _wait_for(func() -> bool: return int(a.get("local_player_id")) > 0), "the guest is seated")
	var seat: int = int(a.get("local_player_id"))
	_check(not (ws.get("bots") as Dictionary).has(seat) and (ws.get("bots") as Dictionary).size() == 2, "the guest took over bot seat %d" % seat)
	_check(not (host.get("_bots") as Dictionary).has(seat), "that bot stopped playing")
	_check(await _wait_for(func() -> bool: return not snaps.is_empty() and bool((snaps[-1] as Dictionary).has("players"))), "the guest gets snapshots")
	if not snaps.is_empty():
		var players: Array = snaps[-1]["players"]
		var other_bot: int = int((ws.get("bots") as Dictionary).keys()[0])
		_check(bool(players[other_bot].get("bot", false)) and not bool(players[seat].get("bot", true)), "snapshots mark who is a bot")
		_check(bool(players[seat].get("has_town", false)), "the guest has the bot town")
	print("BOTS: bots in %s, guest in seat %d" % [ws.get("bots"), seat])
	if _failed:
		quit(1)
	else:
		print("SUCCESS: net bots test passed.")
		quit(0)
