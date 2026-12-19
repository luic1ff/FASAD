extends Control
# «Красная нить»: the police case against you in one region, pinned to a cork board the way a detective
# would. The address the police work from sits in the middle; every room of yours they can point at is a
# card tied to it with red thread; the detective (while he tails you) hangs on a dashed thread. On top:
# the stages of the case and the evidence meter with the check and warrant marks. On the right: what you
# can do now. Only your own case is ever in the snapshot, so nothing here can leak.

const GameDataScript = preload("res://src/sim/game_data.gd")

const CORK: Color = Color("#9a7448")
const CORK_DARK: Color = Color("#7d5b36")
const FRAME: Color = Color("#3a281a")
const PAPER: Color = Color("#efe4cc")
const PAPER_DIM: Color = Color("#d9ccae")
const INK: Color = Color("#2a2420")
const INK_SOFT: Color = Color("#6b5e52")
const THREAD: Color = Color("#c3262c")
const STAMP: Color = Color("#b3262b")
const PIN: Color = Color("#d8322f")
const BOARD_SIZE: Vector2 = Vector2(1000, 640)
const STAGES: Array[String] = ["СЛУХИ", "СЛЕЖКА", "ПРОВЕРКА", "ОРДЕР", "ОБЛАВА"]
const STAGE_ORDER: Dictionary = {0: -1, 1: 0, 4: 1, 2: 2, 3: 3} # sim stage -> position on the strip
const CASE_RUMORS: int = 1
const CASE_CHECK: int = 2
const CASE_SEARCH: int = 3
const CASE_WATCH: int = 4

var district: int = -1
var _hud: Object = null
var _view: Node = null
var _data: GameDataScript = null
var _case: Dictionary = {}
var _dirty: int = 0
var _money: int = 0
var _key: String = ""
var _font_title: Font = null
var _font_body: Font = null
var _speckles: PackedVector2Array = PackedVector2Array()
var _cards: Array[Dictionary] = [] # {rect, tile, title, sub, kind}
var _actions: VBoxContainer
var _hint: Label
var _close: Button


func setup(hud: Object, view: Node, data: GameDataScript) -> void:
	_hud = hud
	_view = view
	_data = data
	_font_title = load("res://assets/fonts/PlayfairDisplay.ttf") as Font
	_font_body = load("res://assets/fonts/Oswald.ttf") as Font
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = 1927
	for _i in range(900):
		_speckles.append(Vector2(rng.randf(), rng.randf()))
	_hint = Label.new()
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.add_theme_color_override("font_color", INK)
	_hint.add_theme_font_size_override("font_size", 14)
	_hint.clip_text = true
	if _font_body != null:
		_hint.add_theme_font_override("font", _font_body)
	add_child(_hint)
	_actions = VBoxContainer.new()
	_actions.add_theme_constant_override("separation", 6)
	add_child(_actions)
	_close = Button.new()
	_close.text = "✕"
	_close.focus_mode = Control.FOCUS_NONE
	_close.tooltip_text = "Закрыть доску (Esc)"
	_close.pressed.connect(close)
	add_child(_close)
	resized.connect(_layout)


func open(region: int) -> void:
	district = region
	visible = true
	move_to_front()
	_key = ""
	get_tree().call_group("game_audio", "play_cue", "ui.open")
	_layout()
	queue_redraw()


func close() -> void:
	if visible:
		visible = false
		get_tree().call_group("game_audio", "play_cue", "ui.close")


# Called with every snapshot: the viewer's cases, dirty and clean cash.
func update_cases(cases: Array, dirty: int, money: int) -> void:
	if not visible:
		return
	var found: Dictionary = {}
	for c_var in cases:
		if int((c_var as Dictionary).get("district", -1)) == district:
			found = c_var
	_case = found
	_dirty = dirty
	_money = money
	var key: String = str(found) + "|" + str(dirty) + "|" + str(money)
	if key == _key:
		return
	_key = key
	_build_cards()
	_build_actions()
	queue_redraw()


func _board() -> Rect2:
	var s: Vector2 = Vector2(minf(BOARD_SIZE.x, size.x - 40.0), minf(BOARD_SIZE.y, size.y - 40.0))
	return Rect2((size - s) * 0.5, s)


func _cork() -> Rect2:
	var b: Rect2 = _board()
	return Rect2(b.position + Vector2(22, 150), Vector2(b.size.x - 22 - 300, b.size.y - 172))


func _layout() -> void:
	var b: Rect2 = _board()
	var side: Rect2 = Rect2(b.end.x - 290, b.position.y + 150, 268, b.size.y - 172)
	_hint.position = side.position + Vector2(16, 40)
	_hint.custom_minimum_size = Vector2(side.size.x - 32, 0)
	_hint.size = Vector2(side.size.x - 32, side.size.y - 40 - 150)
	_actions.position = Vector2(side.position.x + 14, side.end.y - 14)
	_actions.custom_minimum_size.x = side.size.x - 28
	_actions.size.x = side.size.x - 28
	_close.position = Vector2(b.end.x - 44, b.position.y + 10)
	_close.size = Vector2(32, 32)
	_build_cards()
	_place_actions()


func _place_actions() -> void:
	var b: Rect2 = _board()
	_actions.reset_size()
	_actions.position.y = b.end.y - 34 - _actions.size.y


# ---------------------------------------------------------------- cards

func _build_cards() -> void:
	_cards.clear()
	if _case.is_empty() or _view == null:
		return
	var cork: Rect2 = _cork()
	var center: Vector2 = cork.get_center() + Vector2(0, 6)
	var target: Dictionary = _view.call("building_by_id", int(_case.get("target", -1)))
	var card_size: Vector2 = Vector2(156, 100)
	if not target.is_empty():
		_cards.append({"rect": Rect2(center - card_size * 0.5, card_size), "tile": _tile(target),
			"title": _name(str(target.get("type", ""))), "sub": "адрес в деле", "kind": "address"})
	var files: Array = _case.get("file", [])
	var n: int = files.size()
	var small: Vector2 = Vector2(146, 90)
	var radius: Vector2 = Vector2(cork.size.x * 0.36, cork.size.y * 0.34)
	for i in range(n):
		var room: Dictionary = _view.call("building_by_id", int(files[i]))
		if room.is_empty():
			continue
		var a: float = -PI * 0.5 + TAU * (float(i) + 0.5) / float(maxi(n, 1)) + 0.35
		var p: Vector2 = center + Vector2(cos(a) * radius.x, sin(a) * radius.y)
		p.x = clampf(p.x, cork.position.x + small.x * 0.5 + 6, cork.end.x - small.x * 0.5 - 6)
		p.y = clampf(p.y, cork.position.y + small.y * 0.5 + 10, cork.end.y - small.y * 0.5 - 6)
		_cards.append({"rect": Rect2(p - small * 0.5, small), "tile": _tile(room),
			"title": _name(str(room.get("type", ""))), "sub": "работал при свидетелях", "kind": "room"})
	if int(_case.get("stage", 0)) == CASE_WATCH and not target.is_empty():
		var dp: Vector2 = Vector2(cork.position.x + 86, cork.position.y + 62)
		_cards.append({"rect": Rect2(dp - Vector2(66, 44), Vector2(132, 88)), "tile": _tile(target),
			"title": "Детектив", "sub": "следит · %d с" % int(_case.get("timer", 0)), "kind": "detective"})


func _tile(e: Dictionary) -> Vector2i:
	return Vector2i(int(e.get("x", 0)), int(e.get("y", 0)))


func _name(type_id: String) -> String:
	return str(_data.building_def(type_id).get("name", type_id)) if _data != null else type_id


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and (event as InputEventMouseButton).pressed:
		var mb: InputEventMouseButton = event
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		for c in _cards:
			if (c["rect"] as Rect2).has_point(mb.position):
				_view.call("focus_tile", c["tile"] as Vector2i)
				close()
				return
		if not _board().has_point(mb.position):
			close()


# ---------------------------------------------------------------- actions

func _build_actions() -> void:
	for ch in _actions.get_children():
		ch.queue_free()
	if _case.is_empty():
		_hint.text = "Дела нет. Копы о вас здесь ничего не знают."
		return
	var stage: int = int(_case.get("stage", 0))
	var evidence: float = float(_case.get("evidence", 0.0))
	var files: int = (_case.get("file", []) as Array).size()
	var lines: PackedStringArray = []
	match stage:
		CASE_RUMORS:
			lines.append("Слухи. Пока жар не дойдёт до %d, детектива не будет — сбавьте обороты, и всё утихнет." % roundi(_data.bal_f("case_check_heat")))
		CASE_WATCH:
			lines.append("Детектив следит за адресом: всё, что работает в %d кл., и грузовики с самогоном попадут в папку." % _data.bal_i("watch_radius"))
			lines.append("Остановите цеха рядом или переждите ночь. Работающий легальный бизнес по адресу — прикрытие: улик вдвое меньше.")
			lines.append("При %d уликах придёт инспектор." % roundi(_data.bal_f("case_check_evidence")))
		CASE_CHECK:
			lines.append("Инспектор у дверей. Работающие цеха в %d кл. он найдёт: +%d улик." % [_data.bal_i("check_radius"), roundi(_data.bal_f("check_found_evidence"))])
			lines.append("Остановите их — чистая проверка снимет %d улик." % roundi(_data.bal_f("check_clean_evidence")))
			_add_action("Взятка инспектору · $%d грязными" % _data.bal_i("bribe_inspector"), "bribe", _dirty >= _data.bal_i("bribe_inspector"), "Дело откатится к слухам, улик станет меньше.")
		CASE_SEARCH:
			lines.append("Судья подписывает ордер. Облава заберёт цеха из папки, обвалит туннели рядом и опечатает адрес.")
			lines.append("Сожгите цеха из папки — их не найдут, остальное подполье цело.")
			var left: int = _data.bal_i("lawyer_max") - int(_case.get("lawyer", 0))
			_add_action("Адвокат · $%d чистыми · +%d с (ещё %d)" % [_data.bal_i("lawyer_cost"), _data.bal_i("lawyer_sec"), left], "lawyer", left > 0 and _money >= _data.bal_i("lawyer_cost"), "Тянет время, чтобы успеть убрать цеха или собрать деньги на судью.")
			var loud: bool = evidence > _data.bal_f("bribe_judge_max_evidence")
			_add_action("Купить судью · $%d грязными" % _data.bal_i("bribe_judge"), "bribe", not loud and _dirty >= _data.bal_i("bribe_judge"),
				"Дело слишком громкое — судья не возьмёт." if loud else "Ордер порвут, улик станет на %d меньше." % roundi(_data.bal_f("bribe_judge_evidence")))
	if (stage == CASE_CHECK or stage == CASE_SEARCH) and files > 0:
		_add_action("Сдать подставного · $%d чистыми" % _data.bal_i("scapegoat_fine"), "scapegoat", _money >= _data.bal_i("scapegoat_fine"), "Самый шумный цех из папки отдают с управляющим, дело закрывают. Остальное подполье цело.")
	_hint.text = "\n\n".join(lines)
	_place_actions.call_deferred()


func _add_action(text: String, cmd: String, enabled: bool, tip: String) -> void:
	var b: Button = Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.disabled = not enabled
	b.tooltip_text = tip
	b.custom_minimum_size.y = 34
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.add_theme_font_size_override("font_size", 14)
	b.pressed.connect(func() -> void: _view.call("send", cmd, {"district": district}))
	_actions.add_child(b)


# ---------------------------------------------------------------- drawing

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.55))
	var b: Rect2 = _board()
	draw_rect(b.grow(6), Color(0, 0, 0, 0.4))
	draw_rect(b, FRAME)
	var inner: Rect2 = b.grow(-12)
	draw_rect(inner, CORK)
	for sp in _speckles:
		var p: Vector2 = inner.position + sp * inner.size
		draw_rect(Rect2(p, Vector2(2, 2)), CORK_DARK if int(sp.x * 977.0) % 3 != 0 else Color("#b08b5c"))
	_draw_header(b)
	_draw_stages(b)
	_draw_evidence(b)
	var side: Rect2 = Rect2(b.end.x - 290, b.position.y + 150, 268, b.size.y - 172)
	_paper(side, -0.6, PAPER)
	_text(side.position + Vector2(16, 28), "ЧТО ДЕЛАТЬ", 18, STAMP, true)
	if _case.is_empty():
		_text(_cork().get_center() - Vector2(140, 0), "Доска пуста: дела нет.", 22, PAPER, true)
		return
	var addr: Vector2 = Vector2.ZERO
	for c in _cards:
		if str(c["kind"]) == "address":
			addr = (c["rect"] as Rect2).get_center() + Vector2(0, -(c["rect"] as Rect2).size.y * 0.5 + 8)
	for c in _cards: # threads under the cards
		if str(c["kind"]) == "address":
			continue
		var r: Rect2 = c["rect"]
		var pin: Vector2 = r.get_center() + Vector2(0, -r.size.y * 0.5 + 8)
		_thread(addr, pin, str(c["kind"]) == "detective")
	for i in range(_cards.size()):
		var c2: Dictionary = _cards[i]
		_card(c2, i)
	if (_case.get("file", []) as Array).is_empty():
		var cork: Rect2 = _cork()
		_text(Vector2(cork.position.x + 24, cork.end.y - 22), "В папке пусто: ни один ваш цех не доказан.", 16, PAPER, false)


func _draw_header(b: Rect2) -> void:
	var r: Rect2 = Rect2(b.position + Vector2(26, 22), Vector2(360, 54))
	_paper(r, -1.2, PAPER)
	var names: Array = []
	if _view != null and _view.get("map") != null:
		names = (_view.get("map") as Object).get("district_names")
	var region: String = str(names[district]) if district >= 0 and district < names.size() else ""
	_text(r.position + Vector2(14, 36), "ДЕЛО · %s" % region.to_upper(), 24, INK, true)
	if not _case.is_empty():
		var heat: float = float(_case.get("heat", 0.0))
		_text(Vector2(r.end.x + 16, r.position.y + 34), "жар %d" % roundi(heat), 18, PAPER, false)


func _draw_stages(b: Rect2) -> void:
	var stage: int = int(_case.get("stage", 0))
	var at: int = int(STAGE_ORDER.get(stage, -1))
	var x: float = b.position.x + 470
	var y: float = b.position.y + 30
	for i in range(STAGES.size()):
		var w: float = 92.0
		var r: Rect2 = Rect2(x + float(i) * (w + 6), y, w, 30)
		var now: bool = i == at
		var past: bool = i < at
		_paper(r, 0.0, PAPER if now else (PAPER_DIM if past else Color(PAPER_DIM, 0.45)))
		var col: Color = STAMP if now else (INK_SOFT if past else Color(INK_SOFT, 0.6))
		_text(r.position + Vector2(8, 21), STAGES[i], 15, col, false)
		if now:
			draw_rect(r.grow(2), STAMP, false, 2.0)
			var t: int = int(_case.get("timer", 0))
			if t > 0 and stage != CASE_RUMORS:
				_text(r.position + Vector2(8, 50), "%d с" % t, 17, PAPER, true)


func _draw_evidence(b: Rect2) -> void:
	var r: Rect2 = Rect2(b.position.x + 470, b.position.y + 92, 486, 40)
	_paper(r, 0.4, PAPER)
	var ev: float = float(_case.get("evidence", 0.0))
	var bar: Rect2 = Rect2(r.position + Vector2(96, 14), Vector2(r.size.x - 112, 12))
	_text(r.position + Vector2(12, 26), "УЛИКИ %d" % roundi(ev), 15, INK, false)
	draw_rect(bar, Color("#cbbd9c"))
	draw_rect(Rect2(bar.position, Vector2(bar.size.x * clampf(ev / 100.0, 0.0, 1.0), bar.size.y)), STAMP)
	for mark in [["проверка", _data.bal_f("case_check_evidence")], ["ордер", _data.bal_f("case_warrant_evidence")]]:
		var mx: float = bar.position.x + bar.size.x * float(mark[1]) / 100.0
		draw_line(Vector2(mx, bar.position.y - 4), Vector2(mx, bar.end.y + 4), INK, 2.0)
		_text(Vector2(mx - 22, bar.position.y - 4), str(mark[0]), 11, INK_SOFT, false)


func _card(c: Dictionary, i: int) -> void:
	var r: Rect2 = c["rect"]
	var kind: String = str(c["kind"])
	var tilt: float = [-2.5, 1.8, -1.2, 2.6, -2.0, 1.1][i % 6]
	_paper(r, tilt, PAPER if kind != "detective" else Color("#e6dcc0"))
	var photo: Rect2 = Rect2(r.position + Vector2(8, 10), Vector2(r.size.x - 16, r.size.y * 0.42))
	draw_rect(photo, Color("#3d3a36") if kind != "address" else Color("#4a463f"))
	match kind: # a tiny silhouette in the photo
		"detective":
			var cx: Vector2 = photo.get_center() + Vector2(0, 4)
			draw_rect(Rect2(cx + Vector2(-16, -8), Vector2(32, 4)), Color("#1a1816"))
			draw_rect(Rect2(cx + Vector2(-9, -18), Vector2(18, 11)), Color("#1a1816"))
			draw_rect(Rect2(cx + Vector2(-11, -4), Vector2(22, 16)), Color("#2b2723"))
		"room":
			for k in range(3):
				draw_rect(Rect2(photo.position + Vector2(10 + k * 34, photo.size.y - 14), Vector2(22, 10)), Color("#8a6a3a"))
		_:
			var base: Vector2 = photo.position + Vector2(photo.size.x * 0.5, photo.size.y - 4)
			draw_rect(Rect2(base + Vector2(-26, -26), Vector2(52, 26)), Color("#7d6a55"))
			draw_colored_polygon(PackedVector2Array([base + Vector2(-30, -26), base + Vector2(30, -26), base + Vector2(0, -38)]), Color("#5a4a3c"))
	_text(Vector2(r.position.x + 9, photo.end.y + 19), str(c["title"]), 14 if kind == "address" else 13, INK, true, r.size.x - 16)
	_text(Vector2(r.position.x + 9, photo.end.y + 35), str(c["sub"]), 11, INK_SOFT, false, r.size.x - 16)
	if kind == "address":
		_text(Vector2(r.end.x - 60, r.end.y - 9), "АДРЕС", 13, STAMP, true)
	var pin: Vector2 = r.get_center() + Vector2(0, -r.size.y * 0.5 + 8)
	draw_circle(pin + Vector2(1.5, 2), 6.0, Color(0, 0, 0, 0.35))
	draw_circle(pin, 6.0, PIN if kind != "detective" else Color("#2f6fb3"))
	draw_circle(pin + Vector2(-2, -2), 2.0, Color(1, 1, 1, 0.7))


func _thread(a: Vector2, b: Vector2, dashed: bool) -> void:
	var pts: PackedVector2Array = PackedVector2Array()
	var sag: float = clampf(a.distance_to(b) * 0.12, 8.0, 40.0)
	for k in range(17):
		var t: float = float(k) / 16.0
		pts.append(a.lerp(b, t) + Vector2(0, sin(t * PI) * sag))
	var shadow: PackedVector2Array = PackedVector2Array()
	for p in pts:
		shadow.append(p + Vector2(2, 3))
	if dashed:
		for k2 in range(0, pts.size() - 1, 2):
			draw_line(pts[k2], pts[k2 + 1], Color("#2f6fb3"), 2.0)
		return
	draw_polyline(shadow, Color(0, 0, 0, 0.3), 2.0, true)
	draw_polyline(pts, THREAD, 2.5, true)


func _paper(r: Rect2, tilt_deg: float, col: Color) -> void:
	var c: Vector2 = r.get_center()
	var h: Vector2 = r.size * 0.5
	var rot: float = deg_to_rad(tilt_deg)
	var corners: PackedVector2Array = PackedVector2Array()
	for v in [Vector2(-h.x, -h.y), Vector2(h.x, -h.y), Vector2(h.x, h.y), Vector2(-h.x, h.y)]:
		corners.append(c + (v as Vector2).rotated(rot))
	var sh: PackedVector2Array = PackedVector2Array()
	for p in corners:
		sh.append(p + Vector2(3, 4))
	draw_colored_polygon(sh, Color(0, 0, 0, 0.3))
	draw_colored_polygon(corners, col)


func _text(pos: Vector2, s: String, font_size: int, col: Color, title: bool, width: float = -1.0) -> void:
	var f: Font = _font_title if title and _font_title != null else _font_body
	if f == null:
		f = get_theme_default_font()
	draw_string(f, pos, s, HORIZONTAL_ALIGNMENT_LEFT, width, font_size, col)
