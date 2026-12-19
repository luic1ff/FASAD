extends CanvasLayer
# Covers the screen while a match gets ready: connecting to a room, making the map, building the 3D
# world. Progress comes from NetService.loading and RegionView.build_progress. Esc or the button
# cancels, except when a running session moves on to its next match.

const GOLD: Color = Color("#f3cf87")
const PAPER: Color = Color("#fff1d5")
const INK: Color = Color("#0a2023")
const FADE_SEC: float = 0.3
const TIP_SEC: float = 7.0
const TIPS: Array[String] = [
	"Дома строят рядом с ратушей, а поля и шахты — в её большом круге.",
	"Жители берут товары через рынок: дом вне его радиуса останется без хлеба.",
	"Довольные жители платят больше налогов. Чем недоволен дом, видно в его карточке.",
	"У каждого региона своя руда. Чего нет у вас, то есть у соседа.",
	"Купец живёт в поселении на карте: проложите дорогу, нагрузите грузовик и продайте излишки.",
	"Подполье открывается только под квадратом домов 2×2.",
	"Грязные деньги отмывают бары и магазины. Отмоете лишнего — заметит полиция.",
	"В статистике видно, какого товара не хватает и какая мастерская простаивает.",
	"Мини-ратуша расширяет город туда, куда не достаёт главная.",
]

var _net: Node = null
var _region_view: Node = null
var _root: Control
var _stage: Label
var _percent: Label
var _tip: Label
var _cancel: Button
var _track: Control
var _art: Texture2D = null
var _target: float = 0.0
var _shown: float = 0.0
var _tip_left: float = 0.0
var _tip_index: int = 0
var _closing: bool = false


func setup(net: Node, region_view: Node, city_view: Node, theme: Theme, title_font: Font, art: Texture2D) -> void:
	_net = net
	_region_view = region_view
	_art = art
	layer = 60
	visible = false
	_root = Control.new()
	_root.theme = theme
	_root.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_root)
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.draw.connect(_draw_back)
	_root.resized.connect(_root.queue_redraw)
	var col: VBoxContainer = VBoxContainer.new()
	col.alignment = BoxContainer.ALIGNMENT_END
	col.add_theme_constant_override("separation", 12)
	_root.add_child(col)
	col.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	col.offset_left = 90
	col.offset_right = -90
	col.offset_bottom = -54
	var title: Label = _text(col, "ФАСАД", 64, GOLD)
	if title_font != null:
		title.add_theme_font_override("font", title_font)
	_tip = _text(col, "", 19, PAPER)
	_tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tip.custom_minimum_size.y = 34
	var row: HBoxContainer = HBoxContainer.new()
	col.add_child(row)
	_stage = _text(row, "", 18, GOLD)
	_stage.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_stage.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_percent = _text(row, "", 18, GOLD)
	_track = Control.new()
	_track.custom_minimum_size.y = 10
	_track.draw.connect(_draw_track)
	col.add_child(_track)
	_cancel = Button.new()
	_cancel.text = "Отмена  Esc"
	_cancel.focus_mode = Control.FOCUS_NONE
	_cancel.custom_minimum_size = Vector2(170, 40)
	_cancel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_cancel.pressed.connect(_on_cancel)
	col.add_child(_cancel)
	_net.connect("loading", _on_loading)
	_net.connect("connection_status_changed", _on_status)
	region_view.connect("build_progress", func(text: String, part: float) -> void:
		if visible: # 0.5..1 of the bar belongs to the 3D world
			_show(text, 0.5 + part * 0.5))
	region_view.connect("snapshot_applied", _finish)
	city_view.connect("snapshot_applied", _finish)


func _text(parent: Control, caption: String, height: int, color: Color) -> Label:
	var label: Label = Label.new()
	label.text = caption
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_color_override("font_color", color)
	label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.7))
	label.add_theme_font_size_override("font_size", height)
	parent.add_child(label)
	return label


# An empty text: there is nothing to wait for any more (the attempt failed).
func _on_loading(text: String, part: float) -> void:
	if text == "":
		_close()
	else:
		_show(text, part)


func _on_status(text: String, connected: bool, _hosting: bool, _player_id: int) -> void:
	if bool(_net.call("is_joining")):
		_show(text, 0.35 if connected else 0.15)
	elif not connected:
		_close()
	elif visible:
		_show("Получаем карту...", 0.45)


func _show(text: String, part: float) -> void:
	if not visible or _closing:
		_closing = false
		_shown = 0.0
		_target = 0.0
		_tip_index = randi() % TIPS.size()
		_tip_left = 0.0
		_root.modulate.a = 1.0
		visible = true
		_cancel.visible = int(_net.get("local_player_id")) < 0 # not in a rematch: Esc must not throw you out
		_region_view.set("staged_build", true) # the world is built piece by piece, the screen stays alive
	_stage.text = text
	_target = maxf(_target, part)


# The first picture of the match is on the screen.
func _finish() -> void:
	if visible and not _closing and not bool(_net.get("is_loading")):
		_target = 1.0
		_close()


func _close() -> void:
	if not visible or _closing:
		return
	_closing = true
	_region_view.set("staged_build", false)


func _on_cancel() -> void:
	if _cancel.visible and not _closing:
		_net.call("disconnect_peer")
		_close()


func _input(event: InputEvent) -> void:
	if not visible or _closing or not event is InputEventKey:
		return
	if event.is_pressed() and (event as InputEventKey).keycode == KEY_ESCAPE:
		_on_cancel()
	get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if not visible:
		return
	var dt: float = minf(delta, 0.05) # a long frame must not eat the fade or a tip
	if _closing:
		_shown = _target
		_root.modulate.a -= dt / FADE_SEC
		if _root.modulate.a <= 0.0:
			visible = false
			_closing = false
			return
	else:
		# Glides to the stage reached, then creeps a little further so a long stage does not look stuck.
		_shown = lerpf(_shown, _target, 1.0 - exp(-6.0 * dt)) if _shown < _target - 0.005 else minf(_shown + dt * 0.02, minf(_target + 0.12, 0.99))
		_tip_left -= dt
		if _tip_left <= 0.0:
			_tip_left = TIP_SEC
			_tip_index = (_tip_index + 1) % TIPS.size()
			_tip.text = TIPS[_tip_index]
	_percent.text = "%d%%" % roundi(_shown * 100.0)
	_track.queue_redraw()


func _draw_track() -> void:
	var full: Rect2 = Rect2(Vector2.ZERO, _track.size)
	_track.draw_rect(full, Color(0, 0, 0, 0.55))
	_track.draw_rect(Rect2(Vector2(2, 2), Vector2((full.size.x - 4) * clampf(_shown, 0.0, 1.0), full.size.y - 4)), GOLD)
	_track.draw_rect(full, Color(GOLD, 0.6), false, 1.0)


func _draw_back() -> void:
	var size: Vector2 = _root.size
	_root.draw_rect(Rect2(Vector2.ZERO, size), INK)
	if _art != null:
		var tex: Vector2 = _art.get_size()
		var crop: Vector2 = size / maxf(size.x / tex.x, size.y / tex.y)
		_root.draw_texture_rect_region(_art, Rect2(Vector2.ZERO, size), Rect2((tex - crop) * 0.5, crop))
	var y: float = size.y * 0.42 # the text stands on ink
	_root.draw_polygon(PackedVector2Array([Vector2(0, y), Vector2(size.x, y), Vector2(size.x, size.y * 0.72), Vector2(0, size.y * 0.72)]),
		PackedColorArray([Color(INK, 0), Color(INK, 0), Color(INK, 0.93), Color(INK, 0.93)]))
	_root.draw_rect(Rect2(0, size.y * 0.72, size.x, size.y * 0.28), Color(INK, 0.93))
	_root.draw_rect(Rect2(Vector2(16, 16), size - Vector2(32, 32)), Color(GOLD, 0.58), false, 1.0)
