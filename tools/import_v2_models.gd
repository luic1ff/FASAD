extends SceneTree
# Turns the Blender models (assets/period/v2/glb/*.glb, made by tools/blender/build_models.py) into Godot
# scenes assets/period/v2/<name>.tscn. Surface materials are swapped by name for the shared period
# materials, so the textures, the palette and the night-lit windows (windows.tres) stay the same:
#   "brick" -> assets/period/brick.tres;  "roof#8e3a2b" -> roof.tres tinted to that colour.
# The glTF is read at runtime (GLTFDocument), so no editor import is needed.
#   Godot_v4.8-stable_win64_console.exe --headless --path . -s res://tools/import_v2_models.gd

const SRC: String = "res://assets/period/v2/glb/"
const DST: String = "res://assets/period/v2/"
const PERIOD: String = "res://assets/period/"


func _initialize() -> void:
	var dir: DirAccess = DirAccess.open(SRC)
	if dir == null:
		printerr("no ", SRC)
		quit(1)
		return
	var failed: int = 0
	for f in dir.get_files():
		if not f.ends_with(".glb"):
			continue
		if not _convert(f.get_basename()):
			failed += 1
	quit(1 if failed > 0 else 0)


func _convert(name: String) -> bool:
	var doc: GLTFDocument = GLTFDocument.new()
	var st: GLTFState = GLTFState.new()
	if doc.append_from_file(ProjectSettings.globalize_path(SRC + name + ".glb"), st) != OK:
		printerr("cannot read ", name)
		return false
	var scene: Node = doc.generate_scene(st)
	var root: Node3D = Node3D.new()
	root.name = name
	var tinted: Dictionary = {}
	var meshes: Array[MeshInstance3D] = []
	_collect(scene, meshes)
	for mi in meshes:
		var out: MeshInstance3D = MeshInstance3D.new()
		out.name = mi.name
		out.transform = _global(mi)
		var src_mesh: Mesh = mi.mesh
		var mesh: ArrayMesh = ArrayMesh.new()
		for s in range(src_mesh.get_surface_count()):
			var arrays: Array = src_mesh.surface_get_arrays(s)
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			var m: Material = src_mesh.surface_get_material(s)
			mesh.surface_set_material(s, _material(m.resource_name if m != null else "", m, tinted))
		out.mesh = mesh
		root.add_child(out)
		out.owner = root
	scene.free()
	var packed: PackedScene = PackedScene.new()
	packed.pack(root)
	var err: Error = ResourceSaver.save(packed, DST + name + ".tscn")
	root.free()
	print("SCENE ", name, " -> ", DST + name + ".tscn", " (", error_string(err), ")")
	return err == OK


func _collect(n: Node, out: Array[MeshInstance3D]) -> void:
	if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
		out.append(n)
	elif n is ImporterMeshInstance3D and (n as ImporterMeshInstance3D).mesh != null:
		var mi: MeshInstance3D = MeshInstance3D.new()
		mi.name = n.name
		mi.mesh = (n as ImporterMeshInstance3D).mesh.get_mesh()
		mi.transform = (n as Node3D).transform
		n.add_child(mi) # keep the parent chain for _global
		mi.transform = Transform3D.IDENTITY
		out.append(mi)
	for c in n.get_children():
		_collect(c, out)


func _global(n: Node) -> Transform3D:
	var xf: Transform3D = Transform3D.IDENTITY
	var cur: Node = n
	while cur != null:
		if cur is Node3D:
			xf = (cur as Node3D).transform * xf
		cur = cur.get_parent()
	return xf


# "base" or "base#rrggbb" -> a shared period material (tinted copy for the second form).
func _material(name: String, fallback: Material, tinted: Dictionary) -> Material:
	var key: String = name.strip_edges()
	var cut: int = key.find(".") # Blender may add ".001"
	if cut > 0 and key.substr(cut + 1).is_valid_int():
		key = key.substr(0, cut)
	var base: String = key.split("#")[0]
	if base == "flat": # the art style: one plain colour from the palette (ART_STYLE.md)
		if not tinted.has(key):
			var fm: StandardMaterial3D = StandardMaterial3D.new()
			fm.albedo_color = Color("#" + key.split("#")[1])
			fm.roughness = 0.85
			fm.resource_name = key
			tinted[key] = fm
		return tinted[key]
	var path: String = PERIOD + base + ".tres"
	if not ResourceLoader.exists(path):
		printerr("  unknown material '", name, "': kept from glTF")
		return fallback
	if not key.contains("#"):
		return load(path)
	if not tinted.has(key):
		var m: Material = (load(path) as Material).duplicate()
		if m is BaseMaterial3D:
			(m as BaseMaterial3D).albedo_color = Color("#" + key.split("#")[1])
		m.resource_name = key
		tinted[key] = m
	return tinted[key]
