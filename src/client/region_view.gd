extends Node3D
# 3D view of the «Регионы» world (DESIGN.md §4.1): ground with forests, rivers and mineral deposits,
# roads the players lay, buildings, trucks and the two radii of every town hall. Reads snapshots
# from NetService and sends intents; the rules it shows for the build ghost are the sim's own
# (src/sim/regions.gd) run on the snapshot. Stays empty and hidden until a regions match starts.

signal selection_changed(tile: Vector2i)
signal mode_changed(mode: String, building_id: String)
signal snapshot_applied()
signal build_progress(text: String, part: float) # while the world is built piece by piece
signal world_built() # a new map (every match has its own): forget everything about the old one
signal layer_changed(underground: bool)

const GameDataScript = preload("res://src/sim/game_data.gd")
const CityMapScript = preload("res://src/sim/city_map.gd")
const KitScript = preload("res://src/client/kit.gd")
const Regions = preload("res://src/sim/regions.gd")
const UndergroundScript = preload("res://src/client/underground_view.gd")
const PoliceScript = preload("res://src/client/police_view.gd")
const WATER_SHADER: Shader = preload("res://src/client/shaders/water.gdshader")
const GROUND_SHADER: Shader = preload("res://src/client/shaders/ground.gdshader")
const FloraScript = preload("res://src/client/flora.gd")
const GlyphScript = preload("res://src/client/ui/glyph.gd")
const VehicleMotionScript = preload("res://src/client/vehicle_motion.gd")

const TILE: float = 2.0
const WATER_Y: float = -0.35
const CHUNK: int = 32
const PLAYER_COLORS: Array[Color] = [
	Color(0.85, 0.25, 0.2), Color(0.25, 0.5, 0.9), Color(0.3, 0.75, 0.35), Color(0.9, 0.75, 0.2),
]

@export var camera_rig_path: NodePath = NodePath("../CameraRig")

var data: GameDataScript = null
var map: CityMapScript = null
var snapshot: Dictionary = {}
var local_player_id: int = -1
var ready_world: bool = false
var staged_build: bool = false # the loading screen is up: let it draw between the steps of the build
var _building: bool = false
var _build_ticket: int = 0 # grows when the world is dropped: a build under way stops
var _waiting_snap: Dictionary = {} # the newest snapshot that came during the build
var _world_id: int = -1 # NetService.world_id of the map on screen
var mode: String = "select" # "select" | "build" | "road" | "demolish" | "found" | "move" | "copy" | "upgrade"
var plan_halls: Array = [] # halls plus your own mini halls on paper: where plans may stand
var road_plans: Dictionary = {} # Vector2i -> true: your roads on paper
var plan_text: String = "" # what all plans together cost, for the hint line
var _road_plan_key: int = 0
var _road_plan_mesh: MultiMeshInstance3D = null
var _plan_mat: StandardMaterial3D = null
var _plan_tint: CanvasLayer = null
var _stamp_src: Rect2i = Rect2i() # the quarter being copied
var _stamp_items: Array = [] # [type, anchor, rot]
var _stamp_roads: Array[Vector2i] = []
var planning: bool = false: # blueprints instead of buildings: placed free, built later
	set(on):
		planning = on
		_show_planning()
var move_id: int = -1 # "move": the building picked up, -1 while choosing one
var perf: Dictionary = {} # "--perf": section -> [total usec, count, max usec], printed every 5 s
var _perf_on: bool = OS.get_cmdline_user_args().has("--perf")
var _perf_t: float = 0.0
var _click_guard_ms: int = 0 # clicks before this time are ignored (the click that closed a menu or map)
var build_type: String = ""
var selected_tile: Vector2i = Vector2i(-1, -1)
var hovered_tile: Vector2i = Vector2i(-1, -1)
var hover_block_reason: String = ""
var hover_cost: int = 0
var hover_bricks: int = 0 # bricks the hovered road takes (tunnels through mountains)
var build_rot: int = -1
var hover_rot: int = 0
var halls: Array = [] # Regions hall entries from the snapshot

var _kit: KitScript = null
var _flora: FloraScript = FloraScript.new()
var _net: Node = null
var _camera_rig: Node3D = null
var _ui_blocked: bool = true
var _road_version: int = -1
var _buildings_by_tile: Dictionary = {}
var _buildings_by_id: Dictionary = {}
var _building_nodes: Dictionary = {} # id -> Node3D
var _truck_nodes: Dictionary = {}
var _truck_targets: Dictionary = {}
var _mtn_depth: PackedFloat32Array = PackedFloat32Array() # tiles from the mountain foot (cliff rocks)
var _mtn_cfg: Dictionary = {}
var _cliff_root: Node3D = null
var _truck_motion: Dictionary = {} # truck id -> vehicle_motion.gd (lane, wheels, smooth bends)
var _roads_root: Node3D = null
var _rings_root: Node3D = null
var _rings_key: String = ""
var _tree_chunks: Dictionary = {} # Vector2i chunk -> Array[MultiMeshInstance3D]
var _tree_hidden: Dictionary = {} # tile -> true (under a building or a road)
var _hover_box: MeshInstance3D = null
var _select_box: MeshInstance3D = null
var _ghost: Node3D = null
var _ghost_type: String = ""
var _ghost_mat: StandardMaterial3D = null
var _ghost_ring: Node3D = null
var _road_start: Vector2i = Vector2i(-1, -1)
# A frame dragged with the left button held: build, demolish or upgrade. The kind of thing under the
# first tile decides what the frame takes. The right button drops the frame.
var _drag_start: Vector2i = Vector2i(-1, -1)
var _drag_rot: int = 0
var _drag_count: int = 0
var selected_truck: int = -1 # own truck picked with a click: the next click on a road or a storehouse sends it
var _truck_ring: MeshInstance3D = null
var _hover_point: Vector3 = Vector3.ZERO
var test_mouse: Vector2 = Vector2.INF # tests point here instead of moving the real mouse
var drag_text: String = "" # what letting go will do, for the hint line
var _frame_mesh: MultiMeshInstance3D = null
var _rmb_cancelled: bool = false
var _grab_id: int = -1 # select mode: own building pressed, moves when dragged off its plot
var _grab_drag: bool = false
var _grab_offset: Vector2i = Vector2i.ZERO
var _deposit_marks: Array[Node3D] = []
var _road_preview: MultiMeshInstance3D = null
var _focused: bool = false
var _labels: Array[Label3D] = []
var _saved_cam: Dictionary = {}
var ground_image: Image = null # one texel per tile: the minimap and the region map draw it
var ground_texture: ImageTexture = null
var _shore_tex: ImageTexture = null # water texels: distance to land (0 at the beach, 1 open sea); the water shader reads it


func _ready() -> void:
	visible = false
	_camera_rig = get_node_or_null(camera_rig_path) as Node3D
	_net = get_node_or_null("/root/NetService")
	if _net != null:
		_net.connect("snapshot_received", apply_snapshot)
		_net.connect("match_restarted", _on_match_restarted)
		_net.connect("connection_status_changed", _on_connection_status)


func is_active() -> bool:
	return visible and ready_world


# ---------------------------------------------------------------- world setup

# Awaits between the steps only while the loading screen is up; otherwise it runs in one go.
# False: failed, or another match took its place meanwhile.
func _build_world() -> bool:
	_build_ticket += 1
	var ticket: int = _build_ticket
	_world_id = int(_net.get("world_id")) if _net != null else -1
	data = GameDataScript.new()
	if not data.load_all(GameDataScript.MODE_REGIONS):
		push_error("RegionView: failed to load data/*.json")
		return false
	map = CityMapScript.new()
	if _net == null or not map.from_blob(_net.get("world_blob")): # the server made it, everyone gets the same
		push_error("RegionView: no map from the server")
		return false
	_kit = KitScript.new()
	if not _kit.load_visuals():
		return false
	_kit.night_windows = bool((_kit.visuals.get("night", {}) as Dictionary).get("enabled", false))
	var ground: Node3D = Node3D.new()
	ground.name = "Ground"
	add_child(ground)
	for step in [["Рисуем землю...", 0.0, _build_ground.bind(ground)], ["Наливаем реки...", 0.45, _build_water.bind(ground)],
			["Сажаем лес...", 0.5, _build_trees], ["Раскладываем залежи...", 0.65, _build_deposit_stones.bind(ground)],
			["Ставим поселения...", 0.7, _build_traders.bind(ground)], ["Поднимаем горы...", 0.72, _build_mountains.bind(ground)], ["Подписываем регионы...", 0.95, _build_labels.bind(ground)]]:
		if staged_build:
			build_progress.emit(str(step[0]), float(step[1]))
			await get_tree().process_frame
			await get_tree().process_frame # the second frame is drawn with the new text
			if ticket != _build_ticket:
				return false
		(step[2] as Callable).call()
	_roads_root = Node3D.new()
	_roads_root.name = "Roads"
	add_child(_roads_root)
	_rings_root = Node3D.new()
	_rings_root.name = "Rings"
	add_child(_rings_root)
	_build_cursors()
	ready_world = true
	world_built.emit()
	return true


# Frees the old map with everything standing on it, before a new one is built.
func _drop_world() -> void:
	_build_ticket += 1
	_building = false
	_waiting_snap = {}
	if underground:
		set_underground(false)
	ready_world = false
	for c in get_children():
		remove_child(c)
		c.queue_free()
	_building_nodes.clear()
	_truck_nodes.clear()
	_truck_targets.clear()
	_truck_motion.clear()
	_tree_chunks.clear()
	_tree_hidden.clear()
	_labels.clear()
	_deposit_marks.clear()
	_frame_mesh = null
	_truck_ring = null
	_road_plan_mesh = null
	_plan_tint = null
	road_plans.clear()
	selected_truck = -1
	_roads_root = null
	_rings_root = null
	_hover_box = null
	_select_box = null
	_ghost = null
	_ghost_type = ""
	_ghost_ring = null
	_road_preview = null
	_under = null
	_police = null
	_cliff_root = null
	_rings_key = ""
	_road_version = -1
	_focused = false
	selected_tile = Vector2i(-1, -1)
	hovered_tile = Vector2i(-1, -1)


func tile_to_world(t: Vector2) -> Vector3:
	return Vector3((t.x - float(map.width) * 0.5 + 0.5) * TILE, 0.0, (t.y - float(map.height) * 0.5 + 0.5) * TILE)


func world_to_tile(p: Vector3) -> Vector2i:
	return Vector2i(floori(p.x / TILE + float(map.width) * 0.5), floori(p.z / TILE + float(map.height) * 0.5))


func rect_center(r: Rect2i) -> Vector3:
	return tile_to_world(Vector2(r.position) + (Vector2(r.size) - Vector2.ONE) * 0.5)


func _cfg() -> Dictionary:
	return _kit.visuals.get("region_world", {})


static func _col(arr: Array, fallback: Color = Color.WHITE) -> Color:
	if arr.size() < 3:
		return fallback
	return Color(float(arr[0]), float(arr[1]), float(arr[2]), float(arr[3]) if arr.size() > 3 else 1.0)


# One texture for the whole land: a texel per tile, coloured by region, woods and deposits; water
# is transparent so the water sheet below shows through.
func _build_ground(parent: Node3D) -> void:
	var cfg: Dictionary = _cfg()
	var land: Color = _col(cfg.get("land", []), Color(0.38, 0.45, 0.27))
	var woods: Color = _col(cfg.get("forest_ground", []), Color(0.27, 0.36, 0.2))
	var border: Color = _col(cfg.get("border", []), Color(0.24, 0.27, 0.18))
	var tint_amp: float = float(cfg.get("region_tint", 0.06))
	var dep_colors: Dictionary = {}
	for k in (data.regions.get("deposits", {}) as Dictionary).keys():
		dep_colors[str(k)] = _col(((data.regions["deposits"] as Dictionary)[k] as Dictionary).get("color", []), Color.GRAY)
	var img: Image = Image.create(map.width, map.height, false, Image.FORMAT_RGBA8)
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = 77
	var tints: Array[Color] = []
	for r in range(map.district_count()):
		tints.append(Color(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * tint_amp)
	var coast: Dictionary = _coast_fields()
	var land_d: PackedByteArray = coast["land_d"]
	var rocky: PackedByteArray = coast["rocky"]
	var sand: Color = _col(cfg.get("sand", []), Color(0.8, 0.72, 0.52))
	var stone: Color = _col(cfg.get("shore_rock", []), Color(0.36, 0.37, 0.38))
	for y in range(map.height):
		for x in range(map.width):
			var t: Vector2i = Vector2i(x, y)
			if map.is_mountain(t):
				var rk: float = 0.42 + float(absi((x * 31 + y * 17) % 7)) * 0.012
				img.set_pixel(x, y, Color(rk, rk * 0.95, rk * 0.88, 1.0))
				continue
			if not map.is_land(t):
				img.set_pixel(x, y, Color(0.1, 0.16, 0.2, 0.0))
				continue
			var region: int = map.district_at(t)
			var c: Color = woods if map.forest_at(t) else land
			if region >= 0:
				c = Color(c.r + tints[region].r, c.g + tints[region].g, c.b + tints[region].b)
			var ld: int = int(land_d[y * map.width + x])
			if ld > 0: # the beach: sand (or stones on a rocky coast) fading into the grass
				var is_rock: bool = rocky[y * map.width + x] == 1
				var k: float = ([0.0, 1.0, 0.75, 0.35] if is_rock else [0.0, 1.0, 0.6, 0.22])[ld]
				var shore_c: Color = stone if is_rock else sand
				c = c.lerp(shore_c, k)
			var dep: String = map.deposit_at(t)
			if dep != "":
				c = dep_colors.get(dep, c)
			for d in CityMapScript.DIRS: # a thin line: only the side with the higher region index draws it
				var n: Vector2i = t + d
				if map.is_land(n) and map.district_at(n) != region and region > map.district_at(n):
					c = c.lerp(border, 0.6)
					break
			var shade: float = 1.0 + (float((x * 73856093) ^ (y * 19349663)) / 4294967296.0 - 0.25) * 0.05
			img.set_pixel(x, y, Color(c.r * shade, c.g * shade, c.b * shade, 1.0))
	var tex: ImageTexture = ImageTexture.create_from_image(img)
	ground_image = img
	ground_texture = tex
	var mat: StandardMaterial3D = StandardMaterial3D.new() # kept for the bank skirt below
	mat.albedo_texture = tex
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	mat.alpha_scissor_threshold = 0.5
	mat.roughness = 1.0
	# The land itself: soft tile colours with grass grain (shaders/ground.gdshader).
	var gmat: ShaderMaterial = ShaderMaterial.new()
	gmat.shader = GROUND_SHADER
	gmat.set_shader_parameter("tiles", tex)
	gmat.set_shader_parameter("tiles_sharp", tex)
	var gnoise: FastNoiseLite = FastNoiseLite.new()
	gnoise.seed = 1923
	gnoise.frequency = 0.03
	gnoise.fractal_octaves = 4
	var gtex: NoiseTexture2D = NoiseTexture2D.new()
	gtex.width = 512
	gtex.height = 512
	gtex.seamless = true
	gtex.noise = gnoise
	gmat.set_shader_parameter("noise", gtex)
	var plane: PlaneMesh = PlaneMesh.new()
	plane.size = Vector2(float(map.width), float(map.height)) * TILE
	plane.material = gmat
	var mi: MeshInstance3D = MeshInstance3D.new()
	mi.mesh = plane
	mi.position = Vector3(0, -0.02, 0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	# Banks: a dark skirt under the land so the coast has an edge above the water.
	var skirt_mat: StandardMaterial3D = StandardMaterial3D.new()
	skirt_mat.albedo_color = Color(0.22, 0.2, 0.16)
	var skirt: PlaneMesh = PlaneMesh.new()
	skirt.size = plane.size
	skirt.material = mat.duplicate()
	((skirt.material) as StandardMaterial3D).albedo_color = Color(0.45, 0.4, 0.32)
	var smi: MeshInstance3D = MeshInstance3D.new()
	smi.mesh = skirt
	smi.position = Vector3(0, -0.2, 0)
	smi.scale = Vector3(1.0, 1.0, 1.0)
	parent.add_child(smi)
	# Wet sand and stone under the land edge (the skirt), smooth instead of tile steps.
	var skirt_m: StandardMaterial3D = skirt.material as StandardMaterial3D
	skirt_m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	skirt_m.albedo_color = Color(0.62, 0.56, 0.44)
	_shore_tex = ImageTexture.create_from_image(coast["shore"])
	_build_boulders(parent, rocky, coast["water_d"])


# Coast fields from the map: land_d = 1..3 tiles from water (0 elsewhere); rocky = 1 where that coast is
# stone (next to a mountain, or a stretch the coast noise picks); water_d = tiles from land for water;
# shore = the same as an R8 image for the water shader (foam at the beach, turquoise shallows).
func _coast_fields() -> Dictionary:
	var w: int = map.width
	var h: int = map.height
	var land_d: PackedByteArray = PackedByteArray()
	land_d.resize(w * h)
	var water_d: PackedByteArray = PackedByteArray()
	water_d.resize(w * h)
	water_d.fill(255)
	var rocky: PackedByteArray = PackedByteArray()
	rocky.resize(w * h)
	var noise: FastNoiseLite = FastNoiseLite.new()
	noise.seed = map.world_seed + 5
	noise.frequency = 0.035
	var front: Array[Vector2i] = []
	var wfront: Array[Vector2i] = []
	for y in range(h):
		for x in range(w):
			var t: Vector2i = Vector2i(x, y)
			var tr: int = map.terrain_at(t)
			if tr == CityMapScript.SEA or tr == CityMapScript.RIVER:
				for d in CityMapScript.DIRS:
					var n: int = map.terrain_at(t + d)
					if n == CityMapScript.LAND or n == CityMapScript.MOUNTAIN:
						water_d[y * w + x] = 1
						wfront.append(t)
						break
			elif tr == CityMapScript.LAND:
				for d in CityMapScript.DIRS:
					var n2: int = map.terrain_at(t + d)
					if n2 == CityMapScript.SEA or n2 == CityMapScript.RIVER:
						land_d[y * w + x] = 1
						front.append(t)
						break
	for step in range(2, 4): # beach width: 3 tiles of sand into grass
		var next: Array[Vector2i] = []
		for t in front:
			for d in CityMapScript.DIRS:
				var n: Vector2i = t + d
				if map.is_land(n) and land_d[n.y * w + n.x] == 0:
					land_d[n.y * w + n.x] = step
					next.append(n)
		front = next
	for step in range(2, 17): # open water: 16 tiles from the beach is deep sea
		var next2: Array[Vector2i] = []
		for t in wfront:
			for d in CityMapScript.DIRS:
				var n: Vector2i = t + d
				if map.in_bounds(n) and water_d[n.y * w + n.x] == 255:
					var tr2: int = map.terrain_at(n)
					if tr2 == CityMapScript.SEA or tr2 == CityMapScript.RIVER:
						water_d[n.y * w + n.x] = step
						next2.append(n)
		wfront = next2
	var shore: Image = Image.create(w, h, false, Image.FORMAT_R8)
	for y in range(h):
		for x in range(w):
			var i: int = y * w + x
			var wd: int = int(water_d[i])
			shore.set_pixel(x, y, Color(0.0 if map.is_land(Vector2i(x, y)) or map.is_mountain(Vector2i(x, y)) else clampf(float(mini(wd, 16)) / 16.0, 0.0, 1.0), 0, 0))
			if land_d[i] == 0:
				continue
			var t: Vector2i = Vector2i(x, y)
			var near_rock: bool = false
			for dy in range(-3, 4):
				for dx in range(-3, 4):
					if map.is_mountain(t + Vector2i(dx, dy)):
						near_rock = true
			var on_river: bool = false
			for d in CityMapScript.DIRS:
				if map.terrain_at(t + d) == CityMapScript.RIVER:
					on_river = true
			# Sea cliffs: mountains at the water, and some stretches of the sea coast; rivers keep sandy banks.
			if near_rock or (not on_river and noise.get_noise_2d(float(x), float(y)) > 0.25):
				rocky[i] = 1
	return {"land_d": land_d, "water_d": water_d, "rocky": rocky, "shore": shore}


# Boulders in the surf under a rocky coast: low-poly stones on the water tiles next to it.
func _build_boulders(parent: Node3D, rocky: PackedByteArray, water_d: PackedByteArray) -> void:
	var w: int = map.width
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = map.world_seed + 11
	var xforms: Array[Transform3D] = []
	for y in range(map.height):
		for x in range(w):
			if water_d[y * w + x] != 1:
				continue
			var t: Vector2i = Vector2i(x, y)
			var by_rock: bool = false
			for d in CityMapScript.DIRS:
				var n: Vector2i = t + d
				if map.is_mountain(n) or (map.is_land(n) and rocky[n.y * w + n.x] == 1):
					by_rock = true
			if not by_rock or map.terrain_at(t) == CityMapScript.RIVER:
				continue
			for _k in range(rng.randi_range(2, 4)):
				var s: float = rng.randf_range(0.45, 1.3)
				var basis: Basis = Basis(Vector3.UP, rng.randf() * TAU).rotated(Vector3.RIGHT, rng.randf_range(-0.4, 0.4))
				basis = basis.scaled(Vector3(s * rng.randf_range(1.0, 1.6), s * rng.randf_range(0.6, 1.0), s))
				var p: Vector3 = tile_to_world(Vector2(t)) + Vector3(rng.randf_range(-0.8, 0.8), WATER_Y + 0.05, rng.randf_range(-0.8, 0.8))
				xforms.append(Transform3D(basis, p))
	if xforms.is_empty():
		return
	var stone_mesh: SphereMesh = SphereMesh.new()
	stone_mesh.radial_segments = 7
	stone_mesh.rings = 4
	var smat: StandardMaterial3D = StandardMaterial3D.new()
	smat.albedo_color = Color(0.46, 0.45, 0.42)
	smat.roughness = 0.95
	stone_mesh.material = smat
	var mm: MultiMesh = MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = stone_mesh
	mm.instance_count = xforms.size()
	for i in range(xforms.size()):
		mm.set_instance_transform(i, xforms[i])
	var mmi: MultiMeshInstance3D = MultiMeshInstance3D.new()
	mmi.multimesh = mm
	parent.add_child(mmi)


func _build_water(parent: Node3D) -> void:
	var cfg: Dictionary = _kit.visuals.get("water", {})
	var mat: ShaderMaterial = ShaderMaterial.new()
	mat.shader = WATER_SHADER
	var col: Array = cfg.get("color", [0.06, 0.16, 0.24])
	mat.set_shader_parameter("color", Color(float(col[0]), float(col[1]), float(col[2])))
	if _shore_tex != null:
		mat.set_shader_parameter("shore", _shore_tex)
		mat.set_shader_parameter("map_size", Vector2(float(map.width), float(map.height)) * TILE)
	var fnoise: FastNoiseLite = FastNoiseLite.new()
	fnoise.seed = 31
	fnoise.frequency = 0.03
	fnoise.fractal_octaves = 4
	var ftex: NoiseTexture2D = NoiseTexture2D.new()
	ftex.width = 256
	ftex.height = 256
	ftex.seamless = true
	ftex.noise = fnoise
	mat.set_shader_parameter("foam_noise", ftex)
	for i in range(2):
		var noise: FastNoiseLite = FastNoiseLite.new()
		noise.seed = 1927 + i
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
	plane.size = Vector2(float(map.width), float(map.height)) * TILE * 6.0 # the sea reaches the horizon
	plane.subdivide_width = 0
	plane.material = mat
	var mi: MeshInstance3D = MeshInstance3D.new()
	mi.mesh = plane
	mi.position.y = WATER_Y
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


# Woods: chunks of multimeshed trees; a chunk is rebuilt when a building or road clears a tile.
func _build_trees() -> void:
	for cy in range(ceili(float(map.height) / CHUNK)):
		for cx in range(ceili(float(map.width) / CHUNK)):
			_rebuild_tree_chunk(Vector2i(cx, cy))


# Flora of one chunk: mixed woods (pines, broadleaf, a few autumn crowns, undergrowth) on forest tiles;
# grass tufts, flower patches, bushes and the odd lone tree on open land. Grass and flowers fade out
# with distance (visibility range) so the whole map stays cheap.
const FLORA_KINDS: Dictionary = { # kind -> [grass_like, view range (0 = always)]
	"pine": [false, 0.0], "pine_tall": [false, 0.0], "broadleaf": [false, 0.0], "broadleaf_round": [false, 0.0],
	"bush": [false, 160.0], "flowers": [true, 80.0], "grass": [true, 80.0],
}


func _rebuild_tree_chunk(c: Vector2i) -> void:
	for mmi in _tree_chunks.get(c, []):
		(mmi as Node).queue_free()
	var cfg: Dictionary = _cfg()
	var chance: float = float(cfg.get("tree_chance", 0.85))
	var xfs: Dictionary = {}
	var tints: Dictionary = {}
	for k in FLORA_KINDS.keys():
		xfs[k] = [] as Array[Transform3D]
		tints[k] = [] as Array[Color]
	for y in range(c.y * CHUNK, mini(map.height, (c.y + 1) * CHUNK)):
		for x in range(c.x * CHUNK, mini(map.width, (c.x + 1) * CHUNK)):
			var t: Vector2i = Vector2i(x, y)
			if _tree_hidden.has(t) or map.is_road(t) or not map.is_land(t) or map.is_mountain(t):
				continue
			var h: int = absi((x * 92837111) ^ (y * 689287499))
			var r1: float = float(h % 1000) / 1000.0
			var r2: float = float((h >> 10) % 1000) / 1000.0
			var r3: float = float((h >> 20) % 1000) / 1000.0
			var centre: Vector3 = tile_to_world(Vector2(t))
			var off: Vector3 = Vector3(r2 - 0.5, 0, r3 - 0.5) * TILE * 0.6
			if map.forest_at(t):
				if r1 <= chance:
					var kind: String = "pine" if r2 < 0.5 else ("pine_tall" if r2 < 0.76 else ("broadleaf" if r2 < 0.9 else "broadleaf_round")) # mostly pines, few leafy crowns
					var tint: Color = Color(lerpf(0.88, 1.08, r3), lerpf(0.9, 1.08, r1), lerpf(0.85, 1.0, r2))
					if kind.begins_with("broadleaf") and r3 > 0.9: # a few crowns already turning
						tint = Color(1.7, 1.0, 0.45) if r1 > 0.5 else Color(1.45, 1.2, 0.5)
					_flora_put(xfs, tints, kind, centre + off, r1 * 360.0, lerpf(1.0, 1.55, r3), tint)
				if r3 < 0.35:
					_flora_put(xfs, tints, "bush", centre - off * 0.8, r2 * 360.0, lerpf(0.9, 1.4, r1), Color(1, 1, 1))
				if r2 > 0.4:
					_flora_put(xfs, tints, "grass", centre + Vector3(off.z, 0, -off.x), r3 * 360.0, 1.3, Color(0.85, 0.9, 0.85))
				continue
			if map.deposit_at(t) != "":
				continue
			if r1 < 0.6:
				_flora_put(xfs, tints, "grass", centre + off, r2 * 360.0, lerpf(1.1, 1.7, r3), Color(lerpf(0.9, 1.12, r3), lerpf(0.95, 1.08, r2), 0.9))
			if r1 > 0.82:
				_flora_put(xfs, tints, "grass", centre - off, r3 * 360.0, lerpf(1.0, 1.5, r2), Color(1.05, 1.0, 0.85))
			if r2 > 0.965:
				_flora_put(xfs, tints, "flowers", centre + Vector3(off.z, 0, off.x), r1 * 360.0, lerpf(1.2, 1.8, r3), Color(1, 1, 1))
			elif r2 < 0.025:
				_flora_put(xfs, tints, "bush", centre + off, r1 * 360.0, lerpf(1.0, 1.5, r3), Color(1, 1, 1))
			elif r3 > 0.988:
				_flora_put(xfs, tints, "broadleaf_round" if r1 > 0.8 else "pine", centre + off, r2 * 360.0, lerpf(1.0, 1.4, r1), Color(1, 1, 1))
	var list: Array = []
	for k2 in FLORA_KINDS.keys():
		var arr: Array[Transform3D] = xfs[k2]
		if arr.is_empty():
			continue
		var spec: Array = FLORA_KINDS[k2]
		var mmi2: MultiMeshInstance3D = _flora.instance(str(k2), arr, tints[k2], bool(spec[0]), float(spec[1]))
		add_child(mmi2)
		list.append(mmi2)
	_tree_chunks[c] = list


func _flora_put(xfs: Dictionary, tints: Dictionary, kind: String, pos: Vector3, yaw_deg: float, s: float, tint: Color) -> void:
	(xfs[kind] as Array[Transform3D]).append(Transform3D(Basis(Vector3.UP, deg_to_rad(yaw_deg)).scaled(Vector3.ONE * s), pos))
	(tints[kind] as Array[Color]).append(tint)


func _hide_trees_under(rect: Rect2i) -> void:
	var dirty: Dictionary = {}
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var t: Vector2i = Vector2i(x, y)
			if not _tree_hidden.has(t): # trees, bushes and grass all give way to the building
				_tree_hidden[t] = true
				dirty[Vector2i(x / CHUNK, y / CHUNK)] = true
	for c in dirty.keys():
		_rebuild_tree_chunk(c)


# Mountains: one solid relief mesh over every mountain tile (two vertices per tile side). Height
# grows with the distance to the foot (multi-source BFS), with noise for crags; the rim sinks to
# the ground, the high ground turns to bare rock and snow.
func _build_mountains(parent: Node3D) -> void:
	var w: int = map.width
	var hgt: int = map.height
	var depth: PackedFloat32Array = PackedFloat32Array()
	depth.resize(w * hgt)
	var queue: Array[int] = []
	var seen: PackedByteArray = PackedByteArray()
	seen.resize(w * hgt)
	for i in range(w * hgt):
		var t: Vector2i = Vector2i(i % w, i / w)
		if not map.is_mountain(t):
			depth[i] = -0.8
			continue
		for d in CityMapScript.DIRS:
			if not map.is_mountain(t + d):
				depth[i] = 1.0
				seen[i] = 1
				queue.append(i)
				break
	var head: int = 0
	while head < queue.size():
		var c: int = queue[head]
		head += 1
		var ct: Vector2i = Vector2i(c % w, c / w)
		for d2 in CityMapScript.DIRS:
			var n: Vector2i = ct + d2
			if map.is_mountain(n) and seen[n.y * w + n.x] == 0:
				seen[n.y * w + n.x] = 1
				depth[n.y * w + n.x] = depth[c] + 1.0
				queue.append(n.y * w + n.x)
	var noise: FastNoiseLite = FastNoiseLite.new()
	noise.seed = 4242
	noise.frequency = 0.09
	noise.fractal_octaves = 4
	var gw: int = w * 2 + 1 # vertex grid: corners and mid-points of every tile side
	var index_of: Dictionary = {}
	var verts: PackedVector3Array = PackedVector3Array()
	var cols: PackedColorArray = PackedColorArray()
	var idx: PackedInt32Array = PackedInt32Array()
	var mcfg: Dictionary = _cfg().get("mountain", {})
	var relief_k: float = float(mcfg.get("relief", 1.0))
	var rock: Color = Color(0.5, 0.5, 0.48) # the low ground between the cliff rocks
	var rock2: Color = Color(0.4, 0.4, 0.4)
	var foot: Color = Color(0.4, 0.46, 0.3)
	var snow: Color = Color(0.94, 0.95, 0.98)
	for ty in range(hgt):
		for tx in range(w):
			if not map.is_mountain(Vector2i(tx, ty)):
				continue
			for sy in range(2):
				for sx in range(2):
					var corners: Array[int] = []
					for k in [[0, 0], [1, 0], [1, 1], [0, 1]]:
						var gi: int = tx * 2 + sx + int(k[0])
						var gj: int = ty * 2 + sy + int(k[1])
						var key: int = gj * gw + gi
						if not index_of.has(key):
							index_of[key] = verts.size()
							var v: float = _vertex_depth(depth, w, hgt, gi, gj)
							var px: float = float(gi) * 0.5
							var py: float = float(gj) * 0.5
							var up: float = clampf(v, 0.0, 7.0)
							var crag: float = noise.get_noise_2d(px * 4.0, py * 4.0)
							var h: float = (pow(up, 0.85) * 1.7 + crag * 1.5 * minf(1.0, up)) * relief_k + (0.0 if up > 0.0 else -0.15)
							h = maxf(-0.15, h)
							verts.append(Vector3((px - float(w) * 0.5) * TILE, h, (py - float(hgt) * 0.5) * TILE))
							var col: Color = foot.lerp(rock, clampf(h / 3.0, 0.0, 1.0)).lerp(rock2, clampf(crag * 0.8 + 0.3, 0.0, 1.0) * clampf(h / 6.0, 0.0, 1.0))
							if h > 9.0:
								col = col.lerp(snow, clampf((h - 9.0) / 2.0, 0.0, 1.0))
							cols.append(col)
						corners.append(int(index_of[key]))
					idx.append_array(PackedInt32Array([corners[0], corners[1], corners[2], corners[0], corners[2], corners[3]]))
	if verts.is_empty():
		return
	var normals: PackedVector3Array = PackedVector3Array()
	normals.resize(verts.size())
	for f in range(0, idx.size(), 3):
		var a: Vector3 = verts[idx[f]]
		var b: Vector3 = verts[idx[f + 1]]
		var c2: Vector3 = verts[idx[f + 2]]
		var fn: Vector3 = (c2 - a).cross(b - a)
		normals[idx[f]] += fn
		normals[idx[f + 1]] += fn
		normals[idx[f + 2]] += fn
	for n2 in range(normals.size()):
		normals[n2] = normals[n2].normalized() if normals[n2].length_squared() > 0.0 else Vector3.UP
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh: ArrayMesh = ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true # the colours above are picked like the ground texture's, in sRGB
	mat.roughness = 1.0
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_set_material(0, mat)
	var mi: MeshInstance3D = MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	parent.add_child(mi)
	_mtn_depth = depth
	_mtn_cfg = mcfg
	_cliff_root = Node3D.new()
	parent.add_child(_cliff_root)
	_build_cliff_rocks(_cliff_root, depth, mcfg)


# The mountains themselves: stacked KayKit cliff rocks, taller towards the heart of the range; tall
# spires deep inside, snowy caps on the highest, boulders and pines on the foothills.
func _build_cliff_rocks(parent: Node3D, depth: PackedFloat32Array, mcfg: Dictionary) -> void:
	var w: int = map.width
	var kinds: Array[String] = ["mtn_wide_a", "mtn_wide_b", "mtn_tall_a", "mtn_tall_b", "boulder", "pine", "pine_tall"]
	var xfs: Dictionary = {}
	var tints: Dictionary = {}
	for k in kinds:
		xfs[k] = [] as Array[Transform3D]
		tints[k] = [] as Array[Color]
	var tint: Color = _col(mcfg.get("rock_tint", []), Color(1, 1, 1))
	var mouths: Array[Vector2i] = [] # tunnel ends: the rocks keep clear of the portals
	for v in map.road_list():
		var rt: Vector2i = Vector2i((v >> 3) % w, (v >> 3) / w)
		if map.is_mountain(rt):
			for dd in CityMapScript.DIRS:
				if map.is_road(rt + dd) and not map.is_mountain(rt + dd):
					mouths.append(rt)
	var snow_from: float = float(mcfg.get("snow_from", 99.0))
	for i in range(depth.size()):
		var d: float = depth[i]
		if d < 1.0:
			continue
		var t: Vector2i = Vector2i(i % w, i / w)
		var hsh: int = absi((t.x * 73856093) ^ (t.y * 19349663))
		var r1: float = float(hsh % 1000) / 1000.0
		var r2: float = float((hsh >> 10) % 1000) / 1000.0
		var r3: float = float((hsh >> 20) % 1000) / 1000.0
		if map.is_road(t): # a tunnel runs here: its portals stand at the ends instead
			continue
		var by_mouth: bool = false
		for mo in mouths:
			if maxi(absi(mo.x - t.x), absi(mo.y - t.y)) <= 2:
				by_mouth = true
				break
		if by_mouth:
			continue
		var yaw: float = r1 * TAU
		var grid: int = int(mcfg.get("grid", 1))
		var on_grid: bool = t.x % grid == 0 and t.y % grid == 0
		var centre: Vector3 = tile_to_world(Vector2(t)) + Vector3(r2 - 0.5, 0.0, r3 - 0.5) * TILE * (0.9 if on_grid else 0.5)
		if d < 2.0 and r1 < float(mcfg.get("foot_pines", 0.4)): # the foothills: pines and boulders
			var pk: String = "pine" if r2 < 0.6 else "pine_tall"
			(xfs[pk] as Array[Transform3D]).append(Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3.ONE * lerpf(0.9, 1.3, r3)), centre))
			(tints[pk] as Array[Color]).append(Color(0.9, 0.95, 0.9))
			continue
		if not on_grid and d >= 2.0: # inside the range the big rocks of the grid cover the tile
			continue
		var height: float = minf(float(mcfg.get("base", 1.6)) + float(mcfg.get("per_depth", 1.2)) * (d - 1.0), float(mcfg.get("max", 10.0)))
		height *= lerpf(0.8, 1.2, r3)
		var kind: String = "mtn_wide_a" if r2 < 0.5 else "mtn_wide_b"
		if d >= float(mcfg.get("spire_depth", 3)) and r1 < float(mcfg.get("spire_chance", 0.3)):
			kind = "mtn_tall_a" if r2 < 0.5 else "mtn_tall_b"
			height *= 1.25
		elif d < 2.0:
			if not on_grid:
				continue
			kind = "boulder"
			height = lerpf(1.2, 2.2, r2)
		var c: Color = tint * lerpf(0.9, 1.06, r1)
		if height > snow_from: # the highest crowns go pale: snow and frost
			c = c.lerp(Color(1.5, 1.5, 1.55), clampf((height - snow_from) / 3.0, 0.0, 0.7))
		(xfs[kind] as Array[Transform3D]).append(Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3.ONE * height), centre + Vector3(0, -0.25, 0)))
		(tints[kind] as Array[Color]).append(Color(c.r, c.g, c.b, 1.0))
	for k2 in kinds:
		if (xfs[k2] as Array).is_empty():
			continue
		parent.add_child(_flora.instance(k2, xfs[k2], tints[k2], false, 0.0))


# Mean depth of the tiles that touch grid point (gi, gj) on the half-tile grid.
static func _vertex_depth(depth: PackedFloat32Array, w: int, hgt: int, gi: int, gj: int) -> float:
	var x0: int = gi / 2 - 1 if gi % 2 == 0 else gi / 2
	var y0: int = gj / 2 - 1 if gj % 2 == 0 else gj / 2
	var sum: float = 0.0
	var n: int = 0
	for y in range(y0, gj / 2 + 1):
		for x in range(x0, gi / 2 + 1):
			if x >= 0 and y >= 0 and x < w and y < hgt:
				sum += depth[y * w + x]
				n += 1
	return sum / float(maxi(1, n))


func _build_deposit_stones(parent: Node3D) -> void:
	var by_kind: Dictionary = {}
	for y in range(map.height):
		for x in range(map.width):
			var dep: String = map.deposit_at(Vector2i(x, y))
			if dep == "":
				continue
			var h: int = absi((x * 92837111) ^ (y * 689287499))
			if h % 3 != 0:
				continue
			var pos: Vector3 = tile_to_world(Vector2(x, y)) + Vector3(float(h % 7) / 7.0 - 0.5, 0.12, float((h >> 5) % 7) / 7.0 - 0.5)
			if not by_kind.has(dep):
				by_kind[dep] = [] as Array[Transform3D]
			(by_kind[dep] as Array[Transform3D]).append(Transform3D(Basis(Vector3.UP, float(h % 90)), pos))
	for dep in by_kind.keys():
		var c: Color = _col(((data.regions.get("deposits", {}) as Dictionary).get(dep, {}) as Dictionary).get("color", []), Color.GRAY)
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.albedo_color = c.lightened(0.12)
		mat.roughness = 0.9
		var mesh: BoxMesh = BoxMesh.new()
		mesh.size = Vector3(0.7, 0.28, 0.5)
		mesh.material = mat
		var mm: MultiMesh = MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = mesh
		var xforms: Array[Transform3D] = by_kind[dep]
		mm.instance_count = xforms.size()
		for i in range(xforms.size()):
			mm.set_instance_transform(i, xforms[i])
		var mmi: MultiMeshInstance3D = MultiMeshInstance3D.new()
		mmi.multimesh = mm
		parent.add_child(mmi)
	_build_deposit_marks(parent)


# An icon with a name over every deposit field.
func _build_deposit_marks(parent: Node3D) -> void:
	_deposit_marks.clear()
	var seen: Dictionary = {}
	var disc: GradientTexture2D = GradientTexture2D.new()
	var grad: Gradient = Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.86, 0.9, 0.96, 1.0])
	grad.colors = PackedColorArray([Color("#132a30e8"), Color("#132a30e8"), Color("#f3cf87"), Color("#f3cf87"), Color(0, 0, 0, 0)])
	disc.gradient = grad
	disc.fill = GradientTexture2D.FILL_RADIAL
	disc.fill_from = Vector2(0.5, 0.5)
	disc.fill_to = Vector2(0.5, 0.0)
	disc.width = 96
	disc.height = 96
	for y in range(map.height):
		for x in range(map.width):
			var start: Vector2i = Vector2i(x, y)
			var kind: String = map.deposit_at(start)
			if kind == "" or seen.has(start):
				continue
			var field: Array[Vector2i] = [start]
			seen[start] = true
			var i: int = 0
			while i < field.size():
				for dy in range(-1, 2):
					for dx in range(-1, 2):
						var n: Vector2i = field[i] + Vector2i(dx, dy)
						if not seen.has(n) and map.deposit_at(n) == kind:
							seen[n] = true
							field.append(n)
				i += 1
			var mid: Vector2 = Vector2.ZERO
			for f in field:
				mid += Vector2(f)
			mid /= float(field.size())
			var dep: Dictionary = (data.regions.get("deposits", {}) as Dictionary).get(kind, {})
			var mark: Node3D = Node3D.new()
			mark.position = tile_to_world(mid) + Vector3(0, 1.2, 0)
			mark.set_meta("tile", Vector2i(mid.round()))
			mark.add_child(_mark_sprite(disc, 1.5, Color.WHITE, 1))
			mark.add_child(_mark_sprite(GlyphScript.icon_texture("res://assets/icons/good_%s.svg" % str(GlyphScript.DEPOSIT_ICONS.get(kind, kind))), 0.95, _col(dep.get("color", []), Color.GRAY).lightened(0.45), 2))
			var l: Label3D = Label3D.new()
			l.text = str(dep.get("name", kind))
			l.font_size = 40
			l.outline_size = 12
			l.pixel_size = 0.011
			l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
			l.no_depth_test = true
			l.render_priority = 3
			l.outline_render_priority = 2
			l.modulate = Color("#fff1d5")
			l.offset = Vector2(0, -95)
			mark.add_child(l)
			parent.add_child(mark)
			_deposit_marks.append(mark)


func _mark_sprite(tex: Texture2D, side: float, color: Color, order: int) -> Sprite3D:
	var s: Sprite3D = Sprite3D.new()
	s.texture = tex
	if tex != null:
		s.pixel_size = side / float(maxi(1, tex.get_width()))
	s.modulate = color
	s.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	s.no_depth_test = true
	s.shaded = false
	s.render_priority = order
	return s


func _build_labels(parent: Node3D) -> void:
	for i in range(map.district_count()):
		var l: Label3D = Label3D.new()
		l.text = map.district_names[i].to_upper()
		l.font_size = 260
		l.outline_size = 60
		l.pixel_size = 0.02
		l.modulate = Color(1.0, 0.93, 0.78, 0.55)
		l.outline_modulate = Color(0, 0, 0, 0.5)
		l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		l.position = tile_to_world(map.district_center(i)) + Vector3(0, 30, 0)
		parent.add_child(l)
		_labels.append(l)


func _build_cursors() -> void:
	_hover_box = _box(Vector3(TILE * 0.96, 0.06, TILE * 0.96), Color(1, 1, 1, 0.3))
	_hover_box.visible = false
	_select_box = _box(Vector3(TILE, 0.08, TILE), Color(1.0, 0.85, 0.3, 0.6))
	_select_box.visible = false
	_hover_box.layers = 3 # seen from the street and from the tunnels
	_select_box.layers = 3
	_ghost_mat = StandardMaterial3D.new()
	_ghost_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ghost_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ghost_mat.albedo_color = Color(0.3, 0.9, 0.4, 0.45)


func _box(size: Vector3, color: Color) -> MeshInstance3D:
	var mi: MeshInstance3D = MeshInstance3D.new()
	var mesh: BoxMesh = BoxMesh.new()
	mesh.size = size
	mi.mesh = mesh
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = color
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA if color.a < 1.0 else BaseMaterial3D.TRANSPARENCY_DISABLED
	mat.roughness = 0.9
	mi.material_override = mat
	add_child(mi)
	return mi


# A flat ring on the ground: radius in tiles, around a world position.
func _ring(center: Vector3, radius_tiles: float, color: Color, width: float) -> MeshInstance3D:
	var torus: TorusMesh = TorusMesh.new()
	var r: float = radius_tiles * TILE
	torus.inner_radius = maxf(0.1, r - width * 0.5)
	torus.outer_radius = r + width * 0.5
	torus.rings = 96
	torus.ring_segments = 4
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = color
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	torus.material = mat
	var mi: MeshInstance3D = MeshInstance3D.new()
	mi.mesh = torus
	mi.scale = Vector3(1.0, 0.04, 1.0)
	mi.position = center + Vector3(0, 0.15, 0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


# ---------------------------------------------------------------- snapshot

func perf_add(section: String, usec: int) -> void:
	if not _perf_on:
		return
	var row: Array = perf.get(section, [0, 0, 0])
	perf[section] = [int(row[0]) + usec, int(row[1]) + 1, maxi(int(row[2]), usec)]


func apply_snapshot(snap: Dictionary) -> void:
	if str(snap.get("mode", "city")) != "regions":
		return
	var t_all: int = Time.get_ticks_usec()
	_apply_snapshot(snap)
	perf_add("snapshot total", Time.get_ticks_usec() - t_all)


func _apply_snapshot(snap: Dictionary) -> void:
	if bool(snap.get("loading", false)):
		return # the old match is over
	if (ready_world or _building) and _net != null and int(_net.get("world_id")) != _world_id:
		_drop_world()
	if not ready_world:
		_waiting_snap = snap
		if _building:
			return
		_building = true
		var ticket: int = _build_ticket + 1
		if not await _build_world():
			if ticket == _build_ticket: # broken data, not a newer match
				_building = false
			return
		_building = false
		snap = _waiting_snap
		_waiting_snap = {}
	if not visible:
		_enter()
	snapshot = snap
	if _net != null:
		local_player_id = int(_net.get("local_player_id"))
	var rv: int = int(snap.get("road_version", 0))
	if rv != _road_version:
		var t_road: int = Time.get_ticks_usec()
		var list: PackedInt32Array = snap.get("roads", PackedInt32Array())
		map.apply_road_list(list, rv)
		_road_version = rv
		_rebuild_roads()
		perf_add("roads rebuild", Time.get_ticks_usec() - t_road)
	var t_b: int = Time.get_ticks_usec()
	halls.clear()
	plan_halls.clear()
	_buildings_by_tile.clear()
	_buildings_by_id.clear()
	var seen: Dictionary = {}
	for e_var in snap.get("buildings", []):
		var e: Dictionary = e_var
		var id: int = int(e["id"])
		_buildings_by_id[id] = e
		if str(e.get("layer", "")) == "basement":
			continue
		seen[id] = true
		var r: Rect2i = Rect2i(int(e["x"]), int(e["y"]), int(e.get("w", 1)), int(e.get("h", 1)))
		for ty in range(r.position.y, r.end.y):
			for tx in range(r.position.x, r.end.x):
				_buildings_by_tile[Vector2i(tx, ty)] = e
		if data.building_def(str(e["type"])).has("hall"):
			var hall: Dictionary = Regions.hall_entry(data, str(e["type"]), int(e["owner"]), int(e.get("level", 1)), r)
			plan_halls.append(hall)
			if not bool(e.get("blueprint", false)):
				halls.append(hall)
		var look: String = "%s/%d/%d/%s/%d,%d,%d" % [str(e["type"]), int(e.get("tier", 0)), int(e.get("level", 1)), str(e.get("blueprint", false)), int(e["x"]), int(e["y"]), int(e.get("rot", 0))]
		if _building_nodes.has(id) and str((_building_nodes[id] as Node3D).get_meta("look", "")) != look:
			(_building_nodes[id] as Node3D).queue_free()
			_building_nodes.erase(id)
		if not _building_nodes.has(id):
			var node: Node3D = _create_building_node(e)
			node.set_meta("look", look)
			_building_nodes[id] = node
			_hide_trees_under(r)
		_update_status(_building_nodes[id], e)
	for id_var in _building_nodes.keys():
		if not seen.has(id_var):
			(_building_nodes[id_var] as Node3D).queue_free()
			_building_nodes.erase(id_var)
	perf_add("buildings", Time.get_ticks_usec() - t_b)
	_refresh_road_plans()
	_refresh_under()
	_refresh_trucks(snap.get("trucks", []))
	_refresh_rings()
	if _police == null or not is_instance_valid(_police): # patrols, checks, searches and raids you can see
		_police = PoliceScript.new()
		add_child(_police)
		_police.setup(self, map, data, _kit)
	_police.apply(snap)
	if not _focused and local_player_id >= 0:
		var me: Dictionary = my_player()
		var hq: Dictionary = _buildings_by_id.get(int(me.get("hq_id", -1)), {})
		var at: Vector2i = map.start_tiles[local_player_id % map.start_tiles.size()]
		if not hq.is_empty():
			at = Vector2i(int(hq["x"]), int(hq["y"]))
		focus_tile(at)
		_focused = true
	if local_player_id >= 0 and not bool(my_player().get("has_town", true)) and mode != "found":
		set_mode("found", "town_hall")
	elif mode == "found" and bool(my_player().get("has_town", false)):
		set_mode("select", "")
	var t_hud: int = Time.get_ticks_usec()
	snapshot_applied.emit()
	perf_add("hud refresh", Time.get_ticks_usec() - t_hud)


func _enter() -> void:
	visible = true
	if _camera_rig != null:
		_saved_cam = {"max_zoom": _camera_rig.get("max_zoom"), "bmin": _camera_rig.get("bounds_min"), "bmax": _camera_rig.get("bounds_max")}
		_camera_rig.set("max_zoom", float(_cfg().get("max_zoom", 700.0)))
		var half: Vector2 = Vector2(float(map.width), float(map.height)) * TILE * 0.5
		_camera_rig.call("set_bounds", -half, half)
		var cam: Camera3D = _camera_rig.call("get_camera")
		if cam != null:
			cam.far = float(_cfg().get("camera_far", 2600.0))


func _leave() -> void:
	visible = false
	planning = false
	if _camera_rig != null and not _saved_cam.is_empty():
		_camera_rig.set("max_zoom", float(_saved_cam["max_zoom"]))
		_camera_rig.call("set_bounds", _saved_cam["bmin"], _saved_cam["bmax"])
		var cam: Camera3D = _camera_rig.call("get_camera")
		if cam != null:
			cam.far = 800.0
		_saved_cam = {}


func _on_connection_status(_text: String, connected: bool, _hosting: bool, _player_id: int) -> void:
	if not connected:
		if _building:
			_drop_world()
		_clear_match()
		_leave()


func _on_match_restarted() -> void:
	_clear_match()


func _clear_match() -> void:
	for n in _building_nodes.values():
		(n as Node3D).queue_free()
	for n2 in _truck_nodes.values():
		(n2 as Node3D).queue_free()
	_building_nodes.clear()
	_truck_nodes.clear()
	_truck_targets.clear()
	_truck_motion.clear()
	_buildings_by_id.clear()
	_buildings_by_tile.clear()
	halls.clear()
	plan_halls.clear()
	snapshot = {}
	_focused = false
	_under_by_tile.clear()
	if _under != null:
		_under.apply({}, {}, [], [])
	if underground:
		set_underground(false)
	_rings_key = ""
	_road_version = -1
	if ready_world:
		map.apply_road_list(PackedInt32Array(), 0)
		_rebuild_roads()
		for c in _rings_root.get_children():
			c.queue_free()
		set_mode("select", "")
		select_tile(Vector2i(-1, -1))


# One translucent blue for everything on paper; brighter while planning.
func _paper() -> StandardMaterial3D:
	if _plan_mat == null:
		_plan_mat = StandardMaterial3D.new()
		_plan_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_plan_mat.emission_enabled = true # lit, so roofs and walls read, and glowing a little at night
		_plan_mat.roughness = 0.9
	_plan_mat.albedo_color = Color(0.5, 0.78, 1.0, 0.85) if planning else Color(0.45, 0.7, 1.0, 0.45)
	_plan_mat.emission = Color(0.12, 0.3, 0.55) if planning else Color(0.08, 0.16, 0.3)
	return _plan_mat


# Planning mode: the world goes dim, the plans stand out, the land you can draw on is ringed.
func _show_planning() -> void:
	if not ready_world:
		return
	_paper()
	if _plan_tint == null or not is_instance_valid(_plan_tint):
		_plan_tint = CanvasLayer.new()
		_plan_tint.layer = 0 # over the world, under the panels
		var shade: ColorRect = ColorRect.new()
		shade.color = Color(0.02, 0.09, 0.2, 0.32)
		shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_plan_tint.add_child(shade)
		add_child(_plan_tint)
		shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_plan_tint.visible = planning and visible and not underground
	_rings_key = ""
	_refresh_rings()
	_refresh_plan_text()


func _refresh_road_plans() -> void:
	var list: PackedInt32Array = my_player().get("road_plans", PackedInt32Array())
	var key: int = hash(list)
	if key != _road_plan_key or _road_plan_mesh == null or not is_instance_valid(_road_plan_mesh):
		_road_plan_key = key
		road_plans.clear()
		for i in list:
			road_plans[Vector2i(i % map.width, floori(float(i) / float(map.width)))] = true
		if _road_plan_mesh == null or not is_instance_valid(_road_plan_mesh):
			var mesh: BoxMesh = BoxMesh.new()
			mesh.size = Vector3(TILE * 0.96, 0.07, TILE * 0.96)
			mesh.material = _paper()
			var mm: MultiMesh = MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = mesh
			_road_plan_mesh = MultiMeshInstance3D.new()
			_road_plan_mesh.multimesh = mm
			_road_plan_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(_road_plan_mesh)
		var m: MultiMesh = _road_plan_mesh.multimesh
		m.instance_count = road_plans.size()
		var n: int = 0
		for t in road_plans.keys():
			m.set_instance_transform(n, Transform3D(Basis.IDENTITY, tile_to_world(Vector2(t)) + Vector3(0, 0.09, 0)))
			n += 1
	if planning:
		_refresh_plan_text()


# Price of everything on paper and what is missing for it.
func _refresh_plan_text() -> void:
	plan_text = ""
	var money: int = 0
	var sum: Dictionary = {}
	var count: int = 0
	for e_var in _buildings_by_id.values():
		var e: Dictionary = e_var
		if int(e["owner"]) == local_player_id and bool(e.get("blueprint", false)):
			count += 1
			money += roundi(float(data.building_def(str(e["type"])).get("cost", 0)))
			_sum_into(sum, data.materials_of(str(e["type"])))
	for t in road_plans.keys():
		money += Regions.road_tile_cost(data, map, t)
		_sum_into(sum, {"brick": Regions.road_tile_bricks(data, map, t)})
	if count + road_plans.size() == 0:
		return
	var lack: Dictionary = {}
	var hall: Dictionary = my_hall()
	var have: Dictionary = region_goods(map.district_at(Vector2i(int(hall.get("x", 0)), int(hall.get("y", 0)))))
	for g in sum.keys():
		if int(sum[g]) > int(have.get(g, 0)):
			lack[g] = int(sum[g]) - int(have.get(g, 0))
	plan_text = "Проекты: зданий %d, дорог %d · вся стройка: %s" % [count, road_plans.size(), _bill(money, sum)]
	var short: String = _bill(maxi(0, money - int(my_player().get("money", 0))), lack)
	if short != "":
		plan_text += " · не хватает: " + short


func _create_building_node(e: Dictionary) -> Node3D:
	var type_id: String = str(e["type"])
	var rect: Rect2i = Rect2i(int(e["x"]), int(e["y"]), int(e.get("w", 1)), int(e.get("h", 1)))
	var root: Node3D = Node3D.new()
	root.position = rect_center(rect)
	add_child(root)
	var art: Node3D = _art(type_id, int(e.get("tier", 0)))
	art.rotation.y = KitScript.facing_rotation(CityMapScript.DIRS[clampi(int(e.get("rot", 0)), 0, 3)])
	if type_id == "town_hall":
		art.scale = Vector3.ONE * minf(1.0 + 0.04 * float(int(e.get("level", 1)) - 1), 1.1) # grows a little, stays on its plot
	root.add_child(art)
	if bool(e.get("blueprint", false)): # a plan on paper: translucent blue, no flag or kerb
		_apply_material(art, _paper())
		var tag: Label3D = Label3D.new()
		tag.name = "Status"
		tag.text = "проект"
		tag.font_size = 40
		tag.outline_size = 10
		tag.pixel_size = 0.01
		tag.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		tag.modulate = Color(0.6, 0.8, 1.0)
		tag.position = Vector3(0, float(art.get_meta("height", 1.0)) + 0.8, 0)
		root.add_child(tag)
		return root
	var owner_color: Color = PLAYER_COLORS[int(e["owner"]) % PLAYER_COLORS.size()]
	var roof_y: float = float(art.get_meta("height", 1.0))
	if data.building_def(type_id).has("hall"): # a flag over every town hall, seen from far away
		var pole: MeshInstance3D = MeshInstance3D.new()
		var pm: BoxMesh = BoxMesh.new()
		pm.size = Vector3(0.08, 2.4, 0.08)
		pole.mesh = pm
		pole.position = Vector3(0, roof_y + 1.2, 0)
		root.add_child(pole)
		var flag: MeshInstance3D = MeshInstance3D.new()
		var fm: BoxMesh = BoxMesh.new()
		fm.size = Vector3(0.9, 0.55, 0.04)
		flag.mesh = fm
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.albedo_color = owner_color
		mat.emission_enabled = true
		mat.emission = owner_color * 0.4
		flag.material_override = mat
		flag.position = Vector3(0.47, roof_y + 2.1, 0)
		root.add_child(flag)
	else: # a thin kerb in the owner's colour
		var kerb: MeshInstance3D = MeshInstance3D.new()
		var km: BoxMesh = BoxMesh.new()
		km.size = Vector3(TILE * float(rect.size.x) - 0.1, 0.05, TILE * float(rect.size.y) - 0.1)
		kerb.mesh = km
		var kmat: StandardMaterial3D = StandardMaterial3D.new()
		kmat.albedo_color = owner_color.darkened(0.2)
		kerb.material_override = kmat
		kerb.position.y = 0.01
		root.add_child(kerb)
	var icon: Label3D = Label3D.new()
	icon.name = "Status"
	icon.font_size = 44
	icon.outline_size = 10
	icon.pixel_size = 0.01
	icon.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	icon.no_depth_test = true
	icon.position = Vector3(0, roof_y + 1.2, 0)
	icon.visible = false
	root.add_child(icon)
	return root


func _art(type_id: String, tier: int) -> Node3D:
	if bool(data.building_def(type_id).get("house", false)):
		var looks: Array = _kit.visuals.get("region_houses", [])
		if not looks.is_empty():
			return _kit.build_spec(looks[clampi(tier, 0, looks.size() - 1)])
	if not _kit.building_spec(type_id).is_empty():
		return _kit.build_building(type_id)
	# No art yet: a plain block in the building's colour.
	var holder: Node3D = Node3D.new()
	var def: Dictionary = data.building_def(type_id)
	var size: Vector2i = data.building_size(type_id)
	var h: float = float(def.get("height", 1.0))
	var mi: MeshInstance3D = MeshInstance3D.new()
	var m: BoxMesh = BoxMesh.new()
	m.size = Vector3(float(size.x) * TILE * 0.85, h, float(size.y) * TILE * 0.85)
	mi.mesh = m
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = _col(def.get("color", []), Color.GRAY)
	mi.material_override = mat
	mi.position.y = h * 0.5
	holder.add_child(mi)
	holder.set_meta("height", h)
	return holder


const STATUS_WORDS: Dictionary = {
	"riot": "БУНТ", "no_market": "нет рынка", "no_workers": "нет рук", "no_input": "нет сырья",
	"output_full": "склад полон", "paused": "пауза", "sealed": "опечатано",
}


func _update_status(node: Node3D, e: Dictionary) -> void:
	var icon: Label3D = node.get_node_or_null("Status") as Label3D
	if icon == null:
		return
	var status: String = str(e.get("status", "ok"))
	icon.visible = e.has("status") and STATUS_WORDS.has(status)
	if icon.visible:
		icon.text = str(STATUS_WORDS[status])
		icon.modulate = Color(1.0, 0.4, 0.3) if status in ["riot", "no_market", "no_workers"] else Color(1.0, 0.8, 0.4)


func _refresh_trucks(list: Array) -> void:
	var seen: Dictionary = {}
	for t_var in list:
		var t: Dictionary = t_var
		var id: int = int(t["id"])
		seen[id] = true
		var target: Vector3 = _truck_spot(t)
		if not _truck_nodes.has(id):
			var node: Node3D = _kit.vehicle(_kit.visuals.get("truck", {}))
			var crate: MeshInstance3D = MeshInstance3D.new()
			var cm: BoxMesh = BoxMesh.new()
			cm.size = Vector3(0.36, 0.2, 0.3)
			crate.mesh = cm
			var mat: StandardMaterial3D = StandardMaterial3D.new()
			mat.albedo_color = PLAYER_COLORS[int(t["owner"]) % PLAYER_COLORS.size()]
			crate.material_override = mat
			crate.position = Vector3(0, float(node.get_meta("height", 0.5)) * 0.62, -0.12) # on the flatbed: whose load it is
			node.add_child(crate)
			add_child(node)
			node.position = target
			_truck_nodes[id] = node
			var cfg_t: Dictionary = _kit.visuals.get("truck", {})
			var motion: RefCounted = VehicleMotionScript.new(node, float(cfg_t.get("lane_offset", 0.38)) * TILE * 0.6)
			motion.call("place", target)
			_truck_motion[id] = motion
		else:
			(_truck_motion[id] as RefCounted).call("push", target)
		_truck_targets[id] = target
	for id_var in _truck_nodes.keys():
		if not seen.has(id_var):
			(_truck_nodes[id_var] as Node3D).queue_free()
			_truck_nodes.erase(id_var)
			_truck_targets.erase(id_var)
			_truck_motion.erase(id_var)


# Where a truck stands: on its tile, or, while it waits inside a building with no road yet (a fresh town
# hall), in the yard in front of the door, side by side.
func _truck_spot(t: Dictionary) -> Vector3:
	var tile: Vector2i = Vector2i(int(t["x"]), int(t["y"]))
	var e: Dictionary = _buildings_by_tile.get(tile, {})
	if e.is_empty() or map.is_road(tile):
		return tile_to_world(Vector2(float(t["x"]), float(t["y"])))
	var r: Rect2i = Rect2i(int(e["x"]), int(e["y"]), int(e.get("w", 1)), int(e.get("h", 1)))
	var dir: Vector2i = CityMapScript.DIRS[clampi(int(e.get("rot", 0)), 0, 3)]
	var half: float = TILE * 0.5 * float(r.size.y if dir.y != 0 else r.size.x)
	var front: Vector3 = Vector3(float(dir.x), 0.0, float(dir.y))
	var side: Vector3 = Vector3(-front.z, 0.0, front.x)
	var slot: float = float(int(t["id"]) % 3) - 1.0
	return rect_center(r) + front * (half + TILE * 0.45) + side * slot * TILE * 0.55


func _rebuild_roads() -> void:
	for c in _roads_root.get_children():
		c.queue_free()
	var pieces: Dictionary = _kit.visuals.get("roads", {})
	var by_piece: Dictionary = {}
	var s: float = _kit.kit_scale()
	var bridge_xf: Array[Transform3D] = []
	var list: PackedInt32Array = map.road_list()
	var dirty: Dictionary = {}
	var portals: Array[Transform3D] = []
	var tunnel_tiles: int = 0
	for v in list:
		var idx: int = v >> 3
		var t: Vector2i = Vector2i(idx % map.width, idx / map.width)
		if not _tree_hidden.has(t): # roads clear flora of every kind
			_tree_hidden[t] = true
			dirty[Vector2i(t.x / CHUNK, t.y / CHUNK)] = true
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
		var base: int = int({"straight": 10, "end": 2, "bend": 12, "t": 14, "cross": 15, "single": 0}[kind])
		var turns: int = 0
		while turns < 4 and base != mask and kind != "single" and kind != "cross":
			base = _rotate_mask(base)
			turns += 1
		if map.is_mountain(t): # a tunnel: no road surface inside the rock, portals at the mouths
			tunnel_tiles += 1
			for i2 in range(4):
				var out_t: Vector2i = t + CityMapScript.DIRS[i2]
				if map.is_road(out_t) and not map.is_mountain(out_t):
					var dir: Vector3 = Vector3(float(CityMapScript.DIRS[i2].x), 0.0, float(CityMapScript.DIRS[i2].y))
					portals.append(Transform3D(Basis(Vector3.UP, atan2(dir.x, dir.z) + PI).scaled(Vector3.ONE * TILE * 1.1), tile_to_world(Vector2(t)) + dir * TILE * 0.3))
			continue
		var model: String = str(pieces.get(kind, "roads/road-square"))
		if not by_piece.has(model):
			by_piece[model] = [] as Array[Transform3D]
		(by_piece[model] as Array[Transform3D]).append(Transform3D(Basis(Vector3.UP, float(turns) * PI * 0.5).scaled(Vector3.ONE * s), tile_to_world(Vector2(t)) + Vector3(0, 0.01, 0)))
		if map.is_bridge(t):
			bridge_xf.append(Transform3D(Basis.IDENTITY, tile_to_world(Vector2(t)) + Vector3(0, -0.2, 0)))
	for model in by_piece.keys():
		_kit.add_multimesh(_roads_root, str(model), by_piece[model])
	if not bridge_xf.is_empty():
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.albedo_color = Color(0.4, 0.33, 0.25)
		var mesh: BoxMesh = BoxMesh.new()
		mesh.size = Vector3(TILE, 0.4, TILE)
		mesh.material = mat
		var mm: MultiMesh = MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = mesh
		mm.instance_count = bridge_xf.size()
		for i in range(bridge_xf.size()):
			mm.set_instance_transform(i, bridge_xf[i])
		var mmi: MultiMeshInstance3D = MultiMeshInstance3D.new()
		mmi.multimesh = mm
		_roads_root.add_child(mmi)
	for c2 in dirty.keys():
		_rebuild_tree_chunk(c2)
	for xf in portals:
		var portal: Node3D = _kit.instance("res://assets/period/v2/tunnel_portal.tscn")
		portal.transform = xf
		_roads_root.add_child(portal)
	if _cliff_root != null and int(_cliff_root.get_meta("tunnels", 0)) != tunnel_tiles:
		_cliff_root.set_meta("tunnels", tunnel_tiles)
		for c3 in _cliff_root.get_children():
			c3.queue_free()
		_build_cliff_rocks(_cliff_root, _mtn_depth, _mtn_cfg) # rocks step aside for the tunnel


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


# Radii are shown only while building (every town hall's rings and your services' reach) or for the
# selected building that has one (a town hall, a market...). Otherwise the ground stays clean.
func _refresh_rings() -> void:
	var sel: Dictionary = building_at(selected_tile) if map != null and map.in_bounds(selected_tile) else {}
	var building: bool = planning or mode in ["build", "found", "road", "stamp"]
	var shown: Array = plan_halls if planning else halls
	var key: String = "%s|%s|%s" % [str(shown) + str(planning), mode if building else "", str(sel.get("id", -1)) + str(sel.get("level", 0))]
	if key == _rings_key:
		return
	_rings_key = key
	for c in _rings_root.get_children():
		c.queue_free()
	var cfg: Dictionary = _cfg()
	var c_in: Color = _col(cfg.get("ring_inner", []), Color(1, 0.85, 0.45, 0.85))
	var c_out: Color = _col(cfg.get("ring_outer", []), Color(0.95, 0.9, 0.75, 0.45))
	var c_svc: Color = Color(0.55, 0.85, 1.0, 0.7)
	if building:
		for h_var in shown:
			var h: Dictionary = h_var
			var center: Vector3 = tile_to_world(Vector2(float(h["cx"]), float(h["cy"])))
			if int(h["owner"]) == local_player_id:
				_rings_root.add_child(_ring(center, float(h["r_in"]), c_in, 0.35))
				_rings_root.add_child(_ring(center, float(h["r_out"]), c_out, 0.3))
			else:
				var pc: Color = PLAYER_COLORS[int(h["owner"]) % PLAYER_COLORS.size()]
				_rings_root.add_child(_ring(center, float(h["r_out"]), Color(pc, 0.6), 0.4))
		if mode == "build" and (bool(data.building_def(build_type).get("house", false)) or data.building_def(build_type).has("service")):
			for e_var in _buildings_by_id.values(): # where houses will be served
				var e: Dictionary = e_var
				var svc: Dictionary = data.building_def(str(e["type"])).get("service", {})
				if int(e["owner"]) == local_player_id and not svc.is_empty():
					_rings_root.add_child(_ring(rect_center(Rect2i(int(e["x"]), int(e["y"]), int(e.get("w", 1)), int(e.get("h", 1)))), float(svc.get("radius", 6)), Color(c_svc, 0.45), 0.25))
		return
	if sel.is_empty():
		return
	var def: Dictionary = data.building_def(str(sel["type"]))
	var rect: Rect2i = Rect2i(int(sel["x"]), int(sel["y"]), int(sel.get("w", 1)), int(sel.get("h", 1)))
	if def.has("hall"):
		var r: Vector2 = Regions.hall_radii(data, str(sel["type"]), int(sel.get("level", 1)))
		var own: bool = int(sel["owner"]) == local_player_id
		var pc2: Color = PLAYER_COLORS[int(sel["owner"]) % PLAYER_COLORS.size()]
		_rings_root.add_child(_ring(rect_center(rect), r.x, c_in if own else Color(pc2, 0.5), 0.35))
		_rings_root.add_child(_ring(rect_center(rect), r.y, c_out if own else Color(pc2, 0.7), 0.3))
	elif def.has("service"):
		_rings_root.add_child(_ring(rect_center(rect), float((def["service"] as Dictionary).get("radius", 6)), c_svc, 0.3))


# ---------------------------------------------------------------- per frame

func _process(delta: float) -> void:
	if not is_active():
		return
	if _perf_on:
		perf_add("frame", roundi(delta * 1000000.0))
		_perf_t += delta
		if _perf_t >= 5.0:
			_perf_t = 0.0
			var line: PackedStringArray = ["PERF fps %d" % Engine.get_frames_per_second()]
			for k in perf.keys():
				var r: Array = perf[k]
				line.append("%s: n=%d avg=%.1fms max=%.1fms" % [k, int(r[1]), float(r[0]) / maxf(1.0, float(r[1])) / 1000.0, float(r[2]) / 1000.0])
			print(" | ".join(line))
			perf.clear()
	if not _ui_blocked:
		if not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and (_drag_start.x >= 0 or _grab_id >= 0): # let go over a panel
			_cancel_drag()
		if _road_start.x >= 0 and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			_road_start = Vector2i(-1, -1)
			_show_road_preview([])
		if _dig_start.x >= 0 and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			_dig_start = Vector2i(-1, -1)
		if get_viewport().gui_get_hovered_control() == null:
			_update_hover(_mouse())
		elif hovered_tile.x >= 0:
			_clear_hover()
		_maybe_grab()
	_follow_truck()
	var truck_speed: float = float(_kit.visuals.get("truck", {}).get("speed_tiles_per_sec", 2.5)) * TILE
	for motion in _truck_motion.values(): # even speed along the road, right lane, wheels and body
		(motion as RefCounted).call("update", delta, truck_speed)
	var zoom: float = float(_camera_rig.get("_current_zoom")) if _camera_rig != null else 100.0
	for l in _labels:
		l.visible = zoom > 140.0
	for m in _deposit_marks: # about the same size on the screen from near and far
		m.visible = zoom < 420.0 and not underground and not _buildings_by_tile.has(m.get_meta("tile"))
		m.scale = Vector3.ONE * clampf(zoom / 45.0, 1.0, 5.0)


func _mouse() -> Vector2:
	return test_mouse if test_mouse.is_finite() else get_viewport().get_mouse_position()


func _clear_hover() -> void:
	hovered_tile = Vector2i(-1, -1)
	hover_block_reason = ""
	hover_cost = 0
	_hover_box.visible = false
	if _ghost != null:
		_ghost.visible = false
	if _ghost_ring != null:
		_ghost_ring.visible = false
	if _under != null:
		_under.hide_cursors()


func _update_hover(mouse: Vector2) -> void:
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null:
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
	_hover_point = origin + dir * t
	_hover_box.visible = mode in ["select", "demolish", "road", "copy", "upgrade", "crate", "route"] or (mode == "move" and move_id < 0)
	_hover_box.position = tile_to_world(Vector2(tile)) + Vector3(0, pick_y() + 0.08, 0)
	hover_block_reason = ""
	hover_cost = 0
	if underground:
		_update_under_cursor(tile)
		return
	if _drag_start.x >= 0:
		_preview_drag(tile)
		return
	match mode:
		"crate":
			var cb2: Dictionary = building_at(tile)
			if cb2.is_empty() or int(cb2["owner"]) == local_player_id or bool(cb2.get("blueprint", false)):
				hover_block_reason = "кликните по зданию соперника"
			else:
				var cfg: Dictionary = data.reg_dict("crate")
				var me2: Dictionary = my_player()
				if int(me2.get("crate_sec", 0)) > 0:
					hover_block_reason = "следующий ящик через %d с" % int(me2.get("crate_sec", 0))
				elif int(me2.get("dirty", 0)) < int(cfg.get("cost", 300)):
					hover_block_reason = "нужно $%d грязными" % int(cfg.get("cost", 300))
		"route":
			var rb: Dictionary = building_at(tile)
			if rb.is_empty() or int(rb["owner"]) != local_player_id or not bool(data.building_def(str(rb["type"])).get("storage_all", false)):
				hover_block_reason = "кликните по своей ратуше или мини-ратуше в другом регионе"
			elif int(rb.get("pool", -1)) == int((_buildings_by_id.get(route_src, {}) as Dictionary).get("pool", -2)):
				hover_block_reason = "у них уже общее хранилище"
			elif int(rb["id"]) == route_src:
				hover_block_reason = "это склад, откуда везут"
		"build", "found":
			var type_id: String = build_type
			var rot: int = build_rot
			if rot < 0:
				rot = _auto_rotation(type_id, tile)
				if rot < 0:
					rot = maxi(0, hover_rot)
			if mode == "found":
				rot = 0
			hover_rot = rot
			hover_block_reason = found_reason(tile) if mode == "found" else build_reason(type_id, tile, rot)
			hover_cost = roundi(float(data.building_def(type_id).get("cost", 0)))
			_ensure_ghost(type_id)
			var rect: Rect2i = map.footprint(tile, data.building_size(type_id), rot)
			_ghost.visible = true
			_ghost.position = rect_center(rect) + Vector3(0, 0.02, 0)
			_ghost.rotation.y = KitScript.facing_rotation(CityMapScript.DIRS[rot])
			_ghost_mat.albedo_color = (Color(0.45, 0.7, 1.0, 0.5) if planning and mode == "build" else Color(0.3, 0.9, 0.4, 0.5)) if hover_block_reason == "" else Color(0.95, 0.25, 0.2, 0.5)
			_update_ghost_ring(type_id, rect)
		"move":
			if move_id < 0:
				var pick: Dictionary = building_at(tile)
				hover_block_reason = "" if not pick.is_empty() and int(pick["owner"]) == local_player_id and not data.building_def(str(pick["type"])).has("hall") else "кликните по своему зданию (кроме ратуши)"
			else:
				var mb: Dictionary = _buildings_by_id.get(move_id, {})
				if mb.is_empty():
					set_mode("select", "")
					return
				var mtype: String = str(mb["type"])
				var mrot: int = build_rot if build_rot >= 0 else int(mb.get("rot", 0))
				hover_rot = mrot
				tile += _grab_offset
				hover_block_reason = move_reason(mb, tile, mrot)
				_ensure_ghost(mtype)
				var mrect: Rect2i = map.footprint(tile, data.building_size(mtype), mrot)
				_ghost.visible = true
				_ghost.position = rect_center(mrect) + Vector3(0, 0.02, 0)
				_ghost.rotation.y = KitScript.facing_rotation(CityMapScript.DIRS[mrot])
				_ghost_mat.albedo_color = Color(0.95, 0.8, 0.35, 0.5) if hover_block_reason == "" else Color(0.95, 0.25, 0.2, 0.5)
		"copy":
			var cb: Dictionary = building_at(tile)
			hover_block_reason = "" if not cb.is_empty() and int(cb["owner"]) == local_player_id and bool(data.building_def(str(cb["type"])).get("buildable", true)) else "кликните по своему зданию, чтобы строить такое же"
		"upgrade":
			var ub: Dictionary = building_at(tile)
			if not ub.is_empty() and int(ub["owner"]) == local_player_id and bool(ub.get("blueprint", false)):
				hover_block_reason = ""
			elif ub.is_empty() or int(ub["owner"]) != local_player_id or not ub.has("upgrade_block"):
				hover_block_reason = "кликните по своему дому, ратуше или проекту"
			else:
				hover_block_reason = str(ub.get("upgrade_block", ""))
		"road":
			if _road_start.x >= 0:
				var path: Array[Vector2i] = Regions.road_path(_road_start, tile)
				hover_cost = 0
				hover_bricks = 0
				var fine: Array[Vector2i] = []
				for p in path:
					if map.is_road(p):
						continue
					var why: String = Regions.road_tile_reason(map, p)
					if why == "" and _buildings_by_tile.has(p):
						why = "на пути здание"
					if why != "":
						hover_block_reason = why
						break
					hover_cost += Regions.road_tile_cost(data, map, p)
					hover_bricks += Regions.road_tile_bricks(data, map, p)
					fine.append(p)
				_show_road_preview(fine)
			else:
				hover_block_reason = Regions.road_tile_reason(map, tile)
				if hover_block_reason == "" and _buildings_by_tile.has(tile):
					hover_block_reason = "здесь здание"
				hover_cost = Regions.road_tile_cost(data, map, tile) if hover_block_reason == "" else 0
				hover_bricks = Regions.road_tile_bricks(data, map, tile) if hover_block_reason == "" else 0
		"stamp":
			_preview_stamp(tile)


func _ensure_ghost(type_id: String) -> void:
	if _ghost != null and _ghost_type == type_id:
		return
	if _ghost != null:
		_ghost.queue_free()
	_ghost = _art(type_id, 0)
	_ghost_type = type_id
	_apply_material(_ghost, _ghost_mat)
	add_child(_ghost)


func _update_ghost_ring(type_id: String, rect: Rect2i) -> void:
	if _ghost_ring != null:
		_ghost_ring.queue_free()
		_ghost_ring = null
	var def: Dictionary = data.building_def(type_id)
	if not def.has("hall") and not def.has("service"):
		return
	_ghost_ring = Node3D.new()
	add_child(_ghost_ring)
	var c: Vector3 = rect_center(rect)
	if def.has("hall"):
		var r: Vector2 = Regions.hall_radii(data, type_id, 1)
		_ghost_ring.add_child(_ring(c, r.x, Color(1, 0.85, 0.45, 0.8), 0.35))
		_ghost_ring.add_child(_ring(c, r.y, Color(0.95, 0.9, 0.75, 0.55), 0.3))
	else:
		_ghost_ring.add_child(_ring(c, float((def["service"] as Dictionary).get("radius", 6)), Color(0.55, 0.85, 1.0, 0.7), 0.3))


static func _apply_material(n: Node, mat: Material) -> void:
	if n is GeometryInstance3D:
		(n as GeometryInstance3D).material_override = mat
		(n as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for c in n.get_children():
		_apply_material(c, mat)


func _show_road_preview(tiles: Array[Vector2i]) -> void:
	if _road_preview == null:
		var mesh: BoxMesh = BoxMesh.new()
		mesh.size = Vector3(TILE * 0.9, 0.08, TILE * 0.9)
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.albedo_color = Color(0.95, 0.85, 0.5, 0.6)
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mesh.material = mat
		var mm: MultiMesh = MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = mesh
		_road_preview = MultiMeshInstance3D.new()
		_road_preview.multimesh = mm
		add_child(_road_preview)
	var mm2: MultiMesh = _road_preview.multimesh
	mm2.instance_count = tiles.size()
	for i in range(tiles.size()):
		mm2.set_instance_transform(i, Transform3D(Basis.IDENTITY, tile_to_world(Vector2(tiles[i])) + Vector3(0, 0.1, 0)))


# ---------------------------------------------------------------- rules on the snapshot (mirror of the sim)

func _auto_rotation(type_id: String, tile: Vector2i) -> int:
	for rot in range(4):
		if map.front_access(map.footprint(tile, data.building_size(type_id), rot), rot).x >= 0:
			if build_reason(type_id, tile, rot) == "":
				return rot
	for rot2 in range(4):
		if map.front_access(map.footprint(tile, data.building_size(type_id), rot2), rot2).x >= 0:
			return rot2
	for rot3 in range(4): # the road runs past a side: that will do
		if map.any_access(map.footprint(tile, data.building_size(type_id), rot3), rot3).x >= 0:
			return rot3
	return -1


func found_reason(tile: Vector2i) -> String:
	var reason: String = Regions.found_reason(map, data, halls, local_player_id, tile)
	if reason != "":
		return reason
	var rect: Rect2i = map.footprint(tile, data.building_size("town_hall"), 0)
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			if _buildings_by_tile.has(Vector2i(x, y)):
				return "участок занят"
	return ""


# Mirror of Regions.move_reason on the snapshot: the building's own tiles count as free.
func move_reason(b: Dictionary, anchor: Vector2i, rot: int) -> String:
	var type_id: String = str(b["type"])
	var rect: Rect2i = map.footprint(anchor, data.building_size(type_id), rot)
	var reason: String = Regions.site_reason(map, data, plan_halls if bool(b.get("blueprint", false)) else halls, local_player_id, type_id, rect, rot, bool(b.get("blueprint", false)))
	if reason != "":
		return reason
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var other: Dictionary = _buildings_by_tile.get(Vector2i(x, y), {})
			if not other.is_empty() and int(other["id"]) != int(b["id"]):
				return "участок занят"
	return ""


func rotate_build() -> void:
	if mode == "build" or (mode == "move" and move_id >= 0):
		build_rot = (hover_rot + 1) % 4
		get_tree().call_group("game_audio", "play_cue", "ui.toggle")


func blueprint_count() -> int:
	var n: int = 0
	for e_var in _buildings_by_id.values():
		if int((e_var as Dictionary)["owner"]) == local_player_id and bool((e_var as Dictionary).get("blueprint", false)):
			n += 1
	return n


func build_reason(type_id: String, tile: Vector2i, rot: int) -> String:
	var def: Dictionary = data.building_def(type_id)
	var need: int = int(def.get("unlock_tier", 1))
	if need > unlocked_tier():
		return "откроется, когда у вас будет дом жителей «%s»" % str(data.region_tier(need - 1).get("name", ""))
	if not Regions.has_town(halls, local_player_id):
		return "сначала основайте город"
	var rect: Rect2i = map.footprint(tile, data.building_size(type_id), rot)
	var reason: String = Regions.site_reason(map, data, plan_halls if planning else halls, local_player_id, type_id, rect, rot, planning)
	if reason != "":
		return reason
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			if _buildings_by_tile.has(Vector2i(x, y)):
				return "участок занят"
	if planning: # a blueprint is free: money, materials and roads are asked for when it is built
		for y2 in range(rect.position.y, rect.end.y):
			for x2 in range(rect.position.x, rect.end.x):
				if road_plans.has(Vector2i(x2, y2)):
					return "здесь проект дороги"
		return ""
	var me: Dictionary = my_player()
	if int(me.get("money", 0)) < roundi(float(def.get("cost", 0))):
		return "не хватает денег"
	return materials_reason(Regions.pay_region(map, data, halls, local_player_id, type_id, tile), data.materials_of(type_id))


func materials_reason(region: int, materials: Dictionary) -> String:
	var have: Dictionary = region_goods(region)
	var short: PackedStringArray = []
	for g in materials.keys():
		var n: int = roundi(float(materials[g]))
		if int(have.get(g, 0)) < n:
			short.append("%s %d/%d" % [good_name(str(g)).to_lower(), int(have.get(g, 0)), n])
	return "" if short.is_empty() else "не хватает в хранилище: " + ", ".join(short)


func unlocked_tier() -> int:
	var best: int = 1
	for e_var in _buildings_by_id.values():
		var e: Dictionary = e_var
		if int(e["owner"]) == local_player_id and e.has("tier"):
			best = maxi(best, int(e["tier"]) + 1)
	return best


# ---------------------------------------------------------------- input

func set_ui_blocked(blocked: bool) -> void:
	_ui_blocked = blocked
	if is_active() and _camera_rig != null:
		_camera_rig.call("set_ui_blocked", blocked)
	if blocked:
		_road_start = Vector2i(-1, -1)
		if ready_world:
			_show_road_preview([])
			_clear_hover()


# The right button drops a frame wherever the mouse is, over a panel too.
func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.is_pressed() and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_RIGHT:
		if is_active() and (_drag_start.x >= 0 or _road_start.x >= 0 or _dig_start.x >= 0 or _grab_drag):
			_rmb_cancelled = true # letting go of the right button must not leave the tool as well
			_cancel_drag()
			get_viewport().set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if not is_active() or _ui_blocked or snapshot.is_empty():
		return
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_update_hover(mb.position)
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			if mode == "road" and map.in_bounds(hovered_tile):
				_road_start = hovered_tile
			elif not underground and mode in ["build", "demolish", "upgrade", "copy"] and map.in_bounds(hovered_tile):
				if Time.get_ticks_msec() >= _click_guard_ms:
					_drag_start = hovered_tile
					_drag_rot = hover_rot
					_preview_drag(hovered_tile)
			elif underground and mode == "dig" and map.in_bounds(hovered_tile):
				_dig_start = hovered_tile # drag out a tunnel, release to dig
			else:
				_on_left_click()
		elif mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed and (_drag_start.x >= 0 or _grab_drag) and get_viewport().gui_get_hovered_control() != null:
			_cancel_drag() # let go over a panel: nothing happens
		elif mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed and _drag_start.x >= 0:
			_finish_drag()
		elif mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed and _grab_id >= 0:
			_drop_grabbed()
		elif mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed and _dig_start.x >= 0:
			if map.in_bounds(hovered_tile) and dig_preview_cost > 0:
				_send("dig", {"x": _dig_start.x, "y": _dig_start.y, "x2": hovered_tile.x, "y2": hovered_tile.y})
			_dig_start = Vector2i(-1, -1)
			if _under != null:
				_under.hide_cursors()
		elif mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed and _road_start.x >= 0:
			if map.in_bounds(hovered_tile) and hover_cost > 0:
				_send("build_road", {"x": _road_start.x, "y": _road_start.y, "x2": hovered_tile.x, "y2": hovered_tile.y, "blueprint": 1 if planning else 0})
			_road_start = Vector2i(-1, -1)
			_show_road_preview([])
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			_rmb_cancelled = false
		elif mb.button_index == MOUSE_BUTTON_RIGHT and not mb.pressed:
			var dragged: bool = _rmb_cancelled or (_camera_rig != null and bool(_camera_rig.call("rmb_was_drag")))
			_rmb_cancelled = false
			if not dragged and mode != "select" and mode != "found":
				set_mode("select", "")
			elif not dragged and selected_truck >= 0:
				select_truck(-1)
	elif event is InputEventKey:
		var key: InputEventKey = event
		if not key.pressed or key.echo:
			return
		if key.keycode == KEY_ESCAPE and mode != "found":
			if mode != "select":
				set_mode("select", "")
				get_viewport().set_input_as_handled()
			elif selected_truck >= 0:
				select_truck(-1)
				get_viewport().set_input_as_handled()
			elif selected_tile.x >= 0:
				select_tile(Vector2i(-1, -1))
				get_viewport().set_input_as_handled()
		elif key.keycode == KEY_R and (mode == "build" or mode == "move"):
			rotate_build()
			get_viewport().set_input_as_handled()


func _on_left_click() -> void:
	if not map.in_bounds(hovered_tile):
		return
	if Time.get_ticks_msec() < _click_guard_ms:
		return
	match mode:
		"found":
			if hover_block_reason == "":
				_send("found_town", {"x": hovered_tile.x, "y": hovered_tile.y})
		"build":
			if hover_block_reason == "" and underground:
				_send("build_under", {"building_id": build_type, "x": hovered_tile.x, "y": hovered_tile.y, "rot": hover_rot})
			elif hover_block_reason == "":
				_send("build", {"building_id": build_type, "x": hovered_tile.x, "y": hovered_tile.y, "rot": hover_rot, "blueprint": 1 if planning else 0})
		"crate":
			if hover_block_reason == "":
				var cb3: Dictionary = building_at(hovered_tile)
				_send("plant_crate", {"x": int(cb3["x"]), "y": int(cb3["y"])})
				set_mode("select", "")
		"route":
			if hover_block_reason == "":
				var src: Dictionary = _buildings_by_id.get(route_src, {})
				var dst: Dictionary = building_at(hovered_tile)
				if not src.is_empty():
					_send("set_route", {"x": int(src["x"]), "y": int(src["y"]), "x2": int(dst["x"]), "y2": int(dst["y"]), "good": route_good, "target": route_target})
				set_mode("select", "")
				select_tile(Vector2i(int(dst["x"]), int(dst["y"])))
		"move":
			if hover_block_reason != "":
				return
			if move_id < 0:
				move_id = int(building_at(hovered_tile)["id"])
				build_rot = -1
			else:
				var mb: Dictionary = _buildings_by_id.get(move_id, {})
				_send("move_building", {"x": int(mb["x"]), "y": int(mb["y"]), "x2": hovered_tile.x, "y2": hovered_tile.y, "rot": hover_rot})
				move_id = -1
				build_rot = -1
				if _ghost != null:
					_ghost.visible = false
		"stamp":
			var by: Vector2i = _stamp_offset(hovered_tile)
			_send("copy_area", {"x": _stamp_src.position.x, "y": _stamp_src.position.y, "x2": _stamp_src.end.x - 1, "y2": _stamp_src.end.y - 1, "dx": by.x, "dy": by.y})
		"copy":
			if hover_block_reason == "":
				var cb: Dictionary = building_at(hovered_tile)
				set_mode("build", str(cb["type"]))
				build_rot = int(cb.get("rot", 0))
		"upgrade":
			var ub: Dictionary = building_at(hovered_tile)
			if hover_block_reason == "" and not ub.is_empty():
				if data.building_def(str(ub["type"])).has("hall"):
					_send("upgrade_hall", {"x": int(ub["x"]), "y": int(ub["y"])})
				else:
					_send("upgrade_house", {"x": int(ub["x"]), "y": int(ub["y"]), "all": 0})
		"demolish":
			var b: Dictionary = under_at(hovered_tile) if underground else building_at(hovered_tile)
			if underground:
				if not b.is_empty():
					_send("burn_under", {"x": int(b["x"]), "y": int(b["y"])})
			elif not b.is_empty() and int(b["owner"]) == local_player_id:
				_send("demolish", {"x": hovered_tile.x, "y": hovered_tile.y})
			elif map.is_road(hovered_tile) and map.road_owner_at(hovered_tile) == local_player_id:
				_send("demolish_road", {"x": hovered_tile.x, "y": hovered_tile.y})
		_:
			if not underground and _click_truck():
				return
			select_tile(hovered_tile)
			var sb: Dictionary = building_at(hovered_tile)
			if not underground and not sb.is_empty() and int(sb["owner"]) == local_player_id and not data.building_def(str(sb["type"])).has("hall"):
				_grab_id = int(sb["id"])


# ---------------------------------------------------------------- trucks driven by hand

func truck_data(id: int) -> Dictionary:
	for t_var in snapshot.get("trucks", []):
		if int((t_var as Dictionary)["id"]) == id and int((t_var as Dictionary)["owner"]) == local_player_id:
			return t_var
	return {}


func select_truck(id: int) -> void:
	selected_truck = id
	selected_tile = Vector2i(-1, -1)
	if ready_world:
		_select_box.visible = false
		_refresh_rings()
	selection_changed.emit(selected_tile)


# The next of your trucks, with the camera on it.
func next_truck() -> void:
	var ids: Array = []
	for t_var in snapshot.get("trucks", []):
		if int((t_var as Dictionary)["owner"]) == local_player_id:
			ids.append(int((t_var as Dictionary)["id"]))
	if ids.is_empty():
		return
	ids.sort()
	if mode != "select":
		set_mode("select", "")
	select_truck(int(ids[(ids.find(selected_truck) + 1) % ids.size()]))
	var t: Dictionary = truck_data(selected_truck)
	focus_tile(Vector2i(roundi(float(t["x"])), roundi(float(t["y"]))))


# True if the click was about a truck: picking one, or sending the picked one.
func _click_truck() -> bool:
	var near: int = -1
	var best: float = TILE * 0.6
	for id_var in _truck_nodes.keys():
		var at: Vector3 = (_truck_nodes[id_var] as Node3D).position
		var d: float = Vector2(at.x - _hover_point.x, at.z - _hover_point.z).length()
		if d < best and not truck_data(int(id_var)).is_empty():
			best = d
			near = int(id_var)
	if near >= 0 and near != selected_truck:
		select_truck(near)
		return true
	if selected_truck < 0:
		return false
	var b: Dictionary = building_at(hovered_tile)
	var store: bool = not b.is_empty() and int(b["owner"]) == local_player_id and bool(data.building_def(str(b["type"])).get("storage_all", false))
	if store or map.is_road(hovered_tile) or map.trader_at(hovered_tile) >= 0:
		_send("truck_go", {"truck": selected_truck, "x": hovered_tile.x, "y": hovered_tile.y})
		return true
	select_truck(-1)
	return false


# Sends the picked truck to the nearest settlement or storehouse it can reach by road.
func send_truck_to(kind: String) -> void:
	var t: Dictionary = truck_data(selected_truck)
	if t.is_empty():
		return
	var at: Vector2i = Vector2i(roundi(float(t["x"])), roundi(float(t["y"])))
	var spots: Array[Rect2i] = []
	if kind == "trader":
		for i in range(map.traders.size()):
			spots.append(map.trader_rect(i))
	else:
		for e_var in _buildings_by_id.values():
			if int((e_var as Dictionary)["owner"]) == local_player_id and int((e_var as Dictionary).get("pool", -1)) >= 0:
				spots.append(building_rect(e_var))
	var best: Vector2i = Vector2i(-1, -1)
	var best_d: float = INF
	for r in spots:
		var d: float = Vector2(at).distance_to(Vector2(r.get_center()))
		var linked: bool = false
		for side in map.road_beside(r):
			linked = linked or map.same_network(side, at)
		if not linked:
			d += 100000.0 # no road yet: only if nothing else is left, then the server says why
		if d < best_d:
			best_d = d
			best = r.position + r.size / 2
	if best.x >= 0:
		_send("truck_go", {"truck": selected_truck, "x": best.x, "y": best.y})


func _follow_truck() -> void:
	var node: Node3D = _truck_nodes.get(selected_truck, null)
	if _truck_ring == null or not is_instance_valid(_truck_ring):
		_truck_ring = _ring(Vector3.ZERO, 0.62, Color(1.0, 0.85, 0.3, 0.95), 0.14)
		add_child(_truck_ring)
	_truck_ring.visible = node != null and not underground
	if node != null:
		_truck_ring.position = node.position + Vector3(0, 0.12, 0)


# The neutral trader's settlements: a yard with a store and a market under a flag.
func _build_traders(parent: Node3D) -> void:
	for i in range(map.traders.size()):
		var r: Rect2i = map.trader_rect(i)
		_hide_trees_under(r)
		var root: Node3D = Node3D.new()
		root.position = rect_center(r)
		parent.add_child(root)
		var yard: MeshInstance3D = MeshInstance3D.new()
		var ym: BoxMesh = BoxMesh.new()
		ym.size = Vector3(TILE * 3.0 - 0.1, 0.06, TILE * 3.0 - 0.1)
		yard.mesh = ym
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.albedo_color = Color(0.72, 0.6, 0.42)
		mat.roughness = 0.95
		yard.material_override = mat
		yard.position.y = 0.02
		root.add_child(yard)
		for part in [["warehouse", Vector3(-0.5, 0, -0.5)], ["market", Vector3(0.0, 0, 1.0)], ["lamp", Vector3(1.0, 0, -0.9)]]:
			if not _kit.building_spec(str(part[0])).is_empty():
				var art: Node3D = _kit.build_building(str(part[0]))
				art.position = (part[1] as Vector3) * TILE
				root.add_child(art)
		var pole: MeshInstance3D = _box(Vector3(0.1, 5.0, 0.1), Color(0.9, 0.88, 0.8))
		pole.reparent(root, false)
		pole.position = Vector3(1.1 * TILE, 2.5, 0.2 * TILE)
		var flag: MeshInstance3D = _box(Vector3(1.3, 0.8, 0.05), Color("#e0b04a"))
		flag.reparent(root, false)
		flag.position = Vector3(1.1 * TILE + 0.7, 4.5, 0.2 * TILE)
		var l: Label3D = Label3D.new()
		l.text = "Купец"
		l.font_size = 56
		l.outline_size = 14
		l.pixel_size = 0.02
		l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		l.no_depth_test = true
		l.modulate = Color("#f3cf87")
		l.position = Vector3(0, 6.0, 0)
		root.add_child(l)


# ---------------------------------------------------------------- frames and dragging buildings

# The pressed building follows the mouse once the mouse leaves its plot.
func _maybe_grab() -> void:
	if _grab_id < 0 or _grab_drag or mode != "select" or hovered_tile.x < 0:
		return
	var b: Dictionary = _buildings_by_id.get(_grab_id, {})
	if b.is_empty() or building_rect(b).has_point(hovered_tile):
		return
	var id: int = _grab_id
	var r: Rect2i = building_rect(b)
	var from: Vector2i = selected_tile
	select_tile(Vector2i(-1, -1))
	set_mode("move", "")
	move_id = id
	_grab_id = id
	_grab_drag = true
	_grab_offset = r.position + Vector2i((r.size.x - 1) >> 1, (r.size.y - 1) >> 1) - from


func _drop_grabbed() -> void:
	if _grab_drag and hovered_tile.x >= 0 and hover_block_reason == "":
		var b: Dictionary = _buildings_by_id.get(move_id, {})
		var to: Vector2i = hovered_tile + _grab_offset
		if not b.is_empty():
			_send("move_building", {"x": int(b["x"]), "y": int(b["y"]), "x2": to.x, "y2": to.y, "rot": hover_rot})
	_cancel_drag()


func _cancel_drag() -> void:
	var moving: bool = _grab_drag
	_drag_start = Vector2i(-1, -1)
	_road_start = Vector2i(-1, -1)
	_dig_start = Vector2i(-1, -1)
	_drag_count = 0
	drag_text = ""
	_grab_id = -1
	_grab_drag = false
	_grab_offset = Vector2i.ZERO
	_show_frame([], [])
	_show_road_preview([])
	if _under != null:
		_under.hide_cursors()
	if moving:
		set_mode("select", "")


func _finish_drag() -> void:
	var a: Vector2i = _drag_start
	var b: Vector2i = hovered_tile
	var n: int = _drag_count
	_cancel_drag()
	if not map.in_bounds(b) or n <= 0:
		return
	if mode == "copy":
		if a == b:
			_update_hover(_mouse())
			_on_left_click()
		else:
			_take_stamp(Regions.drag_rect(a, b))
		return
	if mode == "build":
		if a == b: # one click: exactly the chosen side
			_update_hover(_mouse())
			_on_left_click()
		else:
			_send("build_area", {"building_id": build_type, "x": a.x, "y": a.y, "x2": b.x, "y2": b.y, "rot": _drag_rot, "blueprint": 1 if planning else 0})
	else:
		_send(mode + "_area", {"x": a.x, "y": a.y, "x2": b.x, "y2": b.y})


# Remembers the framed quarter; the next clicks put it down as plans.
func _take_stamp(src: Rect2i) -> void:
	_stamp_src = src
	_stamp_items.clear()
	_stamp_roads.clear()
	for e in _own_in_frame(src):
		if bool(data.building_def(str(e["type"])).get("buildable", true)):
			var r: Rect2i = building_rect(e)
			_stamp_items.append([str(e["type"]), r.position + Vector2i((r.size.x - 1) >> 1, (r.size.y - 1) >> 1), int(e.get("rot", 0))])
	for y in range(src.position.y, src.end.y):
		for x in range(src.position.x, src.end.x):
			var t: Vector2i = Vector2i(x, y)
			if road_plans.has(t) or (map.is_road(t) and map.road_owner_at(t) == local_player_id):
				_stamp_roads.append(t)
	planning = true
	set_mode("stamp", "")


func _stamp_offset(tile: Vector2i) -> Vector2i:
	return tile - (_stamp_src.position + _stamp_src.size / 2)


func _preview_stamp(tile: Vector2i) -> void:
	_hover_box.visible = false
	var by: Vector2i = _stamp_offset(tile)
	var rects: Array[Rect2i] = []
	var colors: Array[Color] = []
	var keep: Array = plan_halls
	plan_halls = keep.duplicate()
	for item in _stamp_items: # a mini hall in the copy opens the land round its new place
		if data.building_def(str(item[0])).has("hall"):
			plan_halls.append(Regions.hall_entry(data, str(item[0]), local_player_id, 1, map.footprint((item[1] as Vector2i) + by, data.building_size(str(item[0])), int(item[2]))))
	var fine: int = 0
	for item2 in _stamp_items:
		var at: Vector2i = (item2[1] as Vector2i) + by
		var why: String = build_reason(str(item2[0]), at, int(item2[2]))
		rects.append(map.footprint(at, data.building_size(str(item2[0])), int(item2[2])))
		colors.append(FRAME_PLAN if why == "" else FRAME_BAD)
		fine += 1 if why == "" else 0
		if why != "" and hover_block_reason == "":
			hover_block_reason = why
	plan_halls = keep
	for r in _stamp_roads:
		var ok: bool = Regions.road_tile_reason(map, r + by) == "" and not _buildings_by_tile.has(r + by)
		rects.append(Rect2i(r + by, Vector2i.ONE))
		colors.append(Color(FRAME_PLAN, 0.3) if ok else Color(FRAME_BAD, 0.25))
		fine += 1 if ok else 0
	if fine > 0:
		hover_block_reason = ""
	_show_frame(rects, colors)


func _own_in_frame(frame: Rect2i) -> Array:
	var out: Array = []
	for e_var in _buildings_by_id.values():
		var e: Dictionary = e_var
		if int(e["owner"]) == local_player_id and str(e.get("layer", "")) != "basement" and frame.intersects(building_rect(e)):
			out.append(e)
	return out


func _sum_into(sum: Dictionary, part: Dictionary) -> void:
	for g in part.keys():
		sum[g] = int(sum.get(g, 0)) + roundi(float(part[g]))


func _bill(money: int, materials: Dictionary) -> String:
	var parts: PackedStringArray = []
	if money > 0:
		parts.append("$%d" % money)
	for g in materials.keys():
		if int(materials[g]) > 0:
			parts.append("%s %d" % [good_name(str(g)).to_lower(), int(materials[g])])
	return ", ".join(parts)


const FRAME_OK: Color = Color(0.35, 0.95, 0.45, 0.5)
const FRAME_BAD: Color = Color(0.95, 0.25, 0.2, 0.5)
const FRAME_PLAN: Color = Color(0.45, 0.7, 1.0, 0.5)
const FRAME_LAND: Color = Color(1.0, 0.95, 0.7, 0.12)


# Shows what letting go at `tile` will do. The server applies the same rules.
func _preview_drag(tile: Vector2i) -> void:
	_hover_box.visible = false
	hover_block_reason = ""
	_drag_count = 0
	drag_text = ""
	var rects: Array[Rect2i] = []
	var colors: Array[Color] = []
	var sum: Dictionary = {}
	var money: int = 0
	if mode == "build":
		var def: Dictionary = data.building_def(build_type)
		var size: Vector2i = data.building_size(build_type)
		var spots: Array[Vector2i] = Regions.strip_anchors(map, size, _drag_rot, _drag_start, tile, 1 if def.has("hall") else data.reg_i("build_max_per_command"))
		var have: Dictionary = region_goods(Regions.pay_region(map, data, halls, local_player_id, build_type, _drag_start))
		var funds: int = int(my_player().get("money", 0))
		var cost: int = roundi(float(def.get("cost", 0)))
		for t in spots:
			var rot: int = Regions.strip_rotation(map, size, _drag_rot, t)
			var why: String = build_reason(build_type, t, rot)
			if why == "" and not planning:
				var next: Dictionary = sum.duplicate()
				_sum_into(next, data.materials_of(build_type))
				for g in next.keys():
					if int(next[g]) > int(have.get(g, 0)):
						why = "больше не хватает: " + good_name(str(g)).to_lower()
				if money + cost > funds:
					why = "на большее не хватает денег"
				if why == "":
					sum = next
					money += cost
			rects.append(map.footprint(t, size, rot))
			colors.append(FRAME_BAD if why != "" else (FRAME_PLAN if planning else FRAME_OK))
			if why == "":
				_drag_count += 1
			elif hover_block_reason == "":
				hover_block_reason = why
		if _ghost != null:
			_ghost.visible = spots.size() == 1
		if _ghost_ring != null:
			_ghost_ring.visible = spots.size() == 1
		drag_text = "%s%s: %d из %d%s" % ["Проект · " if planning else "", str(def.get("name", "")), _drag_count, spots.size(), "" if planning else " · " + _bill(money, sum)]
		if _drag_count > 0:
			hover_block_reason = ""
		_show_frame(rects, colors)
		return
	var frame: Rect2i = Regions.drag_rect(_drag_start, tile)
	var first: Dictionary = building_at(_drag_start)
	var mine: bool = not first.is_empty() and int(first["owner"]) == local_player_id
	var plan: bool = bool(first.get("blueprint", false)) if mine else (first.is_empty() and road_plans.has(_drag_start))
	rects.append(frame)
	colors.append(FRAME_LAND)
	if mode == "copy":
		for e0 in _own_in_frame(frame):
			if bool(data.building_def(str(e0["type"])).get("buildable", true)):
				_drag_count += 1
				rects.append(building_rect(e0))
				colors.append(FRAME_PLAN)
		for y0 in range(frame.position.y, frame.end.y):
			for x0 in range(frame.position.x, frame.end.x):
				var t0: Vector2i = Vector2i(x0, y0)
				if road_plans.has(t0) or (map.is_road(t0) and map.road_owner_at(t0) == local_player_id):
					_drag_count += 1
					rects.append(Rect2i(t0, Vector2i.ONE))
					colors.append(Color(FRAME_PLAN, 0.3))
		if frame.get_area() > data.reg_i("copy_max_tiles"):
			_drag_count = 0
			hover_block_reason = "слишком большая рамка"
		drag_text = "Копия квартала: %d" % _drag_count
	elif mode == "demolish":
		if mine and not bool(data.building_def(str(first["type"])).get("demolishable", true)):
			hover_block_reason = "ратушу не сносят"
		elif mine or plan:
			if plan:
				for rp in road_plans.keys():
					if frame.has_point(rp):
						_drag_count += 1
						rects.append(Rect2i(rp, Vector2i.ONE))
						colors.append(FRAME_BAD)
			for e in _own_in_frame(frame):
				if bool(e.get("blueprint", false)) == plan and (plan or str(e["type"]) == str(first["type"])):
					_drag_count += 1
					rects.append(building_rect(e))
					colors.append(FRAME_BAD)
					if not plan:
						var back: Dictionary = Regions.refund_of(data, str(e["type"]), int(e.get("tier", 0)))
						money += int(back["money"])
						_sum_into(sum, back["materials"])
			drag_text = "%s: %d" % ["Проекты" if plan else str(data.building_def(str(first["type"])).get("name", "")), _drag_count]
		elif map.is_road(_drag_start) and map.road_owner_at(_drag_start) == local_player_id:
			for y in range(frame.position.y, frame.end.y):
				for x in range(frame.position.x, frame.end.x):
					var t2: Vector2i = Vector2i(x, y)
					if map.is_road(t2) and map.road_owner_at(t2) == local_player_id:
						_drag_count += 1
						rects.append(Rect2i(t2, Vector2i.ONE))
						colors.append(FRAME_BAD)
						money += roundi(float(Regions.road_tile_cost(data, map, t2)) * data.reg_f("road_demolish_refund"))
						_sum_into(sum, {"brick": roundi(float(Regions.road_tile_bricks(data, map, t2)) * data.reg_f("road_demolish_refund"))})
			drag_text = "Дорога: %d" % _drag_count
		else:
			hover_block_reason = "начните со своего здания или дороги"
		if _drag_count > 0 and _bill(money, sum) != "":
			drag_text += " · вернётся " + _bill(money, sum)
		drag_text = "Снос · " + drag_text if drag_text != "" else ""
	else:
		if not plan and (not mine or not first.has("upgrade_block")):
			hover_block_reason = "начните со своего дома, ратуши или проекта"
		elif not plan and data.building_def(str(first["type"])).has("hall"):
			hover_block_reason = str(first.get("upgrade_block", ""))
			_drag_count = 1 if hover_block_reason == "" else 0
			_sum_into(sum, data.hall_level(int(first.get("level", 1))).get("upgrade", {}))
			drag_text = "Улучшить ратушу · " + _bill(0, sum)
		else:
			if plan:
				for rp2 in road_plans.keys():
					if frame.has_point(rp2):
						_drag_count += 1
						rects.append(Rect2i(rp2, Vector2i.ONE))
						colors.append(FRAME_OK)
						money += Regions.road_tile_cost(data, map, rp2)
						_sum_into(sum, {"brick": Regions.road_tile_bricks(data, map, rp2)})
			for e2 in _own_in_frame(frame):
				if bool(e2.get("blueprint", false)) != plan or (not plan and (not e2.has("tier") or int(e2["tier"]) != int(first["tier"]))):
					continue
				var why2: String = "" if plan else str(e2.get("upgrade_block", ""))
				rects.append(building_rect(e2))
				colors.append(FRAME_OK if why2 == "" else FRAME_BAD)
				if why2 != "":
					if hover_block_reason == "":
						hover_block_reason = why2
					continue
				_drag_count += 1
				if plan:
					money += roundi(float(data.building_def(str(e2["type"])).get("cost", 0)))
					_sum_into(sum, data.materials_of(str(e2["type"])))
				else:
					_sum_into(sum, data.region_tier(int(e2["tier"])).get("upgrade", {}))
			drag_text = "%s: %d · %s" % ["Построить проекты" if plan else "Повысить дома", _drag_count, _bill(money, sum)]
		if _drag_count > 0:
			hover_block_reason = ""
	_show_frame(rects, colors)


# Flat translucent plates over tile rectangles.
func _show_frame(rects: Array[Rect2i], colors: Array[Color]) -> void:
	if _frame_mesh == null or not is_instance_valid(_frame_mesh):
		if rects.is_empty() or not ready_world:
			return
		var mesh: BoxMesh = BoxMesh.new()
		mesh.size = Vector3.ONE
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.vertex_color_use_as_albedo = true
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.no_depth_test = true
		mesh.material = mat
		var mm: MultiMesh = MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = mesh
		_frame_mesh = MultiMeshInstance3D.new()
		_frame_mesh.multimesh = mm
		_frame_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(_frame_mesh)
	var m: MultiMesh = _frame_mesh.multimesh
	m.instance_count = rects.size()
	for i in range(rects.size()):
		var s: Vector3 = Vector3(float(rects[i].size.x) * TILE - 0.12, 0.06, float(rects[i].size.y) * TILE - 0.12)
		m.set_instance_transform(i, Transform3D(Basis.from_scale(s), rect_center(rects[i]) + Vector3(0, 0.14, 0)))
		m.set_instance_color(i, colors[i])


func _send(cmd_type: String, payload: Dictionary) -> void:
	if _net != null:
		_net.call("submit_intent", cmd_type, payload)


func send(cmd_type: String, payload: Dictionary) -> void:
	_send(cmd_type, payload)


func set_mode(new_mode: String, type_id: String) -> void:
	mode = new_mode
	build_type = type_id
	build_rot = -1
	move_id = -1
	_click_guard_ms = Time.get_ticks_msec() + 300
	_road_start = Vector2i(-1, -1)
	_dig_start = Vector2i(-1, -1)
	_drag_start = Vector2i(-1, -1)
	_drag_count = 0
	drag_text = ""
	_grab_id = -1
	_grab_drag = false
	_grab_offset = Vector2i.ZERO
	if _under != null:
		_under.hide_cursors()
	if ready_world:
		_show_road_preview([])
		_show_frame([], [])
		if mode != "build" and mode != "found" and mode != "move":
			if _ghost != null:
				_ghost.visible = false
			if _ghost_ring != null:
				_ghost_ring.visible = false
		_refresh_rings()
	mode_changed.emit(mode, build_type)


func select_tile(tile: Vector2i) -> void:
	selected_tile = tile
	selected_truck = -1
	if not ready_world:
		return
	_select_box.visible = map.in_bounds(tile)
	if _select_box.visible:
		var b: Dictionary = under_at(tile) if underground else building_at(tile)
		var r: Rect2i = Rect2i(int(b["x"]), int(b["y"]), int(b.get("w", 1)), int(b.get("h", 1))) if not b.is_empty() else Rect2i(tile, Vector2i.ONE)
		(_select_box.mesh as BoxMesh).size = Vector3(TILE * float(r.size.x) + 0.04, 0.08, TILE * float(r.size.y) + 0.04)
		_select_box.position = rect_center(r) + Vector3(0, pick_y() + 0.06, 0)
	_refresh_rings()
	selection_changed.emit(tile)


func focus_tile(tile: Vector2i) -> void:
	_click_guard_ms = Time.get_ticks_msec() + 400 # the click that moved the camera must not also build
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
	return _buildings_by_tile.get(tile, {})


# Your underground room on this tile (only the owner ever receives them).
func under_at(tile: Vector2i) -> Dictionary:
	return _under_by_tile.get(tile, {})


func building_rect(e: Dictionary) -> Rect2i:
	return Rect2i(int(e["x"]), int(e["y"]), int(e.get("w", 1)), int(e.get("h", 1)))


# Word shown over an underground room (underground_view.gd asks for it).
func _status_word(status: String, e: Dictionary) -> String:
	match status:
		"paused":
			return "⏸ остановлено"
		"no_input":
			return "нужно: " + good_name(str(e.get("status_good", ""))).to_lower()
		"no_workers":
			return "нет рабочих"
		"output_full":
			return "склад полон"
	if int(e.get("sealed", 0)) > 0:
		return "опечатано"
	return ""


# ---------------------------------------------------------------- underground: tunnels and rooms

var underground: bool = false
var route_src: int = -1 # "route": the storehouse the goods leave from
var route_good: String = ""
var route_target: int = 20
var dig_preview_cost: int = 0
var _under: UndergroundScript = null
var _police: PoliceScript = null
var _under_by_tile: Dictionary = {} # Vector2i -> own underground room entry
var _dig_start: Vector2i = Vector2i(-1, -1)
var _under_env: Environment = null


func pick_y() -> float:
	return UndergroundScript.FLOOR_Y + UndergroundScript.ROCK_H * 0.5 if underground else 0.0


# Tab: down into the tunnels or back up. The rock under the whole world is built the first time.
func set_underground(on: bool) -> void:
	if on == underground or not ready_world:
		return
	if on and _under == null:
		_under = UndergroundScript.new()
		_under.name = "Underground"
		add_child(_under)
		_under.setup(self)
		_refresh_under()
	underground = on
	_show_planning()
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
	if _under != null:
		_under.hide_cursors()
	layer_changed.emit(on)


func _refresh_under() -> void:
	_under_by_tile.clear()
	var rooms: Array = []
	var own: Array = []
	for e_var in _buildings_by_id.values():
		var e: Dictionary = e_var
		if int(e["owner"]) != local_player_id:
			continue
		if str(e.get("layer", "")) == "basement":
			rooms.append(e)
			var r: Rect2i = building_rect(e)
			for ty in range(r.position.y, r.end.y):
				for tx in range(r.position.x, r.end.x):
					_under_by_tile[Vector2i(tx, ty)] = e
		else:
			own.append(e)
	if _under != null:
		_under.apply(snapshot, my_player(), own, rooms)


# A house that may open into the tunnels: one of a 2×2 square of your own houses (server rule).
func can_be_hatch(e: Dictionary) -> bool:
	if e.is_empty() or int(e["owner"]) != local_player_id or bool(e.get("blueprint", false)) or not bool(data.building_def(str(e["type"])).get("house", false)):
		return false
	var t0: Vector2i = Vector2i(int(e["x"]), int(e["y"]))
	for oy in [-1, 0]:
		for ox in [-1, 0]:
			var full: bool = true
			for dy in [0, 1]:
				for dx in [0, 1]:
					var n: Dictionary = building_at(t0 + Vector2i(ox + dx, oy + dy))
					if n.is_empty() or int(n["owner"]) != local_player_id or bool(n.get("blueprint", false)) or not bool(data.building_def(str(n["type"])).get("house", false)):
						full = false
			if full:
				return true
	return false


func _update_under_cursor(tile: Vector2i) -> void:
	_under.hide_cursors()
	if mode == "dig":
		_preview_dig(_dig_start if _dig_start.x >= 0 else tile, tile)
	elif mode == "build":
		var rot: int = maxi(0, build_rot)
		hover_rot = rot
		hover_block_reason = under_block_reason(build_type, tile, rot)
		hover_cost = roundi(float(data.building_def(build_type).get("cost", 0)))
		_under.show_ghost(map.footprint(tile, data.building_size(build_type), rot), hover_block_reason == "")


func _dig_reachable(tile: Vector2i, planned: Dictionary) -> bool:
	if can_be_hatch(building_at(tile)):
		return true
	for dir in CityMapScript.DIRS:
		if _under.dug.has(tile + dir) or planned.has(tile + dir):
			return true
	return false


# Preview only the reachable, affordable part of a drag (the server also knows the whole rule).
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
		hover_block_reason = "не хватает денег" if funds < price else "начните под квадратом 2×2 из своих домов или рядом со своим туннелем"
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
	hover_cost = dig_preview_cost
	_under.show_rect(tiles, colors)


# Client mirror of the server's rule for an underground room (the server decides).
func under_block_reason(type_id: String, anchor: Vector2i, rot: int) -> String:
	var me: Dictionary = my_player()
	var need: int = data.unlock_tier(type_id)
	if need > int(me.get("unlocked_tier", 1)):
		return "откроется, когда у вас будет дом жителей «%s»" % str(data.region_tier(need - 1).get("name", ""))
	var rect: Rect2i = map.footprint(anchor, data.building_size(type_id), rot)
	var fronts: Array[String] = data.front_of(type_id)
	var door: bool = fronts.is_empty()
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var t: Vector2i = Vector2i(x, y)
			if not _under.dug.has(t):
				return "сначала выройте здесь туннель"
			if _under_by_tile.has(t):
				return "место под землёй занято"
			var above: Dictionary = building_at(t)
			if not above.is_empty() and int(above["owner"]) == local_player_id and fronts.has(str(above["type"])):
				door = true
	if not door:
		var names: PackedStringArray = []
		for f in fronts:
			names.append(str(data.building_def(f).get("name", f)))
		return "нужен вход: стройте прямо под своим зданием «%s»" % ", ".join(names)
	if int(me.get("money", 0)) + int(me.get("dirty", 0)) < roundi(float(data.building_def(type_id).get("cost", 0))):
		return "не хватает денег"
	return ""


# "route": pick the destination storehouse for `good` from the storehouse `src_id`.
func start_route(src_id: int, good: String, target: int) -> void:
	set_mode("route", "")
	route_src = src_id
	route_good = good
	route_target = target


func building_by_id(id: int) -> Dictionary:
	return _buildings_by_id.get(id, {})


func region_goods(region: int) -> Dictionary:
	var storage: Dictionary = my_player().get("storage", {})
	return storage.get(region, storage.get(str(region), {}))


func good_name(good: String) -> String:
	return str((data.goods.get(good, {}) as Dictionary).get("name", good))


func good_color(good: String) -> Color:
	return _col((data.goods.get(good, {}) as Dictionary).get("color", []), Color(0.8, 0.8, 0.8))


func my_hall() -> Dictionary:
	return _buildings_by_id.get(int(my_player().get("hq_id", -1)), {})


# Camera focus in tiles (float).
func camera_tile() -> Vector2:
	if _camera_rig == null or map == null:
		return Vector2.ZERO
	var p: Vector3 = _camera_rig.global_position
	return Vector2(p.x / TILE + float(map.width) * 0.5, p.z / TILE + float(map.height) * 0.5)


func camera_region() -> int:
	if _camera_rig == null or map == null:
		return -1
	var t: Vector2i = world_to_tile(_camera_rig.global_position)
	return map.district_at(t)
