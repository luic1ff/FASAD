extends CanvasLayer

@export var board_view_path: NodePath = NodePath("../BoardView")

var _board_view: Node = null

var _ip_input: LineEdit = null
var _port_input: LineEdit = null
var _conn_status_lbl: Label = null
var _rejected_lbl: Label = null

var _legal_lbl: Label = null
var _dirty_lbl: Label = null
var _steam_lbl: Label = null
var _alibi_lbl: Label = null
var _suspicion_lbl: Label = null
var _audits_lbl: Label = null
var _timer_lbl: Label = null
var _pause_btn: Button = null
var _layer_btn: Button = null
var _quality_btn: Button = null

var _build_buttons: Dictionary = {}
var _end_panel: PanelContainer = null
var _end_title_lbl: Label = null
var _end_reason_lbl: Label = null
var _end_stats_lbl: Label = null

var _rejected_clear_timer: float = 0.0
var _rematch_btn: Button = null
var _buildings_data: Dictionary = {}
var _balance_data: Dictionary = {}

const HUD_CANVAS_LAYER: int = 10
const TICK_RATE: float = 10.0
const BUILDINGS_PATH: String = "res://data/buildings.json"
const BALANCE_PATH: String = "res://data/balance.json"


static func _read_json_dict(path: String) -> Dictionary:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	return parsed as Dictionary if parsed is Dictionary else {}


func _cost_label(building_id: String) -> String:
	var b_def: Dictionary = _buildings_data.get(building_id, {})
	var cost: Dictionary = b_def.get("cost", {})
	if cost.has("legal_money"):
		return "%dL" % roundi(float(cost["legal_money"]))
	if cost.has("dirty_money"):
		return "%dD" % roundi(float(cost["dirty_money"]))
	return ""


func _ready() -> void:
	layer = HUD_CANVAS_LAYER
	_buildings_data = _read_json_dict(BUILDINGS_PATH)
	_balance_data = _read_json_dict(BALANCE_PATH)
	if has_node(board_view_path):
		_board_view = get_node(board_view_path)
	_build_ui()
	_connect_signals()


func _process(delta: float) -> void:
	if _rejected_clear_timer > 0.0:
		_rejected_clear_timer -= delta
		if _rejected_clear_timer <= 0.0 and _rejected_lbl != null:
			_rejected_lbl.text = ""


func _build_ui() -> void:
	var root: Control = Control.new()
	root.name = "HUDRoot"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# Top bar: Connection + Stats (fits comfortably within 1152px)
	var top_margin: MarginContainer = MarginContainer.new()
	top_margin.set_anchors_preset(Control.PRESET_TOP_WIDE)
	top_margin.add_theme_constant_override("margin_left", 10)
	top_margin.add_theme_constant_override("margin_right", 10)
	top_margin.add_theme_constant_override("margin_top", 8)
	top_margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(top_margin)

	var top_vbox: VBoxContainer = VBoxContainer.new()
	top_vbox.add_theme_constant_override("separation", 4)
	top_vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_margin.add_child(top_vbox)

	var top_hbox: HBoxContainer = HBoxContainer.new()
	top_hbox.add_theme_constant_override("separation", 6)
	top_hbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_vbox.add_child(top_hbox)

	# Compact Connection Panel
	var net_panel: PanelContainer = _make_panel(6, 4)
	top_hbox.add_child(net_panel)
	var net_row: HBoxContainer = HBoxContainer.new()
	net_row.add_theme_constant_override("separation", 4)
	net_panel.add_child(net_row)

	var ip_lbl: Label = Label.new()
	ip_lbl.text = "IP"
	ip_lbl.add_theme_font_size_override("font_size", 13)
	net_row.add_child(ip_lbl)

	_ip_input = LineEdit.new()
	_ip_input.text = "127.0.0.1"
	_ip_input.custom_minimum_size = Vector2(88, 24)
	_ip_input.add_theme_font_size_override("font_size", 13)
	net_row.add_child(_ip_input)

	var port_lbl: Label = Label.new()
	port_lbl.text = ":"
	port_lbl.add_theme_font_size_override("font_size", 13)
	net_row.add_child(port_lbl)

	_port_input = LineEdit.new()
	_port_input.text = "7777"
	_port_input.custom_minimum_size = Vector2(46, 24)
	_port_input.add_theme_font_size_override("font_size", 13)
	net_row.add_child(_port_input)

	var host_btn: Button = _make_button("Host", 13)
	host_btn.pressed.connect(_on_host_pressed)
	net_row.add_child(host_btn)

	var join_btn: Button = _make_button("Join", 13)
	join_btn.pressed.connect(_on_join_pressed)
	net_row.add_child(join_btn)

	var disc_btn: Button = _make_button("Disc", 13)
	disc_btn.tooltip_text = "Disconnect"
	disc_btn.pressed.connect(_on_disconnect_pressed)
	net_row.add_child(disc_btn)

	# Spacer
	var spacer: Control = Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_hbox.add_child(spacer)

	# Stats Panel
	var stats_panel: PanelContainer = _make_panel(8, 4)
	top_hbox.add_child(stats_panel)
	var stats_row: HBoxContainer = HBoxContainer.new()
	stats_row.add_theme_constant_override("separation", 7)
	stats_panel.add_child(stats_row)

	_legal_lbl = _add_stat_label(stats_row, "L: —", Color(0.75, 0.92, 0.72), 13)
	_dirty_lbl = _add_stat_label(stats_row, "D: —", Color(0.95, 0.78, 0.42), 13)
	_steam_lbl = _add_stat_label(stats_row, "Steam —", Color(0.75, 0.88, 1.0), 13)
	_alibi_lbl = _add_stat_label(stats_row, "Alibi —", Color(0.82, 0.86, 0.95), 13)
	_suspicion_lbl = _add_stat_label(stats_row, "Susp —", Color(1.0, 0.72, 0.65), 13)
	_audits_lbl = _add_stat_label(stats_row, "Aud —", Color(1.0, 0.55, 0.55), 13)
	_timer_lbl = _add_stat_label(stats_row, "--:--", Color(0.95, 0.95, 0.95), 13)

	_pause_btn = _make_button("Pause", 13)
	_pause_btn.pressed.connect(_on_pause_pressed)
	stats_row.add_child(_pause_btn)

	var alert_btn: Button = _make_button("Alert", 13)
	alert_btn.tooltip_text = "Focus Alert"
	alert_btn.pressed.connect(_on_focus_alert_pressed)
	stats_row.add_child(alert_btn)

	# Second compact row: Hosting/Connection status + Rejected message + Quality toggle
	var sub_hbox: HBoxContainer = HBoxContainer.new()
	sub_hbox.add_theme_constant_override("separation", 8)
	sub_hbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_vbox.add_child(sub_hbox)

	var status_panel: PanelContainer = _make_panel(7, 2)
	sub_hbox.add_child(status_panel)
	_conn_status_lbl = Label.new()
	_conn_status_lbl.text = "Offline"
	_conn_status_lbl.add_theme_font_size_override("font_size", 12)
	_conn_status_lbl.add_theme_color_override("font_color", Color(0.82, 0.86, 0.92))
	status_panel.add_child(_conn_status_lbl)

	_rejected_lbl = Label.new()
	_rejected_lbl.text = ""
	_rejected_lbl.add_theme_font_size_override("font_size", 12)
	_rejected_lbl.add_theme_color_override("font_color", Color(1.0, 0.4, 0.35))
	sub_hbox.add_child(_rejected_lbl)

	var sub_spacer: Control = Control.new()
	sub_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sub_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sub_hbox.add_child(sub_spacer)

	_quality_btn = _make_button("Quality: High", 12)
	_quality_btn.pressed.connect(_on_quality_pressed)
	sub_hbox.add_child(_quality_btn)

	# Bottom Action Bar
	var bot_margin: MarginContainer = MarginContainer.new()
	bot_margin.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	bot_margin.add_theme_constant_override("margin_left", 10)
	bot_margin.add_theme_constant_override("margin_right", 10)
	bot_margin.add_theme_constant_override("margin_bottom", 10)
	bot_margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(bot_margin)

	var bot_center: HBoxContainer = HBoxContainer.new()
	bot_center.alignment = BoxContainer.ALIGNMENT_CENTER
	bot_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bot_margin.add_child(bot_center)

	var action_panel: PanelContainer = _make_panel(6, 5)
	bot_center.add_child(action_panel)
	var action_row: HBoxContainer = HBoxContainer.new()
	action_row.add_theme_constant_override("separation", 4)
	action_panel.add_child(action_row)

	# Compact labels (fit 1152px); prices come from data/buildings.json.
	var defs: Array[Dictionary] = [
		{"id": "bakery", "label": "1 Bakery"},
		{"id": "jazz_club", "label": "2 Jazz"},
		{"id": "vent_shaft", "label": "3 Vent"},
		{"id": "still", "label": "4 Still"},
		{"id": "stash", "label": "5 Stash"},
		{"id": "valve", "label": "6 Valve"}
	]
	for d in defs:
		var b_id: String = str(d["id"])
		var btn: Button = _make_button("%s %s" % [str(d["label"]), _cost_label(b_id)], 12)
		btn.pressed.connect(_on_build_btn_pressed.bind(b_id))
		action_row.add_child(btn)
		_build_buttons[b_id] = btn

	var sep: VSeparator = VSeparator.new()
	action_row.add_child(sep)

	_layer_btn = _make_button("[Tab] TOP", 12)
	_layer_btn.pressed.connect(_on_layer_btn_pressed)
	action_row.add_child(_layer_btn)

	var valve_btn: Button = _make_button("Valve", 12)
	valve_btn.tooltip_text = "Toggle valve"
	valve_btn.pressed.connect(_on_toggle_valve_pressed)
	action_row.add_child(valve_btn)

	var sab_btn: Button = _make_button("Sabotage %dD" % roundi(float(_balance_data.get("sabotage_cost_dirty", 0))), 12)
	sab_btn.pressed.connect(_on_sabotage_pressed)
	action_row.add_child(sab_btn)

	var bribe_btn: Button = _make_button("Bribe %dL" % roundi(float(_balance_data.get("bribe_cost_legal", 0))), 12)
	bribe_btn.pressed.connect(_on_bribe_pressed)
	action_row.add_child(bribe_btn)

	# Match End Overlay
	var center_wrap: CenterContainer = CenterContainer.new()
	center_wrap.set_anchors_preset(Control.PRESET_FULL_RECT)
	center_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(center_wrap)

	_end_panel = _make_panel()
	_end_panel.visible = false
	_end_panel.custom_minimum_size = Vector2(360, 210)
	center_wrap.add_child(_end_panel)

	var end_margin: MarginContainer = MarginContainer.new()
	end_margin.add_theme_constant_override("margin_left", 20)
	end_margin.add_theme_constant_override("margin_right", 20)
	end_margin.add_theme_constant_override("margin_top", 18)
	end_margin.add_theme_constant_override("margin_bottom", 18)
	_end_panel.add_child(end_margin)

	var end_vbox: VBoxContainer = VBoxContainer.new()
	end_vbox.add_theme_constant_override("separation", 10)
	end_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	end_margin.add_child(end_vbox)

	_end_title_lbl = Label.new()
	_end_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_end_title_lbl.add_theme_font_size_override("font_size", 26)
	end_vbox.add_child(_end_title_lbl)

	_end_reason_lbl = Label.new()
	_end_reason_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	end_vbox.add_child(_end_reason_lbl)

	_end_stats_lbl = Label.new()
	_end_stats_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	end_vbox.add_child(_end_stats_lbl)

	_rematch_btn = _make_button("Rematch")
	_rematch_btn.custom_minimum_size = Vector2(160, 36)
	_rematch_btn.pressed.connect(_on_rematch_pressed)
	end_vbox.add_child(_rematch_btn)

	_refresh_build_highlight("bakery")


func _make_panel(pad_x: int = 8, pad_y: int = 6) -> PanelContainer:
	var panel: PanelContainer = PanelContainer.new()
	var sb: StyleBoxFlat = StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.09, 0.12, 0.86)
	sb.border_color = Color(0.28, 0.31, 0.38, 0.9)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(5)
	sb.content_margin_left = float(pad_x)
	sb.content_margin_right = float(pad_x)
	sb.content_margin_top = float(pad_y)
	sb.content_margin_bottom = float(pad_y)
	panel.add_theme_stylebox_override("panel", sb)
	return panel


func _make_button(label_text: String, font_size: int = 0) -> Button:
	var btn: Button = Button.new()
	btn.text = label_text
	btn.focus_mode = Control.FOCUS_NONE
	if font_size > 0:
		btn.add_theme_font_size_override("font_size", font_size)
	return btn


func _add_stat_label(parent: Control, text: String, col: Color, font_size: int = 0) -> Label:
	var lbl: Label = Label.new()
	lbl.text = text
	lbl.add_theme_color_override("font_color", col)
	if font_size > 0:
		lbl.add_theme_font_size_override("font_size", font_size)
	parent.add_child(lbl)
	return lbl


func _connect_signals() -> void:
	if _board_view != null:
		if _board_view.has_signal("active_layer_changed"):
			_board_view.connect("active_layer_changed", Callable(self, "_on_board_layer_changed"))
		if _board_view.has_signal("selected_building_changed"):
			_board_view.connect("selected_building_changed", Callable(self, "_refresh_build_highlight"))

	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service != null:
		net_service.connect("snapshot_received", Callable(self, "_on_snapshot_received"))
		net_service.connect("command_rejected", Callable(self, "_on_command_rejected"))
		net_service.connect("connection_status_changed", Callable(self, "_on_connection_status_changed"))
		net_service.connect("match_restarted", Callable(self, "_on_match_restarted"))


func _on_host_pressed() -> void:
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service == null:
		return
	var port: int = int(_port_input.text) if _port_input.text.is_valid_int() else 7777
	net_service.call("start_server", port, false)


func _on_join_pressed() -> void:
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service == null:
		return
	var ip: String = _ip_input.text.strip_edges()
	if ip == "":
		ip = "127.0.0.1"
	var port: int = int(_port_input.text) if _port_input.text.is_valid_int() else 7777
	net_service.call("join_server", ip, port)


func _on_disconnect_pressed() -> void:
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service != null:
		net_service.call("disconnect_peer")


func _on_pause_pressed() -> void:
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service != null:
		net_service.call("request_toggle_pause")


func _on_focus_alert_pressed() -> void:
	if _board_view != null and _board_view.has_method("focus_on_alert"):
		_board_view.call("focus_on_alert")


func _on_build_btn_pressed(building_id: String) -> void:
	if _board_view != null and _board_view.has_method("set_selected_building"):
		_board_view.call("set_selected_building", building_id)


func _on_layer_btn_pressed() -> void:
	if _board_view == null:
		return
	var cur: String = str(_board_view.get("active_layer"))
	_board_view.call("set_active_layer", "bottom" if cur == "top" else "top")


func _on_toggle_valve_pressed() -> void:
	if _board_view != null and _board_view.has_method("toggle_valve_action"):
		_board_view.call("toggle_valve_action")


func _on_sabotage_pressed() -> void:
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service != null:
		net_service.call("submit_intent", "sabotage_vent_steam", {})


func _on_bribe_pressed() -> void:
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service != null:
		net_service.call("submit_intent", "bribe", {})


func _on_quality_pressed() -> void:
	if _board_view != null and _board_view.has_method("toggle_quality_preset"):
		var preset: String = str(_board_view.call("toggle_quality_preset"))
		if _quality_btn != null:
			_quality_btn.text = "Quality: %s" % preset


func _on_rematch_pressed() -> void:
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service != null:
		net_service.call("request_rematch")


func _on_board_layer_changed(layer_name: String) -> void:
	if _layer_btn != null:
		_layer_btn.text = "[Tab] %s" % layer_name.to_upper()


func _refresh_build_highlight(selected_id: String) -> void:
	for b_id_var in _build_buttons.keys():
		var b_id: String = str(b_id_var)
		var btn: Button = _build_buttons[b_id]
		if b_id == selected_id:
			btn.modulate = Color(1.0, 0.88, 0.45)
		else:
			btn.modulate = Color(1.0, 1.0, 1.0)


func _on_connection_status_changed(status_text: String, _connected: bool, _hosting: bool, _player_id: int) -> void:
	if _conn_status_lbl != null:
		_conn_status_lbl.text = status_text


func _on_command_rejected(reason: String) -> void:
	if _rejected_lbl != null:
		_rejected_lbl.text = "Rejected: %s" % reason
		_rejected_clear_timer = 3.0


func _on_match_restarted() -> void:
	if _end_panel != null:
		_end_panel.visible = false


func _on_snapshot_received(snap: Dictionary) -> void:
	var net_service: Node = get_node_or_null("/root/NetService")
	var local_pid: int = int(net_service.get("local_player_id")) if net_service != null else -1
	var max_audits: int = int(snap.get("max_failed_audits", 3))
	var paused: bool = bool(snap.get("is_paused", false))

	if _pause_btn != null:
		_pause_btn.text = "Resume" if paused else "Pause"
	if _rematch_btn != null:
		var votes: int = int(snap.get("rematch_votes", 0))
		_rematch_btn.text = "Rematch (%d/2)" % votes if votes > 0 else "Rematch"

	var rem_ticks: int = maxi(0, int(snap.get("match_remaining_ticks", 0)))
	var total_sec: int = floori(float(rem_ticks) / TICK_RATE)
	var mins: int = floori(float(total_sec) / 60.0)
	var secs: int = total_sec % 60
	if _timer_lbl != null:
		_timer_lbl.text = "%02d:%02d%s" % [mins, secs, " [P]" if paused else ""]

	var my_data: Dictionary = {}
	var players: Array = snap.get("players", [])
	for p_var in players:
		var p_snap: Dictionary = p_var
		if int(p_snap.get("player_id", -1)) == local_pid:
			my_data = p_snap
			break

	if not my_data.is_empty():
		var legal: int = int(my_data.get("legal_money", 0))
		var dirty: int = int(my_data.get("dirty_money", 0))
		var steam: float = float(my_data.get("steam_pressure", 0.0))
		var alibi: float = float(my_data.get("alibi_total", 0.0))
		var susp: float = float(my_data.get("suspicion", 0.0))
		var audits: int = int(my_data.get("failed_audits", 0))

		_legal_lbl.text = "L $%d" % legal
		_dirty_lbl.text = "D $%d" % dirty
		_steam_lbl.text = "Steam %d" % roundi(steam)
		_alibi_lbl.text = "Alibi %d" % roundi(alibi)
		_suspicion_lbl.text = "Susp %d%%" % roundi(susp)
		_audits_lbl.text = "Aud %d/%d" % [audits, max_audits]

	var match_over: bool = bool(snap.get("match_over", false))
	if _end_panel != null:
		_end_panel.visible = match_over
		if match_over:
			var winner: int = int(snap.get("winner_player_id", -1))
			var reason: String = str(snap.get("match_end_reason", ""))
			if winner == -1:
				_end_title_lbl.text = "DRAW"
			elif winner == local_pid:
				_end_title_lbl.text = "VICTORY!"
			else:
				_end_title_lbl.text = "DEFEAT"

			match reason:
				"target_capital":
					_end_reason_lbl.text = "Target capital reached"
				"audit_limit":
					_end_reason_lbl.text = "%d failed audits" % max_audits
				"time_up":
					_end_reason_lbl.text = "Match timer expired"
				_:
					_end_reason_lbl.text = reason

			if not my_data.is_empty():
				var l_val: int = int(my_data.get("legal_money", 0))
				var d_val: int = int(my_data.get("dirty_money", 0))
				var a_val: int = int(my_data.get("failed_audits", 0))
				_end_stats_lbl.text = "Legal: $%d | Dirty: $%d | Total: $%d\nAudits: %d/%d" % [l_val, d_val, l_val + d_val, a_val, max_audits]
