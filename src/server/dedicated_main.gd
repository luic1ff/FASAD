extends Node
# Headless dedicated server entry point.
# Run: Godot_console.exe --headless --path . res://src/server/dedicated_main.tscn -- --port=7777

const DEFAULT_PORT: int = 7777
# --ws: an online room behind the lobby (WebSocket on 127.0.0.1). --idle-exit=SEC: quit once everybody
# has left for SEC seconds; --first-join=SEC: quit if nobody joins at all within SEC seconds. Prints
# "Dedicated: players N" whenever the count changes: the lobby reads it to know which rooms are empty.
var _net: Node = null
var _idle_limit: float = 0.0
var _first_join: float = 0.0
var _idle: float = 0.0
var _ever_joined: bool = false
var _last_count: int = -1


func _ready() -> void:
	var port: int = _parse_port(OS.get_cmdline_user_args())
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service == null:
		printerr("Dedicated: NetService autoload missing")
		get_tree().quit(1)
		return
	net_service.connect("connection_status_changed", _on_status_changed)
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var mode: String = "regions" if args.has("--mode=regions") else "city"
	for a in args:
		if a.begins_with("--idle-exit="):
			_idle_limit = float(a.trim_prefix("--idle-exit="))
		elif a.begins_with("--first-join="):
			_first_join = float(a.trim_prefix("--first-join="))
	_net = net_service
	var err: int = int(net_service.call("start_server", port, true, mode, args.has("--ws")))
	if err != OK:
		printerr("Dedicated: failed to start on port ", port, " (error ", err, ")")
		get_tree().quit(1)
		return
	print("Dedicated: listening on port ", port, " mode ", mode, " ws ", args.has("--ws"))


func _process(delta: float) -> void:
	if _net == null:
		return
	var players: Dictionary = _net.get("_peer_to_player")
	var pending: Dictionary = _net.get("_pending_peers")
	if players.size() != _last_count:
		_last_count = players.size()
		print("Dedicated: players ", _last_count)
	if not players.is_empty():
		_ever_joined = true
	var limit: float = _idle_limit if _ever_joined or _first_join <= 0.0 else _first_join
	if limit <= 0.0:
		return
	_idle = 0.0 if not players.is_empty() or not pending.is_empty() else _idle + delta
	if _idle > limit:
		print("Dedicated: room empty for ", int(limit), " s, closing")
		get_tree().quit(0)


static func _parse_port(args: PackedStringArray) -> int:
	for arg in args:
		if arg.begins_with("--port="):
			var value: String = arg.substr(7)
			if value.is_valid_int():
				var port: int = int(value)
				if port > 0 and port < 65536:
					return port
	return DEFAULT_PORT


func _on_status_changed(status_text: String, _connected: bool, _hosting: bool, _player_id: int) -> void:
	print("Dedicated: ", status_text)
