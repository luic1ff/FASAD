extends CanvasLayer
# HUD in the look of a 1920s brass-and-walnut dashboard: money, trucks and clock plaques, a banner
# with the district under the camera, a build bar with tabs and cards (icons rendered from the
# game's own models), a compass, the goal card, the info panel with need bars, and the underground
# (Tab: the camera goes down to your tunnels).

const GameDataScript = preload("res://src/sim/game_data.gd")
const IconFactoryScript = preload("res://src/client/ui/icon_factory.gd")

const PHASE_NAMES: Dictionary = {"dawn": "утро", "day": "день", "dusk": "вечер", "night": "ночь"}
const CASE_NAMES: Array[String] = ["", "Слухи", "Проверка", "Обыск"]
const HUD_LAYER: int = 10
const MESSAGE_LIFETIME_SEC: float = 7.0
const MAX_MESSAGES: int = 6
const TEXT_COLOR: Color = Color(0.95, 0.9, 0.8)
const MUTED: Color = Color(0.72, 0.66, 0.56)
const GOLD: Color = Color(0.95, 0.78, 0.45)
const BRASS: Color = Color(0.7, 0.52, 0.28)
const BRASS_DARK: Color = Color(0.38, 0.27, 0.14)
const WALNUT: Color = Color(0.13, 0.09, 0.065, 0.95)
const OXBLOOD: Color = Color(0.45, 0.12, 0.1)
const BAR_GOOD: Color = Color(0.5, 0.78, 0.38)
const BAR_MID: Color = Color(0.92, 0.72, 0.3)
const BAR_BAD: Color = Color(0.92, 0.38, 0.28)
const DIRTY_COLOR: Color = Color(0.8, 0.58, 1.0)
const HEAT_COLOR: Color = Color(1.0, 0.42, 0.28)
const SURFACE_TABS: Array[Dictionary] = [
	{"id": "farm", "title": "СЫРЬЁ"},
	{"id": "factory", "title": "ПРОИЗВОДСТВО"},
	{"id": "shop", "title": "ТОРГОВЛЯ"},
	{"id": "storage", "title": "СКЛАД"},
]
const UNDER_TABS: Array[Dictionary] = [
	{"id": "tunnel", "title": "ТУННЕЛИ"},
	{"id": "brew", "title": "ЦЕХА"},
	{"id": "bar", "title": "БАРЫ"},
]
const HOTKEYS: Array[Key] = [KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9, KEY_0]

@export var city_view_path: NodePath = NodePath("../CityView")

var _view: Node = null
var _net: Node = null
var _data: GameDataScript = null
var _icons: IconFactoryScript = null
var _font_body: Font = null
var _font_title: Font = null

var _menu_panel: PanelContainer = null
var _menu_status: Label = null
var _ip_input: LineEdit = null
var _port_input: LineEdit = null
var _menu_game_box: VBoxContainer = null
var _rematch_btn: Button = null

var _top_bar: HBoxContainer = null
var _money_lbl: Label = null
var _flow_lbl: Label = null
var _dirty_lbl: Label = null
var _trucks_lbl: Label = null
var _truck_btn: Button = null
var _clock_lbl: Label = null
var _clock_badge: Control = null
var _speed_box: HBoxContainer = null
var _speed_buttons: Dictionary = {} # speed int (0 = pause) -> Button
var _under_btn: Button = null
var _heat_btn: Button = null
var _banner: PanelContainer = null
var _banner_title: Label = null
var _banner_chips: HBoxContainer = null
var _compass: Control = null

var _build_bar: PanelContainer = null
var _tab_row: HBoxContainer = null
var _card_row: HBoxContainer = null
var _tab: String = "farm"
var _cards: Dictionary = {} # type_id -> Button
var _hint_lbl: Label = null
var _surface_order: Array[String] = []
var _under_order: Array[String] = [] # "dig" first, then underground rooms

var _info_panel: PanelContainer = null
var _info_scroll: ScrollContainer = null
var _info_col: VBoxContainer = null
var _info_title: Label = null
var _ui_items: Array[Control] = []
var _ui_cursor: int = 0

var _log_box: VBoxContainer = null
var _messages: Array[Dictionary] = [] # {label, ttl}
var _last_event_seq: int = 0


# ---------------------------------------------------------------- brass gauges (drawn, no textures)

class Badge:
	extends Control
	var kind: String = "coin" # coin | clock | icon
	var tex: Texture2D = null
	var hour: float = 8.0
	var font: Font = null

	func _draw() -> void:
		var c: Vector2 = size * 0.5
		var r: float = minf(size.x, size.y) * 0.5 - 1.0
		draw_circle(c, r, Color(0.38, 0.27, 0.14))
		draw_circle(c, r - 2.5, Color(0.78, 0.6, 0.32))
		draw_circle(c, r - 5.0, Color(0.16, 0.11, 0.08))
		match kind:
			"coin":
				draw_circle(c + Vector2(-5, 4), r * 0.42, Color(0.62, 0.48, 0.2))
				draw_circle(c + Vector2(4, -3), r * 0.42, Color(0.95, 0.78, 0.38))
				draw_circle(c + Vector2(4, -3), r * 0.34, Color(0.85, 0.66, 0.28))
				if font != null:
					draw_string(font, c + Vector2(-2, 5), "$", HORIZONTAL_ALIGNMENT_LEFT, -1, 18, Color(0.45, 0.3, 0.1))
			"clock":
				draw_circle(c, r - 7.0, Color(0.93, 0.87, 0.72))
				for i in range(12):
					var a: float = TAU * float(i) / 12.0
					var dir: Vector2 = Vector2(sin(a), -cos(a))
					draw_line(c + dir * (r - 9.0), c + dir * (r - 13.0), Color(0.3, 0.22, 0.12), 2.0)
				var ha: float = TAU * fmod(hour, 12.0) / 12.0
				var ma: float = TAU * fmod(hour, 1.0)
				draw_line(c, c + Vector2(sin(ha), -cos(ha)) * (r * 0.45), Color(0.15, 0.1, 0.05), 3.0)
				draw_line(c, c + Vector2(sin(ma), -cos(ma)) * (r * 0.68), Color(0.15, 0.1, 0.05), 2.0)
				draw_circle(c, 3.0, Color(0.6, 0.15, 0.1))
			_:
				if tex != null:
					var s: float = (r - 5.0) * 1.7
					draw_texture_rect(tex, Rect2(c - Vector2(s, s) * 0.5, Vector2(s, s)), false)


class Compass:
	extends Control
	var yaw: float = 0.0
	var font: Font = null

	func _draw() -> void:
		var c: Vector2 = size * 0.5
		var r: float = minf(size.x, size.y) * 0.5 - 2.0
		draw_circle(c, r, Color(0.38, 0.27, 0.14))
		draw_circle(c, r - 3.0, Color(0.78, 0.6, 0.32))
		draw_circle(c, r - 7.0, Color(0.9, 0.84, 0.68))
		var rot: float = deg_to_rad(-yaw)
		for i in range(8):
			var a: float = rot + TAU * float(i) / 8.0
			var long: bool = i % 2 == 0
			var tip: Vector2 = c + Vector2(sin(a), -cos(a)) * (r - 10.0) * (1.0 if long else 0.6)
			var side: Vector2 = Vector2(cos(a), sin(a)) * (7.0 if long else 4.0)
			var col: Color = Color(0.55, 0.14, 0.1) if i == 0 else (Color(0.3, 0.22, 0.12) if long else Color(0.55, 0.45, 0.3))
			draw_colored_polygon(PackedVector2Array([c + side, tip, c - side]), col)
		draw_circle(c, 4.0, Color(0.78, 0.6, 0.32))
		if font != null:
			var n: Vector2 = c + Vector2(sin(rot), -cos(rot)) * (r - 4.0)
			draw_string(font, n + Vector2(-5, 5), "N", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(0.55, 0.14, 0.1))


# ---------------------------------------------------------------- setup

func _ready() -> void:
	layer = HUD_LAYER
	_data = GameDataScript.new()
	_data.load_all()
	_icons = IconFactoryScript.new()
	add_child(_icons)
	_icons.setup(_data)
	_view = get_node_or_null(city_view_path)
	_net = get_node_or_null("/root/NetService")
	_load_fonts()
	for g in SURFACE_TABS:
		for type_id in _data.buildings.keys():
			if bool(_data.buildings[type_id].get("buildable", true)) and _build_group(str(type_id)) == str(g["id"]):
				_surface_order.append(str(type_id))
	_under_order.append("dig")
	for g2 in UNDER_TABS:
		for type_id2 in _data.basement_types:
			if _build_group(type_id2) == str(g2["id"]):
				_under_order.append(type_id2)
	_build_ui()
	if _net != null:
		_net.connect("connection_status_changed", _on_connection_status)
		_net.connect("command_rejected", func(reason: String) -> void: _push_message("Отказ: " + reason, Color(1.0, 0.45, 0.4)))
		_net.connect("match_restarted", _on_match_restarted)
	if _view != null:
		_view.connect("snapshot_applied", _refresh)
		_view.connect("selection_changed", func(_t: Vector2i) -> void: _refresh_info())
		_view.connect("mode_changed", _on_mode_changed)
		_view.connect("layer_changed", _on_layer_changed)
	_show_menu(true)


func _load_fonts() -> void:
	var body: FontFile = load("res://assets/fonts/Oswald.ttf") as FontFile
	var title: FontFile = load("res://assets/fonts/PlayfairDisplay.ttf") as FontFile
	var ts: TextServer = TextServerManager.get_primary_interface()
	if body != null:
		var fv: FontVariation = FontVariation.new()
		fv.base_font = body
		fv.variation_opentype = {ts.name_to_tag("wght"): 450}
		_font_body = fv
	if title != null:
		var tv: FontVariation = FontVariation.new()
		tv.base_font = title
		tv.variation_opentype = {ts.name_to_tag("wght"): 800}
		_font_title = tv


# Which tab of the build bar a building belongs to: the bar reads like the city, outside in.
func _build_group(type_id: String) -> String:
	var def: Dictionary = _data.building_def(type_id)
	if _data.is_basement(type_id):
		if def.has("sells"):
			return "bar"
		if def.has("recipe"):
			return "brew"
		return "tunnel"
	if def.has("recipe"):
		return "farm" if ((def["recipe"] as Dictionary).get("inputs", {}) as Dictionary).is_empty() else "factory"
	if def.has("sells"):
		return "shop"
	return "storage"


func _style(bg: Color, border: Color, width: int = 2, radius: int = 6, shadow: int = 6) -> StyleBoxFlat:
	var sb: StyleBoxFlat = StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(width)
	sb.set_corner_radius_all(radius)
	sb.shadow_color = Color(0, 0, 0, 0.45)
	sb.shadow_size = shadow
	sb.set_content_margin_all(8)
	return sb


func _make_theme() -> Theme:
	var t: Theme = Theme.new()
	if _font_body != null:
		t.default_font = _font_body
	t.default_font_size = 15
	t.set_color("font_color", "Label", TEXT_COLOR)
	t.set_stylebox("panel", "PanelContainer", _style(WALNUT, BRASS))
	var normal: StyleBoxFlat = _style(Color(0.2, 0.14, 0.09), BRASS_DARK, 2, 5, 2)
	normal.set_content_margin_all(5)
	normal.content_margin_left = 9
	normal.content_margin_right = 9
	var hover: StyleBoxFlat = normal.duplicate()
	hover.bg_color = Color(0.3, 0.21, 0.12)
	hover.border_color = BRASS
	var pressed: StyleBoxFlat = normal.duplicate()
	pressed.bg_color = Color(0.62, 0.45, 0.22)
	pressed.border_color = GOLD
	var disabled: StyleBoxFlat = normal.duplicate()
	disabled.bg_color = Color(0.14, 0.11, 0.09, 0.8)
	disabled.border_color = Color(0.3, 0.25, 0.2)
	t.set_stylebox("normal", "Button", normal)
	t.set_stylebox("hover", "Button", hover)
	t.set_stylebox("pressed", "Button", pressed)
	t.set_stylebox("hover_pressed", "Button", pressed)
	t.set_stylebox("disabled", "Button", disabled)
	t.set_stylebox("focus", "Button", StyleBoxEmpty.new())
	t.set_color("font_color", "Button", GOLD)
	t.set_color("font_hover_color", "Button", Color(1.0, 0.9, 0.65))
	t.set_color("font_pressed_color", "Button", Color(0.15, 0.08, 0.03))
	t.set_color("font_hover_pressed_color", "Button", Color(0.15, 0.08, 0.03))
	t.set_color("font_disabled_color", "Button", Color(0.5, 0.45, 0.38))
	t.set_stylebox("panel", "TooltipPanel", _style(Color(0.1, 0.07, 0.05, 0.97), BRASS, 1, 4, 4))
	t.set_color("font_color", "TooltipLabel", TEXT_COLOR)
	t.set_stylebox("normal", "LineEdit", _style(Color(0.08, 0.06, 0.04), BRASS_DARK, 1, 4, 0))
	t.set_color("font_color", "LineEdit", TEXT_COLOR)
	return t


func _panel(alpha: float = 0.95) -> PanelContainer:
	var p: PanelContainer = PanelContainer.new()
	p.add_theme_stylebox_override("panel", _style(Color(WALNUT.r, WALNUT.g, WALNUT.b, alpha), BRASS))
	return p


func _label(text: String, size: int = 15, color: Color = TEXT_COLOR) -> Label:
	var l: Label = Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l


func _title(text: String, size: int = 20, color: Color = GOLD) -> Label:
	var l: Label = _label(text, size, color)
	if _font_title != null:
		l.add_theme_font_override("font", _font_title)
	return l


func _button(text: String, size: int = 14) -> Button:
	var b: Button = Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", size)
	return b


func _badge(kind: String, size: float = 54.0) -> Badge:
	var b: Badge = Badge.new()
	b.kind = kind
	b.font = _font_title
	b.custom_minimum_size = Vector2(size, size)
	b.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return b


# A brass plaque: medallion on the left, text column on the right. Returns [panel, column].
func _plaque(badge: Control) -> Array:
	var p: PanelContainer = _panel()
	var sb: StyleBoxFlat = (p.get_theme_stylebox("panel") as StyleBoxFlat).duplicate()
	sb.content_margin_left = 6
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	sb.content_margin_right = 12
	sb.set_corner_radius_all(10)
	p.add_theme_stylebox_override("panel", sb)
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	p.add_child(row)
	row.add_child(badge)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 1)
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_child(col)
	return [p, col]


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


func _good_color(good: String) -> Color:
	var c: Array = (_data.goods.get(good, {}) as Dictionary).get("color", [0.8, 0.8, 0.8])
	return Color(float(c[0]), float(c[1]), float(c[2]))


func _build_ui() -> void:
	var root: Control = Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.theme = _make_theme()
	add_child(root)
	_build_top_bar(root)
	_build_banner(root)
	_build_build_bar(root)
	_build_info_panel(root)
	_build_goals(root)
	_build_compass(root)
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
			t.custom_minimum_size = Vector2(330, 0)
			t.add_theme_font_size_override("normal_font_size", 15)
			t.add_theme_font_size_override("bold_font_size", 15)
			t.add_theme_color_override("default_color", TEXT_COLOR)
			if _font_body != null:
				t.add_theme_font_override("normal_font", _font_body)
				t.add_theme_font_override("bold_font", _font_body)
			return t
		"header":
			var box: VBoxContainer = VBoxContainer.new()
			box.add_theme_constant_override("separation", 1)
			var h: Label = _title("", 14, GOLD)
			box.add_child(h)
			var line: ColorRect = ColorRect.new()
			line.color = BRASS_DARK
			line.custom_minimum_size = Vector2(0, 1)
			box.add_child(line)
			box.set_meta("label", h)
			return box
		"bar":
			var row: HBoxContainer = HBoxContainer.new()
			row.add_theme_constant_override("separation", 6)
			row.mouse_filter = Control.MOUSE_FILTER_PASS
			var name_lbl: Label = _label("", 14)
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
			bg.bg_color = Color(0.07, 0.05, 0.035)
			bg.border_color = BRASS_DARK
			bg.set_border_width_all(1)
			bg.set_corner_radius_all(3)
			var fill: StyleBoxFlat = StyleBoxFlat.new()
			fill.bg_color = BAR_GOOD
			fill.set_corner_radius_all(3)
			pb.add_theme_stylebox_override("background", bg)
			pb.add_theme_stylebox_override("fill", fill)
			row.add_child(pb)
			var val: Label = _label("", 13, Color(0.88, 0.84, 0.74))
			val.custom_minimum_size = Vector2(82, 0)
			val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			val.mouse_filter = Control.MOUSE_FILTER_PASS
			row.add_child(val)
			row.set_meta("name", name_lbl)
			row.set_meta("bar", pb)
			row.set_meta("value", val)
			row.set_meta("fill", fill)
			return row
		_: # "buttons"
			var flow: HFlowContainer = HFlowContainer.new()
			flow.add_theme_constant_override("h_separation", 4)
			flow.add_theme_constant_override("v_separation", 4)
			return flow


func _ui_text(bbcode: String) -> void:
	var t: RichTextLabel = _ui_slot("text") as RichTextLabel
	if t.text != bbcode:
		t.text = bbcode


func _ui_header(text: String) -> void:
	((_ui_slot("header")).get_meta("label") as Label).text = text.to_upper()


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
		var nb: Button = _button("", 14)
		nb.pressed.connect(func() -> void:
			var cb: Variant = nb.get_meta("cb", null)
			if cb is Callable:
				(cb as Callable).call())
		box.add_child(nb)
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
		if bool(s.get("pressed", false)):
			b2.add_theme_stylebox_override("normal", b2.get_theme_stylebox("pressed"))
			b2.add_theme_color_override("font_color", Color(0.15, 0.08, 0.03))
			b2.modulate = Color(1, 1, 1)
		else:
			b2.remove_theme_stylebox_override("normal")
			b2.remove_theme_color_override("font_color")
			b2.modulate = s.get("color", Color(1, 1, 1))


# ---------------------------------------------------------------- goals (the game teaches itself)

var _goals: Array = []
var _goal_index: int = 0
var _goal_panel: PanelContainer = null
var _goal_title: Label = null
var _goal_text: Label = null
var _goal_check: Label = null
var _goal_progress: ProgressBar = null
var _goal_show_btn: Button = null


func _build_goals(root: Control) -> void:
	var f: FileAccess = FileAccess.open("res://data/tutorial.json", FileAccess.READ)
	if f != null:
		var parsed: Variant = JSON.parse_string(f.get_as_text())
		if typeof(parsed) == TYPE_DICTIONARY:
			_goals = (parsed as Dictionary).get("goals", [])
	_goal_panel = _panel()
	_goal_panel.position = Vector2(12, 92)
	_goal_panel.custom_minimum_size = Vector2(300, 0)
	root.add_child(_goal_panel)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 7)
	_goal_panel.add_child(col)
	var ribbon: PanelContainer = PanelContainer.new()
	var rs: StyleBoxFlat = _style(OXBLOOD, GOLD, 1, 3, 0)
	rs.content_margin_top = 3
	rs.content_margin_bottom = 3
	ribbon.add_theme_stylebox_override("panel", rs)
	col.add_child(ribbon)
	_goal_title = _title("", 14, Color(1.0, 0.9, 0.7))
	_goal_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_goal_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_goal_title.custom_minimum_size = Vector2(270, 0)
	ribbon.add_child(_goal_title)
	_goal_text = _label("", 14)
	_goal_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_goal_text.custom_minimum_size = Vector2(284, 0)
	col.add_child(_goal_text)
	_goal_check = _label("", 14, GOLD)
	col.add_child(_goal_check)
	_goal_progress = ProgressBar.new()
	_goal_progress.custom_minimum_size = Vector2(0, 8)
	_goal_progress.show_percentage = false
	var bg: StyleBoxFlat = StyleBoxFlat.new()
	bg.bg_color = Color(0.07, 0.05, 0.035)
	bg.set_corner_radius_all(3)
	var fill: StyleBoxFlat = StyleBoxFlat.new()
	fill.bg_color = GOLD
	fill.set_corner_radius_all(3)
	_goal_progress.add_theme_stylebox_override("background", bg)
	_goal_progress.add_theme_stylebox_override("fill", fill)
	col.add_child(_goal_progress)
	_goal_show_btn = _button("ПОКАЗАТЬ ГДЕ", 15)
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
		"dug":
			current = float((me.get("dug", []) as Array).size())
		"dirty":
			current = float(me.get("dirty", 0))
		"laundered_min":
			current = float(me.get("laundered_min", 0))
		"unlocked":
			current = float(me.get("unlocked_tier", 1))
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
	_goal_title.text = "ЗАДАЧА %d/%d · %s" % [_goal_index + 1, _goals.size(), str(goal.get("title", "")).to_upper()]
	_goal_text.text = str(goal.get("text", ""))
	var check: String = str(goal.get("check", ""))
	_goal_check.visible = check != ""
	_goal_check.text = "☐ %s: %d/%d" % [check, roundi(minf(float(prog[0]), float(prog[1]))), roundi(float(prog[1]))]
	_goal_progress.max_value = maxf(1.0, float(prog[1]))
	_goal_progress.value = clampf(float(prog[0]), 0.0, float(prog[1]))
	_goal_show_btn.visible = goal.has("focus") or goal.has("select") or goal.has("open") or goal.has("under")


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
	# "under": go down to the tunnels and pick the tool (dig, or a room type).
	if goal.has("under"):
		_view.call("set_underground", true)
		if goal.has("near"):
			_focus_own(goal["near"])
		var tool: String = str(goal["under"])
		_view.call("set_mode", "dig" if tool == "dig" else "build", "" if tool == "dig" else tool)
		return
	_view.call("set_underground", false)
	if goal.has("open") and _focus_own(goal["open"]):
		return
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


# Focus the camera on one of your street buildings of these types; true if found.
func _focus_own(types: Array) -> bool:
	var pid: int = int(_view.get("local_player_id"))
	for t_var in types:
		for b_var in (_view.get("snapshot") as Dictionary).get("buildings", []):
			var b: Dictionary = b_var
			if int(b["owner"]) == pid and str(b["type"]) == str(t_var) and not b.has("layer"):
				var tile: Vector2i = Vector2i(int(b["x"]), int(b["y"]))
				_view.call("focus_tile", tile)
				if not bool(_view.get("underground")):
					_view.call("set_mode", "select", "")
					_view.call("select_tile", tile)
				return true
	return false


# ---------------------------------------------------------------- top bar, banner, compass

func _build_top_bar(root: Control) -> void:
	_top_bar = HBoxContainer.new()
	_top_bar.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_top_bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_top_bar.position.y = 8
	_top_bar.add_theme_constant_override("separation", 10)
	root.add_child(_top_bar)
	# Money
	var money: Array = _plaque(_badge("coin"))
	_top_bar.add_child(money[0])
	_money_lbl = _title("$ —", 24, Color(0.97, 0.9, 0.7))
	_money_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	_money_lbl.tooltip_text = "Чистые деньги: на них строят, покупают грузовики и платят зарплаты."
	(money[1] as VBoxContainer).add_child(_money_lbl)
	_flow_lbl = _label("", 13, MUTED)
	_flow_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	(money[1] as VBoxContainer).add_child(_flow_lbl)
	_dirty_lbl = _label("", 13, DIRTY_COLOR)
	_dirty_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	(money[1] as VBoxContainer).add_child(_dirty_lbl)
	# Trucks
	var truck_badge: Badge = _badge("icon")
	truck_badge.tex = _icons.icon("truck")
	var trucks: Array = _plaque(truck_badge)
	_top_bar.add_child(trucks[0])
	_trucks_lbl = _label("Грузовики —", 17, TEXT_COLOR)
	_trucks_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	(trucks[1] as VBoxContainer).add_child(_trucks_lbl)
	_truck_btn = _button("+ Грузовик", 13)
	_truck_btn.pressed.connect(func() -> void: _submit("buy_truck", {}))
	(trucks[1] as VBoxContainer).add_child(_truck_btn)
	# Clock
	_clock_badge = _badge("clock")
	var clock: Array = _plaque(_clock_badge)
	_top_bar.add_child(clock[0])
	_clock_lbl = _label("День 1 · 08:00", 17, TEXT_COLOR)
	_clock_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
	(clock[1] as VBoxContainer).add_child(_clock_lbl)
	_speed_box = HBoxContainer.new()
	_speed_box.add_theme_constant_override("separation", 3)
	(clock[1] as VBoxContainer).add_child(_speed_box)
	# Layer and menu
	var right: VBoxContainer = VBoxContainer.new()
	right.add_theme_constant_override("separation", 4)
	_top_bar.add_child(right)
	_under_btn = _button("⇩ ПОДПОЛЬЕ", 15)
	_under_btn.tooltip_text = "Tab: спуститься под землю — туннели, цеха и бары. Видите только вы."
	_under_btn.pressed.connect(func() -> void: _view.call("set_underground", not bool(_view.get("underground"))))
	right.add_child(_under_btn)
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	right.add_child(row)
	_heat_btn = _button("ЖАР", 13)
	_heat_btn.toggle_mode = true
	_heat_btn.tooltip_text = "H: красным — где полиция о вас знает. Видите только вы."
	_heat_btn.toggled.connect(func(on: bool) -> void: _view.call("set_underworld", on))
	row.add_child(_heat_btn)
	var menu_btn: Button = _button("⚙ МЕНЮ", 13)
	menu_btn.pressed.connect(func() -> void: _show_menu(not _menu_panel.visible))
	row.add_child(menu_btn)


func _rebuild_speed_buttons(speeds: Array) -> void:
	if _speed_buttons.size() == speeds.size() + 1:
		return
	for c in _speed_box.get_children():
		c.queue_free()
	_speed_buttons.clear()
	var pause_btn: Button = _button("❚❚", 13)
	pause_btn.tooltip_text = "Пауза (Пробел)"
	pause_btn.pressed.connect(func() -> void: _net.call("request_toggle_pause"))
	_speed_box.add_child(pause_btn)
	_speed_buttons[0] = pause_btn
	for s_var in speeds:
		var s: int = int(s_var)
		var b: Button = _button("%dx" % s, 13)
		b.pressed.connect(func() -> void: _net.call("request_set_speed", s))
		_speed_box.add_child(b)
		_speed_buttons[s] = b


# Banner with the district under the camera and how well its needs are met.
func _build_banner(root: Control) -> void:
	_banner = PanelContainer.new()
	var sb: StyleBoxFlat = _style(Color(0.1, 0.07, 0.05, 0.88), BRASS, 2, 14, 4)
	sb.content_margin_left = 16
	sb.content_margin_right = 16
	sb.content_margin_top = 2
	sb.content_margin_bottom = 4
	_banner.add_theme_stylebox_override("panel", sb)
	_banner.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_banner.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_banner.position.y = 98
	_banner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_banner)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 0)
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	_banner.add_child(col)
	_banner_title = _title("", 20, GOLD)
	_banner_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_banner_title)
	_banner_chips = HBoxContainer.new()
	_banner_chips.add_theme_constant_override("separation", 12)
	_banner_chips.alignment = BoxContainer.ALIGNMENT_CENTER
	col.add_child(_banner_chips)
	_banner.visible = false


func _refresh_banner() -> void:
	var rig: Node3D = get_node_or_null("../CameraRig") as Node3D
	var map: Object = _view.get("map")
	if rig == null or map == null or not _in_game() or _menu_panel.visible:
		_banner.visible = false
		return
	var tile: Vector2i = _view.call("world_to_tile", rig.global_position)
	var di: int = int(map.call("district_at", tile)) if map.call("in_bounds", tile) else -1
	_banner.visible = di >= 0
	if di < 0:
		return
	var d: Dictionary = _view.call("district_info", di)
	var under: bool = bool(_view.get("underground"))
	_banner_title.text = ("ПОД ЗЕМЛЁЙ · " if under else "") + str((map.get("district_names") as Array)[di]).to_upper() + "  ·  " + _tier_name(int(d.get("tier", 0))).to_upper()
	var chips: Array = []
	if under:
		chips.append(["жар", float(d.get("my_heat", 0.0)) / 100.0, HEAT_COLOR, "%d" % roundi(float(d.get("my_heat", 0.0)))])
	else:
		var sat: Dictionary = d.get("satisfaction", {})
		for g in d.get("basic", []):
			chips.append([_good_name(str(g)).to_lower(), float(sat.get(g, 0.0)), _good_color(str(g)), "%d%%" % roundi(float(sat.get(g, 0.0)) * 100.0)])
		for g2 in d.get("luxury", []):
			chips.append([_good_name(str(g2)).to_lower() + " ✦", float(sat.get(g2, 0.0)), _good_color(str(g2)), "%d%%" % roundi(float(sat.get(g2, 0.0)) * 100.0)])
	while _banner_chips.get_child_count() < chips.size():
		_banner_chips.add_child(_label("", 14, TEXT_COLOR))
	for i in range(_banner_chips.get_child_count()):
		var lbl: Label = _banner_chips.get_child(i) as Label
		lbl.visible = i < chips.size()
		if lbl.visible:
			var ch: Array = chips[i]
			lbl.text = "● %s %s" % [str(ch[0]), str(ch[3])]
			lbl.add_theme_color_override("font_color", (ch[2] as Color).lerp(TEXT_COLOR, 0.35) if float(ch[1]) >= 0.4 else BAR_BAD)


func _build_compass(root: Control) -> void:
	var holder: Control = Control.new()
	holder.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	holder.offset_left = -150
	holder.offset_top = -136
	holder.offset_right = -20
	holder.offset_bottom = -16
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(holder)
	var c: Compass = Compass.new()
	c.font = _font_title
	c.position = Vector2(0, 4)
	c.size = Vector2(104, 104)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(c)
	_compass = c
	var plus: Button = _button("+", 16)
	plus.position = Vector2(100, 0)
	plus.size = Vector2(30, 30)
	plus.tooltip_text = "Приблизить (колесо мыши)"
	plus.pressed.connect(func() -> void: _zoom(1.0 / 1.35))
	holder.add_child(plus)
	var minus: Button = _button("−", 16)
	minus.position = Vector2(100, 82)
	minus.size = Vector2(30, 30)
	minus.tooltip_text = "Отдалить"
	minus.pressed.connect(func() -> void: _zoom(1.35))
	holder.add_child(minus)


func _zoom(k: float) -> void:
	var rig: Node = get_node_or_null("../CameraRig")
	if rig != null:
		rig.set("_target_zoom", clampf(float(rig.get("_target_zoom")) * k, float(rig.get("min_zoom")), float(rig.get("max_zoom"))))


# ---------------------------------------------------------------- build bar: tabs and cards

func _build_build_bar(root: Control) -> void:
	_build_bar = _panel()
	_build_bar.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_build_bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_build_bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_build_bar.offset_top = -10
	_build_bar.offset_bottom = -10
	root.add_child(_build_bar)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	_build_bar.add_child(col)
	_hint_lbl = _label("", 13, MUTED)
	_hint_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_hint_lbl)
	_tab_row = HBoxContainer.new()
	_tab_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_tab_row.add_theme_constant_override("separation", 4)
	col.add_child(_tab_row)
	_card_row = HBoxContainer.new()
	_card_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_card_row.add_theme_constant_override("separation", 6)
	col.add_child(_card_row)
	_rebuild_build_bar()


func _is_under() -> bool:
	return _view != null and bool(_view.get("underground"))


func _current_tabs() -> Array[Dictionary]:
	return UNDER_TABS if _is_under() else SURFACE_TABS


func _current_order() -> Array[String]:
	return _under_order if _is_under() else _surface_order


func _tab_of(key: String) -> String:
	return "tunnel" if key == "dig" else _build_group(key)


func _rebuild_build_bar() -> void:
	for c in _tab_row.get_children():
		c.queue_free()
	for c2 in _card_row.get_children():
		c2.queue_free()
	_cards.clear()
	var tabs: Array[Dictionary] = _current_tabs()
	var valid: bool = false
	for t in tabs:
		valid = valid or str(t["id"]) == _tab
	if not valid:
		_tab = str(tabs[0]["id"])
	for t2 in tabs:
		var id: String = str(t2["id"])
		var tb: Button = _button(str(t2["title"]), 14)
		tb.toggle_mode = true
		tb.button_pressed = id == _tab
		tb.custom_minimum_size = Vector2(130, 0)
		tb.pressed.connect(func() -> void:
			_tab = id
			_rebuild_build_bar())
		_tab_row.add_child(tb)
	var order: Array[String] = _current_order()
	for i in range(order.size()):
		var key: String = order[i]
		if _tab_of(key) == _tab:
			_card_row.add_child(_make_card(key, i))
	var under: bool = _is_under()
	var demolish: Button = _make_card_frame("X", "Сжечь" if under else "Снести", "", null)
	demolish.tooltip_text = "Сжечь подпольное помещение со всем товаром" if under else "Снести своё здание (вернётся часть цены)"
	demolish.add_theme_stylebox_override("normal", _style(Color(0.32, 0.09, 0.07), Color(0.7, 0.3, 0.2), 2, 6, 2))
	demolish.toggle_mode = true
	demolish.pressed.connect(func() -> void: _view.call("set_mode", "select" if _view.get("mode") == "demolish" else "demolish", ""))
	(demolish.get_meta("icon") as TextureRect).visible = false
	(demolish.get_meta("name_lbl") as Label).add_theme_font_size_override("font_size", 16)
	_card_row.add_child(demolish)
	_cards["_demolish"] = demolish
	_refresh_cards()


func _make_card_frame(hotkey: String, name: String, price: String, tex: Texture2D) -> Button:
	var b: Button = Button.new()
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(98, 120)
	var col: VBoxContainer = VBoxContainer.new()
	col.set_anchors_preset(Control.PRESET_FULL_RECT)
	col.add_theme_constant_override("separation", 0)
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(col)
	var icon: TextureRect = TextureRect.new()
	icon.texture = tex
	icon.custom_minimum_size = Vector2(70, 64)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(icon)
	var n: Label = _label(name, 13, TEXT_COLOR)
	n.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	n.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	n.custom_minimum_size = Vector2(92, 0)
	n.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(n)
	var p: Label = _label(price, 13, GOLD)
	p.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(p)
	var hk: Label = _label(hotkey, 12, GOLD)
	hk.position = Vector2(7, 3)
	hk.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(hk)
	b.set_meta("name_lbl", n)
	b.set_meta("price_lbl", p)
	b.set_meta("icon", icon)
	return b


func _make_card(key: String, index: int) -> Button:
	var hotkey: String = (str(index + 1) if index < 9 else "0") if index < 10 else ""
	var name: String
	var price: String
	if key == "dig":
		name = "Рыть"
		price = "$%d/кл." % _data.bal_i("dig_cost_per_tile")
	else:
		var def: Dictionary = _data.building_def(key)
		name = str(def.get("short", def.get("name", key)))
		price = "$%d" % roundi(float(def.get("cost", 0)))
	var b: Button = _make_card_frame(hotkey, name, price, _icons.icon(key))
	b.toggle_mode = true
	b.tooltip_text = _dig_tooltip() if key == "dig" else _build_tooltip(key)
	b.pressed.connect(func() -> void: _toggle_tool(key))
	_cards[key] = b
	return b


func _dig_tooltip() -> String:
	return "Рыть туннели\nЗажмите ЛКМ и протяните: прямоугольник до %d клеток.\nНачинать можно под своим зданием (оно станет люком), дальше — от своих туннелей, хоть под улицами и чужими домами.\nВнутри одной сети товар носят руками, без грузовиков, и полиция этого не видит.\nПлатится сначала грязными." % _data.bal_i("dig_max_per_command")


func _refresh_cards() -> void:
	if _view == null:
		return
	var me: Dictionary = _view.call("my_player")
	var unlocked: int = int(me.get("unlocked_tier", 1))
	var mode: String = str(_view.get("mode"))
	var btype: String = str(_view.get("build_type"))
	for key_var in _cards.keys():
		var key: String = str(key_var)
		var b: Button = _cards[key]
		if key == "_demolish":
			b.set_pressed_no_signal(mode == "demolish")
			continue
		b.set_pressed_no_signal((mode == "dig" and key == "dig") or (mode == "build" and key == btype))
		if key == "dig":
			continue
		var need: int = _data.unlock_tier(key)
		var locked: bool = need > unlocked
		b.modulate = Color(0.55, 0.5, 0.45) if locked else Color(1, 1, 1)
		var p: Label = b.get_meta("price_lbl")
		if locked:
			p.text = "🔒 " + _tier_name(need - 1)
			p.add_theme_color_override("font_color", BAR_BAD)
		else:
			p.text = "$%d" % roundi(float(_data.building_def(key).get("cost", 0)))
			p.add_theme_color_override("font_color", DIRTY_COLOR if _data.is_basement(key) else GOLD)


func _toggle_tool(key: String) -> void:
	if not _cards.has(key):
		_tab = _tab_of(key)
		_rebuild_build_bar()
	if key == "dig":
		_view.call("set_mode", "select" if _view.get("mode") == "dig" else "dig", "")
	elif _view.get("mode") == "build" and _view.get("build_type") == key:
		_view.call("set_mode", "select", "")
	else:
		_view.call("set_mode", "build", key)


func _build_info_panel(root: Control) -> void:
	_info_panel = _panel()
	_info_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_info_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_info_panel.offset_left = -380
	_info_panel.offset_right = -12
	_info_panel.offset_top = 92
	root.add_child(_info_panel)
	var outer: VBoxContainer = VBoxContainer.new()
	outer.add_theme_constant_override("separation", 6)
	_info_panel.add_child(outer)
	_info_title = _title("", 22, GOLD)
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
	var room: float = get_viewport().get_visible_rect().size.y - 92.0 - 230.0
	_info_scroll.custom_minimum_size = Vector2(340, minf(want, maxf(160.0, room)))


func _build_log(root: Control) -> void:
	_log_box = VBoxContainer.new()
	_log_box.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_log_box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_log_box.offset_left = 14
	_log_box.offset_top = -200
	_log_box.offset_bottom = -200
	_log_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_log_box)


func _build_menu(root: Control) -> void:
	var center: CenterContainer = CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(center)
	_menu_panel = _panel(0.97)
	center.add_child(_menu_panel)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	col.custom_minimum_size = Vector2(380, 0)
	_menu_panel.add_child(col)
	var title: Label = _title("ФАСАД", 58, GOLD)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(title)
	var sub: Label = _label("ГОРОД · СУХОЙ ЗАКОН · 1924", 15, MUTED)
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(sub)

	_menu_game_box = VBoxContainer.new()
	_menu_game_box.add_theme_constant_override("separation", 8)
	col.add_child(_menu_game_box)
	var resume: Button = _button("Продолжить", 17)
	resume.pressed.connect(func() -> void: _show_menu(false))
	_menu_game_box.add_child(resume)
	_rematch_btn = _button("Новая партия", 17)
	_rematch_btn.pressed.connect(func() -> void: _net.call("request_rematch"))
	_menu_game_box.add_child(_rematch_btn)
	var leave: Button = _button("Выйти в главное меню", 17)
	leave.pressed.connect(func() -> void: _net.call("disconnect_peer"))
	_menu_game_box.add_child(leave)

	var solo: Button = _button("Одиночная игра", 19)
	solo.pressed.connect(func() -> void: _net.call("start_solo"))
	col.add_child(solo)
	col.add_child(HSeparator.new())
	var net_row: HBoxContainer = HBoxContainer.new()
	col.add_child(net_row)
	_ip_input = LineEdit.new()
	_ip_input.text = "127.0.0.1"
	_ip_input.custom_minimum_size = Vector2(180, 0)
	net_row.add_child(_ip_input)
	_port_input = LineEdit.new()
	_port_input.text = "7777"
	_port_input.custom_minimum_size = Vector2(80, 0)
	net_row.add_child(_port_input)
	var host: Button = _button("Создать сервер", 16)
	host.pressed.connect(func() -> void: _net.call("start_server", _port(), false))
	col.add_child(host)
	var join: Button = _button("Подключиться", 16)
	join.pressed.connect(func() -> void: _net.call("join_server", _ip_input.text.strip_edges(), _port()))
	col.add_child(join)
	_menu_status = _label("", 13, MUTED)
	_menu_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_menu_status)
	var help: Label = _label("WASD / ПКМ — камера, колесо — зум, зажатое колесо — поворот\n1–0 — стройка, R — повернуть, X — снос, Esc — отмена\nTab — под землю и обратно, H — жар, Пробел — пауза", 13, MUTED)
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
	_compass.get_parent().visible = in_game
	if not in_game:
		_info_panel.visible = false
		_banner.visible = false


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
	_push_message("Новая партия", GOLD)


func _on_mode_changed(_mode: String, _type_id: String) -> void:
	_refresh_cards()
	_refresh_hint()


func _on_layer_changed(under: bool) -> void:
	_tab = "tunnel" if under else "farm"
	_under_btn.text = "⇧ НАВЕРХ" if under else "⇩ ПОДПОЛЬЕ"
	_heat_btn.visible = not under
	_rebuild_build_bar()
	_refresh_hint()
	_refresh_info()


func _submit(action: String, payload: Dictionary) -> void:
	if _net != null:
		_net.call("submit_intent", action, payload)


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not _in_game():
		return
	var key: InputEventKey = event
	if not key.pressed or key.echo or get_viewport().gui_get_focus_owner() is LineEdit:
		return
	var hot: int = HOTKEYS.find(key.keycode)
	var order: Array[String] = _current_order()
	if hot >= 0 and hot < order.size():
		_toggle_tool(order[hot])
		get_viewport().set_input_as_handled()
	elif key.keycode == KEY_X:
		_view.call("set_mode", "select" if _view.get("mode") == "demolish" else "demolish", "")
	elif key.keycode == KEY_TAB:
		_view.call("set_underground", not _is_under())
		get_viewport().set_input_as_handled()
	elif key.keycode == KEY_H and not _is_under():
		_heat_btn.button_pressed = not _heat_btn.button_pressed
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
	if _view != null and (_view.get("mode") == "build" or _view.get("mode") == "dig"):
		_refresh_hint()
	if _info_panel != null and _info_panel.visible:
		_fit_info_panel()
	var rig: Node = get_node_or_null("../CameraRig")
	if rig != null and _compass != null:
		(_compass as Compass).yaw = float(rig.get("_yaw"))
		_compass.queue_redraw()
	if _banner != null and _view != null:
		_refresh_banner()


func _push_message(text: String, color: Color = TEXT_COLOR) -> void:
	var lbl: Label = _label(text, 15, color)
	lbl.add_theme_constant_override("outline_size", 5)
	lbl.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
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
	_money_lbl.add_theme_color_override("font_color", Color(0.97, 0.9, 0.7) if money >= 0 else Color(1.0, 0.45, 0.38))
	var dirty: int = int(me.get("dirty", 0))
	_dirty_lbl.visible = dirty > 0 or int(me.get("dirty_min", 0)) > 0
	_dirty_lbl.text = "грязные $ %s" % _fmt_money(dirty)
	_dirty_lbl.tooltip_text = "Грязные деньги из подполья: +%d за минуту, отмыто %d.\nИми платят за туннели, цеха и взятки. На стройку наверху — только отмытые: включите «Отмывание» в лавке." % [int(me.get("dirty_min", 0)), int(me.get("laundered_min", 0))]
	var income: int = int(me.get("income_min", 0))
	var upkeep: int = int(me.get("upkeep_min", 0))
	var wages: int = int(me.get("wages_min", 0))
	var washed: int = int(me.get("laundered_min", 0))
	var net: int = income + washed - upkeep - wages
	_flow_lbl.text = "+$%d  −$%d  = %s$%d/мин" % [income + washed, upkeep + wages, "+" if net >= 0 else "−", absi(net)]
	_flow_lbl.add_theme_color_override("font_color", BAR_GOOD.lerp(TEXT_COLOR, 0.3) if net >= 0 else BAR_BAD)
	_flow_lbl.tooltip_text = "За последнюю минуту:\nпродажи +%d\nотмыто +%d\nсодержание зданий и грузовиков −%d\nзарплаты рабочим −%d" % [income, washed, upkeep, wages]
	_trucks_lbl.text = "Грузовики: %d/%d" % [int(me.get("trucks_idle", 0)), int(me.get("trucks_total", 0))]
	_trucks_lbl.tooltip_text = "Свободно %d из %d грузовиков" % [int(me.get("trucks_idle", 0)), int(me.get("trucks_total", 0))]
	_truck_btn.text = "+ Грузовик $%d" % _data.bal_i("truck_cost")
	var cases: Array = me.get("cases", [])
	var worst: int = 0
	for c in cases:
		worst = maxi(worst, int((c as Dictionary).get("stage", 0)))
	_heat_btn.text = "ЖАР" if worst == 0 else "ЖАР · %s" % CASE_NAMES[mini(worst, CASE_NAMES.size() - 1)].to_upper()
	_heat_btn.add_theme_color_override("font_color", GOLD if worst == 0 else (BAR_MID if worst == 1 else BAR_BAD))

	var tick_rate: int = maxi(1, int(snap.get("tick_rate", 10)))
	var secs: int = floori(float(int(snap.get("tick", 0))) / float(tick_rate))
	var hour: float = float(snap.get("hour", 0.0))
	(_clock_badge as Badge).hour = hour
	_clock_badge.queue_redraw()
	_clock_lbl.text = "День %d · %02d:%02d %s" % [int(snap.get("day", 1)), floori(hour), floori(fmod(hour, 1.0) * 60.0), PHASE_NAMES.get(str(snap.get("phase", "day")), "")]
	_clock_lbl.tooltip_text = "Время в городе. Утром и днём лучше берут консервы, вечером — газировку и сигары, ночью пьют, а полиция видит меньше. Партия идёт %s" % ("%02d:%02d" % [floori(float(secs) / 60.0), secs % 60])
	_rebuild_speed_buttons(snap.get("sim_speeds", []))
	var time_control: bool = bool(snap.get("time_control", false))
	var paused: bool = bool(snap.get("is_paused", false))
	var speed: int = int(snap.get("sim_speed", 1))
	for s in _speed_buttons.keys():
		var b: Button = _speed_buttons[s]
		b.disabled = not time_control
		var on: bool = (paused and s == 0) or (not paused and s == speed)
		if on:
			b.add_theme_stylebox_override("normal", b.get_theme_stylebox("pressed"))
			b.add_theme_color_override("font_color", Color(0.15, 0.08, 0.03))
		else:
			b.remove_theme_stylebox_override("normal")
			b.remove_theme_color_override("font_color")
	var votes: int = int(snap.get("rematch_votes", 0))
	_rematch_btn.text = "Новая партия" if votes == 0 else "Новая партия (%d/%d)" % [votes, int(snap.get("humans", 1))]

	for e_var in me.get("events", []):
		var e: Dictionary = e_var
		if int(e.get("seq", 0)) > _last_event_seq:
			_last_event_seq = int(e["seq"])
			_push_message(_event_text(e), _event_color(str(e.get("kind", ""))))
	_refresh_cards()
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
		"tier_up", "district_won", "unlocked":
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
			return "%s: инспектор идёт с проверкой в «%s» — %d с. Остановите цеха рядом (%d кл.) или дайте взятку" % [dname, bname, int(params.get("sec", 0)), _data.bal_i("check_radius")]
		"case_check_clean":
			return "%s: проверка ничего не нашла" % dname
		"case_search":
			return "%s: ордер на обыск «%s» — %d с! Всё подпольное в %d кл. найдут. Сожгите или купите судью" % [dname, bname, int(params.get("sec", 0)), _data.bal_i("search_radius")]
		"case_search_clean":
			return "%s: обыск ничего не нашёл" % dname
		"raid":
			return "ОБЛАВА у «%s» (%s): потеряно помещений %d, туннели обвалены, изъято $%d грязных, штраф $%d, здание опечатано на %d с" % [bname, dname, int(params.get("rooms", 0)), int(params.get("seized", 0)), int(params.get("fine", 0)), int(params.get("sec", 0))]
		"raid_news":
			return "Газеты: облава федералов в районе %s" % dname
		"bribed":
			return "%s: взятка $%d сработала, дело притормозили" % [dname, int(params.get("cost", 0))]
	return str(e.get("kind", ""))


func _refresh_hint() -> void:
	var mode: String = str(_view.get("mode"))
	var under: bool = _is_under()
	var tile: Vector2i = _view.get("hovered_tile")
	var in_map: bool = (_view.get("map")).in_bounds(tile)
	var reason: String = str(_view.get("hover_block_reason"))
	match mode:
		"dig":
			_hint_lbl.text = "Рыть: зажмите ЛКМ и протяните прямоугольник · $%d · ПКМ/Esc — отмена" % int(_view.get("dig_preview_cost"))
			if reason != "":
				_hint_lbl.text = "Рыть: " + reason
		"build":
			var type_id: String = str(_view.get("build_type"))
			var name: String = str(_data.building_def(type_id).get("name", type_id))
			if under:
				_hint_lbl.text = "%s: ставится на вырытые клетки. ЛКМ — построить, R — повернуть, ПКМ/Esc — отмена" % name
			else:
				var cost_text: String = (" — цена $%d с землёй" % int(_view.call("build_cost", type_id, tile))) if in_map else ""
				_hint_lbl.text = "%s%s. ЛКМ — построить, R — повернуть фасад, ПКМ/Esc — отмена" % [name, cost_text]
			if reason != "" and in_map:
				_hint_lbl.text = "%s: %s" % [name, reason]
		"demolish":
			_hint_lbl.text = "Сжечь: ЛКМ по своему помещению — оно пропадёт со всем товаром" if under else "Снос: ЛКМ по своему зданию (вернётся %d%% цены). ПКМ/Esc — отмена" % roundi(_data.bal_f("demolish_refund_ratio") * 100.0)
		_:
			_hint_lbl.text = "Под землёй: роете туннели от своих зданий, ставите цеха и бары. Ваши здания над туннелями — люки наверх" if under else "Фермы — за городом, лавки — где живут люди. Кликните по дому: чего хотят жители"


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
	for bt in _surface_order:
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
			_ui_text("[color=#ff8a7a][b]Проверка:[/b] инспектор у «%s» — %d с.[/color] Остановите работающие цеха в %d кл. от этого здания до конца проверки или заплатите." % [tname, timer, _data.bal_i("check_radius")])
			var cost: int = _data.bal_i("bribe_inspector")
			_ui_buttons([
				{"text": "Взятка инспектору $%d" % cost, "cb": func() -> void: _submit("bribe", {"district": district}), "color": DIRTY_COLOR, "disabled": int(_view.call("my_player").get("dirty", 0)) < cost, "tooltip": "Платится грязными деньгами"},
				{"text": "Показать", "cb": func() -> void: _select_building(target)},
			])
		3:
			_ui_text("[color=#ff5a4a][b]Обыск:[/b] ордер на «%s» — %d с![/color] Всё подпольное в %d кл. от здания найдут: облава уничтожит помещения, обвалит туннели, изымет часть грязных и опечатает здание." % [tname, timer, _data.bal_i("search_radius")])
			var cost2: int = _data.bal_i("bribe_judge")
			_ui_buttons([
				{"text": "Купить судью $%d" % cost2, "cb": func() -> void: _submit("bribe", {"district": district}), "color": DIRTY_COLOR, "disabled": int(_view.call("my_player").get("dirty", 0)) < cost2, "tooltip": "Платится грязными деньгами"},
				{"text": "⇩ Спуститься к нему", "cb": func() -> void:
					_view.call("set_underground", true)
					_view.call("focus_tile", Vector2i(int(target.get("x", 0)), int(target.get("y", 0)))), "color": HEAT_COLOR, "tooltip": "Спуститься в туннели у этого здания: остановите или сожгите помещения рядом"},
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
		var under: bool = b.has("layer")
		specs.append({"text": "Запустить" if bool(b.get("paused", false)) else "Остановить", "tooltip": "Остановленный цех инспектор на проверке не найдёт" if under else "", "cb": func() -> void: _submit("toggle_under" if under else "toggle_building", {"x": tile.x, "y": tile.y})})
	if b.has("layer"):
		specs.append({"text": "Сжечь", "color": HEAT_COLOR, "tooltip": "Уничтожить помещение со всем товаром: полиции нечего будет найти", "cb": func() -> void: _submit("burn_under", {"x": tile.x, "y": tile.y})})
	elif bool(def.get("demolishable", true)):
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


# Street building: where the tunnels are. Underground room: its own panel (pause, burn).
func _basement_ui(b: Dictionary) -> void:
	if b.has("layer"):
		return
	var net: int = int(b.get("net", -1))
	var fronts: PackedStringArray = []
	for t in _data.basement_types:
		if _data.front_of(t).has(str(b["type"])):
			fronts.append(str(_data.building_def(t).get("short", _data.building_def(t).get("name", t))))
	_ui_header("Подполье · видите только вы")
	var text: String = "[color=#b98aff]Под зданием люк в вашу сеть туннелей №%d.[/color] Товар из подвала поднимается здесь в грузовики." % (net + 1) if net >= 0 else "[color=#b98aff]Под зданием можно начать рыть туннели.[/color] Это будет люк: через него подполье связано с улицей."
	if not fronts.is_empty():
		text += " Вход для: %s." % ", ".join(fronts)
	_ui_text(text)
	_ui_buttons([{"text": "⇩ Спуститься (Tab)", "color": DIRTY_COLOR, "cb": func() -> void:
		_view.call("set_underground", true)
		_view.call("focus_tile", Vector2i(int(b["x"]), int(b["y"])))}])


# The core of the UX: every idle building says why, and what to do about it.
func _status_text(b: Dictionary, def: Dictionary) -> String:
	var status: String = str(b.get("status", "ok"))
	var good: String = str(b.get("status_good", ""))
	var issue: String = str(b.get("issue", ""))
	var issue_good: String = str(b.get("issue_good", ""))
	if b.has("layer") and not bool(b.get("hatch", true)) and status != "paused":
		return "[color=#ffb070]Нет люка: эта сеть туннелей не выходит ни под одно ваше здание — товар не уйдёт наверх. Протяните туннель под своё здание.[/color]"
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
	var need_tier: int = _data.unlock_tier(type_id)
	if need_tier > 1:
		lines.append("🔒 Откроется, когда у вас будет лавка у жителей «%s»" % _tier_name(need_tier - 1))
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
		var fronts: PackedStringArray = []
		for h in def.get("front", []):
			fronts.append(str(_data.building_def(str(h)).get("name", h)))
		lines.append("Под землёй, на вырытых клетках." + (" Вход — под вашей лавкой: " + ", ".join(fronts) if not fronts.is_empty() else ""))
		if float(def.get("heat_per_min", 0.0)) > 0.0:
			lines.append("Жар: +%.1f в минуту, пока работает" % float(def.get("heat_per_min", 0.0)))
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


func _tier_color(tier: int) -> Color:
	var c: Array = _data.tier(tier).get("color", [1, 1, 1])
	return Color(float(c[0]), float(c[1]), float(c[2]))
