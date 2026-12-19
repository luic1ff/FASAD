extends Control
# The title screen and in-session menu share navigation, preferences and keyboard focus.

signal resume_requested
signal scale_changed(value: float)

const TutorialScript = preload("res://src/client/ui/tutorial.gd")
const GOLD: Color = Color("#f3cf87")
const PAPER: Color = Color("#fff1d5")
const INK: Color = Color("#0a2023")
const ART_PATH: String = "res://assets/ui/city_noir.png"
const WIDTH: float = 336.0
# Online rooms: the lobby (deploy/fasad/lobby) hands out invite codes and runs one server per room.
const LOBBY_URL: String = "https://game.kykyrudza.com"

var _net: Node
var _art: Texture2D
var _title_font: Font
var _column: VBoxContainer
var _home: VBoxContainer
var _network: VBoxContainer
var _settings: VBoxContainer
var _audio_settings: VBoxContainer
var _audio_credits: VBoxContainer
var _confirm: VBoxContainer
var _status: Label
var _address: LineEdit
var _port: LineEdit
var _main_action: Button
var _network_button: Button
var _options_button: Button
var _leave: Button
var _rematch: Button
var _session: Label
var _question: Label
var _confirm_button: Button
var _cancel_button: Button
var _scale_label: Label
var _scale_slider: HSlider
var _in_game: bool = false
var _confirm_action: Callable
var _return_button: Button
var _humans: int = 1
var _modes: VBoxContainer
var _solo_mode_first: Button
var _server_mode: String = "city"
var _server_mode_btn: Button
var _code: LineEdit
var _online_mode: String = "regions"
var _online_mode_btn: Button
var _http: HTTPRequest
# «Регионы» match settings page (data/regions.json "match_options"); the same choices go to a LAN server.
var _match: VBoxContainer
var _match_first: Control
var _match_opts: Dictionary = {}
var _match_spec: Dictionary = {}
var _match_target: String = "solo" # "solo" | "server" | "online"
var _match_go: Button
# Saved matches: "Сохранить игру" in a session, "Загрузить игру" on the title screen and in a session.
var _saves: VBoxContainer
var _saves_list: VBoxContainer
var _save_button: Button
var _load_button: Button


func setup(net: Node, title_font: Font, ui_scale: float, low: float, high: float) -> void:
	_net = net
	_title_font = title_font
	# An unpacked patch may be launched directly before the first editor import.
	if ResourceLoader.exists(ART_PATH):
		_art = load(ART_PATH) as Texture2D
	else:
		_art = ImageTexture.create_from_image(Image.load_from_file(ART_PATH))
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_column = VBoxContainer.new()
	_column.alignment = BoxContainer.ALIGNMENT_CENTER
	_column.add_theme_constant_override("separation", 12)
	add_child(_column)
	_home = _page()
	_network = _page()
	_settings = _page()
	_audio_settings = _page()
	_audio_credits = _page()
	_confirm = _page()
	_modes = _page()
	_match = _page()
	_saves = _page()
	_build_home()
	_build_modes()
	_build_match()
	_build_network()
	_build_settings(ui_scale, low, high)
	_build_audio_settings()
	_build_confirmation()
	_build_saves()
	_status = _text(_column, "", 16)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.visible = false
	resized.connect(_arrange)
	_arrange()


func _arrange() -> void:
	var left: float = maxf(38.0, size.x * 0.216 - WIDTH * 0.5)
	_column.position = Vector2(roundf(left), 20)
	_column.size = Vector2(WIDTH, size.y - 40)
	queue_redraw()


func _draw() -> void:
	if _art != null and not _in_game:
		var tex_size: Vector2 = _art.get_size()
		var crop: Vector2 = size / maxf(size.x / tex_size.x, size.y / tex_size.y)
		draw_texture_rect_region(_art, Rect2(Vector2.ZERO, size), Rect2((tex_size - crop) * 0.5, crop))
	else:
		draw_rect(Rect2(Vector2.ZERO, size), Color("#061516ad"))
	# Fade into the illustration. Text remains on ink even in a tall window.
	var solid: Color = Color(INK, 0.97 if _in_game or not _home.visible else 0.48)
	var edge: float = _column.position.x + WIDTH + 15
	draw_rect(Rect2(0, 0, edge, size.y), solid)
	draw_polygon(PackedVector2Array([Vector2(edge, 0), Vector2(edge + 165, 0),
			Vector2(edge + 165, size.y), Vector2(edge, size.y)]),
			PackedColorArray([solid, Color(INK, 0), Color(INK, 0), solid]))
	var brass: Color = Color(GOLD, 0.58)
	draw_rect(Rect2(Vector2(16, 16), size - Vector2(32, 32)), brass, false, 1)
	for corner in [Vector2.ZERO, Vector2(1, 0), Vector2(0, 1), Vector2.ONE]:
		var dir: Vector2 = Vector2.ONE - 2.0 * corner
		var p: Vector2 = size * corner + 22.0 * dir
		var x: Vector2 = Vector2(dir.x, 0)
		var y: Vector2 = Vector2(0, dir.y)
		draw_polyline(PackedVector2Array([p + x * 44, p + x * 9, p + x * 9 + y * 9,
				p + y * 9, p + y * 44]), brass, 1.0)
		draw_line(p, p + dir * 4, GOLD, 2.0, true)


func _page() -> VBoxContainer:
	var page: VBoxContainer = VBoxContainer.new()
	page.visible = false
	page.add_theme_constant_override("separation", 9)
	_column.add_child(page)
	return page


func _text(parent: Control, caption: String, height: int, color: Color = PAPER) -> Label:
	var label: Label = Label.new()
	label.text = caption
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_color_override("font_color", color)
	label.add_theme_font_size_override("font_size", height)
	parent.add_child(label)
	return label


func _headline(parent: Control, caption: String, height: int = 35) -> Label:
	var label: Label = _text(parent, caption, height, GOLD)
	label.add_theme_font_override("font", _title_font)
	return label


func _action(page: Control, caption: String, callback: Callable, primary: bool = false) -> Button:
	var button: Button = Button.new()
	button.text = caption
	button.custom_minimum_size.y = 45
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.add_theme_font_size_override("font_size", 19)
	button.pressed.connect(callback)
	page.add_child(button)
	if primary:
		var normal: StyleBoxFlat = button.get_theme_stylebox("normal").duplicate()
		normal.bg_color = Color("#efc47c")
		normal.border_color = Color("#ffe6b2")
		var hover: StyleBoxFlat = normal.duplicate()
		hover.bg_color = Color("#ffe3a2")
		button.add_theme_stylebox_override("normal", normal)
		button.add_theme_stylebox_override("hover", hover)
		button.add_theme_color_override("font_color", INK)
		button.add_theme_color_override("font_focus_color", INK)
		button.add_theme_color_override("font_hover_color", INK)
	return button


func _build_home() -> void:
	var crest: Control = Control.new()
	crest.custom_minimum_size.y = 40
	crest.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_home.add_child(crest)
	crest.draw.connect(func() -> void:
		var mid: Vector2 = Vector2(crest.size.x * 0.5, 39)
		for i in range(-4, 5):
			var base: Vector2 = mid + Vector2(i * 6, 0)
			crest.draw_line(base, base - Vector2(0, 36 - absi(i) * 7), GOLD, 3 if i == 0 else 2)
		for side in [-1, 1]:
			for i in range(3):
				crest.draw_line(mid + Vector2(side * 32, -5 * i), mid + Vector2(side * (144 - 34 * i), -5 * i), Color(GOLD, 0.85), 1))
	var logo: Label = _headline(_home, "ФАСАД", 82)
	var face: FontVariation = FontVariation.new()
	face.base_font = _title_font
	face.spacing_glyph = 5
	logo.add_theme_font_override("font", face)
	var caption: Label = _text(_home, "СУХОЙ ЗАКОН   ·   1924", 16, GOLD)
	var small_caps: FontVariation = FontVariation.new()
	small_caps.base_font = get_theme_default_font()
	small_caps.spacing_glyph = 3
	caption.add_theme_font_override("font", small_caps)
	var gap: Control = Control.new()
	gap.custom_minimum_size.y = 10
	_home.add_child(gap)
	_main_action = _action(_home, "Одиночная игра", _start_or_resume, true)
	_save_button = _action(_home, "Сохранить игру", _save_now)
	_load_button = _action(_home, "Загрузить игру", _open_saves)
	_network_button = _action(_home, "Сетевая игра", func() -> void: _show_page(_network, _address))
	_rematch = _action(_home, "Новая партия", _ask_restart)
	_options_button = _action(_home, "Настройки и управление", func() -> void: _show_page(_settings, _scale_slider))
	_leave = _action(_home, "Выйти из игры", _ask_leave)
	_session = _text(_home, "", 15, GOLD)


func _build_network() -> void:
	_headline(_network, "Сетевая игра")
	_text(_network, "Онлайн: комната по коду", 17, GOLD)
	_online_mode_btn = _action(_network, "", func() -> void:
		_online_mode = "city" if _online_mode == "regions" else "regions"
		_online_mode_btn.text = "Режим: " + ("Регионы" if _online_mode == "regions" else "Город"))
	_online_mode_btn.text = "Режим: Регионы"
	_action(_network, "Создать комнату", func() -> void:
		if _online_mode == "regions":
			_open_match("online")
		else:
			_create_room(), true)
	_code = LineEdit.new()
	_code.placeholder_text = "Код приглашения, например K7QX2M"
	_code.max_length = 6
	_code.text_submitted.connect(func(_v: String) -> void: _join_room())
	_network.add_child(_code)
	_action(_network, "Войти по коду", _join_room)
	_http = HTTPRequest.new()
	_http.timeout = 40.0
	add_child(_http)
	_text(_network, "В локальной сети: по адресу", 17, GOLD)
	var address_label: Label = _text(_network, "Адрес сервера", 16)
	address_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_address = LineEdit.new()
	_address.text = "127.0.0.1"
	_address.max_length = 253
	_address.placeholder_text = "IP или имя хоста"
	_address.text_submitted.connect(func(_value: String) -> void: _port.grab_focus())
	_network.add_child(_address)
	var port_label: Label = _text(_network, "Порт", 16)
	port_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_port = LineEdit.new()
	_port.text = str(preload("res://src/net/net_service.gd").DEFAULT_PORT)
	_port.text_submitted.connect(func(_value: String) -> void: _connect_to_game(false))
	_network.add_child(_port)
	_action(_network, "Подключиться", _connect_to_game.bind(false), true)
	_server_mode_btn = _action(_network, "", func() -> void:
		_server_mode = "regions" if _server_mode == "city" else "city"
		_server_mode_btn.text = "Режим сервера: " + ("Регионы" if _server_mode == "regions" else "Город"))
	_server_mode_btn.text = "Режим сервера: Город"
	_action(_network, "Создать сервер", _connect_to_game.bind(true))
	_action(_network, "Назад", back)


var _creating: bool = false


func _create_room() -> void:
	if _creating: # one room per click: repeated clicks while waiting must not open more
		return
	_creating = true
	set_status("Создаём комнату...")
	if not _engine_ok():
		set_status("Нужен Godot 4.8: у вас %s. С другой версией сетевая игра не соединится." % Engine.get_version_info().string)
	_http.cancel_request()
	var ticket: int = int(_net.get("load_ticket"))
	_net.emit_signal("loading", "Создаём комнату...", 0.1)
	var err: Error = _http.request(LOBBY_URL + "/api/rooms", ["content-type: application/json"], HTTPClient.METHOD_POST, JSON.stringify({"mode": _online_mode}))
	if err != OK:
		_creating = false
		_net.emit_signal("loading", "", 0.0)
		set_status("Нет связи с сервером (%d)" % err)
		return
	var res: Array = await _http.request_completed
	_creating = false
	if ticket != int(_net.get("load_ticket")): # cancelled: the empty room closes by itself
		return
	var body: Variant = JSON.parse_string((res[3] as PackedByteArray).get_string_from_utf8())
	var data: Dictionary = body if body is Dictionary else {}
	if int(res[1]) != 201 or not data.has("code"):
		_net.emit_signal("loading", "", 0.0)
		set_status(str(data.get("error", "Сервер не ответил (%d)" % int(res[1]))))
		return
	# The room starts with default settings; ours go to it once we are seated (NetService.room_options_to_send).
	_net.set("room_options_to_send", _match_opts.duplicate() if _online_mode == "regions" else {})
	_enter_room(str(data["code"]))


# The server runs Godot 4.8: another engine version cannot talk to it.
static func _engine_ok() -> bool:
	var v: Dictionary = Engine.get_version_info()
	return int(v.get("major", 0)) == 4 and int(v.get("minor", 0)) == 8


func _join_room() -> void:
	_net.set("room_options_to_send", {})
	var code: String = _code.text.strip_edges().to_upper()
	if code.length() != 6:
		set_status("Код — 6 букв и цифр.")
		_code.grab_focus()
		return
	_enter_room(code)


func _enter_room(code: String) -> void:
	_code.text = code
	DisplayServer.clipboard_set(code)
	_net.call("join_url", LOBBY_URL.replace("https://", "wss://").replace("http://", "ws://") + "/play/" + code, code)


func _connect_to_game(host: bool) -> void:
	var port: String = _port.text.strip_edges()
	if port.length() > 5 or not port.is_valid_int() or int(port) < 1 or int(port) > 65535:
		set_status("Введите номер порта от 1 до 65535.")
		_port.grab_focus()
		return
	if host and _server_mode == "regions":
		_open_match("server")
	elif host:
		_net.call("begin_server", int(port), _server_mode)
	elif _address.text.strip_edges().is_empty():
		set_status("Укажите IP или имя сервера.")
		_address.grab_focus()
	else:
		_net.call("join_server", _address.text.strip_edges(), int(port))


func _build_settings(value: float, low: float, high: float) -> void:
	_headline(_settings, "Настройки")
	_scale_label = _text(_settings, "", 18)
	_scale_slider = HSlider.new()
	_scale_slider.custom_minimum_size.y = 30
	_scale_slider.min_value = low
	_scale_slider.max_value = high
	_scale_slider.step = 0.05
	_scale_slider.value = value
	_scale_slider.value_changed.connect(_preview_scale)
	_scale_slider.drag_ended.connect(func(changed: bool) -> void:
		if changed:
			scale_changed.emit(_scale_slider.value))
	_scale_slider.value_changed.connect(func(v: float) -> void:
		if not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			scale_changed.emit(v))
	_settings.add_child(_scale_slider)
	_preview_scale(value)
	_action(_settings, "Масштаб по умолчанию", func() -> void: _scale_slider.value = 1.0)
	var teach: CheckButton = CheckButton.new() # «Регионы»: the steps in the left panel
	teach.text = "Обучение по ходу игры"
	teach.set_pressed_no_signal(TutorialScript.is_enabled())
	teach.toggled.connect(func(on: bool) -> void: get_tree().call_group("tutorial", "set_enabled", on))
	_settings.visibility_changed.connect(func() -> void: teach.set_pressed_no_signal(TutorialScript.is_enabled()))
	_settings.add_child(teach)
	_action(_settings, "Звук и музыка", func() -> void: _show_page(_audio_settings, _audio_settings))
	_headline(_settings, "Управление", 23)
	var keys: GridContainer = GridContainer.new()
	keys.columns = 2
	keys.add_theme_constant_override("h_separation", 16)
	keys.add_theme_constant_override("v_separation", 2)
	_settings.add_child(keys)
	for pair in [
		["WASD / ПКМ", "Перемещение камеры"], ["Колесо", "Масштаб карты"],
		["Q / E / зажать колесо", "Поворот камеры"], ["1–0 / R", "Постройка / поворот"],
		["X", "Снос или поджог"], ["Tab / H", "Подполье / карта жара"],
		["J / Пробел", "Журнал / пауза в соло"], ["Esc", "Отмена / меню"]]:
		_text(keys, pair[0], 15, GOLD).horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		var action: Label = _text(keys, pair[1], 15)
		action.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		action.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_action(_settings, "Назад", back)


func _preview_scale(value: float) -> void:
	_scale_label.text = "Масштаб интерфейса   %d%%" % roundi(value * 100.0)


func _build_audio_settings() -> void:
	_headline(_audio_settings, "Звук и музыка")
	var audio: Node = get_tree().get_first_node_in_group("game_audio")
	for pair in [["Master", "Общая громкость"], ["Music", "Музыка"], ["Ambience", "Город и производство"], ["SFX", "Действия и события"], ["UI", "Интерфейс"]]:
		var bus: String = str(pair[0])
		var caption: String = str(pair[1])
		var value: float = float(audio.call("get_volume", bus)) if audio != null else 0.8
		var label: Label = _text(_audio_settings, "%s  %d%%" % [caption, roundi(value * 100.0)], 16)
		var slider: HSlider = HSlider.new()
		slider.min_value = 0.0
		slider.max_value = 1.0
		slider.step = 0.01
		slider.value = value
		slider.custom_minimum_size.y = 24
		slider.value_changed.connect(func(v: float) -> void:
			label.text = "%s  %d%%" % [caption, roundi(v * 100.0)]
			if is_instance_valid(audio):
				audio.call("set_volume", bus, v))
		slider.drag_ended.connect(func(_changed: bool) -> void:
			if is_instance_valid(audio):
				audio.call("play_cue", "ui.select"))
		_audio_settings.add_child(slider)
	_action(_audio_settings, "Авторы музыки и звуков", func() -> void: _show_page(_audio_credits, _audio_credits))
	_action(_audio_settings, "Назад", func() -> void: _show_page(_settings, _scale_slider))
	_headline(_audio_credits, "Авторы звука", 27)
	var credits: RichTextLabel = RichTextLabel.new()
	credits.custom_minimum_size = Vector2(WIDTH, 300)
	credits.bbcode_enabled = true
	credits.add_theme_font_size_override("normal_font_size", 14)
	credits.text = FileAccess.get_file_as_string("res://assets/audio/licenses/credits.txt")
	credits.meta_clicked.connect(func(meta: Variant) -> void:
		var url: String = str(meta)
		if url.begins_with("https://"):
			OS.shell_open(url))
	_audio_credits.add_child(credits)
	_action(_audio_credits, "Назад", func() -> void: _show_page(_audio_settings, _audio_settings))


func _build_confirmation() -> void:
	_question = _headline(_confirm, "", 27)
	_question.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_text(_confirm, "Текущая партия завершится для вас.", 16)
	_confirm_button = _action(_confirm, "", func() -> void: _confirm_action.call())
	_cancel_button = _action(_confirm, "Отмена", back, true)


func _ask_restart() -> void:
	if _humans > 1:
		_net.call("request_rematch")
		return
	_return_button = _rematch
	_question.text = "Начать новую партию?"
	_confirm_button.text = "Начать заново"
	_confirm_action = func() -> void: _net.call("request_rematch")
	_show_page(_confirm, _cancel_button)


func _ask_leave() -> void:
	if not _in_game:
		get_tree().quit()
		return
	_return_button = _leave
	_question.text = "Вернуться в главное меню?"
	_confirm_button.text = "Завершить партию"
	_confirm_action = func() -> void: _net.call("disconnect_peer")
	_show_page(_confirm, _cancel_button)


func _build_saves() -> void:
	_headline(_saves, "Сохранённые партии")
	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.custom_minimum_size.y = 360
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_saves.add_child(scroll)
	_saves_list = VBoxContainer.new()
	_saves_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_saves_list.add_theme_constant_override("separation", 6)
	scroll.add_child(_saves_list)
	_action(_saves, "Назад", back)


# Saves the match at once; the name says where and how long it has been played.
func _save_now() -> void:
	var minutes: int = int(_net.get("_world_state").tick_number) / maxi(1, int(_net.get("_world_state").data.tick_rate)) / 60
	var mode_name: String = "Регионы" if str(_net.get("game_mode")) == "regions" else "Город"
	var err: String = str(_net.call("save_match", "%s · %d ч %02d мин игры" % [mode_name, minutes / 60, minutes % 60]))
	set_status(err if err != "" else "Партия сохранена.")


func _open_saves() -> void:
	for c in _saves_list.get_children():
		_saves_list.remove_child(c)
		c.queue_free()
	var saves: Array = _net.call("list_saves")
	if saves.is_empty():
		var none: Label = _text(_saves_list, "Сохранений пока нет. В партии: Меню → «Сохранить игру».", 15)
		none.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	for s_var in saves:
		var save: Dictionary = s_var
		var row: HBoxContainer = HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		_saves_list.add_child(row)
		var when: String = str(save["saved_at"]).replace("T", " ").substr(0, 16)
		var open: Button = Button.new()
		open.text = "%s\n%s" % [str(save["title"]), when]
		open.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		open.custom_minimum_size.y = 52
		open.tooltip_text = "Продолжить эту партию"
		var path: String = str(save["path"])
		open.pressed.connect(func() -> void: _net.call("load_match", path))
		row.add_child(open)
		var drop: Button = Button.new()
		drop.text = "✕"
		drop.custom_minimum_size = Vector2(44, 52)
		drop.tooltip_text = "Удалить сохранение"
		drop.pressed.connect(func() -> void:
			_net.call("delete_save", path)
			_open_saves())
		row.add_child(drop)
	_show_page(_saves, _saves_list.get_child(0) if _saves_list.get_child_count() > 0 else _saves)


func _start_or_resume() -> void:
	if _in_game:
		resume_requested.emit()
	else:
		_show_page(_modes, _solo_mode_first)


# Which game to start: the shared city as before, or the regions world (DESIGN.md §4.1).
func _build_modes() -> void:
	_headline(_modes, "Режим игры")
	_solo_mode_first = _action(_modes, "Регионы  ·  новый режим", func() -> void: _open_match("solo"), true)
	var reg_note: Label = _text(_modes, "Большой мир из регионов: сами ставите ратушу где хотите, строите дома и дороги с деревни.", 15)
	reg_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_action(_modes, "Город  ·  старый режим", func() -> void: _net.call("start_solo", "city"))
	var city_note: Label = _text(_modes, "Готовый город на районы: контора стоит сразу, строите на свободных участках.", 15)
	city_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_action(_modes, "Назад", back)


# Settings of a «Регионы» match: one slider per option, over what data/regions.json offers.
# The same page serves solo, a LAN server and an online room (_match_target).
func _build_match() -> void:
	var raw: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://data/regions.json"))
	_match_spec = ((raw as Dictionary).get("match_options", {}) as Dictionary) if raw is Dictionary else {}
	for k in _match_spec.keys():
		_match_opts[k] = (_match_spec[k] as Dictionary).get("default")
	_headline(_match, "Настройки партии")
	var rows: Array = [
		["start_money", "Стартовые деньги", "С чего начинаете: чем меньше, тем тщательнее выбираете первые здания."],
		["start_wood", "Доски на старте", "Доски в ратуше при основании города: на первые дома и дороги."],
		["regions", "Размер карты", "Каждый регион одного размера: меньше регионов — меньше карта и соседи ближе. «Обычный» — случайно от 10 до 12."],
		["police", "Полиция", "Как быстро растёт жар от подполья во всех регионах."],
		["bots", "Компьютерные соперники", "Боты занимают свободные места из четырёх и строят свои города. Вошедший в сетевую игру игрок забирает место бота вместе с его городом."],
		["goal", "Цель партии", "Короткая: ратуша 2 ур. и $10 000. Длинная: ратуша 3 ур. и $30 000. Без цели — свободная игра."],
	]
	for row in rows:
		var key: String = str(row[0])
		if not _match_spec.has(key):
			continue
		var values: Array = _option_values(key)
		var caption: String = str(row[1])
		var label: Label = _text(_match, "", 16)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		label.tooltip_text = str(row[2])
		label.mouse_filter = Control.MOUSE_FILTER_PASS
		var slider: HSlider = HSlider.new()
		slider.min_value = 0
		slider.max_value = values.size() - 1
		slider.step = 1
		slider.tick_count = values.size() if values.size() <= 10 else 0
		slider.ticks_on_borders = true
		slider.custom_minimum_size.y = 24
		slider.tooltip_text = str(row[2])
		slider.value = maxi(0, _index_of(values, _match_opts.get(key)))
		label.text = "%s:  %s" % [caption, _option_text(key)]
		slider.value_changed.connect(func(v: float) -> void:
			_match_opts[key] = values[clampi(roundi(v), 0, values.size() - 1)]
			label.text = "%s:  %s" % [caption, _option_text(key)])
		_match.add_child(slider)
		if _match_first == null:
			_match_first = slider
	_match_go = _action(_match, "Начать", _start_match, true)
	_action(_match, "Назад", back)


func _open_match(target: String) -> void:
	_match_target = target
	_match_go.text = "Создать комнату" if target == "online" else ("Создать сервер" if target == "server" else "Начать")
	_show_page(_match, _match_first)


func _start_match() -> void:
	match _match_target:
		"server":
			_net.call("begin_server", int(_port.text.strip_edges()), "regions", _match_opts.duplicate())
		"online":
			_show_page(_network, _code)
			_create_room()
		_:
			_net.call("begin_solo", "regions", _match_opts.duplicate())


# Every value an option can take, in slider order.
func _option_values(key: String) -> Array:
	var spec: Dictionary = _match_spec[key]
	if key == "regions": # 0 = the usual random 10–12, then exactly min..max
		var out: Array = []
		for n in range(int(spec.get("min", 4)), int(spec.get("max", 12)) + 1):
			out.append(n)
		out.append(0)
		return out
	if key == "goal":
		return ["none", "short", "long"].filter(func(g: String) -> bool: return (spec.get("choices", {}) as Dictionary).has(g))
	return (spec.get("choices", []) as Array).duplicate()


static func _index_of(values: Array, v: Variant) -> int:
	for i in range(values.size()):
		if (values[i] is String and str(v) == values[i]) or (not values[i] is String and v != null and not v is String and is_equal_approx(float(values[i]), float(v))):
			return i
	return -1


func _option_text(key: String) -> String:
	var v: Variant = _match_opts.get(key)
	match key:
		"start_money":
			return "$" + _thousands(int(v))
		"start_wood":
			return str(int(v))
		"regions":
			return "обычный (10–12 регионов)" if int(v) == 0 else "%d регионов" % int(v)
		"police":
			return {0.6: "мягкая", 1.0: "обычная", 1.5: "жёсткая"}.get(float(v), "×%s" % str(v))
		"goal":
			return {"none": "без цели", "short": "короткая", "long": "длинная"}.get(str(v), str(v))
		"bots":
			return "нет" if int(v) == 0 else str(int(v))
	return str(v)


static func _thousands(n: int) -> String:
	var t: String = str(n)
	var out: String = ""
	while t.length() > 3:
		out = " " + t.substr(t.length() - 3) + out
		t = t.substr(0, t.length() - 3)
	return t + out


func _show_page(page: Control, focus: Control) -> void:
	for item in [_home, _network, _settings, _audio_settings, _audio_credits, _confirm, _modes, _match, _saves]:
		item.visible = item == page
	set_status("")
	_arrange()
	if focus.focus_mode in [Control.FOCUS_CLICK, Control.FOCUS_ALL]:
		focus.grab_focus()
	else:
		for child in focus.get_children():
			if child is Control and child.focus_mode in [Control.FOCUS_CLICK, Control.FOCUS_ALL]:
				child.grab_focus()
				break


func open(in_game: bool) -> void:
	_in_game = in_game
	_main_action.text = "Продолжить" if in_game else "Одиночная игра"
	_leave.text = "В главное меню" if in_game else "Выйти из игры"
	_network_button.visible = not in_game
	_save_button.visible = in_game and bool(_net.call("can_save"))
	_load_button.visible = not in_game or bool(_net.get("is_solo"))
	_rematch.visible = in_game
	_session.visible = in_game
	_update_session()
	show()
	_show_page(_home, _main_action)


func back() -> void:
	if _audio_credits.visible:
		_show_page(_audio_settings, _audio_settings)
	elif _audio_settings.visible:
		_show_page(_settings, _scale_slider)
	elif _network.visible:
		_net.call("disconnect_peer", false)
		_show_page(_home, _network_button)
	elif _settings.visible:
		_show_page(_home, _options_button)
	elif _modes.visible:
		_show_page(_home, _main_action)
	elif _match.visible:
		if _match_target != "solo":
			_show_page(_network, _address)
		else:
			_show_page(_modes, _solo_mode_first)
	elif _confirm.visible:
		_show_page(_home, _return_button)
	elif _saves.visible:
		_show_page(_home, _load_button)
	elif _in_game:
		resume_requested.emit()


func set_status(message: String) -> void:
	_status.visible = not message.is_empty()
	_status.text = message


func set_votes(votes: int, humans: int) -> void:
	_humans = humans
	if _in_game and visible:
		_update_session()
	_rematch.text = "Новая партия" if humans <= 1 else "Реванш   %d/%d" % [votes, humans]


func _update_session() -> void:
	if _net.get("is_solo"):
		_session.text = "Игра на паузе"
	else:
		var state: String = "пауза" if _net.get("is_paused") else "время идёт"
		var code: String = str(_net.get("room_code"))
		_session.text = "%sИгрок %d   ·   В сети %d   ·   %s" % [("Комната %s   ·   " % code) if code != "" else "", int(_net.get("local_player_id")) + 1, _humans, state]


func in_session() -> bool:
	return _in_game
