extends SceneTree
# Bakes KayKit Forest Nature Pack models (assets/kaykit_forest/gltf, CC0) into flora meshes for
# src/client/flora.gd: one ArrayMesh per model with the atlas colour baked into vertex colours, so the
# flora keeps its shared materials (per-instance tint, wind for grass, night). Colours are graded
# towards the game palette (ART_STYLE.md): a little less saturated and darker than the pack.
# Vertex alpha = height share (0 at the root, 1 at the top): the grass shader bends by it.
#   Godot_v4.8-stable_win64_console.exe --headless --path . -s res://tools/import_kaykit_flora.gd
# Prints each model's size; "-- list" only prints the sizes of every model in the pack.

const SRC: String = "res://assets/kaykit_forest/gltf/"
const DST: String = "res://assets/kaykit_forest/"
const SATURATION: float = 0.78
const VALUE: float = 0.86
# Scenes for single placed trees (building props in data/visuals.json), sized like the Kenney trees they replace.
const PROPS: Dictionary = {"tree_large": ["Tree_2_A_Color1", 0.77], "tree_small": ["Tree_4_A_Color1", 0.6]}

var _atlas: Image = null


func _initialize() -> void:
	_atlas = Image.load_from_file(ProjectSettings.globalize_path(SRC + "forest_texture.png"))
	if _atlas == null:
		printerr("no atlas")
		quit(1)
		return
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var names: PackedStringArray = []
	if args.has("list"):
		for f in DirAccess.get_files_at(SRC):
			if f.ends_with(".gltf"):
				names.append(f.get_basename())
	else:
		var cfg: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/visuals.json"))
		for kind in (cfg.get("flora_models", {}) as Dictionary).keys():
			names.append(str(cfg["flora_models"][kind]["model"]).get_file().get_basename())
	var failed: int = 0
	for n in names:
		if not _bake(n, not args.has("list")):
			failed += 1
	if not args.has("list"):
		for p in PROPS.keys():
			if not _prop_scene(str(p), str(PROPS[p][0]), float(PROPS[p][1])):
				failed += 1
	quit(1 if failed > 0 else 0)


# A one-tree scene: the baked mesh scaled to a height, vertex colours as albedo.
func _prop_scene(scene_name: String, model: String, height: float) -> bool:
	if not _bake(model, true):
		return false
	var src: ArrayMesh = load(DST + model + ".res")
	var mi: MeshInstance3D = MeshInstance3D.new()
	mi.name = "tree"
	mi.mesh = src
	var k: float = height / maxf(src.get_aabb().size.y, 0.001)
	mi.scale = Vector3(k, k, k)
	var m: StandardMaterial3D = StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.roughness = 0.9
	mi.material_override = m
	var root_node: Node3D = Node3D.new()
	root_node.name = scene_name
	root_node.add_child(mi)
	mi.owner = root_node
	var packed: PackedScene = PackedScene.new()
	packed.pack(root_node)
	var err: Error = ResourceSaver.save(packed, DST + scene_name + ".tscn")
	root_node.free()
	print("PROP ", scene_name, " (", error_string(err), ")")
	return err == OK


func _bake(name: String, save: bool) -> bool:
	var doc: GLTFDocument = GLTFDocument.new()
	var st: GLTFState = GLTFState.new()
	if doc.append_from_file(ProjectSettings.globalize_path(SRC + name + ".gltf"), st) != OK:
		printerr("cannot read ", name)
		return false
	var root: Node = doc.generate_scene(st)
	var tool: SurfaceTool = SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var lo: Vector3 = Vector3.INF
	var hi: Vector3 = -Vector3.INF
	var tris: Array = [] # [pos, normal, colour] per vertex, in order
	for mi in _meshes(root):
		var xf: Transform3D = _global(mi)
		var mesh: Mesh = mi.mesh
		for s in range(mesh.get_surface_count()):
			var a: Array = mesh.surface_get_arrays(s)
			var verts: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var norms: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
			var uvs: PackedVector2Array = a[Mesh.ARRAY_TEX_UV] if a[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
			var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
			var order: PackedInt32Array = idx
			if order.is_empty():
				for i in range(verts.size()):
					order.append(i)
			for i in order:
				var p: Vector3 = xf * verts[i]
				var nrm: Vector3 = (xf.basis * norms[i]).normalized() if i < norms.size() else Vector3.UP
				var col: Color = _sample(uvs[i]) if i < uvs.size() else Color(0.5, 0.5, 0.5)
				tris.append([p, nrm, col])
				lo = lo.min(p)
				hi = hi.max(p)
	root.free()
	if tris.is_empty():
		printerr("empty ", name)
		return false
	var height: float = maxf(hi.y - lo.y, 0.001)
	for v in tris:
		var p2: Vector3 = v[0]
		var c: Color = v[2]
		c.a = clampf((p2.y - lo.y) / height, 0.0, 1.0)
		tool.set_color(c)
		tool.set_normal(v[1])
		tool.add_vertex(Vector3(p2.x, p2.y - lo.y, p2.z)) # the root sits on y = 0
	var out: ArrayMesh = tool.commit()
	print("FLORA ", name, " size=", (hi - lo).snappedf(0.01), " verts=", tris.size())
	if not save:
		return true
	var err: Error = ResourceSaver.save(out, DST + name + ".res")
	return err == OK


# The pack's atlas colour at a UV, graded towards the game palette.
func _sample(uv: Vector2) -> Color:
	var x: int = clampi(int(fposmod(uv.x, 1.0) * _atlas.get_width()), 0, _atlas.get_width() - 1)
	var y: int = clampi(int(fposmod(uv.y, 1.0) * _atlas.get_height()), 0, _atlas.get_height() - 1)
	var c: Color = _atlas.get_pixel(x, y)
	return Color.from_hsv(c.h, c.s * SATURATION, c.v * VALUE).srgb_to_linear() # flora shaders take linear vertex colour


func _meshes(n: Node) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
		out.append(n)
	for c in n.get_children():
		out.append_array(_meshes(c))
	return out


func _global(n: Node) -> Transform3D:
	var xf: Transform3D = Transform3D.IDENTITY
	var cur: Node = n
	while cur != null:
		if cur is Node3D:
			xf = (cur as Node3D).transform * xf
		cur = cur.get_parent()
	return xf
