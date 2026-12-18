extends Node
# Renders HUD icons from the game's own 3D models (Kenney kit buildings, the underground props,
# the truck), each in a tiny SubViewport with its own world, once. Icons look like the map.

const KitScript = preload("res://src/client/kit.gd")
const UndergroundScript = preload("res://src/client/underground_view.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")

const SIZE: int = 112

var _kit: KitScript = null
var _data: GameDataScript = null
var _props: UndergroundScript = null
var _icons: Dictionary = {} # key -> ViewportTexture


func setup(data: GameDataScript) -> void:
	_data = data
	_kit = KitScript.new()
	_kit.load_visuals()
	_props = UndergroundScript.new() # used only as a props builder, never added to the tree


# Icon of a building type ("dig" = the shovel, "truck" = a truck). Rendered on first request.
func icon(key: String) -> Texture2D:
	if _icons.has(key):
		return _icons[key]
	var vp: SubViewport = SubViewport.new()
	vp.size = Vector2i(SIZE, SIZE)
	vp.own_world_3d = true
	vp.transparent_bg = true
	vp.msaa_3d = Viewport.MSAA_4X
	vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	add_child(vp)
	var stage: Node3D = Node3D.new()
	vp.add_child(stage)
	var subject: Node3D = _subject(key)
	stage.add_child(subject)
	var aabb: AABB = _bounds(subject)
	var sun: DirectionalLight3D = DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -35, 0)
	sun.light_energy = 1.3
	sun.light_cull_mask = 0xFFFFF
	stage.add_child(sun)
	var fill: DirectionalLight3D = DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-20, 150, 0)
	fill.light_energy = 0.45
	fill.light_color = Color(0.75, 0.8, 1.0)
	fill.light_cull_mask = 0xFFFFF
	stage.add_child(fill)
	var env: Environment = Environment.new()
	env.background_mode = Environment.BG_CLEAR_COLOR
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.75, 0.72, 0.7)
	env.ambient_light_energy = 0.7
	var we: WorldEnvironment = WorldEnvironment.new()
	we.environment = env
	stage.add_child(we)
	var cam: Camera3D = Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.cull_mask = 0xFFFFF
	var radius: float = maxf(0.5, aabb.size.length() * 0.5)
	cam.size = radius * 1.75
	var center: Vector3 = aabb.get_center()
	var dir: Vector3 = Vector3(1.0, 0.95, 1.0).normalized()
	cam.position = center + dir * radius * 4.0
	stage.add_child(cam)
	cam.look_at(center, Vector3.UP)
	cam.current = true
	var tex: ViewportTexture = vp.get_texture()
	_icons[key] = tex
	return tex


func _subject(key: String) -> Node3D:
	if key == "truck":
		var truck: Dictionary = (_kit.visuals.get("truck", {}) as Dictionary).duplicate()
		truck["length"] = 1.6
		return _kit.vehicle(truck)
	if key == "dig":
		var root: Node3D = Node3D.new()
		var rock: Color = Color(0.3, 0.25, 0.2)
		for p in [Vector3(-0.6, 0, -0.6), Vector3(0.6, 0, -0.6), Vector3(-0.6, 0, 0.6)]:
			var b: MeshInstance3D = _props._box(root, Vector3(1.15, 0.9, 1.15), p, rock)
			b.layers = 1
		_props._box(root, Vector3(1.15, 0.05, 1.15), Vector3(0.6, 0, 0.6), Color(0.55, 0.4, 0.25))
		_props._cyl(root, 0.05, 1.4, Vector3(0.6, 0.6, 0.6), Color(0.45, 0.3, 0.18), 0.0, Vector3(0, 0, deg_to_rad(35)))
		_props._box(root, Vector3(0.35, 0.05, 0.25), Vector3(0.95, 0.05, 0.6), Color(0.6, 0.6, 0.62))
		return root
	if key == "road": # a crossroads piece of the road kit
		var road: Node3D = Node3D.new()
		var piece: Node3D = _kit.instance("roads/road-crossroad")
		piece.scale = Vector3.ONE * _kit.kit_scale()
		road.add_child(piece)
		return road
	if _data.is_basement(key):
		return _props.make_props(key, _data.building_size(key))
	return _kit.build_building(key)


static func _bounds(n: Node3D) -> AABB:
	var out: AABB = AABB()
	var first: bool = true
	var stack: Array[Node] = [n]
	while not stack.is_empty():
		var c: Node = stack.pop_back()
		if c is VisualInstance3D and not (c is Light3D):
			var vi: VisualInstance3D = c
			var box: AABB = _global_xf(vi) * vi.get_aabb()
			out = box if first else out.merge(box)
			first = false
		for k in c.get_children():
			stack.append(k)
	return out if not first else AABB(Vector3(-1, 0, -1), Vector3(2, 1, 2))


# Transform relative to the subject root (nodes are not in the tree yet when measured).
static func _global_xf(n: Node3D) -> Transform3D:
	var xf: Transform3D = n.transform
	var p: Node = n.get_parent()
	while p is Node3D and p.get_parent() != null and p.get_parent() is Node3D:
		xf = (p as Node3D).transform * xf
		p = p.get_parent()
	return xf


func _exit_tree() -> void:
	if _props != null:
		_props.free()
		_props = null
