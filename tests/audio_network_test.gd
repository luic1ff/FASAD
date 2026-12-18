extends SceneTree
## Two local multiplayer roots exercise the real reliable command-result RPC.
const NetScript = preload("res://src/net/net_service.gd")
var _failed: bool = false

func _check(ok: bool, message: String) -> void:
	if not ok:
		_failed = true
		printerr("FAIL: ", message)

func _wait_for(check: Callable) -> bool:
	var deadline: int = Time.get_ticks_msec() + 7000
	while not check.call() and Time.get_ticks_msec() < deadline:
		await process_frame
	return bool(check.call())

func _initialize() -> void:
	await process_frame
	var host: Node = root.get_node("NetService")
	var port: int = 28000 + (OS.get_process_id() % 10000)
	if host.call("start_server", port) != OK:
		printerr("FAIL: local test server could not bind")
		quit(1)
		return
	var client_root: Node = Node.new()
	client_root.name = "AudioTestClient"
	root.add_child(client_root)
	set_multiplayer(MultiplayerAPI.create_default_interface(), client_root.get_path())
	var client: Node = NetScript.new()
	client.name = "NetService"
	client_root.add_child(client)
	var received: Array = []
	var rejected: Array = []
	var host_received: Array = []
	client.connect("command_succeeded", func(action: String, detail: Dictionary) -> void: received.append({"action": action, "detail": detail}))
	client.connect("command_rejected", func(reason: String) -> void: rejected.append(reason))
	host.connect("command_succeeded", func(action: String, _detail: Dictionary) -> void: host_received.append(action))
	client.call("join_server", "127.0.0.1", port)
	_check(await _wait_for(func() -> bool: return int(client.get("local_player_id")) >= 0), "Client connects")
	if not _failed:
		client.call("submit_intent", "buy_truck", {})
		_check(await _wait_for(func() -> bool: return not received.is_empty()), "Remote success arrives")
		if not received.is_empty():
			_check(received[0]["action"] == "buy_truck", "Correct action is acknowledged")
			_check(received[0]["detail"].size() == 2, "Reply contains only public intent metadata")
		_check(host_received.is_empty(), "Remote player's command does not sound on host")
		client.call("submit_intent", "demolish", {"x": -999, "y": -999})
		_check(await _wait_for(func() -> bool: return not rejected.is_empty()), "Remote rejection arrives")
		_check(received.size() == 1, "Rejected remote command has no success reply")
	client.call("disconnect_peer", false)
	host.call("disconnect_peer", false)
	client_root.queue_free()
	await process_frame
	print("Audio network acknowledgement: ", "FAIL" if _failed else "PASS")
	quit(1 if _failed else 0)
