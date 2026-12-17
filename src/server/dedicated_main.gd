extends Node
# Headless dedicated server entry point.
# Run: Godot_console.exe --headless --path . res://src/server/dedicated_main.tscn -- --port=7777

const DEFAULT_PORT: int = 7777


func _ready() -> void:
	var port: int = _parse_port(OS.get_cmdline_user_args())
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service == null:
		printerr("Dedicated: NetService autoload missing")
		get_tree().quit(1)
		return
	net_service.connect("connection_status_changed", _on_status_changed)
	var err: int = int(net_service.call("start_server", port, true))
	if err != OK:
		printerr("Dedicated: failed to start on port ", port, " (error ", err, ")")
		get_tree().quit(1)
		return
	print("Dedicated: listening on port ", port)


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
