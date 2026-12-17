extends Node3D

signal intent_submitted(cmd_type: String, payload: Dictionary)
signal active_layer_changed(layer_name: String)
signal selected_building_changed(building_id: String)
signal quality_preset_changed(preset: String)

const VisualCatalogScript = preload("res://src/client/visual_catalog.gd")

const BALANCE_PATH: String = "res://data/balance.json"
const BUILDINGS_PATH: String = "res://data/buildings.json"

const TOP_Y: float = 0.0
const BOTTOM_Y: float = -6.0
const CELL_SIZE: float = 2.0
const DISTRICT_GAP: float = 4.0
const LAYER_TRANSITION_DURATION: float = 0.25

@export var camera_rig_path: NodePath = NodePath("../CameraRig")
@export var world_env_path: NodePath = NodePath("../WorldEnvironment")
@export var dir_light_path: NodePath = NodePath("../DirectionalLight3D")
@export var local_player_id: int = -1 # assigned by NetService; -1 until a slot is granted

var grid_width: int = 12
var grid_height: int = 12
var max_steam_pressure: float = 100.0
var inspector_interval_ticks: int = 60
var buildings_data: Dictionary = {}

var active_layer: String = "top"
var selected_building_id: String = "bakery"
var quality_preset: String = "High"

var _catalog: RefCounted = VisualCatalogScript.new()
var _camera_rig: Node3D = null
var _world_env: WorldEnvironment = null
var _dir_light: DirectionalLight3D = null
var _quality_lights: Array[Light3D] = []
var _board_root: Node3D = null
var _buildings_root: Node3D = null
var _top_buildings_root: Node3D = null
var _bottom_buildings_root: Node3D = null
var _beams_root: Node3D = null
var _steam_root: Node3D = null
var _top_markers_mesh: MeshInstance3D = null
var _hover_grid_mesh: MeshInstance3D = null
var _hover_grid_mat: StandardMaterial3D = null
var _highlight_mesh: MeshInstance3D = null
var _highlight_mat: StandardMaterial3D = null
var _ghost_root: Node3D = null

var _top_layer_nodes: Array[Node3D] = []
var _env_blend: float = 0.0
var _layer_transition: float = 0.0
var _dissolve_shader: Shader = null
var _dissolve_mat_cache: Dictionary = {}
var _top_mesh_orig_mats: Dictionary = {}
var _dissolve_active: bool = false
var _steam_quad_mesh: QuadMesh = null
var _steam_particle_tex: Texture2D = null
var _steam_scale_curve: CurveTexture = null

var _inspector_node: Node3D = null
var _inspector_cone_mat: StandardMaterial3D = null
var _inspector_target_pos: Vector3 = Vector3.ZERO
var _inspector_target_player: int = 0
var _inspector_timer: int = 60
var _inspector_active: bool = false
var _has_received_snapshot: bool = false
var _match_over: bool = false

var _hovered_player: int = -1
var _hovered_cell: Vector2i = Vector2i(-1, -1)
var _hovered_valid: bool = false

# Local grids for rendering (updated from server snapshots)
var _player_grids: Array[Dictionary] = []
var _player_steam: Array[float] = [0.0, 0.0]
var _vent_levels: Dictionary = {} # "pid:x:y" -> int (public quantized plume level)
var _visible_steam_levels: int = 3
var _building_nodes: Dictionary = {}
var _building_base_pos: Dictionary = {}
var _beam_nodes: Dictionary = {}
var _steam_nodes: Dictionary = {}
var _anim_time: float = 0.0


func _ready() -> void:
	_load_data()
	_init_empty_grids()
	if has_node(camera_rig_path):
		_camera_rig = get_node(camera_rig_path) as Node3D
	if has_node(world_env_path):
		_world_env = get_node(world_env_path) as WorldEnvironment
	if has_node(dir_light_path):
		_dir_light = get_node(dir_light_path) as DirectionalLight3D
	_build_board_geometry()
	_build_canal_and_collector()
	_build_background_skyline()
	_build_inspector()
	_build_hover_visuals()
	_apply_layer_visibility()
	_apply_quality_preset()
	_connect_net_service()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var key: InputEventKey = event
		if key.pressed and not key.echo:
			_handle_hotkey(key.keycode)
	elif event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			_on_left_click()


func _process(delta: float) -> void:
	_anim_time += delta
	_update_hover()
	_update_layer_transition(delta)
	_update_environment_shift(delta)
	_update_inspector(delta)
	_update_steam_telegraphs()


func apply_snapshot(snapshot: Dictionary) -> void:
	var is_first_snapshot: bool = not _has_received_snapshot
	if is_first_snapshot:
		_has_received_snapshot = true
		_init_empty_grids()

	_match_over = bool(snapshot.get("match_over", false))
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service != null:
		var net_pid: int = int(net_service.get("local_player_id"))
		if net_pid >= 0:
			local_player_id = net_pid

	_inspector_active = bool(snapshot.get("inspector_active", false))
	_inspector_timer = int(snapshot.get("inspector_timer", inspector_interval_ticks))
	_inspector_target_player = int(snapshot.get("inspector_target_player", 0))
	_inspector_target_pos = _compute_inspector_patrol_pos(_inspector_target_player, _inspector_timer)
	if is_first_snapshot and _inspector_node != null:
		_inspector_node.position = _inspector_target_pos

	_visible_steam_levels = maxi(1, int(snapshot.get("visible_steam_levels", 3)))
	_vent_levels.clear()
	var players: Array = snapshot.get("players", [])
	for i in range(mini(players.size(), 2)):
		var p_snap: Dictionary = players[i]
		var pid: int = int(p_snap.get("player_id", i))
		if pid < 0 or pid >= _player_grids.size():
			continue
		if p_snap.has("top_grid"):
			_player_grids[pid]["top"] = p_snap["top_grid"]
		if p_snap.has("bottom_grid"):
			_player_grids[pid]["bottom"] = p_snap["bottom_grid"]
		_player_steam[pid] = float(p_snap.get("steam_pressure", 0.0)) if pid == local_player_id else 0.0
		for vent_var in p_snap.get("visible_vents", []):
			var vent: Dictionary = vent_var
			_vent_levels["%d:%d:%d" % [pid, int(vent.get("x", -1)), int(vent.get("y", -1))]] = int(vent.get("level", 0))
	_sync_all_buildings()
	_rebuild_top_footprint_markers()
	_apply_layer_visibility()


func set_selected_building(building_id: String) -> void:
	selected_building_id = building_id
	if buildings_data.has(building_id):
		var required_layer: String = str(buildings_data[building_id].get("layer", "top"))
		set_active_layer(required_layer)
	_rebuild_ghost_mesh()
	selected_building_changed.emit(selected_building_id)


func set_active_layer(layer_name: String) -> void:
	if layer_name != "top" and layer_name != "bottom":
		return
	active_layer = layer_name
	if _camera_rig != null and _camera_rig.has_method("set_target_layer_y"):
		_camera_rig.call("set_target_layer_y", _layer_y(active_layer))
	_apply_layer_visibility()
	_update_hover()
	active_layer_changed.emit(active_layer)


func _handle_hotkey(keycode: Key) -> void:
	if get_viewport().gui_get_focus_owner() is LineEdit:
		return
	match keycode:
		KEY_TAB:
			set_active_layer("bottom" if active_layer == "top" else "top")
		KEY_1:
			set_selected_building("bakery")
		KEY_2:
			set_selected_building("jazz_club")
		KEY_3:
			set_selected_building("vent_shaft")
		KEY_4:
			set_selected_building("still")
		KEY_5:
			set_selected_building("stash")
		KEY_6:
			set_selected_building("valve")


func _load_data() -> void:
	var bal_raw: Variant = _read_json(BALANCE_PATH)
	if bal_raw is Dictionary:
		var bal: Dictionary = bal_raw
		grid_width = int(bal.get("grid_width", 12))
		grid_height = int(bal.get("grid_height", 12))
		max_steam_pressure = maxf(1.0, float(bal.get("max_steam_pressure", 100.0)))
		inspector_interval_ticks = maxi(1, int(bal.get("inspector_interval_ticks", 60)))
		_inspector_timer = inspector_interval_ticks

	var bld_raw: Variant = _read_json(BUILDINGS_PATH)
	if bld_raw is Dictionary:
		buildings_data = bld_raw


func _read_json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	return parsed


func _init_empty_grids() -> void:
	_player_grids.clear()
	for _p in range(2):
		_player_grids.append({
			"top": _make_empty_grid(),
			"bottom": _make_empty_grid()
		})


func _make_empty_grid() -> Array:
	var g: Array = []
	for _y in range(grid_height):
		var row: Array = []
		for _x in range(grid_width):
			row.append("")
		g.append(row)
	return g


func _build_board_geometry() -> void:
	_board_root = Node3D.new()
	_board_root.name = "BoardGeometry"
	add_child(_board_root)

	_buildings_root = Node3D.new()
	_buildings_root.name = "BuildingsRoot"
	add_child(_buildings_root)

	_top_buildings_root = Node3D.new()
	_top_buildings_root.name = "TopBuildings"
	_buildings_root.add_child(_top_buildings_root)

	_bottom_buildings_root = Node3D.new()
	_bottom_buildings_root.name = "BottomBuildings"
	_buildings_root.add_child(_bottom_buildings_root)

	_beams_root = Node3D.new()
	_beams_root.name = "VerticalBeams"
	add_child(_beams_root)

	_steam_root = Node3D.new()
	_steam_root.name = "SteamColumns"
	add_child(_steam_root)

	_top_markers_mesh = MeshInstance3D.new()
	_top_markers_mesh.name = "TopFootprintMarkers"
	var marker_mat: StandardMaterial3D = StandardMaterial3D.new()
	marker_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	marker_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	marker_mat.vertex_color_use_as_albedo = true
	_top_markers_mesh.material_override = marker_mat
	add_child(_top_markers_mesh)

	_top_layer_nodes.clear()
	for pid in range(2):
		var top_node: Node3D = _build_district_layer(pid, "top", TOP_Y, Color(0.14, 0.16, 0.21, 1.0), Color(0.24, 0.29, 0.38, 0.16))
		_build_top_street_lamps(top_node, pid)
		_top_layer_nodes.append(top_node)
		var bot_node: Node3D = _build_district_layer(pid, "bottom", BOTTOM_Y, Color(0.20, 0.13, 0.09, 1.0), Color(0.36, 0.24, 0.16, 0.16))
		_build_basement_lights(bot_node, pid)


func _build_district_layer(player_id: int, layer_name: String, y_pos: float, _base_color: Color, line_color: Color) -> Node3D:
	var layer_node: Node3D = Node3D.new()
	layer_node.name = "P%d_%s" % [player_id, layer_name]
	_board_root.add_child(layer_node)

	var total_w: float = float(grid_width) * CELL_SIZE
	var total_h: float = float(grid_height) * CELL_SIZE
	var origin: Vector3 = _district_origin(player_id, y_pos)
	var is_top: bool = (layer_name == "top")
	var deck_thickness: float = 0.85 if is_top else 1.15
	var center: Vector3 = origin + Vector3(total_w * 0.5, -deck_thickness * 0.5, total_h * 0.5)

	# Main playable deck with procedural wet cobblestone (top) or warm brick/concrete (bottom)
	var slab: MeshInstance3D = MeshInstance3D.new()
	var slab_mesh: BoxMesh = BoxMesh.new()
	slab_mesh.size = Vector3(total_w, deck_thickness, total_h)
	slab.mesh = slab_mesh
	slab.position = center
	slab.material_override = _catalog.call("create_wet_cobble_material") if is_top else _catalog.call("create_brick_material", Color(0.24, 0.15, 0.11, 1.0))
	layer_node.add_child(slab)

	# Thick stone/brick foundation plinth & side cut
	var plinth: MeshInstance3D = MeshInstance3D.new()
	var plinth_mesh: BoxMesh = BoxMesh.new()
	plinth_mesh.size = Vector3(total_w + 0.65, 0.45, total_h + 0.65)
	plinth.mesh = plinth_mesh
	plinth.position = origin + Vector3(total_w * 0.5, -deck_thickness - 0.225, total_h * 0.5)
	plinth.material_override = _catalog.call("create_stone_foundation_material")
	layer_node.add_child(plinth)

	# Stone curb border (top) or brick/metal retaining walls (bottom)
	var wall_mat: StandardMaterial3D = _catalog.call("create_stone_foundation_material") if is_top else _catalog.call("create_brick_material", Color(0.32, 0.18, 0.13, 1.0))
	var curb_h: float = 0.12 if is_top else 1.05
	var curb_y: float = y_pos + curb_h * 0.5 - (0.04 if is_top else 0.0)
	var edge_t: float = 0.30
	var outer_x: float = origin.x - edge_t * 0.5 if player_id == 0 else origin.x + total_w + edge_t * 0.5

	for side_z in [origin.z - edge_t * 0.5, origin.z + total_h + edge_t * 0.5]:
		var wall_ns: MeshInstance3D = MeshInstance3D.new()
		var bm_ns: BoxMesh = BoxMesh.new()
		bm_ns.size = Vector3(total_w + edge_t * 2.0, curb_h, edge_t)
		wall_ns.mesh = bm_ns
		wall_ns.position = Vector3(origin.x + total_w * 0.5, curb_y, side_z)
		wall_ns.material_override = wall_mat
		layer_node.add_child(wall_ns)

	var wall_ew: MeshInstance3D = MeshInstance3D.new()
	var bm_ew: BoxMesh = BoxMesh.new()
	bm_ew.size = Vector3(edge_t, curb_h, total_h)
	wall_ew.mesh = bm_ew
	wall_ew.position = Vector3(outer_x, curb_y, origin.z + total_h * 0.5)
	wall_ew.material_override = wall_mat
	layer_node.add_child(wall_ew)

	# Metal trim rail on top of bottom retaining walls
	if not is_top:
		var trim_mat: StandardMaterial3D = StandardMaterial3D.new()
		trim_mat.albedo_color = Color(0.36, 0.38, 0.42, 1.0)
		trim_mat.metallic = 0.72
		trim_mat.roughness = 0.35
		for side_z in [origin.z - edge_t * 0.5, origin.z + total_h + edge_t * 0.5]:
			var rail: MeshInstance3D = MeshInstance3D.new()
			var rm: BoxMesh = BoxMesh.new()
			rm.size = Vector3(total_w + edge_t * 2.0 + 0.06, 0.08, edge_t + 0.06)
			rail.mesh = rm
			rail.position = Vector3(origin.x + total_w * 0.5, y_pos + curb_h + 0.04, side_z)
			rail.material_override = trim_mat
			layer_node.add_child(rail)

	# Subtle muted grid lines
	var imm: ImmediateMesh = ImmediateMesh.new()
	imm.surface_begin(Mesh.PRIMITIVE_LINES)
	for gx in range(grid_width + 1):
		var lx: float = origin.x + float(gx) * CELL_SIZE
		imm.surface_add_vertex(Vector3(lx, y_pos + 0.012, origin.z))
		imm.surface_add_vertex(Vector3(lx, y_pos + 0.012, origin.z + total_h))
	for gz in range(grid_height + 1):
		var lz: float = origin.z + float(gz) * CELL_SIZE
		imm.surface_add_vertex(Vector3(origin.x, y_pos + 0.012, lz))
		imm.surface_add_vertex(Vector3(origin.x + total_w, y_pos + 0.012, lz))
	imm.surface_end()

	var grid_lines: MeshInstance3D = MeshInstance3D.new()
	grid_lines.mesh = imm
	var line_mat: StandardMaterial3D = StandardMaterial3D.new()
	line_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	line_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	line_mat.albedo_color = line_color
	grid_lines.material_override = line_mat
	layer_node.add_child(grid_lines)
	return layer_node


func _build_top_street_lamps(top_node: Node3D, player_id: int) -> void:
	var total_w: float = float(grid_width) * CELL_SIZE
	var total_h: float = float(grid_height) * CELL_SIZE
	var origin: Vector3 = _district_origin(player_id, TOP_Y)
	var canal_x: float = origin.x + total_w - 0.25 if player_id == 0 else origin.x + 0.25
	var outer_x: float = origin.x + 0.25 if player_id == 0 else origin.x + total_w - 0.25

	var lamp_positions: Array[Vector3] = [
		Vector3(canal_x, TOP_Y, origin.z + total_h * 0.20),
		Vector3(canal_x, TOP_Y, origin.z + total_h * 0.80),
		Vector3(outer_x, TOP_Y, origin.z + total_h * 0.35),
		Vector3(outer_x, TOP_Y, origin.z + total_h * 0.65)
	]
	for i in range(lamp_positions.size()):
		var lamp: Node3D = _catalog.call("create_street_lamp", i < 2)
		lamp.position = lamp_positions[i]
		if i < 2:
			lamp.rotation_degrees.y = -90.0 if player_id == 0 else 90.0
		else:
			lamp.rotation_degrees.y = 90.0 if player_id == 0 else -90.0
		top_node.add_child(lamp)
		var l_node: Light3D = lamp.get_node_or_null("LampLight") as Light3D
		if l_node != null:
			_quality_lights.append(l_node)


func _build_basement_lights(bot_node: Node3D, player_id: int) -> void:
	var total_w: float = float(grid_width) * CELL_SIZE
	var total_h: float = float(grid_height) * CELL_SIZE
	var origin: Vector3 = _district_origin(player_id, BOTTOM_Y)
	for z_frac in [0.28, 0.72]:
		var light: OmniLight3D = OmniLight3D.new()
		light.position = origin + Vector3(total_w * 0.5, 2.8, total_h * z_frac)
		light.light_color = Color(1.0, 0.64, 0.28)
		light.light_energy = 1.4
		light.omni_range = 14.0
		light.omni_attenuation = 1.2
		light.shadow_enabled = false
		bot_node.add_child(light)
		_quality_lights.append(light)


func _build_canal_and_collector() -> void:
	var pipe_root: Node3D = Node3D.new()
	pipe_root.name = "CanalAndCollector"
	_board_root.add_child(pipe_root)

	var total_h: float = float(grid_height) * CELL_SIZE
	var canal_len: float = total_h + 6.0

	# Dark canal bed and reflective water surface in the district gap
	var bed: MeshInstance3D = MeshInstance3D.new()
	var bed_mesh: BoxMesh = BoxMesh.new()
	bed_mesh.size = Vector3(DISTRICT_GAP + 0.6, 0.5, canal_len)
	bed.mesh = bed_mesh
	bed.position = Vector3(0.0, BOTTOM_Y - 0.95, 0.0)
	bed.material_override = _catalog.call("create_stone_foundation_material")
	pipe_root.add_child(bed)

	var water: MeshInstance3D = MeshInstance3D.new()
	var water_mesh: BoxMesh = BoxMesh.new()
	water_mesh.size = Vector3(DISTRICT_GAP + 0.2, 0.14, canal_len)
	water.mesh = water_mesh
	water.position = Vector3(0.0, BOTTOM_Y - 0.42, 0.0)
	water.material_override = _catalog.call("create_canal_water_material")
	pipe_root.add_child(water)

	# Stone canal quay walls along x = -2.05 and x = +2.05
	var quay_mat: StandardMaterial3D = _catalog.call("create_stone_foundation_material")
	for side_x in [-(DISTRICT_GAP * 0.5 + 0.12), DISTRICT_GAP * 0.5 + 0.12]:
		var quay: MeshInstance3D = MeshInstance3D.new()
		var qm: BoxMesh = BoxMesh.new()
		qm.size = Vector3(0.24, 1.4, canal_len)
		quay.mesh = qm
		quay.position = Vector3(side_x, BOTTOM_Y - 0.2, 0.0)
		quay.material_override = quay_mat
		pipe_root.add_child(quay)

	var pipe_mat: StandardMaterial3D = StandardMaterial3D.new()
	pipe_mat.albedo_color = Color(0.48, 0.34, 0.24, 1.0)
	pipe_mat.metallic = 0.72
	pipe_mat.roughness = 0.36

	var flange_mat: StandardMaterial3D = StandardMaterial3D.new()
	flange_mat.albedo_color = Color(0.24, 0.26, 0.30, 1.0)
	flange_mat.metallic = 0.80
	flange_mat.roughness = 0.38

	var valve_mat: StandardMaterial3D = StandardMaterial3D.new()
	valve_mat.albedo_color = Color(0.86, 0.20, 0.18, 1.0)
	valve_mat.metallic = 0.35
	valve_mat.roughness = 0.45

	# Main collector spine along Z above the dark canal
	var spine: MeshInstance3D = MeshInstance3D.new()
	var spine_mesh: CylinderMesh = CylinderMesh.new()
	spine_mesh.top_radius = 0.44
	spine_mesh.bottom_radius = 0.44
	spine_mesh.height = total_h + 2.4
	spine.mesh = spine_mesh
	spine.rotation_degrees = Vector3(90.0, 0.0, 0.0)
	spine.position = Vector3(0.0, BOTTOM_Y + 0.55, 0.0)
	spine.material_override = pipe_mat
	pipe_root.add_child(spine)

	# Flanges and support piers along spine
	for z_flange in [-total_h * 0.4, -total_h * 0.2, 0.0, total_h * 0.2, total_h * 0.4]:
		var flange: MeshInstance3D = MeshInstance3D.new()
		var fm: CylinderMesh = CylinderMesh.new()
		fm.top_radius = 0.58
		fm.bottom_radius = 0.58
		fm.height = 0.14
		flange.mesh = fm
		flange.rotation_degrees = Vector3(90.0, 0.0, 0.0)
		flange.position = Vector3(0.0, BOTTOM_Y + 0.55, z_flange)
		flange.material_override = flange_mat
		pipe_root.add_child(flange)

		var pier: MeshInstance3D = MeshInstance3D.new()
		var pm: BoxMesh = BoxMesh.new()
		pm.size = Vector3(0.45, 1.25, 0.35)
		pier.mesh = pm
		pier.position = Vector3(0.0, BOTTOM_Y - 0.15, z_flange)
		pier.material_override = quay_mat
		pipe_root.add_child(pier)

	# Cross-branches into both players' bottom districts with flanges & inline red valve wheels
	for z_offset in [-total_h * 0.25, 0.0, total_h * 0.25]:
		var branch: MeshInstance3D = MeshInstance3D.new()
		var branch_mesh: CylinderMesh = CylinderMesh.new()
		branch_mesh.top_radius = 0.22
		branch_mesh.bottom_radius = 0.22
		branch_mesh.height = DISTRICT_GAP + 2.0
		branch.mesh = branch_mesh
		branch.rotation_degrees = Vector3(0.0, 0.0, 90.0)
		branch.position = Vector3(0.0, BOTTOM_Y + 0.55, z_offset)
		branch.material_override = pipe_mat
		pipe_root.add_child(branch)

		for x_flange in [-1.1, 1.1]:
			var b_flange: MeshInstance3D = MeshInstance3D.new()
			var bfm: CylinderMesh = CylinderMesh.new()
			bfm.top_radius = 0.32
			bfm.bottom_radius = 0.32
			bfm.height = 0.10
			b_flange.mesh = bfm
			b_flange.rotation_degrees = Vector3(0.0, 0.0, 90.0)
			b_flange.position = Vector3(x_flange, BOTTOM_Y + 0.55, z_offset)
			b_flange.material_override = flange_mat
			pipe_root.add_child(b_flange)

			var wheel: MeshInstance3D = MeshInstance3D.new()
			var wm: CylinderMesh = CylinderMesh.new()
			wm.top_radius = 0.26
			wm.bottom_radius = 0.26
			wm.height = 0.06
			wheel.mesh = wm
			wheel.position = Vector3(x_flange, BOTTOM_Y + 0.92, z_offset)
			wheel.material_override = valve_mat
			pipe_root.add_child(wheel)


func _build_background_skyline() -> void:
	var bg_root: Node3D = Node3D.new()
	bg_root.name = "BackgroundSkyline"
	_board_root.add_child(bg_root)

	var sil_mat: StandardMaterial3D = StandardMaterial3D.new()
	sil_mat.albedo_color = Color(0.05, 0.07, 0.10, 1.0)
	sil_mat.roughness = 0.95
	sil_mat.metallic = 0.05

	var win_mat: StandardMaterial3D = StandardMaterial3D.new()
	win_mat.albedo_color = Color(0.85, 0.62, 0.30, 1.0)
	win_mat.emission_enabled = true
	win_mat.emission = Color(0.95, 0.68, 0.30)
	win_mat.emission_energy_multiplier = 1.1

	# Outer dark ground apron fading into fog
	var apron: MeshInstance3D = MeshInstance3D.new()
	var apron_mesh: BoxMesh = BoxMesh.new()
	apron_mesh.size = Vector3(160.0, 0.5, 130.0)
	apron.mesh = apron_mesh
	apron.position = Vector3(0.0, BOTTOM_Y - 2.2, 0.0)
	apron.material_override = sil_mat
	bg_root.add_child(apron)

	var blocks: Array[Array] = [
		# Back row (Z < -16)
		[-34.0, -24.0, 8.0, 12.0, 7.0], [-22.0, -23.0, 7.0, 16.0, 6.0], [-10.0, -25.0, 9.0, 10.0, 7.0],
		[10.0, -24.0, 8.5, 14.0, 6.5], [22.0, -23.5, 7.5, 18.0, 7.0], [34.0, -25.0, 9.0, 11.0, 7.5],
		# Left & Right flanks
		[-36.0, -10.0, 7.0, 13.0, 9.0], [-35.0, 2.0, 8.0, 9.0, 8.0], [-36.0, 14.0, 7.5, 14.0, 8.5],
		[36.0, -10.0, 7.5, 15.0, 8.5], [35.0, 2.0, 8.0, 11.0, 9.0], [36.0, 14.0, 7.0, 12.0, 8.0],
		# Front-far silhouette corners
		[-34.0, 25.0, 8.0, 9.0, 7.0], [34.0, 25.0, 8.0, 10.0, 7.0]
	]

	for i in range(blocks.size()):
		var b: Array = blocks[i]
		var bx: float = float(b[0])
		var bz: float = float(b[1])
		var bw: float = float(b[2])
		var bh: float = float(b[3])
		var bd: float = float(b[4])

		var tower: MeshInstance3D = MeshInstance3D.new()
		var bm: BoxMesh = BoxMesh.new()
		bm.size = Vector3(bw, bh, bd)
		tower.mesh = bm
		tower.position = Vector3(bx, TOP_Y - 1.5 + bh * 0.5, bz)
		tower.material_override = sil_mat
		bg_root.add_child(tower)

		if i % 2 == 0:
			var strip: MeshInstance3D = MeshInstance3D.new()
			var sm: BoxMesh = BoxMesh.new()
			sm.size = Vector3(bw * 0.45, 0.28, 0.12)
			strip.mesh = sm
			strip.position = Vector3(bx, TOP_Y - 1.5 + bh * 0.72, bz + bd * 0.5 + 0.06)
			strip.material_override = win_mat
			bg_root.add_child(strip)


func _build_hover_visuals() -> void:
	_hover_grid_mesh = MeshInstance3D.new()
	_hover_grid_mesh.name = "HoverGridOverlay"
	_hover_grid_mat = StandardMaterial3D.new()
	_hover_grid_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_hover_grid_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_hover_grid_mat.vertex_color_use_as_albedo = true
	_hover_grid_mesh.material_override = _hover_grid_mat
	_hover_grid_mesh.visible = false
	add_child(_hover_grid_mesh)

	_highlight_mesh = MeshInstance3D.new()
	_highlight_mesh.name = "CellHighlight"
	var quad: PlaneMesh = PlaneMesh.new()
	quad.size = Vector2(CELL_SIZE * 0.94, CELL_SIZE * 0.94)
	_highlight_mesh.mesh = quad
	_highlight_mat = StandardMaterial3D.new()
	_highlight_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_highlight_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_highlight_mat.albedo_color = Color(0.2, 0.9, 0.4, 0.45)
	_highlight_mesh.material_override = _highlight_mat
	_highlight_mesh.visible = false
	add_child(_highlight_mesh)

	_ghost_root = Node3D.new()
	_ghost_root.name = "BuildGhost"
	_ghost_root.visible = false
	add_child(_ghost_root)
	_rebuild_ghost_mesh()


func _rebuild_ghost_mesh() -> void:
	if _ghost_root == null:
		return
	for child in _ghost_root.get_children():
		child.queue_free()
	if selected_building_id == "":
		return
	var mesh_node: Node3D = _create_building_silhouette(selected_building_id, true, true)
	_ghost_root.add_child(mesh_node)


func _update_hover() -> void:
	if _camera_rig == null or not _camera_rig.has_method("get_camera"):
		return
	var cam: Camera3D = _camera_rig.call("get_camera") as Camera3D
	if cam == null:
		return

	var mouse_pos: Vector2 = get_viewport().get_mouse_position()
	var ray_origin: Vector3 = cam.project_ray_origin(mouse_pos)
	var ray_dir: Vector3 = cam.project_ray_normal(mouse_pos)
	var plane: Plane = Plane(Vector3.UP, _layer_y(active_layer))
	var hit: Variant = plane.intersects_ray(ray_origin, ray_dir)

	if hit == null:
		_hovered_player = -1
		_hovered_cell = Vector2i(-1, -1)
		_hovered_valid = false
		_highlight_mesh.visible = false
		_hover_grid_mesh.visible = false
		_ghost_root.visible = false
		return

	var hit_pos: Vector3 = hit
	var mapped: Dictionary = _world_to_cell(hit_pos)
	if not bool(mapped.get("hit", false)):
		_hovered_player = -1
		_hovered_cell = Vector2i(-1, -1)
		_hovered_valid = false
		_highlight_mesh.visible = false
		_hover_grid_mesh.visible = false
		_ghost_root.visible = false
		return

	_hovered_player = int(mapped["player_id"])
	_hovered_cell = mapped["cell"] as Vector2i
	_hovered_valid = _is_cell_valid_for_build(_hovered_player, _hovered_cell)

	var cell_center: Vector3 = _cell_to_world(_hovered_player, _hovered_cell.x, _hovered_cell.y, active_layer)
	_highlight_mesh.position = cell_center + Vector3(0.0, 0.03, 0.0)
	_highlight_mesh.visible = true
	_highlight_mat.albedo_color = Color(0.2, 0.9, 0.4, 0.45) if _hovered_valid else Color(0.95, 0.2, 0.2, 0.45)
	_rebuild_hover_grid_overlay()

	if selected_building_id != "":
		_ghost_root.position = cell_center
		_ghost_root.visible = true
		_tint_ghost(_hovered_valid)
	else:
		_ghost_root.visible = false


func _rebuild_hover_grid_overlay() -> void:
	if _hover_grid_mesh == null or _hovered_player < 0:
		return
	var origin: Vector3 = _district_origin(_hovered_player, _layer_y(active_layer))
	var y_line: float = _layer_y(active_layer) + 0.02
	var radius: int = 2 if selected_building_id != "" else 1
	var min_x: int = maxi(0, _hovered_cell.x - radius)
	var max_x: int = mini(grid_width, _hovered_cell.x + radius + 1)
	var min_z: int = maxi(0, _hovered_cell.y - radius)
	var max_z: int = mini(grid_height, _hovered_cell.y + radius + 1)

	var base_col: Color = Color(0.95, 0.78, 0.38, 0.60) if selected_building_id != "" else Color(0.60, 0.76, 0.95, 0.42)
	if _hovered_player != local_player_id:
		base_col.a *= 0.45

	var imm: ImmediateMesh = ImmediateMesh.new()
	imm.surface_begin(Mesh.PRIMITIVE_LINES)
	for gx in range(min_x, max_x + 1):
		var lx: float = origin.x + float(gx) * CELL_SIZE
		imm.surface_set_color(base_col)
		imm.surface_add_vertex(Vector3(lx, y_line, origin.z + float(min_z) * CELL_SIZE))
		imm.surface_set_color(base_col)
		imm.surface_add_vertex(Vector3(lx, y_line, origin.z + float(max_z) * CELL_SIZE))
	for gz in range(min_z, max_z + 1):
		var lz: float = origin.z + float(gz) * CELL_SIZE
		imm.surface_set_color(base_col)
		imm.surface_add_vertex(Vector3(origin.x + float(min_x) * CELL_SIZE, y_line, lz))
		imm.surface_set_color(base_col)
		imm.surface_add_vertex(Vector3(origin.x + float(max_x) * CELL_SIZE, y_line, lz))
	imm.surface_end()
	_hover_grid_mesh.mesh = imm
	_hover_grid_mesh.visible = true


func _tint_ghost(is_valid: bool) -> void:
	_catalog.call("apply_ghost_tint", _ghost_root, is_valid)


func _is_cell_valid_for_build(player_id: int, cell: Vector2i) -> bool:
	if player_id != local_player_id:
		return false
	if cell.x < 0 or cell.x >= grid_width or cell.y < 0 or cell.y >= grid_height:
		return false
	if not buildings_data.has(selected_building_id):
		return false
	var req_layer: String = str(buildings_data[selected_building_id].get("layer", "top"))
	if req_layer != active_layer:
		return false
	var grid: Array = _player_grids[player_id][active_layer]
	return str(grid[cell.y][cell.x]) == ""


func _on_left_click() -> void:
	if _match_over:
		return
	if _hovered_player < 0:
		return
	if _hovered_valid and selected_building_id != "":
		var payload: Dictionary = {
			"building_id": selected_building_id,
			"layer": active_layer,
			"x": _hovered_cell.x,
			"y": _hovered_cell.y
		}
		_send_intent("build", payload)
		# Local immediate visual feedback when running offline without NetService
		if get_node_or_null("/root/NetService") == null:
			_player_grids[_hovered_player][active_layer][_hovered_cell.y][_hovered_cell.x] = selected_building_id
			_sync_all_buildings()
	elif _hovered_player == local_player_id and active_layer == "bottom":
		var grid: Array = _player_grids[local_player_id]["bottom"]
		if str(grid[_hovered_cell.y][_hovered_cell.x]) == "valve":
			_send_intent("toggle_valve", {"x": _hovered_cell.x, "y": _hovered_cell.y})


func _send_intent(cmd_type: String, payload: Dictionary) -> void:
	intent_submitted.emit(cmd_type, payload)
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service != null and net_service.has_method("submit_intent"):
		net_service.call("submit_intent", cmd_type, payload)


func _sync_all_buildings() -> void:
	var seen_keys: Dictionary = {}
	var seen_beams: Dictionary = {}
	var seen_steam: Dictionary = {}

	for pid in range(2):
		for layer_name in ["top", "bottom"]:
			var grid: Array = _player_grids[pid][layer_name]
			var parent_root: Node3D = _top_buildings_root if layer_name == "top" else _bottom_buildings_root
			for gy in range(mini(grid.size(), grid_height)):
				var row: Array = grid[gy]
				for gx in range(mini(row.size(), grid_width)):
					var b_id: String = str(row[gx])
					if b_id == "":
						continue
					var key: String = "%d:%s:%d:%d" % [pid, layer_name, gx, gy]
					seen_keys[key] = true
					if not _building_nodes.has(key):
						var node: Node3D = _create_building_silhouette(b_id, false, true)
						var pos: Vector3 = _cell_to_world(pid, gx, gy, layer_name)
						node.position = pos
						parent_root.add_child(node)
						_building_nodes[key] = node
						_building_base_pos[key] = pos

					if b_id == "vent_shaft":
						var b_key: String = "%d:%d:%d" % [pid, gx, gy]
						seen_beams[b_key] = true
						if not _beam_nodes.has(b_key):
							var beam: Node3D = _create_vertical_beam(pid, gx, gy)
							_beams_root.add_child(beam)
							_beam_nodes[b_key] = beam
						if layer_name == "top":
							seen_steam[b_key] = pid
							if not _steam_nodes.has(b_key):
								var steam_col: Node3D = _create_steam_column(pid, gx, gy)
								_steam_root.add_child(steam_col)
								_steam_nodes[b_key] = {"node": steam_col, "pid": pid, "b_key": key}

	for key in _building_nodes.keys():
		if not seen_keys.has(key):
			var old_node: Node3D = _building_nodes[key]
			old_node.queue_free()
			_building_nodes.erase(key)
			_building_base_pos.erase(key)

	for b_key in _beam_nodes.keys():
		if not seen_beams.has(b_key):
			var old_beam: Node3D = _beam_nodes[b_key]
			old_beam.queue_free()
			_beam_nodes.erase(b_key)

	for s_key in _steam_nodes.keys():
		if not seen_steam.has(s_key):
			var entry: Dictionary = _steam_nodes[s_key]
			var old_steam: Node3D = entry["node"]
			old_steam.queue_free()
			_steam_nodes.erase(s_key)


func _create_vertical_beam(player_id: int, gx: int, gy: int) -> Node3D:
	var beam: MeshInstance3D = MeshInstance3D.new()
	var cyl: CylinderMesh = CylinderMesh.new()
	cyl.top_radius = 0.14
	cyl.bottom_radius = 0.14
	cyl.height = TOP_Y - BOTTOM_Y
	beam.mesh = cyl
	var top_pos: Vector3 = _cell_to_world(player_id, gx, gy, "top")
	beam.position = Vector3(top_pos.x, (TOP_Y + BOTTOM_Y) * 0.5, top_pos.z)
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(0.4, 0.85, 1.0, 0.35)
	beam.material_override = mat
	return beam


func _create_building_silhouette(building_id: String, is_ghost: bool, _unused: bool = false) -> Node3D:
	return _catalog.call("create_building", building_id, is_ghost) as Node3D


func _add_cyl(parent: Node3D, top_r: float, bot_r: float, height: float, pos: Vector3, col: Color, is_ghost: bool, rot_deg: Vector3 = Vector3.ZERO) -> void:
	var mi: MeshInstance3D = MeshInstance3D.new()
	var cm: CylinderMesh = CylinderMesh.new()
	cm.top_radius = top_r
	cm.bottom_radius = bot_r
	cm.height = height
	mi.mesh = cm
	mi.position = pos
	mi.rotation_degrees = rot_deg
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = Color(col.r, col.g, col.b, 0.45 if is_ghost else 1.0)
	if is_ghost:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mi.material_override = mat
	parent.add_child(mi)


func _layer_y(layer_name: String) -> float:
	return TOP_Y if layer_name == "top" else BOTTOM_Y


func _district_origin(player_id: int, y_pos: float) -> Vector3:
	var total_w: float = float(grid_width) * CELL_SIZE
	var total_h: float = float(grid_height) * CELL_SIZE
	var z0: float = -total_h * 0.5
	var x0: float = -(DISTRICT_GAP * 0.5 + total_w) if player_id == 0 else (DISTRICT_GAP * 0.5)
	return Vector3(x0, y_pos, z0)


func _cell_to_world(player_id: int, gx: int, gy: int, layer_name: String) -> Vector3:
	var origin: Vector3 = _district_origin(player_id, _layer_y(layer_name))
	return origin + Vector3((float(gx) + 0.5) * CELL_SIZE, 0.0, (float(gy) + 0.5) * CELL_SIZE)


func _world_to_cell(world_pos: Vector3) -> Dictionary:
	var total_w: float = float(grid_width) * CELL_SIZE
	var total_h: float = float(grid_height) * CELL_SIZE
	for pid in range(2):
		var origin: Vector3 = _district_origin(pid, 0.0)
		var local_x: float = world_pos.x - origin.x
		var local_z: float = world_pos.z - origin.z
		if local_x >= 0.0 and local_x < total_w and local_z >= 0.0 and local_z < total_h:
			var gx: int = int(floor(local_x / CELL_SIZE))
			var gy: int = int(floor(local_z / CELL_SIZE))
			return {"hit": true, "player_id": pid, "cell": Vector2i(gx, gy)}
	return {"hit": false}


func _apply_layer_visibility() -> void:
	_apply_layer_transition_state()


func _update_layer_transition(delta: float) -> void:
	var target: float = 0.0 if active_layer == "top" else 1.0
	if not is_equal_approx(_layer_transition, target):
		_layer_transition = move_toward(_layer_transition, target, delta / LAYER_TRANSITION_DURATION)
		_apply_layer_transition_state()


func _apply_layer_transition_state() -> void:
	var in_transition: bool = (_layer_transition > 0.001 and _layer_transition < 0.999)
	var show_top: bool = (_layer_transition < 0.999)
	for node in _top_layer_nodes:
		node.visible = show_top
	if _top_buildings_root != null:
		_top_buildings_root.visible = show_top
	if _steam_root != null:
		_steam_root.visible = (_layer_transition < 0.5)
	if _inspector_node != null:
		var has_net: bool = get_node_or_null("/root/NetService") != null
		_inspector_node.visible = (_layer_transition < 0.5) and (_has_received_snapshot or not has_net)
	if _top_markers_mesh != null:
		_top_markers_mesh.visible = (_layer_transition > 0.15)

	if in_transition:
		if not _dissolve_active:
			_enable_top_dissolve()
			_dissolve_active = true
		for mat_var in _dissolve_mat_cache.values():
			var smat: ShaderMaterial = mat_var as ShaderMaterial
			if smat != null:
				smat.set_shader_parameter("dissolve_amount", _layer_transition)
	elif _dissolve_active:
		_restore_top_materials()
		_dissolve_active = false


func _get_dissolve_shader() -> Shader:
	if _dissolve_shader != null:
		return _dissolve_shader
	var sh: Shader = Shader.new()
	sh.code = """shader_type spatial;
render_mode cull_back, depth_draw_opaque;

uniform float dissolve_amount : hint_range(0.0, 1.0) = 0.0;
uniform vec4 albedo_color : source_color = vec4(0.2, 0.22, 0.28, 1.0);
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform bool use_albedo_tex = false;
uniform bool use_triplanar = false;
uniform vec3 uv_scale = vec3(1.0, 1.0, 1.0);
uniform float metallic_val : hint_range(0.0, 1.0) = 0.1;
uniform float roughness_val : hint_range(0.0, 1.0) = 0.8;
uniform vec4 emission_color : source_color = vec4(0.0, 0.0, 0.0, 1.0);
uniform float emission_energy : hint_range(0.0, 8.0) = 0.0;
uniform vec4 edge_color : source_color = vec4(1.0, 0.58, 0.18, 1.0);

varying vec3 v_world_pos;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float n = value_noise(v_world_pos.xz * 0.65) * 0.7 + value_noise(v_world_pos.xz * 1.9) * 0.3;
	float height_bias = clamp((v_world_pos.y + 0.8) * 0.08, 0.0, 0.25);
	float threshold = dissolve_amount * 1.25 - height_bias * (1.0 - dissolve_amount);
	if (n < threshold) {
		discard;
	}
	vec4 base_col = albedo_color;
	if (use_albedo_tex) {
		vec2 sample_uv = use_triplanar ? (v_world_pos.xz * uv_scale.xz) : UV;
		base_col *= texture(albedo_tex, sample_uv);
	}
	ALBEDO = base_col.rgb;
	METALLIC = metallic_val;
	ROUGHNESS = roughness_val;
	float edge = 1.0 - smoothstep(threshold, threshold + 0.08, n);
	EMISSION = emission_color.rgb * emission_energy + edge_color.rgb * (edge * 2.2 * step(0.01, dissolve_amount));
}
"""
	_dissolve_shader = sh
	return _dissolve_shader


func _get_or_create_dissolve_material(orig_mat: Material) -> ShaderMaterial:
	var key: int = orig_mat.get_instance_id() if orig_mat != null else 0
	if _dissolve_mat_cache.has(key):
		return _dissolve_mat_cache[key] as ShaderMaterial
	var smat: ShaderMaterial = ShaderMaterial.new()
	smat.shader = _get_dissolve_shader()
	if orig_mat is StandardMaterial3D:
		var std: StandardMaterial3D = orig_mat as StandardMaterial3D
		smat.set_shader_parameter("albedo_color", std.albedo_color)
		if std.albedo_texture != null:
			smat.set_shader_parameter("albedo_tex", std.albedo_texture)
			smat.set_shader_parameter("use_albedo_tex", true)
			smat.set_shader_parameter("use_triplanar", std.uv1_triplanar)
			smat.set_shader_parameter("uv_scale", std.uv1_scale)
		smat.set_shader_parameter("metallic_val", std.metallic)
		smat.set_shader_parameter("roughness_val", std.roughness)
		if std.emission_enabled:
			smat.set_shader_parameter("emission_color", std.emission)
			smat.set_shader_parameter("emission_energy", std.emission_energy_multiplier)
	_dissolve_mat_cache[key] = smat
	return smat


func _enable_top_dissolve() -> void:
	_top_mesh_orig_mats.clear()
	for node in _top_layer_nodes:
		_collect_and_apply_dissolve(node)
	if _top_buildings_root != null:
		_collect_and_apply_dissolve(_top_buildings_root)


func _collect_and_apply_dissolve(node: Node) -> void:
	if node is MeshInstance3D:
		var mi: MeshInstance3D = node as MeshInstance3D
		if mi.mesh != null and not (mi.mesh is ImmediateMesh):
			var orig_override: Material = mi.material_override
			if orig_override != null:
				_top_mesh_orig_mats[mi.get_instance_id()] = {"mi": mi, "override": orig_override, "surfaces": []}
				mi.material_override = _get_or_create_dissolve_material(orig_override)
			else:
				var surf_count: int = mi.mesh.get_surface_count()
				var orig_surfs: Array = []
				for i in range(surf_count):
					var s_mat: Material = mi.get_surface_override_material(i)
					orig_surfs.append(s_mat)
					var active_mat: Material = mi.get_active_material(i)
					mi.set_surface_override_material(i, _get_or_create_dissolve_material(active_mat))
				_top_mesh_orig_mats[mi.get_instance_id()] = {"mi": mi, "override": null, "surfaces": orig_surfs}
	for child in node.get_children():
		_collect_and_apply_dissolve(child)


func _restore_top_materials() -> void:
	for entry_var in _top_mesh_orig_mats.values():
		var entry: Dictionary = entry_var as Dictionary
		var mi: MeshInstance3D = entry["mi"] as MeshInstance3D
		if not is_instance_valid(mi):
			continue
		var orig_override: Material = entry["override"] as Material
		if orig_override != null:
			mi.material_override = orig_override
		else:
			var orig_surfs: Array = entry["surfaces"] as Array
			for i in range(orig_surfs.size()):
				mi.set_surface_override_material(i, orig_surfs[i] as Material)
	_top_mesh_orig_mats.clear()


func toggle_valve_action() -> void:
	if _match_over or local_player_id < 0 or local_player_id >= _player_grids.size():
		return
	if _hovered_player == local_player_id and _hovered_cell.x >= 0 and _hovered_cell.y >= 0:
		var grid_h: Array = _player_grids[local_player_id]["bottom"]
		if str(grid_h[_hovered_cell.y][_hovered_cell.x]) == "valve":
			_send_intent("toggle_valve", {"x": _hovered_cell.x, "y": _hovered_cell.y})
			return
	var grid: Array = _player_grids[local_player_id]["bottom"]
	for gy in range(mini(grid.size(), grid_height)):
		var row: Array = grid[gy]
		for gx in range(mini(row.size(), grid_width)):
			if str(row[gx]) == "valve":
				_send_intent("toggle_valve", {"x": gx, "y": gy})
				return


func focus_on_alert() -> void:
	set_active_layer("top")
	if _camera_rig == null:
		return
	var target_pos: Vector3 = _inspector_target_pos if _inspector_active else _cell_to_world(local_player_id, int(float(grid_width) * 0.5), int(float(grid_height) * 0.5), "top")
	_camera_rig.global_position.x = target_pos.x
	_camera_rig.global_position.z = target_pos.z


func _connect_net_service() -> void:
	var net_service: Node = get_node_or_null("/root/NetService")
	if net_service == null:
		return
	if net_service.has_signal("snapshot_received"):
		net_service.connect("snapshot_received", Callable(self, "apply_snapshot"))
	if net_service.has_signal("match_restarted"):
		net_service.connect("match_restarted", Callable(self, "_on_match_restarted"))


func _on_match_restarted() -> void:
	_match_over = false
	_init_empty_grids()
	_sync_all_buildings()
	_rebuild_top_footprint_markers()


func _rebuild_top_footprint_markers() -> void:
	if _top_markers_mesh == null:
		return
	var imm: ImmediateMesh = ImmediateMesh.new()
	var has_lines: bool = false
	var half: float = CELL_SIZE * 0.43
	var marker_y: float = BOTTOM_Y + 0.03

	for pid in range(2):
		var top_grid: Array = _player_grids[pid]["top"]
		for gy in range(mini(top_grid.size(), grid_height)):
			var row: Array = top_grid[gy]
			for gx in range(mini(row.size(), grid_width)):
				var b_id: String = str(row[gx])
				if b_id == "":
					continue
				if not has_lines:
					imm.surface_begin(Mesh.PRIMITIVE_LINES)
					has_lines = true
				var center: Vector3 = _cell_to_world(pid, gx, gy, "bottom")
				var col: Color = Color(0.45, 0.85, 1.0, 0.55) if b_id == "vent_shaft" else Color(0.95, 0.82, 0.55, 0.35)
				if pid != local_player_id:
					col.a *= 0.6
				var p0: Vector3 = Vector3(center.x - half, marker_y, center.z - half)
				var p1: Vector3 = Vector3(center.x + half, marker_y, center.z - half)
				var p2: Vector3 = Vector3(center.x + half, marker_y, center.z + half)
				var p3: Vector3 = Vector3(center.x - half, marker_y, center.z + half)
				imm.surface_set_color(col)
				imm.surface_add_vertex(p0)
				imm.surface_set_color(col)
				imm.surface_add_vertex(p1)
				imm.surface_set_color(col)
				imm.surface_add_vertex(p1)
				imm.surface_set_color(col)
				imm.surface_add_vertex(p2)
				imm.surface_set_color(col)
				imm.surface_add_vertex(p2)
				imm.surface_set_color(col)
				imm.surface_add_vertex(p3)
				imm.surface_set_color(col)
				imm.surface_add_vertex(p3)
				imm.surface_set_color(col)
				imm.surface_add_vertex(p0)
	if has_lines:
		imm.surface_end()
	_top_markers_mesh.mesh = imm


func set_quality_preset(preset: String) -> void:
	if preset != "Low" and preset != "High":
		return
	quality_preset = preset
	_apply_quality_preset()
	quality_preset_changed.emit(quality_preset)


func toggle_quality_preset() -> String:
	var next_preset: String = "Low" if quality_preset == "High" else "High"
	set_quality_preset(next_preset)
	return quality_preset


func _apply_quality_preset() -> void:
	var is_high: bool = (quality_preset == "High")
	if _dir_light != null:
		_dir_light.shadow_enabled = is_high
	if _world_env != null and _world_env.environment != null:
		var env: Environment = _world_env.environment
		env.tonemap_mode = Environment.TONE_MAPPER_ACES
		env.glow_enabled = is_high
		env.glow_intensity = 0.65 if is_high else 0.25
		env.glow_bloom = 0.18 if is_high else 0.04
		env.fog_enabled = is_high
	for light_node in _quality_lights:
		if is_instance_valid(light_node):
			light_node.visible = is_high
	_update_steam_telegraphs()


func _update_environment_shift(delta: float) -> void:
	if _world_env == null or _world_env.environment == null:
		return
	var target_blend: float = 0.0 if active_layer == "top" else 1.0
	_env_blend = lerpf(_env_blend, target_blend, clampf(delta * 8.0, 0.0, 1.0))

	var env: Environment = _world_env.environment
	var top_ambient: Color = Color(0.24, 0.30, 0.42, 1.0)
	var bot_ambient: Color = Color(0.50, 0.29, 0.14, 1.0)
	env.ambient_light_color = top_ambient.lerp(bot_ambient, _env_blend)
	env.fog_light_color = Color(0.08, 0.12, 0.19, 1.0).lerp(Color(0.20, 0.11, 0.06, 1.0), _env_blend)
	if quality_preset == "High":
		env.fog_density = lerpf(0.012, 0.018, _env_blend)

	if env.sky != null and env.sky.sky_material is ProceduralSkyMaterial:
		var sky_mat: ProceduralSkyMaterial = env.sky.sky_material as ProceduralSkyMaterial
		sky_mat.sky_top_color = Color(0.04, 0.06, 0.12, 1.0).lerp(Color(0.11, 0.06, 0.03, 1.0), _env_blend)
		sky_mat.sky_horizon_color = Color(0.09, 0.13, 0.21, 1.0).lerp(Color(0.22, 0.12, 0.06, 1.0), _env_blend)
		sky_mat.ground_horizon_color = Color(0.06, 0.09, 0.14, 1.0).lerp(Color(0.16, 0.09, 0.05, 1.0), _env_blend)


func _build_inspector() -> void:
	_inspector_node = Node3D.new()
	_inspector_node.name = "AIInspector"
	add_child(_inspector_node)

	# Trenchcoat body + fedora silhouette
	_add_cyl(_inspector_node, 0.32, 0.42, 1.4, Vector3(0.0, 0.7, 0.0), Color(0.12, 0.13, 0.16), false)
	_add_cyl(_inspector_node, 0.22, 0.22, 0.35, Vector3(0.0, 1.55, 0.0), Color(0.75, 0.65, 0.55), false)
	_add_cyl(_inspector_node, 0.44, 0.44, 0.07, Vector3(0.0, 1.72, 0.0), Color(0.08, 0.08, 0.1), false)
	_add_cyl(_inspector_node, 0.23, 0.26, 0.25, Vector3(0.0, 1.85, 0.0), Color(0.08, 0.08, 0.1), false)

	# Flat ground-plane inspection cone sector at y = 0.05 pointing along -Z
	var cone: MeshInstance3D = MeshInstance3D.new()
	var cone_mesh: ImmediateMesh = ImmediateMesh.new()
	var radius: float = 5.5
	var half_angle: float = deg_to_rad(28.0)
	var segments: int = 12
	cone_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for s in range(segments):
		var a0: float = lerpf(-half_angle, half_angle, float(s) / float(segments))
		var a1: float = lerpf(-half_angle, half_angle, float(s + 1) / float(segments))
		cone_mesh.surface_add_vertex(Vector3(0.0, 0.0, 0.0))
		cone_mesh.surface_add_vertex(Vector3(sin(a0) * radius, 0.0, -cos(a0) * radius))
		cone_mesh.surface_add_vertex(Vector3(sin(a1) * radius, 0.0, -cos(a1) * radius))
	cone_mesh.surface_end()
	cone.mesh = cone_mesh
	cone.position = Vector3(0.0, 0.05, 0.0)
	_inspector_cone_mat = StandardMaterial3D.new()
	_inspector_cone_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_inspector_cone_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_inspector_cone_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_inspector_cone_mat.albedo_color = Color(1.0, 0.85, 0.35, 0.30)
	cone.material_override = _inspector_cone_mat
	_inspector_node.add_child(cone)

	_inspector_target_pos = _compute_inspector_patrol_pos(0, inspector_interval_ticks)
	_inspector_node.position = _inspector_target_pos


func _compute_inspector_patrol_pos(target_pid: int, timer_val: int) -> Vector3:
	var pid: int = clampi(target_pid, 0, 1)
	var origin: Vector3 = _district_origin(pid, TOP_Y)
	var total_w: float = float(grid_width) * CELL_SIZE
	var total_h: float = float(grid_height) * CELL_SIZE
	var center: Vector3 = origin + Vector3(total_w * 0.5, 0.0, total_h * 0.5)
	var progress: float = 1.0 - clampf(float(timer_val) / float(inspector_interval_ticks), 0.0, 1.0)
	var angle: float = progress * TAU
	var radius_x: float = total_w * 0.35
	var radius_z: float = total_h * 0.35
	return center + Vector3(cos(angle) * radius_x, 0.0, sin(angle) * radius_z)


func _update_inspector(delta: float) -> void:
	if _inspector_node == null:
		return
	var prev_pos: Vector3 = _inspector_node.position
	_inspector_node.position = prev_pos.lerp(_inspector_target_pos, clampf(delta * 5.0, 0.0, 1.0))
	var move_vec: Vector3 = _inspector_target_pos - _inspector_node.position
	move_vec.y = 0.0
	if move_vec.length_squared() > 0.002:
		var target_yaw: float = atan2(-move_vec.x, -move_vec.z)
		_inspector_node.rotation.y = lerp_angle(_inspector_node.rotation.y, target_yaw, clampf(delta * 6.0, 0.0, 1.0))
	if _inspector_cone_mat != null:
		var alert: bool = _inspector_active and _inspector_timer <= 10
		var target_col: Color = Color(1.0, 0.3, 0.2, 0.42) if alert else Color(1.0, 0.85, 0.35, 0.28)
		_inspector_cone_mat.albedo_color = _inspector_cone_mat.albedo_color.lerp(target_col, clampf(delta * 6.0, 0.0, 1.0))


func _get_steam_particle_texture() -> Texture2D:
	if _steam_particle_tex != null:
		return _steam_particle_tex
	var grad: Gradient = Gradient.new()
	grad.set_color(0, Color(1.0, 1.0, 1.0, 0.78))
	grad.set_color(1, Color(1.0, 1.0, 1.0, 0.0))
	var tex: GradientTexture2D = GradientTexture2D.new()
	tex.width = 64
	tex.height = 64
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(0.95, 0.5)
	tex.gradient = grad
	_steam_particle_tex = tex
	return _steam_particle_tex


func _get_steam_scale_curve() -> CurveTexture:
	if _steam_scale_curve != null:
		return _steam_scale_curve
	var curve: Curve = Curve.new()
	curve.add_point(Vector2(0.0, 0.42))
	curve.add_point(Vector2(0.45, 1.15))
	curve.add_point(Vector2(1.0, 1.75))
	var ctex: CurveTexture = CurveTexture.new()
	ctex.curve = curve
	_steam_scale_curve = ctex
	return _steam_scale_curve


func _get_steam_quad_mesh() -> QuadMesh:
	if _steam_quad_mesh != null:
		return _steam_quad_mesh
	var quad: QuadMesh = QuadMesh.new()
	quad.size = Vector2(0.95, 0.95)
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	mat.vertex_color_use_as_albedo = true
	mat.albedo_texture = _get_steam_particle_texture()
	mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	quad.material = mat
	_steam_quad_mesh = quad
	return _steam_quad_mesh


func _create_steam_column(player_id: int, gx: int, gy: int) -> Node3D:
	var col_root: Node3D = Node3D.new()
	col_root.position = _cell_to_world(player_id, gx, gy, "top") + Vector3(0.0, 1.78, 0.0)

	var particles: GPUParticles3D = GPUParticles3D.new()
	particles.name = "SteamParticles"
	particles.amount = 48
	particles.lifetime = 2.4
	particles.randomness = 0.35
	particles.emitting = false

	var pmat: ParticleProcessMaterial = ParticleProcessMaterial.new()
	pmat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pmat.emission_sphere_radius = 0.28
	pmat.direction = Vector3(0.0, 1.0, 0.0)
	pmat.spread = 16.0
	pmat.initial_velocity_min = 0.65
	pmat.initial_velocity_max = 1.25
	pmat.gravity = Vector3(0.10, 0.28, 0.05)
	pmat.damping_min = 0.25
	pmat.damping_max = 0.55
	pmat.scale_min = 0.55
	pmat.scale_max = 1.15
	pmat.scale_curve = _get_steam_scale_curve()
	pmat.color = Color(0.84, 0.90, 0.96, 0.35)

	var life_grad: Gradient = Gradient.new()
	life_grad.set_color(0, Color(1.0, 1.0, 1.0, 0.0))
	life_grad.add_point(0.18, Color(1.0, 1.0, 1.0, 1.0))
	life_grad.add_point(0.68, Color(1.0, 1.0, 1.0, 0.75))
	life_grad.set_color(life_grad.get_point_count() - 1, Color(1.0, 1.0, 1.0, 0.0))
	var life_tex: GradientTexture1D = GradientTexture1D.new()
	life_tex.gradient = life_grad
	pmat.color_ramp = life_tex

	particles.process_material = pmat
	particles.draw_pass_1 = _get_steam_quad_mesh()
	col_root.add_child(particles)

	var glow_light: OmniLight3D = OmniLight3D.new()
	glow_light.name = "VentGlowLight"
	glow_light.position = Vector3(0.0, 0.16, 0.0)
	glow_light.light_color = Color(1.0, 0.38, 0.14)
	glow_light.light_energy = 0.0
	glow_light.omni_range = 2.8
	glow_light.omni_attenuation = 1.4
	glow_light.shadow_enabled = false
	glow_light.visible = false
	col_root.add_child(glow_light)
	return col_root


func _update_steam_telegraphs() -> void:
	var is_high: bool = (quality_preset == "High")
	var quality_mult: float = 1.0 if is_high else 0.35
	for s_key in _steam_nodes.keys():
		var entry: Dictionary = _steam_nodes[s_key]
		var steam_col: Node3D = entry["node"]
		var pid: int = int(entry["pid"])
		var b_key: String = str(entry["b_key"])

		var steam_val: float = 0.0
		if pid == local_player_id and pid >= 0 and pid < _player_steam.size():
			steam_val = _player_steam[pid]
		else:
			# Rival: only the public, quantized plume level of this specific vent.
			steam_val = float(int(_vent_levels.get(s_key, 0))) / float(_visible_steam_levels) * max_steam_pressure
		var intensity: float = clampf(steam_val / max_steam_pressure, 0.0, 1.0)
		var danger: float = clampf((intensity - 0.55) / 0.45, 0.0, 1.0)

		var particles: GPUParticles3D = steam_col.get_node_or_null("SteamParticles") as GPUParticles3D
		var glow_light: OmniLight3D = steam_col.get_node_or_null("VentGlowLight") as OmniLight3D
		if intensity <= 0.01:
			if particles != null:
				particles.emitting = false
			if glow_light != null:
				glow_light.visible = false
		else:
			if particles != null:
				particles.emitting = true
				particles.amount_ratio = clampf(lerpf(0.22, 1.0, maxf(intensity, danger)) * quality_mult, 0.08, 1.0)
				var pmat: ParticleProcessMaterial = particles.process_material as ParticleProcessMaterial
				if pmat != null:
					pmat.initial_velocity_min = lerpf(0.55, 1.45, intensity)
					pmat.initial_velocity_max = lerpf(1.05, 2.45, intensity)
					pmat.scale_min = lerpf(0.45, 0.85, danger)
					pmat.scale_max = lerpf(0.95, 1.65, danger)
					var normal_col: Color = Color(0.84, 0.90, 0.96, 0.28 + intensity * 0.24)
					var leak_col: Color = Color(1.0, 0.48, 0.24, 0.55 + danger * 0.30)
					pmat.color = normal_col.lerp(leak_col, danger)
			if glow_light != null:
				glow_light.visible = danger > 0.02
				glow_light.omni_range = 2.8 if is_high else 1.6
				glow_light.light_energy = danger * (2.2 if is_high else 1.2) * (0.9 + 0.1 * sin(_anim_time * 12.0 + float(pid)))

		if _building_nodes.has(b_key) and _building_base_pos.has(b_key):
			var vent_node: Node3D = _building_nodes[b_key]
			var base_pos: Vector3 = _building_base_pos[b_key]
			if danger > 0.0:
				var amp: float = 0.06 * danger
				vent_node.position = base_pos + Vector3(sin(_anim_time * 42.0) * amp, 0.0, cos(_anim_time * 37.0) * amp)
				_tint_vent_node(vent_node, danger)
			else:
				vent_node.position = base_pos
				_tint_vent_node(vent_node, 0.0)


func _tint_vent_node(vent_node: Node3D, danger: float) -> void:
	_catalog.call("tint_vent_node", vent_node, danger)
