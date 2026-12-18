extends CanvasLayer
# HUD: start menu, money and time bar, build bar grouped like the city's rings, info panel with
# need bars (click a house or a lot: what its people want, filled or not), the underworld
# (basements, laundering, the police case, bribes), starter goals and the message log.

const GameDataScript = preload("res://src/sim/game_data.gd")

const PHASE_NAMES: Dictionary = {"dawn": "утро", "day": "день", "dusk": "вечер", "night": "ночь"}
const CASE_NAMES: Array[String] = ["", "Слухи", "Проверка", "Обыск"]
const HUD_LAYER: int = 10
const MESSAGE_LIFETIME_SEC: float = 7.0
const MAX_MESSAGES: int = 6
const TEXT_COLOR: Color = Color(0.93, 0.9, 0.84)
const BAR_GOOD: Color = Color(0.45, 0.8, 0.4)
const BAR_MID: Color = Color(0.92, 0.72, 0.3)
const BAR_BAD: Color = Color(0.95, 0.4, 0.3)
const DIRTY_COLOR: Color = Color(0.78, 0.56, 1.0)
const HEAT_COLOR: Color = Color(1.0, 0.42, 0.28)
const GOLD: Color = Color(1.0, 0.85, 0.45)
const BUILD_GROUPS: Array[Dictionary] = [
	{"id": "farm", "title": "ФЕРМЫ · за городом"},
	{"id": "factory", "title": "ЗАВОДЫ"},
	{"id": "shop", "title": "ЛАВКИ · в городе"},
	{"id": "storage", "title": "СКЛАД"},
]
const HOTKEYS: Array[Key] = [KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9, KEY_0]

@export var city_view_path: NodePath = NodePath("../CityView")

var _view: Node = null
var _net: Node = null
var _data: GameDataScript = null

var _menu_panel: PanelContainer = null
var _menu_status: Label = null
var _ip_input: LineEdit = null
var _port_input: LineEdit = null
var _menu_game_box: VBoxContainer = null
var _rematch_btn: Button = null

var _top_bar: PanelContainer = null
var _money_lbl: Label = null
var _dirty_lbl: Label = null
var _flow_lbl: Label = null
var _trucks_lbl: Label = null
var _truck_btn: Button = null
var _clock_lbl: Label = null
var _speed_box: HBoxContainer = null
var _speed_buttons: Dictionary = {} # speed int (0 = pause) -> Button
var _under_btn: Button = null

var _build_bar: PanelContainer = null
var _build_buttons: Dictionary = {} # type_id -> Button
var _demolish_btn: Button = null
var _hint_lbl: Label = null

var _info_panel: PanelContainer = null
var _info_scroll: ScrollContainer = null
var _info_col: VBoxContainer = null
var _info_title: Label = null
var _ui_items: Array[Control] = []
var _ui_cursor: int = 0

var _log_box: VBoxContainer = null
var _messages: Array[Dictionary] = [] # {label, ttl}
var _last_event_seq: int = 0
var _build_order: Array[String] = []


func _ready() -> void:
	layer = HUD_LAYER
	_data = GameDataScript.new()
	_data.load_all()
	_view = get_node_or_null(city_view_path)
	_net = get_node_or_null("/root/NetService")
	for g in BUILD_GROUPS:
		for type_id in _data.buildings.keys():
			if bool(_data.buildings[type_id].get("buildable", true)) and _build_group(str(type_id)) == str(g["id"]):
				_build_order.append(str(type_id))
	_build_ui()
	if _net != null:
		_net.connect("connection_status_changed", _on_connection_status)
		_net.connect("command_rejected", func(reason: String) -> void: _push_message("Отказ: " + reason, Color(1.0, 0.45, 0.4)))
		_net.connect("match_restarted", _on_match_restarted)
	if _view != null:
		_view.connect("snapshot_applied", _refresh)
		_view.connect("selection_changed", func(_t: Vector2i) -> void: _refresh_info())
		_view.connect("mode_changed", _on_mode_changed)
	_show_menu(true)


# Which part of the build bar a building belongs to: the bar reads like the city, outside in.
func _build_group(type_id: String) -> String:
	var def: Dictionary = _data.building_def(type_id)
	if def.has("recipe"):
		return "farm" if ((def["recipe"] as Dictionary).get("inputs", {}) as Dictionary).is_empty() else "factory"
	if def.has("sells"):
		return "shop"
	return "storage"


# ---------------------------------------------------------------- building blocks

func _panel(alpha: float = 0.88) -> PanelContainer:
	var p: PanelContainer = PanelContainer.new()
	var sb: StyleBoxFlat = StyleBoxFlat.new()
	sb.bg_color = Color(0.09, 0.08, 0.07, alpha)
	sb.border_color = Color(0.55, 0.45, 0.3, 0.8)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.set_content_margin_all(8)
	p.add_theme_stylebox_override("panel", sb)
	return p


func _label(text: String, size: int = 15, color: Color = TEXT_COLOR) -> Label:
	var l: Label = Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l


func _button(text: String, size: int = 14) -> Button:
	var b: Button = Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", size)
	return b


static func _hex(c: Color) -> String:
	return "#" + c.to_html(false)


static func _need_color(frac: float) -> Color:
	if frac >= 0.75:
		return BAR_GOOD
	if frac >= 0.4:
		return BAR_MID
	return BAR_BAD


func _tier_name(tier: int) -> String:
	return str(_data.tier(tier).get("name", ""))


func _tier_color(tier: int) -> Color:
	var c: Array = _data.tier(tier).get("color", [1, 1, 1])
	return Color(float(c[0]), float(c[1]), float(c[2]))


func _good_color(good: String) -> Color:
	var c: Array = (_data.goods.get(good, {}) as Dictionary).get("color", [0.8, 0.8, 0.8])
	return Color(float(c[0]), float(c[1]), float(c[2]))


func _build_ui() -> void:
	var root: Control = Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)
	_build_top_bar(root)
	_build_build_bar(root)
	_build_info_panel(root)
	_build_goals(root)
	_build_log(root)
	_build_menu(root)


# ---------------------------------------------------------------- info panel: a tiny immediate-mode UI
# Each refresh describes the panel top to bottom (_ui_text, _ui_bar, ...); controls are reused
# while the layout stays the same, so bars fill smoothly and buttons keep working.

func _ui_begin() -> void:
	_ui_cursor = 0


func _ui_end() -> void:
	for i in range(_ui_cursor, _ui_items.size()):
		_ui_items[i].visible = false


func _ui_slot(kind: String) -> Control:
	if _ui_cursor < _ui_items.size():
		var c: Control = _ui_items[_ui_cursor]
		if str(c.get_meta("kind")) == kind:
			c.visible = true
			_ui_cursor += 1
			return c
		for i in range(_ui_cursor, _ui_items.size()):
			_ui_items[i].queue_free()
		_ui_items.resize(_ui_cursor)
	var made: Control = _ui_make(kind)
	made.set_meta("kind", kind)
	_info_col.add_child(made)
	_ui_items.append(made)
	_ui_cursor += 1
	return made


func _ui_make(kind: String) -> Control:
	match kind:
		"text":
			var t: RichTextLabel = RichTextLabel.new()
			t.bbcode_enabled = true
			t.fit_content = true
			t.scroll_active = false
			t.custom_minimum_size = Vector2(316, 0)
			t.add_theme_font_size_override("normal_font_size", 14)
			t.add_theme_font_size_override("bold_font_size", 14)
			return t
		"header":
			var h: Label = _label("", 12, Color(0.78, 0.66, 0.45))
			return h
		"bar":
			var row: HBoxContainer = HBoxContainer.new()
			row.add_theme_constant_override("separation", 6)
			row.mouse_filter = Control.MOUSE_FILTER_PASS
			var name_lbl: Label = _label("", 13)
			name_lbl.custom_minimum_size = Vector2(130, 0)
			name_lbl.clip_text = true
			name_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
			row.add_child(name_lbl)
			var pb: ProgressBar = ProgressBar.new()
			pb.show_percentage = false
			pb.max_value = 1.0
			pb.step = 0.0
			pb.custom_minimum_size = Vector2(100, 14)
			pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			pb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			pb.mouse_filter = Control.MOUSE_FILTER_PASS
			var bg: StyleBoxFlat = StyleBoxFlat.new()
			bg.bg_color = Color(0.2, 0.18, 0.16)
			bg.set_corner_radius_all(3)
			var fill: StyleBoxFlat = StyleBoxFlat.new()
			fill.bg_color = BAR_GOOD
			fill.set_corner_radius_all(3)
			pb.add_theme_stylebox_override("background", bg)
			pb.add_theme_stylebox_override("fill", fill)
			row.add_child(pb)
			var val: Label = _label("", 12, Color(0.85, 0.82, 0.74))
			val.custom_minimum_size = Vector2(80, 0)
			val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			val.mouse_filter = Control.MOUSE_FILTER_PASS
			row.add_child(val)
			row.set_meta("name", name_lbl)
			row.set_meta("bar", pb)
			row.set_meta("value", val)
			row.set_meta("fill", fill)
			return row
		_: # "buttons"
			var box: HFlowContainer = HFlowContainer.new()
			box.add_theme_constant_override("h_separation", 4)
			box.add_theme_constant_override("v_separation", 4)
			return box


func _ui_text(bbcode: String) -> void:
	var t: RichTextLabel = _ui_slot("text") as RichTextLabel
	if t.text != bbcode:
		t.text = bbcode


func _ui_header(text: String) -> void:
	(_ui_slot("header") as Label).text = text.to_upper()


func _ui_bar(name: String, frac: float, color: Color, value_text: String, tooltip: String = "") -> void:
	var row: Control = _ui_slot("bar")
	(row.get_meta("name") as Label).text = name
	(row.get_meta("bar") as ProgressBar).value = clampf(frac, 0.0, 1.0)
	(row.get_meta("fill") as StyleBoxFlat).bg_color = color
	(row.get_meta("value") as Label).text = value_text
	row.tooltip_text = tooltip
	(row.get_meta("name") as Label).tooltip_text = tooltip
	(row.get_meta("bar") as ProgressBar).tooltip_text = tooltip


# specs: [{text, cb: Callable, disabled?, pressed?, tooltip?, color?}]
func _ui_buttons(specs: Array) -> void:
	var box: Control = _ui_slot("buttons")
	while box.get_child_count() < specs.size():
		var b: Button = _button("", 13)
		b.pressed.connect(func() -> void:
			var cb: Variant = b.get_meta("cb", null)
			if cb is Callable:
				(cb as Callable).call())
		box.add_child(b)
	for i in range(box.get_child_count()):
		var b2: Button = box.get_child(i) as Button
		if i >= specs.size():
			b2.visible = false
			continue
		var s: Dictionary = specs[i]
		b2.visible = true
		b2.text = str(s.get("text", ""))
		b2.disabled = bool(s.get("disabled", false))
		b2.tooltip_text = str(s.get("tooltip", ""))
		b2.set_meta("cb", s.get("cb", null))
		var col: Color = s.get("color", Color(1, 1, 1))
		if bool(s.get("pressed", false)):
			col = GOLD
		b2.modulate = col


# ---------------------------------------------------------------- goals (the game teaches itself)

var _goals: Array = []
var _goal_index: int = 0
var _goal_panel: PanelContainer = null
var _goal_title: Label = null
var _goal_text: Label = null
var _goal_progress: ProgressBar = null
var _goal_show_btn: Button = null


func _build_goals(root: Control) -> void:
	var f: FileAccess = FileAccess.open("res://data/tutorial.json", FileAccess.READ)
	if f != null:
		var parsed: Variant = JSON.parse_string(f.get_as_text())
		if typeof(parsed) == TYPE_DICTIONARY:
			_goals = (parsed as Dictionary).get("goals", [])
	_goal_panel = _panel()
	_goal_panel.position = Vector2(8, 64)
	_goal_panel.custom_minimum_size = Vector2(300, 0)
	root.add_child(_goal_panel)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	_goal_panel.add_child(col)
	_goal_title = _label("", 17, Color(1.0, 0.85, 0.55))
	col.add_child(_goal_title)
	_goal_text = _label("", 14)
	_goal_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_goal_text.custom_minimum_size = Vector2(284, 0)
	col.add_child(_goal_text)
	_goal_progress = ProgressBar.new()
	_goal_progress.custom_minimum_size = Vector2(0, 12)
	_goal_progress.show_percentage = false
	var bg: StyleBoxFlat = StyleBoxFlat.new()
	bg.bg_color = Color(0.22, 0.2, 0.18)
	bg.set_corner_radius_all(3)
	var fill: StyleBoxFlat = StyleBoxFlat.new()
	fill.bg_color = Color(0.95, 0.75, 0.35)
	fill.set_corner_radius_all(3)
	_goal_progress.add_theme_stylebox_override("background", bg)
	_goal_progress.add_theme_stylebox_override("fill", fill)
	col.add_child(_goal_progress)
	_goal_show_btn = _button("Показать где", 14)
	_goal_show_btn.pressed.connect(_on_goal_show)
	col.add_child(_goal_show_btn)
	_goal_panel.visible = false


# Returns [current, target] for the goal's condition.
func _goal_progress_of(goal: Dictionary) -> Array:
	var c: Dictionary = goal.get("condition", {})
	var me: Dictionary = _view.call("my_player")
	var pid: int = int(_view.get("local_player_id"))
	var snap: Dictionary = _view.get("snapshot")
	var target: float = float(c.get("count", c.get("value", 1)))
	var current: float = 0.0
	match str(c.get("type", "")):
		"build":
			for b_var in snap.get("buildings", []):
				var b: Dictionary = b_var
				if int(b["owner"]) == pid and str(b["type"]) == str(c.get("building", "")):
					current += 1.0
		"sold":
			for b_var2 in snap.get("buildings", []):
				var b2: Dictionary = b_var2
				if int(b2["owner"]) == pid and (_data.building_def(str(b2["type"])).get("sells", []) as Array).has(str(c.get("good", ""))):
					current += float(b2.get("sold_total", 0))
		"net_income":
			current = float(int(me.get("income_min", 0)) - int(me.get("upkeep_min", 0)) - int(me.get("wages_min", 0)))
		"influence":
			for d_var in snap.get("districts", []):
				current = maxf(current, float((d_var as Dictionary).get("my_influence", 0.0)))
		"tier_growth":
			for d_var2 in snap.get("districts", []):
				var d: Dictionary = d_var2
				current = maxf(current, float(int(d.get("tier", 0)) - int(d.get("start_tier", 0))))
		"dirty":
			current = float(me.get("dirty", 0))
		"laundered_min":
			current = float(me.get("laundered_min", 0))
		"money":
			current = float(me.get("money", 0))
	return [current, target]


func _refresh_goals() -> void:
	while _goal_index < _goals.size():
		var p: Array = _goal_progress_of(_goals[_goal_index])
		if float(p[0]) < float(p[1]):
			break
		_push_message("Задача выполнена: " + str((_goals[_goal_index] as Dictionary).get("title", "")), Color(0.6, 1.0, 0.5))
		_goal_index += 1
	_goal_panel.visible = _in_game() and _goal_index < _goals.size() and not _menu_panel.visible
	if not _goal_panel.visible:
		return
	var goal: Dictionary = _goals[_goal_index]
	var prog: Array = _goal_progress_of(goal)
	_goal_title.text = "Задача %d/%d · %s" % [_goal_index + 1, _goals.size(), str(goal.get("title", ""))]
	_goal_text.text = str(goal.get("text", ""))
	_goal_progress.max_value = maxf(1.0, float(prog[1]))
	_goal_progress.value = clampf(float(prog[0]), 0.0, float(prog[1]))
	_goal_show_btn.visible = goal.has("focus") or goal.has("select") or goal.has("open")


func _my_hq_tile() -> Vector2i:
	var me: Dictionary = _view.call("my_player")
	var b: Dictionary = _view.call("building_by_id", int(me.get("hq_id", -1)))
	return Vector2i(int(b.get("x", 4)), int(b.get("y", 4)))


func _on_goal_show() -> void:
	if _goal_index >= _goals.size():
		return
	var goal: Dictionary = _goals[_goal_index]
	var map: Object = _view.get("map")
	var hq: Vector2i = _my_hq_tile()
	# "open": select one of your buildings of that type (basements are built from its panel).
	if goal.has("open"):
		var pid: int = int(_view.get("local_player_id"))
		for t_var in goal["open"]:
			for b_var in (_view.get("snapshot") as Dictionary).get("buildings", []):
				var b: Dictionary = b_var
				if int(b["owner"]) == pid and str(b["type"]) == str(t_var) and not b.has("layer"):
					var tile: Vector2i = Vector2i(int(b["x"]), int(b["y"]))
					_view.call("focus_tile", tile)
					_view.call("set_mode", "select", "")
					_view.call("select_tile", tile)
					return
	# Best hint: the free site nearest home where the building really fits.
	if goal.has("select"):
		var site: Dictionary = _view.call("find_site", str(goal["select"]), hq)
		if not site.is_empty():
			_view.call("focus_tile", Vector2i(int(site["x"]), int(site["y"])))
			_view.call("set_mode", "build", str(goal["select"]))
			return
	if goal.has("focus"):
		var best: int = -1
		var best_d: float = INF
		var types: Array = map.get("district_types")
		for i in range(types.size()):
			if str(types[i]) != str(goal["focus"]):
				continue
			var dist: float = (map.call("district_center", i) as Vector2).distance_to(Vector2(hq))
			if dist < best_d:
				best_d = dist
				best = i
		if best >= 0:
			var c: Vector2 = map.call("district_center", best)
			_view.call("focus_tile", Vector2i(roundi(c.x), roundi(c.y)))
	if goal.has("select"):
		_view.call("set_mode", "build", str(goal["select"]))


# ---------------------------------------------------------------- top bar, build bar, panels

func _build_top_bar(root: Control) -> void:
	_top_bar = _panel()
	_top_bar.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_top_bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_top_bar.position.y = 6
	root.add_child(_top_bar)
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	_top_bar.add_child(row)
	_money_lbl = _label("$ —", 20, Color(0.75, 0.95, 0.65))
	_money_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_money_lbl.tooltip_text = "Чистые деньги: на них строят, покупают грузовики и платят зарплаты."
	row.add_child(_money_lbl)
	_dirty_lbl = _label("", 16, DIRTY_COLOR)
	_dirty_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(_dirty_lbl)
	_flow_lbl = _label("", 14)
	row.add_child(_flow_lbl)
	row.add_child(VSeparator.new())
	_trucks_lbl = _label("Грузовики —", 14)
	row.add_child(_trucks_lbl)
	_truck_btn = _button("+ грузовик")
	_truck_btn.pressed.connect(func() -> void: _submit("buy_truck", {}))
	row.add_child(_truck_btn)
	row.add_child(VSeparator.new())
	_clock_lbl = _label("00:00", 16)
	_clock_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(_clock_lbl)
	_speed_box = HBoxContainer.new()
	row.add_child(_speed_box)
	_under_btn = _button("Подполье")
	_under_btn.toggle_mode = true
	_under_btn.tooltip_text = "Tab: подвалы, жар по районам и дела полиции. Видите только вы."
	_under_btn.toggled.connect(func(on: bool) -> void: _view.call("set_underworld", on))
	row.add_child(_under_btn)
	var menu_btn: Button = _button("Меню")
	menu_btn.pressed.connect(func() -> void: _show_menu(not _menu_panel.visible))
	row.add_child(menu_btn)


func _rebuild_speed_buttons(speeds: Array) -> void:
	if _speed_buttons.size() == speeds.size() + 1:
		return
	for c in _speed_box.get_children():
		c.queue_free()
	_speed_buttons.clear()
	var pause_btn: Button = _button("⏸")
	pause_btn.tooltip_text = "Пауза (Пробел)"
	pause_btn.pressed.connect(func() -> void: _net.call("request_toggle_pause"))
	_speed_box.add_child(pause_btn)
	_speed_buttons[0] = pause_btn
	for s_var in speeds:
		var s: int = int(s_var)
		var b: Button = _button("%d×" % s)
		b.pressed.connect(func() -> void: _net.call("request_set_speed", s))
		_speed_box.add_child(b)
		_speed_buttons[s] = b


func _build_build_bar(root: Control) -> void:
	_build_bar = _panel()
	_build_bar.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_build_bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_build_bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_build_bar.position.y = -8
	root.add_child(_build_bar)
	var col: VBoxContainer = VBoxContainer.new()
	_build_bar.add_child(col)
	_hint_lbl = _label("", 13, Color(0.85, 0.82, 0.7))
	_hint_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_hint_lbl)
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	col.add_child(row)
	var index: int = 0
	for g in BUILD_GROUPS:
		var group_box: VBoxContainer = VBoxContainer.new()
		group_box.add_theme_constant_override("separation", 2)
		var head: Label = _label(str(g["title"]), 10, Color(0.75, 0.65, 0.45))
		head.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		group_box.add_child(head)
		var buttons: HBoxContainer = HBoxContainer.new()
		buttons.add_theme_constant_override("separation", 3)
		group_box.add_child(buttons)
		var any: bool = false
		for type_id in _build_order:
			if _build_group(type_id) != str(g["id"]):
				continue
			var def: Dictionary = _data.building_def(type_id)
			var key: String = str(index + 1) if index < 9 else "0"
			var b: Button = _button("%s %s\n$%d" % [key, str(def.get("short", def.get("name", type_id))), roundi(float(def.get("cost", 0)))], 12)
			b.tooltip_text = _build_tooltip(type_id)
			b.toggle_mode = true
			b.pressed.connect(func() -> void: _toggle_build(type_id))
			buttons.add_child(b)
			_build_buttons[type_id] = b
			index += 1
			any = true
		if any:
			if row.get_child_count() > 0:
				row.add_child(VSeparator.new())
			row.add_child(group_box)
	row.add_child(VSeparator.new())
	_demolish_btn = _button("X Снести\n ", 12)
	_demolish_btn.toggle_mode = true
	_demolish_btn.pressed.connect(func() -> void: _view.call("set_mode", "select" if _view.get("mode") == "demolish" else "demolish", ""))
	row.add_child(_demolish_btn)


func _build_info_panel(root: Control) -> void:
	_info_panel = _panel()
	_info_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_info_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_info_panel.position = Vector2(-8, 64)
	_info_panel.custom_minimum_size = Vector2(340, 0)
	root.add_child(_info_panel)
	var outer: VBoxContainer = VBoxContainer.new()
	outer.add_theme_constant_override("separation", 6)
	_info_panel.add_child(outer)
	_info_title = _label("", 18, Color(1.0, 0.88, 0.6))
	outer.add_child(_info_title)
	_info_scroll = ScrollContainer.new()
	_info_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	outer.add_child(_info_scroll)
	_info_col = VBoxContainer.new()
	_info_col.add_theme_constant_override("separation", 5)
	_info_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_info_scroll.add_child(_info_col)
	_info_panel.visible = false


func _fit_info_panel() -> void:
	var want: float = _info_col.get_combined_minimum_size().y
	var room: float = get_viewport().get_visible_rect().size.y - 64.0 - 150.0
	_info_scroll.custom_minimum_size = Vector2(324, minf(want, maxf(160.0, room)))


func _build_log(root: Control) -> void:
	_log_box = VBoxContainer.new()
	_log_box.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_log_box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_log_box.position = Vector2(10, -120)
	_log_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_log_box)


func _build_menu(root: Control) -> void:
	var center: CenterContainer = CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(center)
	_menu_panel = _panel(0.95)
	center.add_child(_menu_panel)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	col.custom_minimum_size = Vector2(340, 0)
	_menu_panel.add_child(col)
	var title: Label = _label("ФАСАД", 40, Color(1.0, 0.85, 0.55))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(title)
	var sub: Label = _label("Город. Сухой закон. 1924.", 14, Color(0.75, 0.7, 0.6))
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(sub)

	_menu_game_box = VBoxContainer.new()
	_menu_game_box.add_theme_constant_override("separation", 8)
	col.add_child(_menu_game_box)
	var resume: Button = _button("Продолжить", 16)
	resume.pressed.connect(func() -> void: _show_menu(false))
	_menu_game_box.add_child(resume)
	_rematch_btn = _button("Новая партия", 16)
	_rematch_btn.pressed.connect(func() -> void: _net.call("request_rematch"))
	_menu_game_box.add_child(_rematch_btn)
	var leave: Button = _button("Выйти в главное меню", 16)
	leave.pressed.connect(func() -> void: _net.call("disconnect_peer"))
	_menu_game_box.add_child(leave)

	var solo: Button = _button("Одиночная игра", 18)
	solo.pressed.connect(func() -> void: _net.call("start_solo"))
	col.add_child(solo)
	col.add_child(HSeparator.new())
	var net_row: HBoxContainer = HBoxContainer.new()
	col.add_child(net_row)
	_ip_input = LineEdit.new()
	_ip_input.text = "127.0.0.1"
	_ip_input.custom_minimum_size = Vector2(150, 0)
	net_row.add_child(_ip_input)
	_port_input = LineEdit.new()
	_port_input.text = "7777"
	_port_input.custom_minimum_size = Vector2(70, 0)
	net_row.add_child(_port_input)
	var host: Button = _button("Создать сервер", 15)
	host.pressed.connect(func() -> void: _net.call("start_server", _port(), false))
	col.add_child(host)
	var join: Button = _button("Подключиться", 15)
	join.pressed.connect(func() -> void: _net.call("join_server", _ip_input.text.strip_edges(), _port()))
	col.add_child(join)
	_menu_status = _label("", 13, Color(0.8, 0.75, 0.65))
	_menu_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_menu_status)
	var help: Label = _label("WASD / ПКМ — камера, колесо — зум, зажатое колесо — поворот\n1–0 — стройка, R — повернуть, X — снос, Esc — отмена\nTab — подполье, Пробел — пауза", 12, Color(0.65, 0.62, 0.55))
	help.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(help)


func _port() -> int:
	return int(_port_input.text) if _port_input.text.is_valid_int() else 7777


func _show_menu(show: bool) -> void:
	var in_game: bool = _in_game()
	_menu_panel.visible = show or not in_game
	_menu_game_box.visible = in_game
	_top_bar.visible = in_game
	_build_bar.visible = in_game
	if not in_game:
		_info_panel.visible = false


func _in_game() -> bool:
	return _net != null and int(_net.get("local_player_id")) >= 0


# ---------------------------------------------------------------- events

func _on_connection_status(text: String, _connected: bool, _hosting: bool, _player_id: int) -> void:
	_menu_status.text = text
	_show_menu(not _in_game())


func _on_match_restarted() -> void:
	_last_event_seq = 0
	_goal_index = 0
	_show_menu(false)
	_push_message("Новая партия", Color(1.0, 0.85, 0.55))


func _on_mode_changed(mode: String, type_id: String) -> void:
	for t in _build_buttons.keys():
		(_build_buttons[t] as Button).set_pressed_no_signal(mode == "build" and t == type_id)
	_demolish_btn.set_pressed_no_signal(mode == "demolish")
	_refresh_hint()


func _toggle_build(type_id: String) -> void:
	if _view.get("mode") == "build" and _view.get("build_type") == type_id:
		_view.call("set_mode", "select", "")
	else:
		_view.call("set_mode", "build", type_id)


func _tile_command(action: String, extra: Dictionary = {}) -> void:
	var t: Vector2i = _view.get("selected_tile")
	var payload: Dictionary = {"x": t.x, "y": t.y}
	payload.merge(extra)
	_submit(action, payload)


func _submit(action: String, payload: Dictionary) -> void:
	if _net != null:
		_net.call("submit_intent", action, payload)


func _toggle_underworld() -> void:
	_under_btn.button_pressed = not _under_btn.button_pressed # emits toggled -> view


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not _in_game():
		return
	var key: InputEventKey = event
	if not key.pressed or key.echo or get_viewport().gui_get_focus_owner() is LineEdit:
		return
	var hot: int = HOTKEYS.find(key.keycode)
	if hot >= 0 and hot < _build_order.size():
		_toggle_build(_build_order[hot])
		get_viewport().set_input_as_handled()
	elif key.keycode == KEY_X:
		_view.call("set_mode", "select" if _view.get("mode") == "demolish" else "demolish", "")
	elif key.keycode == KEY_TAB:
		_toggle_underworld()
		get_viewport().set_input_as_handled()
	elif key.keycode == KEY_SPACE:
		_net.call("request_toggle_pause")
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	for i in range(_messages.size() - 1, -1, -1):
		var m: Dictionary = _messages[i]
		m["ttl"] = float(m["ttl"]) - delta
		var lbl: Label = m["label"]
		lbl.modulate.a = clampf(float(m["ttl"]), 0.0, 1.0)
		if float(m["ttl"]) <= 0.0:
			lbl.queue_free()
			_messages.remove_at(i)
	if _view != null and _view.get("mode") == "build":
		_refresh_hint()
	if _info_panel != null and _info_panel.visible:
		_fit_info_panel()


func _push_message(text: String, color: Color = TEXT_COLOR) -> void:
	var lbl: Label = _label(text, 14, color)
	lbl.add_theme_constant_override("outline_size", 4)
	lbl.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	_log_box.add_child(lbl)
	_messages.append({"label": lbl, "ttl": MESSAGE_LIFETIME_SEC})
	while _messages.size() > MAX_MESSAGES:
		(_messages[0]["label"] as Label).queue_free()
		_messages.remove_at(0)


# ---------------------------------------------------------------- refresh from snapshot

func _refresh() -> void:
	var snap: Dictionary = _view.get("snapshot")
	var me: Dictionary = _view.call("my_player")
	if me.is_empty():
		return
	var money: int = int(me.get("money", 0))
	_money_lbl.text = "$ " + _fmt_money(money)
	_money_lbl.add_theme_color_override("font_color", Color(0.75, 0.95, 0.65) if money >= 0 else Color(1.0, 0.4, 0.35))
	var dirty: int = int(me.get("dirty", 0))
	_dirty_lbl.visible = dirty > 0 or int(me.get("dirty_min", 0)) > 0
	_dirty_lbl.text = "грязные $ " + _fmt_money(dirty)
	_dirty_lbl.tooltip_text = "Грязные деньги из подполья: +%d за минуту, отмыто %d.\nНа стройку их не потратить — только на подвалы и взятки. Отмывайте через лавки (кликните по лавке → «Отмывание»)." % [int(me.get("dirty_min", 0)), int(me.get("laundered_min", 0))]
	var income: int = int(me.get("income_min", 0))
	var upkeep: int = int(me.get("upkeep_min", 0))
	var wages: int = int(me.get("wages_min", 0))
	var washed: int = int(me.get("laundered_min", 0))
	var net: int = income + washed - upkeep - wages
	_flow_lbl.text = "+%d  −%d  = %s%d /мин" % [income + washed, upkeep + wages, "+" if net >= 0 else "−", absi(net)]
	_flow_lbl.tooltip_text = "За последнюю минуту:\nпродажи +%d\nотмыто +%d\nсодержание зданий и грузовиков −%d\nзарплаты рабочим −%d" % [income, washed, upkeep, wages]
	_flow_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_trucks_lbl.text = "Грузовики %d/%d" % [int(me.get("trucks_idle", 0)), int(me.get("trucks_total", 0))]
	_trucks_lbl.tooltip_text = "Свободно %d из %d грузовиков" % [int(me.get("trucks_idle", 0)), int(me.get("trucks_total", 0))]
	_trucks_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_truck_btn.text = "+ грузовик $%d" % _data.bal_i("truck_cost")
	var cases: Array = me.get("cases", [])
	var worst: int = 0
	for c in cases:
		worst = maxi(worst, int((c as Dictionary).get("stage", 0)))
	_under_btn.text = "Подполье" if worst == 0 else "Подполье · %s" % CASE_NAMES[worst]
	_under_btn.add_theme_color_override("font_color", TEXT_COLOR if worst == 0 else (BAR_MID if worst == 1 else BAR_BAD))

	var tick_rate: int = maxi(1, int(snap.get("tick_rate", 10)))
	var secs: int = floori(float(int(snap.get("tick", 0))) / float(tick_rate))
	var hour: float = float(snap.get("hour", 0.0))
	_clock_lbl.text = "День %d  %02d:%02d %s" % [int(snap.get("day", 1)), floori(hour), floori(fmod(hour, 1.0) * 60.0), PHASE_NAMES.get(str(snap.get("phase", "day")), "")]
	_clock_lbl.tooltip_text = "Время в городе. Утром и днём лучше берут консервы, вечером — газировку и сигары, ночью пьют самогон, а полиция видит меньше. Партия идёт %s" % ("%02d:%02d" % [floori(float(secs) / 60.0), secs % 60])
	_rebuild_speed_buttons(snap.get("sim_speeds", []))
	var time_control: bool = bool(snap.get("time_control", false))
	var paused: bool = bool(snap.get("is_paused", false))
	var speed: int = int(snap.get("sim_speed", 1))
	for s in _speed_buttons.keys():
		var b: Button = _speed_buttons[s]
		b.disabled = not time_control
		b.modulate = Color(1.0, 0.85, 0.45) if (paused and s == 0) or (not paused and s == speed) else Color(1, 1, 1)
	var votes: int = int(snap.get("rematch_votes", 0))
	_rematch_btn.text = "Новая партия" if votes == 0 else "Новая партия (%d/%d)" % [votes, int(snap.get("humans", 1))]

	for e_var in me.get("events", []):
		var e: Dictionary = e_var
		if int(e.get("seq", 0)) > _last_event_seq:
			_last_event_seq = int(e["seq"])
			_push_message(_event_text(e), _event_color(str(e.get("kind", ""))))
	_refresh_info()
	_refresh_goals()


func _event_color(kind: String) -> Color:
	match kind:
		"case_check", "case_search", "raid":
			return Color(1.0, 0.45, 0.35)
		"case_rumors":
			return Color(1.0, 0.75, 0.4)
		"case_dropped", "case_check_clean", "case_search_clean", "bribed":
			return Color(0.7, 0.9, 0.6)
		"tier_up", "district_won":
			return Color(0.75, 0.95, 0.65)
		"raid_news":
			return DIRTY_COLOR
	return Color(1.0, 0.8, 0.5)


func _event_text(e: Dictionary) -> String:
	var params: Dictionary = e.get("params", {})
	var dname: String = str(params.get("district", ""))
	var bname: String = str(_data.building_def(str(params.get("building", ""))).get("name", ""))
	match str(e.get("kind", "")):
		"cargo_lost":
			return "Груз потерян: %d %s" % [int(params.get("amount", 0)), _good_name(str(params.get("good", "")))]
		"district_won":
			return "Район ваш: %s. Земля там теперь дешевле" % dname
		"district_lost":
			return "Вы потеряли влияние в районе %s" % dname
		"tier_up":
			var fresh: PackedStringArray = []
			for g in params.get("new_needs", []):
				fresh.append(_good_name(str(g)).to_lower())
			return "%s: жители выросли до «%s»%s" % [dname, str(params.get("tier_name", "")), (". Теперь им нужно: " + ", ".join(fresh)) if not fresh.is_empty() else ""]
		"tier_down":
			return "%s: жители обеднели до «%s» — им чего-то не хватает" % [dname, str(params.get("tier_name", ""))]
		"case_rumors":
			return "%s: пошли слухи, копы присматриваются. Сбавьте обороты" % dname
		"case_dropped":
			return "%s: слухи утихли" % dname
		"case_check":
			return "%s: инспектор идёт с проверкой в «%s» — %d с. Остановите подвал или дайте взятку" % [dname, bname, int(params.get("sec", 0))]
		"case_check_clean":
			return "%s: проверка ничего не нашла" % dname
		"case_search":
			return "%s: ордер на обыск «%s» — %d с! Сожгите подвал или купите судью" % [dname, bname, int(params.get("sec", 0))]
		"case_search_clean":
			return "%s: обыск ничего не нашёл" % dname
		"raid":
			return "ОБЛАВА в «%s» (%s): подвал уничтожен, изъято $%d грязных, штраф $%d, здание опечатано на %d с" % [bname, dname, int(params.get("seized", 0)), int(params.get("fine", 0)), int(params.get("sec", 0))]
		"raid_news":
			return "Газеты: облава федералов в районе %s" % dname
		"bribed":
			return "%s: взятка $%d сработала, дело притормозили" % [dname, int(params.get("cost", 0))]
	return str(e.get("kind", ""))


func _refresh_hint() -> void:
	var mode: String = str(_view.get("mode"))
	match mode:
		"build":
			var type_id: String = str(_view.get("build_type"))
			var name: String = str(_data.building_def(type_id).get("name", type_id))
			var tile: Vector2i = _view.get("hovered_tile")
			var reason: String = str(_view.get("hover_block_reason"))
			var cost_text: String = ""
			if (_view.get("map")).in_bounds(tile):
				cost_text = " — цена $%d с землёй" % int(_view.call("build_cost", type_id, tile))
			_hint_lbl.text = "%s%s. ЛКМ — построить, R — повернуть фасад, ПКМ/Esc — отмена" % [name, cost_text]
			if reason != "" and (_view.get("map")).in_bounds(tile):
				_hint_lbl.text = "%s: %s" % [name, reason]
		"demolish":
			_hint_lbl.text = "Снос: ЛКМ по своему зданию (вернётся %d%% цены). ПКМ/Esc — отмена" % roundi(_data.bal_f("demolish_refund_ratio") * 100.0)
		_:
			_hint_lbl.text = "Фермы — за городом, лавки — где живут люди. Кликните по дому, чтобы увидеть, чего хотят жители"


# ---------------------------------------------------------------- info panel

func _refresh_info() -> void:
	var tile: Vector2i = _view.get("selected_tile")
	var map: Object = _view.get("map")
	if not _in_game() or map == null or not map.call("in_bounds", tile):
		_info_panel.visible = false
		return
	_info_panel.visible = true
	var b: Dictionary = _view.call("building_at", tile)
	if b.is_empty():
		var di: int = int(map.call("district_at", tile))
		if di < 0:
			_info_panel.visible = false
			return
		_show_district(di)
	else:
		_show_building(b)
	_fit_info_panel()


func _show_district(index: int) -> void:
	var map: Object = _view.get("map")
	var type_id: String = str((map.get("district_types") as Array)[index])
	var t: Dictionary = _data.district_type(type_id)
	var d: Dictionary = _view.call("district_info", index)
	_info_title.text = str((map.get("district_names") as Array)[index])
	var tier: int = int(d.get("tier", 0))
	var max_tier: int = int(d.get("max_tier", 0))
	_ui_begin()
	_ui_text("[color=#c8b89a]%s[/color] · [color=%s][b]%s[/b][/color] · жителей [b]%d[/b]" % [str(t.get("name", type_id)), _hex(_tier_color(tier)), _tier_name(tier), int(d.get("pop", 0))])

	_ui_header("Чего хотят жители")
	var sat: Dictionary = d.get("satisfaction", {})
	var demand: Dictionary = d.get("demand_per_min", {})
	for g_var in d.get("basic", []):
		var g: String = str(g_var)
		var s: float = float(sat.get(g, 0.0))
		_ui_bar(_good_name(g), s, _need_color(s), "%d%% · %d/мин" % [roundi(s * 100.0), roundi(float(demand.get(g, 0.0)))], "Нужно для жизни и роста. Продают: %s" % _sellers_of(g))
	for g_var2 in d.get("luxury", []):
		var g2: String = str(g_var2)
		var s2: float = float(sat.get(g2, 0.0))
		var tip: String = "Роскошь: не обязательна, но поднимает потолок населения и хорошо платит."
		if _data.is_illegal(g2):
			tip += " Запрещено сухим законом — продаётся только из подполья (спикизи)."
		_ui_bar(_good_name(g2) + " ✦", s2, DIRTY_COLOR if _data.is_illegal(g2) else _good_color(g2), "%d%% · %d/мин" % [roundi(s2 * 100.0), roundi(float(demand.get(g2, 0.0)))], tip)

	var prog: float = float(d.get("tier_progress", 0.0))
	if tier < max_tier:
		var next_names: PackedStringArray = []
		for g3 in d.get("next_basic", []):
			next_names.append(_good_name(str(g3)).to_lower())
		_ui_bar("Рост → " + _tier_name(tier + 1), maxf(prog, 0.0), _tier_color(tier + 1), "%d%%" % roundi(maxf(prog, 0.0) * 100.0),
			"Держите основные потребности выше %d%%, и жители вырастут." % roundi(_data.pop_f("upgrade_satisfaction") * 100.0))
		_ui_text("[color=#9a9080]Обеспечьте основное на %d%% — вырастут до «%s», станут богаче и захотят: %s.[/color]" % [roundi(_data.pop_f("upgrade_satisfaction") * 100.0), _tier_name(tier + 1), ", ".join(next_names)])
	elif max_tier < _data.tier_count() - 1:
		_ui_text("[color=#9a9080]Выше «%s» здесь не вырасти: богаче живут ближе к центру.[/color]" % _tier_name(tier))
	if prog < 0.0:
		_ui_bar("Упадок", -prog, BAR_BAD, "→ " + _tier_name(tier - 1), "Основного не хватает — жители беднеют.")

	_ui_header("Люди и влияние")
	var free_hands: int = int(d.get("labor", 0)) - int(d.get("employed", 0))
	_ui_text("Свободных рук [b]%d[/b] из %d · зарплата $%.1f/мин · земля $%d" % [free_hands, int(d.get("labor", 0)), float(d.get("wage", 0.0)), int(d.get("land_price", 0))])
	var infl: float = float(d.get("my_influence", 0.0))
	var mine: bool = bool(d.get("mine", false))
	_ui_bar("Ваше влияние", infl / 100.0, GOLD if mine else Color(0.6, 0.65, 0.8), ("★ район ваш" if mine else "%d%% / %d%%" % [roundi(infl), roundi(_data.bal_f("control_threshold"))]),
		"Растёт от ваших рабочих мест, лавок и продаж здесь. С %d%% район ваш: земля дешевле на %d%%." % [roundi(_data.bal_f("control_threshold")), roundi(_data.bal_f("control_land_discount") * 100.0)])

	var heat: float = float(d.get("my_heat", 0.0))
	var case: Dictionary = d.get("my_case", {})
	if heat >= 1.0 or int(case.get("stage", 0)) > 0 or bool(_view.get("underworld")):
		_ui_header("Подполье · полиция ×%.1f" % float(t.get("police", 1.0)))
		_ui_bar("Жар", heat / 100.0, HEAT_COLOR, "%d · %s" % [roundi(heat), CASE_NAMES[int(case.get("stage", 0))] if int(case.get("stage", 0)) > 0 else "тихо"], _heat_tooltip())
		_case_ui(index, case)

	var allowed: PackedStringArray = []
	for bt in _build_order:
		if (_data.building_def(bt).get("allowed_district_types", []) as Array).has(type_id):
			allowed.append(str(_data.building_def(bt).get("name", bt)))
	_ui_text("[color=#9a9080]Можно строить: %s[/color]" % (", ".join(allowed) if not allowed.is_empty() else "ничего"))
	_ui_end()


func _heat_tooltip() -> String:
	return "Жар — сколько копы о вас знают в этом районе. Растёт от работающих самогонных кубов, продаж в спикизи, грузовиков с самогоном и отмывания сверх меры; ночью полиция видит меньше. Остывает сам.\n%d — слухи, %d — проверка, %d — обыск." % [roundi(_data.bal_f("case_rumor_heat")), roundi(_data.bal_f("case_check_heat")), roundi(_data.bal_f("case_warrant_heat"))]


# What the police are doing in a district, and what you can do about it.
func _case_ui(district: int, case: Dictionary) -> void:
	var stage: int = int(case.get("stage", 0))
	var timer: int = int(case.get("timer", 0))
	var target: Dictionary = _view.call("building_by_id", int(case.get("target", -1)))
	var tname: String = str(_data.building_def(str(target.get("type", ""))).get("name", "здание"))
	match stage:
		1:
			_ui_text("[color=#ffc070]Слухи:[/color] копы присматриваются. Сбавьте обороты — жар сам остынет, а при %d придёт инспектор." % roundi(_data.bal_f("case_check_heat")))
		2:
			_ui_text("[color=#ff8a7a][b]Проверка:[/b] инспектор у «%s» — %d с.[/color] Остановите подвал до конца проверки или заплатите." % [tname, timer])
			var cost: int = _data.bal_i("bribe_inspector")
			_ui_buttons([
				{"text": "Взятка инспектору $%d" % cost, "cb": func() -> void: _submit("bribe", {"district": district}), "color": DIRTY_COLOR, "disabled": int(_view.call("my_player").get("dirty", 0)) < cost, "tooltip": "Платится грязными деньгами"},
				{"text": "Показать", "cb": func() -> void: _select_building(target)},
			])
		3:
			_ui_text("[color=#ff5a4a][b]Обыск:[/b] ордер на «%s» — %d с![/color] Если подвал ещё будет там — облава: подвал уничтожат, изымут часть грязных, здание опечатают." % [tname, timer])
			var cost2: int = _data.bal_i("bribe_judge")
			_ui_buttons([
				{"text": "Купить судью $%d" % cost2, "cb": func() -> void: _submit("bribe", {"district": district}), "color": DIRTY_COLOR, "disabled": int(_view.call("my_player").get("dirty", 0)) < cost2, "tooltip": "Платится грязными деньгами"},
				{"text": "Сжечь подвал", "cb": func() -> void: _submit("burn_basement", {"x": int(target.get("x", -1)), "y": int(target.get("y", -1))}), "color": HEAT_COLOR, "tooltip": "Уничтожить подвал и всё в нём: полиции будет нечего найти"},
				{"text": "Показать", "cb": func() -> void: _select_building(target)},
			])


func _select_building(b: Dictionary) -> void:
	if b.is_empty():
		return
	var tile: Vector2i = Vector2i(int(b["x"]), int(b["y"]))
	_view.call("focus_tile", tile)
	_view.call("select_tile", tile)


func _show_building(b: Dictionary) -> void:
	var type_id: String = str(b["type"])
	var def: Dictionary = _data.building_def(type_id)
	var mine: bool = int(b["owner"]) == int(_view.get("local_player_id"))
	_info_title.text = str(def.get("name", type_id))
	_ui_begin()
	if not mine:
		_ui_text("Владелец: игрок %d\n[color=#9a9080]Что внутри — неизвестно.[/color]" % (int(b["owner"]) + 1))
		_ui_end()
		return

	_ui_text(_status_text(b, def))
	_production_ui(b, def)
	var tile: Vector2i = Vector2i(int(b["x"]), int(b["y"]))
	if def.has("sells"):
		var di: int = int((_view.get("map") as Object).call("district_at", tile))
		var d: Dictionary = _view.call("district_info", di)
		var sat: Dictionary = d.get("satisfaction", {})
		for g_var in def["sells"]:
			var g: String = str(g_var)
			if sat.has(g):
				var s: float = float(sat[g])
				_ui_bar("Спрос закрыт", s, _need_color(s), "%d%%" % roundi(s * 100.0), "Насколько район обеспечен «%s» (все лавки вместе)" % _good_name(g))
	_ui_text("[color=#9a9080]Содержание $%d/мин · зарплаты $%.1f/мин[/color]" % [roundi(float(def.get("upkeep_per_min", 0))), float(b.get("wage_min", 0.0))])

	if float(def.get("launder_base_per_min", 0.0)) > 0.0:
		_launder_ui(b)
	_basement_ui(b)
	for c_var in (_view.call("my_player") as Dictionary).get("cases", []):
		var c: Dictionary = c_var
		if int(c.get("target", -1)) == int(b["id"]):
			_ui_header("Полиция")
			_case_ui(int(c["district"]), c)

	var specs: Array = []
	if not _data.is_storage(type_id) and int(b.get("sealed", 0)) <= 0:
		specs.append({"text": "Запустить" if bool(b.get("paused", false)) else "Остановить", "cb": func() -> void: _submit("toggle_building", {"x": tile.x, "y": tile.y})})
	if bool(def.get("demolishable", true)):
		specs.append({"text": "Снести (+$%d)" % roundi(float(def.get("cost", 0)) * _data.bal_f("demolish_refund_ratio")), "cb": func() -> void: _submit("demolish", {"x": tile.x, "y": tile.y})})
	if not specs.is_empty():
		_ui_buttons(specs)
	_ui_end()


# Recipe, cycle, stock and crew as bars (shared by street buildings and basements).
func _production_ui(b: Dictionary, def: Dictionary) -> void:
	var recipe: Dictionary = def.get("recipe", {})
	if not recipe.is_empty():
		_ui_text("[color=#c8b89a]%s → %s за %d с[/color]" % [_goods_list(recipe.get("inputs", {})), _goods_list(recipe.get("outputs", {})), roundi(float(recipe["cycle_sec"]))])
		var total: int = _data.seconds_to_ticks(float(recipe["cycle_sec"]))
		var frac: float = float(b.get("progress", 0)) / float(total) if bool(b.get("running", false)) else 0.0
		_ui_bar("Работа", frac, Color(0.55, 0.7, 0.95), "%d%%" % roundi(frac * 100.0))
	var sells: Array = def.get("sells", [])
	if not sells.is_empty():
		var names: PackedStringArray = []
		for g in sells:
			names.append(_good_name(str(g)))
		_ui_text("Продаёт жителям района: %s · продано [b]%d[/b]" % [", ".join(names), int(b.get("sold_total", 0))])
	var stock: Dictionary = b.get("stock", {})
	var incoming: Dictionary = b.get("incoming", {})
	var cap: int = _data.storage_of(str(b["type"]))
	var shown: Array[String] = []
	for g2 in (recipe.get("inputs", {}) as Dictionary).keys():
		shown.append(str(g2))
	for g3 in (recipe.get("outputs", {}) as Dictionary).keys():
		if not shown.has(str(g3)):
			shown.append(str(g3))
	for g4 in sells:
		if not shown.has(str(g4)):
			shown.append(str(g4))
	for g5 in stock.keys():
		if not shown.has(str(g5)) and int(stock[g5]) > 0:
			shown.append(str(g5))
	if not shown.is_empty():
		_ui_header("Склад · до %d на товар" % cap)
	for g6 in shown:
		var have: int = int(stock.get(g6, 0))
		var inc: int = int(incoming.get(g6, 0))
		_ui_bar(_good_name(g6), float(have) / float(maxi(1, cap)), _good_color(g6), "%d/%d%s" % [have, cap, (" +%d" % inc) if inc > 0 else ""], ("%d едет грузовиком" % inc) if inc > 0 else "")
	var need: int = int(b.get("workers", 0))
	if need > 0:
		var staff: int = int(b.get("staff", 0))
		var f: float = float(staff) / float(need)
		_ui_bar("Рабочие", f, _need_color(f), "%d/%d" % [staff, need], "Нанимаются в ближайших районах. Неполная смена — работа медленнее.")


func _launder_ui(b: Dictionary) -> void:
	var tile: Vector2i = Vector2i(int(b["x"]), int(b["y"]))
	var level: int = int(b.get("launder", 0))
	var limit: int = int(b.get("launder_limit", 0))
	_ui_header("Отмывание")
	_ui_text("Лавка может правдоподобно показать [b]$%d/мин[/b] сверх выручки (выручка $%d/мин). Сейчас отмывается $%d/мин, комиссия %d%%." % [limit, int(b.get("revenue_min", 0)), int(b.get("launder_rate", 0)), roundi(_data.bal_f("launder_fee") * 100.0)])
	_ui_buttons([
		{"text": "Выкл", "pressed": level == 0, "cb": func() -> void: _submit("set_launder", {"x": tile.x, "y": tile.y, "level": 0})},
		{"text": "В пределах", "pressed": level == 1, "cb": func() -> void: _submit("set_launder", {"x": tile.x, "y": tile.y, "level": 1}), "tooltip": "Безопасно: не больше, чем лавка правдоподобно зарабатывает"},
		{"text": "Сверх ×%.0f (жар!)" % _data.bal_f("launder_over_factor"), "pressed": level == 2, "cb": func() -> void: _submit("set_launder", {"x": tile.x, "y": tile.y, "level": 2}), "color": HEAT_COLOR, "tooltip": "Быстрее, но каждый лишний доллар поднимает жар в районе"},
	])


func _basement_ui(host: Dictionary) -> void:
	var options: Array[String] = _data.basements_for_host(str(host["type"]))
	if options.is_empty():
		return
	var tile: Vector2i = Vector2i(int(host["x"]), int(host["y"]))
	_ui_header("Подвал · видите только вы")
	var bm: Dictionary = _view.call("building_by_id", int(host.get("basement", -1)))
	if bm.is_empty():
		var names: PackedStringArray = []
		for t in options:
			names.append(str(_data.building_def(t).get("name", t)))
		_ui_text("[color=#b98aff]Сюда можно спрятать:[/color] %s. Платится сначала грязными, потом чистыми." % ", ".join(names))
		var specs: Array = []
		var me: Dictionary = _view.call("my_player")
		var can_pay: int = int(me.get("money", 0)) + int(me.get("dirty", 0))
		for t2 in options:
			var cost: int = roundi(float(_data.building_def(t2).get("cost", 0)))
			specs.append({"text": "%s $%d" % [str(_data.building_def(t2).get("short", _data.building_def(t2).get("name", t2))), cost], "cb": func() -> void: _submit("build_basement", {"x": tile.x, "y": tile.y, "basement_id": t2}),
				"color": DIRTY_COLOR, "disabled": can_pay < cost or int(host.get("sealed", 0)) > 0, "tooltip": _build_tooltip(t2)})
		_ui_buttons(specs)
		return
	var bdef: Dictionary = _data.building_def(str(bm["type"]))
	_ui_text("[color=#b98aff][b]%s[/b][/color] — %s" % [str(bdef.get("name", "")), _status_text(bm, bdef)])
	_production_ui(bm, bdef)
	_ui_buttons([
		{"text": "Запустить" if bool(bm.get("paused", false)) else "Остановить", "cb": func() -> void: _submit("toggle_basement", {"x": tile.x, "y": tile.y}), "tooltip": "Остановленный подвал инспектор не найдёт"},
		{"text": "Сжечь", "cb": func() -> void: _submit("burn_basement", {"x": tile.x, "y": tile.y}), "color": HEAT_COLOR, "tooltip": "Уничтожить подвал и всё в нём: полиции будет нечего найти"},
	])


# The core of the UX: every idle building says why, and what to do about it.
func _status_text(b: Dictionary, def: Dictionary) -> String:
	var status: String = str(b.get("status", "ok"))
	var good: String = str(b.get("status_good", ""))
	var issue: String = str(b.get("issue", ""))
	var issue_good: String = str(b.get("issue_good", ""))
	match status:
		"sealed":
			return "[color=#ff8a7a]Опечатано полицией после облавы: %d с[/color]" % int(b.get("sealed", 0))
		"paused":
			return "[color=#bbbbbb]Остановлено вами[/color]"
		"no_input":
			var why: String = "грузовик уже едет"
			if issue_good == good or issue_good == "":
				match issue:
					"no_source":
						why = "никто не производит. Постройте: " + _producers_of(good)
					"short_supply":
						why = "поставщики не успевают — нужно больше производства"
					"no_trucks":
						why = "нет свободных грузовиков — купите ещё"
			if not def.has("recipe"):
				return "[color=#ff8a7a]Нечего продавать: нет «%s»[/color] — %s" % [_good_name(good), why]
			return "[color=#ff8a7a]Нет сырья: %s[/color] — %s" % [_good_name(good), why]
		"output_full":
			var why2: String = "нет ни потребителя, ни склада"
			if issue == "no_trucks":
				why2 = "нет свободных грузовиков"
			elif _data.is_illegal(good):
				why2 = "нужен спикизи или тайник (на легальный склад не повезут)"
			return "[color=#ffb060]Склад забит: %s[/color] — %s" % [_good_name(good), why2]
		"no_workers":
			return "[color=#ff8a7a]Нет рабочих[/color] — рядом некого нанять. Стройте ближе к жилым районам и трущобам"
		"no_customers":
			return "[color=#ffd070]Нет покупателей[/color] — район насыщен «%s». Стройте лавки в других районах" % _good_name(good)
		"not_needed":
			return "[color=#ffd070]Здешним жителям «%s» не нужно[/color] — их уровень ещё не тот. Откройте лавку там, где этого хотят (кликните по домам)" % _good_name(good)
	return "[color=#9be08a]Работает[/color]"


func _producers_of(good: String) -> String:
	var names: PackedStringArray = []
	for type_id in _data.buildings.keys():
		var outputs: Dictionary = (_data.building_def(str(type_id)).get("recipe", {}) as Dictionary).get("outputs", {})
		if outputs.has(good):
			names.append(str(_data.building_def(str(type_id)).get("name", type_id)))
	return ", ".join(names) if not names.is_empty() else "—"


func _sellers_of(good: String) -> String:
	var names: PackedStringArray = []
	for type_id in _data.buildings.keys():
		if (_data.building_def(str(type_id)).get("sells", []) as Array).has(good):
			names.append(str(_data.building_def(str(type_id)).get("name", type_id)))
	return ", ".join(names) if not names.is_empty() else "—"


func _goods_list(goods: Dictionary) -> String:
	if goods.is_empty():
		return "ничего"
	var parts: PackedStringArray = []
	for g in goods.keys():
		parts.append("%d %s" % [roundi(float(goods[g])), _good_name(str(g))])
	return " + ".join(parts)


func _good_name(good: String) -> String:
	return str((_data.goods.get(good, {}) as Dictionary).get("name", good))


static func _fmt_money(v: int) -> String:
	var s: String = str(absi(v))
	var out: String = ""
	while s.length() > 3:
		out = " " + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return ("−" if v < 0 else "") + s + out


# What it makes, what it needs, where it can stand: the whole rule set of a building in one tooltip.
func _build_tooltip(type_id: String) -> String:
	var def: Dictionary = _data.building_def(type_id)
	var lines: PackedStringArray = [str(def.get("name", type_id)), str(def.get("description", ""))]
	var recipe: Dictionary = def.get("recipe", {})
	if not recipe.is_empty():
		var needs: Dictionary = recipe.get("inputs", {})
		lines.append("Производит: " + _goods_plain(recipe.get("outputs", {})) + " за %d с" % roundi(float(recipe["cycle_sec"])))
		lines.append("Нужно: " + (_goods_plain(needs) if not needs.is_empty() else "ничего"))
	if not (def.get("sells", []) as Array).is_empty():
		var names: PackedStringArray = []
		var who: PackedStringArray = []
		for g in def["sells"]:
			names.append(_good_name(str(g)))
			for i in range(_data.tier_count()):
				if _data.tier_basic(i).has(str(g)) or _data.tier_luxury(i).has(str(g)):
					if not who.has(_tier_name(i)):
						who.append(_tier_name(i))
		lines.append("Продаёт жителям района: " + ", ".join(names) + (" (берут: " + ", ".join(who) + ")" if not who.is_empty() else ""))
	if _data.is_basement(type_id):
		var hosts: PackedStringArray = []
		for h in def.get("hosts", []):
			hosts.append(str(_data.building_def(str(h)).get("name", h)))
		lines.append("Прячется под: " + ", ".join(hosts))
	else:
		var where: PackedStringArray = []
		for t in def.get("allowed_district_types", []):
			where.append(str(_data.district_type(str(t)).get("name", t)))
		lines.append("Где строить: " + ", ".join(where))
	if int(def.get("workers", 0)) > 0:
		lines.append("Рабочих: %d" % int(def.get("workers", 0)))
	lines.append("Содержание: $%d/мин" % roundi(float(def.get("upkeep_per_min", 0))))
	return "\n".join(lines)


func _goods_plain(goods: Dictionary) -> String:
	var parts: PackedStringArray = []
	for g in goods.keys():
		parts.append("%d %s" % [roundi(float(goods[g])), _good_name(str(g)).to_lower()])
	return ", ".join(parts)
