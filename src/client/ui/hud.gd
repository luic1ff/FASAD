extends CanvasLayer
# The gameplay shell, contextual panels and city controls share one canvas and theme.
const MainMenu = preload("res://src/client/ui/main_menu.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")
const IconFactoryScript = preload("res://src/client/ui/icon_factory.gd")

const PHASE_NAMES: Dictionary = {"dawn": "утро", "day": "день", "dusk": "вечер", "night": "ночь"}
const CASE_NAMES: Array[String] = ["", "Слухи", "Проверка", "Ордер", "Слежка"]
const HUD_LAYER: int = 10
const TOAST_SEC: float = 6.0
const MAX_JOURNAL: int = 120
const MINIMAP_PX: int = 148
const TEXT_COLOR: Color = Color("#fff3df")
const MUTED: Color = Color("#b8cac5")
const GOLD: Color = Color("#f3cf87")
const BRASS: Color = Color("#bca173")
const BRASS_DARK: Color = Color("#526768")
const INK: Color = Color("#0e2024")
const OXBLOOD: Color = Color("#5e302d")
const BAR_GOOD: Color = Color("#83e4bb")
const BAR_MID: Color = Color("#f2c366")
const BAR_BAD: Color = Color("#ff9984")
const DIRTY_COLOR: Color = Color("#dac3ff")
const HEAT_COLOR: Color = Color("#ffab86")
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
const TOP_BAR_MARGIN: int = 12
const JOURNAL_WIDTH: int = 496
const SIDE_TOP: int = 80 # panels under the top strip start here
const UI_SCALE_MIN: float = 0.6
const UI_SCALE_MAX: float = 1.2
const UI_SCALE_DEFAULT: float = 1.0
const SETTINGS_PATH: String = "user://ui_settings.cfg"
const HOTKEYS: Array[Key] = [KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9, KEY_0]

@export var city_view_path: NodePath = NodePath("../CityView")

var _view: Node = null
var _net: Node = null
var _data: GameDataScript = null
var _icons: IconFactoryScript = null
var _font_body: Font = null
var _font_title: Font = null

var _menu_panel: MainMenu
var _game_ui: Control
var _paused_by_menu: bool = false
var _journal_shade: ColorRect
var _journal_empty: Label
var _journal_scroll: ScrollContainer
var _case_btn: Button
var _case_target: int = -1
var _dirty_column: Control
var _ui_scale: float = UI_SCALE_DEFAULT

var _top_bar: HBoxContainer
var _truck_icon: TextureRect
var _notices: VBoxContainer
var _money_lbl: Label = null
var _flow_lbl: Label = null
var _dirty_lbl: Label = null
var _trucks_lbl: Label = null
var _truck_btn: Button = null
var _clock_lbl: Label = null
var _day_lbl: Label
var _speed_box: HBoxContainer = null
var _speed_buttons: Dictionary = {} # speed int (0 = pause) -> Button
var _under_btn: Button = null
var _heat_btn: Button = null
var _room_btn: Button = null # online room: its invite code, click copies it
var _banner: PanelContainer = null
var _banner_district: int = -1
var _banner_title: Label = null
var _banner_chips: HFlowContainer
var _compass: Compass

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

var _minimap: Minimap = null
var _minimap_panel: PanelContainer = null
var _minimap_built: bool = false
var _owner_colors: Array = []
var _journal_panel: PanelContainer = null
var _journal_col: VBoxContainer = null
var _journal_btn: Button = null
var _journal_unread: int = 0
var _journal_alert: bool = false
var _toast_lbl: Label = null
var _toast_ttl: float = 0.0
var _last_event_seq: int = 0
var _region_view: Node = null # «Регионы»: region_view.gd and region_hud.gd take over the screen
var _regions_hud: Node = null


# Godot's default tooltips grow to the longest line, including complete recipes.
class BuildCard:
	extends Button

	func _make_custom_tooltip(for_text: String) -> Object:
		var label: Label = Label.new()
		label.text = for_text
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.custom_minimum_size.x = 330
		label.add_theme_font_override("font", get_theme_default_font())
		label.add_theme_font_size_override("font_size", 15)
		label.add_theme_color_override("font_color", TEXT_COLOR)
		return label


# The map stays north-up. The viewfinder follows both rotation and zoom.
class Minimap:
	extends Control
	signal picked(tile: Vector2)
	var tex: ImageTexture = null
	var map_size: Vector2 = Vector2(80, 80)
	var dots: Array = [] # [tile centre, owner colour, radius, mine]
	var tunnels: Array = []
	var cam_tile: Vector2 = Vector2(-1, -1)
	var yaw: float = 0.0
	var footprint: PackedVector2Array = []

	# Project the viewport corners onto the same plane used for placement.
	func update_camera(cam: Camera3D, plane_y: float, tile_size: float) -> void:
		var area: Rect2 = cam.get_viewport().get_visible_rect()
		var ground: Plane = Plane(Vector3.UP, plane_y)
		footprint.clear()
		for uv in [Vector2.ZERO, Vector2.RIGHT, Vector2.ONE, Vector2.DOWN]:
			var corner: Vector2 = area.size * uv
			var hit: Variant = ground.intersects_ray(cam.project_ray_origin(corner), cam.project_ray_normal(corner))
			if hit == null:
				footprint.clear()
				break
			var tile: Vector2 = Vector2(hit.x, hit.z) / tile_size + map_size * 0.5
			footprint.append(tile / map_size * size)
		if not footprint.is_empty():
			footprint.append(footprint[0])
		queue_redraw()

	func _draw() -> void:
		if tex == null:
			return
		var k: Vector2 = size / map_size
		draw_texture_rect(tex, Rect2(Vector2.ZERO, size), false)
		for index in tunnels:
			var cell: Vector2 = Vector2(int(index) % int(map_size.x), floorf(float(index) / map_size.x))
			draw_rect(Rect2(cell * k, k), DIRTY_COLOR)
		for d in dots:
			var c: Vector2 = (d[0] as Vector2) * k
			var h: float = float(d[2])
			draw_circle(c, h + 1.0, INK)
			if d[3]:
				draw_circle(c, h, GOLD)
			else:
				draw_rect(Rect2(c - Vector2(h, h), Vector2(h, h) * 2.0), d[1] as Color)
		if cam_tile.x >= 0.0:
			var cp: Vector2 = cam_tile * k
			var a: float = deg_to_rad(-yaw)
			var forward: Vector2 = Vector2(sin(a), -cos(a))
			var right: Vector2 = Vector2(-forward.y, forward.x)
			if not footprint.is_empty():
				draw_polyline(footprint, INK, 3.0, true)
				draw_polyline(footprint, TEXT_COLOR, 1.3, true)
			draw_colored_polygon(PackedVector2Array([cp + forward * 6, cp - right * 4 - forward * 3, cp + right * 4 - forward * 3]), TEXT_COLOR)
		draw_rect(Rect2(Vector2.ZERO, size), BRASS, false, 1.0)

	func _gui_input(event: InputEvent) -> void:
		var click: bool = event is InputEventMouseButton and (event as InputEventMouseButton).pressed and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT
		var drag: bool = event is InputEventMouseMotion and ((event as InputEventMouseMotion).button_mask & MOUSE_BUTTON_MASK_LEFT) != 0
		if click or drag:
			var pos: Vector2 = (event as InputEventMouse).position
			picked.emit((pos / size * map_size).floor().clamp(Vector2.ZERO, map_size - Vector2.ONE))
			accept_event()


class Compass:
	extends Control
	var yaw: float = 0.0
	var font: Font = null

	func _draw() -> void:
		var c: Vector2 = size * 0.5
		var r: float = minf(size.x, size.y) * 0.5 - 2.0
		draw_circle(c, r, INK)
		draw_arc(c, r - 1, 0, TAU, 64, BRASS, 1.3, true)
		var rot: float = deg_to_rad(yaw)
		var north: Vector2 = Vector2(sin(rot), -cos(rot))
		var east: Vector2 = Vector2(-north.y, north.x)
		for side in [-1, 1]:
			draw_colored_polygon(PackedVector2Array([c - east * 5, c + north * side * (r - 12), c + east * 5]), GOLD if side == 1 else MUTED)
		draw_circle(c, 2.5, INK)
		draw_string(font, c + north * (r - 7) + Vector2(-4, 4), "N", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, GOLD)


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
	_load_ui_scale()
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
		_net.connect("command_rejected", func(reason: String) -> void:
			if not _regions_active():
				_push_message("Отказ: " + reason, Color(1.0, 0.45, 0.4), true))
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


func _style(bg: Color, border: Color, width: int = 1, radius: int = 3, shadow: int = 5) -> StyleBoxFlat:
	var sb: StyleBoxFlat = StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(width)
	sb.set_corner_radius_all(radius)
	sb.shadow_color = Color(0, 0, 0, 0.35)
	sb.shadow_size = shadow
	sb.set_content_margin_all(10)
	return sb


func _make_theme() -> Theme:
	var t: Theme = Theme.new()
	t.default_font = _font_body
	t.default_font_size = 16
	t.set_color("font_color", "Label", TEXT_COLOR)
	t.set_stylebox("panel", "PanelContainer", _style(INK, BRASS))
	var normal: StyleBoxFlat = _style(Color("#193538"), Color("#647b78"), 1, 3, 0)
	normal.set_content_margin_all(4)
	normal.content_margin_left = 9
	normal.content_margin_right = 9
	var hover: StyleBoxFlat = normal.duplicate()
	hover.bg_color = Color("#28494b")
	hover.border_color = GOLD
	var pressed: StyleBoxFlat = normal.duplicate()
	pressed.bg_color = GOLD
	pressed.border_color = Color("#ffe9b0")
	var disabled: StyleBoxFlat = normal.duplicate()
	disabled.bg_color = Color("#132629")
	disabled.border_color = Color("#36494b")
	var focus: StyleBoxFlat = _style(Color.TRANSPARENT, TEXT_COLOR, 2, 3, 0)
	focus.set_expand_margin_all(3)
	t.set_stylebox("normal", "Button", normal)
	t.set_stylebox("hover", "Button", hover)
	t.set_stylebox("pressed", "Button", pressed)
	t.set_stylebox("hover_pressed", "Button", pressed)
	t.set_stylebox("disabled", "Button", disabled)
	for kind in ["Button", "HSlider", "LineEdit"]:
		t.set_stylebox("focus", kind, focus)
	t.set_color("font_color", "Button", TEXT_COLOR)
	t.set_color("font_focus_color", "Button", TEXT_COLOR)
	t.set_color("font_hover_color", "Button", GOLD)
	t.set_color("font_pressed_color", "Button", INK)
	t.set_color("font_hover_pressed_color", "Button", INK)
	t.set_color("font_disabled_color", "Button", Color("#a3b4ae"))
	t.set_stylebox("panel", "TooltipPanel", _style(INK, BRASS))
	t.set_color("font_color", "TooltipLabel", TEXT_COLOR)
	t.set_stylebox("normal", "LineEdit", _style(Color("#08171b"), BRASS_DARK, 1, 3, 0))
	t.set_color("font_color", "LineEdit", TEXT_COLOR)
	t.set_color("caret_color", "LineEdit", GOLD)
	t.set_color("selection_color", "LineEdit", Color("#446264"))
	var track: StyleBoxFlat = _style(BRASS_DARK, INK, 0, 2, 0)
	track.set_content_margin_all(3)
	var fill: StyleBoxFlat = track.duplicate()
	fill.bg_color = GOLD
	t.set_stylebox("slider", "HSlider", track)
	t.set_stylebox("grabber_area", "HSlider", fill)
	t.set_stylebox("grabber_area_highlight", "HSlider", fill)
	return t


func _panel(alpha: float = 0.97) -> PanelContainer:
	var panel: PanelContainer = PanelContainer.new()
	panel.add_theme_stylebox_override("panel", _style(Color(INK, alpha), BRASS))
	panel.mouse_force_pass_scroll_events = false
	return panel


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


func _button(text: String, size: int = 15) -> Button:
	var b: Button = Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size.y = 32
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.add_theme_font_size_override("font_size", size)
	return b


func _space(row: Container) -> void:
	var gap: Control = Control.new()
	gap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(gap)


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
	_game_ui = Control.new()
	_game_ui.set_anchors_preset(Control.PRESET_FULL_RECT)
	_game_ui.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_game_ui)
	_notices = VBoxContainer.new()
	_notices.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_notices.offset_top = SIDE_TOP
	_notices.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_notices.add_theme_constant_override("separation", 7)
	_game_ui.add_child(_notices)
	_build_banner(_notices)
	_build_top_bar(_game_ui)
	_build_build_bar(_game_ui)
	_build_info_panel(_game_ui)
	_build_goals(_game_ui)
	_build_compass(_game_ui)
	_build_minimap(_game_ui)
	_build_journal(root)
	_menu_panel = MainMenu.new()
	root.add_child(_menu_panel)
	_menu_panel.setup(_net, _font_title, _ui_scale, UI_SCALE_MIN, UI_SCALE_MAX)
	_menu_panel.resume_requested.connect(_show_menu.bind(false))
	_menu_panel.scale_changed.connect(_apply_ui_scale)
	_game_ui.resized.connect(_layout_hud)
	_build_bar.minimum_size_changed.connect(_fit_goal_panel)
	_layout_hud()


func _layout_hud() -> void:
	var width: float = _game_ui.size.x
	var compact: bool = width < 1110
	_top_bar.add_theme_constant_override("separation", 4 if compact else 9)
	_truck_icon.visible = not compact
	# Reserve both side panels even when the selection is closed so notices stay put.
	var span: float = clampf(width - 640.0, 316.0, 396.0)
	var center: float = -25.0 if compact else 0.0
	_notices.offset_left = center - span * 0.5
	_notices.offset_right = center + span * 0.5
	_banner_title.add_theme_font_size_override("font_size", 16 if compact else 18)


# ---------------------------------------------------------------- info panel: a tiny immediate-mode UI
# Each refresh describes the panel top to bottom (_ui_text, _ui_bar, ...); controls are reused
# while the layout stays the same, so bars fill smoothly and buttons keep working.

func _ui_begin(subject: String) -> void:
	if not _info_panel.visible or _info_panel.get_meta("subject", "") != subject:
		_info_panel.set_meta("subject", subject)
		_info_scroll.scroll_vertical = 0
	_info_panel.visible = true
	_ui_cursor = 0


func _ui_end() -> void:
	for i in range(_ui_cursor, _ui_items.size()):
		_ui_items[i].visible = false


# Keep the same thin rule and measure across district, building and goal cards.
func _section_rule() -> ColorRect:
	var line: ColorRect = ColorRect.new()
	line.color = BRASS_DARK
	line.custom_minimum_size = Vector2(0, 1)
	line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return line


func _meter(fill_color: Color) -> ProgressBar:
	var bar: ProgressBar = ProgressBar.new()
	bar.show_percentage = false
	bar.max_value = 1.0
	bar.step = 0.0
	bar.custom_minimum_size = Vector2(0, 7)
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.mouse_filter = Control.MOUSE_FILTER_PASS
	var track: StyleBoxFlat = StyleBoxFlat.new()
	track.bg_color = Color("#35494b")
	var fill: StyleBoxFlat = StyleBoxFlat.new()
	fill.bg_color = fill_color
	bar.add_theme_stylebox_override("background", track)
	bar.add_theme_stylebox_override("fill", fill)
	return bar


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
			t.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			t.mouse_filter = Control.MOUSE_FILTER_IGNORE
			t.add_theme_font_size_override("normal_font_size", 15)
			t.add_theme_font_size_override("bold_font_size", 15)
			t.add_theme_color_override("default_color", TEXT_COLOR)
			if _font_body != null:
				t.add_theme_font_override("normal_font", _font_body)
				t.add_theme_font_override("bold_font", _font_body)
			return t
		"header":
			var box: HBoxContainer = HBoxContainer.new()
			box.add_theme_constant_override("separation", 10)
			var h: Label = _label("", 14, GOLD)
			box.add_child(h)
			box.add_child(_section_rule())
			box.set_meta("label", h)
			return box
		"bar":
			var row: HBoxContainer = HBoxContainer.new()
			row.add_theme_constant_override("separation", 8)
			row.mouse_filter = Control.MOUSE_FILTER_PASS
			var name_lbl: Label = _label("", 15)
			name_lbl.custom_minimum_size = Vector2(100, 0)
			name_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			name_lbl.mouse_filter = Control.MOUSE_FILTER_PASS
			row.add_child(name_lbl)
			var pb: ProgressBar = _meter(BAR_GOOD)
			row.add_child(pb)
			var val: Label = _label("", 14, TEXT_COLOR)
			val.custom_minimum_size = Vector2(92, 0)
			val.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			val.mouse_filter = Control.MOUSE_FILTER_PASS
			row.add_child(val)
			row.set_meta("name", name_lbl)
			row.set_meta("bar", pb)
			row.set_meta("value", val)
			row.set_meta("fill", pb.get_theme_stylebox("fill"))
			return row
		_: # "buttons"
			var flow: HFlowContainer = HFlowContainer.new()
			flow.add_theme_constant_override("h_separation", 6)
			flow.add_theme_constant_override("v_separation", 6)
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
	(row.get_meta("fill") as StyleBoxFlat).bg_color = color.lerp(TEXT_COLOR, 0.12)
	(row.get_meta("value") as Label).text = value_text
	row.tooltip_text = tooltip
	(row.get_meta("name") as Label).tooltip_text = tooltip
	(row.get_meta("bar") as ProgressBar).tooltip_text = tooltip
	(row.get_meta("value") as Label).tooltip_text = tooltip


# specs: [{text, cb: Callable, disabled?, pressed?, tooltip?, color?}]
func _ui_buttons(specs: Array) -> void:
	var box: Control = _ui_slot("buttons")
	while box.get_child_count() < specs.size():
		var nb: Button = _button("", 14)
		nb.custom_minimum_size.y = 32
		nb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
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
		b2.toggle_mode = s.has("pressed")
		if b2.toggle_mode:
			b2.set_pressed_no_signal(bool(s["pressed"]))
		b2.add_theme_color_override("font_color", s.get("color", TEXT_COLOR))


# ---------------------------------------------------------------- goals (the game teaches itself)

var _goals: Array = []
var _goal_index: int = 0
var _goal_panel: PanelContainer = null
var _goal_step: Label = null
var _goal_title: Label = null
var _goal_scroll: ScrollContainer = null
var _goal_text: Label = null
var _goal_check: Label = null
var _goal_progress: ProgressBar = null
var _goal_show_btn: Button = null
var _goal_fold_btn: Button = null
var _goal_collapsed: bool = false


func _build_goals(root: Control) -> void:
	var f: FileAccess = FileAccess.open("res://data/tutorial.json", FileAccess.READ)
	if f != null:
		var parsed: Variant = JSON.parse_string(f.get_as_text())
		if typeof(parsed) == TYPE_DICTIONARY:
			_goals = (parsed as Dictionary).get("goals", [])
	_goal_panel = _panel()
	_goal_panel.position = Vector2(TOP_BAR_MARGIN, SIDE_TOP)
	_goal_panel.custom_minimum_size = Vector2(270, 0)
	root.add_child(_goal_panel)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 7)
	_goal_panel.add_child(col)
	var head: HBoxContainer = HBoxContainer.new()
	head.add_theme_constant_override("separation", 10)
	col.add_child(head)
	_goal_step = _label("", 14, GOLD)
	head.add_child(_goal_step)
	head.add_child(_section_rule())
	_goal_fold_btn = _button("−", 16)
	_goal_fold_btn.custom_minimum_size = Vector2(32, 32)
	_goal_fold_btn.pressed.connect(func() -> void:
		_goal_collapsed = not _goal_collapsed
		_refresh_goals())
	head.add_child(_goal_fold_btn)
	_goal_title = _title("", 21, TEXT_COLOR)
	_goal_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(_goal_title)
	_goal_scroll = ScrollContainer.new()
	_goal_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col.add_child(_goal_scroll)
	_goal_text = _label("", 15)
	_goal_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_goal_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_goal_scroll.add_child(_goal_text)
	_goal_check = _label("", 14, GOLD)
	_goal_check.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(_goal_check)
	_goal_progress = _meter(BAR_GOOD)
	col.add_child(_goal_progress)
	_goal_show_btn = _button("", 15)
	_goal_show_btn.custom_minimum_size.y = 34
	_goal_show_btn.pressed.connect(_on_goal_show)
	col.add_child(_goal_show_btn)
	_goal_panel.minimum_size_changed.connect(_fit_goal_panel)
	_goal_text.minimum_size_changed.connect(_fit_goal_panel)
	root.resized.connect(_fit_goal_panel)
	_goal_panel.visible = false


func _fit_goal_panel() -> void:
	# Only the explanation scrolls. Progress and the action stay reachable.
	if not _goal_collapsed:
		var fixed_height: float = _goal_panel.get_combined_minimum_size().y - _goal_scroll.get_combined_minimum_size().y
		var room: float = get_viewport().get_visible_rect().size.y - SIDE_TOP - _build_bar.get_combined_minimum_size().y - 2 * TOP_BAR_MARGIN - fixed_height
		_goal_scroll.custom_minimum_size.y = minf(_goal_text.get_combined_minimum_size().y, maxf(32.0, room))
	_goal_panel.reset_size()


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
			current = float(int(me.get("income_min", 0)) + int(me.get("laundered_min", 0)) - int(me.get("upkeep_min", 0)) - int(me.get("wages_min", 0)))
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


func _goal_metric(goal: Dictionary) -> String:
	var condition: Dictionary = goal.get("condition", {})
	match str(condition.get("type", "")):
		"build":
			return str(_data.building_def(str(condition["building"])).get("name", "Построено"))
		"sold":
			return "Продано · " + _good_name(str(condition["good"])).to_lower()
		"net_income":
			return "Прибыль, $/мин"
		"influence":
			return "Влияние, %"
		"tier_growth":
			return "Повышений уровня"
		"dirty":
			return "Грязные деньги, $"
		"laundered_min":
			return "Отмыто, $/мин"
		"money":
			return "Чистые деньги, $"
	var check: String = str(goal.get("check", "Прогресс"))
	return check.left(1).to_upper() + check.substr(1)


func _refresh_goals() -> void:
	while _goal_index < _goals.size():
		var p: Array = _goal_progress_of(_goals[_goal_index])
		if float(p[0]) < float(p[1]):
			break
		_push_message("Задача выполнена: " + str((_goals[_goal_index] as Dictionary).get("title", "")), BAR_GOOD)
		_goal_index += 1
	_goal_panel.visible = _in_game() and _goal_index < _goals.size() and not _menu_panel.visible
	if not _goal_panel.visible:
		return
	var goal: Dictionary = _goals[_goal_index]
	var prog: Array = _goal_progress_of(goal)
	_goal_step.text = "ЗАДАЧА   %d / %d" % [_goal_index + 1, _goals.size()]
	_goal_title.text = str(goal.get("title", ""))
	if _goal_text.text != str(goal.get("text", "")):
		_goal_scroll.scroll_vertical = 0
	_goal_text.text = str(goal.get("text", ""))
	_goal_scroll.visible = not _goal_collapsed
	_goal_progress.visible = not _goal_collapsed
	_goal_fold_btn.text = "+" if _goal_collapsed else "−"
	_goal_fold_btn.tooltip_text = "Развернуть задачу" if _goal_collapsed else "Свернуть задачу"
	_goal_check.visible = not _goal_collapsed
	_goal_check.text = "%s     %s / %s" % [_goal_metric(goal), _fmt_money(floori(float(prog[0]))), _fmt_money(roundi(float(prog[1])))]
	_goal_progress.max_value = maxf(1.0, float(prog[1]))
	_goal_progress.value = clampf(float(prog[0]), 0.0, float(prog[1]))
	_goal_show_btn.visible = not _goal_collapsed and (goal.has("focus") or goal.has("select") or goal.has("open") or goal.has("under"))
	if goal.has("under"):
		_goal_show_btn.text = "Выбрать инструмент под землёй"
	elif goal.has("open"):
		_goal_show_btn.text = "Открыть магазин"
	elif goal.has("select"):
		_goal_show_btn.text = "Найти участок"
	else:
		_goal_show_btn.text = "Показать район"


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
	if goal.has("open"):
		if not _focus_own(goal["open"]):
			_push_message("Сначала откройте продуктовый, закусочную или табачный магазин.", GOLD, true)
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

func _metric(caption: String, color: Color, min_width: int) -> Label:
	var col: VBoxContainer = VBoxContainer.new()
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	col.add_theme_constant_override("separation", -3)
	col.custom_minimum_size.x = min_width
	_top_bar.add_child(col)
	col.add_child(_label(caption, 13, MUTED))
	var value: Label = _label("—", 18, color)
	value.mouse_filter = Control.MOUSE_FILTER_PASS
	col.add_child(value)
	return value


func _build_top_bar(root: Control) -> void:
	var strip: PanelContainer = _panel(0.98)
	var sb: StyleBoxFlat = _style(Color(INK, 0.98), BRASS, 0, 0, 4)
	sb.border_width_bottom = 2
	sb.content_margin_top = 6
	sb.content_margin_bottom = 6
	sb.content_margin_left = 14
	sb.content_margin_right = 14
	strip.add_theme_stylebox_override("panel", sb)
	strip.set_anchors_preset(Control.PRESET_TOP_WIDE)
	strip.custom_minimum_size.y = 66
	root.add_child(strip)
	_top_bar = HBoxContainer.new()
	_top_bar.add_theme_constant_override("separation", 9)
	strip.add_child(_top_bar)
	_money_lbl = _metric("Капитал", GOLD, 76)
	_flow_lbl = _metric("За минуту", BAR_GOOD, 66)
	_dirty_lbl = _metric("Грязные", DIRTY_COLOR, 66)
	_dirty_column = _dirty_lbl.get_parent()
	_top_bar.add_child(VSeparator.new())
	_truck_icon = TextureRect.new()
	_truck_icon.texture = _icons.icon("truck")
	_truck_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_truck_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_truck_icon.custom_minimum_size.x = 36
	_top_bar.add_child(_truck_icon)
	_trucks_lbl = _metric("Грузовики", TEXT_COLOR, 45)
	_truck_btn = _button("", 15)
	_truck_btn.pressed.connect(func() -> void: _submit("buy_truck", {}))
	_top_bar.add_child(_truck_btn)
	_space(_top_bar)
	_clock_lbl = _metric("", TEXT_COLOR, 68)
	_day_lbl = _clock_lbl.get_parent().get_child(0)
	_speed_box = HBoxContainer.new()
	_speed_box.add_theme_constant_override("separation", 3)
	_top_bar.add_child(_speed_box)
	_space(_top_bar)
	_room_btn = _button("")
	_room_btn.tooltip_text = "Код приглашения: друзья вводят его в «Сетевая игра → Войти по коду». Клик — скопировать."
	_room_btn.pressed.connect(func() -> void:
		DisplayServer.clipboard_set(str(_net.get("room_code")))
		_push_message("Код комнаты скопирован: " + str(_net.get("room_code")), GOLD, true))
	_room_btn.visible = false
	_top_bar.add_child(_room_btn)
	_heat_btn = _button("Жар  H")
	_heat_btn.toggle_mode = true
	_heat_btn.tooltip_text = "H   Внимание полиции по районам. Карту видите только вы."
	_heat_btn.toggled.connect(func(on: bool) -> void:
		_view.call("set_underworld", on)
		_refresh_banner(true)
		_refresh_info())
	_top_bar.add_child(_heat_btn)
	_under_btn = _button("Подполье  Tab")
	_under_btn.tooltip_text = "Tab   Перейти между улицами и сетью туннелей."
	_under_btn.pressed.connect(func() -> void: _view.call("set_underground", not _is_under()))
	_top_bar.add_child(_under_btn)
	_journal_btn = _button("Журнал  J")
	_journal_btn.tooltip_text = "J   Журнал событий"
	_journal_btn.pressed.connect(_toggle_journal.bind(true))
	_top_bar.add_child(_journal_btn)
	var menu_btn: Button = _button("Меню")
	menu_btn.tooltip_text = "Esc   Меню и настройки"
	menu_btn.pressed.connect(_show_menu.bind(true))
	_top_bar.add_child(menu_btn)
	for child in _top_bar.get_children():
		if child is Button or child == _speed_box:
			child.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			child.custom_minimum_size.y = 36
	_case_btn = _button("", 16)
	_case_btn.add_theme_stylebox_override("normal", _style(OXBLOOD, HEAT_COLOR, 1, 3, 4))
	_case_btn.tooltip_text = "Перейти к зданию и открыть дело"
	_case_btn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_case_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_case_btn.pressed.connect(_focus_case)
	_case_btn.visible = false
	_notices.add_child(_case_btn)


func _focus_case() -> void:
	_select_building(_view.call("building_by_id", _case_target))
	_info_scroll.scroll_vertical = 0


func _refresh_cases(cases: Array) -> void:
	var worst: int = 0
	var seconds: int = 0
	for entry in cases:
		var stage: int = int(entry.get("stage", 0))
		var timer: int = int(entry.get("timer", 0))
		if stage > worst or (stage == worst and timer < seconds):
			worst = stage
			seconds = timer
			_case_target = int(entry.get("target", -1))
	_heat_btn.text = "Жар  H" if worst == 0 else "Жар !  H"
	_heat_btn.add_theme_color_override("font_color", TEXT_COLOR if worst == 0 else HEAT_COLOR)
	_case_btn.visible = worst >= 2 and _case_target >= 0
	if _case_btn.visible:
		var target: Dictionary = _view.call("building_by_id", _case_target)
		var def: Dictionary = _data.building_def(target.get("type", ""))
		var place: String = def.get("name", "")
		_case_btn.text = "%s   ·   %s   ·   %d с    →" % [CASE_NAMES[clampi(worst, 0, CASE_NAMES.size() - 1)], place, seconds]


func _rebuild_speed_buttons(speeds: Array) -> void:
	if _speed_buttons.size() == speeds.size() + 1:
		return
	for c in _speed_box.get_children():
		c.queue_free()
	_speed_buttons.clear()
	var pause_btn: Button = _button("II", 16)
	pause_btn.custom_minimum_size.x = 34
	pause_btn.toggle_mode = true
	pause_btn.tooltip_text = "Пауза (Пробел)"
	pause_btn.pressed.connect(func() -> void: _net.call("request_toggle_pause"))
	_speed_box.add_child(pause_btn)
	_speed_buttons[0] = pause_btn
	for s_var in speeds:
		var s: int = int(s_var)
		var b: Button = _button("%d×" % s, 15)
		b.toggle_mode = true
		b.custom_minimum_size.x = 34
		b.tooltip_text = "Скорость игры ×%d" % s
		b.pressed.connect(func() -> void: _net.call("request_set_speed", s))
		_speed_box.add_child(b)
		_speed_buttons[s] = b


# Banner with the district under the camera and how well its needs are met.
func _build_banner(root: Control) -> void:
	_banner = _panel()
	_banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_child(_banner)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 0)
	_banner.add_child(col)
	_banner_title = _title("", 18, GOLD)
	_banner_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(_banner_title)
	_banner_chips = HFlowContainer.new()
	_banner_chips.add_theme_constant_override("h_separation", 12)
	_banner_chips.add_theme_constant_override("v_separation", 0)
	_banner_chips.alignment = FlowContainer.ALIGNMENT_CENTER
	col.add_child(_banner_chips)
	_banner.visible = false


func _refresh_banner(force: bool = false) -> void:
	var rig: Node3D = get_node_or_null("../CameraRig") as Node3D
	var map: Object = _view.get("map")
	if rig == null or map == null or not _in_game() or _menu_panel.visible:
		_banner.visible = false
		_view.call("hide_district_label", -1)
		return
	var tile: Vector2i = _view.call("world_to_tile", rig.global_position)
	var di: int = int(map.call("district_at", tile)) if map.call("in_bounds", tile) else -1
	if not force and di == _banner_district:
		return
	_banner_district = di
	_banner.visible = di >= 0
	_view.call("hide_district_label", di)
	if di < 0:
		return
	var d: Dictionary = _view.call("district_info", di)
	var under: bool = bool(_view.get("underground"))
	var district_name: String = str((map.get("district_names") as Array)[di])
	_banner_title.text = district_name + "   ·   " + ("Подполье" if under else _tier_name(int(d.get("tier", 0))))
	var chips: PackedStringArray = []
	var colors: Array[Color] = []
	if under or bool(_view.get("underworld")):
		var heat: int = roundi(float(d.get("my_heat", 0.0)))
		var stage: int = int((d.get("my_case", {}) as Dictionary).get("stage", 0))
		chips.append("Жар %d   ·   %s" % [heat, CASE_NAMES[stage] if stage > 0 else "Тихо"])
		colors.append(HEAT_COLOR if stage > 0 else MUTED)
	else:
		var sat: Dictionary = d.get("satisfaction", {})
		for g in d.get("basic", []):
			var share: float = float(sat.get(g, 0.0))
			chips.append("%s %d%%" % [_good_name(str(g)), roundi(share * 100.0)])
			colors.append(_need_color(share))
		for g in d.get("luxury", []):
			chips.append("%s %d%%" % [_good_name(str(g)), roundi(float(sat.get(g, 0.0)) * 100.0)])
			colors.append(DIRTY_COLOR)
	while _banner_chips.get_child_count() < chips.size():
		_banner_chips.add_child(_label("", 14))
	for i in range(_banner_chips.get_child_count()):
		var lbl: Label = _banner_chips.get_child(i)
		lbl.visible = i < chips.size()
		if lbl.visible:
			lbl.text = chips[i]
			lbl.add_theme_color_override("font_color", colors[i])


func _build_compass(root: Control) -> void:
	var holder: VBoxContainer = VBoxContainer.new()
	holder.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	holder.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	holder.grow_vertical = Control.GROW_DIRECTION_BEGIN
	holder.offset_right = -TOP_BAR_MARGIN - MINIMAP_PX - 28
	holder.offset_bottom = -TOP_BAR_MARGIN
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_theme_constant_override("separation", 4)
	root.add_child(holder)
	var c: Compass = Compass.new()
	c.font = _font_body
	c.custom_minimum_size = Vector2(54, 54)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(c)
	_compass = c
	var plus: Button = _button("+", 18)
	plus.tooltip_text = "Приблизить (колесо мыши)"
	plus.pressed.connect(_zoom.bind(1.0 / 1.35))
	holder.add_child(plus)
	var minus: Button = _button("−", 18)
	minus.tooltip_text = "Отдалить (колесо мыши)"
	minus.pressed.connect(_zoom.bind(1.35))
	holder.add_child(minus)


func _zoom(k: float) -> void:
	var rig: Node = get_node_or_null("../CameraRig")
	if rig != null:
		rig.set("_target_zoom", clampf(float(rig.get("_target_zoom")) * k, float(rig.get("min_zoom")), float(rig.get("max_zoom"))))


# ---------------------------------------------------------------- build bar: tabs and cards

func _build_build_bar(root: Control) -> void:
	_build_bar = _panel()
	_build_bar.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_build_bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_build_bar.offset_left = TOP_BAR_MARGIN
	_build_bar.offset_bottom = -TOP_BAR_MARGIN
	root.add_child(_build_bar)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 7)
	col.custom_minimum_size.x = 496
	_build_bar.add_child(col)
	_tab_row = HBoxContainer.new()
	_tab_row.add_theme_constant_override("separation", 5)
	col.add_child(_tab_row)
	_card_row = HBoxContainer.new()
	_card_row.add_theme_constant_override("separation", 6)
	col.add_child(_card_row)
	_hint_lbl = _label("", 15, TEXT_COLOR)
	_hint_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_lbl.visible = false
	col.add_child(_hint_lbl)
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
	for row in [_tab_row, _card_row]:
		for child in row.get_children():
			row.remove_child(child)
			child.queue_free()
	_cards.clear()
	for tab in _current_tabs():
		var id: String = tab["id"]
		var button: Button = _button(str(tab["title"]).capitalize(), 15)
		button.toggle_mode = true
		button.button_pressed = id == _tab
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.pressed.connect(_choose_tab.bind(id))
		_tab_row.add_child(button)
	_space(_tab_row)
	var demolish: Button = _button("Сжечь   X" if _is_under() else "Снести   X")
	demolish.tooltip_text = "Сжечь помещение со всем товаром" if _is_under() else "Снести своё здание и вернуть часть цены"
	demolish.add_theme_color_override("font_color", BAR_BAD)
	var danger: StyleBoxFlat = demolish.get_theme_stylebox("normal").duplicate()
	danger.bg_color = Color("#382527")
	danger.border_color = Color("#9c6259")
	demolish.add_theme_stylebox_override("normal", danger)
	demolish.toggle_mode = true
	demolish.pressed.connect(_toggle_demolish)
	_tab_row.add_child(demolish)
	_cards["_demolish"] = demolish
	var order: Array[String] = _current_order()
	for i in range(order.size()):
		if _tab_of(order[i]) == _tab:
			_card_row.add_child(_make_card(order[i], i))
	_refresh_cards()


func _choose_tab(id: String) -> void:
	if _tab != id:
		_view.call("set_mode", "select", "")
		_tab = id
	_rebuild_build_bar()


func _toggle_demolish() -> void:
	_view.call("set_mode", "select" if _view.get("mode") == "demolish" else "demolish", "")


func _make_card_frame(hotkey: String, caption: String, price: String, tex: Texture2D) -> Button:
	var button: Button = BuildCard.new()
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.custom_minimum_size = Vector2(99, 93)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var pressed: StyleBoxFlat = _style(Color("#30524e"), GOLD, 2, 3, 0)
	pressed.border_width_bottom = 4
	button.add_theme_stylebox_override("pressed", pressed)
	button.add_theme_stylebox_override("hover_pressed", pressed)
	var col: VBoxContainer = VBoxContainer.new()
	col.set_anchors_preset(Control.PRESET_FULL_RECT)
	col.add_theme_constant_override("separation", -3)
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	button.add_child(col)
	var icon: TextureRect = TextureRect.new()
	icon.texture = tex
	icon.custom_minimum_size = Vector2(50, 46)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(icon)
	var name_lbl: Label = _label(caption, 16)
	name_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(name_lbl)
	var amount: Label = _label(price, 15, GOLD)
	amount.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(amount)
	var key_label: Label = _label(hotkey, 14, GOLD)
	key_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	key_label.custom_minimum_size.x = 19
	var cap: StyleBoxFlat = _style(INK, BRASS_DARK, 1, 3, 0)
	cap.set_content_margin_all(0)
	key_label.add_theme_stylebox_override("normal", cap)
	key_label.position = Vector2(6, 5)
	button.add_child(key_label)
	button.set_meta("price_lbl", amount)
	button.set_meta("icon", icon)
	return button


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
		b.disabled = locked
		(b.get_meta("icon") as TextureRect).modulate = Color(1, 1, 1, 0.45 if locked else 1.0)
		var p: Label = b.get_meta("price_lbl")
		if locked:
			p.text = "Нужны " + _tier_name(need - 1).to_lower()
			p.add_theme_font_size_override("font_size", 13)
			p.add_theme_color_override("font_color", MUTED)
		else:
			p.add_theme_font_size_override("font_size", 15)
			p.text = "$%d" % roundi(float(_data.building_def(key).get("cost", 0)))
			p.add_theme_color_override("font_color", DIRTY_COLOR if _data.is_basement(key) else GOLD)


func _toggle_tool(key: String) -> void:
	if key != "dig" and _data.unlock_tier(key) > int(_view.call("my_player").get("unlocked_tier", 1)):
		_push_message("Нужен магазин в районе с жителями «%s»." % _tier_name(_data.unlock_tier(key) - 1), GOLD, true)
		return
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
	_info_panel.custom_minimum_size = Vector2(320, 0)
	_info_panel.offset_left = -TOP_BAR_MARGIN - 320
	_info_panel.offset_right = -TOP_BAR_MARGIN
	_info_panel.offset_top = SIDE_TOP
	root.add_child(_info_panel)
	var outer: VBoxContainer = VBoxContainer.new()
	outer.add_theme_constant_override("separation", 8)
	_info_panel.add_child(outer)
	var heading: HBoxContainer = HBoxContainer.new()
	heading.add_theme_constant_override("separation", 8)
	outer.add_child(heading)
	_info_title = _title("", 20, GOLD)
	_info_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_info_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	heading.add_child(_info_title)
	var close: Button = _button("×", 18)
	close.custom_minimum_size = Vector2(32, 32)
	close.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	close.tooltip_text = "Закрыть сведения"
	close.pressed.connect(func() -> void: _view.call("select_tile", Vector2i(-1, -1)))
	heading.add_child(close)
	_info_scroll = ScrollContainer.new()
	_info_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	outer.add_child(_info_scroll)
	_info_col = VBoxContainer.new()
	_info_col.add_theme_constant_override("separation", 7)
	_info_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_info_scroll.add_child(_info_col)
	_info_panel.minimum_size_changed.connect(_info_panel.reset_size)
	_info_panel.visible = false


func _fit_info_panel() -> void:
	var want: float = _info_col.get_combined_minimum_size().y
	var fixed_height: float = _info_panel.get_combined_minimum_size().y - _info_scroll.get_combined_minimum_size().y
	var bottom: float = get_viewport().get_visible_rect().size.y - MINIMAP_PX - 2 * TOP_BAR_MARGIN - 20.0
	_info_scroll.custom_minimum_size.y = minf(want, maxf(64.0, bottom - SIDE_TOP - fixed_height))


func _build_journal(root: Control) -> void:
	_journal_shade = ColorRect.new()
	_journal_shade.color = Color("#06131592")
	_journal_shade.set_anchors_preset(Control.PRESET_FULL_RECT)
	_journal_shade.mouse_force_pass_scroll_events = false
	_journal_shade.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			_toggle_journal(false))
	root.add_child(_journal_shade)
	_journal_panel = _panel(1.0)
	_journal_panel.set_anchors_preset(Control.PRESET_CENTER)
	_journal_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_journal_panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	_journal_shade.add_child(_journal_panel)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	_journal_panel.add_child(col)
	var head: HBoxContainer = HBoxContainer.new()
	col.add_child(head)
	head.add_child(_title("Журнал событий", 24))
	_space(head)
	var close: Button = _button("Закрыть   Esc")
	close.pressed.connect(_toggle_journal.bind(false))
	head.add_child(close)
	_journal_scroll = ScrollContainer.new()
	_journal_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_journal_scroll.custom_minimum_size = Vector2(JOURNAL_WIDTH, 318)
	col.add_child(_journal_scroll)
	_journal_col = VBoxContainer.new()
	_journal_col.add_theme_constant_override("separation", 8)
	_journal_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_journal_scroll.add_child(_journal_col)
	_journal_empty = _label("Событий пока нет", 17, MUTED)
	_journal_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_journal_empty.custom_minimum_size.y = 280
	_journal_col.add_child(_journal_empty)
	_toggle_journal(false)
	_toast_lbl = _label("", 16, TEXT_COLOR)
	_toast_lbl.max_lines_visible = 3
	_toast_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_toast_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_toast_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast_lbl.add_theme_stylebox_override("normal", _style(INK, BRASS))
	_toast_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast_lbl.visible = false
	_notices.add_child(_toast_lbl)


func _toggle_journal(on: bool) -> void:
	var opened: bool = on and _in_game()
	if _journal_panel.visible != opened:
		get_tree().call_group("game_audio", "play_cue", "ui.open" if opened else "ui.close")
	_journal_shade.visible = opened
	_journal_panel.visible = opened
	if opened:
		_journal_unread = 0
		_journal_alert = false
		_journal_scroll.scroll_vertical = 0
	_view.call("set_ui_blocked", opened or (_menu_panel != null and _menu_panel.visible))
	_refresh_journal_btn()


func _refresh_journal_btn() -> void:
	var counter: String = str(_journal_unread) if _journal_unread < 100 else "99+"
	_journal_btn.text = "Журнал  J" if _journal_unread == 0 else "Журнал  ·  " + counter
	_journal_btn.add_theme_color_override("font_color", BAR_BAD if _journal_alert else TEXT_COLOR)


# ---------------------------------------------------------------- minimap

func _build_minimap(root: Control) -> void:
	_minimap_panel = _panel(0.92)
	_minimap_panel.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	_minimap_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_minimap_panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_minimap_panel.offset_right = -TOP_BAR_MARGIN
	_minimap_panel.offset_bottom = -TOP_BAR_MARGIN
	root.add_child(_minimap_panel)
	_minimap = Minimap.new()
	_minimap.custom_minimum_size = Vector2(MINIMAP_PX, MINIMAP_PX)
	_minimap.clip_contents = true
	_minimap.mouse_default_cursor_shape = Control.CURSOR_CROSS
	_minimap.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_minimap.tooltip_text = "Миникарта: клик или протяжка — перенести камеру"
	_minimap.picked.connect(func(t: Vector2) -> void: _view.call("focus_tile", Vector2i(roundi(t.x), roundi(t.y))))
	_minimap_panel.add_child(_minimap)


func _build_minimap_texture() -> void:
	var map: Object = _view.get("map")
	if map == null or int(map.get("width")) <= 0:
		return
	var w: int = int(map.get("width"))
	var h: int = int(map.get("height"))
	var img: Image = Image.create(w, h, false, Image.FORMAT_RGBA8)
	var land_a: Color = Color("#385150")
	var land_b: Color = Color("#476059")
	for y in range(h):
		for x in range(w):
			var t: Vector2i = Vector2i(x, y)
			var col: Color
			if bool(map.call("is_water", t)):
				col = Color("#081f2b")
			elif bool(map.call("is_road", t)):
				col = Color("#919d8e") if not bool(map.call("is_bridge", t)) else Color(0.75, 0.62, 0.4)
			else:
				col = land_a if int(map.call("district_at", t)) % 2 == 0 else land_b
			img.set_pixel(x, y, col)
	_minimap.tex = ImageTexture.create_from_image(img)
	_minimap.map_size = Vector2(w, h)
	var consts: Dictionary = (_view.get_script() as GDScript).get_script_constant_map()
	_owner_colors = consts.get("PLAYER_COLORS", [])
	_minimap_built = true


func _update_minimap() -> void:
	if not _minimap_built:
		_build_minimap_texture()
		if not _minimap_built:
			return
	var pid: int = int(_view.get("local_player_id"))
	_minimap.tunnels = _view.call("my_player").get("dug", []) if _is_under() else []
	var dots: Array = []
	for b_var in (_view.get("snapshot") as Dictionary).get("buildings", []):
		var b: Dictionary = b_var
		var mine: bool = int(b["owner"]) == pid
		if _is_under():
			if not mine or (not b.has("layer") and int(b.get("net", -1)) < 0):
				continue
		elif b.has("layer"):
			continue
		var r: Rect2i = _view.call("building_rect", b)
		var col: Color = Color(0.95, 0.78, 0.3) if mine else Color(0.8, 0.8, 0.8)
		if not mine and _owner_colors.size() > 0:
			col = _owner_colors[int(b["owner"]) % _owner_colors.size()]
		dots.append([Vector2(r.position) + Vector2(r.size) * 0.5, col, 2.6 if mine else 2.1, mine])
	_minimap.dots = dots
	_minimap.queue_redraw()


func _apply_ui_scale(v: float) -> void:
	_ui_scale = clampf(v, UI_SCALE_MIN, UI_SCALE_MAX)
	get_window().content_scale_factor = _ui_scale # 2D only: the 3D city keeps full resolution
	var cfg: ConfigFile = ConfigFile.new()
	cfg.load(SETTINGS_PATH)
	cfg.set_value("ui", "scale", _ui_scale)
	if cfg.save(SETTINGS_PATH) != OK:
		_menu_panel.set_status("Не удалось сохранить масштаб. Он действует до выхода.")


func _load_ui_scale() -> void:
	var cfg: ConfigFile = ConfigFile.new()
	if cfg.load(SETTINGS_PATH) == OK:
		_ui_scale = clampf(float(cfg.get_value("ui", "scale", UI_SCALE_DEFAULT)), UI_SCALE_MIN, UI_SCALE_MAX)
	get_window().content_scale_factor = _ui_scale


func set_regions(view: Node, rhud: Node) -> void:
	_region_view = view
	_regions_hud = rhud
	view.connect("snapshot_applied", _on_region_snapshot)


func _regions_active() -> bool:
	return _region_view != null and bool(_region_view.call("is_active"))


# The first regions snapshot arrives after the session started: hand the screen to the regions HUD.
func _on_region_snapshot() -> void:
	if _menu_panel.visible:
		return
	if _game_ui.visible or not bool(_regions_hud.call("is_open")):
		_game_ui.visible = false
		_view.call("set_ui_blocked", true)
		_regions_hud.call("set_open", true)
		_region_view.call("set_ui_blocked", false)


func _show_menu(show: bool) -> void:
	var in_game: bool = _in_game()
	var opened: bool = show or not in_game
	var audio: Node = get_tree().get_first_node_in_group("game_audio")
	if audio != null:
		audio.call("set_menu_open", opened)
	if opened:
		_toggle_journal(false)
		if in_game and _net.get("is_solo") and not _net.get("is_paused"):
			_paused_by_menu = true
			_net.call("request_toggle_pause")
		_menu_panel.open(in_game)
	else:
		_menu_panel.hide()
		if _paused_by_menu and _net.get("is_solo") and _net.get("is_paused"):
			_net.call("request_toggle_pause")
		_paused_by_menu = false
		if not (_view.get("snapshot") as Dictionary).is_empty():
			_refresh_goals()
	var regions: bool = _regions_active()
	_game_ui.visible = not opened and not regions
	_view.call("set_ui_blocked", opened or regions)
	if _region_view != null:
		_region_view.call("set_ui_blocked", opened or not regions)
		_regions_hud.call("set_open", not opened and regions)
	if not opened and not regions:
		_refresh_banner(true)


func _in_game() -> bool:
	return _net != null and int(_net.get("local_player_id")) >= 0


# ---------------------------------------------------------------- events

func _on_connection_status(text: String, _connected: bool, _hosting: bool, _player_id: int) -> void:
	if _in_game():
		_show_menu(false)
		return
	if not _menu_panel.visible or _menu_panel.in_session():
		_reset_hud()
		_show_menu(true)
	_menu_panel.set_status(text)


func _reset_hud() -> void:
	_paused_by_menu = false
	_last_event_seq = 0
	_goal_index = 0
	_goal_collapsed = false
	_goal_panel.hide()
	_banner_district = -1
	_banner.hide()
	_info_panel.hide()
	_toast_ttl = 0
	_toast_lbl.hide()
	_case_btn.hide()
	_heat_btn.set_pressed_no_signal(false)
	_tab = "farm"
	_rebuild_build_bar()
	for child in _journal_col.get_children():
		if child != _journal_empty:
			_journal_col.remove_child(child)
			child.queue_free()
	_journal_empty.show()
	_journal_unread = 0
	_journal_alert = false
	_toggle_journal(false)


func _on_match_restarted() -> void:
	_reset_hud()
	_show_menu(false)
	_push_message("Новая партия", GOLD)


func _on_mode_changed(mode: String, type_id: String) -> void:
	if mode == "build" or mode == "dig":
		var tab: String = _tab_of(type_id) if mode == "build" else "tunnel"
		if tab != _tab:
			_tab = tab
			_rebuild_build_bar()
	_refresh_cards()
	_refresh_hint()


func _on_layer_changed(under: bool) -> void:
	_tab = "tunnel" if under else "farm"
	_under_btn.text = "На улицу  Tab" if under else "Подполье  Tab"
	_heat_btn.visible = not under
	_refresh_banner(true)
	_update_minimap()
	_rebuild_build_bar()
	_refresh_hint()
	_refresh_info()


func _submit(action: String, payload: Dictionary) -> void:
	if _net != null:
		_net.call("submit_intent", action, payload)


func _input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	var key: Key = event.keycode
	var typing: Control = get_viewport().gui_get_focus_owner()
	if typing is LineEdit and typing.is_visible_in_tree() and key != KEY_ESCAPE: # a name is being typed, not a hotkey
		return
	if _menu_panel.visible:
		if key == KEY_ESCAPE:
			_menu_panel.back()
			get_viewport().set_input_as_handled()
		return
	if not _in_game():
		return
	if _regions_active():
		if key == KEY_ESCAPE:
			if bool(_regions_hud.call("close_overlays")):
				get_viewport().set_input_as_handled()
				return
			if str(_region_view.get("mode")) in ["select", "found"] and (_region_view.get("selected_tile") as Vector2i).x < 0:
				_show_menu(true)
				get_viewport().set_input_as_handled()
			return # RegionView cancels the tool, then the selection
		if key == KEY_SPACE:
			if bool((_region_view.get("snapshot") as Dictionary).get("time_control", false)):
				_net.call("request_toggle_pause")
			get_viewport().set_input_as_handled()
		elif bool(_regions_hud.call("handle_key", key)):
			get_viewport().set_input_as_handled()
		return
	if _journal_panel.visible:
		if key == KEY_J or key == KEY_ESCAPE:
			_toggle_journal(false)
			get_viewport().set_input_as_handled()
		return
	if key == KEY_ESCAPE:
		if _view.get("mode") != "select" or _info_panel.visible:
			return # CityView cancels the active tool, then clears selection.
		_show_menu(true)
	elif key == KEY_X:
		_toggle_demolish()
	elif key == KEY_TAB:
		_view.call("set_underground", not _is_under())
	elif key == KEY_H and not _is_under():
		_heat_btn.button_pressed = not _heat_btn.button_pressed
	elif key == KEY_J:
		_toggle_journal(true)
	elif key == KEY_SPACE:
		if bool((_view.get("snapshot") as Dictionary).get("time_control", false)):
			_net.call("request_toggle_pause")
	else:
		var hot: int = HOTKEYS.find(key)
		var order: Array[String] = _current_order()
		if hot < 0 or hot >= order.size():
			return
		_toggle_tool(order[hot])
	get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if _toast_ttl > 0.0:
		_toast_ttl -= delta
		_toast_lbl.modulate.a = clampf(_toast_ttl, 0.0, 1.0)
		_toast_lbl.visible = _toast_ttl > 0.0 and _in_game() and not _menu_panel.visible
	if _game_ui.visible and _view.get("mode") in ["build", "dig"]:
		_refresh_hint()
	if _info_panel.visible and _game_ui.visible:
		_fit_info_panel()
	var rig: Node = get_node_or_null("../CameraRig")
	if rig != null and _compass != null:
		_compass.yaw = float(rig.get("_yaw"))
		_compass.queue_redraw()
	if _game_ui.visible:
		_refresh_banner()
	if _game_ui.visible and _minimap.tex != null and rig != null:
		var cam: Camera3D = get_viewport().get_camera_3d()
		if cam != null:
			var tile_size: float = float(_view.get("TILE"))
			_minimap.cam_tile = Vector2(rig.position.x, rig.position.z) / tile_size + _minimap.map_size * 0.5
			_minimap.yaw = float(rig.get("_yaw"))
			_minimap.update_camera(cam, float(_view.call("pick_y")), tile_size)


func _push_message(text: String, color: Color = TEXT_COLOR, urgent: bool = false, show_toast: bool = true) -> void:
	_journal_empty.hide()
	var row: PanelContainer = PanelContainer.new()
	var sb: StyleBoxFlat = _style(Color("#162f33"), HEAT_COLOR if urgent else BRASS_DARK, 0, 1, 0)
	sb.border_width_left = 3
	row.add_theme_stylebox_override("panel", sb)
	var line: HBoxContainer = HBoxContainer.new()
	line.add_theme_constant_override("separation", 12)
	row.add_child(line)
	var stamp: Label = _label(_clock_lbl.text, 15, MUTED)
	stamp.custom_minimum_size.x = 42
	line.add_child(stamp)
	var lbl: Label = _label(text, 16, color)
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(lbl)
	_journal_col.add_child(row)
	_journal_col.move_child(row, 0)
	if _journal_col.get_child_count() > MAX_JOURNAL + 1:
		var oldest: Node = _journal_col.get_child(-2)
		_journal_col.remove_child(oldest)
		oldest.queue_free()
	if not _journal_panel.visible:
		_journal_unread += 1
		_journal_alert = _journal_alert or urgent
		_refresh_journal_btn()
	if urgent and show_toast:
		_toast_lbl.text = text
		_toast_lbl.add_theme_color_override("font_color", color)
		_toast_lbl.visible = true
		_toast_ttl = TOAST_SEC


# ---------------------------------------------------------------- refresh from snapshot

static func _brief_money(value: int) -> String:
	if absi(value) >= 999950000:
		return "%.1f млрд" % (value / 1000000000.0)
	if absi(value) >= 999950:
		return "%.1f млн" % (value / 1000000.0)
	if absi(value) >= 100000:
		return "%.1f тыс." % (value / 1000.0)
	return _fmt_money(value)


func _refresh() -> void:
	var snap: Dictionary = _view.get("snapshot")
	var me: Dictionary = _view.call("my_player")
	if me.is_empty():
		return
	var money: int = int(me.get("money", 0))
	_money_lbl.text = "$ " + _brief_money(money)
	_money_lbl.tooltip_text = "Чистые деньги   $%s\nНа строительство, грузовики и зарплаты." % _fmt_money(money)
	_money_lbl.add_theme_color_override("font_color", Color(0.97, 0.9, 0.7) if money >= 0 else Color(1.0, 0.45, 0.38))
	var dirty: int = int(me.get("dirty", 0))
	_dirty_column.visible = dirty > 0 or int(me.get("dirty_min", 0)) > 0 or _is_under()
	_dirty_lbl.text = "$ %s" % _brief_money(dirty)
	_dirty_lbl.tooltip_text = "В подполье $%s. За минуту поступило $%d, отмыто $%d.\nИми платят за туннели, цеха и взятки. На стройку наверху — только отмытые: включите «Отмывание» в магазине." % [_fmt_money(dirty), int(me.get("dirty_min", 0)), int(me.get("laundered_min", 0))]
	var income: int = int(me.get("income_min", 0))
	var upkeep: int = int(me.get("upkeep_min", 0))
	var wages: int = int(me.get("wages_min", 0))
	var washed: int = int(me.get("laundered_min", 0))
	var net: int = income + washed - upkeep - wages
	_flow_lbl.text = "%s$%s" % ["+" if net >= 0 else "−", _brief_money(absi(net))]
	_flow_lbl.add_theme_color_override("font_color", BAR_GOOD.lerp(TEXT_COLOR, 0.3) if net >= 0 else BAR_BAD)
	_flow_lbl.tooltip_text = "За последнюю минуту:\nпродажи +%d\nотмыто +%d\nсодержание зданий и грузовиков −%d\nзарплаты рабочим −%d" % [income, washed, upkeep, wages]
	_trucks_lbl.text = "%d/%d" % [int(me.get("trucks_idle", 0)), int(me.get("trucks_total", 0))]
	_trucks_lbl.tooltip_text = "Свободно %d из %d грузовиков" % [int(me.get("trucks_idle", 0)), int(me.get("trucks_total", 0))]
	_truck_btn.text = "+ $%d" % _data.bal_i("truck_cost")
	var at_limit: bool = int(me.get("trucks_total", 0)) >= _data.bal_i("max_trucks")
	_truck_btn.disabled = at_limit or money < _data.bal_i("truck_cost")
	_truck_btn.tooltip_text = "Достигнут предел грузовиков" if at_limit else ("Не хватает чистых денег" if _truck_btn.disabled else "Купить грузовик")
	_refresh_cases(me.get("cases", []))
	var code: String = str(_net.get("room_code"))
	_room_btn.visible = code != ""
	_room_btn.text = "Код  %s  ·  %d/4" % [code, int(snap.get("humans", 1))]

	var tick_rate: int = maxi(1, int(snap.get("tick_rate", 10)))
	var secs: int = floori(float(int(snap.get("tick", 0))) / float(tick_rate))
	var hour: float = float(snap.get("hour", 0.0))
	_day_lbl.text = "День %d · %s" % [int(snap.get("day", 1)), PHASE_NAMES.get(str(snap.get("phase", "day")), "")]
	_clock_lbl.text = "%02d:%02d" % [floori(hour), floori(fmod(hour, 1.0) * 60.0)]
	_clock_lbl.tooltip_text = "Время в городе. Утром и днём лучше берут консервы, вечером — газировку и сигары, ночью пьют, а полиция видит меньше. Партия идёт %s" % ("%02d:%02d" % [floori(float(secs) / 60.0), secs % 60])
	_rebuild_speed_buttons(snap.get("sim_speeds", []))
	var time_control: bool = bool(snap.get("time_control", false))
	var paused: bool = bool(snap.get("is_paused", false))
	var speed: int = int(snap.get("sim_speed", 1))
	for s in _speed_buttons.keys():
		var b: Button = _speed_buttons[s]
		b.disabled = not time_control
		var on: bool = (paused and s == 0) or (not paused and s == speed)
		b.set_pressed_no_signal(on)
	_speed_box.visible = time_control
	_menu_panel.set_votes(int(snap.get("rematch_votes", 0)), int(snap.get("humans", 1)))

	for e_var in me.get("events", []):
		var e: Dictionary = e_var
		if int(e.get("seq", 0)) > _last_event_seq:
			_last_event_seq = int(e["seq"])
			var kind: String = str(e.get("kind", ""))
			var investigation: bool = kind in ["case_check", "case_search"]
			if investigation:
				_toast_ttl = 0.0
				_toast_lbl.hide()
			_push_message(_event_text(e), _event_color(kind), investigation or kind in ["case_rumors", "raid"], not investigation or not _case_btn.visible)
	_refresh_cards()
	_refresh_info()
	_refresh_goals()
	if _game_ui.visible:
		_refresh_banner(true)
	_update_minimap()


func _event_color(kind: String) -> Color:
	match kind:
		"case_check", "case_search", "raid":
			return BAR_BAD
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
			return "%s: судья подписывает ордер на «%s» — %d с! Облава заберёт цеха из папки. Сожгите их, наймите адвоката или купите судью" % [dname, bname, int(params.get("sec", 0))]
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
	_hint_lbl.visible = mode != "select"
	_hint_lbl.add_theme_color_override("font_color", TEXT_COLOR)
	match mode:
		"dig":
			_hint_lbl.text = "Протяните ЛКМ от люка или туннеля   ·   до $%d   ·   Esc отмена" % int(_view.get("dig_preview_cost"))
		"build":
			var type_id: String = str(_view.get("build_type"))
			var def: Dictionary = _data.building_def(type_id)
			var name: String = str(def.get("name", type_id))
			var price: String = "$%d" % int(def.get("cost", 0))
			if not under and in_map:
				price = "$%d с землёй" % int(_view.call("build_cost", type_id, tile))
			_hint_lbl.text = "%s   ·   %s   ·   R поворот   ·   Esc отмена" % [name, price]
		"demolish":
			_hint_lbl.text = "ЛКМ сожжёт помещение со всем товаром   ·   Esc отмена" if under else "ЛКМ снесёт здание и вернёт %d%% цены   ·   Esc отмена" % roundi(_data.bal_f("demolish_refund_ratio") * 100.0)
			_hint_lbl.add_theme_color_override("font_color", BAR_BAD)
	if reason != "" and in_map and mode in ["build", "dig"]:
		_hint_lbl.text = reason.left(1).to_upper() + reason.substr(1) + "   ·   Esc отмена"
		_hint_lbl.add_theme_color_override("font_color", BAR_BAD)


# ---------------------------------------------------------------- info panel

func _refresh_info() -> void:
	var tile: Vector2i = _view.get("selected_tile")
	var map: Object = _view.get("map")
	if not _in_game() or map == null or not map.call("in_bounds", tile):
		_info_panel.visible = false
		return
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
	_ui_begin("district_%d" % index)
	_ui_text("[color=%s]%s[/color] · [color=%s]%s[/color] · жителей %d" % [_hex(MUTED), str(t.get("name", type_id)), _hex(_tier_color(tier).lerp(TEXT_COLOR, 0.25)), _tier_name(tier), int(d.get("pop", 0))])

	var heat: float = float(d.get("my_heat", 0.0))
	var case: Dictionary = d.get("my_case", {})
	var stage: int = int(case.get("stage", 0))
	if heat >= 1.0 or stage > 0 or bool(_view.get("underworld")) or _is_under():
		_ui_header("Полиция ×%.1f" % float(t.get("police", 1.0)))
		_ui_bar("Жар", heat / 100.0, HEAT_COLOR, "%d · %s" % [roundi(heat), CASE_NAMES[stage] if stage > 0 else "тихо"], _heat_tooltip())
		_case_ui(index, case)

	_ui_header("Основные потребности")
	var sat: Dictionary = d.get("satisfaction", {})
	var demand: Dictionary = d.get("demand_per_min", {})
	for g_var in d.get("basic", []):
		var g: String = str(g_var)
		var s: float = float(sat.get(g, 0.0))
		_ui_bar(_good_name(g), s, _need_color(s), "%d%% · %d/мин" % [roundi(s * 100.0), roundi(float(demand.get(g, 0.0)))], "Нужно для жизни и роста. Продают: %s" % _sellers_of(g))
	if not (d.get("luxury", []) as Array).is_empty():
		_ui_header("Роскошь")
	for g_var2 in d.get("luxury", []):
		var g2: String = str(g_var2)
		var s2: float = float(sat.get(g2, 0.0))
		var tip: String = "Роскошь: не обязательна, но поднимает потолок населения и хорошо платит."
		if _data.is_illegal(g2):
			tip += " Продают в подполье. Заведения — " + _sellers_of(g2) + "."
		_ui_bar(_good_name(g2), s2, DIRTY_COLOR if _data.is_illegal(g2) else _good_color(g2), "%d%% · %d/мин" % [roundi(s2 * 100.0), roundi(float(demand.get(g2, 0.0)))], tip)

	_ui_header("Развитие района")
	var prog: float = float(d.get("tier_progress", 0.0))
	if tier < max_tier:
		var next_names: PackedStringArray = []
		for g3 in d.get("next_basic", []):
			next_names.append(_good_name(str(g3)).to_lower())
		_ui_bar("Рост", maxf(prog, 0.0), _tier_color(tier + 1), "%d%%" % roundi(maxf(prog, 0.0) * 100.0),
			"Держите основные потребности выше %d%%, и жители вырастут." % roundi(_data.pop_f("upgrade_satisfaction") * 100.0))
		_ui_text("[color=%s]Для уровня «%s» удовлетворяйте основные потребности на %d%%. Новый спрос — %s.[/color]" % [_hex(MUTED), _tier_name(tier + 1), roundi(_data.pop_f("upgrade_satisfaction") * 100.0), ", ".join(next_names)])
	elif max_tier < _data.tier_count() - 1:
		_ui_text("[color=%s]Предел района — «%s». Более состоятельные жители селятся ближе к центру.[/color]" % [_hex(MUTED), _tier_name(tier)])
	else:
		_ui_text("[color=%s]Жители достигли высшего уровня.[/color]" % _hex(BAR_GOOD))
	if prog < 0.0:
		_ui_bar("Упадок", -prog, BAR_BAD, "→ " + _tier_name(tier - 1), "Основного не хватает — жители беднеют.")

	_ui_header("Люди и влияние")
	var free_hands: int = int(d.get("labor", 0)) - int(d.get("employed", 0))
	_ui_text("Свободных рук [b]%d[/b] из %d · зарплата $%.1f/мин · земля $%d" % [free_hands, int(d.get("labor", 0)), float(d.get("wage", 0.0)), int(d.get("land_price", 0))])
	var infl: float = float(d.get("my_influence", 0.0))
	var mine: bool = bool(d.get("mine", false))
	_ui_bar("Ваше влияние", infl / 100.0, GOLD if mine else MUTED, ("%d%% · ваш" % roundi(infl) if mine else "%d%% / %d%%" % [roundi(infl), roundi(_data.bal_f("control_threshold"))]),
		"Растёт от ваших рабочих мест, лавок и продаж здесь. С %d%% район ваш: земля дешевле на %d%%." % [roundi(_data.bal_f("control_threshold")), roundi(_data.bal_f("control_land_discount") * 100.0)])

	var allowed: PackedStringArray = []
	for bt in _surface_order:
		if (_data.building_def(bt).get("allowed_district_types", []) as Array).has(type_id):
			allowed.append(str(_data.building_def(bt).get("name", bt)))
	_ui_header("Доступные постройки")
	_ui_text("[color=%s]%s[/color]" % [_hex(MUTED), ", ".join(allowed) if not allowed.is_empty() else "Строительство запрещено"])
	_ui_end()


func _heat_tooltip() -> String:
	return "Жар — сколько копы о вас знают в этом районе. Растёт от работающих самогонных аппаратов, продаж в подпольных барах, грузовиков с самогоном и отмывания сверх меры; ночью полиция видит меньше. Остывает сам.\n%d — слухи, %d — за вами следит детектив и собирает улики; по уликам придут инспектор и ордер." % [roundi(_data.bal_f("case_rumor_heat")), roundi(_data.bal_f("case_check_heat"))]


# What the police are doing in a district, and what you can do about it.
func _case_ui(district: int, case: Dictionary) -> void:
	var stage: int = int(case.get("stage", 0))
	var timer: int = int(case.get("timer", 0))
	var target: Dictionary = _view.call("building_by_id", int(case.get("target", -1)))
	var tname: String = str(_data.building_def(str(target.get("type", ""))).get("name", "здание"))
	match stage:
		1:
			_ui_text("[color=#ffc070]Слухи:[/color] копы присматриваются. Сбавьте обороты — жар сам остынет, а при %d появится детектив." % roundi(_data.bal_f("case_check_heat")))
		4:
			_ui_bar("Слежка", float(timer) / maxi(1, _data.bal_i("case_watch_sec")), BAR_MID, "улики %d" % roundi(float(case.get("evidence", 0.0))))
			_ui_text("Детектив следит за «%s»: всё, что работает в %d кл., попадёт в папку. Остановите цеха рядом или переждите ночь." % [tname, _data.bal_i("watch_radius")])
		2:
			_ui_bar("Проверка", float(timer) / maxi(1, _data.bal_i("case_check_sec")), BAR_MID, "ещё %d с" % timer)
			_ui_text("Инспектор у «%s». Остановите цеха в радиусе %d кл. до конца проверки или дайте взятку." % [tname, _data.bal_i("check_radius")])
			var cost: int = _data.bal_i("bribe_inspector")
			_ui_buttons([
				{"text": "Взятка инспектору $%d" % cost, "cb": func() -> void: _submit("bribe", {"district": district}), "color": DIRTY_COLOR, "disabled": int(_view.call("my_player").get("dirty", 0)) < cost, "tooltip": "Платится грязными деньгами"},
				{"text": "Показать", "cb": func() -> void: _select_building(target)},
			])
		3:
			_ui_bar("Обыск", float(timer) / maxi(1, _data.bal_i("case_search_sec")), BAR_BAD, "через %d с" % timer)
			_ui_text("Ордер на «%s». Облава заберёт цеха из папки (%d) — сожгите их или подкупите судью. Здание опечатают, часть денег изымут." % [tname, (case.get("file", []) as Array).size()])
			var cost2: int = _data.bal_i("bribe_judge")
			_ui_buttons([
				{"text": "Купить судью $%d" % cost2, "cb": func() -> void: _submit("bribe", {"district": district}), "color": DIRTY_COLOR, "disabled": int(_view.call("my_player").get("dirty", 0)) < cost2, "tooltip": "Платится грязными деньгами"},
				{"text": "В туннели", "cb": func() -> void:
					_view.call("set_underground", true)
					_view.call("focus_tile", Vector2i(int(target.get("x", 0)), int(target.get("y", 0)))), "color": HEAT_COLOR, "tooltip": "Спуститься в туннели у этого здания: остановите или сожгите помещения рядом"},
				{"text": "Показать", "cb": func() -> void: _select_building(target)},
			])


func _select_building(b: Dictionary) -> void:
	if b.is_empty():
		return
	var tile: Vector2i = Vector2i(int(b["x"]), int(b["y"]))
	_view.call("set_underground", b.has("layer"))
	_view.call("set_mode", "select", "")
	_view.call("focus_tile", tile)
	_view.call("select_tile", tile)


func _show_building(b: Dictionary) -> void:
	var type_id: String = str(b["type"])
	var def: Dictionary = _data.building_def(type_id)
	var mine: bool = int(b["owner"]) == int(_view.get("local_player_id"))
	_info_title.text = str(def.get("name", type_id))
	_ui_begin("building_%d" % int(b["id"]))
	if not mine:
		_ui_text("Владелец — игрок %d\n[color=%s]Сведения о работе здания скрыты.[/color]" % [int(b["owner"]) + 1, _hex(MUTED)])
		_ui_end()
		return

	for c_var in (_view.call("my_player") as Dictionary).get("cases", []):
		var c: Dictionary = c_var
		if int(c.get("target", -1)) == int(b["id"]):
			_ui_header("Полиция")
			_case_ui(int(c["district"]), c)

	_ui_text(_status_text(b, def))
	var tile: Vector2i = Vector2i(int(b["x"]), int(b["y"]))
	if not _data.is_storage(type_id) and int(b.get("sealed", 0)) <= 0:
		var under: bool = b.has("layer")
		_ui_buttons([{
			"text": "Запустить" if bool(b.get("paused", false)) else "Остановить",
			"tooltip": "Остановленный цех инспектор на проверке не найдёт" if under else "",
			"cb": func() -> void: _submit("toggle_under" if under else "toggle_building", {"x": tile.x, "y": tile.y}),
		}])
	_production_ui(b, def)
	var upkeep: float = float(def.get("upkeep_per_min", 0))
	if bool(b.get("paused", false)):
		upkeep *= _data.bal_f("paused_upkeep_factor")
	_ui_text("[color=%s]Содержание $%.1f/мин · зарплаты $%.1f/мин[/color]" % [_hex(MUTED), upkeep, float(b.get("wage_min", 0.0))])

	if float(def.get("launder_base_per_min", 0.0)) > 0.0:
		_launder_ui(b)
	_basement_ui(b)

	var specs: Array = []
	if b.has("layer"):
		specs.append({"text": "Сжечь", "color": HEAT_COLOR, "tooltip": "Уничтожить помещение со всем товаром: полиции нечего будет найти", "cb": func() -> void: _submit("burn_under", {"x": tile.x, "y": tile.y})})
	elif bool(def.get("demolishable", true)):
		specs.append({"text": "Снести (+$%d)" % roundi(float(def.get("cost", 0)) * _data.bal_f("demolish_refund_ratio")), "color": HEAT_COLOR, "cb": func() -> void: _submit("demolish", {"x": tile.x, "y": tile.y})})
	if not specs.is_empty():
		_ui_buttons(specs)
	_ui_end()


# Recipe, cycle, stock and crew as bars (shared by street buildings and basements).
func _production_ui(b: Dictionary, def: Dictionary) -> void:
	var recipe: Dictionary = def.get("recipe", {})
	if not recipe.is_empty():
		_ui_header("Производство")
		var inputs: Dictionary = recipe.get("inputs", {})
		var source: String = "" if inputs.is_empty() else _goods_list(inputs) + " → "
		_ui_text("%s%s за %d с" % [source, _goods_list(recipe.get("outputs", {})), roundi(float(recipe["cycle_sec"]))])
		var total: int = _data.seconds_to_ticks(float(recipe["cycle_sec"]))
		var frac: float = float(b.get("progress", 0)) / float(total) if bool(b.get("running", false)) else 0.0
		_ui_bar("Работа", frac, Color(0.55, 0.7, 0.95), "%d%%" % roundi(frac * 100.0))
	var sells: Array = def.get("sells", [])
	if not sells.is_empty():
		_ui_header("Продажи")
		var names: PackedStringArray = []
		for g in sells:
			names.append(_good_name(str(g)))
		_ui_text("%s · продано %d" % [", ".join(names), int(b.get("sold_total", 0))])
		var tile: Vector2i = Vector2i(int(b["x"]), int(b["y"]))
		var di: int = int((_view.get("map") as Object).call("district_at", tile))
		var d: Dictionary = _view.call("district_info", di)
		var sat: Dictionary = d.get("satisfaction", {})
		var show_heading: bool = true
		for good in sells:
			if not sat.has(good):
				continue
			if show_heading:
				_ui_header("Спрос обеспечен")
				show_heading = false
			var s: float = float(sat[good])
			_ui_bar(_good_name(str(good)), s, _need_color(s), "%d%%" % roundi(s * 100.0), "Обеспеченность района по всем заведениям")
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
		_ui_header("Занятость")
		_ui_bar("Рабочие", f, _need_color(f), "%d/%d" % [staff, need], "Нанимаются в ближайших районах. Неполная смена — работа медленнее.")


func _launder_ui(b: Dictionary) -> void:
	var tile: Vector2i = Vector2i(int(b["x"]), int(b["y"]))
	var level: int = int(b.get("launder", 0))
	var limit: int = int(b.get("launder_limit", 0))
	_ui_header("Отмывание")
	_ui_text("Безопасный предел $%d/мин · выручка $%d/мин\nСейчас $%d/мин · комиссия %d%%" % [limit, int(b.get("revenue_min", 0)), int(b.get("launder_rate", 0)), roundi(_data.bal_f("launder_fee") * 100.0)])
	_ui_buttons([
		{"text": "Выкл", "pressed": level == 0, "cb": func() -> void: _submit("set_launder", {"x": tile.x, "y": tile.y, "level": 0})},
		{"text": "В пределах", "pressed": level == 1, "cb": func() -> void: _submit("set_launder", {"x": tile.x, "y": tile.y, "level": 1}), "tooltip": "Безопасно: не больше, чем магазин правдоподобно зарабатывает"},
		{"text": "×%.0f (жар!)" % _data.bal_f("launder_over_factor"), "pressed": level == 2, "cb": func() -> void: _submit("set_launder", {"x": tile.x, "y": tile.y, "level": 2}), "color": HEAT_COLOR, "tooltip": "Быстрее, но каждый лишний доллар поднимает жар в районе"},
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
	var text: String = "Люк в сеть №%d. Здесь товар перегружают в грузовики." % (net + 1) if net >= 0 else "Выройте туннель под зданием, чтобы открыть люк на улицу."
	if not fronts.is_empty():
		text += " Вход для: %s." % ", ".join(fronts)
	_ui_text(text)
	_ui_buttons([{"text": "Спуститься в туннели    Tab", "color": DIRTY_COLOR, "cb": func() -> void:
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
				why2 = "нужен подпольный бар или тайник (на легальный склад не повезут)"
			return "[color=#ffb060]Склад забит: %s[/color] — %s" % [_good_name(good), why2]
		"no_workers":
			return "[color=#ff8a7a]Нет рабочих[/color] — рядом некого нанять. Стройте ближе к жилым районам и трущобам"
		"no_customers":
			return "[color=#ffd070]Нет покупателей[/color] — район насыщен «%s». Стройте магазины в других районах" % _good_name(good)
		"not_needed":
			return "[color=#ffd070]Здешним жителям «%s» не нужно[/color] — их уровень ещё не тот. Откройте магазин там, где этого хотят (кликните по домам)" % _good_name(good)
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
		lines.append("Откроется, когда у вас будет магазин у жителей «%s»" % _tier_name(need_tier - 1))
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
		lines.append("Под землёй, на вырытых клетках." + (" Вход — под вашим магазином: " + ", ".join(fronts) if not fronts.is_empty() else ""))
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
