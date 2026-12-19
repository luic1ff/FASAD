extends RefCounted
# Loads the Kenney city kits (assets/kenney/<kit>/*.glb) and assembles buildings from data/visuals.json.
# Model names are "<kit>/<model>", e.g. "industrial/building-c". Client only.

const KIT_PATH: String = "res://assets/kenney/%s.glb"
const VISUALS_PATH: String = "res://data/visuals.json"
const COLORMAP_SHADER: Shader = preload("res://src/client/shaders/kit_colormap.gdshader")

var visuals: Dictionary = {}
var night_windows: bool = true
var _scenes: Dictionary = {} # name -> PackedScene
var _parts: Dictionary = {} # name -> Array of [Mesh, Transform3D]
var _bounds: Dictionary = {} # name -> AABB
# Colormap materials, one per kit texture. atmosphere.gd drives their "night" and "energy".
var _window_materials: Dictionary = {}


func load_visuals() -> bool:
	var f: FileAccess = FileAccess.open(VISUALS_PATH, FileAccess.READ)
	if f == null:
		push_error("Kit: cannot open " + VISUALS_PATH)
		return false
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("Kit: bad JSON in " + VISUALS_PATH)
		return false
	visuals = parsed
	return true


# A kit name ("roads/road-straight") or a full resource path ("res://assets/x.glb").
static func model_path(model: String) -> String:
	return model if model.begins_with("res://") else KIT_PATH % model


func has_model(model: String) -> bool:
	return ResourceLoader.exists(model_path(model))


func kit_scale() -> float:
	return float(visuals.get("kit_scale", 2.0))


func instance(model: String) -> Node3D:
	if not _scenes.has(model):
		if not has_model(model):
			push_warning("Kit: missing model " + model)
			return Node3D.new()
		_scenes[model] = load(model_path(model))
		var probe: Node = (_scenes[model] as PackedScene).instantiate()
		_prepare(probe) # meshes are shared resources: fixing them once fixes every instance
		probe.free()
	return (_scenes[model] as PackedScene).instantiate() as Node3D


# Swap the kit's (unlit) colormap material for the lit colormap shader, with the palette variation
# chosen for that kit in visuals.json "kit_textures".
func _prepare(n: Node) -> void:
	if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
		var mesh: Mesh = (n as MeshInstance3D).mesh
		for i in range(mesh.get_surface_count()):
			var surface: Material = mesh.surface_get_material(i)
			if surface is ShaderMaterial and surface.resource_path.ends_with("/windows.tres"):
				_window_materials[surface.resource_path] = surface
			if surface != null and surface.resource_path.begins_with("res://assets/period/"):
				continue
			var mat: BaseMaterial3D = mesh.surface_get_material(i) as BaseMaterial3D
			if mat == null or mat.albedo_texture == null:
				continue
			var tex_path: String = mat.albedo_texture.resource_path
			var kit: String = tex_path.trim_prefix("res://assets/kenney/").get_slice("/", 0)
			var variation: String = str((visuals.get("kit_textures", {}) as Dictionary).get(kit, ""))
			if variation != "" and ResourceLoader.exists(variation):
				tex_path = variation
			if not _window_materials.has(tex_path):
				_window_materials[tex_path] = _colormap_material(load(tex_path) as Texture2D, not (visuals.get("no_window_kits", []) as Array).has(kit))
				if kit == "roads":
					(_window_materials[tex_path] as ShaderMaterial).set_shader_parameter("period_road", true)
			if mesh is ArrayMesh:
				(mesh as ArrayMesh).surface_set_material(i, _window_materials[tex_path])
	for c in n.get_children():
		_prepare(c)


func _colormap_material(tex: Texture2D, windows: bool = true) -> ShaderMaterial:
	var sm: ShaderMaterial = ShaderMaterial.new()
	sm.shader = COLORMAP_SHADER
	sm.set_shader_parameter("albedo_tex", tex)
	var cfg: Dictionary = visuals.get("night", {})
	var c: Array = cfg.get("window_color", [1.0, 0.72, 0.4])
	sm.set_shader_parameter("light_color", Color(float(c[0]), float(c[1]), float(c[2])))
	sm.set_shader_parameter("energy", float(cfg.get("window_energy", 3.5)))
	sm.set_shader_parameter("on_chance", float(cfg.get("window_on_chance", 0.55)))
	sm.set_shader_parameter("night", 1.0 if night_windows else 0.0)
	sm.set_shader_parameter("windows", 1.0 if windows else 0.0)
	return sm


# Bounding box of a model in its own space.
func bounds(model: String) -> AABB:
	if _bounds.has(model):
		return _bounds[model]
	var box: AABB = AABB()
	var first: bool = true
	for p in parts(model):
		var a: AABB = (p[1] as Transform3D) * (p[0] as Mesh).get_aabb()
		box = a if first else box.merge(a)
		first = false
	_bounds[model] = box
	return box


# A model normalised: centred on its footprint, standing on y=0, front at +Z (kit vehicles already are).
func vehicle(cfg: Dictionary) -> Node3D:
	var model: String = str(cfg.get("model", "cars/sedan"))
	var holder: Node3D = Node3D.new()
	var inst: Node3D = instance(model)
	var box: AABB = bounds(model)
	var yaw: float = deg_to_rad(float(cfg.get("yaw", 0.0)))
	var length: float = float(cfg.get("length", 1.0))
	var native_len: float = box.size.z if is_zero_approx(fmod(absf(rad_to_deg(yaw)), 180.0)) else box.size.x
	var s: float = length / maxf(0.001, native_len)
	if cfg.has("height"):
		s = float(cfg["height"]) / maxf(0.001, box.size.y)
	var pivot: Node3D = Node3D.new()
	pivot.rotation.y = yaw
	pivot.scale = Vector3.ONE * s
	inst.position = Vector3(-box.get_center().x, -box.position.y, -box.get_center().z)
	pivot.add_child(inst)
	holder.add_child(pivot)
	holder.set_meta("height", box.size.y * s)
	return holder


# Mesh parts of a model with their transforms relative to the model root (for MultiMesh).
func parts(model: String) -> Array:
	if _parts.has(model):
		return _parts[model]
	var out: Array = []
	var inst: Node3D = instance(model)
	_collect(inst, Transform3D.IDENTITY, out)
	inst.free()
	_parts[model] = out
	return out


func _collect(n: Node, parent_xf: Transform3D, out: Array) -> void:
	var xf: Transform3D = parent_xf
	if n is Node3D:
		xf = parent_xf * (n as Node3D).transform
	if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
		out.append([(n as MeshInstance3D).mesh, xf])
	for c in n.get_children():
		_collect(c, xf, out)


# One MultiMeshInstance3D per mesh part: thousands of pieces at the cost of a few draw calls.
func add_multimesh(parent: Node3D, model: String, xforms: Array[Transform3D], cast_shadows: bool = false) -> void:
	if xforms.is_empty():
		return
	for part in parts(model):
		var mm: MultiMesh = MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = part[0]
		mm.instance_count = xforms.size()
		var part_xf: Transform3D = part[1]
		for i in range(xforms.size()):
			mm.set_instance_transform(i, xforms[i] * part_xf)
		var mmi: MultiMeshInstance3D = MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if cast_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent.add_child(mmi)


# Transform that puts a kit model with its front towards -Z (our facade side), centred at `pos`,
# at kit scale but shrunk to fit `fit` (world units, x/z) if it would overhang.
func placed_xform(model: String, pos: Vector3, yaw_deg: float, scale: float, fit: Vector2 = Vector2.ZERO) -> Transform3D:
	var box: AABB = bounds(model)
	# front_yaw turns the old Kenney models (front to +Z); the Blender-built v2 models already face -Z.
	var base: float = 0.0 if model.contains("/period/v2/") else float(visuals.get("front_yaw", 180.0))
	var yaw: float = deg_to_rad(base + yaw_deg)
	var odd: bool = is_equal_approx(absf(cos(yaw)), 0.0)
	var sx: float = box.size.z if odd else box.size.x
	var sz: float = box.size.x if odd else box.size.z
	var s: float = scale
	if fit != Vector2.ZERO:
		s = minf(s, minf(fit.x / maxf(0.001, sx), fit.y / maxf(0.001, sz)))
	var basis: Basis = Basis(Vector3.UP, yaw).scaled(Vector3.ONE * s)
	var centre: Vector3 = Vector3(box.get_center().x, box.position.y, box.get_center().z)
	return Transform3D(basis, pos - basis * centre)


# ---------------------------------------------------------------- buildings

func building_spec(type_id: String) -> Dictionary:
	return (visuals.get("buildings", {}) as Dictionary).get(type_id, {})


# Building art centred on its footprint, front (-Z) facing the access road once the caller rotates it.
func build_building(type_id: String) -> Node3D:
	return build_spec(building_spec(type_id))


# spec: {model, tiles [w, d], fill, scale, yaw, offset [x, z], field {color, crop, rows}, props [...]}.
# Positions are world units relative to the footprint centre; root meta "height" = roof height.
func build_spec(spec: Dictionary) -> Node3D:
	var root: Node3D = Node3D.new()
	var tiles: Array = spec.get("tiles", [1, 1])
	var tile: float = float(visuals.get("tile", 2.0))
	var foot: Vector2 = Vector2(float(tiles[0]), float(tiles[1])) * tile
	var height: float = 0.3
	if spec.has("field"):
		height = maxf(height, _build_field(root, spec["field"], foot))
	if spec.has("model"):
		var model: String = str(spec["model"])
		var offset: Array = spec.get("offset", [0.0, 0.0])
		var fill: float = float(spec.get("fill", 0.92))
		var inst: Node3D = instance(model)
		inst.transform = placed_xform(model, Vector3(float(offset[0]), 0.0, float(offset[1])), float(spec.get("yaw", 0.0)), float(spec.get("scale", kit_scale())), foot * fill)
		root.add_child(inst)
		height = maxf(height, bounds(model).size.y * inst.transform.basis.get_scale().y)
	for p_var in spec.get("props", []):
		var p: Dictionary = p_var
		var pm: String = str(p["model"])
		var pos: Array = p.get("pos", [0.0, 0.0])
		var node: Node3D = instance(pm)
		node.transform = placed_xform(pm, Vector3(float(pos[0]), float(p.get("y", 0.0)), float(pos[1])), float(p.get("rot", 0.0)), float(p.get("scale", kit_scale())))
		root.add_child(node)
		height = maxf(height, float(p.get("y", 0.0)) + bounds(pm).size.y * node.transform.basis.get_scale().y)
	root.set_meta("height", height)
	return root


# A ploughed field: soil with crop rows across the footprint. Returns its height.
func _build_field(root: Node3D, cfg: Dictionary, foot: Vector2) -> float:
	var soil_c: Array = cfg.get("color", [0.42, 0.32, 0.22])
	var crop_c: Array = cfg.get("crop", [0.75, 0.68, 0.3])
	var rows: int = int(cfg.get("rows", 8))
	var crop_h: float = float(cfg.get("height", 0.18))
	var margin: float = 0.12
	var soil: MeshInstance3D = _flat_box(Vector3(foot.x - margin, 0.04, foot.y - margin), Vector3(0, 0.02, 0), Color(float(soil_c[0]), float(soil_c[1]), float(soil_c[2])))
	root.add_child(soil)
	var crop_mat: StandardMaterial3D = StandardMaterial3D.new()
	crop_mat.albedo_color = Color(float(crop_c[0]), float(crop_c[1]), float(crop_c[2]))
	crop_mat.roughness = 0.9
	var row_len: float = foot.x - margin * 3.0
	var mesh: BoxMesh = BoxMesh.new()
	mesh.size = Vector3(row_len, crop_h, (foot.y - margin * 2.0) / float(rows) * 0.55)
	mesh.material = crop_mat
	for r in range(rows):
		var z: float = -foot.y * 0.5 + margin + (float(r) + 0.5) * (foot.y - margin * 2.0) / float(rows)
		var mi: MeshInstance3D = MeshInstance3D.new()
		mi.mesh = mesh
		mi.position = Vector3(0, 0.04 + crop_h * 0.5, z)
		root.add_child(mi)
	return crop_h + 0.04


static func _flat_box(size: Vector3, pos: Vector3, color: Color) -> MeshInstance3D:
	var mi: MeshInstance3D = MeshInstance3D.new()
	var mesh: BoxMesh = BoxMesh.new()
	mesh.size = size
	mi.mesh = mesh
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.95
	mi.material_override = mat
	mi.position = pos
	return mi


# Random background building for an empty lot, from a "city_houses" district entry.
static func random_house_spec(cfg: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	var models: Array = cfg.get("models", [])
	if models.is_empty():
		return {}
	var spec: Dictionary = {"model": str(models[rng.randi() % models.size()]), "tiles": [1, 1], "fill": float(cfg.get("fill", 0.92))}
	var props: Array = cfg.get("props", [])
	if not props.is_empty() and rng.randf() < float(cfg.get("prop_chance", 0.0)):
		spec["props"] = [{"model": str(props[rng.randi() % props.size()]), "pos": [rng.randf_range(-0.4, 0.4), -0.82]}]
	return spec


# Y rotation that turns the model's -Z front towards the road at `dir` (tile delta lot -> access).
static func facing_rotation(dir: Vector2i) -> float:
	if dir == Vector2i(0, 1):
		return PI
	if dir == Vector2i(1, 0):
		return -PI * 0.5
	if dir == Vector2i(-1, 0):
		return PI * 0.5
	return 0.0
