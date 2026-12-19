extends Node3D
# 3D view of the city built from the Kenney kit: ground, roads, buildings, trucks, hover, build ghost.
# Reads snapshots from NetService, sends intents back. No game rules live here.

signal selection_changed(tile: Vector2i)
signal mode_changed(mode: String, building_id: String)
signal snapshot_applied()
signal layer_changed(underground: bool)

const GameDataScript = preload("res://src/sim/game_data.gd")
const CityMapScript = preload("res://src/sim/city_map.gd")
const KitScript = preload("res://src/client/kit.gd")
const UndergroundScript = preload("res://src/client/underground_view.gd")

const TILE: float = 2.0
const PLAYER_COLORS: Array[Color] = [
	Color(0.85, 0.25, 0.2), Color(0.25, 0.5, 0.9), Color(0.3, 0.75, 0.35), Color(0.9, 0.75, 0.2),
]
const DECOR_SEED: int = 1924
const WATER_Y: float = -0.35
const WATER_SHADER: Shader = preload("res://src/client/shaders/water.gdshader")

@export var camera_rig_path: NodePath = NodePath("../CameraRig")

var data: GameDataScript = null
var map: CityMapScript = null
var snapshot: Dictionary = {}
var local_player_id: int = -1
var mode: String = "select" # "select" | "build" | "demolish"
var build_type: String = ""
var selected_tile: Vector2i = Vector2i(-1, -1)
var hovered_tile: Vector2i = Vector2i(-1, -1)
var hover_block_reason: String = ""
var build_rot: int = -1 # -1 = auto: first rotation whose facade faces a street
var hover_rot: int = 0

var _buildings_by_tile: Dictionary = {} # Vector2i -> snapshot entry
var _buildings_by_id: Dictionary = {} # id -> snapshot entry
var _building_nodes: Dictionary = {} # id -> Node3D
var _truck_nodes: Dictionary = {} # id -> Node3D
var _truck_targets: Dictionary = {} # id -> Vector3
var _camera_rig: Node3D = null
var _hover_box: MeshInstance3D = null
var _select_box: MeshInstance3D = null
var _ghost: Node3D = null
var _ghost_type: String = ""
var _ghost_mat: StandardMaterial3D = null
var _focused: bool = false
var _ui_blocked: bool = false
var _net: Node = null
var _kit: KitScript = null
var _decor: Dictionary = {} # Vector2i -> Node3D (hidden while a building stands there)


func _ready() -> void:
	data = GameDataScript.new()
	map = CityMapScript.new()
	_kit = KitScript.new()
	if not data.load_all() or not map.setup(data.city) or not _kit.load_visuals():
		push_error("CityView: failed to load data/*.json")
		return
	_camera_rig = get_node_or_null(camera_rig_path) as Node3D
	if _camera_rig != null and _camera_rig.has_method("set_bounds"):
		var lo: Vector2 = Vector2(INF, INF)
		var hi: Vector2 = Vector2(-INF, -INF)
		for ty in range(map.height):
			for tx in range(map.width):
				if map.is_land(Vector2i(tx, ty)):
					lo = lo.min(Vector2(tx, ty))
					hi = hi.max(Vector2(tx, ty))
		var a: Vector3 = tile_to_world(lo)
		var b: Vector3 = tile_to_world(hi)
		_camera_rig.call("set_bounds", Vector2(a.x, a.z), Vector2(b.x, b.z)) # the camera stays over the island
	_kit.night_windows = bool((_kit.visuals.get("night", {}) as Dictionary).get("enabled", false))
	_build_ground()
	_spawn_traffic()
	_build_cursor_meshes()
	_under = UndergroundScript.new()
	_under.name = "Underground"
	add_child(_under)
	_under.setup(self)
	var moon: Light3D = get_node_or_null("../Moon") as Light3D
	if moon != null:
		moon.light_cull_mask = 1 # the moon lights the street, not the tunnels
	_net = get_node_or_null("/root/NetService")
	if _net != null:
		_net.connect("snapshot_received", apply_snapshot)
		_net.connect("match_restarted", _on_match_restarted)
		_net.connect("connection_status_changed", _on_connection_status)


# ---------------------------------------------------------------- coordinates

func tile_to_world(t: Vector2) -> Vector3:
	return Vector3((t.x - float(map.width) * 0.5 + 0.5) * TILE, 0.0, (t.y - float(map.height) * 0.5 + 0.5) * TILE)


func world_to_tile(p: Vector3) -> Vector2i:
	return Vector2i(floori(p.x / TILE + float(map.width) * 0.5), floori(p.z / TILE + float(map.height) * 0.5))


# ---------------------------------------------------------------- static geometry

func _box(size: Vector3, pos: Vector3, color: Color, parent: Node3D) -> MeshInstance3D:
	var mi: MeshInstance3D = MeshInstance3D.new()
	var mesh: BoxMesh = BoxMesh.new()
	mesh.size = size
	mi.mesh = mesh
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.9
	mi.material_override = mat
	mi.position = pos
	parent.add_child(mi)
	return mi


func _build_ground() -> void:
	var ground: Node3D = Node3D.new()
	ground.name = "Ground"
	add_child(ground)
	var v: Dictionary = _kit.visuals
	var lot_colors: Dictionary = v.get("lot_colors", {})
	var yard_c: Array = v.get("yard_color", [0.34, 0.5, 0.32])
	var lot_xforms: Dictionary = {} # colour key -> Array[Transform3D]
	var lot_mats: Dictionary = {} # colour key -> material
	# Lots are flat slabs coloured by district (courtyards green); streets are road kit pieces.
	for y in range(map.height):
		for x in range(map.width):
			var tile: Vector2i = Vector2i(x, y)
			if not map.is_land(tile) or map.is_road(tile):
				continue
			var dtype: String = map.district_types[map.district_at(tile)]
			var key: String = dtype if map.is_street_lot(tile) else "_yard"
			if not lot_xforms.has(key):
				var c_arr: Array = yard_c if key == "_yard" else lot_colors.get(dtype, [0.6, 0.6, 0.65])
				var mat: StandardMaterial3D = StandardMaterial3D.new()
				mat.albedo_color = Color(float(c_arr[0]), float(c_arr[1]), float(c_arr[2]))
				mat.roughness = 0.95
				lot_mats[key] = mat
				lot_xforms[key] = [] as Array[Transform3D]
			(lot_xforms[key] as Array[Transform3D]).append(Transform3D(Basis.IDENTITY, tile_to_world(Vector2(tile)) + Vector3(0, -0.04, 0)))
	for key in lot_xforms.keys():
		_add_boxes(ground, Vector3(TILE, 0.1, TILE), lot_xforms[key], lot_mats[key])
	_add_kit_roads(ground)
	_build_water(ground)
	_build_quays(ground)
	_build_bridges(ground)
	_build_piers(ground)
	_build_lamps(ground)
	_build_decor(ground)
	_build_borders(ground)
	_build_horizon(ground)
	for i in range(map.district_count()):
		var pos: Vector3 = tile_to_world(map.district_center(i))
		var label: Label3D = Label3D.new()
		label.text = map.district_names[i]
		label.font_size = 54
		label.outline_size = 24
		label.pixel_size = 0.01
		label.modulate = Color(1, 1, 1, 0.45)
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		label.no_depth_test = false
		label.position = Vector3(pos.x, 6.0, pos.z)
		ground.add_child(label)
		_district_labels.append(label)


static func _textured_material(path: String, uv_scale: float, tint: Color = Color.WHITE) -> StandardMaterial3D:
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	if path != "" and ResourceLoader.exists(path):
		mat.albedo_texture = load(path) as Texture2D
	mat.albedo_color = tint
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS
	mat.uv1_triplanar = true
	mat.uv1_world_triplanar = true
	mat.uv1_scale = Vector3.ONE * uv_scale
	mat.roughness = 0.95
	return mat


func _add_boxes(parent: Node3D, size: Vector3, xforms: Array[Transform3D], mat: Material, shadows: bool = false) -> MultiMeshInstance3D:
	if xforms.is_empty():
		return null
	var mesh: BoxMesh = BoxMesh.new()
	mesh.size = size
	mesh.material = mat
	var mm: MultiMesh = MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in range(xforms.size()):
		mm.set_instance_transform(i, xforms[i])
	var mmi: MultiMeshInstance3D = MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mmi)
	return mmi


# Road kit pieces: each road tile picks straight / bend / T / cross / end by its road neighbours.
# Neighbour bits: N=1 E=2 S=4 W=8. Base pieces: straight E+W, end E, bend W+S, t E+S+W, cross all.
const ROAD_BASE_MASKS: Dictionary = {"straight": 10, "end": 2, "bend": 12, "t": 14, "cross": 15, "single": 0}


# One +90 degree turn about Y (counter-clockwise from above): E->N, N->W, W->S, S->E.
static func _rotate_mask(m: int) -> int:
	var out: int = 0
	if m & 2:
		out |= 1
	if m & 1:
		out |= 8
	if m & 8:
		out |= 4
	if m & 4:
		out |= 2
	return out


func _add_kit_roads(parent: Node3D) -> void:
	var pieces: Dictionary = _kit.visuals.get("roads", {})
	var by_piece: Dictionary = {} # model -> Array[Transform3D]
	var s: float = _kit.kit_scale()
	for y in range(map.height):
		for x in range(map.width):
			var t: Vector2i = Vector2i(x, y)
			if not map.is_road(t):
				continue
			var mask: int = 0
			for i in range(4):
				if map.is_road(t + CityMapScript.DIRS[i]):
					mask |= [1, 2, 4, 8][i]
			var kind: String = "single"
			match [0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4][mask]:
				1:
					kind = "end"
				2:
					kind = "straight" if mask == 5 or mask == 10 else "bend"
				3:
					kind = "t"
				4:
					kind = "cross"
			var base: int = int(ROAD_BASE_MASKS[kind])
			var turns: int = 0
			while turns < 4 and base != mask and kind != "single" and kind != "cross":
				base = _rotate_mask(base)
				turns += 1
			var model: String = str(pieces.get(kind, "roads/road-square"))
			if not by_piece.has(model):
				by_piece[model] = [] as Array[Transform3D]
			var basis: Basis = Basis(Vector3.UP, float(turns) * PI * 0.5).scaled(Vector3.ONE * s)
			(by_piece[model] as Array[Transform3D]).append(Transform3D(basis, tile_to_world(Vector2(t)) + Vector3(0, 0.005, 0)))
	for model in by_piece.keys():
		_kit.add_multimesh(parent, str(model), by_piece[model])


# One huge sheet of night water under the whole world: the bay, the river, the horizon.
func _build_water(parent: Node3D) -> void:
	var cfg: Dictionary = _kit.visuals.get("water", {})
	var mat: ShaderMaterial = ShaderMaterial.new()
	mat.shader = WATER_SHADER
	var col: Array = cfg.get("color", [0.02, 0.04, 0.07])
	mat.set_shader_parameter("color", Color(float(col[0]), float(col[1]), float(col[2])))
	for i in range(2):
		var noise: FastNoiseLite = FastNoiseLite.new()
		noise.seed = DECOR_SEED + i
		noise.frequency = 0.02 + 0.015 * float(i)
		noise.fractal_octaves = 3
		var tex: NoiseTexture2D = NoiseTexture2D.new()
		tex.width = 256
		tex.height = 256
		tex.seamless = true
		tex.as_normal_map = true
		tex.bump_strength = 2.5
		tex.noise = noise
		mat.set_shader_parameter("normal_a" if i == 0 else "normal_b", tex)
	var plane: PlaneMesh = PlaneMesh.new()
	plane.size = Vector2.ONE * float(cfg.get("size", 1400.0))
	plane.material = mat
	var mi: MeshInstance3D = MeshInstance3D.new()
	mi.mesh = plane
	mi.position.y = WATER_Y
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


# Stone embankment wherever land meets water.
func _build_quays(parent: Node3D) -> void:
	var cfg: Dictionary = _kit.visuals.get("quay", {})
	var th: float = float(cfg.get("thickness", 0.3))
	var h: float = float(cfg.get("height", 1.4))
	var tint: Array = cfg.get("tint", [0.55, 0.55, 0.6])
	var mat: StandardMaterial3D = _textured_material(str(cfg.get("texture", "")), float(cfg.get("uv_scale", 0.5)), Color(float(tint[0]), float(tint[1]), float(tint[2])))
	var along_x: Array[Transform3D] = []
	var along_z: Array[Transform3D] = []
	var cap_x: Array[Transform3D] = []
	var cap_z: Array[Transform3D] = []
	for y in range(map.height):
		for x in range(map.width):
			var t: Vector2i = Vector2i(x, y)
			if not map.is_land(t):
				continue
			for d in CityMapScript.DIRS:
				if not map.is_water(t + d) and map.in_bounds(t + d):
					continue
				var c: Vector3 = tile_to_world(Vector2(t)) + Vector3(float(d.x), 0.0, float(d.y)) * (TILE * 0.5 - th * 0.5)
				var xf: Transform3D = Transform3D(Basis.IDENTITY, c + Vector3(0, 0.08 - h * 0.5, 0))
				var cap: Transform3D = Transform3D(Basis.IDENTITY, c + Vector3(0, 0.1, 0))
				if d.x == 0:
					along_x.append(xf)
					cap_x.append(cap)
				else:
					along_z.append(xf)
					cap_z.append(cap)
	_add_boxes(parent, Vector3(TILE + th, h, th), along_x, mat)
	_add_boxes(parent, Vector3(th, h, TILE + th), along_z, mat)
	var cap_mat: StandardMaterial3D = _textured_material(str(cfg.get("cap_texture", "")), 1.0, Color(0.7, 0.7, 0.72))
	_add_boxes(parent, Vector3(TILE + th, 0.08, th + 0.06), cap_x, cap_mat)
	_add_boxes(parent, Vector3(th + 0.06, 0.08, TILE + th), cap_z, cap_mat)


# Stone bridges: deck, parapets and piers under every bridge tile.
func _build_bridges(parent: Node3D) -> void:
	var cfg: Dictionary = _kit.visuals.get("quay", {})
	var mat: StandardMaterial3D = _textured_material(str(cfg.get("texture", "")), float(cfg.get("uv_scale", 0.5)), Color(0.6, 0.6, 0.64))
	var deck_x: Array[Transform3D] = []
	var rail_along_z: Array[Transform3D] = []
	var rail_along_x: Array[Transform3D] = []
	var piers: Array[Transform3D] = []
	var light_cfg: Dictionary = _kit.visuals.get("street_light", {})
	for b in map.bridges:
		var c: Vector3 = tile_to_world(Vector2(b))
		deck_x.append(Transform3D(Basis.IDENTITY, c + Vector3(0, -0.16, 0)))
		var runs_z: bool = map.is_road(b + Vector2i(0, 1)) and map.is_road(b + Vector2i(0, -1))
		for s in [-1.0, 1.0]:
			var side: float = float(s) * (TILE * 0.5 - 0.07)
			if runs_z:
				rail_along_z.append(Transform3D(Basis.IDENTITY, c + Vector3(side, 0.2, 0)))
				piers.append(Transform3D(Basis.IDENTITY, c + Vector3(side * 0.6, -0.9, 0)))
			else:
				rail_along_x.append(Transform3D(Basis.IDENTITY, c + Vector3(0, 0.2, side)))
				piers.append(Transform3D(Basis.IDENTITY, c + Vector3(0, -0.9, side * 0.6)))
		if (b.x + b.y) % 2 == 0 and not light_cfg.is_empty():
			var lamp: Node3D = _kit.vehicle(light_cfg)
			lamp.position = c + (Vector3(TILE * 0.5 - 0.15, 0.1, 0) if runs_z else Vector3(0, 0.1, TILE * 0.5 - 0.15))
			parent.add_child(lamp)
			_add_lamp_light(lamp)
	_add_boxes(parent, Vector3(TILE, 0.32, TILE), deck_x, mat)
	_add_boxes(parent, Vector3(0.14, 0.4, TILE), rail_along_z, mat)
	_add_boxes(parent, Vector3(TILE, 0.4, 0.14), rail_along_x, mat)
	_add_boxes(parent, Vector3(0.5, 1.5, 0.5), piers, mat)


# Wooden piers off the port districts, some with a moored boat.
func _build_piers(parent: Node3D) -> void:
	var cfg: Dictionary = _kit.visuals.get("piers", {})
	if cfg.is_empty():
		return
	var wood: StandardMaterial3D = _textured_material(str(cfg.get("texture", "")), 1.0, Color(0.55, 0.45, 0.36))
	var hull_mat: StandardMaterial3D = StandardMaterial3D.new()
	hull_mat.albedo_color = Color(0.12, 0.1, 0.09)
	var cabin_mat: StandardMaterial3D = StandardMaterial3D.new()
	cabin_mat.albedo_color = Color(0.5, 0.48, 0.42)
	var length: float = float(cfg.get("length", 3.0))
	var every: int = maxi(1, int(cfg.get("every", 3)))
	var deck_x: Array[Transform3D] = []
	var deck_z: Array[Transform3D] = []
	var posts: Array[Transform3D] = []
	var hulls: Array[Transform3D] = []
	var cabins: Array[Transform3D] = []
	var districts: Array = cfg.get("districts", ["port"])
	for y in range(map.height):
		for x in range(map.width):
			var t: Vector2i = Vector2i(x, y)
			if not map.is_land(t) or not districts.has(map.district_types[map.district_at(t)]) or (x * 7 + y * 13) % every != 0:
				continue
			for d in CityMapScript.DIRS:
				# A pier needs open water in front, not just a corner of it.
				if not (map.is_water(t + d) and map.is_water(t + d * 2) and map.terrain_at(t + d) == CityMapScript.SEA):
					continue
				var dir3: Vector3 = Vector3(float(d.x), 0.0, float(d.y))
				var start: Vector3 = tile_to_world(Vector2(t)) + dir3 * TILE * 0.5
				var mid: Vector3 = start + dir3 * length * 0.5 + Vector3(0, 0.02, 0)
				if d.x == 0:
					deck_z.append(Transform3D(Basis.IDENTITY, mid))
				else:
					deck_x.append(Transform3D(Basis.IDENTITY, mid))
				var side3: Vector3 = Vector3(float(d.y), 0.0, float(d.x))
				for k in range(3):
					var along: Vector3 = start + dir3 * (0.5 + float(k) * (length - 0.6) * 0.5)
					posts.append(Transform3D(Basis.IDENTITY, along + side3 * 0.38 + Vector3(0, -0.5, 0)))
					posts.append(Transform3D(Basis.IDENTITY, along - side3 * 0.38 + Vector3(0, -0.5, 0)))
				if (x + y) % 2 == 0:
					var boat: Vector3 = start + dir3 * length * 0.55 + side3 * 1.0
					var basis: Basis = Basis(Vector3.UP, atan2(dir3.x, dir3.z))
					hulls.append(Transform3D(basis, boat + Vector3(0, WATER_Y + 0.12, 0)))
					cabins.append(Transform3D(basis, boat + Vector3(0, WATER_Y + 0.5, 0) - dir3 * 0.3))
				break
	_add_boxes(parent, Vector3(0.9, 0.1, length), deck_z, wood, true)
	_add_boxes(parent, Vector3(length, 0.1, 0.9), deck_x, wood, true)
	_add_boxes(parent, Vector3(0.1, 1.1, 0.1), posts, wood)
	_add_boxes(parent, Vector3(0.7, 0.4, 2.0), hulls, hull_mat, true)
	_add_boxes(parent, Vector3(0.5, 0.4, 0.7), cabins, cabin_mat, true)


func _add_lamp_light(lamp: Node3D) -> void:
	var night: Dictionary = _kit.visuals.get("night", {})
	if not bool(night.get("enabled", false)):
		return
	var lc: Array = night.get("lamp_color", [1.0, 0.75, 0.45])
	var omni: OmniLight3D = OmniLight3D.new()
	omni.light_color = Color(float(lc[0]), float(lc[1]), float(lc[2]))
	omni.light_energy = float(night.get("lamp_energy", 2.0))
	omni.omni_range = float(night.get("lamp_range", 6.0))
	omni.omni_attenuation = 2.0
	omni.light_volumetric_fog_energy = 1.5
	omni.position = Vector3(0, float((_kit.visuals.get("street_light", {}) as Dictionary).get("light_height", 1.5)), 0)
	lamp.add_child(_night_light(omni))


# Street lamps on the corner of every junction; every other one is a real light at night.
func _build_lamps(parent: Node3D) -> void:
	var light: Dictionary = _kit.visuals.get("street_light", {})
	if light.is_empty():
		return
	var n: int = 0
	for y in range(map.height):
		for x in range(map.width):
			var t: Vector2i = Vector2i(x, y)
			if not map.is_road(t) or map.is_bridge(t) or _road_neighbors(t).size() < 3:
				continue
			for corner in [Vector2i(1, 1), Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1)]:
				if map.is_lot(t + (corner as Vector2i)):
					var lamp: Node3D = _kit.vehicle(light)
					lamp.position = tile_to_world(Vector2(t)) + Vector3(float(corner.x), 0.0, float(corner.y)) * 1.12
					parent.add_child(lamp)
					if n % maxi(1, int(light.get("light_every", 2))) == 0:
						_add_lamp_light(lamp)
					n += 1
					break


# Background city on empty lots: houses face their street, yards get trees. Deterministic per seed.
var _decor_parent: Node3D = null
var _house_tiles: Array = [] # district -> Array[Vector2i] of street lots with a city house slot
var _house_tier: PackedInt32Array = [] # district -> tier its houses are built for
var _field_slots: Dictionary = {} # Vector2i -> Array of [MultiMesh, index, Transform3D]
var _field_hidden: Dictionary = {} # Vector2i -> true while a building covers the field


func _build_decor(parent: Node3D) -> void:
	_decor_parent = parent
	var v: Dictionary = _kit.visuals
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = DECOR_SEED
	var decor_cfg: Dictionary = v.get("decor_by_district", {})
	var yard_cfg: Dictionary = v.get("yard_decor", {})
	var decor_scale: float = float(v.get("decor_scale", 1.0))
	var houses_cfg: Dictionary = v.get("city_houses", {})
	var field_cfg: Dictionary = v.get("farm_fields", {})
	var field_xforms: Dictionary = {} # "soil" or "rows|colour" -> Array[Transform3D]
	var field_owner: Dictionary = {} # same key -> Array[Vector2i] (tile of each instance)
	_house_tiles.clear()
	_house_tier.resize(map.district_count())
	for i in range(map.district_count()):
		_house_tiles.append([] as Array[Vector2i])
		_house_tier[i] = int(data.district_type(map.district_types[i]).get("start_tier", 1)) - 1
	for y in range(map.height):
		for x in range(map.width):
			var tile: Vector2i = Vector2i(x, y)
			var roll: float = rng.randf()
			var pick: int = rng.randi()
			var angle: float = rng.randf() * TAU
			if not map.is_lot(tile):
				continue
			var di: int = map.district_at(tile)
			var dtype: String = map.district_types[di]
			var cfg: Dictionary = decor_cfg.get(dtype, {})
			if dtype == "farmland" and not field_cfg.is_empty():
				# The countryside: crop fields, now and then a lone barn.
				if roll < float(field_cfg.get("barn_chance", 0.0)):
					var barns: Array = field_cfg.get("barns", [])
					if not barns.is_empty():
						var barn: Node3D = _kit.instance(str(barns[pick % barns.size()]))
						barn.position = tile_to_world(Vector2(tile))
						barn.rotation.y = float(pick % 4) * PI * 0.5
						barn.scale = Vector3.ONE * _kit.kit_scale()
						parent.add_child(barn)
						_decor[tile] = barn
						continue
				if roll < float(field_cfg.get("chance", 0.0)):
					_add_field(tile, field_cfg, pick, field_xforms, field_owner)
					continue
			if map.is_street_lot(tile):
				if not (houses_cfg.get(dtype, {}) as Dictionary).is_empty():
					(_house_tiles[di] as Array[Vector2i]).append(tile)
					_build_house(tile, _house_tier[di])
					continue
			elif dtype != "farmland":
				cfg = yard_cfg # courtyards: trees and benches whatever the district
			var models: Array = cfg.get("models", [])
			if models.is_empty() or roll >= float(cfg.get("chance", 0.0)):
				continue
			var node: Node3D = _kit.instance(str(models[pick % models.size()]))
			node.position = tile_to_world(Vector2(tile))
			node.rotation.y = angle
			node.scale = Vector3.ONE * decor_scale
			parent.add_child(node)
			_decor[tile] = node
	_finish_fields(parent, field_cfg, field_xforms, field_owner)


# One field = a soil slab plus 3-5 crop rows, random colour, rows along x or z.
func _add_field(tile: Vector2i, cfg: Dictionary, pick: int, xforms: Dictionary, owners: Dictionary) -> void:
	var center: Vector3 = tile_to_world(Vector2(tile))
	var crops: Array = cfg.get("crops", [])
	var rows_rng: Array = cfg.get("rows", [3, 5])
	var rows: int = int(rows_rng[0]) + (pick >> 3) % maxi(1, int(rows_rng[1]) - int(rows_rng[0]) + 1)
	var colour: int = (pick >> 6) % maxi(1, crops.size())
	var turn: bool = (pick & 1) == 1
	_field_push(xforms, owners, "soil", tile, Transform3D(Basis.IDENTITY, center + Vector3(0, 0.02, 0)))
	var key: String = "%d|%d" % [rows, colour]
	var step: float = TILE * 0.86 / float(rows)
	var basis: Basis = Basis(Vector3.UP, PI * 0.5) if turn else Basis.IDENTITY
	for r in range(rows):
		var off: float = -TILE * 0.43 + step * (float(r) + 0.5)
		var local: Vector3 = Vector3(off, 0.04 + float(cfg.get("height", 0.14)) * 0.5, 0)
		_field_push(xforms, owners, key, tile, Transform3D(basis, center + basis * local))


func _field_push(xforms: Dictionary, owners: Dictionary, key: String, tile: Vector2i, xf: Transform3D) -> void:
	if not xforms.has(key):
		xforms[key] = [] as Array[Transform3D]
		owners[key] = [] as Array[Vector2i]
	(xforms[key] as Array[Transform3D]).append(xf)
	(owners[key] as Array[Vector2i]).append(tile)


func _finish_fields(parent: Node3D, cfg: Dictionary, xforms: Dictionary, owners: Dictionary) -> void:
	var crops: Array = cfg.get("crops", [])
	var soil_c: Array = cfg.get("soil", [0.4, 0.3, 0.2])
	var h: float = float(cfg.get("height", 0.14))
	for key_var in xforms.keys():
		var key: String = str(key_var)
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.roughness = 0.95
		var size: Vector3
		if key == "soil":
			mat.albedo_color = Color(float(soil_c[0]), float(soil_c[1]), float(soil_c[2]))
			size = Vector3(TILE * 0.92, 0.04, TILE * 0.92)
		else:
			var parts: PackedStringArray = key.split("|")
			var c: Array = crops[int(parts[1])]
			mat.albedo_color = Color(float(c[0]), float(c[1]), float(c[2]))
			size = Vector3(TILE * 0.86 / float(int(parts[0])) * 0.55, h, TILE * 0.84)
		var mmi: MultiMeshInstance3D = _add_boxes(parent, size, xforms[key], mat)
		var list: Array[Transform3D] = xforms[key]
		var tiles: Array[Vector2i] = owners[key]
		for i in range(tiles.size()):
			if not _field_slots.has(tiles[i]):
				_field_slots[tiles[i]] = []
			(_field_slots[tiles[i]] as Array).append([mmi.multimesh, i, list[i]])


# A city house for a street lot, picked for the district's tier: shacks grow into skyscrapers.
func _build_house(tile: Vector2i, tier: int) -> void:
	var di: int = map.district_at(tile)
	var cfg: Dictionary = ((_kit.visuals.get("city_houses", {}) as Dictionary).get(map.district_types[di], {}) as Dictionary).duplicate()
	var tiers: Dictionary = cfg.get("tiers", {})
	for t in range(tier, -1, -1):
		if tiers.has(str(t)):
			cfg.merge(tiers[str(t)], true)
			break
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = hash(Vector3i(tile.x, tile.y, tier + DECOR_SEED))
	if rng.randf() >= float(cfg.get("chance", 0.0)):
		return
	var house: Node3D = _kit.build_spec(KitScript.random_house_spec(cfg, rng))
	house.position = tile_to_world(Vector2(tile))
	house.rotation.y = _street_facing(tile)
	_decor_parent.add_child(house)
	_decor[tile] = house


# The district's people moved up (or down) a tier: rebuild its houses to match.
func _rebuild_houses(di: int, tier: int) -> void:
	_house_tier[di] = tier
	for tile_var in _house_tiles[di]:
		var tile: Vector2i = tile_var
		if _decor.has(tile):
			(_decor[tile] as Node3D).queue_free()
			_decor.erase(tile)
		_build_house(tile, tier)


func _update_decor_visibility() -> void:
	for tile_var in _decor.keys():
		(_decor[tile_var] as Node3D).visible = not _buildings_by_tile.has(tile_var)
	for tile_var2 in _field_slots.keys():
		var covered: bool = _buildings_by_tile.has(tile_var2)
		if covered == _field_hidden.has(tile_var2):
			continue
		if covered:
			_field_hidden[tile_var2] = true
		else:
			_field_hidden.erase(tile_var2)
		for slot_var in _field_slots[tile_var2]:
			var slot: Array = slot_var
			var xf: Transform3D = slot[2]
			(slot[0] as MultiMesh).set_instance_transform(int(slot[1]), Transform3D(Basis().scaled(Vector3.ONE * 0.0001), xf.origin) if covered else xf)


func _street_facing(tile: Vector2i) -> float:
	for d in CityMapScript.DIRS:
		if map.is_road(tile + d):
			return KitScript.facing_rotation(d)
	return 0.0


# The world does not end: a city across the bay, a lighthouse and steamers on the horizon.
var _lighthouse_beam: Node3D = null
var _ships: Array[Dictionary] = [] # {node, angle, radius, speed}


func _build_horizon(parent: Node3D) -> void:
	var cfg: Dictionary = _kit.visuals.get("horizon", {})
	if cfg.is_empty():
		return
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = DECOR_SEED + 3
	var shore_mat: StandardMaterial3D = StandardMaterial3D.new()
	shore_mat.albedo_color = Color(0.3, 0.32, 0.36)
	var radius: float = float(cfg.get("radius", 120.0))
	var sky_models: Array = cfg.get("models", [])
	var blocks: Dictionary = {} # low-detail model -> Array[Transform3D]
	var shore: Array[Transform3D] = []
	for arc_var in cfg.get("arcs", []):
		var arc: Array = arc_var
		var a0: float = deg_to_rad(float(arc[0]))
		var a1: float = deg_to_rad(float(arc[1]))
		var count: int = int(arc[2]) if arc.size() > 2 else 40
		for i in range(count):
			var t: float = float(i) / float(maxi(1, count - 1))
			var ang: float = lerpf(a0, a1, t) + rng.randf_range(-0.01, 0.01)
			var r: float = radius + rng.randf_range(0.0, 14.0)
			var peak: float = sin(t * PI) # taller in the middle of each arc
			var h: float = rng.randf_range(3.0, 7.0) + peak * rng.randf_range(4.0, 20.0)
			var w: float = rng.randf_range(3.0, 7.0)
			if not sky_models.is_empty():
				# Kit low-detail towers, stretched to the block size; their windows light up at night too.
				var model: String = str(sky_models[rng.randi() % sky_models.size()])
				var box: AABB = _kit.bounds(model)
				var sc: Vector3 = Vector3(w / maxf(0.01, box.size.x), h / maxf(0.01, box.size.y), rng.randf_range(3.0, 6.0) / maxf(0.01, box.size.z))
				var basis: Basis = Basis(Vector3.UP, -ang + PI * 0.5).scaled(sc)
				var pos: Vector3 = Vector3(cos(ang) * r, WATER_Y - 0.2, sin(ang) * r)
				if not blocks.has(model):
					blocks[model] = [] as Array[Transform3D]
				(blocks[model] as Array[Transform3D]).append(Transform3D(basis, pos - basis * Vector3(box.get_center().x, box.position.y, box.get_center().z)))
			if i % 3 == 0:
				var sb: Basis = Basis(Vector3.UP, -ang).scaled(Vector3(14.0, 1.0, 22.0))
				shore.append(Transform3D(sb, Vector3(cos(ang) * (r + 4.0), WATER_Y + 0.1, sin(ang) * (r + 4.0))))
	for model in blocks.keys():
		_kit.add_multimesh(parent, str(model), blocks[model])
	_add_boxes(parent, Vector3.ONE, shore, shore_mat)

	var lh: Array = cfg.get("lighthouse", [])
	if lh.size() == 2:
		var root: Node3D = Node3D.new()
		root.position = Vector3(float(lh[0]), WATER_Y, float(lh[1]))
		parent.add_child(root)
		var rock: MeshInstance3D = _box(Vector3(4.0, 1.2, 3.5), Vector3(0, 0.3, 0), Color(0.12, 0.12, 0.13), root)
		rock.rotation.y = 0.4
		var tower: MeshInstance3D = MeshInstance3D.new()
		var cyl: CylinderMesh = CylinderMesh.new()
		cyl.top_radius = 0.45
		cyl.bottom_radius = 0.8
		cyl.height = 6.0
		tower.mesh = cyl
		var tm: StandardMaterial3D = StandardMaterial3D.new()
		tm.albedo_color = Color(0.75, 0.72, 0.68)
		tower.material_override = tm
		tower.position.y = 3.8
		root.add_child(tower)
		var lamp: MeshInstance3D = _box(Vector3(0.7, 0.6, 0.7), Vector3(0, 7.1, 0), Color(1.0, 0.85, 0.5), root)
		var lm: StandardMaterial3D = lamp.material_override
		lm.emission_enabled = true
		lm.emission = Color(1.0, 0.8, 0.45)
		lm.emission_energy_multiplier = 6.0
		_night_glow(lamp)
		_lighthouse_beam = Node3D.new()
		_lighthouse_beam.position.y = 7.1
		root.add_child(_lighthouse_beam)
		var spot: SpotLight3D = SpotLight3D.new()
		spot.light_color = Color(1.0, 0.85, 0.6)
		spot.light_energy = 12.0
		spot.spot_range = 70.0
		spot.spot_angle = 7.0
		spot.light_volumetric_fog_energy = 4.0
		spot.rotation.x = deg_to_rad(-4.0)
		_lighthouse_beam.add_child(_night_light(spot))
		var glow: OmniLight3D = OmniLight3D.new()
		glow.light_color = Color(1.0, 0.8, 0.5)
		glow.light_energy = 2.0
		glow.omni_range = 6.0
		glow.position.y = 7.1
		root.add_child(_night_light(glow))

	var hull_mat: StandardMaterial3D = StandardMaterial3D.new()
	hull_mat.albedo_color = Color(0.06, 0.06, 0.07)
	for i in range(int(cfg.get("ships", 0))):
		var ship: Node3D = Node3D.new()
		parent.add_child(ship)
		var hull: MeshInstance3D = MeshInstance3D.new()
		var hb: BoxMesh = BoxMesh.new()
		hb.size = Vector3(2.2, 1.2, 9.0)
		hull.mesh = hb
		hull.material_override = hull_mat
		hull.position.y = 0.3
		ship.add_child(hull)
		_box(Vector3(1.8, 1.0, 3.5), Vector3(0, 1.4, -0.8), Color(0.5, 0.48, 0.44), ship)
		_box(Vector3(0.6, 2.0, 0.6), Vector3(0, 2.6, 0.6), Color(0.35, 0.12, 0.08), ship)
		var lights: MeshInstance3D = _box(Vector3(1.85, 0.12, 3.2), Vector3(0, 1.5, -0.8), Color(1.0, 0.8, 0.45), ship)
		var lmat: StandardMaterial3D = lights.material_override
		lmat.emission_enabled = true
		lmat.emission = Color(1.0, 0.75, 0.4)
		lmat.emission_energy_multiplier = 4.0
		_night_glow(lights)
		var mast: OmniLight3D = OmniLight3D.new()
		mast.light_color = Color(1.0, 0.8, 0.55)
		mast.omni_range = 5.0
		mast.light_energy = 1.5
		mast.position.y = 3.0
		ship.add_child(_night_light(mast))
		_ships.append({"node": ship, "angle": rng.randf() * TAU, "radius": rng.randf_range(70.0, 82.0), "speed": rng.randf_range(0.004, 0.009) * (1.0 if i % 2 == 0 else -1.0)})
	_update_horizon(0.0)


func _update_horizon(delta: float) -> void:
	if _lighthouse_beam != null:
		_lighthouse_beam.rotation.y += delta * 0.8
	for s in _ships:
		s["angle"] = float(s["angle"]) + delta * float(s["speed"])
		var a: float = float(s["angle"])
		var node: Node3D = s["node"]
		node.position = Vector3(cos(a) * float(s["radius"]), WATER_Y, sin(a) * float(s["radius"]))
		node.rotation.y = -a + (0.0 if float(s["speed"]) > 0.0 else PI)


func _build_cursor_meshes() -> void:
	_hover_box = _box(Vector3(TILE * 0.96, 0.06, TILE * 0.96), Vector3.ZERO, Color(1, 1, 1, 0.25), self)
	(_hover_box.material_override as StandardMaterial3D).transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_hover_box.visible = false
	_hover_box.layers = 3
	_select_box = _box(Vector3(TILE * 1.02, 0.08, TILE * 1.02), Vector3.ZERO, Color(1.0, 0.85, 0.3, 0.6), self)
	(_select_box.material_override as StandardMaterial3D).transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_select_box.visible = false
	_select_box.layers = 3
	_ghost_mat = StandardMaterial3D.new()
	_ghost_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ghost_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ghost_mat.albedo_color = Color(0.3, 0.9, 0.4, 0.45)


func _ensure_ghost(type_id: String) -> void:
	if _ghost != null and _ghost_type == type_id:
		return
	if _ghost != null:
		_ghost.queue_free()
	_ghost = _kit.build_building(type_id)
	_ghost_type = type_id
	_apply_material(_ghost, _ghost_mat)
	add_child(_ghost)


static func _apply_material(n: Node, mat: Material) -> void:
	if n is GeometryInstance3D:
		(n as GeometryInstance3D).material_override = mat
		(n as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for c in n.get_children():
		_apply_material(c, mat)


static func rot_angle(rot: int) -> float:
	return KitScript.facing_rotation(CityMapScript.DIRS[clampi(rot, 0, 3)])


func building_rect(e: Dictionary) -> Rect2i:
	return Rect2i(int(e["x"]), int(e["y"]), int(e.get("w", 1)), int(e.get("h", 1)))


# World position of a footprint's centre.
func rect_center(r: Rect2i) -> Vector3:
	return tile_to_world(Vector2(r.position) + (Vector2(r.size) - Vector2.ONE) * 0.5)


# ---------------------------------------------------------------- snapshot

func apply_snapshot(snap: Dictionary) -> void:
	if str(snap.get("mode", "city")) == "regions": # region_view.gd draws that world; keep the clock for atmosphere
		snapshot = snap
		visible = false
		return
	visible = true
	snapshot = snap
	if _net != null:
		local_player_id = int(_net.get("local_player_id"))
	_buildings_by_tile.clear()
	_buildings_by_id.clear()
	var seen: Dictionary = {}
	var basements: Array[Dictionary] = []
	for e_var in snap.get("buildings", []):
		var e: Dictionary = e_var
		var id: int = int(e["id"])
		_buildings_by_id[id] = e
		if str(e.get("layer", "")) == "basement":
			basements.append(e) # only the owner ever receives these; they live under a host
			continue
		seen[id] = true
		var r: Rect2i = building_rect(e)
		for ty in range(r.position.y, r.end.y):
			for tx in range(r.position.x, r.end.x):
				_buildings_by_tile[Vector2i(tx, ty)] = e
		if not _building_nodes.has(id):
			_building_nodes[id] = _create_building_node(e)
		_update_status_icon(_building_nodes[id], e)
		_check_sales(e)
	for id_var in _building_nodes.keys():
		if not seen.has(id_var):
			(_building_nodes[id_var] as Node3D).queue_free()
			_building_nodes.erase(id_var)
	_refresh_basements(basements)
	_update_decor_visibility()
	var districts: Array = snap.get("districts", [])
	for di in range(mini(districts.size(), _house_tier.size())):
		var tier: int = int((districts[di] as Dictionary).get("tier", _house_tier[di]))
		if tier != _house_tier[di]:
			_rebuild_houses(di, tier)

	var seen_trucks: Dictionary = {}
	for t_var in snap.get("trucks", []):
		var t: Dictionary = t_var
		var id: int = int(t["id"])
		seen_trucks[id] = true
		var target: Vector3 = tile_to_world(Vector2(float(t["x"]), float(t["y"])))
		if not _truck_nodes.has(id):
			var node: Node3D = _create_truck_node(int(t["owner"]))
			node.position = target
			_truck_nodes[id] = node
		_truck_targets[id] = target
		_update_truck_label(_truck_nodes[id], t)
	for id_var in _truck_nodes.keys():
		if not seen_trucks.has(id_var):
			(_truck_nodes[id_var] as Node3D).queue_free()
			_truck_nodes.erase(id_var)
			_truck_targets.erase(id_var)

	if not _focused and local_player_id >= 0:
		var me: Dictionary = my_player()
		var hq: Dictionary = _buildings_by_id.get(int(me.get("hq_id", -1)), {})
		if not hq.is_empty() and _camera_rig != null:
			_camera_rig.call("focus_on", rect_center(building_rect(hq)))
			_focused = true
	if mode == "build":
		_refresh_highlight()
	_refresh_links()
	_refresh_district_labels()
	_refresh_underworld()
	_refresh_police()
	snapshot_applied.emit()


func building_by_id(id: int) -> Dictionary:
	return _buildings_by_id.get(id, {})


func _on_connection_status(_text: String, connected: bool, _hosting: bool, _player_id: int) -> void:
	if not connected:
		visible = true # back to the menu: the city stands behind it again
	if not connected and local_player_id >= 0:
		local_player_id = -1
		_on_match_restarted()


func _on_match_restarted() -> void:
	for n in _building_nodes.values():
		(n as Node3D).queue_free()
	for n in _truck_nodes.values():
		(n as Node3D).queue_free()
	for n in _basement_nodes.values():
		(n as Node3D).queue_free()
	for n in _police_nodes.values():
		(n as Node3D).queue_free()
	for popup in _popups:
		(popup["label"] as Label3D).queue_free()
	_popups.clear()
	_sold_seen.clear()
	snapshot = {}
	_buildings_by_id.clear()
	_buildings_by_tile.clear()
	_under_by_tile.clear()
	_under.apply({}, {}, [], [])
	_update_decor_visibility()
	_basement_nodes.clear()
	_police_nodes.clear()
	_building_nodes.clear()
	_truck_nodes.clear()
	_truck_targets.clear()
	_focused = false
	_links_key = ""
	_clear_hover()
	set_underworld(false)
	if underground:
		set_underground(false)
	else:
		set_mode("select", "")
		select_tile(Vector2i(-1, -1))


func _create_building_node(e: Dictionary) -> Node3D:
	var type_id: String = str(e["type"])
	var rect: Rect2i = building_rect(e)
	var root: Node3D = Node3D.new()
	root.position = rect_center(rect)
	add_child(root)
	var art: Node3D = _kit.build_building(type_id)
	art.rotation.y = rot_angle(int(e.get("rot", 0)))
	root.add_child(art)
	# Owner: a coloured kerb frame around the whole footprint.
	var owner_color: Color = PLAYER_COLORS[int(e["owner"]) % PLAYER_COLORS.size()]
	var wx: float = TILE * float(rect.size.x) - 0.08
	var wz: float = TILE * float(rect.size.y) - 0.08
	var t: float = 0.09
	_box(Vector3(wx, 0.06, t), Vector3(0, 0.04, -(wz - t) * 0.5), owner_color, root)
	_box(Vector3(wx, 0.06, t), Vector3(0, 0.04, (wz - t) * 0.5), owner_color, root)
	_box(Vector3(t, 0.06, wz), Vector3(-(wx - t) * 0.5, 0.04, 0), owner_color, root)
	_box(Vector3(t, 0.06, wz), Vector3((wx - t) * 0.5, 0.04, 0), owner_color, root)
	var roof_y: float = float(art.get_meta("height", 1.0))
	# Owner flag on the roof (or in the field), readable from far away.
	var flag_x: float = 0.45
	_box(Vector3(0.05, 1.1, 0.05), Vector3(flag_x, roof_y + 0.55, 0.45), Color(0.85, 0.85, 0.8), root)
	_box(Vector3(0.5, 0.32, 0.03), Vector3(flag_x + 0.27, roof_y + 0.92, 0.45), owner_color, root)
	var h: float = roof_y + 1.5
	var icon: Label3D = _world_label(48, Vector3(0, h, 0))
	icon.name = "StatusIcon"
	icon.visible = false
	root.add_child(icon)
	root.set_meta("label_h", h)
	return root


func _world_label(size: int, pos: Vector3) -> Label3D:
	var l: Label3D = Label3D.new()
	l.font_size = size
	l.outline_size = maxi(8, size / 5)
	l.outline_modulate = Color(0, 0, 0, 0.85)
	l.pixel_size = 0.01
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.render_priority = 10
	l.position = pos
	return l


# Short words over the building say what is wrong, right where the player looks.
func _update_status_icon(node: Node3D, e: Dictionary) -> void:
	var icon: Label3D = node.get_node_or_null("StatusIcon") as Label3D
	if icon == null:
		return
	var status: String = str(e.get("status", "ok"))
	icon.visible = e.has("status") and status != "ok"
	icon.text = _status_word(status, e)
	match status:
		"paused":
			icon.modulate = Color(0.75, 0.75, 0.75)
		"output_full":
			icon.modulate = Color(1.0, 0.7, 0.3)
		"no_customers", "not_needed":
			icon.modulate = Color(1.0, 0.85, 0.35)
		_:
			icon.modulate = Color(1.0, 0.45, 0.35)


func _refresh_district_labels() -> void:
	for i in range(_district_labels.size()):
		var d: Dictionary = district_info(i)
		var tier: int = int(d.get("tier", 0))
		var tier_name: String = str(data.tier(tier).get("name", ""))
		var lines: PackedStringArray = []
		var infl: int = roundi(float(d.get("my_influence", 0.0)))
		lines.append(map.district_names[i] + (" · " + tier_name if tier_name != "" else "") + ("  ★" if bool(d.get("mine", false)) else ""))
		if underworld:
			var heat: int = roundi(float(d.get("my_heat", 0.0)))
			var stage: int = int((d.get("my_case", {}) as Dictionary).get("stage", 0))
			var stages: Array[String] = ["", "слухи", "ПРОВЕРКА", "ОРДЕР", "слежка"]
			lines.append("жар %d%s" % [heat, (" · " + stages[stage]) if stage > 0 else ""])
			_district_labels[i].modulate = Color(1.0, 0.45 + 0.5 * (1.0 - clampf(float(heat) / 80.0, 0.0, 1.0)), 0.4, 0.85) if heat > 0 else Color(1, 1, 1, 0.4)
			_district_labels[i].text = "\n".join(lines)
			continue
		var sat: Dictionary = d.get("satisfaction", {})
		var parts_txt: PackedStringArray = []
		if float(d.get("pop", 0.0)) > 0.0:
			for g in d.get("basic", []):
				parts_txt.append("%s %d%%" % [good_name(str(g)).to_lower(), roundi(float(sat.get(g, 0.0)) * 100.0)])
		if not parts_txt.is_empty():
			lines.append(" · ".join(parts_txt))
		if infl > 0 and not bool(d.get("mine", false)):
			lines.append("влияние %d%%" % infl)
		_district_labels[i].text = "\n".join(lines)
		var tc: Array = data.tier(tier).get("color", [1, 1, 1])
		_district_labels[i].modulate = Color(1.0, 0.85, 0.45, 0.8) if bool(d.get("mine", false)) else Color(float(tc[0]), float(tc[1]), float(tc[2]), 0.55)


# ---------------------------------------------------------------- teaching overlays

var _highlight: MultiMeshInstance3D = null
var _highlight_key: String = ""
var _links: Node3D = null
var _links_key: String = ""
var _district_labels: Array[Label3D] = []
var _hidden_label: int = -1


# The HUD banner already names the district under the camera: its floating label would repeat it.
func hide_district_label(index: int) -> void:
	if index == _hidden_label:
		return
	if _hidden_label >= 0 and _hidden_label < _district_labels.size():
		_district_labels[_hidden_label].visible = true
	_hidden_label = index
	if index >= 0 and index < _district_labels.size():
		_district_labels[index].visible = false


# Build mode: every empty lot where this building is allowed glows green. Rules are seen, not read.
func _refresh_highlight() -> void:
	if mode != "build" or underground or _ui_blocked or _unlock_reason(build_type, my_player()) != "":
		if _highlight != null:
			_highlight.visible = false
		_highlight_key = ""
		return
	if _highlight == null:
		_highlight = MultiMeshInstance3D.new()
		_highlight.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var quad: PlaneMesh = PlaneMesh.new()
		quad.size = Vector2(TILE * 0.9, TILE * 0.9)
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color = Color(0.35, 1.0, 0.45, 0.28)
		mat.emission_enabled = true
		mat.emission = Color(0.2, 0.9, 0.3)
		mat.emission_energy_multiplier = 0.6
		quad.material = mat
		var mm: MultiMesh = MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = quad
		_highlight.multimesh = mm
		add_child(_highlight)
	_highlight.visible = true
	var key: String = "%s|%d|%d" % [build_type, build_rot, _buildings_by_id.size()]
	if key == _highlight_key:
		return
	_highlight_key = key
	var xforms: Array[Transform3D] = []
	for y in range(map.height):
		for x in range(map.width):
			var t: Vector2i = Vector2i(x, y)
			if not map.is_lot(t):
				continue
			var fits: bool = auto_rotation(build_type, t) >= 0 if build_rot < 0 else placement_reason(build_type, t, build_rot) == ""
			if fits:
				xforms.append(Transform3D(Basis.IDENTITY, tile_to_world(Vector2(t)) + Vector3(0, 0.07, 0)))
	var mm2: MultiMesh = _highlight.multimesh
	mm2.instance_count = xforms.size()
	for i in range(xforms.size()):
		mm2.set_instance_transform(i, xforms[i])


# Selected own building: glowing lines to whoever feeds it and whoever it feeds.
func _refresh_links() -> void:
	var sel: Dictionary = building_at(selected_tile)
	var key: String = "%s|%d" % [selected_tile, _buildings_by_id.size()]
	if key == _links_key:
		return
	_links_key = key
	if _links != null:
		_links.queue_free()
		_links = null
	if sel.is_empty() or int(sel["owner"]) != local_player_id:
		return
	_links = Node3D.new()
	add_child(_links)
	var sel_type: String = str(sel["type"])
	var a: Vector3 = rect_center(building_rect(sel))
	for other_var in _buildings_by_id.values():
		var o: Dictionary = other_var
		if int(o["owner"]) != local_player_id or int(o["id"]) == int(sel["id"]):
			continue
		var o_type: String = str(o["type"])
		if data.is_storage(o_type) and data.is_storage(sel_type):
			continue
		var b: Vector3 = rect_center(building_rect(o))
		for g in data.requests_of(sel_type):
			if data.offers_of(o_type).has(g) and not data.is_storage(o_type):
				_draw_link(b, a, g)
		for g2 in data.offers_of(sel_type):
			if data.requests_of(o_type).has(g2) and not data.is_storage(sel_type):
				_draw_link(a, b, g2)


func _draw_link(from: Vector3, to: Vector3, good: String) -> void:
	var color: Color = good_color(good)
	var dir: Vector3 = to - from
	var length: float = dir.length()
	if length < 0.01:
		return
	var seg: MeshInstance3D = _box(Vector3(0.1, 0.04, length), from.lerp(to, 0.5) + Vector3(0, 0.3, 0), color, _links)
	seg.look_at(to + Vector3(0, 0.3, 0), Vector3.UP)
	var m: StandardMaterial3D = seg.material_override
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.emission_enabled = true
	m.emission = color
	m.emission_energy_multiplier = 1.5
	seg.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var l: Label3D = _world_label(30, from.lerp(to, 0.5) + Vector3(0, 0.7, 0))
	l.text = good_name(good).to_lower() + " →"
	l.modulate = color.lightened(0.35)
	_links.add_child(l)


# District names also say what the people there are short of.
func good_name(good: String) -> String:
	return str((data.goods.get(good, {}) as Dictionary).get("name", good))


func good_color(good: String) -> Color:
	var c: Array = (data.goods.get(good, {}) as Dictionary).get("color", [1, 1, 1])
	return Color(float(c[0]), float(c[1]), float(c[2]))


# "+$12" floats up from a shop each time it sells: the money loop made visible.
var _sold_seen: Dictionary = {} # building id -> sold_total
var _popups: Array[Dictionary] = [] # {label, ttl}


func _check_sales(e: Dictionary) -> void:
	if not e.has("sold_total"):
		return
	var id: int = int(e["id"])
	var sold: int = int(e["sold_total"])
	var before: int = int(_sold_seen.get(id, sold))
	_sold_seen[id] = sold
	var room: bool = str(e.get("layer", "")) == "basement"
	if sold <= before or (not room and not _building_nodes.has(id)):
		return
	var sells: Array = data.building_def(str(e["type"])).get("sells", [])
	if sells.is_empty():
		return
	var good: String = str(sells[0])
	var d: Dictionary = district_info(map.district_at(Vector2i(int(e["x"]), int(e["y"]))))
	var price: float = float((data.goods.get(good, {}) as Dictionary).get("base_price", 0)) * pow(float(d.get("wealth", 1.0)), data.bal_f("price_wealth_exp"))
	var pos: Vector3
	if room: # a bar below: the dollars float up in the tunnels, or over the street when you are above
		pos = rect_center(building_rect(e)) + Vector3(0, (UndergroundScript.FLOOR_Y + 2.0) if underground else 2.4, 0)
	else:
		var node: Node3D = _building_nodes[id]
		pos = node.position + Vector3(0, float(node.get_meta("label_h", 2.0)) - 0.4, 0)
	var dirty: bool = data.is_illegal(good)
	var l: Label3D = _world_label(44, pos)
	l.layers = 3
	l.text = "+$%d" % roundi(price * float(sold - before))
	l.modulate = Color(0.8, 0.55, 1.0) if dirty else Color(0.55, 1.0, 0.45)
	add_child(l)
	_popups.append({"label": l, "ttl": 1.6})


func _update_popups(delta: float) -> void:
	for i in range(_popups.size() - 1, -1, -1):
		var p: Dictionary = _popups[i]
		p["ttl"] = float(p["ttl"]) - delta
		var l: Label3D = p["label"]
		l.position.y += delta * 0.9
		l.modulate.a = clampf(float(p["ttl"]), 0.0, 1.0)
		if float(p["ttl"]) <= 0.0:
			l.queue_free()
			_popups.remove_at(i)


func _update_truck_label(node: Node3D, t: Dictionary) -> void:
	var l: Label3D = node.get_node_or_null("Cargo") as Label3D
	if l == null:
		l = _world_label(32, Vector3(0, 1.1, 0))
		l.name = "Cargo"
		node.add_child(l)
	var cargo: int = int(t.get("cargo", 0))
	var good: String = str(t.get("good", ""))
	var crate: Node3D = node.get_node_or_null("Body/Crate") as Node3D
	if crate != null:
		crate.visible = cargo > 0
	var zoomed_in: bool = _camera_rig != null and float(_camera_rig.get("_current_zoom")) < 60.0
	l.visible = t.has("cargo") and good != "" and zoomed_in
	if l.visible:
		l.text = ("%s ×%d" % [good_name(good).to_lower(), cargo]) if cargo > 0 else "за: " + good_name(good).to_lower()
		l.modulate = good_color(good).lightened(0.3)


# Root follows the road centre line; "Body" sits in the right-hand lane and holds the model.
func _create_truck_node(owner_id: int) -> Node3D:
	var cfg: Dictionary = _kit.visuals.get("truck", {})
	var root: Node3D = Node3D.new()
	add_child(root)
	var body: Node3D = Node3D.new()
	body.name = "Body"
	body.position.x = -float(cfg.get("lane_offset", 0.35))
	root.add_child(body)
	_add_car_body(body, cfg)
	# Player-coloured cargo crate on the back: whose truck it is, readable from afar.
	var color: Color = PLAYER_COLORS[owner_id % PLAYER_COLORS.size()]
	var h: float = float((body.get_child(0) as Node3D).get_meta("height", 0.5))
	var crate: MeshInstance3D = _box(Vector3(0.36, 0.2, 0.3), Vector3(0, h + 0.1, -0.22), color, body)
	crate.name = "Crate"
	return root


# Car model plus headlights (a real spot light at night) and red tail lights. Front is +Z.
func _add_car_body(body: Node3D, cfg: Dictionary) -> void:
	var car: Node3D = _kit.vehicle(cfg)
	body.add_child(car)
	var night: Dictionary = _kit.visuals.get("night", {})
	if not bool(night.get("enabled", false)):
		return
	var half_len: float = float(cfg.get("length", 1.0)) * 0.5
	var h: float = float(car.get_meta("height", 0.5))
	for side in [-0.14, 0.14]:
		var head: MeshInstance3D = _box(Vector3(0.07, 0.05, 0.03), Vector3(float(side), h * 0.42, half_len), Color.WHITE, body)
		var hm: StandardMaterial3D = head.material_override
		hm.emission_enabled = true
		hm.emission = Color(1.0, 0.92, 0.7)
		hm.emission_energy_multiplier = 4.0
		var tail: MeshInstance3D = _box(Vector3(0.06, 0.04, 0.03), Vector3(float(side), h * 0.4, -half_len), Color(0.4, 0, 0), body)
		var tm: StandardMaterial3D = tail.material_override
		tm.emission_enabled = true
		tm.emission = Color(1.0, 0.1, 0.05)
		tm.emission_energy_multiplier = 3.0
		_night_glow(head)
		_night_glow(tail)
	var spot: SpotLight3D = SpotLight3D.new()
	spot.light_color = Color(1.0, 0.9, 0.7)
	spot.light_energy = float(cfg.get("headlight_energy", 2.5))
	spot.spot_range = float(cfg.get("headlight_range", 5.0))
	spot.spot_angle = 32.0
	spot.light_volumetric_fog_energy = 0.8
	spot.position = Vector3(0, h * 0.45, half_len)
	spot.rotation = Vector3(deg_to_rad(-12.0), PI, 0) # spot lights shine along -Z
	body.add_child(_night_light(spot))


# ---------------------------------------------------------------- ambient traffic (client-only decoration)

var _traffic: Array[Dictionary] = [] # {node, from: Vector2i, to: Vector2i, t: float}
var _traffic_rng: RandomNumberGenerator = RandomNumberGenerator.new()


func _spawn_traffic() -> void:
	var cfg: Dictionary = _kit.visuals.get("traffic", {})
	var models: Array = cfg.get("models", [])
	if models.is_empty():
		return
	_traffic_rng.seed = DECOR_SEED + 7
	var truck_cfg: Dictionary = _kit.visuals.get("truck", {})
	for i in range(int(cfg.get("count", 0))):
		var tile: Vector2i = Vector2i(_traffic_rng.randi_range(0, map.width - 1), _traffic_rng.randi_range(0, map.height - 1))
		while not map.is_road(tile):
			tile = Vector2i(_traffic_rng.randi_range(0, map.width - 1), _traffic_rng.randi_range(0, map.height - 1))
		var root: Node3D = Node3D.new()
		add_child(root)
		var body: Node3D = Node3D.new()
		body.position.x = -float(truck_cfg.get("lane_offset", 0.4))
		root.add_child(body)
		var model_cfg: Dictionary = (models[i % models.size()] as Dictionary).duplicate()
		model_cfg["headlight_energy"] = truck_cfg.get("headlight_energy", 2.5)
		model_cfg["headlight_range"] = truck_cfg.get("headlight_range", 5.0)
		_add_car_body(body, model_cfg)
		var car: Dictionary = {"node": root, "from": tile, "to": tile, "t": 1.0}
		_traffic.append(car)
		root.position = tile_to_world(Vector2(tile))


func _road_neighbors(t: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for d in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
		var n: Vector2i = t + (d as Vector2i)
		if map.in_bounds(n) and map.is_road(n):
			out.append(n)
	return out


func _update_traffic(delta: float) -> void:
	var speed: float = float((_kit.visuals.get("traffic", {}) as Dictionary).get("speed_tiles_per_sec", 1.5))
	var sim_speed: float = 0.0 if bool(snapshot.get("is_paused", false)) else float(snapshot.get("sim_speed", 1))
	for car in _traffic:
		car["t"] = float(car["t"]) + delta * speed * sim_speed
		while float(car["t"]) >= 1.0:
			car["t"] = float(car["t"]) - 1.0
			var cur: Vector2i = car["to"]
			var prev: Vector2i = car["from"]
			var options: Array[Vector2i] = _road_neighbors(cur)
			if options.size() > 1:
				options.erase(prev) # no U-turns unless it is a dead end
			var straight: Vector2i = cur + (cur - prev)
			var next: Vector2i = straight if options.has(straight) and _traffic_rng.randf() < 0.7 else options[_traffic_rng.randi() % options.size()]
			car["from"] = cur
			car["to"] = next
		var a: Vector3 = tile_to_world(Vector2(car["from"]))
		var b: Vector3 = tile_to_world(Vector2(car["to"]))
		var node: Node3D = car["node"]
		node.position = a.lerp(b, float(car["t"]))
		if a != b:
			var heading: float = atan2(b.x - a.x, b.z - a.z)
			node.rotation.y = lerp_angle(node.rotation.y, heading, clampf(delta * 10.0, 0.0, 1.0))


# ---------------------------------------------------------------- per frame

func _process(delta: float) -> void:
	if not visible:
		return
	if not snapshot.is_empty():
		if not _ui_blocked:
			# Releasing over a HUD control may never reach _unhandled_input.
			if _dig_start.x >= 0 and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
				_dig_start = Vector2i(-1, -1)
			if get_viewport().gui_get_hovered_control() == null:
				_update_hover(get_viewport().get_mouse_position())
			elif hovered_tile.x >= 0:
				_clear_hover()
		_update_traffic(delta)
	_update_popups(delta)
	_update_horizon(delta)
	_update_police(delta)
	var k: float = clampf(delta * 12.0, 0.0, 1.0)
	for id_var in _truck_nodes.keys():
		var node: Node3D = _truck_nodes[id_var]
		var target: Vector3 = _truck_targets.get(id_var, node.position)
		var move: Vector3 = target - node.position
		if move.length_squared() > 0.0004:
			node.rotation.y = lerp_angle(node.rotation.y, atan2(move.x, move.z), k)
		node.position = node.position.lerp(target, k)


func _clear_hover() -> void:
	hovered_tile = Vector2i(-1, -1)
	hover_block_reason = ""
	dig_preview_cost = 0
	if _hover_box != null:
		_hover_box.visible = false
	_set_ghost_visible(false)
	if _under != null:
		_under.hide_cursors()


func _update_hover(mouse: Vector2) -> void:
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null or map == null:
		_clear_hover()
		return
	var origin: Vector3 = cam.project_ray_origin(mouse)
	var dir: Vector3 = cam.project_ray_normal(mouse)
	if absf(dir.y) < 0.0001:
		_clear_hover()
		return
	var t: float = (pick_y() - origin.y) / dir.y
	if t < 0.0:
		_clear_hover()
		return
	var tile: Vector2i = world_to_tile(origin + dir * t)
	if not map.in_bounds(tile):
		_clear_hover()
		return
	hovered_tile = tile
	var pos: Vector3 = tile_to_world(Vector2(tile))
	_hover_box.visible = mode != "build" and mode != "dig"
	_hover_box.position = pos + Vector3(0, pick_y() + 0.05, 0)
	hover_block_reason = ""
	if underground:
		_set_ghost_visible(false)
		_update_under_cursor(tile)
		return
	if mode == "build":
		var rot: int = build_rot
		if rot < 0:
			rot = auto_rotation(build_type, tile)
			if rot < 0:
				rot = maxi(0, hover_rot)
		hover_rot = rot
		hover_block_reason = build_block_reason(build_type, tile, rot)
		_ensure_ghost(build_type)
		_ghost.visible = true
		_ghost.position = rect_center(map.footprint(tile, data.building_size(build_type), rot)) + Vector3(0, 0.02, 0)
		_ghost.rotation.y = rot_angle(rot)
		_ghost_mat.albedo_color = Color(0.3, 0.9, 0.4, 0.5) if hover_block_reason == "" else Color(0.95, 0.25, 0.2, 0.5)
	else:
		_set_ghost_visible(false)


# ---------------------------------------------------------------- underground: digging and rooms

var underground: bool = false
var _under: UndergroundScript = null
var _under_by_tile: Dictionary = {} # Vector2i -> own underground room entry
var _dig_start: Vector2i = Vector2i(-1, -1)
var _under_env: Environment = null


func pick_y() -> float:
	return UndergroundScript.FLOOR_Y + UndergroundScript.ROCK_H * 0.5 if underground else 0.0


# Down into the tunnels (or back up): the camera sinks below the street, the city above is traced
# on the rock, and the build bar offers digging and rooms.
func set_underground(on: bool) -> void:
	if on == underground:
		return
	underground = on
	set_mode("select", "")
	select_tile(Vector2i(-1, -1))
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam != null:
		cam.cull_mask = UndergroundScript.LAYER if on else 1
		if on and _under_env == null:
			_under_env = _under.make_environment()
		cam.environment = _under_env if on else null
	if _camera_rig != null and _camera_rig.has_method("set_floor"):
		_camera_rig.call("set_floor", UndergroundScript.FLOOR_Y if on else 0.0)
	_under.hide_cursors()
	layer_changed.emit(on)


func _update_under_cursor(tile: Vector2i) -> void:
	_under.hide_cursors()
	if mode == "dig":
		_preview_dig(_dig_start if _dig_start.x >= 0 else tile, tile)
	elif mode == "build":
		var rot: int = maxi(0, build_rot)
		hover_rot = rot
		hover_block_reason = under_block_reason(build_type, tile, rot)
		_under.show_ghost(map.footprint(tile, data.building_size(build_type), rot), hover_block_reason == "")


var dig_preview_cost: int = 0


func _dig_reachable(tile: Vector2i, planned: Dictionary) -> bool:
	var above: Dictionary = _buildings_by_tile.get(tile, {})
	if not above.is_empty() and int(above["owner"]) == local_player_id:
		return true
	for dir in CityMapScript.DIRS:
		if _under.dug.has(tile + dir) or planned.has(tile + dir):
			return true
	return false


# Preview only the reachable, affordable part of a drag. The server also knows about hidden tunnels.
func _preview_dig(a: Vector2i, b: Vector2i) -> void:
	var lo: Vector2i = a.min(b)
	var hi: Vector2i = a.max(b)
	var cap: int = data.bal_i("dig_max_per_command")
	var too_large: bool = (hi.x - lo.x + 1) * (hi.y - lo.y + 1) > cap
	var tiles: Array[Vector2i] = []
	var colors: Array[Color] = []
	var pending: Array[int] = []
	hover_block_reason = "за раз не больше %d клеток" % cap if too_large else "под водой не копают"
	for y in range(lo.y, hi.y + 1):
		for x in range(lo.x, hi.x + 1):
			var t: Vector2i = Vector2i(x, y)
			tiles.append(t)
			colors.append(Color(0.95, 0.25, 0.2, 0.55))
			if too_large or not map.is_land(t):
				continue
			if _under.dug.has(t):
				colors[-1] = Color(0.8, 0.8, 0.8, 0.25)
				hover_block_reason = "здесь уже есть туннель"
			else:
				pending.append(tiles.size() - 1)

	var me: Dictionary = my_player()
	var funds: int = int(me.get("money", 0)) + int(me.get("dirty", 0))
	var price: int = data.bal_i("dig_cost_per_tile")
	var planned: Dictionary = {}
	if not pending.is_empty():
		hover_block_reason = "не хватает денег" if funds < price else "начните под своим зданием или рядом со своим туннелем"
	# Use the same expansion order as Commands._cmd_dig when funds cover only part of the rectangle.
	var progress: bool = true
	while progress and not pending.is_empty() and funds >= price:
		progress = false
		for i in range(pending.size() - 1, -1, -1):
			var index: int = pending[i]
			if not _dig_reachable(tiles[index], planned):
				continue
			planned[tiles[index]] = true
			colors[index] = Color(0.35, 1.0, 0.45, 0.55)
			pending.remove_at(i)
			progress = true
			funds -= price
			if funds < price:
				break
	if not planned.is_empty():
		hover_block_reason = ""
	dig_preview_cost = planned.size() * price
	_under.show_rect(tiles, colors)


func _unlock_reason(type_id: String, me: Dictionary) -> String:
	var need: int = data.unlock_tier(type_id)
	if need > int(me.get("unlocked_tier", 1)):
		return "откроется, когда у вас будет магазин у жителей «%s»" % str(data.tier(need - 1).get("name", ""))
	return ""


# Client mirror of the server's rule for an underground room (the server decides).
func under_block_reason(type_id: String, anchor: Vector2i, rot: int) -> String:
	var me: Dictionary = my_player()
	var locked: String = _unlock_reason(type_id, me)
	if locked != "":
		return locked
	var rect: Rect2i = map.footprint(anchor, data.building_size(type_id), rot)
	var fronts: Array[String] = data.front_of(type_id)
	var door: bool = fronts.is_empty()
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var t: Vector2i = Vector2i(x, y)
			if not _under.dug.has(t):
				return "сначала выройте здесь помещение"
			if _under_by_tile.has(t):
				return "место под землёй занято"
			var above: Dictionary = _buildings_by_tile.get(t, {})
			if not above.is_empty() and int(above["owner"]) == local_player_id and fronts.has(str(above["type"])):
				door = true
	if not door:
		return "нужен вход: под своим магазином (%s)" % ", ".join(_names(fronts))
	if int(me.get("money", 0)) + int(me.get("dirty", 0)) < roundi(float(data.building_def(type_id).get("cost", 0))):
		return "не хватает денег"
	return ""


func _names(types: Array[String]) -> PackedStringArray:
	var out: PackedStringArray = []
	for t in types:
		out.append(str(data.building_def(t).get("name", t)))
	return out


func _set_ghost_visible(on: bool) -> void:
	if _ghost != null:
		_ghost.visible = on


# Mirrors WorldState.placement_block_reason using only what this player can see. The server re-checks.
func placement_reason(type_id: String, anchor: Vector2i, rot: int) -> String:
	var def: Dictionary = data.building_def(type_id)
	if def.is_empty():
		return "неизвестное здание"
	if rot < 0 or rot > 3 or not map.in_bounds(anchor):
		return "здесь нельзя строить"
	var rect: Rect2i = map.footprint(anchor, data.building_size(type_id), rot)
	var ground: String = map.footprint_block_reason(rect, rot)
	if ground != "":
		return ground
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			if _buildings_by_tile.has(Vector2i(x, y)):
				return "участок занят"
	var d_index: int = map.district_at(anchor)
	if d_index < 0 or not (def.get("allowed_district_types", []) as Array).has(map.district_types[d_index]):
		var dname: String = str(data.district_type(map.district_types[d_index]).get("name", "")) if d_index >= 0 else ""
		return "нельзя строить в районе «%s»" % dname
	return ""


func build_block_reason(type_id: String, tile: Vector2i, rot: int) -> String:
	var me: Dictionary = my_player()
	var locked: String = _unlock_reason(type_id, me)
	if locked != "":
		return locked
	var reason: String = placement_reason(type_id, tile, rot)
	if reason != "":
		return reason
	if int(me.get("money", 0)) < build_cost(type_id, tile):
		return "не хватает денег"
	return ""


func auto_rotation(type_id: String, tile: Vector2i) -> int:
	for rot in range(4):
		if placement_reason(type_id, tile, rot) == "":
			return rot
	return -1


# Nearest free site for a building around `near` ({x, y, rot} or {}), for hints and demos.
func find_site(type_id: String, near: Vector2i, max_radius: int = 40) -> Dictionary:
	for r in range(max_radius):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				var t: Vector2i = near + Vector2i(dx, dy)
				var rot: int = auto_rotation(type_id, t)
				if rot >= 0:
					return {"x": t.x, "y": t.y, "rot": rot}
	return {}


func build_cost(type_id: String, tile: Vector2i) -> int:
	var d: Dictionary = district_info(map.district_at(tile))
	var size: Vector2i = data.building_size(type_id)
	var land: float = float(d.get("land_price", 0))
	if bool(d.get("mine", false)):
		land = float(roundi(land * (1.0 - data.bal_f("control_land_discount"))))
	return roundi(float(data.building_def(type_id).get("cost", 0))) + roundi(land) * size.x * size.y


# ---------------------------------------------------------------- input

func set_ui_blocked(blocked: bool) -> void:
	if blocked == _ui_blocked:
		return
	_ui_blocked = blocked
	if visible and _camera_rig != null and _camera_rig.has_method("set_ui_blocked"): # hidden in «Регионы»: the rig is region_view's
		_camera_rig.call("set_ui_blocked", blocked)
	if blocked:
		_dig_start = Vector2i(-1, -1)
		_clear_hover()
	_refresh_highlight()


func _unhandled_input(event: InputEvent) -> void:
	if _ui_blocked or snapshot.is_empty() or not visible:
		return
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_update_hover(mb.position)
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			if underground and mode == "dig" and map.in_bounds(hovered_tile):
				_dig_start = hovered_tile # drag out a tunnel, release to dig
			else:
				_on_left_click()
		elif mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed and _dig_start.x >= 0:
			if map.in_bounds(hovered_tile) and hover_block_reason == "":
				_send("dig", {"x": _dig_start.x, "y": _dig_start.y, "x2": hovered_tile.x, "y2": hovered_tile.y})
			_dig_start = Vector2i(-1, -1)
		elif mb.button_index == MOUSE_BUTTON_RIGHT and not mb.pressed:
			var dragged: bool = _camera_rig != null and bool(_camera_rig.call("rmb_was_drag"))
			if not dragged and mode != "select":
				set_mode("select", "")
	elif event is InputEventKey:
		var key: InputEventKey = event
		if key.pressed and not key.echo and key.keycode == KEY_ESCAPE:
			if mode != "select":
				set_mode("select", "")
			else:
				select_tile(Vector2i(-1, -1))
		elif key.pressed and not key.echo and key.keycode == KEY_R and mode == "build":
			build_rot = (hover_rot + 1) % 4 # R turns the facade; the choice sticks until build mode ends
			get_tree().call_group("game_audio", "play_cue", "ui.toggle")
			_refresh_highlight()
			get_viewport().set_input_as_handled()


func _on_left_click() -> void:
	if not map.in_bounds(hovered_tile) or snapshot.is_empty():
		return
	match mode:
		"build":
			if hover_block_reason == "":
				_send("build_under" if underground else "build", {"building_id": build_type, "x": hovered_tile.x, "y": hovered_tile.y, "rot": hover_rot})
		"demolish":
			var b: Dictionary = building_at(hovered_tile)
			if not b.is_empty() and int(b["owner"]) == local_player_id:
				_send("burn_under" if underground else "demolish", {"x": hovered_tile.x, "y": hovered_tile.y})
		_:
			select_tile(hovered_tile)


func _send(cmd_type: String, payload: Dictionary) -> void:
	if _net != null:
		_net.call("submit_intent", cmd_type, payload)


func set_mode(new_mode: String, type_id: String) -> void:
	mode = new_mode
	build_type = type_id
	build_rot = -1
	_dig_start = Vector2i(-1, -1)
	if _under != null:
		_under.hide_cursors()
	if mode != "build":
		_set_ghost_visible(false)
	_refresh_highlight()
	mode_changed.emit(mode, build_type)


func select_tile(tile: Vector2i) -> void:
	selected_tile = tile
	_select_box.visible = map.in_bounds(tile)
	if _select_box.visible:
		var b: Dictionary = building_at(tile)
		var r: Rect2i = building_rect(b) if not b.is_empty() else Rect2i(tile, Vector2i.ONE)
		(_select_box.mesh as BoxMesh).size = Vector3(TILE * float(r.size.x) + 0.04, 0.08, TILE * float(r.size.y) + 0.04)
		_select_box.position = rect_center(r) + Vector3(0, pick_y() + 0.06, 0)
	_refresh_links()
	selection_changed.emit(tile)


func focus_tile(tile: Vector2i) -> void:
	if _camera_rig != null:
		_camera_rig.call("focus_on", tile_to_world(Vector2(tile)))


# ---------------------------------------------------------------- queries for the HUD

func my_player() -> Dictionary:
	for p_var in snapshot.get("players", []):
		var p: Dictionary = p_var
		if int(p.get("player_id", -1)) == local_player_id:
			return p
	return {}


func building_at(tile: Vector2i) -> Dictionary:
	if underground:
		return _under_by_tile.get(tile, {})
	return _buildings_by_tile.get(tile, {})


func district_info(index: int) -> Dictionary:
	var arr: Array = snapshot.get("districts", [])
	if index < 0 or index >= arr.size():
		return {}
	return arr[index]


# ---------------------------------------------------------------- day/night hooks (driven by atmosphere.gd)

var _skyline_mat: ShaderMaterial = null


# Lights that only burn at night: the day/night cycle scales them from base_energy.
static func _night_light(l: Light3D) -> Light3D:
	l.set_meta("base_energy", l.light_energy)
	l.add_to_group("night_light")
	l.light_cull_mask = 1 # street lights never reach the tunnels
	return l


# Glowing bits (headlights, lamps): emission follows the night, a faint glow stays by day.
static func _night_glow(mi: MeshInstance3D) -> MeshInstance3D:
	var mat: StandardMaterial3D = mi.material_override as StandardMaterial3D
	mi.set_meta("base_energy", mat.emission_energy_multiplier if mat != null else 3.0)
	mi.add_to_group("night_glow")
	return mi


# ---------------------------------------------------------------- the underworld (only you see yours)

var underworld: bool = false
var _basement_nodes: Dictionary = {} # basement id -> Node3D (purple frame + label over the host)
var _police_nodes: Dictionary = {} # target building id -> Node3D (squad car at the door)
var _heat_layers: Array[MultiMeshInstance3D] = [] # district -> red lot overlay
var _police_time: float = 0.0


func _uw_color(key: String, fallback: Color) -> Color:
	var c: Array = (_kit.visuals.get("underworld", {}) as Dictionary).get(key, [fallback.r, fallback.g, fallback.b])
	return Color(float(c[0]), float(c[1]), float(c[2]))


func set_underworld(on: bool) -> void:
	underworld = on
	if on and _heat_layers.is_empty():
		_build_heat_layers()
	for l in _heat_layers:
		l.visible = on
	_refresh_underworld()
	_refresh_district_labels()
	for n in _basement_nodes.values():
		(n as Node3D).visible = on and not underground
		((n as Node3D).get_node("Label") as Label3D).visible = on


func _build_heat_layers() -> void:
	var tiles: Array = []
	for i in range(map.district_count()):
		tiles.append([] as Array[Transform3D])
	for y in range(map.height):
		for x in range(map.width):
			var t: Vector2i = Vector2i(x, y)
			if map.is_land(t) and map.district_at(t) >= 0:
				(tiles[map.district_at(t)] as Array[Transform3D]).append(Transform3D(Basis.IDENTITY, tile_to_world(Vector2(t)) + Vector3(0, 0.1, 0)))
	var heat_c: Color = _uw_color("heat_color", Color(1, 0.2, 0.1))
	for i in range(map.district_count()):
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color = Color(heat_c.r, heat_c.g, heat_c.b, 0.0)
		mat.no_depth_test = false
		var mmi: MultiMeshInstance3D = _add_boxes(self, Vector3(TILE, 0.02, TILE), tiles[i], mat)
		if mmi == null:
			mmi = MultiMeshInstance3D.new()
			add_child(mmi)
		_heat_layers.append(mmi)


func _refresh_underworld() -> void:
	if not underworld or _heat_layers.is_empty():
		return
	var alpha: float = float((_kit.visuals.get("underworld", {}) as Dictionary).get("heat_alpha", 0.55))
	for i in range(_heat_layers.size()):
		var d: Dictionary = district_info(i)
		var heat: float = clampf(float(d.get("my_heat", 0.0)) / 100.0, 0.0, 1.0)
		var mm: MultiMesh = _heat_layers[i].multimesh
		if mm == null or mm.mesh == null:
			continue
		var mat: StandardMaterial3D = (mm.mesh as BoxMesh).material as StandardMaterial3D
		mat.albedo_color.a = 0.06 + heat * alpha if heat > 0.01 else 0.0


# Your basements: a purple glow frame round the host, and (in the underworld view) what is down there.
func _refresh_basements(list: Array[Dictionary]) -> void:
	var seen: Dictionary = {}
	_under_by_tile.clear()
	var own: Array = []
	for b_var in _buildings_by_id.values():
		var sb: Dictionary = b_var
		if int(sb["owner"]) == local_player_id and not sb.has("layer"):
			own.append(sb)
	for e0 in list:
		var r0: Rect2i = building_rect(e0)
		for ty in range(r0.position.y, r0.end.y):
			for tx in range(r0.position.x, r0.end.x):
				_under_by_tile[Vector2i(tx, ty)] = e0
	_under.apply(snapshot, my_player(), own, list)
	var purple: Color = _uw_color("basement_color", Color(0.7, 0.4, 1.0))
	for e in list:
		var id: int = int(e["id"])
		seen[id] = true
		if not _basement_nodes.has(id):
			var r: Rect2i = building_rect(e)
			var root: Node3D = Node3D.new()
			root.position = rect_center(r)
			add_child(root)
			var wx: float = TILE * float(r.size.x) - 0.3
			var wz: float = TILE * float(r.size.y) - 0.3
			for side in [[Vector3(wx, 0.05, 0.08), Vector3(0, 0.08, -wz * 0.5)], [Vector3(wx, 0.05, 0.08), Vector3(0, 0.08, wz * 0.5)],
					[Vector3(0.08, 0.05, wz), Vector3(-wx * 0.5, 0.08, 0)], [Vector3(0.08, 0.05, wz), Vector3(wx * 0.5, 0.08, 0)]]:
				var bar: MeshInstance3D = _box(side[0], side[1], purple, root)
				var m: StandardMaterial3D = bar.material_override
				m.emission_enabled = true
				m.emission = purple
				m.emission_energy_multiplier = 2.5
			var l: Label3D = _world_label(40, Vector3(0, 0.6, 0))
			l.name = "Label"
			l.visible = underworld
			root.add_child(l)
			_basement_nodes[id] = root
		var node: Node3D = _basement_nodes[id]
		node.visible = underworld and not underground
		var lbl: Label3D = node.get_node("Label")
		var status: String = str(e.get("status", "ok"))
		var name_txt: String = str(data.building_def(str(e["type"])).get("name", ""))
		lbl.text = name_txt + ("" if status == "ok" else " · " + _status_word(status, e))
		lbl.modulate = purple.lightened(0.3) if status == "ok" else Color(1.0, 0.6, 0.4)
		_check_sales(e)
	for id_var in _basement_nodes.keys():
		if not seen.has(id_var):
			(_basement_nodes[id_var] as Node3D).queue_free()
			_basement_nodes.erase(id_var)


# A squad car at the door of whatever the police are checking or searching, lights flashing.
func _refresh_police() -> void:
	var wanted: Dictionary = {}
	for c_var in my_player().get("cases", []):
		var c: Dictionary = c_var
		var target: int = int(c.get("target", -1))
		var stage: int = int(c.get("stage", 0))
		if stage < 2 or stage == 4 or not _buildings_by_id.has(target): # 4: a detective, no squad car
			continue
		# Several districts can investigate the same address.
		var current: Dictionary = wanted.get(target, {})
		var prior_stage: int = int(current.get("stage", 0))
		if stage > prior_stage or (stage == prior_stage and int(c["timer"]) < int(current["timer"])):
			wanted[target] = c
	for id_var in _police_nodes.keys():
		if not wanted.has(id_var):
			(_police_nodes[id_var] as Node3D).queue_free()
			_police_nodes.erase(id_var)
	var cfg: Dictionary = _kit.visuals.get("underworld", {})
	for id_var2 in wanted.keys():
		if _police_nodes.has(id_var2):
			continue
		var b: Dictionary = _buildings_by_id[id_var2]
		var r: Rect2i = building_rect(b)
		var dir: Vector2i = CityMapScript.DIRS[clampi(int(b.get("rot", 0)), 0, 3)]
		var reach: float = TILE * (float(r.size.x if dir.x != 0 else r.size.y) * 0.5 + 0.55)
		var root: Node3D = Node3D.new()
		root.position = rect_center(r) + Vector3(float(dir.x), 0, float(dir.y)) * reach
		root.rotation.y = atan2(float(dir.y), float(-dir.x)) # parked along the kerb
		add_child(root)
		root.add_child(_kit.vehicle({"model": str(cfg.get("police_model", "cars/police")), "length": float(cfg.get("police_length", 1.05))}))
		var light: OmniLight3D = OmniLight3D.new()
		light.name = "Siren"
		light.omni_range = 4.0
		light.light_energy = 3.0
		light.position = Vector3(0, 0.9, 0)
		root.add_child(light)
		var tag: Label3D = _world_label(36, Vector3(0, 1.6, 0))
		tag.name = "Case"
		root.add_child(tag)
		_police_nodes[id_var2] = root
	for target_id in wanted:
		var investigation: Dictionary = wanted[target_id]
		var search: bool = int(investigation["stage"]) == 3
		var label: Label3D = _police_nodes[target_id].get_node("Case")
		label.text = "%s · %d с" % ["ОБЫСК" if search else "Проверка", int(investigation["timer"])]
		label.modulate = Color(1.0, 0.49, 0.4) if search else Color(0.68, 0.84, 1.0)


func _update_police(delta: float) -> void:
	if _police_nodes.is_empty():
		return
	_police_time += delta
	var red: bool = fmod(_police_time, 0.5) < 0.25
	for n in _police_nodes.values():
		var l: OmniLight3D = (n as Node3D).get_node_or_null("Siren") as OmniLight3D
		if l != null:
			l.light_color = Color(1.0, 0.15, 0.1) if red else Color(0.2, 0.35, 1.0)


# Thin pale lines where one district meets another: the city's map reads like a map.
func _build_borders(parent: Node3D) -> void:
	var cfg: Dictionary = _kit.visuals.get("district_border", {})
	if cfg.is_empty():
		return
	var c: Array = cfg.get("color", [1, 1, 1, 0.3])
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(float(c[0]), float(c[1]), float(c[2]), float(c[3]))
	var w: float = float(cfg.get("width", 0.09))
	var h: float = float(cfg.get("height", 0.09))
	var along_x: Array[Transform3D] = []
	var along_z: Array[Transform3D] = []
	for y in range(map.height):
		for x in range(map.width):
			var t: Vector2i = Vector2i(x, y)
			if not map.is_land(t):
				continue
			var d: int = map.district_at(t)
			var east: Vector2i = t + Vector2i(1, 0)
			var south: Vector2i = t + Vector2i(0, 1)
			var p: Vector3 = tile_to_world(Vector2(t))
			if map.is_land(east) and map.district_at(east) != d:
				along_z.append(Transform3D(Basis.IDENTITY, p + Vector3(TILE * 0.5, h * 0.5 + 0.02, 0)))
			if map.is_land(south) and map.district_at(south) != d:
				along_x.append(Transform3D(Basis.IDENTITY, p + Vector3(0, h * 0.5 + 0.02, TILE * 0.5)))
	_add_boxes(parent, Vector3(TILE, h, w), along_x, mat)
	_add_boxes(parent, Vector3(w, h, TILE), along_z, mat)


func _status_word(status: String, e: Dictionary) -> String:
	match status:
		"paused":
			return "⏸ остановлено"
		"no_input":
			return ("нечего продавать: " if (data.building_def(str(e["type"])).get("recipe", {}) as Dictionary).is_empty() else "нужно: ") + good_name(str(e.get("status_good", ""))).to_lower()
		"no_workers":
			return "нет рабочих"
		"output_full":
			return "склад полон"
		"no_customers":
			return "нет покупателей"
		"not_needed":
			return "жителям не нужно"
		"sealed":
			return "опечатано"
	return "!"
