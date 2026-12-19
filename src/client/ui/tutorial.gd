extends VBoxContainer
# Teaches «Регионы» while you play: one step at a time, the button it is about pulses. A step is done
# when the town really has the thing, so anything built ahead is skipped. Switched off in the settings
# or with «Скрыть»; the choice is kept.

const SETTINGS_PATH: String = "user://ui_settings.cfg"
const GOLD: Color = Color("#f3cf87")
const TEXT: Color = Color("#fff1d5")
# id, title, what to do, the button to point at
const STEPS: Array = [
	["hall", "Поставьте ратушу", "Выберите регион на карте и место для ратуши. Вокруг неё вырастет город.", ""],
	["road", "Проложите дорогу", "Карточка «Дорога»: зажмите ЛКМ у ратуши и тяните. Каждому зданию нужна дорога рядом, с любой стороны.", "road"],
	["wood", "Наладьте доски", "«Доски»: лесоруб валит лес, лесопилка пилит доски. Грузовики сами возят товары в хранилище.", "group:wood"],
	["house", "Постройте 6 домов", "Зажмите ЛКМ и тяните: дома встанут полосой в два ряда. Жители дают рабочие руки и налоги.", "house"],
	["market", "Поставьте рынок", "Через рынок дома берут еду и одежду из хранилища. Дома должны попасть в его круг.", "market"],
	["bread", "Накормите город", "«Хлеб»: пшеничное поле и пекарня. Без хлеба дома не растут.", "group:bread"],
	["clothes", "Оденьте жителей", "«Одежда»: овечья ферма и ткацкая мастерская.", "group:clothes"],
	["workers", "Повысьте дом до Рабочих", "Когда хлеб, одежда и рынок есть, возьмите «Улучшить» и кликните по дому. Рабочие платят больше и открывают новые здания.", "tool:upgrade"],
	["truck", "Купите третий грузовик", "«Транспорт»: двое возят товары городу, третий поедет торговать.", "truck"],
	["trade", "Продайте товар купцу", "Купец отмечен на карте ромбом. Проложите к нему дорогу, кликните по грузовику, погрузите доски и отправьте «К купцу».", ""],
	["brick", "Сделайте кирпич", "Вкладка «Рабочие», «Кирпич»: карьер ставится на глину (значок на карте), рядом кирпичный завод.", "group:brick"],
	["plan", "Нарисуйте проект", "Клавиша B: в режиме планирования здания и дороги бесплатны. Построить — инструмент «Улучшить».", "tool:blueprint"],
	["level", "Улучшите ратушу", "Нужны 8 домов Рабочих, доски и кирпич. Город станет шире, хранилище больше, откроется ещё одна мини-ратуша.", ""],
	["under", "Загляните под землю", "Tab: ройте туннель под квадратом из четырёх домов 2×2. Там прячут самогон и грязные деньги.", "mode:mine"],
]

var _view: Node = null
var _title: Label
var _body: Label
var _done: Dictionary = {}
var _enabled: bool = true
var _target: String = "" # the button of the current step, region_hud.gd finds it


func setup(view: Node, title: Label) -> void:
	_view = view
	_title = title
	add_to_group("tutorial")
	add_theme_constant_override("separation", 2)
	var row: HBoxContainer = HBoxContainer.new()
	add_child(row)
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(_title)
	var hide_btn: Button = Button.new()
	hide_btn.text = "Скрыть"
	hide_btn.flat = true
	hide_btn.focus_mode = Control.FOCUS_NONE
	hide_btn.add_theme_font_size_override("font_size", 12)
	hide_btn.tooltip_text = "Включить снова: Меню → Настройки и управление"
	hide_btn.pressed.connect(func() -> void: set_enabled(false))
	row.add_child(hide_btn)
	_body = Label.new()
	_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body.custom_minimum_size.x = 300
	_body.add_theme_font_size_override("font_size", 14)
	_body.add_theme_color_override("font_color", TEXT)
	add_child(_body)
	_enabled = is_enabled()
	view.connect("world_built", func() -> void: _done.clear())
	visible = false


static func is_enabled() -> bool:
	var cfg: ConfigFile = ConfigFile.new()
	return bool(cfg.get_value("regions", "tutorial", true)) if cfg.load(SETTINGS_PATH) == OK else true


func set_enabled(on: bool, keep: bool = true) -> void:
	_enabled = on
	if keep:
		var cfg: ConfigFile = ConfigFile.new()
		cfg.load(SETTINGS_PATH)
		cfg.set_value("regions", "tutorial", on)
		cfg.save(SETTINGS_PATH)
	refresh()


func target() -> String:
	return _target if visible else ""


func current() -> String:
	for s in STEPS:
		if not _done.has(s[0]):
			return str(s[0])
	return ""


# After every snapshot.
func refresh() -> void:
	_target = ""
	if not _enabled or _view == null or not bool(_view.call("is_active")):
		visible = false
		return
	var have: Dictionary = _town()
	var step: Array = []
	var number: int = 0
	for i in range(STEPS.size()):
		var id: String = str(STEPS[i][0])
		if not _done.has(id) and _reached(id, have):
			_done[id] = true
		if step.is_empty() and not _done.has(id):
			step = STEPS[i]
			number = i + 1
	visible = not step.is_empty()
	if step.is_empty():
		return
	_title.text = "%d/%d  %s" % [number, STEPS.size(), str(step[1])]
	_body.text = str(step[2])
	_target = str(step[3])


# Own finished buildings by type, plus what the steps ask about.
func _town() -> Dictionary:
	var out: Dictionary = {"workers": 0, "level": 0, "plans": (_view.get("road_plans") as Dictionary).size(), "rooms": 0}
	var me: int = int(_view.get("local_player_id"))
	for e_var in (_view.get("_buildings_by_id") as Dictionary).values():
		var e: Dictionary = e_var
		if int(e["owner"]) != me:
			continue
		if bool(e.get("blueprint", false)):
			out["plans"] = int(out["plans"]) + 1
			continue
		if str(e.get("layer", "")) == "basement":
			out["rooms"] = int(out["rooms"]) + 1
		out[e["type"]] = int(out.get(e["type"], 0)) + 1
		if int(e.get("tier", 0)) >= 1:
			out["workers"] = int(out["workers"]) + 1
		if str(e["type"]) == "town_hall":
			out["level"] = int(e.get("level", 1))
	return out


func _reached(id: String, have: Dictionary) -> bool:
	var me: Dictionary = _view.call("my_player")
	match id:
		"hall":
			return have.has("town_hall")
		"road":
			return ((_view.get("map") as Object).get("road_owner") as PackedInt32Array).count(int(_view.get("local_player_id"))) >= 5
		"wood":
			return have.has("lumberjack") and have.has("lumber_camp")
		"house":
			return int(have.get("house", 0)) >= 6
		"market":
			return have.has("market")
		"bread":
			return have.has("wheat_farm") and have.has("bakery")
		"clothes":
			return have.has("sheep_farm") and have.has("tailor")
		"workers":
			return int(have["workers"]) > 0
		"truck":
			var n: int = 0
			for t in (_view.get("snapshot") as Dictionary).get("trucks", []):
				n += 1 if int((t as Dictionary)["owner"]) == int(_view.get("local_player_id")) else 0
			return n >= 3
		"trade":
			return int(me.get("trade_min", 0)) > 0
		"brick":
			return have.has("clay_pit") and have.has("brickworks")
		"plan":
			return int(have["plans"]) > 0
		"level":
			return int(have["level"]) >= 2
		"under":
			return int(have["rooms"]) > 0
	return false
