extends Control
# A line chart for the statistics window: value per game minute, "minutes ago" from left to right.
# Hovering shows a crosshair with the values of that minute.

const AXIS: Color = Color("#8ba09c")
const GRID: Color = Color(1, 1, 1, 0.09)
const INK: Color = Color("#fff3df")
const SURFACE: Color = Color("#132b30")
const SPANS: Array[int] = [12, 30, 60, 90]
const LEFT: float = 46.0
const BOTTOM: float = 40.0
const TOP: float = 46.0
const RIGHT: float = 14.0

var _title: String = ""
var _series: Array = [] # [{name, color, points: Array[Vector2(minute, value)]}]
var _now: int = 0
var _hover: float = -1.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS
	mouse_exited.connect(func() -> void:
		_hover = -1.0
		queue_redraw())


func show_series(title: String, series: Array, now: int) -> void:
	_title = title
	_series = series
	_now = now
	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_hover = (event as InputEventMouseMotion).position.x
		queue_redraw()


# A round step that splits 0..top into at most 5 parts.
static func nice_step(top: float) -> float:
	var raw: float = maxf(top, 0.001) / 4.0
	var mag: float = pow(10.0, floorf(log(raw) / log(10.0)))
	for m in [1.0, 2.0, 5.0]:
		if raw <= m * mag:
			return m * mag
	return 10.0 * mag


static func num(v: float) -> String:
	return "%d" % roundi(v) if absf(v) >= 100.0 or is_equal_approx(v, roundf(v)) else "%.1f" % v


func _text(p: Vector2, s: String, side: int = 12, color: Color = AXIS, align: int = HORIZONTAL_ALIGNMENT_LEFT) -> void:
	var font: Font = get_theme_default_font()
	var w: float = font.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, side).x
	var dx: float = 0.0 if align == HORIZONTAL_ALIGNMENT_LEFT else (w if align == HORIZONTAL_ALIGNMENT_RIGHT else w * 0.5)
	draw_string(font, p - Vector2(dx, 0), s, HORIZONTAL_ALIGNMENT_LEFT, -1, side, color)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), SURFACE)
	var plot: Rect2 = Rect2(LEFT, TOP, size.x - LEFT - RIGHT, size.y - TOP - BOTTOM)
	if plot.size.x < 40.0 or plot.size.y < 40.0:
		return
	_text(Vector2(10, 17), _title, 13)
	var first: float = float(_now)
	var top: float = 0.0
	var count: int = 0
	for s in _series:
		for p_var in s["points"]:
			var p: Vector2 = p_var
			first = minf(first, p.x)
			top = maxf(top, p.y)
			count += 1
	var span: int = SPANS[SPANS.size() - 1]
	for c in SPANS:
		if float(_now) - first <= float(c):
			span = c
			break
	var step: float = nice_step(top if top > 0.0 else 4.0)
	var y_max: float = maxf(step, ceilf(top / step) * step)
	var y: float = 0.0
	while y <= y_max + step * 0.01:
		var py: float = plot.end.y - y / y_max * plot.size.y
		draw_line(Vector2(plot.position.x, py), Vector2(plot.end.x, py), GRID, 1.0)
		_text(Vector2(LEFT - 7, py + 4), num(y), 14, AXIS, HORIZONTAL_ALIGNMENT_RIGHT)
		y += step
	draw_line(Vector2(plot.position.x, plot.end.y), plot.end, AXIS, 1.0)
	for i in range(4):
		var f: float = float(i) / 3.0
		_text(Vector2(plot.position.x + f * plot.size.x, plot.end.y + 16), num(float(span) * (1.0 - f)), 14, AXIS, HORIZONTAL_ALIGNMENT_CENTER)
	_text(Vector2(plot.end.x, plot.end.y + 33), "Время (мин. назад)", 14, AXIS, HORIZONTAL_ALIGNMENT_RIGHT)
	if _series.size() > 1:
		var lx: float = 10.0
		for s2 in _series:
			draw_line(Vector2(lx, 32), Vector2(lx + 14, 32), s2["color"], 2.0)
			_text(Vector2(lx + 19, 36), str(s2["name"]), 14, INK)
			lx += 36.0 + get_theme_default_font().get_string_size(str(s2["name"]), HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x
	if count == 0:
		_text(plot.get_center(), "График появится после первой минуты игры в городе", 13, AXIS, HORIZONTAL_ALIGNMENT_CENTER)
		return
	var to_px: Callable = func(p3: Vector2) -> Vector2:
		return Vector2(plot.end.x - (float(_now) - p3.x) / float(span) * plot.size.x, plot.end.y - p3.y / y_max * plot.size.y)
	for s3 in _series:
		var line: PackedVector2Array = PackedVector2Array()
		for p4 in s3["points"]:
			line.append(to_px.call(p4))
		if line.size() > 1:
			draw_polyline(line, s3["color"], 2.0, true)
		if not line.is_empty():
			draw_circle(line[line.size() - 1], 6.0, SURFACE)
			draw_circle(line[line.size() - 1], 4.0, s3["color"])
	if _hover >= plot.position.x and _hover <= plot.end.x:
		_draw_hover(plot, float(_now) - (plot.end.x - _hover) / plot.size.x * float(span), to_px)


func _draw_hover(plot: Rect2, minute: float, to_px: Callable) -> void:
	var best: float = INF
	for s in _series:
		for p in s["points"]:
			if absf((p as Vector2).x - minute) < absf(best - minute):
				best = (p as Vector2).x
	var rows: Array = []
	var px: float = 0.0
	for s2 in _series:
		for p2 in s2["points"]:
			if (p2 as Vector2).x == best:
				var at: Vector2 = to_px.call(p2)
				px = at.x
				rows.append([s2["color"], "%s: %s" % [str(s2["name"]), num((p2 as Vector2).y)], at])
	if rows.is_empty():
		return
	draw_line(Vector2(px, plot.position.y), Vector2(px, plot.end.y), Color(INK, 0.5), 1.0)
	var head: String = "%d мин. назад" % roundi(float(_now) - best) if float(_now) > best else "сейчас"
	var w: float = 100.0
	for r in rows:
		draw_circle(r[2], 4.0, r[0])
		w = maxf(w, 34.0 + get_theme_default_font().get_string_size(str(r[1]), HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x)
	var box: Rect2 = Rect2(px + 10, plot.position.y + 6, w, 24.0 + 18.0 * rows.size())
	if box.end.x > size.x - 4.0:
		box.position.x = px - 10 - w
	draw_rect(box, Color("#0b1b1f"))
	draw_rect(box, Color("#bca173"), false, 1.0)
	_text(box.position + Vector2(8, 16), head, 14)
	for i in range(rows.size()):
		var yy: float = box.position.y + 33.0 + 18.0 * i
		draw_line(Vector2(box.position.x + 8, yy - 4), Vector2(box.position.x + 18, yy - 4), rows[i][0], 2.0)
		_text(Vector2(box.position.x + 23, yy), str(rows[i][1]), 13, INK)
