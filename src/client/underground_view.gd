extends Node3D
# The underground layer, seen when the camera goes down: solid rock under the whole island, your dug
# tunnels carved out of it, the streets and your buildings traced on the rock as a map, hatches, and
# the rooms (vats, copper stills, barrels, bars) lit by their own warm lamps.
# Everything here renders on visual layer 2 and is lit only by lights on layer 2.

const CityMapScript = preload("res://src/sim/city_map.gd")

const LAYER: int = 2
const FLOOR_Y: float = -4.0
const ROCK_H: float = 1.5
const WOOD: Color = Color(0.42, 0.27, 0.15)
const DARK_WOOD: Color = Color(0.25, 0.15, 0.08)
const COPPER: Color = Color(0.85, 0.48, 0.25)
const IRON: Color = Color(0.22, 0.22, 0.24)
const PURPLE: Color = Color(0.72, 0.42, 1.0)

var view: Node3D = null # CityView: coordinates, data, map
var tile: float = 2.0
var dug: Dictionary = {} # Vector2i -> true (own tiles)
var _rock_cols: Dictionary = {} # Vector2i -> the rock colour a dug tile had
var _dig_version: int = -1
var _rock: MultiMesh = null
var _rock_index: Dictionary = {} # Vector2i -> instance index
var _rock_xf: Array[Transform3D] = []
var _bulbs: MultiMeshInstance3D = null
var _rooms: Dictionary = {} # id -> Node3D
var _outlines: Node3D = null
var _outline_key: String = ""
var _ghost: MeshInstance3D = null
var _ghost_mat: StandardMaterial3D = null
var _rect_mm: MultiMeshInstance3D = null
var _lantern: DirectionalLight3D = null
var _timber: Node3D = null


func top_y() -> float:
	return FLOOR_Y + ROCK_H


func setup(city_view: Node3D) -> void:
	view = city_view
	tile = float(view.get("TILE"))
	var map: CityMapScript = view.get("map")
	# Rock: one block per land tile; dug tiles shrink to nothing.
	var rock_mat: StandardMaterial3D = StandardMaterial3D.new()
	rock_mat.vertex_color_use_as_albedo = true
	rock_mat.roughness = 1.0
	var noise: FastNoiseLite = FastNoiseLite.new()
	noise.frequency = 0.08
	var tex: NoiseTexture2D = NoiseTexture2D.new()
	tex.noise = noise
	tex.seamless = true
	tex.width = 128
	tex.height = 128
	rock_mat.albedo_texture = tex
	rock_mat.uv1_triplanar = true
	rock_mat.uv1_world_triplanar = true
	rock_mat.uv1_scale = Vector3.ONE * 0.35
	var rock_mesh: BoxMesh = BoxMesh.new()
	rock_mesh.size = Vector3(tile, ROCK_H, tile)
	rock_mesh.material = rock_mat
	_rock = MultiMesh.new()
	_rock.transform_format = MultiMesh.TRANSFORM_3D
	_rock.use_colors = true
	_rock.mesh = rock_mesh
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = 1920
	var tiles: Array[Vector2i] = []
	for y in range(map.height):
		for x in range(map.width):
			if map.is_land(Vector2i(x, y)):
				tiles.append(Vector2i(x, y))
	_rock.instance_count = tiles.size()
	for i in range(tiles.size()):
		var xf: Transform3D = Transform3D(Basis.IDENTITY, _world(tiles[i]) + Vector3(0, FLOOR_Y + ROCK_H * 0.5, 0))
		_rock_index[tiles[i]] = i
		_rock_xf.append(xf)
		_rock.set_instance_transform(i, xf)
		var v: float = rng.randf_range(0.85, 1.1)
		var road: bool = map.is_road(tiles[i]) # streets show on the rock: the city above as a map
		var c: Color = Color(0.62, 0.5, 0.38) if road else Color(0.46, 0.32, 0.2)
		_rock.set_instance_color(i, c * v)
	_add_mmi(_rock, true)
	# Floor of the tunnels: packed earth and planks.
	var size: Vector2 = Vector2(float(map.width) * tile, float(map.height) * tile)
	var sea_origin: Vector3 = _world(Vector2i(map.width / 2, map.height / 2)) + Vector3(-tile * 0.5, FLOOR_Y, -tile * 0.5)
	# Under the sea there is only black water.
	var sea_mat: StandardMaterial3D = StandardMaterial3D.new()
	sea_mat.albedo_color = Color(0.02, 0.04, 0.07)
	sea_mat.metallic = 0.6
	sea_mat.roughness = 0.2
	var sea: MeshInstance3D = MeshInstance3D.new()
	var sea_plane: PlaneMesh = PlaneMesh.new()
	sea_plane.size = size * 3.0
	sea_plane.material = sea_mat
	sea.mesh = sea_plane
	sea.position = sea_origin
	sea.layers = LAYER
	add_child(sea)
	# A lantern-like key light for the whole layer (the moon does not reach down here).
	_lantern = DirectionalLight3D.new()
	_lantern.light_color = Color(1.0, 0.82, 0.6)
	_lantern.light_energy = 0.55
	_lantern.rotation_degrees = Vector3(-62, 35, 0)
	_lantern.light_cull_mask = LAYER
	_lantern.shadow_enabled = false
	add_child(_lantern)
	_outlines = Node3D.new()
	add_child(_outlines)
	_build_cursors()


func _world(t: Vector2i) -> Vector3:
	return view.call("tile_to_world", Vector2(t))


func _add_mmi(mm: MultiMesh, shadows: bool) -> MultiMeshInstance3D:
	var mmi: MultiMeshInstance3D = MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.layers = LAYER
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)
	return mmi


func _mat(c: Color, emission: float = 0.0, metallic: float = 0.0) -> StandardMaterial3D:
	var m: StandardMaterial3D = StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = 0.6 if metallic > 0.0 else 0.85
	m.metallic = metallic
	if c == WOOD or c == DARK_WOOD:
		m.albedo_texture = load("res://assets/period/wood_texture.tres")
		m.uv1_triplanar = true
		m.uv1_scale = Vector3.ONE * 1.5
	if emission > 0.0:
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = emission
	return m


func _part(parent: Node3D, mesh: Mesh, pos: Vector3, mat: Material, rot: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var mi: MeshInstance3D = MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.rotation = rot
	mi.layers = LAYER
	parent.add_child(mi)
	return mi


func _box(parent: Node3D, size: Vector3, pos: Vector3, c: Color, emission: float = 0.0) -> MeshInstance3D:
	var m: BoxMesh = BoxMesh.new()
	m.size = size
	return _part(parent, m, pos + Vector3(0, size.y * 0.5, 0), _mat(c, emission))


func _cyl(parent: Node3D, r: float, h: float, pos: Vector3, c: Color, metallic: float = 0.0, rot: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var m: CylinderMesh = CylinderMesh.new()
	m.top_radius = r
	m.bottom_radius = r
	m.height = h
	m.radial_segments = 14
	var off: Vector3 = Vector3(0, h * 0.5, 0) if rot == Vector3.ZERO else Vector3.ZERO
	return _part(parent, m, pos + off, _mat(c, 0.0, metallic), rot)


func _sphere(parent: Node3D, r: float, pos: Vector3, c: Color, metallic: float = 0.0) -> MeshInstance3D:
	var m: SphereMesh = SphereMesh.new()
	m.radius = r
	m.height = r * 2.0
	m.radial_segments = 14
	m.rings = 8
	return _part(parent, m, pos, _mat(c, 0.0, metallic))


func _lamp(parent: Node3D, pos: Vector3, c: Color, energy: float, reach: float) -> void:
	var l: OmniLight3D = OmniLight3D.new()
	l.light_color = c
	l.light_energy = energy
	l.omni_range = reach
	l.light_cull_mask = LAYER
	l.position = pos
	parent.add_child(l)
	_sphere(parent, 0.06, pos, c.lightened(0.3)).material_override = _mat(c.lightened(0.3), 6.0)


# ---------------------------------------------------------------- snapshot

func apply(snap: Dictionary, me: Dictionary, own_surface: Array, rooms: Array) -> void:
	var ver: int = int(me.get("dig_version", -1))
	if ver != _dig_version:
		_dig_version = ver
		_rebuild_dug(me.get("dug", []))
	_refresh_rooms(rooms)
	_refresh_outlines(own_surface)


func _rebuild_dug(list: Array) -> void:
	var map: CityMapScript = view.get("map")
	var fresh: Dictionary = {}
	for idx_var in list:
		var idx: int = int(idx_var)
		fresh[Vector2i(idx % map.width, floori(float(idx) / float(map.width)))] = true
	for t_var in dug.keys():
		if not fresh.has(t_var) and _rock_index.has(t_var):
			_rock.set_instance_transform(int(_rock_index[t_var]), _rock_xf[int(_rock_index[t_var])])
			_rock.set_instance_color(int(_rock_index[t_var]), _rock_cols.get(t_var, Color(0.46, 0.32, 0.2)))
	for t_var2 in fresh.keys():
		if _rock_index.has(t_var2):
			var xf: Transform3D = _rock_xf[int(_rock_index[t_var2])]
			var i2: int = int(_rock_index[t_var2])
			if not dug.has(t_var2):
				_rock_cols[t_var2] = _rock.get_instance_color(i2)
			# A dug tile keeps a thin slab of its rock as the tunnel floor: packed earth and planks.
			var t2: Vector2i = t_var2
			var floor_h: float = 0.06
			_rock.set_instance_transform(i2, Transform3D(Basis().scaled(Vector3(1.0, floor_h / ROCK_H, 1.0)), Vector3(xf.origin.x, FLOOR_Y + floor_h * 0.5 + 0.02, xf.origin.z)))
			_rock.set_instance_color(i2, Color(0.78, 0.6, 0.4) * (0.9 + 0.1 * float((t2.x * 7 + t2.y * 3) % 3)))
	dug = fresh
	_rebuild_timber()
	# Bulbs along the tunnels: a warm dot every other tile.
	if _bulbs != null:
		_bulbs.queue_free()
		_bulbs = null
	var xforms: Array[Transform3D] = []
	for t_var3 in dug.keys():
		var t: Vector2i = t_var3
		if (t.x + t.y) % 2 == 0:
			xforms.append(Transform3D(Basis.IDENTITY, _world(t) + Vector3(0, FLOOR_Y + 1.1, 0)))
	if not xforms.is_empty():
		var bulb: SphereMesh = SphereMesh.new()
		bulb.radius = 0.07
		bulb.height = 0.14
		bulb.material = _mat(Color(1.0, 0.78, 0.45), 5.0)
		var mm: MultiMesh = MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = bulb
		mm.instance_count = xforms.size()
		for i in range(xforms.size()):
			mm.set_instance_transform(i, xforms[i])
		_bulbs = _add_mmi(mm, false)


func _rebuild_timber() -> void:
	if _timber != null:
		_timber.queue_free()
	_timber = Node3D.new()
	add_child(_timber)
	var transforms: Array[Transform3D] = []
	for value in dug.keys():
		var t: Vector2i = value
		if (t.x + t.y) % 2 != 0:
			continue
		var p: Vector3 = _world(t) + Vector3(0,FLOOR_Y,0)
		# Cutaway framing leaves the centre open so rooms and paths remain readable.
		for side in [-1.0,1.0]:
			transforms.append(Transform3D(Basis().scaled(Vector3(0.10,0.95,0.10)),p+Vector3(side*tile*0.43,0.475,0)))
		transforms.append(Transform3D(Basis().scaled(Vector3(tile*0.92,0.10,0.10)),p+Vector3(0,0.98,0)))
	var mesh: BoxMesh = BoxMesh.new()
	mesh.size = Vector3.ONE
	mesh.material = load("res://assets/period/wood.tres")
	var mm: MultiMesh = MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = transforms.size()
	for i in range(transforms.size()):
		mm.set_instance_transform(i,transforms[i])
	var mi: MultiMeshInstance3D = MultiMeshInstance3D.new()
	mi.multimesh = mm
	mi.layers = LAYER
	_timber.add_child(mi)


func _refresh_rooms(rooms: Array) -> void:
	var seen: Dictionary = {}
	for e_var in rooms:
		var e: Dictionary = e_var
		var id: int = int(e["id"])
		seen[id] = true
		if not _rooms.has(id):
			_rooms[id] = _build_room(e)
		var node: Node3D = _rooms[id]
		var lbl: Label3D = node.get_node("Label")
		var status: String = str(e.get("status", "ok"))
		var data: Object = view.get("data")
		var def: Dictionary = data.call("building_def", str(e["type"]))
		var name_txt: String = str(def.get("short", def["name"]))
		var extra: String = ""
		if not bool(e.get("hatch", true)):
			extra = "\nНет люка"
		elif status != "ok":
			var hovered: Vector2i = view.get("hovered_tile")
			var rect: Rect2i = view.call("building_rect", e)
			extra = "\n" + str(view.call("_status_word", status, e)) if rect.has_point(hovered) else " !"
		lbl.text = name_txt + extra
		lbl.modulate = Color(1.0, 0.9, 0.7) if extra == "" else Color(1.0, 0.55, 0.4)
	for id_var in _rooms.keys():
		if not seen.has(id_var):
			(_rooms[id_var] as Node3D).queue_free()
			_rooms.erase(id_var)


# Your street buildings traced on the rock: where the doors (hatches) and shop fronts are.
func _refresh_outlines(own: Array) -> void:
	var key: String = ""
	for e_var in own:
		var e: Dictionary = e_var
		key += "%d:%d|" % [int(e["id"]), int(e.get("net", -1))]
	if key == _outline_key:
		return
	_outline_key = key
	for c in _outlines.get_children():
		c.queue_free()
	var y: float = top_y() + 0.03
	var data: Object = view.get("data")
	for e_var2 in own:
		var e2: Dictionary = e_var2
		var r: Rect2i = view.call("building_rect", e2)
		var hatch: bool = int(e2.get("net", -1)) >= 0
		var c2: Color = Color(1.0, 0.8, 0.35) if hatch else Color(0.75, 0.72, 0.65)
		var center: Vector3 = view.call("rect_center", r)
		var w: float = tile * float(r.size.x) - 0.2
		var d: float = tile * float(r.size.y) - 0.2
		var root: Node3D = Node3D.new()
		root.position = Vector3(center.x, y, center.z)
		_outlines.add_child(root)
		for side in [[Vector3(w, 0.04, 0.07), Vector3(0, 0, -d * 0.5)], [Vector3(w, 0.04, 0.07), Vector3(0, 0, d * 0.5)],
				[Vector3(0.07, 0.04, d), Vector3(-w * 0.5, 0, 0)], [Vector3(0.07, 0.04, d), Vector3(w * 0.5, 0, 0)]]:
			_box(root, side[0], side[1], c2, 1.5 if hatch else 0.3)
		var l: Label3D = _label(26, Vector3(0, 0.5, 0))
		var def: Dictionary = data.call("building_def", str(e2["type"]))
		l.text = str(def.get("short", def["name"])) + (" · люк" if hatch else "")
		l.modulate = c2
		root.add_child(l)


func _label(size: int, pos: Vector3) -> Label3D:
	var l: Label3D = Label3D.new()
	l.font = preload("res://assets/fonts/Oswald.ttf")
	l.font_size = size
	l.outline_size = 10
	l.outline_modulate = Color("#071315")
	l.pixel_size = 0.015
	l.fixed_size = false
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.render_priority = 10
	l.layers = LAYER
	l.position = pos
	return l


# ---------------------------------------------------------------- rooms: hand-built props

func _build_room(e: Dictionary) -> Node3D:
	var r: Rect2i = view.call("building_rect", e)
	var c: Vector3 = view.call("rect_center", r)
	var root: Node3D = make_props(str(e["type"]), r.size)
	root.position = Vector3(c.x, FLOOR_Y, c.z)
	add_child(root)
	var l: Label3D = _label(30, Vector3(0, 1.9, 0))
	l.name = "Label"
	root.add_child(l)
	return root


# The room's furniture for a footprint of `size` tiles, centred on the root (also used for HUD icons).
func make_props(type_id: String, size: Vector2i) -> Node3D:
	var root: Node3D = Node3D.new()
	var w: float = tile * float(size.x)
	var d: float = tile * float(size.y)
	# Brick-red rug marks the room's footprint.
	var floor_mesh: MeshInstance3D = _box(root, Vector3(w - 0.25, 0.03, d - 0.25), Vector3.ZERO, Color(0.32, 0.12, 0.1))
	floor_mesh.material_override = load("res://assets/period/wood.tres")
	var long_x: bool = size.x >= size.y
	match type_id:
		"mash_vat":
			_cyl(root, 0.55, 0.85, Vector3(0, 0.03, 0), WOOD)
			_cyl(root, 0.57, 0.06, Vector3(0, 0.2, 0), IRON, 0.6)
			_cyl(root, 0.57, 0.06, Vector3(0, 0.7, 0), IRON, 0.6)
			_cyl(root, 0.5, 0.02, Vector3(0, 0.88, 0), Color(0.75, 0.62, 0.35))
			_box(root, Vector3(0.3, 0.3, 0.3), Vector3(0.6, 0.03, 0.55), DARK_WOOD)
		"still":
			_box(root, Vector3(0.6, 0.35, 0.6), Vector3(0, 0.03, 0), Color(0.3, 0.28, 0.27))
			_box(root, Vector3(0.3, 0.12, 0.05), Vector3(0, 0.08, 0.31), Color(1.0, 0.45, 0.15), 5.0)
			_sphere(root, 0.36, Vector3(0, 0.68, 0), COPPER, 0.8)
			_cyl(root, 0.06, 0.5, Vector3(0, 0.95, 0), COPPER, 0.8)
			_cyl(root, 0.04, 0.8, Vector3(0.35, 1.25, 0), COPPER, 0.8, Vector3(0, 0, deg_to_rad(70)))
			_cyl(root, 0.2, 0.5, Vector3(0.65, 0.03, 0), COPPER.darkened(0.2), 0.7)
			_lamp(root, Vector3(0, 0.5, 0.4), Color(1.0, 0.5, 0.2), 1.2, 2.5)
		"liquor_room":
			var axis: Vector3 = Vector3(1, 0, 0) if long_x else Vector3(0, 0, 1)
			_box(root, Vector3(1.8, 0.45, 0.6) if long_x else Vector3(0.6, 0.45, 1.8), -axis.cross(Vector3.UP) * 0.5, DARK_WOOD)
			for i in range(7):
				var p: Vector3 = axis * (-0.75 + 0.25 * float(i)) - axis.cross(Vector3.UP) * 0.5 + Vector3(0, 0.45, 0)
				_cyl(root, 0.05, 0.22, p, Color(0.9, 0.3, 0.5).lerp(Color(0.95, 0.75, 0.3), float(i % 3) / 2.0), 0.2)
			_cyl(root, 0.4, 0.7, axis * 0.6 + axis.cross(Vector3.UP) * 0.4, WOOD)
			_cyl(root, 0.4, 0.7, -axis * 0.6 + axis.cross(Vector3.UP) * 0.4, WOOD)
		"whiskey_still":
			var ax: Vector3 = Vector3(1, 0, 0) if long_x else Vector3(0, 0, 1)
			_cyl(root, 0.3, 1.6, ax * -0.6, COPPER, 0.8)
			_cyl(root, 0.22, 1.9, ax * 0.1, COPPER, 0.8)
			_sphere(root, 0.45, ax * 0.85 + Vector3(0, 0.5, 0), COPPER, 0.8)
			_box(root, Vector3(0.7, 0.3, 0.7), ax * 0.85, Color(0.3, 0.28, 0.27))
			_box(root, Vector3(0.3, 0.1, 0.05), ax * 0.85 + Vector3(0, 0.08, 0.36), Color(1.0, 0.45, 0.15), 5.0)
			_lamp(root, ax * 0.85 + Vector3(0, 0.4, 0.5), Color(1.0, 0.5, 0.2), 1.4, 3.0)
		"aging_cellar":
			for row in range(3):
				for col in range(4):
					for lvl in range(2):
						var p2: Vector3 = Vector3(-1.2 + 0.8 * float(col), 0.33 + 0.6 * float(lvl), -1.0 + 1.0 * float(row))
						_cyl(root, 0.3, 0.7, p2, WOOD.lerp(DARK_WOOD, float((row + col + lvl) % 3) * 0.3), 0.0, Vector3(deg_to_rad(90), 0, 0))
			_lamp(root, Vector3(0, 1.4, 0), Color(1.0, 0.75, 0.45), 1.0, 4.0)
		"speakeasy":
			_box(root, Vector3(1.3, 0.55, 0.3), Vector3(0, 0.03, -0.5), DARK_WOOD)
			_box(root, Vector3(1.3, 0.6, 0.12), Vector3(0, 0.03, -0.85), WOOD)
			for i2 in range(5):
				_cyl(root, 0.04, 0.2, Vector3(-0.5 + 0.25 * float(i2), 0.66, -0.85), Color(0.72, 0.45, 0.9), 0.3)
				_cyl(root, 0.09, 0.35, Vector3(-0.5 + 0.25 * float(i2), 0.03, -0.25), Color(0.5, 0.1, 0.1))
			_cyl(root, 0.25, 0.45, Vector3(0.35, 0.03, 0.45), DARK_WOOD)
			_cyl(root, 0.25, 0.45, Vector3(-0.4, 0.03, 0.5), DARK_WOOD)
			_lamp(root, Vector3(0, 1.0, 0), Color(1.0, 0.7, 0.4), 1.6, 3.0)
		"jazz_club":
			var ax2: Vector3 = Vector3(1, 0, 0) if long_x else Vector3(0, 0, 1)
			var side: Vector3 = ax2.cross(Vector3.UP)
			_box(root, Vector3(1.4, 0.2, 1.2) if long_x else Vector3(1.2, 0.2, 1.4), -ax2 * 0.9, Color(0.35, 0.1, 0.12))
			_box(root, Vector3(0.6, 0.45, 0.4), -ax2 * 1.0 + side * 0.2 + Vector3(0, 0.2, 0), Color(0.05, 0.05, 0.06))
			for i3 in range(3):
				_cyl(root, 0.25, 0.45, ax2 * (0.2 + 0.55 * float(i3)) + side * (0.45 if i3 % 2 == 0 else -0.45), DARK_WOOD)
			_lamp(root, -ax2 * 0.9 + Vector3(0, 1.1, 0), Color(1.0, 0.35, 0.45), 2.0, 3.5)
			_lamp(root, ax2 * 0.7 + Vector3(0, 1.0, 0), Color(1.0, 0.75, 0.45), 1.2, 3.0)
		"stash":
			_box(root, Vector3(0.55, 0.45, 0.55), Vector3(-0.3, 0.03, -0.3), WOOD)
			_box(root, Vector3(0.55, 0.45, 0.55), Vector3(0.35, 0.03, -0.25), WOOD.darkened(0.15))
			_box(root, Vector3(0.5, 0.4, 0.5), Vector3(-0.25, 0.48, -0.3), WOOD.lightened(0.1))
			_box(root, Vector3(0.5, 0.4, 0.5), Vector3(0.2, 0.03, 0.4), WOOD)
		_:
			_box(root, Vector3(w * 0.6, 0.6, d * 0.6), Vector3.ZERO, PURPLE)
	return root


# ---------------------------------------------------------------- cursors

func _build_cursors() -> void:
	_ghost_mat = StandardMaterial3D.new()
	_ghost_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ghost_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ghost_mat.albedo_color = Color(0.3, 0.9, 0.4, 0.45)
	_ghost = MeshInstance3D.new()
	_ghost.mesh = BoxMesh.new()
	_ghost.material_override = _ghost_mat
	_ghost.layers = LAYER
	_ghost.visible = false
	add_child(_ghost)
	var quad: BoxMesh = BoxMesh.new()
	quad.size = Vector3(tile * 0.92, 0.05, tile * 0.92)
	var qm: StandardMaterial3D = StandardMaterial3D.new()
	qm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	qm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	qm.vertex_color_use_as_albedo = true
	quad.material = qm
	var mm: MultiMesh = MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = quad
	_rect_mm = _add_mmi(mm, false)


func show_ghost(r: Rect2i, ok: bool) -> void:
	(_ghost.mesh as BoxMesh).size = Vector3(tile * float(r.size.x) - 0.1, 1.0, tile * float(r.size.y) - 0.1)
	var c: Vector3 = view.call("rect_center", r)
	_ghost.position = Vector3(c.x, FLOOR_Y + 0.5, c.z)
	_ghost_mat.albedo_color = Color(0.3, 0.9, 0.4, 0.45) if ok else Color(0.95, 0.25, 0.2, 0.45)
	_ghost.visible = true


func hide_cursors() -> void:
	_ghost.visible = false
	_rect_mm.multimesh.instance_count = 0


# Dig preview: tiles of the rectangle, green where the shovel can go, grey where already dug.
func show_rect(tiles: Array[Vector2i], colors: Array[Color]) -> void:
	var mm: MultiMesh = _rect_mm.multimesh
	mm.instance_count = tiles.size()
	for i in range(tiles.size()):
		var y: float = FLOOR_Y + 0.05 if dug.has(tiles[i]) else top_y() + 0.05
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, _world(tiles[i]) + Vector3(0, y, 0)))
		mm.set_instance_color(i, colors[i])


# The tunnels keep their own light whatever the hour above: lamp-lit earth, warm and close.
func make_environment() -> Environment:
	var env: Environment = Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.035, 0.025, 0.02)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.62, 0.48, 0.34)
	env.ambient_light_energy = 0.55
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_exposure = 1.1
	env.glow_enabled = true
	env.glow_intensity = 0.7
	env.glow_bloom = 0.05
	env.fog_enabled = true
	env.fog_light_color = Color(0.08, 0.05, 0.035)
	env.fog_density = 0.012
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.1
	env.adjustment_contrast = 1.08
	return env
