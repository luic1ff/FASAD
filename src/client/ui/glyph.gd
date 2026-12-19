extends Control
# Small HUD icons: goods, resident tiers, money, people and tools. White SVG silhouettes from
# assets/icons (game-icons.net, CC BY 3.0, see CREDITS.md) tinted with the good's or tier's colour;
# a shape drawn in code only where no file exists.
# kind: "good" | "tier" | "money" | "people" | "ui"; key: good id, tier index or tool name.

const ICON_DIR: String = "res://assets/icons/"
const DEPOSIT_ICONS: Dictionary = {"iron": "iron_ore"} # deposit kind -> good with an icon
const ALIASES: Dictionary = {"tobacco": "cigars", "moonshine": "soda", "liquor": "soda", "whiskey": "soda", "mash": "soda", "raw_whiskey": "soda"}

var kind: String = "good"
var key: String = ""
var tint: Color = Color.WHITE
var _tex: Texture2D = null


static var _cache: Dictionary = {}


# An SVG icon as a texture: the imported resource if the editor has imported it, otherwise rendered
# straight from the file (a fresh checkout run before the first import still shows its icons).
static func icon_texture(path: String) -> Texture2D:
	if _cache.has(path):
		return _cache[path]
	var tex: Texture2D = null
	if ResourceLoader.exists(path):
		tex = load(path) as Texture2D
	if tex == null and FileAccess.file_exists(path):
		var img: Image = Image.new()
		if img.load_svg_from_string(FileAccess.get_file_as_string(path), 2.0) == OK:
			tex = ImageTexture.create_from_image(img)
	_cache[path] = tex
	return tex


func setup(glyph_kind: String, glyph_key: String, color: Color = Color.WHITE, side: float = 22.0) -> Control:
	kind = glyph_kind
	key = glyph_key
	tint = color
	var file: String = ""
	match kind:
		"good":
			file = "good_" + str(ALIASES.get(key, key))
		"tier":
			file = "tier_" + key
		"money":
			file = "ui_money"
		"people":
			file = "ui_people"
		_:
			file = "ui_" + key
	_tex = icon_texture(ICON_DIR + file + ".svg")
	custom_minimum_size = Vector2(side, side)
	mouse_filter = Control.MOUSE_FILTER_PASS
	size_flags_vertical = Control.SIZE_SHRINK_CENTER
	queue_redraw()
	return self


func _draw() -> void:
	var s: float = minf(size.x, size.y)
	var o: Vector2 = (size - Vector2(s, s)) * 0.5
	if _tex != null:
		var c: Color = Color("#f3cf87") if kind == "money" else tint
		if c.get_luminance() < 0.35: # coal and iron would vanish on the dark panels
			c = c.lightened(0.45)
		draw_texture_rect(_tex, Rect2(o + Vector2(1, 1.5), Vector2(s, s)), false, Color(0, 0, 0, 0.55)) # drop shadow
		draw_texture_rect(_tex, Rect2(o, Vector2(s, s)), false, c.lightened(0.15))
		return
	match kind:
		"tier":
			_house(o, s, int(key))
		"money":
			draw_circle(o + Vector2(s, s) * 0.5, s * 0.45, Color("#d9b25a"))
			draw_circle(o + Vector2(s, s) * 0.5, s * 0.36, Color("#f3cf87"))
			_text(o, s, "$", Color("#5e3d10"))
		"people":
			draw_circle(o + Vector2(s * 0.5, s * 0.32), s * 0.2, tint)
			draw_colored_polygon(PackedVector2Array([o + Vector2(s * 0.14, s * 0.95), o + Vector2(s * 0.2, s * 0.62), o + Vector2(s * 0.5, s * 0.54), o + Vector2(s * 0.8, s * 0.62), o + Vector2(s * 0.86, s * 0.95)]), tint)
		_:
			_good(o, s)


func _p(o: Vector2, s: float, x: float, y: float) -> Vector2:
	return o + Vector2(x, y) * s


func _poly(o: Vector2, s: float, pts: Array, c: Color) -> void:
	var arr: PackedVector2Array = PackedVector2Array()
	for p in pts:
		arr.append(_p(o, s, float(p[0]), float(p[1])))
	draw_colored_polygon(arr, c)


func _rect(o: Vector2, s: float, x: float, y: float, w: float, h: float, c: Color) -> void:
	draw_rect(Rect2(_p(o, s, x, y), Vector2(w, h) * s), c)


func _text(o: Vector2, s: float, t: String, c: Color) -> void:
	var f: Font = get_theme_default_font()
	var fs: int = maxi(8, roundi(s * 0.62))
	var w: Vector2 = f.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs)
	draw_string(f, o + Vector2((s - w.x) * 0.5, s * 0.5 + fs * 0.36), t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, c)


# A house: roof and walls in the tier's colour, one window dot per tier.
func _house(o: Vector2, s: float, tier: int) -> void:
	var c: Color = tint
	_poly(o, s, [[0.08, 0.46], [0.5, 0.1], [0.92, 0.46]], c.darkened(0.25))
	_rect(o, s, 0.18, 0.44, 0.64, 0.48, c)
	for i in range(tier + 1):
		var x: float = 0.3 + float(i) * 0.14 - float(tier) * 0.07 + 0.13
		draw_circle(_p(o, s, x, 0.66), s * 0.055, Color("#0e2024"))


func _good(o: Vector2, s: float) -> void:
	var c: Color = tint
	var dark: Color = c.darkened(0.35)
	match key:
		"wood":
			for i in range(3):
				var y: float = 0.22 + float(i) * 0.22
				_rect(o, s, 0.1 + float(i % 2) * 0.06, y, 0.78, 0.17, c if i % 2 == 0 else c.lightened(0.12))
				draw_circle(_p(o, s, 0.14 + float(i % 2) * 0.06, y + 0.085), s * 0.06, dark)
		"brick":
			for row in range(3):
				for col in range(2):
					var x: float = 0.08 + float(col) * 0.43 + (0.2 if row == 1 else 0.0)
					if x > 0.6 and row == 1:
						x = 0.08
					_rect(o, s, x, 0.2 + float(row) * 0.21, 0.38, 0.17, c if (row + col) % 2 == 0 else c.lightened(0.1))
		"steel", "iron_ore":
			if key == "steel":
				_poly(o, s, [[0.12, 0.72], [0.24, 0.38], [0.76, 0.38], [0.88, 0.72]], c)
				_poly(o, s, [[0.24, 0.38], [0.3, 0.3], [0.7, 0.3], [0.76, 0.38]], c.lightened(0.3))
			else:
				_poly(o, s, [[0.12, 0.78], [0.2, 0.42], [0.5, 0.24], [0.82, 0.4], [0.88, 0.78]], c)
				draw_circle(_p(o, s, 0.4, 0.55), s * 0.07, Color("#c0603a"))
				draw_circle(_p(o, s, 0.64, 0.62), s * 0.06, Color("#c0603a"))
		"concrete", "stone":
			_poly(o, s, [[0.14, 0.8], [0.14, 0.36], [0.5, 0.22], [0.86, 0.36], [0.86, 0.8]], c)
			_poly(o, s, [[0.14, 0.36], [0.5, 0.22], [0.86, 0.36], [0.5, 0.5]], c.lightened(0.2))
		"glass":
			_rect(o, s, 0.18, 0.16, 0.64, 0.68, Color(c, 0.75))
			draw_line(_p(o, s, 0.3, 0.7), _p(o, s, 0.66, 0.28), Color(1, 1, 1, 0.8), maxf(1.5, s * 0.06))
			draw_rect(Rect2(_p(o, s, 0.18, 0.16), Vector2(0.64, 0.68) * s), c.darkened(0.3), false, 1.5)
		"bread":
			draw_circle(_p(o, s, 0.5, 0.56), s * 0.34, c)
			_rect(o, s, 0.16, 0.56, 0.68, 0.24, c)
			for i in range(3):
				draw_line(_p(o, s, 0.3 + float(i) * 0.17, 0.36), _p(o, s, 0.38 + float(i) * 0.17, 0.52), dark, maxf(1.0, s * 0.05))
		"clothes":
			_poly(o, s, [[0.3, 0.16], [0.42, 0.22], [0.58, 0.22], [0.7, 0.16], [0.92, 0.36], [0.8, 0.48], [0.72, 0.42], [0.72, 0.86], [0.28, 0.86], [0.28, 0.42], [0.2, 0.48], [0.08, 0.36]], c)
		"canned":
			_rect(o, s, 0.24, 0.24, 0.52, 0.56, c)
			draw_circle(_p(o, s, 0.5, 0.24), s * 0.26, c.lightened(0.25))
			_rect(o, s, 0.24, 0.42, 0.52, 0.18, Color("#efe6d2"))
		"coal":
			_poly(o, s, [[0.1, 0.8], [0.22, 0.5], [0.42, 0.44], [0.5, 0.8]], Color("#2b2c30"))
			_poly(o, s, [[0.4, 0.8], [0.5, 0.36], [0.74, 0.3], [0.9, 0.8]], Color("#3b3d43"))
		"soda", "moonshine", "liquor", "whiskey":
			_rect(o, s, 0.38, 0.12, 0.24, 0.2, c.darkened(0.2))
			_poly(o, s, [[0.3, 0.88], [0.3, 0.42], [0.4, 0.3], [0.6, 0.3], [0.7, 0.42], [0.7, 0.88]], c)
		"cigars", "tobacco":
			if key == "cigars":
				_poly(o, s, [[0.1, 0.62], [0.8, 0.28], [0.9, 0.42], [0.2, 0.76]], c)
				_poly(o, s, [[0.56, 0.4], [0.64, 0.36], [0.72, 0.52], [0.64, 0.56]], Color("#c9a24a"))
			else:
				_poly(o, s, [[0.5, 0.08], [0.82, 0.46], [0.5, 0.92], [0.18, 0.46]], c)
				draw_line(_p(o, s, 0.5, 0.1), _p(o, s, 0.5, 0.9), dark, 1.5)
		"wheat", "corn":
			for i in range(3):
				var x2: float = 0.3 + float(i) * 0.2
				draw_line(_p(o, s, x2, 0.92), _p(o, s, x2, 0.42), Color("#8aa04a"), maxf(1.0, s * 0.05))
				draw_circle(_p(o, s, x2, 0.32), s * 0.11, c)
		"wool":
			for p in [[0.32, 0.5], [0.5, 0.4], [0.68, 0.5], [0.42, 0.64], [0.6, 0.64]]:
				draw_circle(_p(o, s, float(p[0]), float(p[1])), s * 0.17, c)
		"clay", "sand":
			_poly(o, s, [[0.08, 0.82], [0.3, 0.46], [0.5, 0.36], [0.72, 0.48], [0.92, 0.82]], c)
		"meat": # a ham with its bone
			draw_line(_p(o, s, 0.62, 0.4), _p(o, s, 0.86, 0.16), Color("#efe6d6"), maxf(2.0, s * 0.1))
			draw_circle(_p(o, s, 0.88, 0.14), s * 0.07, Color("#efe6d6"))
			draw_circle(_p(o, s, 0.42, 0.58), s * 0.3, c)
			draw_circle(_p(o, s, 0.36, 0.52), s * 0.1, c.lightened(0.35))
		"fruit":
			draw_circle(_p(o, s, 0.5, 0.58), s * 0.32, c)
			draw_line(_p(o, s, 0.5, 0.28), _p(o, s, 0.58, 0.12), Color("#5a3a1a"), 2.0)
		_:
			draw_circle(o + Vector2(s, s) * 0.5, s * 0.42, c)
			_text(o, s, key.substr(0, 1).to_upper(), Color("#0e2024"))
