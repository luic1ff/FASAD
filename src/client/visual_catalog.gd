extends RefCounted

const MODELS_DIR: String = "res://assets/models/"
const TEXTURES_DIR: String = "res://assets/textures/"

var _scene_cache: Dictionary = {}
var _mat_cache: Dictionary = {}


func create_building(building_id: String, is_ghost: bool = false) -> Node3D:
	var root: Node3D = Node3D.new()
	root.name = "Bld_%s" % building_id
	match building_id:
		"bakery":
			_build_bakery(root, is_ghost)
		"jazz_club":
			_build_jazz_club(root, is_ghost)
		"vent_shaft":
			_build_vent_shaft(root, is_ghost)
		"still":
			_build_still(root, is_ghost)
		"stash":
			_build_stash(root, is_ghost)
		"valve":
			_build_valve(root, is_ghost)
		_:
			_add_box(root, Vector3(1.1, 1.0, 1.1), Vector3(0.0, 0.5, 0.0), Color(0.65, 0.65, 0.68), is_ghost)
	return root


func create_street_lamp(is_double: bool = false) -> Node3D:
	var root: Node3D = Node3D.new()
	root.name = "StreetLamp"
	var glb_name: String = "detail-light-double.glb" if is_double else "detail-light-single.glb"
	var glb_node: Node3D = _instantiate_fitted_glb(glb_name, 0.85, 2.35, Vector3.ZERO)
	if glb_node != null:
		_apply_cast_iron_finish(glb_node)
		root.add_child(glb_node)
	else:
		_add_cyl(root, 0.05, 0.08, 2.2, Vector3(0.0, 1.1, 0.0), Color(0.08, 0.09, 0.11), false, 0.78, 0.42)
		_add_box(root, Vector3(0.35, 0.06, 0.08), Vector3(0.15, 2.18, 0.0), Color(0.08, 0.09, 0.11), false, 0.78, 0.42)

	# Warm amber emissive lantern head
	var bulb_offset_x: float = 0.0 if is_double else 0.18
	if is_double:
		_add_emissive_box(root, Vector3(0.16, 0.12, 0.16), Vector3(-0.26, 2.12, 0.0), Color(1.0, 0.78, 0.38), 2.4, false)
		_add_emissive_box(root, Vector3(0.16, 0.12, 0.16), Vector3(0.26, 2.12, 0.0), Color(1.0, 0.78, 0.38), 2.4, false)
	else:
		_add_emissive_box(root, Vector3(0.16, 0.12, 0.16), Vector3(bulb_offset_x, 2.12, 0.0), Color(1.0, 0.78, 0.38), 2.4, false)

	var light: OmniLight3D = OmniLight3D.new()
	light.name = "LampLight"
	light.position = Vector3(bulb_offset_x, 2.05, 0.0)
	light.light_color = Color(1.0, 0.74, 0.36)
	light.light_energy = 1.65
	light.omni_range = 6.5
	light.omni_attenuation = 1.4
	light.shadow_enabled = false
	root.add_child(light)
	return root


func tint_vent_node(vent_node: Node3D, danger: float) -> void:
	for child in vent_node.get_children():
		_tint_vent_recursive(child, danger)


func _tint_vent_recursive(node: Node, danger: float) -> void:
	if node is MeshInstance3D:
		var mi: MeshInstance3D = node as MeshInstance3D
		if mi.has_meta("vent_base_color") and mi.material_override is StandardMaterial3D:
			var base_col: Color = mi.get_meta("vent_base_color") as Color
			var mat: StandardMaterial3D = mi.material_override as StandardMaterial3D
			mat.albedo_color = base_col.lerp(Color(0.95, 0.26, 0.14), danger)
			if danger > 0.02:
				mat.emission_enabled = true
				mat.emission = Color(1.0, 0.36, 0.12)
				mat.emission_energy_multiplier = danger * 1.4
			else:
				mat.emission_enabled = false
	for child in node.get_children():
		_tint_vent_recursive(child, danger)


func _apply_cast_iron_finish(node: Node) -> void:
	if node is MeshInstance3D:
		var mi: MeshInstance3D = node as MeshInstance3D
		var surf_count: int = mi.mesh.get_surface_count() if mi.mesh != null else 0
		for i in range(surf_count):
			var base_mat: Material = mi.get_active_material(i)
			var iron_mat: StandardMaterial3D = null
			if base_mat is StandardMaterial3D:
				var std_mat: StandardMaterial3D = base_mat as StandardMaterial3D
				if std_mat.emission_enabled and std_mat.emission_energy_multiplier > 0.05:
					continue
				iron_mat = std_mat.duplicate() as StandardMaterial3D
				if iron_mat.albedo_texture != null:
					iron_mat.albedo_color = iron_mat.albedo_color * Color(0.26, 0.28, 0.32, 1.0)
				else:
					iron_mat.albedo_color = Color(0.10, 0.11, 0.13, 1.0)
			else:
				iron_mat = StandardMaterial3D.new()
				iron_mat.albedo_color = Color(0.10, 0.11, 0.13, 1.0)
			iron_mat.metallic = 0.78
			iron_mat.roughness = 0.42
			mi.set_surface_override_material(i, iron_mat)
	for child in node.get_children():
		_apply_cast_iron_finish(child)


func apply_ghost_tint(root: Node, is_valid: bool) -> void:
	var col: Color = Color(0.28, 0.95, 0.48, 0.45) if is_valid else Color(0.98, 0.25, 0.22, 0.45)
	_apply_ghost_recursive(root, col)


func _apply_ghost_recursive(node: Node, col: Color) -> void:
	if node is MeshInstance3D:
		var mi: MeshInstance3D = node as MeshInstance3D
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.albedo_color = col
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.emission_enabled = true
		mat.emission = Color(col.r, col.g, col.b)
		mat.emission_energy_multiplier = 0.45
		mi.material_override = mat
	for child in node.get_children():
		_apply_ghost_recursive(child, col)


func create_wet_cobble_material() -> StandardMaterial3D:
	if _mat_cache.has("wet_cobble"):
		return _mat_cache["wet_cobble"] as StandardMaterial3D

	var mat: StandardMaterial3D = StandardMaterial3D.new()
	var tex_path: String = _find_texture(["cobble", "road", "asphalt", "street"])
	if tex_path != "":
		var tex: Texture2D = load(tex_path) as Texture2D
		if tex != null:
			mat.albedo_texture = tex
			mat.uv1_triplanar = true
			mat.uv1_scale = Vector3(0.35, 0.35, 0.35)

	# Procedural wet cobblestone albedo + puddle roughness patches
	var noise_albedo: FastNoiseLite = FastNoiseLite.new()
	noise_albedo.seed = 1924
	noise_albedo.noise_type = FastNoiseLite.TYPE_CELLULAR
	noise_albedo.frequency = 0.14
	var albedo_tex: NoiseTexture2D = NoiseTexture2D.new()
	albedo_tex.width = 256
	albedo_tex.height = 256
	albedo_tex.seamless = true
	albedo_tex.noise = noise_albedo

	var color_ramp: Gradient = Gradient.new()
	color_ramp.set_color(0, Color(0.09, 0.11, 0.15, 1.0))
	color_ramp.set_color(1, Color(0.18, 0.21, 0.27, 1.0))
	albedo_tex.color_ramp = color_ramp
	if mat.albedo_texture == null:
		mat.albedo_texture = albedo_tex
		mat.uv1_triplanar = true
		mat.uv1_scale = Vector3(0.22, 0.22, 0.22)
	else:
		mat.albedo_color = Color(0.45, 0.50, 0.60, 1.0)

	var puddle_noise: FastNoiseLite = FastNoiseLite.new()
	puddle_noise.seed = 404
	puddle_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	puddle_noise.frequency = 0.045
	puddle_noise.fractal_octaves = 3
	var rough_tex: NoiseTexture2D = NoiseTexture2D.new()
	rough_tex.width = 256
	rough_tex.height = 256
	rough_tex.seamless = true
	rough_tex.noise = puddle_noise
	var rough_ramp: Gradient = Gradient.new()
	rough_ramp.set_color(0, Color(0.12, 0.12, 0.12, 1.0))
	rough_ramp.set_color(1, Color(0.84, 0.84, 0.84, 1.0))
	rough_tex.color_ramp = rough_ramp

	mat.roughness = 0.85
	mat.roughness_texture = rough_tex
	mat.metallic = 0.12
	_mat_cache["wet_cobble"] = mat
	return mat


func create_brick_material(warm_tint: Color = Color(0.26, 0.15, 0.11, 1.0)) -> StandardMaterial3D:
	var key: String = "brick_%s" % warm_tint.to_html(false)
	if _mat_cache.has(key):
		return _mat_cache[key] as StandardMaterial3D

	var mat: StandardMaterial3D = StandardMaterial3D.new()
	var tex_path: String = _find_texture(["brick", "basement", "wall"])
	if tex_path != "":
		var tex: Texture2D = load(tex_path) as Texture2D
		if tex != null:
			mat.albedo_texture = tex
			mat.albedo_color = warm_tint.lightened(0.35)
			mat.uv1_triplanar = true
			mat.uv1_scale = Vector3(0.3, 0.3, 0.3)

	if mat.albedo_texture == null:
		var brick_noise: FastNoiseLite = FastNoiseLite.new()
		brick_noise.seed = 777
		brick_noise.noise_type = FastNoiseLite.TYPE_CELLULAR
		brick_noise.frequency = 0.18
		var brick_tex: NoiseTexture2D = NoiseTexture2D.new()
		brick_tex.width = 256
		brick_tex.height = 256
		brick_tex.seamless = true
		brick_tex.noise = brick_noise
		var ramp: Gradient = Gradient.new()
		ramp.set_color(0, warm_tint.darkened(0.25))
		ramp.set_color(1, warm_tint.lightened(0.15))
		brick_tex.color_ramp = ramp
		mat.albedo_texture = brick_tex
		mat.uv1_triplanar = true
		mat.uv1_scale = Vector3(0.25, 0.25, 0.25)

	mat.roughness = 0.88
	mat.metallic = 0.05
	_mat_cache[key] = mat
	return mat


func create_stone_foundation_material() -> StandardMaterial3D:
	if _mat_cache.has("stone_foundation"):
		return _mat_cache["stone_foundation"] as StandardMaterial3D
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = Color(0.10, 0.12, 0.15, 1.0)
	mat.roughness = 0.92
	mat.metallic = 0.06
	_mat_cache["stone_foundation"] = mat
	return mat


func create_canal_water_material() -> StandardMaterial3D:
	if _mat_cache.has("canal_water"):
		return _mat_cache["canal_water"] as StandardMaterial3D
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = Color(0.03, 0.07, 0.09, 0.95)
	mat.roughness = 0.08
	mat.metallic = 0.28
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_mat_cache["canal_water"] = mat
	return mat


# --- 6 Distinct Building Assemblies ---

func _build_bakery(root: Node3D, is_ghost: bool) -> void:
	# Warm cream/terracotta 2-story corner bakery with pitched roof, chimney, awning & glowing storefront
	_add_box(root, Vector3(1.52, 0.14, 1.52), Vector3(0.0, 0.07, 0.0), Color(0.24, 0.23, 0.25), is_ghost)
	# Ground floor
	_add_box(root, Vector3(1.42, 0.72, 1.36), Vector3(0.0, 0.50, -0.04), Color(0.76, 0.56, 0.40), is_ghost)
	# Upper floor
	_add_box(root, Vector3(1.36, 0.58, 1.30), Vector3(0.0, 1.15, -0.04), Color(0.84, 0.70, 0.52), is_ghost)
	# Cornice & stepped roof
	_add_box(root, Vector3(1.50, 0.10, 1.44), Vector3(0.0, 1.48, -0.04), Color(0.32, 0.22, 0.18), is_ghost)
	_add_box(root, Vector3(1.24, 0.22, 1.18), Vector3(0.0, 1.64, -0.04), Color(0.55, 0.24, 0.19), is_ghost)
	# Bakery oven chimney
	_add_box(root, Vector3(0.28, 0.75, 0.28), Vector3(-0.42, 1.85, -0.34), Color(0.45, 0.22, 0.18), is_ghost)
	_add_box(root, Vector3(0.34, 0.08, 0.34), Vector3(-0.42, 2.24, -0.34), Color(0.25, 0.22, 0.22), is_ghost)
	# Awning (GLB if available, fallback striped box)
	var awning: Node3D = null if is_ghost else _instantiate_fitted_glb("detail-awning-wide.glb", 1.25, 0.35, Vector3(0.0, 0.72, 0.72))
	if awning != null:
		root.add_child(awning)
	else:
		_add_box(root, Vector3(1.24, 0.14, 0.34), Vector3(0.0, 0.78, 0.74), Color(0.75, 0.25, 0.20), is_ghost)
	# Warm glowing storefront windows & upper windows
	_add_emissive_box(root, Vector3(0.95, 0.34, 0.06), Vector3(0.0, 0.42, 0.65), Color(1.0, 0.78, 0.42), 2.1, is_ghost)
	_add_emissive_box(root, Vector3(0.28, 0.26, 0.06), Vector3(-0.34, 1.16, 0.62), Color(1.0, 0.80, 0.48), 1.6, is_ghost)
	_add_emissive_box(root, Vector3(0.28, 0.26, 0.06), Vector3(0.34, 1.16, 0.62), Color(1.0, 0.80, 0.48), 1.6, is_ghost)
	# Glowing signboard
	_add_emissive_box(root, Vector3(0.88, 0.20, 0.08), Vector3(0.0, 0.96, 0.66), Color(1.0, 0.68, 0.28), 2.4, is_ghost)


func _build_jazz_club(root: Node3D, is_ghost: bool) -> void:
	# Tall Art-Deco speakeasy: dark burgundy/charcoal tower, stepped crown, neon marquee & vertical blade sign
	_add_box(root, Vector3(1.62, 0.14, 1.56), Vector3(0.0, 0.07, 0.0), Color(0.16, 0.16, 0.20), is_ghost)
	# Main 2.5-story body
	_add_box(root, Vector3(1.50, 1.65, 1.38), Vector3(0.0, 0.96, -0.05), Color(0.34, 0.11, 0.17), is_ghost)
	# Art Deco pilasters
	_add_box(root, Vector3(0.16, 1.72, 1.44), Vector3(-0.68, 0.98, -0.05), Color(0.18, 0.16, 0.20), is_ghost, 0.25, 0.55)
	_add_box(root, Vector3(0.16, 1.72, 1.44), Vector3(0.68, 0.98, -0.05), Color(0.18, 0.16, 0.20), is_ghost, 0.25, 0.55)
	# Stepped Deco crown
	_add_box(root, Vector3(1.58, 0.14, 1.46), Vector3(0.0, 1.85, -0.05), Color(0.22, 0.20, 0.24), is_ghost)
	_add_box(root, Vector3(1.10, 0.28, 1.04), Vector3(0.0, 2.06, -0.05), Color(0.28, 0.12, 0.18), is_ghost)
	_add_box(root, Vector3(0.64, 0.22, 0.64), Vector3(0.0, 2.31, -0.05), Color(0.18, 0.16, 0.20), is_ghost)
	# Canopy marquee
	_add_box(root, Vector3(1.16, 0.18, 0.42), Vector3(0.0, 0.72, 0.76), Color(0.15, 0.13, 0.18), is_ghost, 0.4, 0.4)
	# Neon marquee trim & vertical blade sign
	_add_emissive_box(root, Vector3(1.12, 0.14, 0.08), Vector3(0.0, 0.76, 0.98), Color(1.0, 0.72, 0.22), 2.8, is_ghost)
	_add_emissive_box(root, Vector3(0.12, 0.85, 0.26), Vector3(0.64, 1.45, 0.76), Color(0.95, 0.28, 0.55), 3.0, is_ghost)
	# Tall glowing club windows
	_add_emissive_box(root, Vector3(0.22, 0.68, 0.06), Vector3(-0.34, 1.32, 0.65), Color(1.0, 0.78, 0.34), 2.0, is_ghost)
	_add_emissive_box(root, Vector3(0.22, 0.68, 0.06), Vector3(0.0, 1.32, 0.65), Color(1.0, 0.78, 0.34), 2.0, is_ghost)
	_add_emissive_box(root, Vector3(0.22, 0.68, 0.06), Vector3(0.34, 1.32, 0.65), Color(1.0, 0.78, 0.34), 2.0, is_ghost)


func _build_vent_shaft(root: Node3D, is_ghost: bool) -> void:
	# Industrial ventilation chimney with heavy brick plinth, riveted stack, louver housing & rain cowl
	var base_col: Color = Color(0.28, 0.29, 0.33)
	var stack_col: Color = Color(0.38, 0.43, 0.49)
	var cap_col: Color = Color(0.20, 0.23, 0.27)

	_add_box(root, Vector3(1.36, 0.26, 1.36), Vector3(0.0, 0.13, 0.0), base_col, is_ghost, 0.15, 0.82)
	var stack: MeshInstance3D = _add_cyl(root, 0.38, 0.48, 1.35, Vector3(0.0, 0.92, 0.0), stack_col, is_ghost, 0.55, 0.45)
	stack.set_meta("vent_base_color", stack_col)
	# Rivet rings
	_add_cyl(root, 0.46, 0.46, 0.08, Vector3(0.0, 0.65, 0.0), cap_col, is_ghost, 0.65, 0.4)
	_add_cyl(root, 0.43, 0.43, 0.08, Vector3(0.0, 1.25, 0.0), cap_col, is_ghost, 0.65, 0.4)
	# Louver collar + top rain cap
	var cap: MeshInstance3D = _add_box(root, Vector3(1.06, 0.14, 1.06), Vector3(0.0, 1.72, 0.0), cap_col, is_ghost, 0.6, 0.4)
	cap.set_meta("vent_base_color", cap_col)
	_add_box(root, Vector3(0.76, 0.10, 0.76), Vector3(0.0, 1.84, 0.0), cap_col, is_ghost, 0.6, 0.4)
	# Subtle cyan-amber vertical link beacon
	_add_emissive_box(root, Vector3(0.84, 0.07, 0.84), Vector3(0.0, 1.56, 0.0), Color(0.45, 0.88, 1.0), 1.8, is_ghost)


func _build_still(root: Node3D, is_ghost: bool) -> void:
	# Copper moonshine still: dark brick furnace base, copper potbelly boiler, swan-neck dome, condenser tank & firebox glow
	_add_box(root, Vector3(1.48, 0.24, 1.32), Vector3(0.0, 0.12, 0.0), Color(0.24, 0.16, 0.14), is_ghost, 0.1, 0.85)
	# Copper boiler kettle
	_add_cyl(root, 0.48, 0.56, 1.15, Vector3(-0.22, 0.80, -0.05), Color(0.80, 0.45, 0.20), is_ghost, 0.8, 0.28)
	_add_cyl(root, 0.24, 0.46, 0.35, Vector3(-0.22, 1.52, -0.05), Color(0.84, 0.50, 0.24), is_ghost, 0.8, 0.25)
	# Overhead swan-neck pipe to condenser
	_add_cyl(root, 0.09, 0.09, 0.72, Vector3(0.10, 1.66, 0.06), Color(0.75, 0.55, 0.30), is_ghost, 0.8, 0.3, Vector3(0.0, 0.0, 90.0))
	# Condenser column
	_add_cyl(root, 0.28, 0.30, 1.25, Vector3(0.46, 0.86, 0.16), Color(0.42, 0.45, 0.48), is_ghost, 0.7, 0.38)
	# Glowing firebox slit
	_add_emissive_box(root, Vector3(0.48, 0.14, 0.08), Vector3(-0.22, 0.30, 0.54), Color(1.0, 0.46, 0.12), 2.8, is_ghost)
	# Pressure gauge
	_add_emissive_box(root, Vector3(0.14, 0.14, 0.08), Vector3(-0.22, 1.10, 0.52), Color(1.0, 0.82, 0.38), 1.6, is_ghost)


func _build_stash(root: Node3D, is_ghost: bool) -> void:
	# Contraband hideout: pallet base, stacked crates & barrels, tarp cover & warm lantern
	var pallet: Node3D = null if is_ghost else _instantiate_fitted_glb("pallet.glb", 1.45, 0.22, Vector3(0.0, 0.0, 0.0))
	if pallet != null:
		root.add_child(pallet)
	else:
		_add_box(root, Vector3(1.45, 0.14, 1.45), Vector3(0.0, 0.07, 0.0), Color(0.34, 0.24, 0.15), is_ghost)

	# Stacked wooden crates
	_add_box(root, Vector3(0.76, 0.64, 0.72), Vector3(-0.28, 0.44, -0.22), Color(0.48, 0.35, 0.22), is_ghost)
	_add_box(root, Vector3(0.58, 0.50, 0.56), Vector3(-0.24, 1.00, -0.20), Color(0.40, 0.30, 0.18), is_ghost)
	_add_box(root, Vector3(0.64, 0.52, 0.64), Vector3(0.34, 0.38, 0.24), Color(0.32, 0.36, 0.24), is_ghost)
	# Contraband barrels
	_add_cyl(root, 0.24, 0.26, 0.66, Vector3(0.38, 0.45, -0.34), Color(0.36, 0.24, 0.16), is_ghost, 0.1, 0.7)
	_add_cyl(root, 0.26, 0.26, 0.06, Vector3(0.38, 0.62, -0.34), Color(0.22, 0.24, 0.26), is_ghost, 0.7, 0.4)
	# Warm hideout lantern
	_add_emissive_box(root, Vector3(0.14, 0.20, 0.14), Vector3(0.34, 0.74, 0.24), Color(1.0, 0.70, 0.26), 2.4, is_ghost)


func _build_valve(root: Node3D, is_ghost: bool) -> void:
	# Heavy cast-iron pipe junction with bolted flanges, bonnet, crimson handwheel & glowing gauge
	_add_box(root, Vector3(1.52, 0.14, 1.12), Vector3(0.0, 0.07, 0.0), Color(0.20, 0.21, 0.24), is_ghost, 0.25, 0.75)
	# Horizontal main pipe + flanges
	_add_cyl(root, 0.25, 0.25, 1.72, Vector3(0.0, 0.46, 0.0), Color(0.36, 0.38, 0.42), is_ghost, 0.75, 0.35, Vector3(0.0, 0.0, 90.0))
	_add_cyl(root, 0.36, 0.36, 0.10, Vector3(-0.74, 0.46, 0.0), Color(0.25, 0.26, 0.28), is_ghost, 0.75, 0.4, Vector3(0.0, 0.0, 90.0))
	_add_cyl(root, 0.36, 0.36, 0.10, Vector3(0.74, 0.46, 0.0), Color(0.25, 0.26, 0.28), is_ghost, 0.75, 0.4, Vector3(0.0, 0.0, 90.0))
	# Vertical valve bonnet & stem
	_add_cyl(root, 0.22, 0.28, 0.56, Vector3(0.0, 0.78, 0.0), Color(0.32, 0.34, 0.38), is_ghost, 0.75, 0.35)
	_add_cyl(root, 0.07, 0.07, 0.26, Vector3(0.0, 1.14, 0.0), Color(0.65, 0.65, 0.68), is_ghost, 0.85, 0.25)
	# Crimson spoked handwheel
	_add_cyl(root, 0.48, 0.48, 0.10, Vector3(0.0, 1.24, 0.0), Color(0.88, 0.18, 0.16), is_ghost, 0.3, 0.45)
	_add_box(root, Vector3(0.88, 0.08, 0.08), Vector3(0.0, 1.28, 0.0), Color(0.95, 0.24, 0.20), is_ghost, 0.3, 0.45)
	_add_box(root, Vector3(0.08, 0.08, 0.88), Vector3(0.0, 1.28, 0.0), Color(0.95, 0.24, 0.20), is_ghost, 0.3, 0.45)
	# Illuminated pressure dial
	_add_emissive_box(root, Vector3(0.18, 0.18, 0.08), Vector3(0.0, 0.88, 0.30), Color(1.0, 0.76, 0.30), 2.0, is_ghost)


# --- GLB & Mesh Helpers ---

func _instantiate_fitted_glb(filename: String, max_footprint: float, target_height: float, offset: Vector3) -> Node3D:
	var path: String = MODELS_DIR + filename
	if not ResourceLoader.exists(path):
		return null
	var packed: PackedScene = _scene_cache.get(path, null) as PackedScene
	if packed == null:
		packed = load(path) as PackedScene
		if packed == null:
			return null
		_scene_cache[path] = packed

	var inst: Node3D = packed.instantiate() as Node3D
	if inst == null:
		return null

	var bounds: AABB = _compute_bounds(inst)
	if bounds.size.length_squared() < 0.0001:
		inst.queue_free()
		return null

	var horiz: float = maxf(bounds.size.x, bounds.size.z)
	var scale_xz: float = max_footprint / maxf(0.01, horiz)
	var scale_y: float = target_height / maxf(0.01, bounds.size.y)
	var uniform_scale: float = minf(scale_xz, scale_y)

	var holder: Node3D = Node3D.new()
	holder.position = offset
	inst.scale = Vector3.ONE * uniform_scale
	var center_x: float = (bounds.position.x + bounds.size.x * 0.5) * uniform_scale
	var center_z: float = (bounds.position.z + bounds.size.z * 0.5) * uniform_scale
	var min_y: float = bounds.position.y * uniform_scale
	inst.position = Vector3(-center_x, -min_y, -center_z)
	holder.add_child(inst)
	return holder


func _compute_bounds(node: Node) -> AABB:
	var has_aabb: bool = false
	var total: AABB = AABB()
	if node is VisualInstance3D:
		var vi: VisualInstance3D = node as VisualInstance3D
		total = vi.get_aabb()
		has_aabb = true
	for child in node.get_children():
		var child_aabb: AABB = _compute_bounds(child)
		if child_aabb.size.length_squared() > 0.0001:
			if not has_aabb:
				total = child_aabb
				has_aabb = true
			else:
				total = total.merge(child_aabb)
	return total


func _find_texture(keywords: Array[String]) -> String:
	for dir_path in [TEXTURES_DIR, MODELS_DIR + "Textures/"]:
		if not DirAccess.dir_exists_absolute(dir_path):
			continue
		var dir: DirAccess = DirAccess.open(dir_path)
		if dir == null:
			continue
		dir.list_dir_begin()
		var fname: String = dir.get_next()
		while fname != "":
			if not dir.current_is_dir() and (fname.ends_with(".png") or fname.ends_with(".jpg") or fname.ends_with(".webp")):
				var low: String = fname.to_lower()
				for kw in keywords:
					if low.contains(kw):
						dir.list_dir_end()
						return dir_path + fname
			fname = dir.get_next()
		dir.list_dir_end()
	return ""


func _add_box(parent: Node3D, size: Vector3, pos: Vector3, col: Color, is_ghost: bool, metallic: float = 0.05, roughness: float = 0.8) -> MeshInstance3D:
	var mi: MeshInstance3D = MeshInstance3D.new()
	var bm: BoxMesh = BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.position = pos
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = Color(col.r, col.g, col.b, 0.45 if is_ghost else 1.0)
	mat.metallic = metallic
	mat.roughness = roughness
	if is_ghost:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mi.material_override = mat
	parent.add_child(mi)
	return mi


func _add_emissive_box(parent: Node3D, size: Vector3, pos: Vector3, glow_col: Color, energy: float, is_ghost: bool) -> MeshInstance3D:
	var mi: MeshInstance3D = MeshInstance3D.new()
	var bm: BoxMesh = BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.position = pos
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = Color(glow_col.r, glow_col.g, glow_col.b, 0.45 if is_ghost else 1.0)
	if is_ghost:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	else:
		mat.emission_enabled = true
		mat.emission = glow_col
		mat.emission_energy_multiplier = energy
	mi.material_override = mat
	parent.add_child(mi)
	return mi


func _add_cyl(parent: Node3D, top_r: float, bot_r: float, height: float, pos: Vector3, col: Color, is_ghost: bool, metallic: float = 0.1, roughness: float = 0.75, rot_deg: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var mi: MeshInstance3D = MeshInstance3D.new()
	var cm: CylinderMesh = CylinderMesh.new()
	cm.top_radius = top_r
	cm.bottom_radius = bot_r
	cm.height = height
	cm.radial_segments = 12
	mi.mesh = cm
	mi.position = pos
	mi.rotation_degrees = rot_deg
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = Color(col.r, col.g, col.b, 0.45 if is_ghost else 1.0)
	mat.metallic = metallic
	mat.roughness = roughness
	if is_ghost:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mi.material_override = mat
	parent.add_child(mi)
	return mi
