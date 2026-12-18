extends SceneTree
# Reproducible original art. Run in Godot with --headless --path . -s res://tools/build_period_art.gd.
# Geometry is merged by material before packing, so windows and trim do not create hundreds of nodes.
const OUT: String = "res://assets/period/"
var mats: Dictionary = {}
var groups: Dictionary = {}
var rng: RandomNumberGenerator = RandomNumberGenerator.new()

func _initialize() -> void:
	rng.seed = 1924
	DirAccess.make_dir_recursive_absolute(OUT)
	make_textures()
	material("brick", Color("#8b5140"), "brick")
	material("darkbrick", Color("#614338"), "brick")
	material("stone", Color("#c3af89"), "stone")
	material("roof", Color("#343c38"), "stone")
	material("iron", Color("#222b29"))
	material("wood", Color("#85603b"), "wood")
	material("paint", Color("#244b43"), "wood")
	material("red", Color("#743b2b"), "wood")
	material("cream", Color("#d2bc8f"))
	material("brass", Color("#b89453"))
	material("rubber", Color("#181d1c"))
	material("amber", Color("#ead4a3"))
	material("blue", Color("#273b48"))
	var glass: ShaderMaterial = ShaderMaterial.new()
	glass.shader = load("res://src/client/shaders/period_windows.gdshader")
	ResourceSaver.save(glass, OUT + "windows.tres")
	mats["glass"] = load(OUT + "windows.tres")
	for i in range(4):
		building("tenement_" + str(i), 3 + i % 2, i, false, false)
		building("rowhouse_" + str(i), 2 + i % 2, i, false, false)
		building("tower_" + str(i), 6 + i, i, true, false)
		building("factory_" + str(i), 2, i, false, true)
	for kind in ["grocery", "diner", "tobacconist", "hq", "warehouse", "cannery", "bottling", "cigar_factory"]:
		var factory: bool = kind in ["warehouse","cannery","bottling","cigar_factory"]
		var floors: int = 2 if factory or kind == "grocery" else (1 if kind == "diner" else 3)
		building(kind, floors, int(kind.hash() % 4), false, factory)
	for kind in ["sedan","taxi","police","truck","delivery","tractor"]:
		car(kind)
	props()
	print("Period art generated.")
	quit()

func make_textures() -> void:
	for kind in ["brick","stone","wood","cobble"]:
		var img: Image = Image.create(256,256,false,Image.FORMAT_RGB8)
		for y in range(256):
			for x in range(256):
				var value: float = rng.randf_range(0.79,1.0)
				if kind == "brick" or kind == "cobble":
					var h: int = 16 if kind == "brick" else 32
					var w: int = 48 if kind == "brick" else 32
					var xx: int = (x + (y / h % 2) * (w / 2)) % w
					if y % h < 2 or xx < 2:
						value = 0.40
					else:
						value *= 0.88 + 0.12 * sin(float((x + (y/h%2)*w/2)/w * 17 + y/h * 5))
				elif kind == "wood":
					value *= 0.85 + 0.12 * sin(float(x) * 0.6 + sin(float(y) * 0.06))
					if x % 32 < 2:
						value = 0.38
				else:
					value *= 0.93 + 0.07 * sin(float(x+y) * 0.22)
				img.set_pixel(x,y,Color(value,value,value))
		img.save_png(OUT + kind + ".png")
		# ImageTexture embeds pixels in the material, enabling a clean first launch before editor import.
		var tex: ImageTexture = ImageTexture.create_from_image(img)
		ResourceSaver.save(tex,OUT + kind + "_texture.tres")

func material(key: String, color: Color, texture: String = "") -> void:
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.92
	if texture != "":
		mat.albedo_texture = load(OUT + texture + "_texture.tres")
		mat.uv1_triplanar = true
		mat.uv1_scale = Vector3.ONE * 1.5
		mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	if key in ["iron","brass"]:
		mat.metallic = 0.65
		mat.roughness = 0.55
	ResourceSaver.save(mat,OUT + key + ".tres")
	mats[key] = load(OUT + key + ".tres")

func add(mesh: PrimitiveMesh, p: Vector3, key: String, rot: Vector3 = Vector3.ZERO) -> void:
	if not groups.has(key):
		var surface: SurfaceTool = SurfaceTool.new()
		surface.begin(Mesh.PRIMITIVE_TRIANGLES)
		groups[key] = surface
	var basis: Basis = Basis.from_euler(rot)
	(groups[key] as SurfaceTool).append_from(mesh,0,Transform3D(basis,p))

func box(size: Vector3, p: Vector3, key: String, rot: Vector3 = Vector3.ZERO) -> void:
	var mesh: BoxMesh = BoxMesh.new()
	mesh.size = size
	add(mesh,p,key,rot)

func cylinder(radius: float, height: float, p: Vector3, key: String, rot: Vector3 = Vector3.ZERO) -> void:
	var mesh: CylinderMesh = CylinderMesh.new()
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = 12
	mesh.rings = 1
	add(mesh,p,key,rot)

func save_model(name: String) -> void:
	var node: Node3D = Node3D.new()
	node.name = name
	for key in groups:
		var mesh: ArrayMesh = (groups[key] as SurfaceTool).commit()
		mesh.surface_set_material(0,mats[key])
		var mi: MeshInstance3D = MeshInstance3D.new()
		mi.mesh = mesh
		mi.name = key
		node.add_child(mi)
		mi.owner = node
	var scene: PackedScene = PackedScene.new()
	scene.pack(node)
	ResourceSaver.save(scene,OUT+name+".tscn")
	node.free()
	groups.clear()

func building(name: String, floors: int, variant: int, tower: bool, factory: bool) -> void:
	var w: float = 1.4 if name == "hq" else (0.86 if not factory else 1.65)
	var d: float = 0.78
	var h: float = 0.28 * floors
	var wall: String = "stone" if tower else ("brick" if variant % 2 == 0 else "darkbrick")
	box(Vector3(w+0.06,0.10,d+0.06),Vector3(0,0.05,0),"stone")
	box(Vector3(w,h,d),Vector3(0,h*0.5+0.08,0),wall)
	box(Vector3(w+0.07,0.055,d+0.07),Vector3(0,h+0.09,0),"stone")
	box(Vector3(w-0.04,0.02,d-0.04),Vector3(0,h+0.125,0),"roof")
	for side in [-1.0,1.0]:
		box(Vector3(w+0.08,0.04,0.04),Vector3(0,h+0.16,side*(d*0.5+0.02)),"stone")
		box(Vector3(0.04,0.04,d),Vector3(side*w*0.5,h+0.16,0),"stone")
	for floor_index in range(floors):
		var y: float = 0.23 + floor_index * 0.28
		var cols: int = 5 if factory else 3
		for j in range(cols):
			var x: float = -w*0.5 + (j+0.5)*w/cols
			for side in [-1.0,1.0]:
				box(Vector3(0.17,0.20,0.035),Vector3(x,y,side*(d*0.5+0.008)),"stone")
				box(Vector3(0.125,0.155,0.018),Vector3(x,y,side*(d*0.5+0.031)),"glass")
				box(Vector3(0.008,0.16,0.022),Vector3(x,y,side*(d*0.5+0.045)),"cream")
				box(Vector3(0.13,0.008,0.022),Vector3(x,y,side*(d*0.5+0.046)),"cream")
		for xside in [-1.0,1.0]:
			for z in [-0.22,0.04,0.28]:
				box(Vector3(0.02,0.16,0.13),Vector3(xside*(w*0.5+0.012),y,z),"glass")
		if floor_index > 0:
			box(Vector3(w+0.015,0.025,d+0.015),Vector3(0,0.08+floor_index*0.28,0),"stone")
	box(Vector3(0.14,0.22,0.025),Vector3(0,0.17,d*0.5+0.048),"paint")
	if name == "bottling":
		for x in [-0.45,-0.12]:
			cylinder(0.12,0.38,Vector3(x,h+0.30,0.18),"iron")
	if name == "cannery":
		box(Vector3(0.40,0.30,0.30),Vector3(-0.45,h+0.25,0.05),"red")
	if name == "warehouse":
		for x in [-0.5,0.5]:
			box(Vector3(0.35,0.32,0.035),Vector3(x,0.22,d*0.5+0.06),"wood")
	if name == "diner":
		box(Vector3(w+0.12,0.07,d+0.12),Vector3(0,h+0.18,0),"red")
	if tower:
		for level in range(3):
			var shrink: float = 0.66 - level*0.16
			box(Vector3(w*shrink,0.30,d*shrink),Vector3(0,h+0.30+level*0.30,0),"stone")
			for sx in [-0.21,0.0,0.21]:
				box(Vector3(0.055,0.21,0.02),Vector3(sx*shrink,h+0.30+level*0.30,d*shrink*0.5+0.01),"glass")
		box(Vector3(0.045,0.35,0.045),Vector3(0,h+1.12,0),"brass")
	elif factory:
		cylinder(0.09,1.0,Vector3(w*0.37,h+0.51,-0.2),"brick")
		cylinder(0.115,0.08,Vector3(w*0.37,h+1.0,-0.2),"stone")
		box(Vector3(w*0.6,0.13,0.34),Vector3(-0.1,h+0.20,0),"iron")
		box(Vector3(w*0.54,0.025,0.29),Vector3(-0.1,h+0.28,0),"glass")
		box(Vector3(0.46,0.29,0.03),Vector3(0,0.22,d*0.5+0.06),"wood")
		for z in [-0.1,0.12]:
			box(Vector3(0.22,0.17,0.2),Vector3(-w*0.4,0.13,z),"wood")
	else:
		box(Vector3(0.65,0.085,0.04),Vector3(0,0.36,d*0.5+0.06),"paint")
		# Canvas awning, without modern signage.
		box(Vector3(0.68,0.025,0.17),Vector3(0,0.30,d*0.5+0.10),"cream",Vector3(0.18,0,0))
		for x in [-0.27,-0.09,0.09,0.27]:
			box(Vector3(0.07,0.027,0.17),Vector3(x,0.301,d*0.5+0.10),"paint",Vector3(0.18,0,0))
		# Rear iron fire escapes with landings and a ladder.
		for f in range(1,floors):
			var y: float = 0.12+f*0.28
			box(Vector3(0.38,0.025,0.16),Vector3(0,y,-d*0.5-0.08),"iron")
			box(Vector3(0.4,0.015,0.015),Vector3(0,y+0.10,-d*0.5-0.16),"iron")
			for x in [-0.18,0.0,0.18]:
				box(Vector3(0.014,0.1,0.014),Vector3(x,y+0.05,-d*0.5-0.16),"iron")
		for x in [-0.10,0.10]:
			box(Vector3(0.014,h-0.1,0.014),Vector3(x,h*0.5,-d*0.5-0.18),"iron")
		for step in range(floors*4):
			box(Vector3(0.20,0.012,0.012),Vector3(0,0.13+step*0.065,-d*0.5-0.18),"iron")
		if variant % 2 == 0:
			for x in [-0.10,0.10]:
				box(Vector3(0.025,0.16,0.22),Vector3(x,h+0.21,-0.12),"iron")
			cylinder(0.14,0.22,Vector3(0,h+0.38,-0.12),"wood")
			for y in [h+0.30,h+0.45]:
				cylinder(0.145,0.02,Vector3(0,y,-0.12),"iron")
		box(Vector3(0.10,0.24,0.12),Vector3(w*0.32,h+0.23,-0.2),"brick")
	save_model(name)

func car(kind: String) -> void:
	var cargo: bool = kind in ["truck","delivery"]
	var tractor: bool = kind == "tractor"
	var paint: String = "cream" if kind == "taxi" else ("blue" if kind == "police" else "paint")
	box(Vector3(0.47,0.10,1.12),Vector3(0,0.20,0),"iron")
	box(Vector3(0.34,0.22,0.36),Vector3(0,0.36,0.37),paint)
	box(Vector3(0.30,0.24,0.025),Vector3(0,0.36,0.565),"brass")
	for x in [-0.1,-0.05,0.0,0.05,0.1]:
		box(Vector3(0.012,0.20,0.03),Vector3(x,0.36,0.584),"iron")
	if not tractor:
		box(Vector3(0.44,0.25,0.35 if cargo else 0.65),Vector3(0,0.36,-0.08),paint)
		box(Vector3(0.42,0.25,0.34 if cargo else 0.61),Vector3(0,0.60,-0.08),"glass")
		box(Vector3(0.49,0.055,0.40 if cargo else 0.69),Vector3(0,0.75,-0.08),"iron")
		for x in [-0.22,0.22]:
			for z in ([0.10,-0.25] if cargo else [0.24,-0.08,-0.40]):
				box(Vector3(0.035,0.26,0.03),Vector3(x,0.60,z),paint)
	if cargo:
		box(Vector3(0.50,0.06,0.45),Vector3(0,0.28,-0.39),"wood")
		for x in [-0.24,0.24]:
			box(Vector3(0.025,0.20,0.45),Vector3(x,0.40,-0.39),"wood")
		for x in [-0.12,0.12]:
			box(Vector3(0.20,0.20,0.22),Vector3(x,0.42,-0.40),"wood")
	if tractor:
		cylinder(0.025,0.38,Vector3(-0.12,0.65,0.32),"iron")
		box(Vector3(0.26,0.04,0.22),Vector3(0,0.48,-0.30),"iron")
	for x in [-0.29,0.29]:
		box(Vector3(0.13,0.035,0.94),Vector3(x,0.28,-0.02),"iron")
		for z in [-0.39,0.36]:
			var radius: float = 0.23 if tractor and z < 0 else 0.17
			cylinder(radius,0.07,Vector3(x,radius,z),"rubber",Vector3(0,0,PI/2))
			cylinder(radius*0.71,0.078,Vector3(x,radius,z),"wood",Vector3(0,0,PI/2))
			cylinder(radius*0.30,0.083,Vector3(x,radius,z),"iron",Vector3(0,0,PI/2))
		cylinder(0.055,0.045,Vector3(x*0.77,0.47,0.57),"amber",Vector3(PI/2,0,0))
	save_model(kind)

func props() -> void:
	box(Vector3(0.75,0.5,0.65),Vector3(0,0.25,0),"red")
	for side in [-1.0,1.0]:
		box(Vector3(0.46,0.045,0.76),Vector3(side*0.19,0.62,0),"roof",Vector3(0,0,side*-0.52))
	box(Vector3(0.28,0.37,0.04),Vector3(0,0.185,0.34),"wood")
	box(Vector3(0.33,0.04,0.05),Vector3(0,0.39,0.34),"cream")
	save_model("barn")
	for x in [-0.18,0.18]:
		for z in [-0.17,0.17]:
			box(Vector3(0.30,0.25,0.28),Vector3(x,0.125,z),"wood")
			for side in [-1.0,1.0]:
				box(Vector3(0.035,0.25,0.29),Vector3(x+side*0.11,0.125,z),"iron")
	box(Vector3(0.30,0.25,0.28),Vector3(0,0.375,0),"wood")
	save_model("crates")
	for x in [-0.16,0.16]:
		cylinder(0.13,0.35,Vector3(x,0.175,0),"wood")
		for y in [0.06,0.28]:
			cylinder(0.135,0.025,Vector3(x,y,0),"iron")
	save_model("barrels")
	cylinder(0.07,0.14,Vector3(0,0.07,0),"iron")
	cylinder(0.025,0.95,Vector3(0,0.57,0),"iron")
	box(Vector3(0.12,0.16,0.12),Vector3(0,1.09,0),"amber")
	for x in [-0.065,0.065]:
		for z in [-0.065,0.065]:
			box(Vector3(0.012,0.18,0.012),Vector3(x,1.09,z),"iron")
	box(Vector3(0.18,0.035,0.18),Vector3(0,1.20,0),"iron")
	save_model("lamp")
	for x in [-0.27,0.27]:
		box(Vector3(0.035,0.32,0.035),Vector3(x,0.16,0),"wood")
	box(Vector3(0.64,0.09,0.045),Vector3(0,0.25,0),"wood")
	save_model("barrier")
