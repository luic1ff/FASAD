extends Control
# The statistics window of «Регионы» (screens laid out like Anno 1800's): town halls by region on the
# left, tabs on top, a table in the middle and the details of the picked row on the right.
# Data come from the server on request (NetService.request_stats), only while the window is open.

const Regions = preload("res://src/sim/regions.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")
const ChartScript = preload("res://src/client/ui/stats_chart.gd")

const TEXT: Color = Color("#fff3df")
const MUTED: Color = Color("#b8cac5")
const GOLD: Color = Color("#f3cf87")
const BRASS: Color = Color("#bca173")
const GOOD: Color = Color("#83e4bb")
const MID: Color = Color("#f2c366")
const BAD: Color = Color("#ff9984")
const SURFACE: Color = Color("#132b30")
const ROW: Color = Color("#19363c")
const PICKED: Color = Color("#3b5876")
const BAR_FILL: Color = Color("#3f8296")
const MADE_COL: Color = Color("#2fa37c")
const USED_COL: Color = Color("#d9772f")
const TIER_COLS: Array[Color] = [Color("#b98a2e"), Color("#4a90d9"), Color("#d9604a"), Color("#a06bd0")]
const ASK_SEC: float = 2.0
const LIST_W: float = 600.0

const TABS: Array = [["production", "Производство"], ["storage", "Хранилище"], ["finance", "Финансы"], ["people", "Население"]]
const FILTERS: Array = [["all", "stats", "Все товары"], ["people", "house", "Для жителей"], ["build", "build", "Стройматериалы"], ["raw", "mine", "Сырьё"], ["under", "crate", "Подполье"]]
const MATERIALS: Array[String] = ["wood", "brick", "steel", "concrete", "glass"]
const STATUS: Dictionary = {
	"ok": "работает", "no_workers": "нет рабочих рук", "no_input": "ждёт сырьё", "output_full": "склад полон",
	"no_road": "нет дороги", "sealed": "опечатано полицией", "no_customers": "нет покупателей",
}

var _hud: Object = null # region_hud.gd: shared label, title, glyph and panel makers
var _view: Node = null
var _net: Node = null
var _data: GameDataScript = null
var _goods: Array[String] = [] # every good of this mode, in catalogue order
var _groups: Dictionary = {} # filter -> Array of goods

var _report: Dictionary = {}
var _history: Array = []
var _world: int = -1
var _ask_in: float = 0.0
var _want_region: int = -1 # opened for a region before its halls are known

var _tab: String = "production"
var _hall: int = -1 # -1 = all towns
var _filter: String = "all"
var _search: String = ""
var _sort: String = "name"
var _sort_down: bool = false
var _good: String = "" # picked good ("" = all, storage tab only)
var _tier: int = 0
var _money_row: String = "taxes"
var _right: Dictionary = {"production": 0, "storage": 2, "people": 1} # tab -> page of the right side

var _tab_btns: Dictionary = {}
var _filter_btns: Dictionary = {}
var _halls_box: VBoxContainer
var _goal: Label # the goal of the match
var _head: Label
var _head_sub: Label
var _go_btn: Button
var _tools: HBoxContainer
var _cols: HBoxContainer
var _list: VBoxContainer
var _list_scroll: ScrollContainer
var _list_foot: VBoxContainer
var _side_head: HBoxContainer
var _side_tabs: HBoxContainer
var _side: VBoxContainer
var _side_scroll: ScrollContainer
var _chart: Control


func setup(hud: Object, view: Node, net: Node, data: GameDataScript) -> void:
	_hud = hud
	_view = view
	_net = net
	_data = data
	_collect_goods()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT) # already in the tree: offsets must follow too
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	if _net != null:
		_net.connect("stats_received", _on_report)
	_build()


func open(region: int, tab: String) -> void:
	_want_region = region
	if region < 0:
		_hall = -1
	if tab != "":
		_tab = tab
	visible = true
	move_to_front()
	_ask_in = 0.0
	get_tree().call_group("game_audio", "play_cue", "ui.open")
	_pick_wanted()
	_refresh()


func close() -> void:
	if visible:
		visible = false
		get_tree().call_group("game_audio", "play_cue", "ui.close")


func _process(delta: float) -> void:
	if not visible or _net == null:
		return
	if int(_net.get("world_id")) != _world: # another match: nothing known about it yet
		_world = int(_net.get("world_id"))
		_report = {}
		_history = []
		_hall = -1
		_refresh()
	_ask_in -= delta
	if _ask_in <= 0.0:
		_ask_in = ASK_SEC
		_net.call("request_stats", _last_minute())


func _last_minute() -> int:
	return -1 if _history.is_empty() else int(_history[_history.size() - 1]["m"])


func _on_report(report: Dictionary) -> void:
	if int(report.get("minute", 0)) < _last_minute():
		_history = [] # the match started over
	_report = report
	for s in report.get("history", []):
		if int(s["m"]) > _last_minute():
			_history.append(s)
	while _history.size() > 90:
		_history.pop_front()
	_pick_wanted()
	if _hall >= 0 and _hall_row(_hall).is_empty():
		_hall = -1
	if visible:
		_refresh()


func _pick_wanted() -> void:
	if _want_region < 0 or _report.is_empty():
		return
	for h in _report["halls"]:
		if int(h["region"]) == _want_region:
			_hall = int(h["id"])
			break
	_want_region = -1


# ---------------------------------------------------------------- data of the picked town hall(s)

func _collect_goods() -> void:
	var raw: Array[String] = []
	var rooms: Array = _data.regions.get("underground_rooms", [])
	var made: Dictionary = {}
	for type_id in _data.buildings.keys():
		var def: Dictionary = _data.building_def(str(type_id))
		if not def.has("recipe") or not (def.has("group") or rooms.has(type_id)):
			continue
		for g in (def["recipe"].get("outputs", {}) as Dictionary).keys():
			made[g] = true
			if str(def.get("group", "")) == "raw":
				raw.append(str(g))
	var eaten: Array[String] = []
	for t in range(_data.region_tier_count()):
		for g2 in (_data.region_tier(t).get("goods", {}) as Dictionary).keys():
			if not eaten.has(str(g2)):
				eaten.append(str(g2))
	var illegal: Array[String] = []
	for g3 in made.keys():
		if bool((_data.goods.get(g3, {}) as Dictionary).get("illegal", false)):
			illegal.append(str(g3))
	for part in [eaten, MATERIALS, raw, illegal, made.keys()]:
		for g4 in part:
			if made.has(g4) and not _goods.has(str(g4)):
				_goods.append(str(g4))
	_groups = {"all": _goods, "people": eaten, "build": MATERIALS, "raw": raw, "under": illegal}


func _hall_row(id: int) -> Dictionary:
	for h in _report.get("halls", []):
		if int(h["id"]) == id:
			return h
	return {}


func _econs() -> Array:
	var econ: Dictionary = _report.get("econ", {})
	return econ.values() if _hall < 0 else ([econ[_hall]] if econ.has(_hall) else [])


# good -> [made, made at full work, workshops use, residents want, in store, room]
func _good_data(good: String) -> Array:
	var out: Array = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
	for e in _econs():
		var v: Array = (e["goods"] as Dictionary).get(good, [])
		for i in range(v.size()):
			out[i] = float(out[i]) + float(v[i])
	return out


func _tiers() -> Array:
	var out: Array = []
	for _t in range(_data.region_tier_count()):
		out.append([0, 0.0, 0, 0.0, 0.0, 0, 0.0, {}])
	for e in _econs():
		for t in range(out.size()):
			var src: Array = e["tiers"][t]
			for i in range(7):
				out[t][i] += src[i]
			for n in (src[7] as Dictionary).keys():
				out[t][7][n] = float((out[t][7] as Dictionary).get(n, 0.0)) + float(src[7][n])
	return out


# kind "store" | "trade" | "buy" -> good -> [units, money] in the last minute
func _sales(kind: String) -> Dictionary:
	var out: Dictionary = {}
	var all: Dictionary = _report.get("sales", {})
	for id in all.keys():
		if _hall >= 0 and int(id) != _hall:
			continue
		for g in (all[id][kind] as Dictionary).keys():
			var row: Array = all[id][kind][g]
			var old: Array = out.get(g, [0, 0.0])
			out[g] = [int(old[0]) + int(row[0]), float(old[1]) + float(row[1])]
	return out


func _sold(good: String) -> float:
	return float((_sales("store").get(good, [0, 0.0]) as Array)[1]) + float((_sales("trade").get(good, [0, 0.0]) as Array)[1])


func _price(good: String) -> int: # what the neutral trader pays now, 0 = does not buy it
	var base: float = float((_data.reg_dict("trader").get("goods", {}) as Dictionary).get(good, 0))
	return 0 if base <= 0.0 else maxi(1, roundi(base * float((_report.get("market", {}) as Dictionary).get(good, 1.0))))


# Points of the history: value.call(hall sample) summed over the picked halls.
func _points(value: Callable) -> Array:
	var out: Array = []
	for s in _history:
		var total: float = 0.0
		var any: bool = false
		for id in (s["h"] as Dictionary).keys():
			if _hall < 0 or int(id) == _hall:
				total += float(value.call(s["h"][id]))
				any = true
		if any:
			out.append(Vector2(float(s["m"]), total))
	return out


# ---------------------------------------------------------------- frame

func _build() -> void:
	var back: ColorRect = ColorRect.new()
	back.color = Color("#0c1c20")
	back.set_anchors_preset(Control.PRESET_FULL_RECT)
	back.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(back)
	var col: VBoxContainer = VBoxContainer.new()
	col.set_anchors_preset(Control.PRESET_FULL_RECT)
	col.offset_left = 18
	col.offset_right = -18
	col.offset_top = 6
	col.offset_bottom = -12
	col.add_theme_constant_override("separation", 8)
	add_child(col)

	var top: HBoxContainer = HBoxContainer.new()
	col.add_child(top)
	_goal = _label("", 15)
	_goal.add_theme_color_override("font_color", MUTED)
	_goal.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_goal)
	var balance: Control = Control.new()
	balance.custom_minimum_size = Vector2(40, 0)
	top.add_child(balance)
	top.add_child(_gap())
	var plate: PanelContainer = PanelContainer.new()
	var ps: StyleBoxFlat = _box(Color("#1c3a40"), BRASS)
	ps.content_margin_left = 60
	ps.content_margin_right = 60
	ps.corner_radius_bottom_left = 14
	ps.corner_radius_bottom_right = 14
	plate.add_theme_stylebox_override("panel", ps)
	plate.add_child(_title("Статистика", 26))
	top.add_child(plate)
	top.add_child(_gap())
	var x: Button = _button("✕", close, 18)
	x.custom_minimum_size = Vector2(40, 36)
	x.tooltip_text = "Закрыть (Esc)"
	x.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	top.add_child(x)

	var body: HBoxContainer = HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 16)
	col.add_child(body)

	var left: ScrollContainer = ScrollContainer.new()
	left.custom_minimum_size.x = 205
	left.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body.add_child(left)
	_halls_box = VBoxContainer.new()
	_halls_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_halls_box.add_theme_constant_override("separation", 5)
	left.add_child(_halls_box)

	var main: VBoxContainer = VBoxContainer.new()
	main.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main.add_theme_constant_override("separation", 0)
	body.add_child(main)
	var tabs: HBoxContainer = HBoxContainer.new()
	tabs.add_theme_constant_override("separation", 4)
	main.add_child(tabs)
	for t in TABS:
		var b: Button = _button(str(t[1]), _set_tab.bind(str(t[0])), 17)
		b.custom_minimum_size = Vector2(150, 36)
		tabs.add_child(b)
		_tab_btns[str(t[0])] = b
	var page: PanelContainer = PanelContainer.new()
	page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var page_box: StyleBoxFlat = _box(SURFACE, BRASS)
	page_box.set_content_margin_all(14)
	page.add_theme_stylebox_override("panel", page_box)
	main.add_child(page)
	var split: HBoxContainer = HBoxContainer.new()
	split.add_theme_constant_override("separation", 22)
	page.add_child(split)

	var mid: VBoxContainer = VBoxContainer.new()
	mid.custom_minimum_size.x = LIST_W
	mid.add_theme_constant_override("separation", 6)
	split.add_child(mid)
	var head_row: HBoxContainer = HBoxContainer.new()
	head_row.add_theme_constant_override("separation", 10)
	mid.add_child(head_row)
	_head = _title("", 21)
	head_row.add_child(_head)
	_head_sub = _label("", 15, MUTED)
	_head_sub.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	head_row.add_child(_head_sub)
	head_row.add_child(_gap())
	_go_btn = _button("Показать", _go_to_hall, 14)
	_go_btn.tooltip_text = "Перелететь к этой ратуше"
	head_row.add_child(_go_btn)
	mid.add_child(HSeparator.new())
	_tools = HBoxContainer.new()
	_tools.add_theme_constant_override("separation", 3)
	mid.add_child(_tools)
	for f in FILTERS:
		var fb: Button = _button("", _set_filter.bind(str(f[0])), 14)
		fb.custom_minimum_size = Vector2(38, 32)
		fb.tooltip_text = str(f[2])
		var g: Control = _glyph("ui", str(f[1]), TEXT, 20.0)
		g.set_anchors_and_offsets_preset(Control.PRESET_CENTER, Control.PRESET_MODE_MINSIZE)
		g.mouse_filter = Control.MOUSE_FILTER_IGNORE
		fb.add_child(g)
		_tools.add_child(fb)
		_filter_btns[str(f[0])] = fb
	var edit: LineEdit = LineEdit.new()
	edit.placeholder_text = "Поиск товара"
	edit.clear_button_enabled = true
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edit.text_changed.connect(func(s: String) -> void:
		_search = s.strip_edges().to_lower()
		_refresh())
	_tools.add_child(edit)
	_cols = HBoxContainer.new()
	_cols.add_theme_constant_override("separation", 4)
	mid.add_child(_cols)
	_list_scroll = ScrollContainer.new()
	_list_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	mid.add_child(_list_scroll)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 3)
	_list_scroll.add_child(_list)
	_list_foot = VBoxContainer.new()
	mid.add_child(_list_foot)

	var right: VBoxContainer = VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 6)
	split.add_child(right)
	_side_head = HBoxContainer.new()
	_side_head.custom_minimum_size.y = 32
	_side_head.add_theme_constant_override("separation", 8)
	right.add_child(_side_head)
	right.add_child(HSeparator.new())
	_side_tabs = HBoxContainer.new()
	_side_tabs.add_theme_constant_override("separation", 3)
	right.add_child(_side_tabs)
	_chart = ChartScript.new()
	_chart.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_child(_chart)
	_side_scroll = ScrollContainer.new()
	_side_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_side_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right.add_child(_side_scroll)
	_side = VBoxContainer.new()
	_side.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_side.add_theme_constant_override("separation", 4)
	_side_scroll.add_child(_side)


func _set_tab(tab: String) -> void:
	_tab = tab
	_sort = "name"
	_sort_down = false
	_list_scroll.scroll_vertical = 0
	_refresh()


func _set_filter(filter: String) -> void:
	_filter = filter
	_list_scroll.scroll_vertical = 0
	_refresh()


func _set_sort(key: String) -> void:
	_sort_down = not _sort_down if _sort == key else key != "name"
	_sort = key
	_refresh()


func _set_hall(id: int) -> void:
	_hall = id
	_refresh()


func _set_page(page: int) -> void:
	_right[_tab] = page
	_refresh()


func _go_to_hall() -> void:
	var h: Dictionary = _hall_row(_hall)
	if not h.is_empty():
		_fly(Vector2i(int(h["x"]), int(h["y"])))


func _fly(tile: Vector2i) -> void:
	close()
	_view.call("focus_tile", tile)


func _refresh() -> void:
	_goal.text = str(_hud.call("goal_text"))
	for k in _tab_btns.keys():
		_mark(_tab_btns[k], k == _tab, Color("#1c3a40"))
	for f in _filter_btns.keys():
		_mark(_filter_btns[f], f == _filter, Color("#10262b"))
	for box in [_halls_box, _cols, _list, _list_foot, _side_head, _side_tabs, _side]:
		for c in (box as Node).get_children():
			(box as Node).remove_child(c)
			c.queue_free()
	_refresh_halls()
	_tools.visible = _tab in ["production", "storage"]
	_chart.visible = false
	_side_scroll.visible = true
	if _report.is_empty():
		_list.add_child(_note("Загружаю данные…"))
		return
	if (_report["halls"] as Array).is_empty():
		_list.add_child(_note("Сначала поставьте ратушу: статистика появится вместе с городом."))
		return
	match _tab:
		"production":
			_production()
		"storage":
			_storage()
		"finance":
			_finance()
		_:
			_people()


func _refresh_halls() -> void:
	var names: Array = (_view.get("map") as Object).get("district_names") if _view.get("map") != null else []
	_halls_box.add_child(_hall_btn("Все города", "map", -1))
	var rows: Array = (_report.get("halls", []) as Array).duplicate()
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["region"]) != int(b["region"]):
			return str(names[int(a["region"])]) < str(names[int(b["region"])])
		if str(a["kind"]) != str(b["kind"]):
			return str(a["kind"]) == "town"
		return int(a["id"]) < int(b["id"]))
	var region: int = -1
	var mini: int = 0
	_head.text = "Все города"
	_head_sub.text = "%d ратуш" % rows.size() if rows.size() != 1 else "1 ратуша"
	if rows.size() in [2, 3, 4]:
		_head_sub.text = "%d ратуши" % rows.size()
	_go_btn.visible = _hall >= 0
	for h in rows:
		if int(h["region"]) != region:
			region = int(h["region"])
			mini = 0
			_halls_box.add_child(_title(str(names[region]), 17))
		var text: String = "Ратуша · ур. %d" % int(h["level"])
		if str(h["kind"]) != "town":
			mini += 1
			text = "Мини-ратуша %d" % mini
		_halls_box.add_child(_hall_btn(text, "build" if str(h["kind"]) == "town" else "house", int(h["id"])))
		if int(h["id"]) == _hall:
			_head.text = text
			_head_sub.text = str(names[region])


func _hall_btn(text: String, icon: String, id: int) -> Control:
	var on: bool = id == _hall
	var row: PanelContainer = _row(on, _set_hall.bind(id))
	var h: HBoxContainer = row.get_child(0)
	h.custom_minimum_size.y = 30
	h.add_child(_glyph("ui", icon, GOLD if on else MUTED, 20.0))
	h.add_child(_label(text, 16, TEXT))
	return row


# ---------------------------------------------------------------- goods: production and storage

func _good_rows(key_of: Callable) -> Array[String]:
	var out: Array[String] = []
	for g in _goods:
		if not (_groups[_filter] as Array).has(g):
			continue
		if _search != "" and not str(_view.call("good_name", g)).to_lower().contains(_search):
			continue
		out.append(g)
	if _sort != "name":
		var keys: Dictionary = {}
		for g2 in out:
			keys[g2] = float(key_of.call(g2))
		out.sort_custom(func(a: String, b: String) -> bool:
			if keys[a] == keys[b]:
				return _goods.find(a) < _goods.find(b)
			return keys[a] > keys[b] if _sort_down else keys[a] < keys[b])
	elif _sort_down:
		out.reverse()
	return out


func _production() -> void:
	_col("name", "Товар", 346.0, "Синяя шкала: какую часть выпуска забирают жители и мастерские. Красная — нужно больше, чем делается.", HORIZONTAL_ALIGNMENT_LEFT)
	_col("balance", "Баланс", 72.0, "Произведено минус нужно, в минуту")
	_col("load", "Загрузка", 80.0, "Какую часть времени мастерские работают")
	_col("made", "Выпуск", 72.0, "Сколько производится в минуту")
	var rows: Array[String] = _good_rows(func(g: String) -> float:
		var v: Array = _good_data(g)
		match _sort:
			"balance":
				return float(v[0]) - float(v[2]) - float(v[3])
			"load":
				return float(v[0]) / float(v[1]) if float(v[1]) > 0.0 else -1.0
		return float(v[0]))
	if _good == "" or not rows.has(_good):
		_good = rows[0] if not rows.is_empty() else _good
	for good in rows:
		var v: Array = _good_data(good)
		var made: float = float(v[0])
		var bal: float = made - float(v[2]) - float(v[3])
		var row: PanelContainer = _row(good == _good, _pick_good.bind(good))
		var h: HBoxContainer = row.get_child(0)
		h.tooltip_text = str(_view.call("good_name", good))
		h.add_child(_hud.call("_good_glyph", good, 32.0))
		var nm: Label = _label(str(_view.call("good_name", good)), 16)
		nm.custom_minimum_size.x = 116
		nm.clip_text = true
		h.add_child(nm)
		var bars: VBoxContainer = VBoxContainer.new()
		bars.add_theme_constant_override("separation", 3)
		bars.mouse_filter = Control.MOUSE_FILTER_IGNORE
		for part in [["house", float(v[3]), "Жителям нужно %.1f, производится %.1f в минуту"], ["factory", float(v[2]), "Мастерским нужно %.1f, производится %.1f в минуту"]]:
			var line: HBoxContainer = HBoxContainer.new()
			line.tooltip_text = str(part[2]) % [float(part[1]), made]
			line.add_child(_glyph("ui", str(part[0]), MUTED, 15.0))
			line.add_child(_fill_bar("%s / %s" % [_n(float(part[1])), _n(made)], float(part[1]), made, 152.0))
			bars.add_child(line)
		h.add_child(bars)
		h.add_child(_num(("+" if bal > 0.05 else "") + _n(bal), 72.0, GOOD if bal > 0.05 else (BAD if bal < -0.05 else MUTED)))
		h.add_child(_num("%d%%" % roundi(made / float(v[1]) * 100.0) if float(v[1]) > 0.0 else "—", 80.0, TEXT if float(v[1]) > 0.0 else MUTED))
		h.add_child(_num(_n(made), 64.0, TEXT if made > 0.0 else MUTED))
		_list.add_child(row)
	if rows.is_empty():
		_list.add_child(_note("Таких товаров нет."))
		return
	_good_head(_good)
	_pages(["Динамика", "Мастерские"])
	if int(_right["production"]) == 0:
		_show_chart("Единиц в минуту", [
			{"name": "Производство", "color": MADE_COL, "points": _points(func(s: Dictionary) -> float: return float((s["g"].get(_good, [0, 0, 0]) as Array)[0]))},
			{"name": "Потребление", "color": USED_COL, "points": _points(func(s: Dictionary) -> float: return float((s["g"].get(_good, [0, 0, 0]) as Array)[1]))}])
	else:
		_makers("outputs", "Производят", "Этот товар здесь никто не делает.")
		_makers("inputs", "Перерабатывают", "")


func _makers(side: String, title: String, none: String) -> void:
	var rows: Array = []
	for e in _econs():
		for m in e["makers"]:
			if ((_data.building_def(str(m[1])).get("recipe", {}) as Dictionary).get(side, {}) as Dictionary).has(_good):
				rows.append(m)
	if rows.is_empty():
		if none != "":
			_side.add_child(_note(none))
		return
	_side.add_child(_title("%s: %d" % [title, rows.size()], 16))
	rows.sort_custom(func(a: Array, b: Array) -> bool: return float(a[6]) < float(b[6]) or (float(a[6]) == float(b[6]) and int(a[0]) < int(b[0])))
	for m2 in rows:
		var row: PanelContainer = _row(false, _fly.bind(Vector2i(int(m2[2]), int(m2[3]))))
		var h: HBoxContainer = row.get_child(0)
		h.tooltip_text = "Показать на карте"
		var names: VBoxContainer = VBoxContainer.new()
		names.add_theme_constant_override("separation", 0)
		names.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		names.mouse_filter = Control.MOUSE_FILTER_IGNORE
		names.add_child(_label(str(_data.building_def(str(m2[1])).get("name", m2[1])), 15))
		var st: String = "на паузе" if bool(m2[7]) else str(STATUS.get(m2[4], m2[4]))
		if str(m2[4]) == "no_input" and str(m2[5]) != "" and not bool(m2[7]):
			st = "нет сырья: " + str(_view.call("good_name", str(m2[5]))).to_lower()
		names.add_child(_label(st, 13, MUTED if str(m2[4]) == "ok" and not bool(m2[7]) else BAD))
		h.add_child(names)
		if int(m2[9]) > 0:
			h.add_child(_glyph("people", "", MUTED, 15.0))
			h.add_child(_label("%d/%d" % [int(m2[8]), int(m2[9])], 14, TEXT if int(m2[8]) >= int(m2[9]) else BAD))
		h.add_child(_fill_bar("%d%%" % roundi(float(m2[6]) * 100.0), float(m2[6]), 1.0, 84.0))
		_side.add_child(row)


func _storage() -> void:
	_col("name", "Товар", 206.0, "", HORIZONTAL_ALIGNMENT_LEFT)
	_col("stock", "На складе", 170.0, "Запас и вместимость складов")
	_col("trend", "Тренд", 66.0, "Как меняется запас за минуту при нынешнем производстве и спросе")
	_col("price", "Цена", 52.0, "Сколько сейчас платит купец за штуку")
	_col("sold", "Выручка", 66.0, "Продано в магазинах и купцу за последнюю минуту")
	var rows: Array[String] = _good_rows(func(g: String) -> float:
		var v: Array = _good_data(g)
		match _sort:
			"stock":
				return float(v[4])
			"trend":
				return float(v[0]) - float(v[2]) - float(v[3])
			"price":
				return float(_price(g))
		return _sold(g))
	if _good != "" and not rows.has(_good):
		_good = ""
	var all: PanelContainer = _row(_good == "", _pick_good.bind(""))
	(all.get_child(0) as HBoxContainer).custom_minimum_size.y = 28
	(all.get_child(0) as HBoxContainer).add_child(_label("Все товары", 16))
	_list.add_child(all)
	for good in rows:
		var v: Array = _good_data(good)
		var tr: float = float(v[0]) - float(v[2]) - float(v[3])
		if float(v[4]) < 1.0 and tr < 0.0:
			tr = 0.0 # an empty store cannot shrink
		var row: PanelContainer = _row(good == _good, _pick_good.bind(good))
		var h: HBoxContainer = row.get_child(0)
		h.add_child(_hud.call("_good_glyph", good, 26.0))
		var nm: Label = _label(str(_view.call("good_name", good)), 15)
		nm.custom_minimum_size.x = 162
		nm.clip_text = true
		h.add_child(nm)
		var room: float = float(v[5])
		h.add_child(_fill_bar("%d / %d" % [roundi(float(v[4])), roundi(room)] if room > 0.0 else str(roundi(float(v[4]))), float(v[4]), room, 170.0, false))
		h.add_child(_num(("▲ " if tr > 0.05 else ("▼ " if tr < -0.05 else "")) + _n(absf(tr)), 62.0, GOOD if tr > 0.05 else (BAD if tr < -0.05 else MUTED)))
		h.add_child(_num("$%d" % _price(good) if _price(good) > 0 else "—", 48.0, TEXT if _price(good) > 0 else MUTED))
		h.add_child(_num("$%d" % roundi(_sold(good)), 58.0, GOOD if _sold(good) > 0.0 else MUTED))
		_list.add_child(row)
	if _good == "":
		_side_head.add_child(_title("Все товары", 20))
	else:
		_good_head(_good)
	_pages(["Маршруты", "Торговля", "Динамика запасов"])
	match int(_right["storage"]):
		0:
			_routes()
		1:
			_trade()
		_:
			_show_chart("Единиц на складах", [{"name": "Запас", "color": MADE_COL, "points": _points(func(s: Dictionary) -> float:
				if _good != "":
					return float((s["g"].get(_good, [0, 0, 0]) as Array)[2])
				var total: float = 0.0
				for g2 in (s["g"] as Dictionary).values():
					total += float((g2 as Array)[2])
				return total)}])


func _routes() -> void:
	var names: Array = (_view.get("map") as Object).get("district_names")
	var region: int = int(_hall_row(_hall).get("region", -1))
	var any: bool = false
	for r in (_view.call("my_player") as Dictionary).get("routes", []):
		if (_good != "" and str(r["good"]) != _good) or (_hall >= 0 and int(r["src_region"]) != region and int(r["dst_region"]) != region):
			continue
		any = true
		var row: PanelContainer = _row(false, _fly.bind(Vector2i(int(r["dx"]), int(r["dy"]))))
		var h: HBoxContainer = row.get_child(0)
		h.add_child(_hud.call("_good_glyph", str(r["good"]), 22.0))
		var l: Label = _label("%s → %s" % [str(names[int(r["src_region"])]), str(names[int(r["dst_region"])])], 15)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		l.clip_text = true
		h.add_child(l)
		h.add_child(_fill_bar("%d / %d" % [int(r["have"]), int(r["target"])], float(r["have"]), float(r["target"]), 96.0, false))
		_side.add_child(row)
	if not any:
		_side.add_child(_note("Маршрутов нет. Выберите склад и добавьте в его карточке маршрут в другой город."))


func _trade() -> void:
	var any: bool = false
	for part in [["store", "Магазины — жителям"], ["trade", "Продано купцу"], ["buy", "Куплено у купца"]]:
		var sold: Dictionary = _sales(str(part[0]))
		var goods: Array = sold.keys().filter(func(g: Variant) -> bool: return _good == "" or str(g) == _good)
		if goods.is_empty():
			continue
		any = true
		_side.add_child(_title(str(part[1]), 16))
		goods.sort_custom(func(a: Variant, b: Variant) -> bool: return float(sold[a][1]) > float(sold[b][1]))
		for g2 in goods:
			_side.add_child(_detail(_hud.call("_good_glyph", str(g2), 22.0), "%s × %d" % [str(_view.call("good_name", str(g2))), int(sold[g2][0])], ("−$%d" if str(part[0]) == "buy" else "+$%d") % roundi(float(sold[g2][1])), BAD if str(part[0]) == "buy" else GOOD))
	if not any:
		_side.add_child(_note("За последнюю минуту торговли не было."))
	if _good != "" and _price(_good) > 0:
		_side.add_child(_note("Купец платит $%d за штуку." % _price(_good)))


func _pick_good(good: String) -> void:
	_good = good
	_refresh()


func _good_head(good: String) -> void:
	_side_head.add_child(_hud.call("_good_glyph", good, 28.0))
	_side_head.add_child(_title(str(_view.call("good_name", good)), 20))


# ---------------------------------------------------------------- finance

func _finance() -> void:
	var tiers: Array = _tiers()
	var taxes: float = 0.0
	var payers: int = 0
	for t in tiers:
		taxes += float(t[6])
		payers += int(t[0])
	var income: Array = [["taxes", "Налоги", "%d дом." % payers, taxes]]
	for part in [["store", "Магазины"], ["trade", "Продажи купцу"]]:
		var units: int = 0
		var money: float = 0.0
		for row in _sales(str(part[0])).values():
			units += int(row[0])
			money += float(row[1])
		income.append([part[0], part[1], "%d шт." % units, money])
	var bought: int = 0
	var spent: float = 0.0
	for row2 in _sales("buy").values():
		bought += int(row2[0])
		spent += float(row2[1])
	var upkeep: Dictionary = {}
	var count: int = 0
	var cost: float = 0.0
	for e in _econs():
		for type_id in (e["upkeep"] as Dictionary).keys():
			var u: Array = e["upkeep"][type_id]
			var old: Array = upkeep.get(type_id, [0, 0.0])
			upkeep[type_id] = [int(old[0]) + int(u[0]), float(old[1]) + float(u[1])]
			count += int(u[0])
			cost += float(u[1])
	var expense: Array = [["upkeep", "Содержание зданий", "%d шт." % count, cost], ["buy", "Закупки у купца", "%d шт." % bought, spent]]
	if _hall < 0: # shared by all towns
		income.append(["laundered", "Отмытые деньги", "", float(_report.get("laundered", 0))])
		expense.append(["trucks", "Грузовики", "%d шт." % int(_report["trucks"][0]), float(_report["trucks"][1])])
	var sum_in: float = 0.0
	var sum_out: float = 0.0
	var picked: Array = []
	for r in income:
		sum_in += float(r[3])
		picked = r if str(r[0]) == _money_row else picked
	for r2 in expense:
		sum_out += float(r2[3])
		picked = r2 if str(r2[0]) == _money_row else picked
	if picked.is_empty():
		_money_row = "taxes"
		picked = income[0]
	var net_sum: float = sum_in - sum_out
	_list.add_child(_total("Баланс в минуту", ("+" if net_sum >= 0.0 else "−") + "$%d" % roundi(absf(net_sum)), Color(0, 0, 0, 0), GOOD if net_sum >= 0.0 else BAD))
	_list.add_child(_total("Доход", "$%d" % roundi(sum_in), Color("#2f6b45"), TEXT))
	for r3 in income:
		_list.add_child(_money_line(r3, GOOD, "+"))
	_list.add_child(_total("Расходы", "$%d" % roundi(sum_out), Color("#8a4f1f"), TEXT))
	for r4 in expense:
		_list.add_child(_money_line(r4, BAD, "−"))
	if _hall < 0:
		_list.add_child(_note("На стройку и дороги за последнюю минуту: $%d. В баланс не входит — это разовые траты." % int(_report.get("construction", 0))))
	else:
		_list.add_child(_note("Грузовики, стройка и отмывание общие для всех городов — смотрите «Все города»."))

	_side_head.add_child(_title(str(picked[1]), 20))
	_side.add_child(_label("Детализация, в минуту", 15, MUTED))
	match _money_row:
		"taxes":
			for i in range(tiers.size()):
				_side.add_child(_detail(_glyph("tier", str(i), TIER_COLS[i % TIER_COLS.size()], 24.0), "%s (%d)" % [str(_data.region_tier(i).get("name", "")), roundi(float(tiers[i][1]))], "$%d" % roundi(float(tiers[i][6])), GOOD if float(tiers[i][6]) > 0.0 else MUTED))
		"store", "trade", "buy":
			var sold: Dictionary = _sales(_money_row)
			for g in sold.keys():
				_side.add_child(_detail(_hud.call("_good_glyph", str(g), 24.0), "%s × %d" % [str(_view.call("good_name", str(g))), int(sold[g][0])], "$%d" % roundi(float(sold[g][1])), TEXT if _money_row == "buy" else GOOD))
			if sold.is_empty():
				_side.add_child(_note("За последнюю минуту ничего не %s." % ("куплено" if _money_row == "buy" else "продано")))
		"upkeep":
			var types: Array = upkeep.keys()
			types.sort_custom(func(a: Variant, b: Variant) -> bool: return float(upkeep[a][1]) > float(upkeep[b][1]))
			for type_id2 in types:
				_side.add_child(_detail(_glyph("ui", "factory", MUTED, 22.0), "%s (%d)" % [str(_data.building_def(str(type_id2)).get("name", type_id2)), int(upkeep[type_id2][0])], "$%s" % _n(float(upkeep[type_id2][1])), TEXT))
			if types.is_empty():
				_side.add_child(_note("Пока платить не за что."))
		"trucks":
			_side.add_child(_detail(_glyph("ui", "truck", MUTED, 24.0), "Грузовики (%d)" % int(_report["trucks"][0]), "$%s" % _n(float(_report["trucks"][1])), TEXT))
		"laundered":
			_side.add_child(_note("Грязные деньги, которые за минуту стали чистыми через ваши бары и магазины."))


func _money_line(r: Array, color: Color, sign_text: String) -> Control:
	var row: PanelContainer = _row(str(r[0]) == _money_row, func() -> void:
		_money_row = str(r[0])
		_refresh())
	var h: HBoxContainer = row.get_child(0)
	h.custom_minimum_size.y = 26
	var l: Label = _label(str(r[1]), 16)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(l)
	h.add_child(_num(str(r[2]), 90.0, MUTED))
	var v: int = roundi(float(r[3]))
	h.add_child(_num(("" if v == 0 else sign_text) + "$%d" % v, 100.0, MUTED if v == 0 else color))
	return row


func _total(text: String, value: String, bg: Color, color: Color) -> Control:
	var p: PanelContainer = PanelContainer.new()
	var sb: StyleBoxFlat = _box(bg, Color(0, 0, 0, 0))
	sb.set_content_margin_all(6)
	p.add_theme_stylebox_override("panel", sb)
	var h: HBoxContainer = HBoxContainer.new()
	p.add_child(h)
	h.add_child(_title(text, 18))
	h.add_child(_gap())
	h.add_child(_label(value, 19, color))
	return p


# ---------------------------------------------------------------- population

func _people() -> void:
	var tiers: Array = _tiers()
	_tier = clampi(_tier, 0, tiers.size() - 1)
	for c in [["Сословие", 236.0, HORIZONTAL_ALIGNMENT_LEFT], ["Дома", 46.0, HORIZONTAL_ALIGNMENT_RIGHT], ["Жители", 200.0, HORIZONTAL_ALIGNMENT_RIGHT], ["Руки", 84.0, HORIZONTAL_ALIGNMENT_RIGHT]]:
		var l: Label = _num(str(c[0]), float(c[1]), GOLD)
		l.horizontal_alignment = c[2]
		_cols.add_child(l)
	for i in range(tiers.size()):
		var t: Array = tiers[i]
		var row: PanelContainer = _row(i == _tier, func() -> void:
			_tier = i
			_right["people"] = 0
			_refresh())
		var h: HBoxContainer = row.get_child(0)
		h.add_child(_glyph("tier", str(i), TIER_COLS[i % TIER_COLS.size()], 28.0))
		var nm: Label = _label(str(_data.region_tier(i).get("name", "")), 16)
		nm.custom_minimum_size.x = 190
		h.add_child(nm)
		h.add_child(_num(str(int(t[0])), 44.0, TEXT if int(t[0]) > 0 else MUTED))
		h.add_child(_fill_bar("%d / %d" % [roundi(float(t[1])), int(t[2])], float(t[1]), float(t[2]), 200.0, false))
		var hands: Label = _num("%d / %d" % [int(t[5]), floori(float(t[4]))], 80.0)
		hands.tooltip_text = "Занято здесь / дают здешние дома. Рабочие руки общие на все ваши города."
		hands.mouse_filter = Control.MOUSE_FILTER_PASS
		h.add_child(hands)
		_list.add_child(row)
	_list_foot.add_child(_title("Довольство", 17))
	var bars: HBoxContainer = HBoxContainer.new()
	bars.add_theme_constant_override("separation", 14)
	_list_foot.add_child(bars)
	for i2 in range(tiers.size()):
		bars.add_child(_mood(i2, float(tiers[i2][3]) / float(tiers[i2][0]) if int(tiers[i2][0]) > 0 else -1.0))

	_pages(["Потребности", "Динамика"])
	if int(_right["people"]) == 0:
		_side_head.add_child(_glyph("tier", str(_tier), TIER_COLS[_tier % TIER_COLS.size()], 28.0))
		_side_head.add_child(_title(str(_data.region_tier(_tier).get("name", "")), 20))
		var homes: int = int(tiers[_tier][0])
		if homes == 0:
			_side.add_child(_note("Таких домов здесь пока нет. Вот что им понадобится:"))
		for need in Regions.tier_needs(_data, _tier) + Regions.tier_options(_data, _tier):
			var frac: float = float((tiers[_tier][7] as Dictionary).get(need, 0.0)) / float(maxi(1, homes))
			var row2: HBoxContainer = HBoxContainer.new()
			row2.add_theme_constant_override("separation", 8)
			row2.add_child(_hud.call("_good_glyph", need, 24.0) if _data.goods.has(need) else _glyph("ui", need if need in ["market", "church"] else "house", MUTED, 24.0))
			var nl: Label = _label(Regions.need_name(_data, need), 16)
			nl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			row2.add_child(nl)
			if homes > 0:
				row2.add_child(_label("хватает" if frac >= 0.75 else ("мало" if frac >= 0.4 else "не хватает"), 14, GOOD if frac >= 0.75 else (MID if frac >= 0.4 else BAD)))
				row2.add_child(_fill_bar("%d%%" % roundi(frac * 100.0), frac, 1.0, 130.0, false))
			_side.add_child(row2)
	else:
		_side_head.add_child(_title("Население", 20))
		var series: Array = []
		for i3 in range(tiers.size()):
			series.append({"name": str(_data.region_tier(i3).get("name", "")), "color": TIER_COLS[i3 % TIER_COLS.size()], "points": _points(func(s: Dictionary) -> float: return float(s["p"][i3]))})
		_show_chart("Жителей", series)


# One column of the mood chart: 0..100 %, the tier's icon under it. mood < 0 = nobody lives here.
func _mood(tier: int, mood: float) -> Control:
	var col: VBoxContainer = VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override("separation", 3)
	col.tooltip_text = str(_data.region_tier(tier).get("name", ""))
	var val: Label = _label("—" if mood < 0.0 else "%d%%" % roundi(mood * 100.0), 15, MUTED if mood < 0.0 else TEXT)
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(val)
	var area: Control = Control.new()
	area.custom_minimum_size = Vector2(0, 84)
	area.mouse_filter = Control.MOUSE_FILTER_IGNORE
	area.draw.connect(func() -> void:
		area.draw_rect(Rect2(Vector2.ZERO, area.size), Color(0, 0, 0, 0.22))
		area.draw_line(Vector2(0, area.size.y * 0.5), Vector2(area.size.x, area.size.y * 0.5), Color(1, 1, 1, 0.12), 1.0)
		if mood > 0.0:
			var hh: float = area.size.y * clampf(mood, 0.0, 1.0)
			var sb: StyleBoxFlat = StyleBoxFlat.new()
			sb.bg_color = Color("#3f9a6c") if mood >= 0.75 else (Color("#b98a2e") if mood >= 0.4 else Color("#c2503c"))
			sb.corner_radius_top_left = 4
			sb.corner_radius_top_right = 4
			var w: float = minf(46.0, area.size.x)
			area.draw_style_box(sb, Rect2((area.size.x - w) * 0.5, area.size.y - hh, w, hh)))
	col.add_child(area)
	var g: Control = _glyph("tier", str(tier), TIER_COLS[tier % TIER_COLS.size()], 24.0)
	g.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	col.add_child(g)
	return col


# ---------------------------------------------------------------- small parts

func _pages(names: Array) -> void:
	for i in range(names.size()):
		var b: Button = _button(str(names[i]), _set_page.bind(i), 14)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_mark(b, int(_right[_tab]) == i, Color("#10262b"))
		_side_tabs.add_child(b)


func _show_chart(title: String, series: Array) -> void:
	_chart.visible = true
	_side_scroll.visible = false
	_chart.call("show_series", title, series, maxi(int(_report.get("minute", 0)), _last_minute()))


# A column header that sorts the table.
func _col(key: String, text: String, width: float, hint: String, align: int = HORIZONTAL_ALIGNMENT_RIGHT) -> void:
	var b: Button = _button(text + ((" ▼" if _sort_down else " ▲") if _sort == key else ""), _set_sort.bind(key), 13)
	b.flat = true
	b.custom_minimum_size = Vector2(width, 24)
	b.alignment = align as HorizontalAlignment
	b.clip_text = true
	b.tooltip_text = hint
	b.add_theme_color_override("font_color", TEXT if _sort == key else GOLD)
	for st in ["normal", "hover", "pressed", "focus"]:
		b.add_theme_stylebox_override(st, StyleBoxEmpty.new())
	_cols.add_child(b)


# A clickable table row; its first child is the HBox to fill.
func _row(on: bool, cb: Callable) -> PanelContainer:
	var p: PanelContainer = PanelContainer.new()
	var sb: StyleBoxFlat = _box(PICKED if on else ROW, GOLD if on else Color("#36494b"))
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	p.add_theme_stylebox_override("panel", sb)
	p.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	p.mouse_filter = Control.MOUSE_FILTER_PASS # the wheel still scrolls the list
	if not on:
		p.mouse_entered.connect(func() -> void: sb.bg_color = ROW.lightened(0.08))
		p.mouse_exited.connect(func() -> void: sb.bg_color = ROW)
	p.gui_input.connect(func(e: InputEvent) -> void:
		if e is InputEventMouseButton and (e as InputEventMouseButton).pressed and (e as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			p.accept_event()
			cb.call_deferred())
	var h: HBoxContainer = HBoxContainer.new()
	h.add_theme_constant_override("separation", 6)
	h.mouse_filter = Control.MOUSE_FILTER_PASS
	p.add_child(h)
	return p


func _detail(icon: Control, text: String, value: String, color: Color) -> Control:
	var row: HBoxContainer = HBoxContainer.new()
	row.custom_minimum_size.y = 32
	row.add_theme_constant_override("separation", 10)
	row.add_child(icon)
	var l: Label = _label(text, 16)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.clip_text = true
	row.add_child(l)
	row.add_child(_label(value, 16, color))
	return row


# A bar with its numbers written on it. warn: asking for more than there is turns it red.
func _fill_bar(text: String, value: float, full: float, width: float, warn: bool = true) -> Control:
	var c: Control = Control.new()
	c.custom_minimum_size = Vector2(width, 17)
	c.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var frac: float = clampf(value / full, 0.0, 1.0) if full > 0.0 else (1.0 if value > 0.0 and warn else 0.0)
	var short: bool = warn and value > full + 0.05
	c.draw.connect(func() -> void:
		c.draw_rect(Rect2(Vector2.ZERO, c.size), Color("#0b1b1f"))
		c.draw_rect(Rect2(Vector2.ZERO, Vector2(c.size.x * frac, c.size.y)), Color("#a8483a") if short else BAR_FILL)
		var font: Font = c.get_theme_default_font()
		var w: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		c.draw_string(font, Vector2(c.size.x - w - 5, c.size.y * 0.5 + 5), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, TEXT))
	return c


func _num(text: String, width: float, color: Color = TEXT) -> Label:
	var l: Label = _label(text, 15, color)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	l.custom_minimum_size.x = width
	return l


func _n(v: float) -> String:
	return "%d" % roundi(v) if absf(v) >= 100.0 or absf(v - roundf(v)) < 0.05 else "%.1f" % v


func _note(text: String) -> Label:
	var l: Label = _label(text, 15, MUTED)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return l


func _gap() -> Control:
	var c: Control = Control.new()
	c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


func _mark(b: Button, on: bool, bg: Color) -> void:
	var sb: StyleBoxFlat = _box(PICKED if on else bg, GOLD if on else Color("#36494b"))
	sb.set_content_margin_all(4)
	for st in ["normal", "pressed", "hover"]:
		b.add_theme_stylebox_override(st, sb)
	b.add_theme_color_override("font_color", TEXT if on else MUTED)


func _box(bg: Color, border: Color) -> StyleBoxFlat:
	var sb: StyleBoxFlat = _hud.call("_style", bg, border)
	sb.shadow_size = 0
	return sb


func _label(text: String, side: int = 15, color: Color = TEXT) -> Label:
	var l: Label = _hud.call("_label", text, side, color)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return l


func _title(text: String, side: int) -> Label:
	return _hud.call("_title", text, side)


func _button(text: String, cb: Callable, side: int) -> Button:
	var b: Button = _hud.call("_button", text, cb, side)
	b.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS # rows are rebuilt under the mouse every second or two
	return b


func _glyph(kind: String, key: String, color: Color, side: float) -> Control:
	return _hud.call("_glyph", kind, key, color, side)
