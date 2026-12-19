extends CanvasLayer
# HUD of the «Регионы» mode: money and the region's building materials, people and hands per tier,
# the build bar (roads, homes, raw materials, workshops, town), the card of the selected building
# (house needs and manual upgrade, town hall level), founding the town and messages.
# Looks like the city HUD (it borrows its theme); shows only while a regions match runs.

const GameDataScript = preload("res://src/sim/game_data.gd")
const Regions = preload("res://src/sim/regions.gd")
const TraderScript = preload("res://src/sim/trader.gd")
const RoutesWindowScript = preload("res://src/client/ui/routes_window.gd")
const TutorialScript = preload("res://src/client/ui/tutorial.gd")
const GlyphScript = preload("res://src/client/ui/glyph.gd")
const IconFactoryScript = preload("res://src/client/ui/icon_factory.gd")
const StatsWindowScript = preload("res://src/client/ui/stats_window.gd")
const CaseBoardScript = preload("res://src/client/ui/case_board.gd")

const TEXT: Color = Color("#fff3df")
const MUTED: Color = Color("#b8cac5")
const GOLD: Color = Color("#f3cf87")
const INK: Color = Color("#0e2024")
const BRASS: Color = Color("#bca173")
const GOOD: Color = Color("#83e4bb")
const MID: Color = Color("#f2c366")
const BAD: Color = Color("#ff9984")
const MATERIALS: Array[String] = ["wood", "brick", "steel", "concrete", "glass"]
const TABS: Array[Dictionary] = [ # categories of the earlier build bar (kept for reference)
	{"id": "road", "name": "Дороги"},
	{"id": "home", "name": "Жильё"},
	{"id": "raw", "name": "Сырьё"},
	{"id": "factory", "name": "Мастерские"},
	{"id": "hall", "name": "Город"},
]
const HOTKEYS: Array[Key] = [KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9, KEY_0]

# The world drawn from region_view's ground texture: halls with their radii, the camera, region names.
# Used twice: the corner minimap and the full region map (M) where the start region is chosen.
class WorldMap:
	extends Control
	signal picked(tile: Vector2i)
	var view: Node = null
	var names: bool = false
	var hover_region: int = -1
	var font: Font = null
	var marks: Array = [] # routes screen: {"tile", "text", "town", "order"} (order 1, 2 = a chosen stop)
	var links: Array = [] # [tile, tile]

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		clip_contents = true

	func _fit() -> Rect2:
		var tex: Texture2D = view.get("ground_texture")
		if tex == null:
			return Rect2()
		var ts: Vector2 = tex.get_size()
		var k: float = minf(size.x / ts.x, size.y / ts.y)
		return Rect2((size - ts * k) * 0.5, ts * k)

	func _to_screen(r: Rect2, tile: Vector2) -> Vector2:
		var map: Object = view.get("map")
		return r.position + tile / Vector2(float(map.get("width")), float(map.get("height"))) * r.size

	func _to_tile(r: Rect2, p: Vector2) -> Vector2i:
		var map: Object = view.get("map")
		var f: Vector2 = (p - r.position) / r.size
		return Vector2i(floori(f.x * float(map.get("width"))), floori(f.y * float(map.get("height"))))

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color("#10262b"))
		var r: Rect2 = _fit()
		if r.size == Vector2.ZERO:
			return
		draw_texture_rect(view.get("ground_texture"), r, false)
		var map: Object = view.get("map")
		var k: float = r.size.x / float(map.get("width"))
		var me: int = int(view.get("local_player_id"))
		var colors: Array[Color] = [Color(0.85, 0.25, 0.2), Color(0.25, 0.5, 0.9), Color(0.3, 0.75, 0.35), Color(0.9, 0.75, 0.2)]
		if names and hover_region >= 0 and hover_region < (map.get("district_centers") as Array).size():
			var c0: Vector2 = _to_screen(r, Vector2((map.get("district_centers") as Array)[hover_region]))
			draw_circle(c0, 6.0, Color(1, 1, 1, 0.5))
		for h_var in view.get("halls"):
			var h: Dictionary = h_var
			var c: Vector2 = _to_screen(r, Vector2(float(h["cx"]), float(h["cy"])))
			var col: Color = colors[int(h["owner"]) % colors.size()]
			draw_arc(c, float(h["r_out"]) * k, 0, TAU, 40, Color(col, 0.9), 1.5)
			if int(h["owner"]) == me:
				draw_arc(c, float(h["r_in"]) * k, 0, TAU, 32, Color(1, 0.85, 0.45, 0.9), 1.2)
			draw_circle(c, maxf(2.5, 2.0 * k), col)
		for tc in (map.get("traders") if marks.is_empty() else []): # the neutral trader: a gold diamond
			var at: Vector2 = _to_screen(r, Vector2(tc))
			var s: float = 7.0 if names else 4.5
			draw_colored_polygon(PackedVector2Array([at + Vector2(0, -s - 1.5), at + Vector2(s + 1.5, 0), at + Vector2(0, s + 1.5), at + Vector2(-s - 1.5, 0)]), Color(0, 0, 0, 0.75))
			draw_colored_polygon(PackedVector2Array([at + Vector2(0, -s), at + Vector2(s, 0), at + Vector2(0, s), at + Vector2(-s, 0)]), Color("#e0b04a"))
			if names and font != null:
				draw_string_outline(font, at + Vector2(10, 5), "Купец", HORIZONTAL_ALIGNMENT_LEFT, -1, 14, 4, Color(0, 0, 0, 0.8))
				draw_string(font, at + Vector2(10, 5), "Купец", HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color("#f3cf87"))
		var cam: Vector2 = _to_screen(r, view.call("camera_tile"))
		if marks.is_empty():
			draw_arc(cam, 7.0, 0, TAU, 20, Color.WHITE, 2.0)
		if names and font != null:
			var centers: Array = map.get("district_centers")
			var labels: Array = map.get("district_names")
			if str(view.get("mode")) == "found": # the recommended town site of every region
				for site in map.get("town_sites"):
					var sp: Vector2 = _to_screen(r, Vector2(site))
					draw_circle(sp, 6.0, Color(0, 0, 0, 0.55))
					draw_circle(sp, 4.0, Color("#f3cf87"))
			for i in range(labels.size()):
				var p: Vector2 = _to_screen(r, Vector2(centers[i])) - Vector2(0, 14)
				var text: String = str(labels[i]).to_upper()
				var w: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x
				var col2: Color = Color("#f3cf87") if i == hover_region else Color(1, 0.95, 0.85, 0.85)
				draw_string_outline(font, p - Vector2(w * 0.5, -5), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, 4, Color(0, 0, 0, 0.8))
				draw_string(font, p - Vector2(w * 0.5, -5), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, col2)

		for l in links:
			var a: Vector2 = _to_screen(r, Vector2(l[0]))
			var b: Vector2 = _to_screen(r, Vector2(l[1]))
			draw_line(a, b, Color(0, 0, 0, 0.6), 6.0, true)
			draw_dashed_line(a, b, Color("#f3cf87"), 3.0, 10.0, true, true)
		for m in marks:
			var at2: Vector2 = _to_screen(r, Vector2(m["tile"]))
			var chosen: bool = int(m["order"]) > 0
			draw_circle(at2, 15.0 if chosen else 12.0, Color("#0c1c20"))
			draw_circle(at2, 12.0 if chosen else 9.0, Color("#f3cf87") if chosen else (Color("#7fd69a") if bool(m["town"]) else Color("#e0b04a")))
			draw_arc(at2, 15.0 if chosen else 12.0, 0, TAU, 28, Color("#fff1d5"), 2.0, true)
			if font != null:
				if chosen:
					draw_string(font, at2 + Vector2(-5, 6), str(m["order"]), HORIZONTAL_ALIGNMENT_LEFT, -1, 17, Color("#0c1c20"))
				var name: String = str(m["text"])
				draw_string_outline(font, at2 + Vector2(19, 6), name, HORIZONTAL_ALIGNMENT_LEFT, -1, 17, 5, Color(0, 0, 0, 0.85))
				draw_string(font, at2 + Vector2(19, 6), name, HORIZONTAL_ALIGNMENT_LEFT, -1, 17, Color("#fff1d5"))

	func _gui_input(event: InputEvent) -> void:
		var r: Rect2 = _fit()
		if r.size == Vector2.ZERO:
			return
		if event is InputEventMouseMotion:
			var t: Vector2i = _to_tile(r, (event as InputEventMouseMotion).position)
			var map: Object = view.get("map")
			var region: int = int(map.call("district_at", t)) if bool(map.call("in_bounds", t)) else -1
			if region != hover_region:
				hover_region = region
				queue_redraw()
		elif event is InputEventMouseButton and (event as InputEventMouseButton).pressed and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			var t2: Vector2i = _to_tile(r, (event as InputEventMouseButton).position)
			if bool((view.get("map") as Object).call("in_bounds", t2)):
				picked.emit(t2)
				accept_event()


var _view: Node = null
var _net: Node = null
var _hud: Node = null
var _data: GameDataScript = null
var _root: Control = null
var _open: bool = false
var _tab: String = "home"
const GROUP_ORDER: Array[String] = ["home", "hall", "raw", "factory"]
const FAV_SLOTS: int = 8
const DEFAULT_FAVS: Array[String] = ["road", "warehouse", "house", "market", "", "", "", ""]
const SETTINGS_PATH: String = "user://ui_settings.cfg"
var _bar_mode: String = "build" # "build" | "transport"
var _favs: Array[String] = []
var _fav_btns: Array[Button] = []
var _tool_btns: Dictionary = {} # tool -> Button
var _mode_btns: Dictionary = {} # "build" / "transport" -> Button
var _rot_btn: Button
var _hint_row: HBoxContainer
var _popup: PanelContainer # a chain's buildings, opened above its card (like the screenshot's flyout)
var _popup_row: HBoxContainer
var _popup_chain: String = ""
var _pop_cards: Dictionary = {} # type -> Button

var _money: Label
var _flow: Label
var _total_people: Label
var _region_lbl: Label
var _mats_row: HBoxContainer
var _tiers_row: HBoxContainer
var _top_key: String = ""
var _tier_tabs_row: HBoxContainer
var _tier_tab: int = 0
var _icons: IconFactoryScript = null
var _notes: VBoxContainer
var _region_box: VBoxContainer
var _region_key: String = ""
var _speed_box: HBoxContainer
var _clock: Label
var _room_btn: Button
var _sun_btn: Button
var _speed_btns: Dictionary = {}
var _tabs_row: HBoxContainer
var _cards_row: HBoxContainer
var _cards: Dictionary = {} # key -> Button
var _order: Array[String] = []
var _hint: Label
var _found: PanelContainer
var _found_lbl: Label
var _info: PanelContainer
var _info_col: VBoxContainer
var _toast: Label
var _toast_ttl: float = 0.0
var _last_seq: int = 0
var _info_key: String = ""
var _minimap: WorldMap
var _map_panel: PanelContainer
var _big_map: WorldMap
var _map_side: Label
var _map_title: Label
var _cards_unlocked: int = -1
var _locked_note: Label
var _asked_start: bool = false
var _stats: StatsWindowScript
var _routes_win: RoutesWindowScript
# «Регионы» MVP: dirty money, heat and police cases, the match goal (left panel).
var _left: PanelContainer
var _dirty: Label
var _heat_lbl: Label
var _tutorial: TutorialScript = null
var _pulsing: Button = null # the button the current step of the tutorial points at
var _cases_box: VBoxContainer
var _board: Control # case_board.gd: «Красная нить»
var _cases_key: String = ""
var _cases_open: bool = false
const HEAT_SOURCES: Dictionary = {
	"still": "самогонные аппараты и чаны", "sales": "продажи в подпольных барах", "trucks": "грузовики со спиртным",
	"launder": "отмывание сверх меры", "crate": "подброшенный ящик",
}
const CASE_STAGES: Array[String] = ["тихо", "слухи", "проверка", "ордер", "слежка"]


func setup(view: Node, hud: Node) -> void:
	_view = view
	_hud = hud
	layer = 9
	_net = get_node_or_null("/root/NetService")
	_data = GameDataScript.new()
	_data.load_all(GameDataScript.MODE_REGIONS)
	_icons = IconFactoryScript.new()
	add_child(_icons)
	_icons.setup(_data)
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if hud != null and hud.has_method("_make_theme"):
		_root.theme = hud.call("_make_theme")
	add_child(_root)
	_build_top()
	_build_bar()
	_build_info()
	_build_found()
	_build_maps()
	_stats = StatsWindowScript.new()
	_root.add_child(_stats)
	_stats.setup(self, _view, _net, _data)
	_routes_win = RoutesWindowScript.new()
	_root.add_child(_routes_win)
	_routes_win.setup(self, _view, _net, _data)
	_board = CaseBoardScript.new()
	_root.add_child(_board)
	_board.setup(self, _view, _data)
	_toast = _label("", 19, GOLD) # kept for the found banner hint; messages go to the notes column
	_toast.visible = false
	_root.add_child(_toast)
	_notes = VBoxContainer.new()
	_notes.position = Vector2(14, 120)
	_notes.custom_minimum_size.x = 330
	_notes.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_notes.add_theme_constant_override("separation", 6)
	_root.add_child(_notes)
	_root.visible = false
	view.connect("snapshot_applied", _refresh)
	view.connect("selection_changed", _on_selection)
	view.connect("mode_changed", _on_mode)
	view.connect("world_built", func() -> void: # a new match on a new map: choose the start again
		_asked_start = false
		_region_key = "")
	view.connect("layer_changed", _on_layer)
	if _net != null:
		_net.connect("command_rejected", func(reason: String) -> void:
			if _open:
				show_toast("Отказ: " + reason, BAD))


func set_open(on: bool) -> void:
	_open = on
	_root.visible = on and bool(_view.call("is_active"))


func is_open() -> bool:
	return _root.visible


# ---------------------------------------------------------------- widgets

func _style(bg: Color, border: Color) -> StyleBoxFlat:
	var sb: StyleBoxFlat = StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(3)
	sb.set_content_margin_all(9)
	sb.shadow_color = Color(0, 0, 0, 0.35)
	sb.shadow_size = 5
	return sb


func _panel() -> PanelContainer:
	var p: PanelContainer = PanelContainer.new()
	p.add_theme_stylebox_override("panel", _style(Color(INK, 0.95), BRASS))
	return p


func _label(text: String, size: int = 15, color: Color = TEXT) -> Label:
	var l: Label = Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l


func _title(text: String, size: int = 20) -> Label:
	var l: Label = _label(text, size, GOLD)
	var f: Variant = _hud.get("_font_title") if _hud != null else null
	if f is Font:
		l.add_theme_font_override("font", f)
	return l


func _button(text: String, cb: Callable, size: int = 15) -> Button:
	var b: Button = Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size.y = 32
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.add_theme_font_size_override("font_size", size)
	b.pressed.connect(cb)
	return b


func _bar(frac: float) -> ProgressBar:
	var pb: ProgressBar = ProgressBar.new()
	pb.min_value = 0.0
	pb.max_value = 1.0
	pb.value = clampf(frac, 0.0, 1.0)
	pb.show_percentage = false
	pb.custom_minimum_size = Vector2(120, 10)
	pb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var bg: StyleBoxFlat = _style(Color("#08171b"), Color("#36494b"))
	bg.set_content_margin_all(0)
	bg.shadow_size = 0
	var fill: StyleBoxFlat = bg.duplicate()
	fill.bg_color = GOOD if frac >= 0.75 else (MID if frac >= 0.4 else BAD)
	pb.add_theme_stylebox_override("background", bg)
	pb.add_theme_stylebox_override("fill", fill)
	return pb


func _glyph(kind: String, key: String, color: Color, side: float = 22.0) -> Control:
	var g: Control = GlyphScript.new()
	return g.call("setup", kind, key, color, side)


func _good_glyph(good: String, side: float = 22.0) -> Control:
	return _glyph("good", good, _view.call("good_color", good) if bool(_view.call("is_active")) else _good_col(good), side)


func _good_col(good: String) -> Color:
	var c: Array = (_data.goods.get(good, {}) as Dictionary).get("color", [0.8, 0.8, 0.8])
	return Color(float(c[0]), float(c[1]), float(c[2]))


func _tier_col(tier: int) -> Color:
	var c: Array = _data.region_tier(tier).get("color", [0.8, 0.7, 0.5])
	return Color(float(c[0]), float(c[1]), float(c[2]))


func _clickable(c: Control, cb: Callable) -> void:
	c.mouse_filter = Control.MOUSE_FILTER_STOP
	c.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	c.gui_input.connect(func(e: InputEvent) -> void:
		if e is InputEventMouseButton and (e as InputEventMouseButton).pressed and (e as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			cb.call())


# Three blocks along the top, like a city builder should: the treasury on the left, the region in the
# middle (its building materials and its people by tier), time and menus on the right.
func _build_top() -> void:
	var left: PanelContainer = _panel()
	left.position = Vector2(12, 10)
	_root.add_child(left)
	_left = left
	var lcol: VBoxContainer = VBoxContainer.new()
	lcol.add_theme_constant_override("separation", 0)
	left.add_child(lcol)
	var mrow: HBoxContainer = HBoxContainer.new()
	mrow.add_theme_constant_override("separation", 8)
	lcol.add_child(mrow)
	mrow.add_child(_glyph("money", "", GOLD, 26))
	_money = _label("0", 22, Color(0.97, 0.9, 0.7))
	mrow.add_child(_money)
	_flow = _label("", 16, GOOD)
	_flow.mouse_filter = Control.MOUSE_FILTER_STOP
	mrow.add_child(_flow)
	var prow: HBoxContainer = HBoxContainer.new()
	prow.add_theme_constant_override("separation", 8)
	lcol.add_child(prow)
	prow.add_child(_glyph("people", "", MUTED, 20))
	_total_people = _label("0", 16, MUTED)
	prow.add_child(_total_people)
	_clickable(mrow, func() -> void:
		open_stats(-1, "finance"))
	mrow.tooltip_text = "Казна и доход за минуту (налоги, магазины и купец минус содержание). Клик — финансы."
	var drow: HBoxContainer = HBoxContainer.new()
	drow.add_theme_constant_override("separation", 8)
	lcol.add_child(drow)
	drow.add_child(_glyph("money", "", Color("#c79bff"), 20))
	_dirty = _label("0", 16, Color("#c79bff"))
	drow.add_child(_dirty)
	_heat_lbl = _label("", 15, MUTED)
	drow.add_child(_heat_lbl)
	_clickable(drow, func() -> void:
		_cases_open = not _cases_open
		_cases_key = "")
	drow.tooltip_text = "Грязные деньги из подполья и жар полиции. Клик — дела полиции по регионам."
	_tutorial = TutorialScript.new()
	lcol.add_child(_tutorial)
	_tutorial.setup(_view, _label("", 16, GOLD))
	_cases_box = VBoxContainer.new()
	_cases_box.add_theme_constant_override("separation", 4)
	lcol.add_child(_cases_box)

	var mid: PanelContainer = _panel()
	mid.set_anchors_preset(Control.PRESET_CENTER_TOP)
	mid.grow_horizontal = Control.GROW_DIRECTION_BOTH
	mid.offset_top = 10
	_root.add_child(mid)
	var mcol: VBoxContainer = VBoxContainer.new()
	mcol.add_theme_constant_override("separation", 2)
	mid.add_child(mcol)
	_region_lbl = _title("", 18)
	_region_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	mcol.add_child(_region_lbl)
	var row: HBoxContainer = HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 16)
	mcol.add_child(row)
	_mats_row = HBoxContainer.new()
	_mats_row.add_theme_constant_override("separation", 12)
	row.add_child(_mats_row)
	var sep: ColorRect = ColorRect.new()
	sep.color = Color(BRASS, 0.5)
	sep.custom_minimum_size = Vector2(1, 24)
	row.add_child(sep)
	_tiers_row = HBoxContainer.new()
	_tiers_row.add_theme_constant_override("separation", 12)
	row.add_child(_tiers_row)
	_clickable(mid, func() -> void:
		open_stats(_focus_region()))

	var right: PanelContainer = _panel()
	right.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	right.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	right.offset_right = -12
	right.offset_top = 10
	_root.add_child(right)
	var rrow: HBoxContainer = HBoxContainer.new()
	rrow.add_theme_constant_override("separation", 6)
	right.add_child(rrow)
	_room_btn = _button("", func() -> void:
		DisplayServer.clipboard_set(str(_net.get("room_code")))
		show_toast("Код комнаты скопирован: " + str(_net.get("room_code"))), 14)
	_room_btn.tooltip_text = "Код приглашения: друзья вводят его в «Сетевая игра → Войти по коду». Клик — скопировать."
	rrow.add_child(_room_btn)
	_clock = _label("08:00", 18, TEXT)
	rrow.add_child(_clock)
	_sun_btn = _button("", _toggle_sun, 14)
	_sun_btn.toggle_mode = true
	rrow.add_child(_sun_btn)
	_speed_box = HBoxContainer.new()
	_speed_box.add_theme_constant_override("separation", 2)
	rrow.add_child(_speed_box)
	for sp in [0, 1, 2, 3]:
		var b: Button = _button("❚❚" if sp == 0 else "▶".repeat(sp), _on_speed.bind(int(sp)), 13)
		b.toggle_mode = true
		_speed_box.add_child(b)
		_speed_btns[sp] = b
	rrow.add_child(_button("Отчёт", func() -> void:
		open_stats(_focus_region()), 14))
	rrow.add_child(_button("Маршруты", open_routes, 14))
	rrow.add_child(_button("Карта", func() -> void: toggle_map(not _map_panel.visible), 14))
	rrow.add_child(_button("Меню", func() -> void: _hud.call("_show_menu", true), 14))


# Materials the town can use now (wood and bricks always; the rest once unlocked or in stock) and
# its people per tier. Rebuilt only when what is shown changes.
func _refresh_top(me: Dictionary, snap: Dictionary, region: int) -> void:
	var goods: Dictionary = _view.call("region_goods", region)
	var unlocked: int = int(_view.call("unlocked_tier"))
	var mats: Array[String] = []
	for g in MATERIALS:
		var from_tier: int = {"wood": 1, "brick": 1, "steel": 2, "concrete": 3, "glass": 3}[g]
		if from_tier <= unlocked or int(goods.get(g, 0)) > 0:
			mats.append(g)
	var counts: Array[int] = [0, 0, 0, 0]
	var residents: Array[float] = [0.0, 0.0, 0.0, 0.0]
	var short: Array[int] = [0, 0, 0, 0] # hands your buildings want but do not get, per tier
	var idle_bld: Array[int] = [0, 0, 0, 0]
	var me_id: int = int(_view.get("local_player_id"))
	for e_var0 in snap.get("buildings", []):
		var e0: Dictionary = e_var0
		if int(e0["owner"]) != me_id or bool(e0.get("paused", false)) or bool(e0.get("blueprint", false)):
			continue
		var d0: Dictionary = _data.building_def(str(e0.get("type", "")))
		var want: int = int(d0.get("workers", 0))
		if want > 0 and int(e0.get("staff", want)) < want:
			var wt: int = clampi(int(d0.get("workforce", 0)), 0, 3)
			short[wt] += want - int(e0.get("staff", 0))
			idle_bld[wt] += 1
	for e_var in snap.get("buildings", []):
		var e: Dictionary = e_var
		if int(e["owner"]) == me_id and e.has("tier"):
			var t: int = clampi(int(e["tier"]), 0, 3)
			counts[t] += 1
			residents[t] += float(e.get("residents", 0.0))
	var total: float = 0.0
	for r in residents:
		total += r
	_total_people.text = _money_str(roundi(total))
	var key: String = str(mats) + str(counts)
	if key != _top_key:
		_top_key = key
		for c in _mats_row.get_children():
			c.queue_free()
		for c2 in _tiers_row.get_children():
			c2.queue_free()
		for g2 in mats:
			var chip: HBoxContainer = HBoxContainer.new()
			chip.add_theme_constant_override("separation", 4)
			chip.add_child(_good_glyph(g2, 24))
			var l: Label = _label("0", 17)
			l.name = "N"
			chip.add_child(l)
			chip.set_meta("good", g2)
			chip.tooltip_text = "%s на складах региона" % str(_view.call("good_name", g2))
			chip.mouse_filter = Control.MOUSE_FILTER_PASS
			_mats_row.add_child(chip)
		for t2 in range(4):
			if counts[t2] == 0 and t2 > 0:
				continue
			var tchip: HBoxContainer = HBoxContainer.new()
			tchip.add_theme_constant_override("separation", 4)
			tchip.add_child(_glyph("tier", str(t2), _tier_col(t2), 24))
			var tl: Label = _label("0", 17)
			tl.name = "N"
			tchip.add_child(tl)
			tchip.set_meta("tier", t2)
			tchip.mouse_filter = Control.MOUSE_FILTER_PASS
			_tiers_row.add_child(tchip)
	for chip2 in _mats_row.get_children():
		var lbl: Label = chip2.get_node_or_null("N") as Label
		if lbl != null:
			lbl.text = str(int(goods.get(str(chip2.get_meta("good")), 0)))
	# Like Anno: the chip shows FREE hands of each tier (what you can still staff); hover for the rest.
	var wf: Array = me.get("workforce", [])
	for tchip2 in _tiers_row.get_children():
		var t3: int = int(tchip2.get_meta("tier"))
		var tl2: Label = tchip2.get_node_or_null("N") as Label
		var all_h: int = int(wf[t3][0]) if t3 < wf.size() else 0
		var used_h: int = int(wf[t3][1]) if t3 < wf.size() else 0
		var free_h: int = all_h - used_h
		var name_t: String = str(_data.region_tier(t3).get("name", ""))
		if tl2 != null:
			tl2.text = ("−%d" % short[t3]) if short[t3] > 0 else str(maxi(free_h, 0))
			tl2.add_theme_color_override("font_color", BAD if short[t3] > 0 else (MID if free_h <= 0 else GOOD))
		var tip: PackedStringArray = []
		tip.append("%s — свободные рабочие руки" % name_t)
		tip.append("")
		tip.append("Свободно:  %d" % maxi(free_h, 0))
		tip.append("Работают:  %d" % used_h)
		tip.append("Всего рук: %d" % all_h)
		if short[t3] > 0:
			tip.append("Не хватает: %d (простаивает зданий: %d)" % [short[t3], idle_bld[t3]])
		tip.append("")
		tip.append("Жителей в этом регионе: %d в %d домах" % [roundi(residents[t3]), counts[t3]])
		tip.append("Руки общие на все ваши регионы: каждый житель даёт %s руки." % str(_data.reg_f("workforce_per_resident")))
		if short[t3] > 0:
			tip.append("Стройте дома (%s) или поставьте лишнее здание на паузу." % name_t)
		elif free_h <= 0:
			tip.append("Свободных рук нет: следующему зданию этого уровня не хватит рабочих.")
		tchip2.tooltip_text = "\n".join(tip)


const NOON: float = 13.0


func _atmosphere() -> Node:
	return get_node_or_null("../Atmosphere")


# Light only: the sim clock keeps running, the sky stays at midday.
func _toggle_sun() -> void:
	var atmo: Node = _atmosphere()
	if atmo == null:
		return
	var frozen: bool = float(atmo.get("fixed_hour")) >= 0.0
	atmo.call("set_fixed_hour", -1.0 if frozen else NOON)
	_refresh_sun()


func _refresh_sun() -> void:
	var atmo: Node = _atmosphere()
	var frozen: bool = atmo != null and float(atmo.get("fixed_hour")) >= 0.0
	_sun_btn.text = "☀" if frozen else "◐"
	_sun_btn.set_pressed_no_signal(frozen)
	_sun_btn.tooltip_text = "Освещение: %s. Нажмите, чтобы %s.\nВлияет только на картинку: время в игре идёт." % [
		"всегда полдень" if frozen else "смена дня и ночи", "вернуть смену дня и ночи" if frozen else "оставить полдень"]


func _has_own_road() -> bool:
	var map: Object = _view.get("map")
	var list: PackedInt32Array = (_view.get("snapshot") as Dictionary).get("roads", PackedInt32Array())
	var me: int = int(_view.get("local_player_id"))
	for v in list:
		if (v & 7) == me:
			return true
	return false


func _on_speed(s: int) -> void:
	if s == 0:
		_net.call("request_toggle_pause")
		return
	_net.call("request_set_speed", s)
	if bool((_view.get("snapshot") as Dictionary).get("is_paused", false)):
		_net.call("request_toggle_pause")


func _on_selection(_t: Vector2i) -> void:
	_info_key = ""
	_refresh_info()


func _on_mode(_m: String, _b: String) -> void:
	_refresh_cards()
	_refresh_found()


# The build menu, bottom centre (like a city builder's): a top strip with tools (move, demolish on the
# left; copy, upgrade, planning on the right), four favourite slots on each side and the Build /
# Transport switch in the middle; below, every building of the chosen resident tier with its own
# 3D icon; at the bottom, one tab per tier you have reached.
func _build_bar() -> void:
	_load_favs()
	_hint_row = HBoxContainer.new()
	_hint_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_hint_row.add_theme_constant_override("separation", 10)
	_hint = _label("", 15, MUTED)
	_hint.add_theme_constant_override("outline_size", 6)
	_hint.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	_hint_row.add_child(_hint)
	_rot_btn = _icon_button("rotate", "Повернуть (R)", func() -> void: _view.call("rotate_build"), 36)
	_hint_row.add_child(_rot_btn)
	var p: PanelContainer = _panel()
	p.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	p.grow_horizontal = Control.GROW_DIRECTION_BOTH
	p.grow_vertical = Control.GROW_DIRECTION_BEGIN
	p.offset_bottom = -10
	_root.add_child(p)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	p.add_child(col)
	col.add_child(_hint_row) # what the active tool does, the rotate button, "build the plans"
	_tabs_row = HBoxContainer.new()
	_tabs_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_tabs_row.add_theme_constant_override("separation", 4)
	col.add_child(_tabs_row)
	for t in [["move", "Перенести здание"], ["demolish", "Снести (X): клик или рамка. Половина денег и материалов вернётся"]]:
		var tb: Button = _icon_button(str(t[0]), str(t[1]), _tool.bind(str(t[0])))
		tb.toggle_mode = true
		_tool_btns[str(t[0])] = tb
		_tabs_row.add_child(tb)
	_tabs_row.add_child(_gap(10))
	for i in range(FAV_SLOTS):
		if i == FAV_SLOTS / 2:
			_tabs_row.add_child(_gap(8))
			for m in [["build", "Строительство"], ["transport", "Транспорт"], ["mine", "Подполье (Tab): туннели и подпольные цеха"]]:
				var mb: Button = _icon_button(str(m[0]), str(m[1]), _switch_bar.bind(str(m[0])), 56)
				mb.toggle_mode = true
				_mode_btns[str(m[0])] = mb
				_tabs_row.add_child(mb)
			_tabs_row.add_child(_gap(8))
		var fb: Button = _fav_button(i)
		_fav_btns.append(fb)
		_tabs_row.add_child(fb)
	_tabs_row.add_child(_gap(10))
	for t2 in [["copy", "Скопировать: клик по зданию — строить такое же, рамка — копия квартала проектами"], ["upgrade", "Улучшить: дома, ратуша, а проекты — построить. Клик или рамка"], ["blueprint", "Планирование (B): здания, дороги и мини-ратуши ставятся бесплатно как проект. Построить: клик по проекту или инструмент «Улучшить»"]]:
		var tb2: Button = _icon_button(str(t2[0]), str(t2[1]), _tool.bind(str(t2[0])))
		tb2.toggle_mode = true
		_tool_btns[str(t2[0])] = tb2
		_tabs_row.add_child(tb2)
	_cards_row = HBoxContainer.new()
	_cards_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_cards_row.add_theme_constant_override("separation", 5)
	_cards_row.custom_minimum_size = Vector2(640, 92)
	col.add_child(_cards_row)
	_tier_tabs_row = HBoxContainer.new()
	_tier_tabs_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_tier_tabs_row.add_theme_constant_override("separation", 4)
	col.add_child(_tier_tabs_row)
	_rebuild_cards()


func _gap(w: float) -> Control:
	var c: Control = Control.new()
	c.custom_minimum_size.x = w
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


func _icon_button(icon: String, tip: String, cb: Callable, side: float = 44.0) -> Button:
	var b: Button = Button.new()
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(side, side)
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.tooltip_text = tip
	var path: String = "res://assets/icons/ui_%s.svg" % icon
	if GlyphScript.icon_texture(path) != null:
		b.icon = GlyphScript.icon_texture(path)
		b.expand_icon = true
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.add_theme_constant_override("icon_max_width", roundi(side * 0.62))
		b.add_theme_color_override("icon_normal_color", GOLD)
		b.add_theme_color_override("icon_hover_color", TEXT)
		b.add_theme_color_override("icon_pressed_color", INK)
		b.add_theme_color_override("icon_hover_pressed_color", INK)
	else:
		b.text = tip.substr(0, 1)
	b.pressed.connect(cb)
	return b


# ---------------------------------------------------------------- favourites

func _load_favs() -> void:
	_favs.clear()
	var cfg: ConfigFile = ConfigFile.new()
	var saved: Array = DEFAULT_FAVS
	if cfg.load(SETTINGS_PATH) == OK:
		saved = cfg.get_value("regions", "favorites", DEFAULT_FAVS)
	for i in range(FAV_SLOTS):
		var k: String = str(saved[i]) if i < saved.size() else ""
		_favs.append(k if k == "" or k == "road" or _data.buildings.has(k) else "")


func _save_favs() -> void:
	var cfg: ConfigFile = ConfigFile.new()
	cfg.load(SETTINGS_PATH)
	cfg.set_value("regions", "favorites", _favs)
	cfg.save(SETTINGS_PATH)


func _fav_button(i: int) -> Button:
	var b: Button = Button.new()
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(50, 50)
	b.toggle_mode = true
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.pressed.connect(func() -> void:
		if _favs[i] != "":
			_toggle(_favs[i])
		else:
			b.set_pressed_no_signal(false))
	b.gui_input.connect(func(e: InputEvent) -> void:
		if e is InputEventMouseButton and (e as InputEventMouseButton).pressed and (e as InputEventMouseButton).button_index == MOUSE_BUTTON_RIGHT:
			_favs[i] = ""
			_save_favs()
			_refresh_favs())
	var tr: TextureRect = TextureRect.new()
	tr.name = "Icon"
	tr.set_anchors_preset(Control.PRESET_FULL_RECT)
	tr.offset_left = 4
	tr.offset_top = 4
	tr.offset_right = -4
	tr.offset_bottom = -4
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(tr)
	_fav_btns_refresh_one(b, i)
	return b


func _fav_btns_refresh_one(b: Button, i: int) -> void:
	var key: String = _favs[i] if i < _favs.size() else ""
	var tr: TextureRect = b.get_node("Icon") as TextureRect
	if key == "":
		tr.texture = null
		b.text = "+"
		b.modulate = Color(1, 1, 1, 0.45)
		b.tooltip_text = "Пустой слот. ПКМ по постройке внизу — закрепить её здесь."
		return
	b.text = ""
	b.modulate = Color.WHITE
	tr.texture = _icons.icon(key)
	var def: Dictionary = _data.building_def(key)
	var locked: bool = key != "road" and int(def.get("unlock_tier", 1)) > (int(_view.call("unlocked_tier")) if bool(_view.call("is_active")) else 1)
	b.disabled = locked
	b.tooltip_text = ("Дорога" if key == "road" else str(def.get("name", key))) + ("\n(ещё закрыто)" if locked else "") + "\nПКМ — убрать из слота"


func _refresh_favs() -> void:
	for i in range(_fav_btns.size()):
		_fav_btns_refresh_one(_fav_btns[i], i)
	_refresh_cards()


func _pin(key: String) -> void:
	if _favs.has(key):
		return
	var slot: int = _favs.find("")
	if slot < 0:
		show_toast("Все слоты заняты: ПКМ по слоту освобождает его.", MID)
		return
	_favs[slot] = key
	_save_favs()
	_refresh_favs()


# ---------------------------------------------------------------- tools and the main row

func _tool(t: String) -> void:
	var mode: String = str(_view.get("mode"))
	if t == "blueprint":
		_view.set("planning", not bool(_view.get("planning")))
		_refresh_cards()
		return
	_view.call("set_mode", "select" if mode == t else t, "")


func _switch_bar(m: String) -> void:
	_bar_mode = m
	_view.call("set_underground", m == "mine")
	_rebuild_cards()


# Tab (or the view) went down or up: the bar follows.
func _on_layer(under: bool) -> void:
	if under and _bar_mode != "mine":
		_bar_mode = "mine"
	elif not under and _bar_mode == "mine":
		_bar_mode = "build"
	_info_key = ""
	_rebuild_cards()


func _group_of(type_id: String) -> String:
	return str(_data.building_def(type_id).get("group", ""))


func _choose_tab(id: String) -> void:
	_tab = id
	_rebuild_cards()


func _choose_tier(t: int) -> void:
	_tier_tab = t
	_rebuild_cards()


func _rebuild_cards() -> void:
	for c in _cards_row.get_children():
		c.queue_free()
	for c2 in _tier_tabs_row.get_children():
		c2.queue_free()
	_cards.clear()
	_order.clear()
	for m in _mode_btns.keys():
		(_mode_btns[m] as Button).set_pressed_no_signal(m == _bar_mode)
	var unlocked: int = int(_view.call("unlocked_tier")) if bool(_view.call("is_active")) else 1
	_cards_unlocked = unlocked
	_tier_tab = clampi(_tier_tab, 0, unlocked - 1)
	_close_popup()
	if _bar_mode == "transport":
		_order.append_array(["truck", "trucks", "routes", "train", "ship"])
	elif _bar_mode == "mine":
		_order.append("dig")
		_order.append_array(_data.under_rooms())
	else:
		if _tier_tab == 0:
			_order.append("road") # roads belong to the very first set
		for g in GROUP_ORDER:
			for type_id in _data.buildings.keys():
				var def: Dictionary = _data.buildings[type_id]
				if not bool(def.get("buildable", true)) or _data.is_basement(str(type_id)) or _group_of(str(type_id)) != g:
					continue
				var chain: String = str(def.get("chain", ""))
				if chain != "" and _chain_members(chain).size() > 1:
					# a production chain is one card that opens its buildings; it sits in the tab of its first building
					if _chain_tier(chain) == _tier_tab and not _order.has("group:" + chain):
						_order.append("group:" + chain)
					continue
				if int(def.get("unlock_tier", 1)) - 1 != _tier_tab: # each tier tab holds that tier's buildings
					continue
				_order.append(str(type_id))
		for t in range(unlocked):
			var tb: Button = Button.new()
			tb.toggle_mode = true
			tb.focus_mode = Control.FOCUS_NONE
			tb.custom_minimum_size = Vector2(120, 30)
			tb.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			tb.set_pressed_no_signal(t == _tier_tab)
			tb.pressed.connect(_choose_tier.bind(t))
			var hb: HBoxContainer = HBoxContainer.new()
			hb.set_anchors_preset(Control.PRESET_FULL_RECT)
			hb.alignment = BoxContainer.ALIGNMENT_CENTER
			hb.add_theme_constant_override("separation", 5)
			hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
			tb.add_child(hb)
			var gl: Control = _glyph("tier", str(t), INK if t == _tier_tab else _tier_col(t), 20)
			gl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			hb.add_child(gl)
			var nl: Label = _label(str(_data.region_tier(t).get("name", "")), 14, INK if t == _tier_tab else TEXT)
			nl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			hb.add_child(nl)
			_tier_tabs_row.add_child(tb)
	_tier_tabs_row.visible = _tier_tabs_row.get_child_count() > 0
	for i in range(_order.size()):
		var key: String = _order[i]
		var b2: Button = _card(key, i)
		_cards_row.add_child(b2)
		_cards[key] = b2
	_refresh_favs()


func _chain_members(chain: String) -> Array[String]:
	var out: Array[String] = []
	for type_id in _data.buildings.keys():
		var def: Dictionary = _data.buildings[type_id]
		if str(def.get("chain", "")) == chain and bool(def.get("buildable", true)) and not _data.is_basement(str(type_id)):
			out.append(str(type_id))
	out.sort_custom(func(a: String, b: String) -> bool:
		var ia: bool = ((_data.building_def(a).get("recipe", {}) as Dictionary).get("inputs", {}) as Dictionary).is_empty()
		var ib: bool = ((_data.building_def(b).get("recipe", {}) as Dictionary).get("inputs", {}) as Dictionary).is_empty()
		return ia and not ib) # raw material first, then the workshop
	return out


func _chain_tier(chain: String) -> int:
	var t: int = 99
	for m in _chain_members(chain):
		t = mini(t, int(_data.building_def(m).get("unlock_tier", 1)) - 1)
	return t


func _open_group(chain: String, card: Button) -> void:
	if _popup_chain == chain:
		_close_popup()
		return
	_close_popup()
	_popup_chain = chain
	if _popup == null:
		_popup = _panel()
		_popup.mouse_filter = Control.MOUSE_FILTER_STOP
		_root.add_child(_popup)
		_popup_row = HBoxContainer.new()
		_popup_row.add_theme_constant_override("separation", 5)
		_popup.add_child(_popup_row)
	var unlocked: int = int(_view.call("unlocked_tier"))
	var i: int = 0
	for m in _chain_members(chain):
		if int(_data.building_def(m).get("unlock_tier", 1)) > unlocked:
			continue
		var b: Button = _card(m, i)
		_popup_row.add_child(b)
		_pop_cards[m] = b
		i += 1
	_popup.visible = true
	_popup.reset_size()
	_place_popup.call_deferred(card)
	_refresh_cards()


func _place_popup(card: Button) -> void:
	if _popup == null or not is_instance_valid(card):
		return
	_popup.reset_size()
	var x: float = card.global_position.x + card.size.x * 0.5 - _popup.size.x * 0.5
	var y: float = card.global_position.y - _popup.size.y - 6.0 # right over its own card
	x = clampf(x, 8.0, _root.size.x - _popup.size.x - 8.0)
	_popup.position = Vector2(x, y)
	_popup.move_to_front()


func _close_popup() -> void:
	_popup_chain = ""
	_pop_cards.clear()
	if _popup == null:
		return
	for c in _popup_row.get_children():
		_popup_row.remove_child(c)
		c.queue_free()
	_popup.visible = false


# A card: hotkey, the building's own icon, its name and price (money and material glyphs).
# Right click pins it to a free favourite slot.
func _card(key: String, index: int) -> Button:
	var b: Button = Button.new()
	b.toggle_mode = true
	b.focus_mode = Control.FOCUS_NONE
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.custom_minimum_size = Vector2(76, 92)
	var chosen: StyleBoxFlat = _style(Color("#30524e"), GOLD) # selected card stays dark: its price must read
	chosen.set_border_width_all(2)
	chosen.border_width_bottom = 4
	chosen.set_content_margin_all(2)
	b.add_theme_stylebox_override("pressed", chosen)
	b.add_theme_stylebox_override("hover_pressed", chosen)
	b.pressed.connect(_toggle.bind(key))
	b.gui_input.connect(func(e: InputEvent) -> void:
		if e is InputEventMouseButton and (e as InputEventMouseButton).pressed and (e as InputEventMouseButton).button_index == MOUSE_BUTTON_RIGHT and (key == "road" or _data.buildings.has(key)):
			_pin(key))
	var col: VBoxContainer = VBoxContainer.new()
	col.set_anchors_preset(Control.PRESET_FULL_RECT)
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	col.add_theme_constant_override("separation", 0)
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(col)
	var tr: TextureRect = TextureRect.new()
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tr.custom_minimum_size = Vector2(52, 44)
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(tr)
	var price: HBoxContainer = HBoxContainer.new()
	price.alignment = BoxContainer.ALIGNMENT_CENTER
	price.add_theme_constant_override("separation", 2)
	price.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var name: String
	if key.begins_with("group:"): # a chain: its product's icon and an arrow, the buildings open above
		var chain: String = key.trim_prefix("group:")
		var gl: Control = _good_glyph(chain, 40)
		gl.custom_minimum_size = Vector2(52, 44)
		gl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		col.remove_child(tr)
		tr.queue_free()
		col.add_child(gl)
		name = str((_data.goods.get(chain, {}) as Dictionary).get("name", chain))
		price.add_child(_label("▲ %d" % _chain_members(chain).size(), 13, GOLD))
		var arrow: Label = _label("▲", 11, GOLD)
		arrow.position = Vector2(62, 2)
		arrow.mouse_filter = Control.MOUSE_FILTER_IGNORE
		b.add_child(arrow)
	match key:
		"road":
			tr.texture = _icons.icon("road")
			name = "Дорога"
			price.add_child(_label("$%d/кл." % _data.reg_i("road_cost"), 13, GOLD))
		"truck":
			tr.texture = _icons.icon("truck")
			name = "Грузовик"
			price.add_child(_label("$%d" % _data.bal_i("truck_cost"), 13, GOLD))
		"routes":
			tr.texture = GlyphScript.icon_texture("res://assets/icons/ui_map.svg")
			name = "Маршруты"
			price.add_child(_label("T", 13, GOLD))
		"trucks":
			tr.texture = _icons.icon("truck")
			name = "Выбрать"
			price.add_child(_label("свой ▶", 13, GOLD))
		"dig":
			tr.texture = _icons.icon("dig")
			name = "Рыть"
			price.add_child(_label("$%d/кл." % _data.bal_i("dig_cost_per_tile"), 13, GOLD))
		"train", "ship":
			var path: String = "res://assets/icons/ui_%s.svg" % ("train" if key == "train" else "transport")
			tr.texture = GlyphScript.icon_texture(path)
			tr.modulate = Color(1, 1, 1, 0.4)
			name = "Поезд" if key == "train" else "Корабль"
			price.add_child(_label("скоро", 13, MUTED))
			b.disabled = true
		_:
			if key.begins_with("group:"):
				pass
			else:
				_fill_building_card(key, tr, price)
				name = str(_data.building_def(key).get("short", _data.building_def(key).get("name", key)))
	var nl: Label = _label(name, 14)
	nl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	nl.clip_text = true
	nl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(nl)
	col.add_child(price)
	var hot: Label = _label(str(index + 1) if index < 9 else "0", 12, GOLD)
	hot.position = Vector2(5, 2)
	hot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(hot)
	return b


func _fill_building_card(key: String, tr: TextureRect, price: HBoxContainer) -> void:
	var def: Dictionary = _data.building_def(key)
	tr.texture = _icons.icon(key)
	price.add_child(_label("$%d" % int(def.get("cost", 0)), 13, GOLD))
	var mats: Dictionary = def.get("materials", {})
	for g in mats.keys():
		var gg: Control = _good_glyph(str(g), 14)
		gg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		price.add_child(gg)
		price.add_child(_label(str(roundi(float(mats[g]))), 13))


func _toggle(key: String) -> void:
	var mode: String = str(_view.get("mode"))
	if key.begins_with("group:"):
		_open_group(key.trim_prefix("group:"), _cards.get(key, null))
		return
	if _pop_cards.has(key):
		_close_popup()
	if key == "truck":
		_view.call("send", "buy_truck", {})
	elif key == "trucks":
		_view.call("next_truck")
	elif key == "routes":
		open_routes()
		_refresh_cards()
	elif key == "dig":
		_view.call("set_mode", "select" if mode == "dig" else "dig", "")
	elif key == "road":
		_view.call("set_mode", "select" if mode == "road" else "road", "")
	elif key == "demolish":
		_view.call("set_mode", "select" if mode == "demolish" else "demolish", "")
	elif mode == "build" and str(_view.get("build_type")) == key:
		_view.call("set_mode", "select", "")
	else:
		_view.call("set_mode", "build", key)


func _mat_text(mats: Dictionary) -> String:
	var parts: PackedStringArray = []
	for g in mats.keys():
		parts.append("%d %s" % [roundi(float(mats[g])), str(_view.call("good_name", str(g))).to_lower()])
	return ", ".join(parts)


func _refresh_cards() -> void:
	if not is_instance_valid(_view) or not bool(_view.call("is_active")):
		return
	var mode: String = str(_view.get("mode"))
	var bt: String = str(_view.get("build_type"))
	for t in _tool_btns.keys():
		(_tool_btns[t] as Button).set_pressed_no_signal(bool(_view.get("planning")) if t == "blueprint" else mode == t)
	for i in range(_fav_btns.size()):
		var k: String = _favs[i]
		_fav_btns[i].set_pressed_no_signal(k != "" and ((k == "road" and mode == "road") or (mode == "build" and bt == k)))
	for i2 in range(_order.size()):
		var key: String = _order[i2]
		var b: Button = _cards[key]
		if key.begins_with("group:"):
			var chain: String = key.trim_prefix("group:")
			b.set_pressed_no_signal(_popup_chain == chain or (mode == "build" and _chain_members(chain).has(bt)))
			var names: PackedStringArray = []
			for m in _chain_members(chain):
				names.append(str(_data.building_def(m).get("name", m)))
			b.tooltip_text = "%s: %s\nКлик — открыть постройки цепочки." % [str(_view.call("good_name", chain)), " → ".join(names)]
			continue
		if key == "road":
			b.set_pressed_no_signal(mode == "road")
			b.tooltip_text = "Дорога: зажмите и тяните, строится углом. Мост через реку — $%d за клетку." % _data.reg_i("bridge_cost")
			continue
		if key == "dig":
			b.set_pressed_no_signal(mode == "dig")
			b.tooltip_text = "Рыть туннель: зажмите и тяните. Начать можно только из-под квадрата 2×2 из своих домов, дальше — от своих туннелей. $%d за клетку, сначала платятся грязные." % _data.bal_i("dig_cost_per_tile")
			continue
		if not _data.buildings.has(key):
			if key == "truck":
				b.tooltip_text = "Купить грузовик ($%d). Сейчас %d из %d." % [_data.bal_i("truck_cost"), int((_view.call("my_player") as Dictionary).get("trucks_total", 0)), _data.bal_i("max_trucks")]
			else:
				b.tooltip_text = "Поезда и корабли появятся позже."
			continue
		var def: Dictionary = _data.building_def(key)
		var tip: String = "%s\n%s" % [str(def.get("name", key)), str(def.get("description", ""))]
		if _data.is_basement(key):
			tip += "\nСтавится на вырытые клетки. Платится сначала грязными."
			if float(def.get("heat_per_min", 0.0)) > 0.0:
				tip += "\nПахнет: поднимает жар в регионе, пока работает."
		if def.has("recipe"):
			var r: Dictionary = def["recipe"]
			tip += "\n%s → %s за %d с" % [_mat_text(r.get("inputs", {})) if not (r.get("inputs", {}) as Dictionary).is_empty() else "—", _mat_text(r.get("outputs", {})), int(r.get("cycle_sec", 0))]
		if int(def.get("workers", 0)) > 0:
			tip += "\nРаботают: %d (%s)" % [int(def["workers"]), str(_data.region_tier(int(def.get("workforce", 0))).get("name", ""))]
		tip += "\n\nПКМ — закрепить в слоте сверху."
		b.tooltip_text = tip
		b.set_pressed_no_signal(mode == "build" and bt == key)
	for k2 in _pop_cards.keys():
		(_pop_cards[k2] as Button).set_pressed_no_signal(mode == "build" and bt == k2)
		(_pop_cards[k2] as Button).tooltip_text = str(_data.building_def(k2).get("name", k2)) + "\n" + str(_data.building_def(k2).get("description", "")) + "\n\nПКМ — закрепить в слоте сверху."


func _build_info() -> void:
	_info = _panel()
	_info.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_info.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_info.offset_top = 70
	_info.offset_right = -12
	_info.custom_minimum_size.x = 340
	_info.visible = false
	_root.add_child(_info)
	_info_col = VBoxContainer.new()
	_info_col.add_theme_constant_override("separation", 6)
	_info.add_child(_info_col)


func _build_found() -> void:
	_found = _panel()
	_found.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_found.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_found.offset_top = 84
	_found.visible = false
	_root.add_child(_found)
	var col: VBoxContainer = VBoxContainer.new()
	_found.add_child(col)
	col.add_child(_title("Основайте город", 24))
	_found_lbl = _label("", 16)
	_found_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_found_lbl.custom_minimum_size.x = 560
	col.add_child(_found_lbl)


func _build_maps() -> void:
	# Bottom left: the region under the camera (what grows and lies there), then the minimap.
	var mp: PanelContainer = _panel()
	mp.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	mp.grow_vertical = Control.GROW_DIRECTION_BEGIN
	mp.offset_left = 12
	mp.offset_bottom = -10
	_root.add_child(mp)
	var mcol: VBoxContainer = VBoxContainer.new()
	mcol.add_theme_constant_override("separation", 6)
	mp.add_child(mcol)
	_region_box = VBoxContainer.new()
	_region_box.add_theme_constant_override("separation", 3)
	mcol.add_child(_region_box)
	_minimap = WorldMap.new()
	_minimap.view = _view
	_minimap.custom_minimum_size = Vector2(200, 180)
	_minimap.tooltip_text = "Клик — перелететь туда. M — карта регионов."
	_minimap.picked.connect(func(t: Vector2i) -> void: _view.call("focus_tile", t))
	mcol.add_child(_minimap)
	_map_panel = _panel()
	_map_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	_map_panel.offset_left = 60
	_map_panel.offset_right = -60
	_map_panel.offset_top = 70
	_map_panel.offset_bottom = -20
	_map_panel.visible = false
	_root.add_child(_map_panel)
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 14)
	_map_panel.add_child(row)
	_big_map = WorldMap.new()
	_big_map.view = _view
	_big_map.names = true
	_big_map.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_big_map.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_big_map.font = _root.theme.default_font if _root.theme != null else null
	_big_map.picked.connect(_on_map_pick)
	row.add_child(_big_map)
	var side: VBoxContainer = VBoxContainer.new()
	side.custom_minimum_size.x = 330
	side.add_theme_constant_override("separation", 8)
	row.add_child(side)
	_map_title = _title("Карта регионов", 24)
	side.add_child(_map_title)
	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	side.add_child(scroll)
	_map_side = _label("", 15)
	_map_side.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_map_side.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_map_side)
	side.add_child(_button("Закрыть  M", func() -> void: toggle_map(false)))
	_big_map.gui_input.connect(func(_e: InputEvent) -> void: _refresh_map_side())


func toggle_map(on: bool) -> void:
	if _map_panel.visible != on:
		get_tree().call_group("game_audio", "play_cue", "ui.open" if on else "ui.close")
	_map_panel.visible = on
	if on:
		_big_map.queue_redraw()
		_refresh_map_side()


func _on_map_pick(tile: Vector2i) -> void:
	var founding: bool = str(_view.get("mode")) == "found"
	var map: Object = _view.get("map")
	var region: int = int(map.call("district_at", tile))
	if founding and region >= 0: # fly to open ground with clay and ore around it
		tile = (map.get("town_sites") as Array)[region]
	_view.call("focus_tile", tile)
	toggle_map(false)
	if founding:
		show_toast("Здесь удобное место для ратуши: рядом глина и руда. Можно выбрать и любое другое.")


# Every region: its minerals, its rare crops and whose towns stand there; the hovered one first.
func _refresh_map_side() -> void:
	var map: Object = _view.get("map")
	if map == null:
		return
	var founding: bool = str(_view.get("mode")) == "found"
	_map_title.text = "Выберите регион для старта" if founding else "Карта регионов  №%d" % int(map.get("world_seed"))
	var names: Array = map.get("district_names")
	var deps: Array = map.get("region_deposits")
	var res: Array = map.get("region_resources")
	var towns: Dictionary = {}
	for h_var in _view.get("halls"):
		var h: Dictionary = h_var
		var reg: int = int(map.call("district_at", Vector2i(roundi(float(h["cx"])), roundi(float(h["cy"])))))
		towns[reg] = str(towns.get(reg, "")) + ("" if str(towns.get(reg, "")) == "" else ", ") + ("вы" if int(h["owner"]) == int(_view.get("local_player_id")) else "игрок %d" % (int(h["owner"]) + 1))
	var lines: PackedStringArray = []
	if founding:
		lines.append("Кликните по региону — камера перелетит туда, и вы поставите ратушу. Карта каждый раз новая (эта — №%d), а регионы равны: одинаково земли и залежей. Глина, лес и зерно есть везде; чего в регионе нет, то есть у соседа.\n" % int(map.get("world_seed")))
	# A new, smaller map (match settings, rematch) can leave the hover on a region that no longer exists.
	var count: int = mini(names.size(), mini(deps.size(), res.size()))
	var hover: int = _big_map.hover_region if _big_map.hover_region < count else -1
	var order: Array[int] = []
	if hover >= 0:
		order.append(hover)
	for i in range(count):
		if i != hover:
			order.append(i)
	for i2 in order:
		var dn: PackedStringArray = []
		for d in deps[i2]:
			if str(d) != "clay":
				dn.append(str(((_data.regions.get("deposits", {}) as Dictionary).get(d, {}) as Dictionary).get("name", d)).to_lower())
		var rn: PackedStringArray = []
		for r in res[i2]:
			rn.append(str(((_data.regions.get("resources", {}) as Dictionary).get(r, {}) as Dictionary).get("name", r)).to_lower())
		var line: String = ("▶ " if i2 == hover else "") + str(names[i2])
		var extra: PackedStringArray = []
		if not dn.is_empty():
			extra.append(", ".join(dn))
		if not rn.is_empty():
			extra.append("растут " + ", ".join(rn))
		if towns.has(i2):
			extra.append("города: " + str(towns[i2]))
		if not extra.is_empty():
			line += "\n    " + "; ".join(extra)
		lines.append(line)
	_map_side.text = "\n".join(lines)


# ---------------------------------------------------------------- statistics (stats_window.gd)

# region: whose town hall to show first (-1 = all towns); tab "" = the one open last.
func open_stats(region: int = -1, tab: String = "") -> void:
	toggle_map(false)
	_stats.open(region, tab)


# A note in the column on the left (newest on top), fading after a few seconds.
func show_toast(text: String, color: Color = GOLD) -> void:
	var p: PanelContainer = PanelContainer.new()
	var sb: StyleBoxFlat = _style(Color(INK, 0.9), Color(color, 0.8))
	sb.border_width_left = 3
	sb.set_content_margin_all(7)
	p.add_theme_stylebox_override("panel", sb)
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var l: Label = _label(text, 15, color)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = 310
	p.add_child(l)
	_notes.add_child(p)
	_notes.move_child(p, 0)
	p.set_meta("ttl", 7.0)
	while _notes.get_child_count() > 5:
		var old: Node = _notes.get_child(_notes.get_child_count() - 1)
		_notes.remove_child(old)
		old.queue_free()


# ---------------------------------------------------------------- refresh

static func _money_str(v: int) -> String:
	var s: String = str(absi(v))
	var out: String = ""
	while s.length() > 3:
		out = " " + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return ("-" if v < 0 else "") + s + out


func _focus_region() -> int:
	var sel: Vector2i = _view.get("selected_tile")
	var map: Object = _view.get("map")
	if sel.x >= 0:
		return int(map.call("district_at", sel))
	var hall: Dictionary = _view.call("my_hall")
	var cam: int = int(_view.call("camera_region"))
	if cam >= 0:
		return cam
	return int(map.call("district_at", Vector2i(int(hall.get("x", 0)), int(hall.get("y", 0))))) if not hall.is_empty() else -1


func _refresh() -> void:
	if _open and not _root.visible and bool(_view.call("is_active")):
		_root.visible = true
	if not _root.visible:
		return
	var snap: Dictionary = _view.get("snapshot")
	var me: Dictionary = _view.call("my_player")
	if me.is_empty():
		return
	var money: int = int(me.get("money", 0))
	_money.text = _money_str(money)
	_money.add_theme_color_override("font_color", Color(0.97, 0.9, 0.7) if money >= 0 else BAD)
	var flow: Dictionary = me.get("flow", {})
	var net: int = int(flow.get("net", 0))
	var rows: PackedStringArray = ["Баланс в минуту"]
	for part in [["taxes", "Налоги"], ["stores", "Магазины"], ["trade", "Торговля"], ["laundered", "Отмыто"], ["buildings", "Содержание зданий"], ["trucks", "Грузовики"]]:
		var v: int = int(flow.get(part[0], 0))
		if v != 0:
			rows.append("%s: %s$%d" % [str(part[1]), "+" if v > 0 else "−", absi(v)])
	if int(flow.get("once", 0)) > 0:
		rows.append("\nРазово, за минуту: стройка −$%d" % int(flow["once"]))
	_flow.tooltip_text = "\n".join(rows)
	_flow.text = "%s%d" % ["+" if net >= 0 else "−", absi(net)]
	_flow.add_theme_color_override("font_color", GOOD if net >= 0 else BAD)
	var region: int = _focus_region()
	var map: Object = _view.get("map")
	var names: Array = map.get("district_names")
	_region_lbl.text = str(names[region]).to_upper() if region >= 0 and region < names.size() else "—"
	_refresh_top(me, snap, region)
	_refresh_underworld(me, snap)
	_refresh_region_box(region)
	var code: String = str(_net.get("room_code")) if _net != null else ""
	_room_btn.visible = code != ""
	_room_btn.text = "Код  " + code
	var hour: float = float(snap.get("hour", 8.0))
	_clock.text = "%02d:%02d" % [floori(hour), floori(fmod(hour, 1.0) * 60.0)]
	_clock.tooltip_text = "Время в мире · день %d" % int(snap.get("day", 1))
	_refresh_sun()
	var tc: bool = bool(snap.get("time_control", false))
	_speed_box.visible = tc
	var paused: bool = bool(snap.get("is_paused", false))
	var speed: int = int(snap.get("sim_speed", 1))
	for s in _speed_btns.keys():
		(_speed_btns[s] as Button).set_pressed_no_signal((paused and s == 0) or (not paused and s == speed))
	for ev_var in me.get("events", []):
		var ev: Dictionary = ev_var
		if int(ev.get("seq", 0)) > _last_seq:
			_last_seq = int(ev["seq"])
			_event(ev)
	if int(_view.call("unlocked_tier")) != _cards_unlocked:
		_rebuild_cards()
	_refresh_cards()
	_refresh_found()
	_refresh_info()
	_minimap.queue_redraw()
	if _map_panel.visible:
		_big_map.queue_redraw()
	if not _asked_start and str(_view.get("mode")) == "found":
		_asked_start = true
		toggle_map(true)


# What the region under the camera offers: rare minerals and crops as glyphs (clay, wood, wheat,
# sheep and corn grow everywhere).
func _refresh_region_box(region: int) -> void:
	var key: String = str(region)
	if key == _region_key:
		return
	_region_key = key
	for c in _region_box.get_children():
		c.queue_free()
	var map: Object = _view.get("map")
	if region < 0:
		return
	_region_box.add_child(_title(str((map.get("district_names") as Array)[region]), 17))
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	_region_box.add_child(row)
	var dep_good: Dictionary = {"clay": "clay", "iron": "iron_ore", "coal": "coal", "stone": "stone", "sand": "sand"}
	for d in (map.get("region_deposits") as Array)[region]:
		var g: String = str(dep_good.get(str(d), str(d)))
		var gl: Control = _good_glyph(g, 22)
		gl.tooltip_text = "Залежь: " + str(((_data.regions.get("deposits", {}) as Dictionary).get(d, {}) as Dictionary).get("name", d))
		row.add_child(gl)
	for r in (map.get("region_resources") as Array)[region]:
		var gl2: Control = _good_glyph(str(r), 22)
		gl2.tooltip_text = "Растёт здесь: " + str(((_data.regions.get("resources", {}) as Dictionary).get(r, {}) as Dictionary).get("name", r))
		row.add_child(gl2)


func _event(ev: Dictionary) -> void:
	var p: Dictionary = ev.get("params", {})
	match str(ev.get("kind", "")):
		"town_founded":
			show_toast("Город основан: %s. Проложите дорогу от ратуши." % str(p.get("region", "")))
		"hall_upgraded":
			show_toast("Ратуша улучшена до уровня %d: радиусы шире." % int(p.get("level", 1)))
		"riot":
			show_toast("Бунт: %d дом(ов) без еды, одежды или рынка не платят налоги." % int(p.get("houses", 0)), BAD)
		"cargo_lost":
			show_toast("Груз пропал: %s ×%d" % [str(_view.call("good_name", str(p.get("good", "")))).to_lower(), int(p.get("amount", 0))], MID)
		"crate":
			show_toast("Анонимка: в «%s» (%s) кто-то подбросил ящик спиртного. Копы стали внимательнее к вам в этом регионе." % [_bname(str(p.get("building", ""))), str(p.get("district", ""))], BAD)
			_cases_open = true
		"crate_planted":
			show_toast("Ящик подброшен в «%s» (%s). Никто не знает, что это вы." % [_bname(str(p.get("building", ""))), str(p.get("district", ""))], GOOD)
		"goal":
			if bool(p.get("you", false)):
				show_toast("ЦЕЛЬ ДОСТИГНУТА: ратуша и казна как у короля города. Игра продолжается.", GOOD)
			else:
				show_toast("Игрок %d первым достиг цели партии." % (int(p.get("player", 0)) + 1), MID)
		"case_rumors":
			show_toast("%s: пошли слухи, копы присматриваются. Сбавьте обороты." % str(p.get("district", "")), MID)
		"case_dropped":
			show_toast("%s: слухи утихли." % str(p.get("district", "")), GOOD)
		"case_watch":
			show_toast("%s: за «%s» следит детектив. Всё, что работает в %d кл., попадёт в его папку. Остановите цеха или переждите ночь." % [str(p.get("district", "")), _bname(str(p.get("building", ""))), _data.bal_i("watch_radius")], MID)
			_cases_open = true
		"case_watch_over":
			show_toast("%s: детектив ушёл ни с чем." % str(p.get("district", "")), GOOD)
		"case_check_found":
			show_toast("%s: инспектор нашёл работающих цехов: %d. Улики растут — дело на доске." % [str(p.get("district", "")), int(p.get("rooms", 0))], BAD)
		"case_check":
			show_toast("%s: инспектор идёт с проверкой в «%s» — %d с. Остановите цеха рядом (%d кл.) или дайте взятку." % [str(p.get("district", "")), _bname(str(p.get("building", ""))), int(p.get("sec", 0)), _data.bal_i("check_radius")], BAD)
			_cases_open = true
		"case_check_clean":
			show_toast("%s: проверка ничего не нашла." % str(p.get("district", "")), GOOD)
		"case_search":
			show_toast("%s: судья подписывает ордер на «%s» — %d с! Облава заберёт цеха из папки. Откройте дело: адвокат, судья, подставной или сожгите цеха." % [str(p.get("district", "")), _bname(str(p.get("building", ""))), int(p.get("sec", 0))], BAD)
			_cases_open = true
		"case_search_clean":
			show_toast("%s: обыск ничего не нашёл." % str(p.get("district", "")), GOOD)
		"raid":
			show_toast("ОБЛАВА у «%s» (%s): потеряно помещений %d, туннели обвалены, изъято $%d грязных, штраф $%d." % [_bname(str(p.get("building", ""))), str(p.get("district", "")), int(p.get("rooms", 0)), int(p.get("seized", 0)), int(p.get("fine", 0))], BAD)
		"raid_news":
			show_toast("Газеты: облава федералов в регионе %s." % str(p.get("district", "")), MUTED)
		"bribed":
			show_toast("%s: взятка $%d сработала, дело притормозили." % [str(p.get("district", "")), int(p.get("cost", 0))], GOOD)
		"lawyer":
			show_toast("%s: адвокат выиграл %d с." % [str(p.get("district", "")), int(p.get("sec", 0))], GOOD)
		"scapegoat":
			show_toast("%s: подставной взял вину на себя — «%s» закрыт, штраф $%d. Дело закрыто." % [str(p.get("district", "")), _bname(str(p.get("building", ""))), int(p.get("fine", 0))], MID)


func _bname(type_id: String) -> String:
	return str(_data.building_def(type_id).get("name", type_id))


# The goal of the match, for the statistics window.
func goal_text() -> String:
	var me: Dictionary = _view.call("my_player")
	var g: Dictionary = me.get("goal", {})
	if g.is_empty():
		return "Свободная игра: цели нет."
	var winner: int = int((_view.get("snapshot") as Dictionary).get("winner", -1))
	var end: String = ""
	if winner >= 0:
		end = "  Победа ваша!" if winner == int(_view.get("local_player_id")) else "  Первым её достиг игрок %d." % (winner + 1)
	return "Цель матча: ратуша %d уровня (сейчас %d) и $%s чистыми (сейчас $%s).%s" % [int(g["need_level"]), int(g["hall_level"]), _money_str(int(g["need_money"])), _money_str(int(g["money"])), end]


# Dirty money, the hottest region, the goal; the list of police cases when opened (or when one is serious).
func _refresh_underworld(me: Dictionary, snap: Dictionary) -> void:
	_dirty.text = "%s грязных" % _money_str(int(me.get("dirty", 0)))
	var cases: Array = me.get("cases", [])
	var hottest: float = 0.0
	var serious: bool = false
	for c_var in cases:
		var c: Dictionary = c_var
		hottest = maxf(hottest, float(c.get("heat", 0.0)))
		serious = serious or int(c.get("stage", 0)) >= 2
	_heat_lbl.text = "· жар %d" % roundi(hottest) if hottest >= 1.0 else ""
	_heat_lbl.add_theme_color_override("font_color", BAD if hottest >= _data.bal_f("case_check_heat") else (MID if hottest >= _data.bal_f("case_rumor_heat") else MUTED))
	_tutorial.refresh()
	_routes_win.refresh()
	_board.call("update_cases", cases, int(me.get("dirty", 0)), int(me.get("money", 0)))
	var show: bool = (_cases_open or serious) and not cases.is_empty()
	var key: String = str(show) + str(cases) + str(me.get("dirty", 0))
	if key != _cases_key:
		_cases_key = key
		for ch in _cases_box.get_children():
			ch.queue_free()
		if show:
			for c2_var in cases:
				_case_row(c2_var as Dictionary, int(me.get("dirty", 0)))
		elif _cases_open:
			_cases_box.add_child(_label("Копы о вас ничего не знают.", 14, GOOD))
	_notes.position.y = _left.get_rect().end.y + 8.0


func _case_row(c: Dictionary, _dirty_cash: int) -> void:
	var stage: int = clampi(int(c.get("stage", 0)), 0, CASE_STAGES.size() - 1)
	var heat: float = float(c.get("heat", 0.0))
	var head: HBoxContainer = HBoxContainer.new()
	head.add_theme_constant_override("separation", 6)
	var nl: Label = _label(str(c.get("name", "")), 15, TEXT)
	nl.custom_minimum_size.x = 110
	head.add_child(nl)
	var bar: ProgressBar = _bar(heat / 100.0)
	bar.custom_minimum_size.x = 70
	head.add_child(bar)
	var st: String = CASE_STAGES[stage]
	if stage >= 2 and stage != 1:
		st += " · %d с" % int(c.get("timer", 0))
	head.add_child(_label("%d · %s" % [roundi(heat), st], 14, BAD if stage >= 2 else (MID if stage == 1 else MUTED)))
	_cases_box.add_child(head)
	var src: Dictionary = c.get("src", {})
	var parts: PackedStringArray = []
	var keys: Array = src.keys()
	keys.sort_custom(func(a: Variant, b: Variant) -> bool: return float(src[a]) > float(src[b]))
	for k in keys:
		if float(src[k]) >= 0.5:
			parts.append("%s +%d" % [str(HEAT_SOURCES.get(str(k), k)), roundi(float(src[k]))])
	if not parts.is_empty():
		var sl: Label = _label("Откуда жар за минуту: " + ", ".join(parts), 13, MUTED)
		sl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		sl.custom_minimum_size.x = 250
		_cases_box.add_child(sl)
	if stage >= 2:
		var files: int = (c.get("file", []) as Array).size()
		var btn: Button = _button("Дело: улики %d · в папке цехов %d  →" % [roundi(float(c.get("evidence", 0.0))), files], func() -> void: _board.call("open", int(c.get("district", -1))), 14)
		btn.tooltip_text = "Доска «Красная нить»: что копы знают и как выкрутиться"
		_cases_box.add_child(btn)


func _refresh_found() -> void:
	if not _root.visible:
		return
	var founding: bool = str(_view.get("mode")) == "found"
	_found.visible = founding
	if not founding:
		return
	var tile: Vector2i = _view.get("hovered_tile")
	var map: Object = _view.get("map")
	var lines: PackedStringArray = ["Кликните по суше, чтобы поставить ратушу. Золотое кольцо — где можно строить дома, светлое — заводы и поля. Радиусы соперников пересекаться не могут."]
	if map != null and bool(map.call("in_bounds", tile)):
		var region: int = int(map.call("district_at", tile))
		if region >= 0:
			var res: Array = (map.get("region_resources") as Array)[region]
			var deps: Array = (map.get("region_deposits") as Array)[region]
			var dn: PackedStringArray = []
			for d in deps:
				dn.append(str(((_data.regions.get("deposits", {}) as Dictionary).get(d, {}) as Dictionary).get("name", d)).to_lower())
			var rn: PackedStringArray = []
			for r in res:
				rn.append(str(((_data.regions.get("resources", {}) as Dictionary).get(r, {}) as Dictionary).get("name", r)).to_lower())
			lines.append("%s: залежи — %s%s" % [str((map.get("district_names") as Array)[region]), ", ".join(dn), ("; растут " + ", ".join(rn)) if not rn.is_empty() else ""])
		var why: String = str(_view.get("hover_block_reason"))
		if why != "":
			lines.append("[нельзя] " + why)
	_found_lbl.text = "\n".join(lines)


# The button a step of the tutorial is about: a card, a tool or a tab.
func _tutorial_button() -> Button:
	var key: String = _tutorial.target()
	if key.begins_with("tool:"):
		return _tool_btns.get(key.trim_prefix("tool:"), null)
	if key.begins_with("mode:"):
		return _mode_btns.get(key.trim_prefix("mode:"), null)
	if _cards.has(key):
		return _cards[key]
	if key == "truck":
		return _mode_btns.get("transport", null)
	return _mode_btns.get("build", null) if key != "" and _bar_mode != "build" else null


func _pulse() -> void:
	var b: Button = _tutorial_button()
	if _pulsing != null and is_instance_valid(_pulsing) and _pulsing != b:
		_pulsing.modulate = Color.WHITE
	_pulsing = b
	if b != null:
		var k: float = 0.5 + 0.5 * sin(float(Time.get_ticks_msec()) / 260.0)
		b.modulate = Color.WHITE.lerp(Color(1.75, 1.5, 0.95), k)


func _process(delta: float) -> void:
	_pulse()
	for n in _notes.get_children():
		var ttl: float = float(n.get_meta("ttl", 0.0)) - delta
		n.set_meta("ttl", ttl)
		(n as Control).modulate.a = clampf(ttl, 0.0, 1.0)
		if ttl <= 0.0:
			n.queue_free()
	if not _root.visible:
		return
	var mode: String = str(_view.get("mode"))
	var why: String = str(_view.get("hover_block_reason"))
	var cost: int = int(_view.get("hover_cost"))
	var text: String = ""
	match mode:
		"build":
			var def: Dictionary = _data.building_def(str(_view.get("build_type")))
			var planning: bool = bool(_view.get("planning"))
			text = "%s%s: %s" % ["Проект · " if planning else "", str(def.get("name", "")), ("нельзя — " + why) if why != "" else ("кликните или тяните, чтобы поставить проекты (бесплатно)." if planning else "кликните, чтобы построить ($%d), или тяните с зажатой ЛКМ. R — повернуть, ПКМ — отмена." % cost)]
		"road":
			var bricks: int = int(_view.get("hover_bricks"))
			var tunnel: String = (" + кирпич %d из хранилища — туннель через горы" % bricks) if bricks > 0 else ""
			text = ("Проект дороги: зажмите ЛКМ и тяните (бесплатно)." if bool(_view.get("planning")) and why == "" else "Дорога: " + ("нельзя — " + why if why != "" else "$%d%s. Зажмите ЛКМ и тяните." % [cost, tunnel]))
		"demolish":
			text = "Сжечь: кликните по своему подпольному помещению. ПКМ — отмена." if bool(_view.get("underground")) else "Снос: кликните или обведите рамкой. Рамка берёт только то, с чего начали. ПКМ — отмена."
		"dig":
			text = "Туннель: " + ("нельзя — " + why if why != "" else "$%d. Зажмите ЛКМ и тяните, отпустите — выроется." % cost)
		"crate":
			text = "Ящик: " + (why if why != "" else "кликните по зданию соперника.")
		"move":
			if int(_view.get("move_id")) < 0:
				text = "Перенос: " + (why if why != "" else "кликните по зданию, которое хотите перенести.")
			else:
				text = "Перенос: " + ("нельзя — " + why if why != "" else "кликните, куда поставить. R — повернуть, ПКМ — отмена.")
		"copy":
			text = "Копия: " + (why if why != "" else "кликните, чтобы строить такое же здание, или обведите квартал рамкой.")
		"stamp":
			text = "Копия квартала: " + ("нельзя — " + why if why != "" else "кликните, куда поставить проекты. ПКМ — отмена.")
		"upgrade":
			text = "Повышение: " + ("нельзя — " + why if why != "" and not why.begins_with("кликните") else (why if why != "" else "кликните или обведите рамкой: дома одного уровня или проекты."))
		"found":
			text = ""
			_refresh_found()
		_:
			text = "Грузовик выбран: кликните по дороге, складу или купцу. ПКМ — снять выбор." if int(_view.get("selected_truck")) >= 0 else ""
			if text == "" and bool(_view.get("planning")):
				var plans: String = str(_view.get("plan_text"))
				text = plans + " · построить — инструмент «Улучшить»" if plans != "" else "Планирование: ставьте здания и дороги бесплатно, рамкой копируйте кварталы. B — выйти."
			var me: Dictionary = _view.call("my_player")
			if bool(me.get("has_town", false)) and not _has_own_road():
				text = "Первый шаг: проложите дорогу от ратуши (карточка «Дорога», зажмите и тяните). Дорога может подходить к зданию с любой стороны."
	var drag: String = str(_view.get("drag_text"))
	if drag != "":
		text = drag + ("  ·  " + why if why != "" else "") + "  ·  отпустите — готово, ПКМ — отмена"
	_hint.text = text
	_hint.visible = text != ""
	_hint_row.visible = _hint.visible
	_rot_btn.visible = mode == "build" or (mode == "move" and int(_view.get("move_id")) >= 0)
	_hint.add_theme_color_override("font_color", BAD if why != "" and mode != "select" else MUTED)


# ---------------------------------------------------------------- selection card

func _clear_info() -> void:
	for c in _info_col.get_children():
		_info_col.remove_child(c)
		c.queue_free()


# The picked truck: what it does, its two slots and, where it stands, what can be loaded or traded.
func _truck_info(t: Dictionary) -> void:
	var id: int = int(t["id"])
	var manual: bool = t.has("slots")
	var at_store: bool = t.has("store")
	var at_trader: bool = t.has("trader")
	_info_col.add_child(_title("Грузовик", 22))
	var state: String = "Возит товары города сам." if not t.has("route") else "Работает на торговом маршруте. Ваш приказ снимет его с маршрута."
	if t.has("route"):
		pass
	elif at_trader:
		state = "Стоит у купца."
	elif at_store:
		state = "Стоит у хранилища города."
	elif manual:
		state = "Едет по вашему приказу." if str(t.get("phase", "")) != "" else "Ждёт приказа на дороге."
	var sl0: Label = _label(state, 16, GOLD)
	sl0.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info_col.add_child(sl0)
	var tip: Label = _label("Кликните по дороге, ратуше, складу или купцу, чтобы отправить его туда. ПКМ — снять выбор.", 14, MUTED)
	tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	if not at_store and not at_trader: # there the room is for the goods
		_info_col.add_child(tip)
	var go: HBoxContainer = HBoxContainer.new()
	go.add_theme_constant_override("separation", 6)
	go.add_child(_button("К купцу", func() -> void: _view.call("send_truck_to", "trader"), 14))
	go.add_child(_button("К хранилищу", func() -> void: _view.call("send_truck_to", "store"), 14))
	go.add_child(_button("Другой ▶", func() -> void: _view.call("next_truck"), 14))
	_info_col.add_child(go)
	if not manual:
		return
	var snap: Dictionary = _view.get("snapshot")
	var pays: Dictionary = snap.get("market", {})
	var asks: Dictionary = snap.get("market_buy", {})
	var cap: int = _data.reg_i("truck_slot")
	var slots: Array = t["slots"]
	_info_col.add_child(_label("Груз: два места", 16, GOLD))
	for s in slots:
		var good: String = str(s[0])
		var n: int = int(s[1])
		var row: HBoxContainer = HBoxContainer.new()
		row.add_theme_constant_override("separation", 5)
		if n <= 0:
			row.add_child(_label("— пусто —", 15, MUTED))
		else:
			row.add_child(_good_glyph(good, 22))
			var nl: Label = _label("%s %d/%d" % [str(_view.call("good_name", good)), n, cap], 15)
			nl.custom_minimum_size.x = 120
			row.add_child(nl)
			if at_store:
				row.add_child(_button("Выгрузить", _truck_cargo.bind(id, good, -n), 14))
			elif at_trader and pays.has(good):
				row.add_child(_button("−5", _truck_cargo.bind(id, good, -5), 14))
				var sell: Button = _button("Продать ≈$%d" % (int(pays[good]) * n), _truck_cargo.bind(id, good, -n), 14)
				sell.tooltip_text = "Купец платит $%d за штуку, с каждой проданной цена чуть падает" % int(pays[good])
				row.add_child(sell)
			elif at_trader:
				row.add_child(_label("купец не берёт", 14, MID))
		_info_col.add_child(row)
	var offer: Dictionary = {}
	if at_store:
		offer = (_view.call("building_by_id", int(t["store"])) as Dictionary).get("stock", {})
		_info_col.add_child(_label("Погрузить из хранилища", 16, GOLD))
	elif at_trader:
		offer = asks
		_info_col.add_child(_label("Купить у купца", 16, GOLD))
	var list: VBoxContainer = VBoxContainer.new()
	list.add_theme_constant_override("separation", 1)
	for g in offer.keys():
		var good2: String = str(g)
		if int(offer[g]) <= 0:
			continue
		var row2: HBoxContainer = HBoxContainer.new()
		row2.add_theme_constant_override("separation", 5)
		row2.add_child(_good_glyph(good2, 20))
		var gl: Label = _label(str(_view.call("good_name", good2)), 14)
		gl.custom_minimum_size.x = 96
		row2.add_child(gl)
		var vl: Label = _label(("$%d" if at_trader else "%d") % int(offer[g]), 14, GOLD if at_trader else MUTED)
		vl.custom_minimum_size.x = 40
		row2.add_child(vl)
		var slot: int = TraderScript.slot_for(slots, good2, true)
		for n2 in [5, cap]:
			var add: Button = _button("+%d" % n2, _truck_cargo.bind(id, good2, n2), 11)
			add.disabled = slot < 0 or int(slots[slot][1]) >= cap
			add.tooltip_text = "Оба места заняты" if slot < 0 else ""
			row2.add_child(add)
		list.add_child(row2)
	_info_col.add_child(list)
	var back: Button = _button("Вернуть", func() -> void: _view.call("send", "truck_back", {"truck": id}), 14)
	var loaded: bool = false
	for s2 in slots:
		loaded = loaded or int(s2[1]) > 0
	back.disabled = loaded
	back.tooltip_text = "Вернуть городу: сначала разгрузите" if loaded else "Вернуть городу: грузовик снова сам возит товары между цехами и хранилищем"
	go.add_child(back)


func _truck_cargo(id: int, good: String, n: int) -> void:
	_view.call("send", "truck_cargo", {"truck": id, "good": good, "n": n})


# Prices of the neutral trader, on the card of his settlement.
func _trader_prices() -> void:
	_info_col.add_child(_title("Поселение купца", 22))
	var l: Label = _label("Проложите сюда дорогу, выберите свой грузовик, погрузите товар и отправьте к купцу. Цены одни для всех игроков: продают — дешевеет, покупают — дорожает.", 14, MUTED)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info_col.add_child(l)
	var snap: Dictionary = _view.get("snapshot")
	var base: Dictionary = _data.reg_dict("trader").get("goods", {})
	for g in base.keys():
		var pays: int = int((snap.get("market", {}) as Dictionary).get(g, 0))
		var row: HBoxContainer = HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		row.add_child(_good_glyph(str(g), 20))
		var nl: Label = _label(str(_view.call("good_name", str(g))), 14)
		nl.custom_minimum_size.x = 100
		row.add_child(nl)
		var pl: Label = _label("платит $%d" % pays, 14, GOOD if pays >= int(base[g]) else (MID if pays * 2 >= int(base[g]) else BAD))
		pl.custom_minimum_size.x = 86
		row.add_child(pl)
		row.add_child(_label("просит $%d" % int((snap.get("market_buy", {}) as Dictionary).get(g, 0)), 14, MUTED))
		_info_col.add_child(row)


func _refresh_info() -> void:
	var truck: Dictionary = _view.call("truck_data", int(_view.get("selected_truck"))) if int(_view.get("selected_truck")) >= 0 else {}
	if not truck.is_empty():
		var seen: Dictionary = truck.duplicate()
		seen.erase("x")
		seen.erase("y")
		if not seen.has("slots"): # the town's own runs change all the time and are not shown
			seen = {"id": truck["id"]}
		var tkey: String = "truck" + str(seen)
		if truck.has("trader"):
			tkey += str((_view.get("snapshot") as Dictionary).get("market", {}))
		if truck.has("store"):
			tkey += str((_view.call("building_by_id", int(truck["store"])) as Dictionary).get("stock", {}))
		if tkey == _info_key and _info.visible:
			return
		_info_key = tkey
		_clear_info()
		_info.visible = true
		_truck_info(truck)
		return
	var tile: Vector2i = _view.get("selected_tile")
	var map: Object = _view.get("map")
	if tile.x < 0 or map == null:
		_info.visible = false
		return
	var under: bool = bool(_view.get("underground"))
	var b: Dictionary = _view.call("under_at", tile) if under else _view.call("building_at", tile)
	var me: Dictionary = _view.call("my_player")
	var key: String = str(b) + str(tile) + str(under) + str(_view.call("region_goods", int(map.call("district_at", tile)))) + str(me.get("routes", [])) + str((_view.get("snapshot") as Dictionary).get("market", {})) + str(me.get("crate_sec", 0) > 0) + str(me.get("dirty", 0) >= int(_data.reg_dict("crate").get("cost", 300)))
	if key == _info_key and _info.visible:
		return
	_info_key = key
	_clear_info()
	_info.visible = true
	if b.is_empty():
		if under:
			_info_col.add_child(_title("Под землёй", 22))
			var ul: Label = _label("Туннели вашей сети. Цеха ставятся на вырытые клетки, подпольный бар — прямо под вашим баром. Внутри одной сети товар носят руками, без грузовиков.", 15, MUTED)
			ul.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_info_col.add_child(ul)
		else:
			_tile_info(tile, map)
		return
	var def: Dictionary = _data.building_def(str(b["type"]))
	var mine: bool = int(b["owner"]) == int(_view.get("local_player_id"))
	_info_col.add_child(_title(str(def.get("name", b["type"])), 22))
	if not mine:
		_info_col.add_child(_label("Чужое здание: игрок %d" % (int(b["owner"]) + 1), 15, MUTED))
		if b.has("tier"):
			_info_col.add_child(_label("Жители: %s" % str(_data.region_tier(int(b["tier"])).get("name", "")), 15))
		_crate_info(b, me)
		return
	if under:
		_room_info(b, def)
	elif bool(b.get("blueprint", false)):
		_plan_info(b, def)
	elif bool(def.get("house", false)):
		_house_info(b)
	elif str(def.get("hall", "")) == "town":
		_hall_info(b)
		_routes_info(b, me)
	else:
		_work_info(b, def)
		if float(def.get("launder_base_per_min", 0.0)) > 0.0:
			_launder_info(b, def)
		if bool(def.get("trader", false)):
			_trade_info(b)
		if bool(def.get("storage_all", false)):
			_routes_info(b, me)


# A building on paper: build it now or drop the plan.
func _plan_info(b: Dictionary, def: Dictionary) -> void:
	var at: Dictionary = {"x": int(b["x"]), "y": int(b["y"]), "x2": int(b["x"]), "y2": int(b["y"])}
	var cost: String = "$%d" % roundi(float(def.get("cost", 0)))
	var mats: Dictionary = _data.materials_of(str(b["type"]))
	_info_col.add_child(_label("Проект. Стройка: " + cost + (", " + _mat_text(mats) if not mats.is_empty() else ""), 15, MUTED))
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	row.add_child(_button("Построить", func() -> void: _view.call("send", "upgrade_area", at)))
	row.add_child(_button("Убрать проект", func() -> void: _view.call("send", "demolish_area", at)))
	_info_col.add_child(row)
	var hint: Label = _label("Много проектов сразу: инструмент «Улучшить» и рамка.", 13, MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info_col.add_child(hint)


# "34/50": the stock of a town against its size.
func _stock_text(stock: Dictionary, storage: bool) -> String:
	var cap: int = int((_view.call("my_player") as Dictionary).get("storage_cap", 0))
	var parts: PackedStringArray = []
	for g in stock.keys():
		if int(stock[g]) > 0:
			parts.append("%s %d%s" % [str(_view.call("good_name", str(g))).to_lower(), int(stock[g]), "/%d" % cap if storage else ""])
	return ", ".join(parts)


func _storage_info(b: Dictionary) -> void:
	var cap: int = int((_view.call("my_player") as Dictionary).get("storage_cap", 0))
	var text: String = "Хранилище города общее для ратуши и складов: по %d каждого товара, с каждым уровнем ратуши больше. Склад — точка доставки: грузовик едет к ближайшей." % cap
	if int(b.get("pool", -1)) < 0:
		text = "Не соединён дорогой с ратушей своего региона: грузовики сюда не возят."
	var l: Label = _label(text, 14, BAD if int(b.get("pool", -1)) < 0 else MUTED)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info_col.add_child(l)


# A rival's building: plant a crate (dirty money, cooldown, nobody learns who).
func _crate_info(b: Dictionary, me: Dictionary) -> void:
	var cfg: Dictionary = _data.reg_dict("crate")
	if cfg.is_empty():
		return
	var cost: int = int(cfg.get("cost", 300))
	var wait: int = int(me.get("crate_sec", 0))
	var btn: Button = _button("Подбросить ящик спиртного ($%d грязными)" % cost, func() -> void: _view.call("send", "plant_crate", {"x": int(b["x"]), "y": int(b["y"])}), 14)
	btn.disabled = wait > 0 or int(me.get("dirty", 0)) < cost
	btn.tooltip_text = "Анонимка в полицию: жар владельца в этом регионе вырастет на %d. Кто подбросил — не узнает никто." % int(cfg.get("heat", 40))
	_info_col.add_child(btn)
	if wait > 0:
		_info_col.add_child(_label("Следующий ящик через %d с" % wait, 14, MUTED))


# Saloon or store: how much of the dirty money it passes off as takings.
func _launder_info(b: Dictionary, def: Dictionary) -> void:
	var level: int = int(b.get("launder", 0))
	_info_col.add_child(_label("Отмывание: $%d/мин из $%d правдоподобных (комиссия %d%%)" % [int(b.get("launder_rate", 0)), int(b.get("launder_limit", 0)), roundi(_data.bal_f("launder_fee") * 100.0)], 15, Color("#c79bff")))
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	for opt in [[0, "Выкл", "Не отмывать"], [1, "В пределах", "Безопасно: не больше, чем здание правдоподобно зарабатывает"], [2, "Сверх", "Вдвое быстрее, но каждый лишний доллар поднимает жар"]]:
		var ob: Button = _button(str(opt[1]), func() -> void: _view.call("send", "set_launder", {"x": int(b["x"]), "y": int(b["y"]), "level": int(opt[0])}), 14)
		ob.toggle_mode = true
		ob.set_pressed_no_signal(level == int(opt[0]))
		ob.tooltip_text = str(opt[2])
		row.add_child(ob)
	_info_col.add_child(row)
	if bool(def.get("store", false)):
		_info_col.add_child(_label("Выручка магазина: $%d/мин — чем больше продаёт, тем больше можно отмыть" % int(b.get("revenue_min", 0)), 14, MUTED))


# Trade post: every good the trader buys, its price for everybody, on/off and the reserve to keep.
# Trade post: per good one of three modes — nothing, sell above N, buy up to N.
func _trade_info(b: Dictionary) -> void:
	var snap: Dictionary = _view.get("snapshot") as Dictionary
	var market: Dictionary = snap.get("market", {})
	var market_buy: Dictionary = snap.get("market_buy", {})
	var trade: Dictionary = b.get("trade", {})
	var trade_buy: Dictionary = b.get("trade_buy", {})
	var me: Dictionary = _view.call("my_player")
	var head: Label = _label("За минуту: продано на $%d, куплено на $%d. Цена общая для всех игроков: продают — дешевеет, покупают — дорожает." % [int(me.get("trade_min", 0)), int(me.get("imports_min", 0))], 14, MUTED)
	head.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info_col.add_child(head)
	_info_col.add_child(_label("Кнопка слева: · ничего → Продавать → Покупать", 13, MUTED))
	var base: Dictionary = _data.reg_dict("trader").get("goods", {})
	var bx: int = int(b["x"])
	var by: int = int(b["y"])
	for g in base.keys():
		var good: String = str(g)
		var row: HBoxContainer = HBoxContainer.new()
		row.add_theme_constant_override("separation", 5)
		var selling: bool = trade.has(good)
		var buying: bool = trade_buy.has(good)
		var mode_txt: String = "Продаю" if selling else ("Покупаю" if buying else "·")
		var cb: Button = _button(mode_txt, func() -> void:
			if selling: # sell → buy up to 20
				_view.call("send", "set_trade", {"x": bx, "y": by, "good": good, "keep": 20, "buy": 1})
			elif buying: # buy → nothing
				_view.call("send", "set_trade", {"x": bx, "y": by, "good": good, "keep": -1})
			else: # nothing → sell above 20
				_view.call("send", "set_trade", {"x": bx, "y": by, "good": good, "keep": 20}), 13)
		cb.custom_minimum_size = Vector2(74, 0)
		cb.tooltip_text = "Сейчас: %s. Нажмите, чтобы переключить" % ("продаю излишки" if selling else ("покупаю недостающее" if buying else "не торгую"))
		row.add_child(cb)
		row.add_child(_good_glyph(good, 20))
		var nl: Label = _label(str(_view.call("good_name", good)), 14)
		nl.custom_minimum_size.x = 76
		row.add_child(nl)
		var price: int = int(market.get(good, 0))
		var pl: Label = _label("$%d/$%d" % [price, int(market_buy.get(good, 0))], 13, GOOD if price >= int(base[g]) else (MID if price * 2 >= int(base[g]) else BAD))
		pl.custom_minimum_size.x = 56
		pl.tooltip_text = "Торговец платит $%d, продаёт за $%d. Обычная цена $%d" % [price, int(market_buy.get(good, 0)), int(base[g])]
		row.add_child(pl)
		if selling or buying:
			var keep: int = int(trade[good]) if selling else int(trade_buy[good])
			var extra: Dictionary = {"buy": 1} if buying else {}
			var minus: Dictionary = {"x": bx, "y": by, "good": good, "keep": maxi(0, keep - 10)}
			minus.merge(extra)
			var plus: Dictionary = {"x": bx, "y": by, "good": good, "keep": keep + 10}
			plus.merge(extra)
			row.add_child(_button("−", func() -> void: _view.call("send", "set_trade", minus), 13))
			var kl: Label = _label(("оставлять %d" if selling else "до %d") % keep, 13, MUTED)
			kl.tooltip_text = "Сколько оставлять на складах региона — остальное везут торговцу" if selling else "Докупать, пока на ваших складах в этом регионе меньше — торговец привозит сам"
			row.add_child(kl)
			row.add_child(_button("+", func() -> void: _view.call("send", "set_trade", plus), 13))
		_info_col.add_child(row)


# A town's storehouse: the trade routes that stop here and the way to the routes screen.
func _routes_info(b: Dictionary, me: Dictionary) -> void:
	var n: int = 0
	for r in me.get("routes", []):
		for s in r["stops"]:
			if str(s["kind"]) == "town" and int(s["at"]) == int(b.get("pool", -1)):
				n += 1
	_info_col.add_child(_button("Торговые маршруты%s" % (" (%d)" % n if n > 0 else ""), open_routes, 14))


func open_routes() -> void:
	_stats.close()
	toggle_map(false)
	_routes_win.open()


# For windows that show the world: a map with names, like the one under M.
func new_world_map() -> Control:
	var m: WorldMap = WorldMap.new()
	m.view = _view
	m.names = true
	m.font = _root.theme.default_font if _root.theme != null else null
	return m


func truck_icon() -> Texture2D:
	return _icons.icon("truck")


# An underground room of yours: what it does, its stock, pause and burn.
func _room_info(b: Dictionary, def: Dictionary) -> void:
	var status: String = str(b.get("status", "ok"))
	var line: String = str(WORK_STATUS.get(status, status))
	if str(b.get("status_good", "")) != "":
		line += ": " + str(_view.call("good_name", str(b["status_good"]))).to_lower()
	_info_col.add_child(_label(line, 16, GOOD if status == "ok" else MID))
	if not bool(b.get("hatch", true)):
		var nh: Label = _label("Нет люка: сеть оторвана от квартала 2×2 — грузовики сюда не доедут. Что делать: прокопайте туннель до клетки под одним из 4 домов квартала 2×2.", 14, BAD)
		nh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_info_col.add_child(nh)
	else:
		_add_hint(b, def)
	if int(def.get("workers", 0)) > 0:
		_info_col.add_child(_label("Рабочие: %d/%d (%s)" % [int(b.get("staff", 0)), int(def["workers"]), str(_data.region_tier(int(def.get("workforce", 0))).get("name", ""))], 15))
	if def.has("recipe"):
		var r: Dictionary = def["recipe"]
		_info_col.add_child(_label("%s → %s за %d с" % [_mat_text(r.get("inputs", {})), _mat_text(r.get("outputs", {})), int(r.get("cycle_sec", 0))], 14, MUTED))
	if float(def.get("heat_per_min", 0.0)) > 0.0:
		_info_col.add_child(_label("Пахнет: +%.1f жара в минуту, пока работает" % float(def["heat_per_min"]), 14, MID))
	if not (def.get("sells", []) as Array).is_empty():
		var sl: Label = _label("Продаёт самогон жителям в радиусе %d кл., у которых есть рынок. Платят грязными, сильнее всего — ночью." % int(_data.regions.get("speakeasy_radius", 12)), 14, MUTED)
		sl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_info_col.add_child(sl)
	var stock: Dictionary = b.get("stock", {})
	var parts: PackedStringArray = []
	for g in stock.keys():
		if int(stock[g]) > 0:
			parts.append("%s %d" % [str(_view.call("good_name", str(g))).to_lower(), int(stock[g])])
	if not parts.is_empty():
		_info_col.add_child(_label("Запас: " + ", ".join(parts), 15, MUTED))
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	row.add_child(_button("Пауза" if not bool(b.get("paused", false)) else "Запустить", func() -> void: _view.call("send", "toggle_under", {"x": int(b["x"]), "y": int(b["y"])})))
	var burn: Button = _button("Сжечь", func() -> void: _view.call("send", "burn_under", {"x": int(b["x"]), "y": int(b["y"])}))
	burn.tooltip_text = "Уничтожить помещение со всем запасом — улик не останется"
	row.add_child(burn)
	_info_col.add_child(row)


func _tile_info(tile: Vector2i, map: Object) -> void:
	if int(map.call("trader_at", tile)) >= 0:
		_trader_prices()
		return
	var region: int = int(map.call("district_at", tile))
	_info_col.add_child(_title(str((map.get("district_names") as Array)[region]) if region >= 0 else "Море", 22))
	var dep: String = str(map.call("deposit_at", tile))
	if dep != "":
		_info_col.add_child(_label("Залежь: " + str(((_data.regions.get("deposits", {}) as Dictionary).get(dep, {}) as Dictionary).get("name", dep)), 16, GOLD))
	if bool(map.call("forest_at", tile)):
		_info_col.add_child(_label("Лес", 15, MUTED))
	if bool(map.call("is_road", tile)):
		var o: int = int(map.call("road_owner_at", tile))
		_info_col.add_child(_label("Дорога игрока %d%s" % [o + 1, " (мост)" if bool(map.call("is_bridge", tile)) else ""], 15))
	if region >= 0:
		var res: Array = (map.get("region_resources") as Array)[region]
		var deps: Array = (map.get("region_deposits") as Array)[region]
		var dn: PackedStringArray = []
		for d in deps:
			dn.append(str(((_data.regions.get("deposits", {}) as Dictionary).get(d, {}) as Dictionary).get("name", d)).to_lower())
		var rn: PackedStringArray = []
		for r in res:
			rn.append(str(((_data.regions.get("resources", {}) as Dictionary).get(r, {}) as Dictionary).get("name", r)).to_lower())
		var l: Label = _label("Залежи в регионе: %s%s" % [", ".join(dn), ("\nРастут только здесь: " + ", ".join(rn)) if not rn.is_empty() else ""], 15, MUTED)
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_info_col.add_child(l)


func _need_row(name: String, frac: float) -> void:
	var row: HBoxContainer = HBoxContainer.new()
	var l: Label = _label(name, 15)
	l.custom_minimum_size.x = 120
	row.add_child(l)
	row.add_child(_bar(frac))
	row.add_child(_label("%d%%" % roundi(frac * 100.0), 14, MUTED))
	_info_col.add_child(row)


func _house_info(b: Dictionary) -> void:
	var tier: int = int(b.get("tier", 0))
	var t: Dictionary = _data.region_tier(tier)
	_info_col.add_child(_label("%s · жителей %.0f из %d" % [str(t.get("name", "")), float(b.get("residents", 0.0)), int(t.get("capacity", 4)) + int(Regions.optional_bonus(_data, tier, b.get("needs", {}))["room"])], 17, GOLD))
	var status: String = str(b.get("status", "ok"))
	if status == "riot":
		_info_col.add_child(_label("БУНТ: налогов не платят, пока не получат товары", 16, BAD))
	elif not bool(b.get("covered", false)):
		_info_col.add_child(_label("Нет рынка рядом: товары не доходят", 16, BAD))
	_info_col.add_child(_label("Довольство %d%%" % roundi(float(b.get("happiness", 0.0)) * 100.0), 15, MUTED))
	var needs: Dictionary = b.get("needs", {})
	_info_col.add_child(_label("Обязательно", 15, GOLD))
	for g in (t.get("goods", {}) as Dictionary).keys():
		_need_row(str(_view.call("good_name", str(g))), float(needs.get(g, 0.0)))
	for s in t.get("services", []):
		_need_row(Regions.need_name(_data, str(s)), float(needs.get(s, 0.0)))
	var options: Array[String] = Regions.tier_options(_data, tier)
	if not options.is_empty():
		_info_col.add_child(_label("По желанию", 15, GOLD))
	for lx in options:
		_need_row(Regions.need_name(_data, lx), float(needs.get(lx, 0.0)))
		var gives: Dictionary = _data.reg_dict("optional_bonus").get(lx, {})
		var what: PackedStringArray = ["налоги +%d%%" % roundi(float(gives.get("tax", 0.0)) * 100.0), "довольство +%d%%" % roundi(float(gives.get("happy", 0.0)) * 100.0)]
		if int(gives.get("room", 0)) > 0:
			what.append("+%d жилец" % int(gives["room"]))
		if _data.is_illegal(lx):
			what.append("нужен подпольный бар рядом")
		var lh: Label = _label(", ".join(what), 13, MUTED)
		lh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_info_col.add_child(lh)
	if tier < _data.region_tier_count() - 1:
		var up: Dictionary = t.get("upgrade", {})
		var why: String = str(b.get("upgrade_block", ""))
		_info_col.add_child(_label("Повысить до «%s»: %s" % [str(_data.region_tier(tier + 1).get("name", "")), _mat_text(up)], 15))
		var row: HBoxContainer = HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		var one: Button = _button("Повысить дом", func() -> void: _view.call("send", "upgrade_house", {"x": int(b["x"]), "y": int(b["y"]), "all": 0}))
		one.disabled = why != ""
		one.tooltip_text = why
		row.add_child(one)
		var all: Button = _button("Все готовые в регионе", func() -> void: _view.call("send", "upgrade_house", {"x": int(b["x"]), "y": int(b["y"]), "all": 1}))
		all.tooltip_text = "Повысить все дома этого уровня в регионе, у которых закрыты нужды, пока хватает материалов."
		row.add_child(all)
		_info_col.add_child(row)
		if why != "":
			var wl: Label = _label(why, 14, MID)
			wl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_info_col.add_child(wl)


func _hall_info(b: Dictionary) -> void:
	var level: int = int(b.get("level", 1))
	var lv: Dictionary = _data.hall_level(level)
	_info_col.add_child(_label("Уровень %d · дома в радиусе %d, заводы в радиусе %d" % [level, int(lv.get("r_in", 0)), int(lv.get("r_out", 0))], 16, GOLD))
	var halls: Array = _view.get("halls")
	var me: int = int(_view.get("local_player_id"))
	_info_col.add_child(_label("Мини-ратуши: %d из %d" % [Regions.minis_owned(halls, me), Regions.minis_allowed(_data, halls, me)], 15))
	var stock: Dictionary = b.get("stock", {})
	if not stock.is_empty():
		var sl: Label = _label("Хранилище города: " + _stock_text(stock, true), 15, MUTED)
		sl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_info_col.add_child(sl)
	_info_col.add_child(_button("Статистика", open_stats.bind(int(_view.get("map").call("district_at", Vector2i(int(b["x"]), int(b["y"])))))))
	if level < _data.hall_level_count():
		var need_tier: int = int(lv.get("need_tier", 0))
		_info_col.add_child(_label("Улучшение: %s и %d домов «%s»" % [_mat_text(lv.get("upgrade", {})), int(lv.get("need_houses", 0)), str(_data.region_tier(need_tier).get("name", ""))], 15))
		var why: String = str(b.get("upgrade_block", ""))
		var btn: Button = _button("Улучшить ратушу", func() -> void: _view.call("send", "upgrade_hall", {"x": int(b["x"]), "y": int(b["y"])}))
		btn.disabled = why != ""
		btn.tooltip_text = why
		_info_col.add_child(btn)
		if why != "":
			var wl: Label = _label(why, 14, MID)
			wl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_info_col.add_child(wl)


const WORK_STATUS: Dictionary = {
	"ok": "работает", "no_workers": "нет рабочих рук", "no_input": "ждёт сырьё", "output_full": "склад полон — нужны грузовики или склад",
	"paused": "на паузе", "sealed": "опечатано полицией",
}
const ISSUES: Dictionary = {
	"no_source": "нет поставщика", "short_supply": "поставщику не хватает", "no_trucks": "нет свободных грузовиков (или дороги к поставщику)",
}


# Who makes a good in this mode (short names), for "build X" hints.
func _makers_of(good: String) -> String:
	var names: PackedStringArray = []
	for id in _data.buildings.keys():
		var def: Dictionary = _data.building_def(str(id))
		if ((def.get("recipe", {}) as Dictionary).get("outputs", {}) as Dictionary).has(good):
			names.append(str(def.get("name", id)).to_lower())
	return " или ".join(names) if not names.is_empty() else ""


# One plain sentence: what to do about this building's problem. Empty when it works.
func _what_to_do(b: Dictionary, def: Dictionary) -> String:
	var status: String = str(b.get("status", "ok"))
	var issue: String = str(b.get("issue", ""))
	var good: String = str(b.get("issue_good", b.get("status_good", "")))
	if good == "":
		good = str(b.get("status_good", ""))
	var gname: String = str(_view.call("good_name", good)).to_lower() if good != "" else ""
	var tradeable: bool = (_data.reg_dict("trader").get("goods", {}) as Dictionary).has(good)
	if status == "no_workers":
		var tier: int = int(def.get("workforce", 0))
		var wf: Array = (_view.call("my_player") as Dictionary).get("workforce", [])
		var free: int = (int(wf[tier][0]) - int(wf[tier][1])) if tier < wf.size() else 0
		return "Что делать: постройте ещё дома (%s) — каждый дом даёт руки. Свободных рук сейчас: %d. Или поставьте на паузу менее нужное здание." % [str(_data.region_tier(tier).get("name", "")), maxi(free, 0)]
	if issue == "no_trucks":
		return "Что делать: купите грузовик (кнопка с грузовиком внизу) и проверьте, что к поставщику ведёт дорога."
	if issue == "no_source" or (status == "no_input" and issue == ""):
		var makers: String = _makers_of(good)
		var parts: PackedStringArray = []
		if makers != "":
			parts.append("постройте " + makers)
		parts.append("привезите торговым маршрутом из другого города")
		if tradeable:
			parts.append("купите у купца и привезите грузовиком")
		return "Что делать — %s нет нигде рядом: %s." % [gname, ", ".join(parts)]
	if issue == "short_supply":
		return "Что делать: %s делают, но мало — постройте ещё %s%s." % [gname, _makers_of(good), " или докупите у купца" if tradeable else ""]
	if status == "output_full":
		return "Что делать: готовое некуда деть — нужен свободный грузовик и склад (ратуша, мини-ратуша, склад), магазин или купец."
	return ""


func _add_hint(b: Dictionary, def: Dictionary) -> void:
	var hint: String = _what_to_do(b, def)
	if hint == "":
		return
	var hl: Label = _label(hint, 14, MID)
	hl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info_col.add_child(hl)


func _work_info(b: Dictionary, def: Dictionary) -> void:
	var status: String = str(b.get("status", "ok"))
	var line: String = str(WORK_STATUS.get(status, status))
	if str(b.get("status_good", "")) != "":
		line += ": " + str(_view.call("good_name", str(b["status_good"]))).to_lower()
	_info_col.add_child(_label(line, 16, GOOD if status == "ok" else MID))
	if str(b.get("issue", "")) != "":
		_info_col.add_child(_label("%s: %s" % [str(ISSUES.get(str(b["issue"]), b["issue"])), str(_view.call("good_name", str(b.get("issue_good", "")))).to_lower()], 15, BAD))
	_add_hint(b, def)
	if int(def.get("workers", 0)) > 0:
		_info_col.add_child(_label("Рабочие: %d/%d (%s)" % [int(b.get("staff", 0)), int(def["workers"]), str(_data.region_tier(int(def.get("workforce", 0))).get("name", ""))], 15))
	if def.has("service"):
		_info_col.add_child(_label("Обслуживает дома в радиусе %d" % int((def["service"] as Dictionary).get("radius", 0)), 15, MUTED))
	var stock: Dictionary = b.get("stock", {})
	var parts: PackedStringArray = []
	for g in stock.keys():
		if int(stock[g]) > 0:
			parts.append("%s %d" % [str(_view.call("good_name", str(g))).to_lower(), int(stock[g])])
	if not parts.is_empty():
		var sl: Label = _label("Запас: " + _stock_text(stock, bool(def.get("storage_all", false))), 15, MUTED)
		sl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_info_col.add_child(sl)
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	if bool(def.get("storage_all", false)):
		_storage_info(b)
		row.add_child(_button("Статистика", open_stats.bind(int(_view.get("map").call("district_at", Vector2i(int(b["x"]), int(b["y"])))))))
	if not def.has("hall"):
		row.add_child(_button("Пауза" if not bool(b.get("paused", false)) else "Запустить", func() -> void: _view.call("send", "toggle_building", {"x": int(b["x"]), "y": int(b["y"])})))
	_info_col.add_child(row)


# Esc first closes the statistics or the region map. True if something was closed.
func close_overlays() -> bool:
	if _popup != null and _popup.visible:
		_close_popup()
		_refresh_cards()
		return true
	if _board.visible:
		_board.close()
		return true
	if _stats.visible:
		_stats.close()
		return true
	if _routes_win.visible:
		_routes_win.back()
		return true
	if _map_panel.visible:
		toggle_map(false)
		return true
	return false


# Keys while the regions HUD is open: build hotkeys, X demolish. True if handled.
func handle_key(key: Key) -> bool:
	if not _root.visible:
		return false
	if _routes_win.visible: # its own fields take the keys
		return false
	if key == KEY_T:
		open_routes()
		return true
	if key == KEY_X:
		_tool("demolish")
		return true
	if key == KEY_B:
		_tool("blueprint")
		return true
	if key == KEY_M:
		toggle_map(not _map_panel.visible)
		return true
	if key == KEY_TAB:
		_switch_bar("build" if bool(_view.get("underground")) else "mine")
		return true
	var hot: int = HOTKEYS.find(key)
	if hot >= 0 and hot < _order.size():
		_toggle(_order[hot])
		return true
	return false
