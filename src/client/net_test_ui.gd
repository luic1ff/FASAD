extends Control
# Phase 2B test console. Pure UI over the NetService autoload: no own peer,
# no own world state, no own RPCs (server authority lives only in NetService).

const ACTIONS: Array[String] = [
	"Build Bakery", "Build Jazz Club", "Build Vent Shaft",
	"Build Still", "Build Stash", "Build Valve",
	"Toggle Valve", "Sabotage Vent Steam", "Bribe"
]
const BUILD_ACTIONS: Dictionary = {
	"Build Bakery": ["bakery", "top"],
	"Build Jazz Club": ["jazz_club", "top"],
	"Build Vent Shaft": ["vent_shaft", "top"],
	"Build Still": ["still", "bottom"],
	"Build Stash": ["stash", "bottom"],
	"Build Valve": ["valve", "bottom"],
}

var ip_input: LineEdit = null
var port_input: LineEdit = null
var host_btn: Button = null
var join_btn: Button = null
var disconnect_btn: Button = null
var x_spin: SpinBox = null
var y_spin: SpinBox = null
var my_snapshot_text: TextEdit = null
var opponent_snapshot_text: TextEdit = null
var status_label: Label = null

var _net: Node = null
var _conn_text: String = "Disconnected"
var _last_rejected: String = "None"
var _last_tick: int = 0


func _ready() -> void:
	_build_ui()
	_net = get_node_or_null("/root/NetService")
	if _net == null:
		status_label.text = "Status: NetService autoload missing"
		return
	_net.connect("snapshot_received", _on_snapshot_received)
	_net.connect("command_rejected", _on_command_rejected)
	_net.connect("connection_status_changed", _on_connection_status_changed)
	host_btn.pressed.connect(_on_host_pressed)
	join_btn.pressed.connect(_on_join_pressed)
	disconnect_btn.pressed.connect(_on_disconnect_pressed)


func _build_ui() -> void:
	var vbox: VBoxContainer = VBoxContainer.new()
	vbox.name = "VBox"
	vbox.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(vbox)

	var top_bar: HBoxContainer = HBoxContainer.new()
	vbox.add_child(top_bar)
	top_bar.add_child(_make_label("IP:"))
	ip_input = LineEdit.new()
	ip_input.text = "127.0.0.1"
	ip_input.custom_minimum_size = Vector2(120, 30)
	top_bar.add_child(ip_input)
	top_bar.add_child(_make_label("Port:"))
	port_input = LineEdit.new()
	port_input.text = "7777"
	port_input.custom_minimum_size = Vector2(80, 30)
	top_bar.add_child(port_input)
	host_btn = _make_button("Host", top_bar)
	join_btn = _make_button("Join", top_bar)
	disconnect_btn = _make_button("Disconnect", top_bar)

	var action_panel: HBoxContainer = HBoxContainer.new()
	vbox.add_child(action_panel)
	action_panel.add_child(_make_label("X:"))
	x_spin = _make_spin()
	action_panel.add_child(x_spin)
	action_panel.add_child(_make_label("Y:"))
	y_spin = _make_spin()
	action_panel.add_child(y_spin)
	for act in ACTIONS:
		var btn: Button = _make_button(act, action_panel)
		btn.pressed.connect(_on_action_button_pressed.bind(act))

	var columns: HBoxContainer = HBoxContainer.new()
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_child(columns)
	my_snapshot_text = _make_column(columns, "МОЙ СНИМОК")
	opponent_snapshot_text = _make_column(columns, "СОПЕРНИК")

	status_label = _make_label("Status: Disconnected | Player ID: -1 | Last Rejected: None")
	vbox.add_child(status_label)


func _make_label(text: String) -> Label:
	var lbl: Label = Label.new()
	lbl.text = text
	return lbl


func _make_button(text: String, parent: Control) -> Button:
	var btn: Button = Button.new()
	btn.text = text
	parent.add_child(btn)
	return btn


func _make_spin() -> SpinBox:
	var spin: SpinBox = SpinBox.new()
	spin.min_value = 0
	spin.max_value = 11
	spin.value = 0
	return spin


func _make_column(parent: Control, title: String) -> TextEdit:
	var col: VBoxContainer = VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	parent.add_child(col)
	col.add_child(_make_label(title))
	var txt: TextEdit = TextEdit.new()
	txt.editable = false
	txt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	txt.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(txt)
	return txt


func _port() -> int:
	return int(port_input.text) if port_input.text.is_valid_int() else 7777


func _on_host_pressed() -> void:
	_net.call("start_server", _port(), false)


func _on_join_pressed() -> void:
	_net.call("join_server", ip_input.text.strip_edges(), _port())


func _on_disconnect_pressed() -> void:
	_net.call("disconnect_peer")


func _on_connection_status_changed(status_text: String, _connected: bool, _hosting: bool, _player_id: int) -> void:
	_conn_text = status_text
	_refresh_status()


func _on_command_rejected(reason: String) -> void:
	_last_rejected = reason
	_refresh_status()


func _on_snapshot_received(snap: Dictionary) -> void:
	_last_tick = int(snap.get("tick_number", 0))
	var my_pid: int = int(_net.get("local_player_id"))
	for p_var in snap.get("players", []):
		var p_data: Dictionary = p_var
		var text: String = JSON.stringify(p_data, "\t")
		if int(p_data.get("player_id", -1)) == my_pid:
			my_snapshot_text.text = text
		else:
			opponent_snapshot_text.text = text
	_refresh_status()


func _refresh_status() -> void:
	var pid: int = int(_net.get("local_player_id")) if _net != null else -1
	status_label.text = "Status: %s | Player ID: %d | Tick: %d | Last Rejected: %s" % [_conn_text, pid, _last_tick, _last_rejected]


func _on_action_button_pressed(action_name: String) -> void:
	var x: int = int(x_spin.value)
	var y: int = int(y_spin.value)
	if BUILD_ACTIONS.has(action_name):
		var def: Array = BUILD_ACTIONS[action_name]
		_net.call("submit_intent", "build", {"building_id": def[0], "layer": def[1], "x": x, "y": y})
		return
	match action_name:
		"Toggle Valve":
			_net.call("submit_intent", "toggle_valve", {"x": x, "y": y})
		"Sabotage Vent Steam":
			_net.call("submit_intent", "sabotage_vent_steam", {})
		"Bribe":
			_net.call("submit_intent", "bribe", {})
