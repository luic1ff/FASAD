extends Control
# «Регионы»: the trade routes screen. Left: the list of routes, or the editor of one (its trucks and two
# stops with blocks for what is unloaded and loaded). Right: the map, a click on a town or the trader
# makes it a stop. The server checks every route again (src/sim/routes.gd).

const GameDataScript = preload("res://src/sim/game_data.gd")
const TEXT: Color = Color("#fff1d5")
const MUTED: Color = Color("#9fb3ae")
const GOLD: Color = Color("#f3cf87")
const BRASS: Color = Color("#8d7a4f")
const GOOD: Color = Color("#7fd69a")
const MID: Color = Color("#f0c060")
const BAD: Color = Color("#ff8f7a")
const ISSUES: Dictionary = {"no_road": "нет дороги", "gone": "места больше нет", "loading": "грузится", "empty": "ждёт товар", "paused": "на паузе", "": "в пути"}

var _hud: Object = null # region_hud.gd: shared label, title, glyph and panel makers
var _view: Node = null
var _net: Node = null
var _data: GameDataScript = null
var _map: Control = null
var _left: VBoxContainer
var _error: Label
var _picker: PanelContainer
var _draft: Dictionary = {} # the route being edited: {"id", "name", "trucks": [ids], "stops": [stop or {}, stop or {}]}
var _editing: bool = false
var _key: String = "" # what the left side shows now


func setup(hud: Object, view: Node, net: Node, data: GameDataScript) -> void:
	_hud = hud
	_view = view
	_net = net
	_data = data
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	var back: ColorRect = ColorRect.new()
	back.color = Color("#0c1c20")
	back.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(back)
	back.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	add_child(col)
	col.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	col.offset_left = 18
	col.offset_right = -18
	col.offset_top = 6
	col.offset_bottom = -12
	var top: HBoxContainer = HBoxContainer.new()
	col.add_child(top)
	var balance: Control = Control.new()
	balance.custom_minimum_size.x = 40
	top.add_child(balance)
	var plate: PanelContainer = PanelContainer.new()
	var ps: StyleBoxFlat = _box(Color("#1c3a40"), BRASS)
	ps.content_margin_left = 60
	ps.content_margin_right = 60
	plate.add_theme_stylebox_override("panel", ps)
	plate.add_child(_title("Торговые маршруты", 26))
	plate.size_flags_horizontal = Control.SIZE_EXPAND | Control.SIZE_SHRINK_CENTER
	top.add_child(plate)
	var x: Button = _button("✕", close, 18)
	x.custom_minimum_size = Vector2(40, 36)
	x.tooltip_text = "Закрыть (Esc)"
	x.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	top.add_child(x)
	var body: HBoxContainer = HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 14)
	col.add_child(body)
	var side: PanelContainer = PanelContainer.new()
	side.custom_minimum_size.x = 560
	side.add_theme_stylebox_override("panel", _box(Color("#142b30"), BRASS))
	body.add_child(side)
	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	side.add_child(scroll)
	_left = VBoxContainer.new()
	_left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_left.add_theme_constant_override("separation", 10)
	scroll.add_child(_left)
	var sea: PanelContainer = PanelContainer.new()
	sea.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sea.add_theme_stylebox_override("panel", _box(Color("#10262b"), BRASS))
	body.add_child(sea)
	_map = _hud.call("new_world_map")
	_map.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_map.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_map.connect("picked", _on_map)
	sea.add_child(_map)
	_error = _label("", 15, BAD)
	_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_picker = PanelContainer.new()
	_picker.add_theme_stylebox_override("panel", _box(Color("#1c3a40"), GOLD))
	_picker.visible = false
	add_child(_picker)
	if _net != null:
		_net.connect("command_rejected", func(why: String) -> void:
			if visible:
				_error.text = why)
		_net.connect("command_succeeded", func(action: String, _d: Dictionary) -> void:
			if visible and action == "route_save":
				_editing = false
				_key = "")


func open() -> void:
	visible = true
	move_to_front()
	_key = ""
	_error.text = ""
	get_tree().call_group("game_audio", "play_cue", "ui.open")
	refresh()


func close() -> void:
	if visible:
		visible = false
		_picker.visible = false
		get_tree().call_group("game_audio", "play_cue", "ui.close")


# Esc: the picker first, then the editor, then the window.
func back() -> void:
	if _picker.visible:
		_picker.visible = false
	elif _editing:
		_editing = false
		_key = ""
		refresh()
	else:
		close()


# After every snapshot. The editor is the player's own draft: only the free trucks around it change.
func refresh() -> void:
	if not visible or not bool(_view.call("is_active")):
		return
	var routes: Array = (_view.call("my_player") as Dictionary).get("routes", [])
	var key: String = "edit" + str(_draft) + str(_free_trucks()) if _editing else "list" + str(routes)
	if key != _key:
		_key = key
		for c in _left.get_children():
			_left.remove_child(c)
			if c != _error:
				c.queue_free()
		if _editing:
			_show_editor()
		else:
			_show_list(routes)
	_show_map(routes)


# ---------------------------------------------------------------- places

# Every place a route may stop at: {"kind", "at", "tile", "name"}.
func places() -> Array:
	var out: Array = []
	var map: Object = _view.get("map")
	var names: Array = map.get("district_names")
	for e_var in (_view.get("_buildings_by_id") as Dictionary).values():
		var e: Dictionary = e_var
		if int(e["owner"]) == int(_view.get("local_player_id")) and int(e.get("pool", -1)) == int(e["id"]):
			var t: Vector2i = Vector2i(int(e["x"]), int(e["y"]))
			var region: int = int(map.call("district_at", t))
			out.append({"kind": "town", "at": int(e["id"]), "tile": t, "name": "%s, %s" % [str(names[region]) if region >= 0 else "", str(_data.building_def(str(e["type"])).get("name", "")).to_lower()]})
	var traders: Array = map.get("traders")
	for i in range(traders.size()):
		var at: int = int(map.call("district_at", traders[i]))
		out.append({"kind": "trader", "at": i, "tile": traders[i], "name": "Купец, %s" % (str(names[at]) if at >= 0 else "")})
	return out


func _place_of(stop: Dictionary) -> Dictionary:
	for p in places():
		if not stop.is_empty() and str(p["kind"]) == str(stop["kind"]) and int(p["at"]) == int(stop["at"]):
			return p
	return {}


func _show_map(routes: Array) -> void:
	var marks: Array = []
	var links: Array = []
	for p in places():
		var order: int = 0
		if _editing:
			for i in range(2):
				if not (_draft["stops"][i] as Dictionary).is_empty() and str(_draft["stops"][i]["kind"]) == str(p["kind"]) and int(_draft["stops"][i]["at"]) == int(p["at"]):
					order = i + 1
		marks.append({"tile": p["tile"], "text": str(p["name"]).get_slice(",", 0), "town": str(p["kind"]) == "town", "order": order})
	for r in ([_draft] if _editing else routes):
		var a: Dictionary = _place_of(r["stops"][0])
		var b: Dictionary = _place_of(r["stops"][1])
		if not a.is_empty() and not b.is_empty():
			links.append([a["tile"], b["tile"]])
	_map.set("marks", marks)
	_map.set("links", links)
	_map.queue_redraw()


# A click near a town or the trader.
func _on_map(tile: Vector2i) -> void:
	_picker.visible = false
	var best: Dictionary = {}
	var best_d: float = 22.0
	for p in places():
		var d: float = Vector2(tile).distance_to(Vector2(p["tile"]))
		if d < best_d:
			best_d = d
			best = p
	if best.is_empty():
		return
	if not _editing:
		_start({})
	pick_place(best)


# Puts the place into the first empty stop; a chosen one is taken off; both taken = the second changes.
func pick_place(p: Dictionary) -> void:
	for i in range(2):
		var s: Dictionary = _draft["stops"][i]
		if not s.is_empty() and str(s["kind"]) == str(p["kind"]) and int(s["at"]) == int(p["at"]):
			_draft["stops"][i] = {}
			refresh()
			return
	var slot: int = 0 if (_draft["stops"][0] as Dictionary).is_empty() else 1
	_draft["stops"][slot] = {"kind": p["kind"], "at": p["at"], "keep": 10 if str(p["kind"]) == "town" else 0, "load": [], "unload": []}
	_error.text = ""
	get_tree().call_group("game_audio", "play_cue", "ui.select")
	refresh()


# ---------------------------------------------------------------- the list

func _show_list(routes: Array) -> void:
	var add: Button = _button("＋  Новый маршрут", func() -> void: _start({}), 18)
	add.custom_minimum_size.y = 46
	_left.add_child(add)
	if routes.is_empty():
		_left.add_child(_note("Маршрутов пока нет. Маршрут соединяет два места: ваш город и купца или два ваших города. Грузовики сами ездят туда и обратно: в одном месте загружают, в другом выгружают.\n\nНажмите «Новый маршрут» или кликните место на карте."))
	for r in routes:
		_left.add_child(_route_row(r))
	_left.add_child(_error)


func _route_row(r: Dictionary) -> Control:
	var id: int = int(r["id"])
	var p: PanelContainer = PanelContainer.new()
	p.add_theme_stylebox_override("panel", _box(Color("#1a353b"), Color(BRASS, 0.6)))
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	p.add_child(col)
	var head: HBoxContainer = HBoxContainer.new()
	col.add_child(head)
	var name: Label = _title(str(r["name"]), 18)
	name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name.clip_text = true
	head.add_child(name)
	var earned: int = int(r.get("earned", 0))
	if earned != 0:
		var el: Label = _label("%s$%d" % ["+" if earned > 0 else "−", absi(earned)], 16, GOOD if earned > 0 else BAD)
		el.tooltip_text = "Сколько маршрут принёс или потратил у купца за всё время"
		el.mouse_filter = Control.MOUSE_FILTER_STOP
		head.add_child(el)
	for i in range(2):
		var s: Dictionary = r["stops"][i]
		var line: HBoxContainer = HBoxContainer.new()
		line.add_theme_constant_override("separation", 5)
		var pl: Dictionary = _place_of(s)
		var where: Label = _label("%d. %s" % [i + 1, str(pl.get("name", "места больше нет"))], 15, TEXT if not pl.is_empty() else BAD)
		where.custom_minimum_size.x = 230
		where.clip_text = true
		line.add_child(where)
		for g in s["unload"]:
			line.add_child(_label("▼", 13, MID))
			line.add_child(_hud.call("_good_glyph", str(g), 20.0))
		for item in s["load"]:
			line.add_child(_label("▲%d" % int(item[1]), 13, GOOD))
			line.add_child(_hud.call("_good_glyph", str(item[0]), 20.0))
		col.add_child(line)
	var states: PackedStringArray = []
	var bad: bool = false
	for t in r["trucks"]:
		states.append(str(ISSUES.get(str(t[1]), str(t[1]))))
		bad = bad or str(t[1]) in ["no_road", "gone"]
	col.add_child(_label("Грузовиков: %d%s" % [(r["trucks"] as Array).size(), " · " + ", ".join(states) if not states.is_empty() else " — добавьте хотя бы один"], 14, BAD if bad or states.is_empty() else MUTED))
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	row.add_child(_button("Изменить", func() -> void: _start(r), 14))
	row.add_child(_button("Продолжить" if bool(r["paused"]) else "Пауза", func() -> void: _view.call("send", "route_pause", {"route": id, "on": 0 if bool(r["paused"]) else 1}), 14))
	row.add_child(_button("Удалить", func() -> void: _view.call("send", "route_delete", {"route": id}), 14))
	col.add_child(row)
	return p


# ---------------------------------------------------------------- the editor

func _start(r: Dictionary) -> void:
	var ids: Array = []
	for t in r.get("trucks", []):
		ids.append(int(t[0]))
	_draft = {"id": int(r.get("id", -1)), "name": str(r.get("name", "")), "trucks": ids, "stops": (r["stops"] as Array).duplicate(true) if r.has("stops") else [{}, {}]}
	_editing = true
	_error.text = ""
	_picker.visible = false
	_key = ""
	refresh()


# Own trucks that are on no route and not in the draft, the town's idle ones first.
func _free_trucks() -> Array:
	var out: Array = []
	for t_var in (_view.get("snapshot") as Dictionary).get("trucks", []):
		var t: Dictionary = t_var
		if int(t["owner"]) == int(_view.get("local_player_id")) and not (_draft.get("trucks", []) as Array).has(int(t["id"])):
			if not t.has("route") or int(t["route"]) == int(_draft.get("id", -2)):
				out.append(int(t["id"]))
	out.sort()
	return out


func _show_editor() -> void:
	_left.add_child(_title("Новый маршрут" if int(_draft["id"]) < 0 else "Изменить маршрут", 22))
	var name: LineEdit = LineEdit.new()
	name.placeholder_text = "Название маршрута"
	name.max_length = 24
	name.text = str(_draft["name"])
	name.text_changed.connect(func(v: String) -> void:
		_draft["name"] = v
		_key = "edit" + str(_draft) + str(_free_trucks())) # typing must not rebuild the field
	_left.add_child(name)
	_left.add_child(_title("Грузовики на маршруте", 17))
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var free: Array = _free_trucks()
	var add: Button = _button("＋", func() -> void:
		_draft["trucks"].append(free[0])
		_error.text = ""
		refresh(), 24)
	add.custom_minimum_size = Vector2(56, 56)
	add.disabled = free.is_empty() or (_draft["trucks"] as Array).size() >= _data.reg_i("route_trucks_max")
	add.tooltip_text = "Добавить грузовик"
	row.add_child(add)
	for id in _draft["trucks"]:
		var chip: Button = _button("", func() -> void:
			_draft["trucks"].erase(id)
			refresh(), 12)
		chip.custom_minimum_size = Vector2(56, 56)
		chip.icon = _hud.call("truck_icon")
		chip.expand_icon = true
		chip.tooltip_text = "Клик — снять с маршрута"
		row.add_child(chip)
	var info: Label = _label("Свободных: %d" % free.size(), 14, MUTED if not free.is_empty() else MID)
	info.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(info)
	if free.is_empty():
		row.add_child(_button("Купить $%d" % _data.bal_i("truck_cost"), func() -> void: _view.call("send", "buy_truck", {}), 14))
	_left.add_child(row)
	_left.add_child(_title("Остановки", 17))
	for i in range(2):
		_left.add_child(_stop_card(i))
	_left.add_child(_error)
	var bottom: HBoxContainer = HBoxContainer.new()
	bottom.add_theme_constant_override("separation", 10)
	var ok: Button = _button("Принять", _accept, 18)
	ok.custom_minimum_size = Vector2(170, 44)
	bottom.add_child(ok)
	var no: Button = _button("Отмена", back, 18)
	no.custom_minimum_size = Vector2(170, 44)
	bottom.add_child(no)
	_left.add_child(bottom)


func _stop_card(i: int) -> Control:
	var s: Dictionary = _draft["stops"][i]
	var next: bool = s.is_empty() and (i == 0 or not (_draft["stops"][0] as Dictionary).is_empty())
	var p: PanelContainer = PanelContainer.new()
	p.add_theme_stylebox_override("panel", _box(Color("#1a353b"), GOLD if next else Color(BRASS, 0.6)))
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	p.add_child(col)
	if s.is_empty():
		var l: Label = _label("%d.  Кликните место на карте  →" % (i + 1), 17, GOLD if next else MUTED)
		l.custom_minimum_size.y = 60
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		col.add_child(l)
		return p
	var head: HBoxContainer = HBoxContainer.new()
	var name: Label = _label("%d.  %s" % [i + 1, str(_place_of(s).get("name", "места больше нет"))], 17, GOLD)
	name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name.clip_text = true
	head.add_child(name)
	head.add_child(_button("✕", func() -> void:
		_draft["stops"][i] = {}
		refresh(), 14))
	col.add_child(head)
	var trader: bool = str(s["kind"]) == "trader"
	var blocks: HBoxContainer = HBoxContainer.new()
	blocks.add_theme_constant_override("separation", 8)
	var out: Label = _label("Продать" if trader else "Выгрузить", 15, MID)
	out.custom_minimum_size.x = 76
	blocks.add_child(out)
	for k in range(2):
		blocks.add_child(_block(i, "unload", k))
	var gap: Control = Control.new()
	gap.custom_minimum_size.x = 14
	blocks.add_child(gap)
	var into: Label = _label("Купить" if trader else "Загрузить", 15, GOOD)
	into.custom_minimum_size.x = 76
	blocks.add_child(into)
	for k2 in range(2):
		blocks.add_child(_block(i, "load", k2))
	col.add_child(blocks)
	if not trader:
		var keep: HBoxContainer = HBoxContainer.new()
		keep.add_theme_constant_override("separation", 6)
		keep.add_child(_label("Оставлять городу", 14, MUTED))
		for d in [-5, 5]:
			if d > 0:
				var v: Label = _label(str(int(s["keep"])), 16)
				v.custom_minimum_size.x = 34
				v.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
				keep.add_child(v)
			keep.add_child(_button("−" if d < 0 else "+", func() -> void:
				s["keep"] = clampi(int(s["keep"]) + d, 0, 200)
				refresh(), 15))
		col.add_child(keep)
	return p


# One of the two goods unloaded or loaded at a stop.
func _block(i: int, side: String, k: int) -> Button:
	var list: Array = _draft["stops"][i][side]
	var b: Button = _button("", _open_picker_at.bind(i, side, k), 14)
	b.custom_minimum_size = Vector2(58, 58)
	b.set_meta("block", "%d/%s/%d" % [i, side, k])
	if k >= list.size():
		b.text = "＋"
		b.modulate = Color(1, 1, 1, 0.75)
		return b
	var good: String = str(list[k][0]) if side == "load" else str(list[k])
	var g: Control = _hud.call("_good_glyph", good, 34.0)
	g.mouse_filter = Control.MOUSE_FILTER_IGNORE
	g.position = Vector2(12, 5 if side == "load" else 12)
	g.size = Vector2(34, 34)
	b.add_child(g)
	if side == "load":
		var n: Label = _label(str(int(list[k][1])), 13, TEXT)
		n.position = Vector2(0, 38)
		n.size = Vector2(58, 18)
		n.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		n.mouse_filter = Control.MOUSE_FILTER_IGNORE
		b.add_child(n)
	b.tooltip_text = str(_view.call("good_name", good))
	return b


# ---------------------------------------------------------------- choosing a good

func _open_picker_at(i: int, side: String, k: int) -> void:
	for b in _left.find_children("*", "Button", true, false):
		if str(b.get_meta("block", "")) == "%d/%s/%d" % [i, side, k]:
			_open_picker(i, side, k, b)
			return


func _open_picker(i: int, side: String, k: int, from: Control) -> void:
	for c in _picker.get_children():
		_picker.remove_child(c)
		c.queue_free()
	var s: Dictionary = _draft["stops"][i]
	var list: Array = s[side]
	var trader: bool = str(s["kind"]) == "trader"
	var snap: Dictionary = _view.get("snapshot")
	var stock: Dictionary = {} if trader else (_view.call("building_by_id", int(s["at"])) as Dictionary).get("stock", {})
	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	_picker.add_child(col)
	var what: String = {"unload": "Что продать" if trader else "Что выгрузить", "load": "Что купить" if trader else "Что загрузить"}[side]
	col.add_child(_title(what, 17))
	var grid: GridContainer = GridContainer.new()
	grid.columns = 5
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	col.add_child(grid)
	var goods: Array = (snap.get("market", {}) as Dictionary).keys() if trader else _data.goods.keys().filter(func(g: Variant) -> bool: return not _data.is_illegal(str(g)) and _data.accepts_good("town_hall", str(g)))
	if not trader: # what the town has comes first
		goods.sort_custom(func(a: Variant, c: Variant) -> bool: return int(stock.get(a, 0)) > int(stock.get(c, 0)))
	for g_var in goods:
		var good: String = str(g_var)
		var b: Button = _button("", func() -> void: choose(i, side, k, good), 12)
		b.custom_minimum_size = Vector2(84, 66)
		var gl: Control = _hud.call("_good_glyph", good, 28.0)
		gl.position = Vector2(28, 4)
		gl.size = Vector2(28, 28)
		gl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		b.add_child(gl)
		var price: String = str(int(stock.get(good, 0)))
		if trader:
			price = "$%d" % int((snap.get("market" if side == "unload" else "market_buy", {}) as Dictionary).get(good, 0))
		for part in [[str(_view.call("good_name", good)), 31, TEXT], [price, 47, GOLD if trader else MUTED]]:
			var l: Label = _label(str(part[0]), 12, part[2])
			l.clip_text = true # before the size, or a long name keeps its own width
			l.position = Vector2(2, int(part[1]))
			l.size = Vector2(80, 16)
			l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			l.mouse_filter = Control.MOUSE_FILTER_IGNORE
			b.add_child(l)
		grid.add_child(b)
	if k < list.size():
		var row: HBoxContainer = HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		if side == "load":
			row.add_child(_label("Сколько:", 14, MUTED))
			for n in [5, 10, 15, 20]:
				if n <= _data.reg_i("truck_slot"):
					var nb: Button = _button(str(n), func() -> void:
						list[k][1] = n
						_picker.visible = false
						refresh(), 14)
					nb.toggle_mode = true
					nb.set_pressed_no_signal(int(list[k][1]) == n)
					row.add_child(nb)
		row.add_child(_button("Убрать", func() -> void: _remove(i, side, k), 14))
		col.add_child(row)
	_picker.visible = true
	_picker.reset_size()
	var at: Vector2 = from.global_position - global_position + Vector2(0, from.size.y + 6.0)
	_picker.position = Vector2(clampf(at.x, 8.0, maxf(8.0, size.x - _picker.get_combined_minimum_size().x - 8.0)), clampf(at.y, 8.0, maxf(8.0, size.y - _picker.get_combined_minimum_size().y - 8.0)))
	_picker.move_to_front()


# Sets a block. A good loaded at one stop is unloaded at the other by itself, if it can be.
func choose(i: int, side: String, k: int, good: String) -> void:
	_picker.visible = false
	var list: Array = _draft["stops"][i][side]
	var mine: bool = side == "load"
	for j in range(list.size()):
		if j != k and (str(list[j][0]) if mine else str(list[j])) == good:
			return
	if k < list.size():
		if mine:
			_drop_unload(1 - i, str(list[k][0]))
			list[k][0] = good
		else:
			list[k] = good
	else:
		list.append([good, _data.reg_i("truck_slot")] if mine else good)
	var other: Dictionary = _draft["stops"][1 - i]
	if mine and not other.is_empty():
		var takes: bool = str(other["kind"]) == "town" or ((_view.get("snapshot") as Dictionary).get("market", {}) as Dictionary).has(good)
		if takes and not (other["unload"] as Array).has(good) and (other["unload"] as Array).size() < 2:
			other["unload"].append(good)
	_error.text = ""
	get_tree().call_group("game_audio", "play_cue", "ui.select")
	refresh()


func _remove(i: int, side: String, k: int) -> void:
	_picker.visible = false
	var list: Array = _draft["stops"][i][side]
	if side == "load":
		_drop_unload(1 - i, str(list[k][0]))
	list.remove_at(k)
	refresh()


func _drop_unload(i: int, good: String) -> void:
	if not (_draft["stops"][i] as Dictionary).is_empty():
		(_draft["stops"][i]["unload"] as Array).erase(good)


func _accept() -> void:
	for s in _draft["stops"]:
		if (s as Dictionary).is_empty():
			_error.text = "Выберите на карте два места."
			return
	if (_draft["trucks"] as Array).is_empty():
		_error.text = "Добавьте хотя бы один грузовик: кнопка «＋» вверху."
		return
	if str(_draft["name"]).strip_edges() == "":
		var ends: PackedStringArray = []
		for s2 in _draft["stops"]:
			ends.append(str(_place_of(s2).get("name", "")).get_slice(",", 0))
		_draft["name"] = " — ".join(ends).left(24)
	_error.text = ""
	_view.call("send", "route_save", {"route": int(_draft["id"]), "data": JSON.stringify({"name": _draft["name"], "trucks": _draft["trucks"], "stops": _draft["stops"]})})


# ---------------------------------------------------------------- widgets

func _box(bg: Color, border: Color) -> StyleBoxFlat:
	var sb: StyleBoxFlat = StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.set_content_margin_all(10)
	return sb


func _label(text: String, side: int = 15, color: Color = TEXT) -> Label:
	return _hud.call("_label", text, side, color)


func _title(text: String, side: int) -> Label:
	return _hud.call("_title", text, side)


func _note(text: String) -> Label:
	var l: Label = _label(text, 16, MUTED)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return l


func _button(text: String, cb: Callable, side: int) -> Button:
	return _hud.call("_button", text, cb, side)
