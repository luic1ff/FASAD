extends RefCounted
# Low-poly flora for the «Регионы» map: KayKit Forest models where data/visuals.json maps them, else procedural pines, round broadleaf trees,
# bushes, flower patches and grass tufts. Meshes are built once and shared by chunked MultiMeshes.
# Every mesh carries vertex colours; the grass and flowers bend in the wind (shaders/grass.gdshader).

const GRASS_SHADER: Shader = preload("res://src/client/shaders/grass.gdshader")

var _meshes: Dictionary = {} # kind -> ArrayMesh
var _grass_mat: ShaderMaterial = null


func mesh(kind: String) -> ArrayMesh:
	if not _meshes.has(kind):
		var model: ArrayMesh = _model(kind)
		_meshes[kind] = model if model != null else _build(kind)
	return _meshes[kind]


# A KayKit model for this kind (data/visuals.json "flora_models"), scaled to its height; null = procedural.
func _model(kind: String) -> ArrayMesh:
	var cfg: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://data/visuals.json"))
	if not (cfg is Dictionary):
		return null
	var spec: Dictionary = ((cfg as Dictionary).get("flora_models", {}) as Dictionary).get(kind, {})
	var path: String = str(spec.get("model", ""))
	if path == "" or not ResourceLoader.exists(path):
		return null
	var src: ArrayMesh = load(path)
	var aabb: AABB = src.get_aabb()
	var k: float = float(spec.get("height", 1.0)) / maxf(aabb.size.y, 0.001)
	var out: ArrayMesh = ArrayMesh.new()
	for s in range(src.get_surface_count()):
		var arr: Array = src.surface_get_arrays(s)
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		for i in range(verts.size()):
			verts[i] *= k
		arr[Mesh.ARRAY_VERTEX] = verts
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return out


func grass_material() -> ShaderMaterial:
	if _grass_mat == null:
		_grass_mat = ShaderMaterial.new()
		_grass_mat.shader = GRASS_SHADER
	return _grass_mat




# ---------------------------------------------------------------- mesh building

func _build(kind: String) -> ArrayMesh:
	var st: SurfaceTool = SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = hash(kind)
	match kind:
		"pine", "pine_tall":
			var tall: bool = kind == "pine_tall"
			_cylinder(st, Vector3.ZERO, 0.09, 0.55, 6, Color(0.36, 0.24, 0.15), 0.0)
			var levels: int = 4 if tall else 3
			for i in range(levels):
				var f: float = float(i) / float(levels)
				var r: float = lerpf(0.75, 0.28, f) * (0.85 if tall else 1.0)
				var y: float = 0.35 + f * (1.9 if tall else 1.35)
				var g: Color = Color(0.13, 0.3, 0.2).lerp(Color(0.2, 0.42, 0.26), f)
				_cone(st, Vector3(0, y, 0), r, 0.85 if tall else 0.8, 7, g)
		"broadleaf", "broadleaf_round":
			_cylinder(st, Vector3.ZERO, 0.1, 0.8, 6, Color(0.4, 0.27, 0.17), 0.0)
			var blobs: int = 4 if kind == "broadleaf" else 3
			for i in range(blobs):
				var a: float = float(i) / float(blobs) * TAU + rng.randf() * 0.6
				var off: Vector3 = Vector3(cos(a), 0, sin(a)) * (0.32 if i > 0 else 0.0)
				var r2: float = rng.randf_range(0.42, 0.6)
				var c: Color = Color(0.17, 0.34, 0.12).lerp(Color(0.26, 0.44, 0.15), rng.randf())
				_blob(st, Vector3(0, 1.15 + rng.randf_range(-0.1, 0.25), 0) + off, r2, c)
			_blob(st, Vector3(0, 1.6, 0), 0.45, Color(0.28, 0.46, 0.17))
		"bush":
			for i in range(3):
				var a2: float = float(i) * 2.1
				_blob(st, Vector3(cos(a2) * 0.22, 0.2, sin(a2) * 0.22), rng.randf_range(0.22, 0.32), Color(0.16, 0.32, 0.13).lerp(Color(0.25, 0.4, 0.16), rng.randf()))
		"flowers":
			var petals: Array[Color] = [Color(0.95, 0.92, 0.85), Color(0.98, 0.82, 0.3), Color(0.85, 0.3, 0.3), Color(0.7, 0.5, 0.85)]
			for i in range(9):
				var p: Vector3 = Vector3(rng.randf_range(-0.45, 0.45), 0, rng.randf_range(-0.45, 0.45))
				var h: float = rng.randf_range(0.16, 0.3)
				_blade(st, p, 0.025, h, Color(0.25, 0.45, 0.2), rng.randf() * TAU)
				_blob(st, p + Vector3(0, h, 0), 0.05, petals[rng.randi() % petals.size()], 1.0)
		"grass":
			for i in range(11):
				var p2: Vector3 = Vector3(rng.randf_range(-0.35, 0.35), 0, rng.randf_range(-0.35, 0.35))
				_blade(st, p2, rng.randf_range(0.035, 0.06), rng.randf_range(0.18, 0.38), Color(0.24, 0.42, 0.16), rng.randf() * TAU)
	st.generate_normals()
	return st.commit()


# A flat tapering blade (two triangles, both faces drawn by the material); alpha = bend at the tip.
func _blade(st: SurfaceTool, base: Vector3, w: float, h: float, c: Color, yaw: float) -> void:
	var side: Vector3 = Vector3(cos(yaw), 0, sin(yaw)) * w
	var lean: Vector3 = Vector3(-sin(yaw), 0, cos(yaw)) * h * 0.25
	var root: Color = Color(c.r * 0.55, c.g * 0.6, c.b * 0.5, 0.0)
	var top: Color = Color(minf(1.0, c.r * 1.35), minf(1.0, c.g * 1.3), c.b * 1.1, 1.0)
	_tri(st, base - side, base + side, base + lean + Vector3(0, h, 0), root, root, top)


func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, ca: Color, cb: Color, cc: Color) -> void:
	st.set_color(ca)
	st.add_vertex(a)
	st.set_color(cb)
	st.add_vertex(b)
	st.set_color(cc)
	st.add_vertex(c)


func _cylinder(st: SurfaceTool, base: Vector3, r: float, h: float, seg: int, c: Color, bend: float) -> void:
	var col: Color = Color(c.r, c.g, c.b, bend)
	for i in range(seg):
		var a0: float = float(i) / float(seg) * TAU
		var a1: float = float(i + 1) / float(seg) * TAU
		var p0: Vector3 = base + Vector3(cos(a0) * r, 0, sin(a0) * r)
		var p1: Vector3 = base + Vector3(cos(a1) * r, 0, sin(a1) * r)
		var up: Vector3 = Vector3(0, h, 0)
		_tri(st, p0, p0 + up, p1, col, col, col)
		_tri(st, p1, p0 + up, p1 + up, col, col, col)


func _cone(st: SurfaceTool, base: Vector3, r: float, h: float, seg: int, c: Color) -> void:
	var tip_c: Color = Color(minf(1.0, c.r * 1.25), minf(1.0, c.g * 1.2), c.b * 1.1, 0.0)
	var low: Color = Color(c.r * 0.8, c.g * 0.8, c.b * 0.8, 0.0)
	var top: Vector3 = base + Vector3(0, h, 0)
	for i in range(seg):
		var a0: float = float(i) / float(seg) * TAU
		var a1: float = float(i + 1) / float(seg) * TAU
		var p0: Vector3 = base + Vector3(cos(a0) * r, 0, sin(a0) * r)
		var p1: Vector3 = base + Vector3(cos(a1) * r, 0, sin(a1) * r)
		_tri(st, p0, top, p1, low, tip_c, low)
		_tri(st, p1, base, p0, low, low, low) # underside


# A faceted ball (low-poly icosphere-ish): 6 longitudes × 4 latitudes, shaded darker at the bottom.
func _blob(st: SurfaceTool, centre: Vector3, r: float, c: Color, bend: float = 0.0) -> void:
	var lon: int = 7
	var lat: int = 4
	for j in range(lat):
		var t0: float = float(j) / float(lat) * PI
		var t1: float = float(j + 1) / float(lat) * PI
		for i in range(lon):
			var a0: float = float(i) / float(lon) * TAU
			var a1: float = float(i + 1) / float(lon) * TAU
			var p00: Vector3 = centre + _sph(a0, t0) * r
			var p01: Vector3 = centre + _sph(a1, t0) * r
			var p10: Vector3 = centre + _sph(a0, t1) * r
			var p11: Vector3 = centre + _sph(a1, t1) * r
			var shade0: float = lerpf(1.15, 0.7, float(j) / float(lat))
			var shade1: float = lerpf(1.15, 0.7, float(j + 1) / float(lat))
			var c0: Color = Color(minf(1.0, c.r * shade0), minf(1.0, c.g * shade0), minf(1.0, c.b * shade0), bend)
			var c1: Color = Color(c.r * shade1, c.g * shade1, c.b * shade1, bend)
			if j > 0:
				_tri(st, p00, p01, p10, c0, c0, c1)
			if j < lat - 1:
				_tri(st, p01, p11, p10, c0, c1, c1)


static func _sph(a: float, t: float) -> Vector3:
	return Vector3(sin(t) * cos(a), cos(t), sin(t) * sin(a))


# ---------------------------------------------------------------- placement

# One MultiMeshInstance3D of `kind` for the given transforms and per-instance tints.
func instance(kind: String, xforms: Array[Transform3D], tints: Array[Color], grass_like: bool, view_range: float) -> MultiMeshInstance3D:
	var mm: MultiMesh = MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true # both materials read the tint from INSTANCE_CUSTOM
	mm.mesh = mesh(kind)
	mm.instance_count = xforms.size()
	for i in range(xforms.size()):
		mm.set_instance_transform(i, xforms[i])
		mm.set_instance_custom_data(i, tints[i])
	var mmi: MultiMeshInstance3D = MultiMeshInstance3D.new()
	mmi.multimesh = mm
	if grass_like:
		mmi.material_override = grass_material()
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	else:
		mmi.material_override = _tinted_material()
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	if view_range > 0.0:
		mmi.visibility_range_end = view_range
		mmi.visibility_range_end_margin = view_range * 0.15
		mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	return mmi


var _tint_mat: ShaderMaterial = null


# Solid flora: vertex colour × per-instance colour (StandardMaterial cannot multiply both).
func _tinted_material() -> ShaderMaterial:
	if _tint_mat == null:
		var sh: Shader = Shader.new()
		sh.code = "shader_type spatial;\nrender_mode cull_disabled;\nvarying vec3 tint;\nvoid vertex() { tint = INSTANCE_CUSTOM.rgb; }\nvoid fragment() { ALBEDO = COLOR.rgb * tint; ROUGHNESS = 0.9; SPECULAR = 0.25; }\n"
		_tint_mat = ShaderMaterial.new()
		_tint_mat.shader = sh
	return _tint_mat
