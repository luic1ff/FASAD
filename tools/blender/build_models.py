# ФАСАД — second period model set (assets/period/v2), built headless in Blender:
#   "C:/Program Files/Blender Foundation/Blender 5.3/blender.exe" -b --factory-startup --python tools/blender/build_models.py -- <out_dir> [name ...]
# Writes one .glb per model; tools/import_v2_models.gd turns them into Godot scenes.
#
# Conventions
#   - 1 Blender unit = 1 tile of the game before the kit fits the model to its footprint; the base sits on z=0.
#   - The FRONT (door, sign) faces +Y in Blender, which is -Z in Godot: the side the game turns to the road.
#   - Material names are what the importer maps to the shared period materials: brick, darkbrick, stone, wood,
#     roof, windows (night-lit), cream, paint, iron, red, blue, brass, amber, rubber. "base#rrggbb" = that
#     material tinted to the colour (e.g. "roof#9c3b2a" red shingles). Textured materials are triplanar,
#     so no UVs are needed.
import bpy
import bmesh
import math
import os
import sys
from mathutils import Vector

ARGS = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
OUT = ARGS[0] if ARGS else os.path.join(os.getcwd(), "assets", "period", "v2", "glb")
ONLY = set(ARGS[1:])

# Palette (tints on the shared textures)
SHINGLE_RED = "roof#8e3a2b"
SHINGLE_GREEN = "roof#3f5a3a"
SHINGLE_BROWN = "roof#5a4030"
TAR = "roof#4a4c4a"
COPPER = "paint#5f9e86"
CLAP_WHITE = "wood#e6dcc8"
CLAP_YELLOW = "wood#d8b86a"
CLAP_BLUE = "wood#7d97a6"
BARN_RED = "red#a63a2c"
AWN_RED = "cream#b8392e"
AWN_GREEN = "cream#2f6b4a"
SIGN = "paint#1d3b33"
GOLD = "brass"
STONE_LIGHT = "stone#d9cdb4"


# ---------------------------------------------------------------- scene helpers

def clear():
    bpy.ops.object.select_all(action="SELECT")
    bpy.ops.object.delete()
    for m in list(bpy.data.meshes):
        bpy.data.meshes.remove(m)


def mat(name):
    m = bpy.data.materials.get(name)
    if m is None:
        m = bpy.data.materials.new(name)
        base = name.split("#")[0] # "flat#rrggbb" -> that colour
        col = (0.6, 0.6, 0.6)
        if "#" in name:
            h = name.split("#")[1]
            col = tuple(int(h[i:i + 2], 16) / 255.0 for i in (0, 2, 4))
        else:
            col = {"brick": (0.55, 0.32, 0.25), "roof": (0.2, 0.23, 0.22), "windows": (0.3, 0.45, 0.55),
                   "wood": (0.52, 0.38, 0.23), "stone": (0.76, 0.69, 0.54), "cream": (0.82, 0.74, 0.56),
                   "iron": (0.12, 0.13, 0.14), "brass": (0.8, 0.62, 0.3)}.get(base, col)
        m.diffuse_color = (*col, 1.0)
        m.use_nodes = True
        bsdf = m.node_tree.nodes.get("Principled BSDF")
        if bsdf is not None:
            bsdf.inputs["Base Color"].default_value = (*col, 1.0)
            bsdf.inputs["Roughness"].default_value = 0.9
    return m


_parts = []


# ART STYLE (ART_STYLE.md): flat colours from one palette, the same family as the KayKit Forest trees.
# Every material leaves Blender as "flat#rrggbb" (a plain colour); only the night-lit windows and the
# amber lamps keep their shared shader materials. "base#rrggbb" in the models picks that exact colour.
PALETTE = {
    "brick": "b5533c", "darkbrick": "84402f", "red": "b8452f", "stone": "d9c8a2", "cream": "efe1c0",
    "wood": "a8743f", "roof": "4f5862", "paint": "3f6e5b", "iron": "3b4046", "blue": "4b74a6",
    "brass": "e2b24c", "rubber": "2c2c2c",
}
KEEP = ("windows", "amber")


def styled(material):
    base = material.split("#")[0]
    if base in KEEP:
        return base
    return "flat#" + (material.split("#")[1] if "#" in material else PALETTE.get(base, "999999"))


def _finish(obj, material):
    obj.data.materials.append(mat(styled(material)))
    _parts.append(obj)
    return obj


def box(size, loc, material, rot_z=0.0):
    """Axis box: size (x, y, z), loc = centre of its BASE (z = bottom)."""
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=(loc[0], loc[1], loc[2] + size[2] * 0.5))
    o = bpy.context.active_object
    o.scale = size
    o.rotation_euler[2] = rot_z
    return _finish(o, material)


def cyl(r, h, loc, material, verts=12, r2=None):
    bpy.ops.mesh.primitive_cone_add(vertices=verts, radius1=r, radius2=r if r2 is None else r2, depth=h,
                                    location=(loc[0], loc[1], loc[2] + h * 0.5))
    return _finish(bpy.context.active_object, material)


def sphere(r, loc, material, segs=10, half=False):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=segs, ring_count=max(3, segs // 2), radius=r, location=loc)
    o = bpy.context.active_object
    if half: # keep the top half: domes
        bm = bmesh.new()
        bm.from_mesh(o.data)
        bmesh.ops.delete(bm, geom=[v for v in bm.verts if v.co.z < -1e-4], context="VERTS")
        bm.to_mesh(o.data)
        bm.free()
    return _finish(o, material)


def poly_prism(points, z0, z1, material):
    """Extrude a 2D outline (list of (x, y)) from z0 to z1."""
    bm = bmesh.new()
    bottom = [bm.verts.new((x, y, z0)) for x, y in points]
    top = [bm.verts.new((x, y, z1)) for x, y in points]
    bm.faces.new(list(reversed(bottom)))
    bm.faces.new(top)
    n = len(points)
    for i in range(n):
        bm.faces.new([bottom[i], bottom[(i + 1) % n], top[(i + 1) % n], top[i]])
    me = bpy.data.meshes.new("prism")
    bm.to_mesh(me)
    bm.free()
    o = bpy.data.objects.new("prism", me)
    bpy.context.collection.objects.link(o)
    return _finish(o, material)


def gable(w, d, h, loc, material, over=0.06, ridge_x=True):
    """Gable roof: ridge along X (ridge_x) or Y. loc = centre of the eaves level."""
    x, y, z = loc
    hw = w * 0.5 + over
    hd = d * 0.5 + over
    bm = bmesh.new()
    if ridge_x:
        v = [bm.verts.new(p) for p in [(x - hw, y - hd, z), (x + hw, y - hd, z), (x + hw, y + hd, z), (x - hw, y + hd, z),
                                       (x - hw, y, z + h), (x + hw, y, z + h)]]
        faces = [[v[0], v[1], v[5], v[4]], [v[2], v[3], v[4], v[5]], [v[0], v[4], v[3]], [v[1], v[2], v[5]], [v[3], v[2], v[1], v[0]]]
    else:
        v = [bm.verts.new(p) for p in [(x - hw, y - hd, z), (x + hw, y - hd, z), (x + hw, y + hd, z), (x - hw, y + hd, z),
                                       (x, y - hd, z + h), (x, y + hd, z + h)]]
        faces = [[v[1], v[2], v[5], v[4]], [v[3], v[0], v[4], v[5]], [v[0], v[1], v[4]], [v[2], v[3], v[5]], [v[3], v[2], v[1], v[0]]]
    for f in faces:
        bm.faces.new(f)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    me = bpy.data.meshes.new("roof")
    bm.to_mesh(me)
    bm.free()
    o = bpy.data.objects.new("roof", me)
    bpy.context.collection.objects.link(o)
    return _finish(o, material)


def gable_ends(w, d, h, loc, material, ridge_x=True):
    """The triangular wall under a gable roof (both ends), in the wall material."""
    x, y, z = loc
    if ridge_x:
        for sx in (-1, 1):
            poly_prism_side([(y - d * 0.5, z), (y + d * 0.5, z), (y, z + h)], x + sx * w * 0.5, 0.02, material, axis="x")
    else:
        for sy in (-1, 1):
            poly_prism_side([(x - w * 0.5, z), (x + w * 0.5, z), (x, z + h)], y + sy * d * 0.5, 0.02, material, axis="y")


def poly_prism_side(tri, at, thick, material, axis="x"):
    bm = bmesh.new()
    vs = []
    for off in (-thick * 0.5, thick * 0.5):
        row = []
        for a, z in tri:
            row.append(bm.verts.new((at + off, a, z) if axis == "x" else (a, at + off, z)))
        vs.append(row)
    bm.faces.new(vs[0])
    bm.faces.new(list(reversed(vs[1])))
    for i in range(3):
        bm.faces.new([vs[0][i], vs[0][(i + 1) % 3], vs[1][(i + 1) % 3], vs[1][i]])
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    me = bpy.data.meshes.new("gable")
    bm.to_mesh(me)
    bm.free()
    o = bpy.data.objects.new("gable", me)
    bpy.context.collection.objects.link(o)
    return _finish(o, material)


def gambrel(w, d, h, loc, material, over=0.05):
    """Barn roof, ridge along Y: steep lower slopes, shallow upper ones."""
    x, y, z = loc
    hw = w * 0.5 + over
    hd = d * 0.5 + over
    prof = [(-hw, 0.0), (-hw * 0.62, h * 0.62), (0.0, h), (hw * 0.62, h * 0.62), (hw, 0.0)]
    bm = bmesh.new()
    front = [bm.verts.new((x + px, y + hd, z + pz)) for px, pz in prof]
    back = [bm.verts.new((x + px, y - hd, z + pz)) for px, pz in prof]
    for i in range(len(prof) - 1):
        bm.faces.new([back[i], back[i + 1], front[i + 1], front[i]])
    bm.faces.new(front)
    bm.faces.new(list(reversed(back)))
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    me = bpy.data.meshes.new("gambrel")
    bm.to_mesh(me)
    bm.free()
    o = bpy.data.objects.new("gambrel", me)
    bpy.context.collection.objects.link(o)
    return _finish(o, material)


def windows_row(face, x0, x1, z, n, w=0.11, h=0.16, frame="cream", depth=0.012, sill=True):
    """n windows evenly along a facade. face: ('+y'|'-y', y) or ('+x'|'-x', x)."""
    side, at = face
    for i in range(n):
        t = (i + 0.5) / n
        c = x0 + (x1 - x0) * t
        if side in ("+y", "-y"):
            s = 1 if side == "+y" else -1
            if frame is not None:
                box((w + 0.03, depth, h + 0.03), (c, at + s * depth * 0.5, z - 0.015), frame)
            box((w, depth, h), (c, at + s * depth * 1.2, z), "windows")
            if sill:
                box((w + 0.05, 0.03, 0.015), (c, at + s * 0.02, z - 0.03), "stone")
        else:
            s = 1 if side == "+x" else -1
            if frame is not None:
                box((depth, w + 0.03, h + 0.03), (at + s * depth * 0.5, c, z - 0.015), frame)
            box((depth, w, h), (at + s * depth * 1.2, c, z), "windows")


def door(face_y, x, w=0.13, h=0.24, material="paint", frame="cream"):
    box((w + 0.04, 0.015, h + 0.03), (x, face_y + 0.007, 0.0), frame)
    box((w, 0.02, h), (x, face_y + 0.012, 0.0), material)


def awning(x, y, w, z, material, depth=0.14, drop=0.05):
    """Sloped shop awning on the front (+y) wall at height z."""
    bm = bmesh.new()
    v = [bm.verts.new(p) for p in [(x - w / 2, y, z), (x + w / 2, y, z), (x + w / 2, y + depth, z - drop), (x - w / 2, y + depth, z - drop)]]
    bm.faces.new(v)
    v2 = [bm.verts.new(p) for p in [(x - w / 2, y + depth, z - drop), (x + w / 2, y + depth, z - drop), (x + w / 2, y + depth, z - drop - 0.035), (x - w / 2, y + depth, z - drop - 0.035)]]
    bm.faces.new(v2)
    me = bpy.data.meshes.new("awning")
    bm.to_mesh(me)
    bm.free()
    o = bpy.data.objects.new("awning", me)
    bpy.context.collection.objects.link(o)
    o.modifiers.new("solid", "SOLIDIFY").thickness = 0.008
    return _finish(o, material)


def sign(text, loc, size, material="cream", board=None, board_pad=0.03, face="+y", depth=0.01):
    """Raised letters on a board, on the front wall. loc = centre of the board."""
    bpy.ops.object.text_add(location=(0, 0, 0))
    t = bpy.context.active_object
    t.data.body = text
    t.data.size = size
    t.data.align_x = "CENTER"
    t.data.align_y = "CENTER"
    t.data.extrude = depth * 0.5
    bpy.ops.object.convert(target="MESH")
    t = bpy.context.active_object
    dims = t.dimensions.copy()
    t.rotation_euler = (math.pi / 2, 0, math.pi if face == "+y" else 0.0) # readable from the street side
    t.location = (loc[0], loc[1] + (0.012 if face == "+y" else -0.012), loc[2])
    _finish(t, material)
    if board is not None:
        box((dims.x + board_pad * 2, 0.012, dims.y + board_pad * 2), (loc[0], loc[1], loc[2] - dims.y * 0.5 - board_pad), board)


def chimney(x, y, z, h=0.22, w=0.08, material="brick"):
    box((w, w, h), (x, y, z), material)
    box((w + 0.025, w + 0.025, 0.025), (x, y, z + h), "stone")


def water_tank(x, y, z, r=0.09, h=0.13):
    for dx in (-1, 1):
        for dy in (-1, 1):
            box((0.012, 0.012, 0.09), (x + dx * r * 0.7, y + dy * r * 0.7, z), "iron")
    cyl(r, h, (x, y, z + 0.09), "wood", 12)
    cyl(r * 1.08, h * 0.45, (x, y, z + 0.09 + h), "roof", 12, r2=0.01)


def fire_escape(x, y, z0, floors, fh, w=0.32):
    for f in range(floors):
        z = z0 + f * fh
        box((w, 0.08, 0.012), (x, y + 0.04, z), "iron")
        box((w, 0.006, 0.05), (x, y + 0.08, z + 0.012), "iron")
        box((0.01, 0.01, fh), (x - w * 0.3, y + 0.075, z), "iron")


VEHICLES = ("sedan", "taxi", "police", "delivery", "truck", "tractor")


def export(name):
    global _parts
    if name in VEHICLES: # built nose to +Y; the game drives them nose first along Godot +Z (= Blender -Y)
        from mathutils import Matrix
        turn = Matrix.Rotation(math.pi, 4, "Z")
        for p in _parts:
            p.matrix_world = turn @ p.matrix_world
    bpy.ops.object.select_all(action="DESELECT")
    for o in _parts:
        o.select_set(True)
    bpy.context.view_layer.objects.active = _parts[0]
    for p in _parts: # soft rounded edges, like the KayKit trees (text keeps its sharp letters)
        if p.type == "MESH" and not p.name.startswith("Text") and max(p.dimensions) > 0.05:
            b = p.modifiers.new("bevel", "BEVEL")
            b.width = min(0.018, min(d for d in p.dimensions if d > 1e-4) * 0.3)
            b.segments = 2
            b.limit_method = "ANGLE"
            b.angle_limit = math.radians(40)
            b.harden_normals = False
    bpy.ops.object.convert(target="MESH") # applies solidify, bevel and friends
    wheels = [p for p in bpy.context.selected_objects if p.name.startswith(("wheel", "limb"))]
    for wl in wheels: # wheels and limbs stay separate objects so the game can spin or swing them
        wl.select_set(False)
    body = [p for p in bpy.context.selected_objects]
    bpy.context.view_layer.objects.active = body[0]
    bpy.ops.object.join()
    o = bpy.context.active_object
    o.name = name
    bpy.ops.object.transform_apply(location=False, rotation=True, scale=True)
    for wl in wheels:
        bpy.ops.object.select_all(action="DESELECT")
        wl.select_set(True)
        bpy.context.view_layer.objects.active = wl
        bpy.ops.object.transform_apply(location=False, rotation=True, scale=True) # spin axis stays local X
    o.select_set(True)
    for wl in wheels:
        wl.select_set(True)
    # merge duplicate materials into slots by name (join keeps one slot per object otherwise)
    os.makedirs(OUT, exist_ok=True)
    bpy.ops.export_scene.gltf(filepath=os.path.join(OUT, name + ".glb"), export_format="GLB", use_selection=True,
                              export_yup=True, export_apply=True, export_materials="EXPORT")
    print("EXPORTED", name, len(o.data.vertices), "verts")
    _parts = []
    clear()


# ---------------------------------------------------------------- the models

def house_0():
    """Селяне: a small clapboard cottage with a porch and a red shingle roof."""
    w, d, h = 0.78, 0.62, 0.36
    box((w, d, 0.05), (0, 0, 0), "stone") # footing
    box((w, d, h), (0, 0, 0.05), CLAP_WHITE)
    gable_ends(w, d, 0.26, (0, 0, 0.05 + h), CLAP_WHITE, ridge_x=True)
    gable(w, d, 0.26, (0, 0, 0.05 + h), SHINGLE_RED, over=0.07, ridge_x=True)
    # porch with posts and its own little roof
    box((0.5, 0.18, 0.04), (0.0, d / 2 + 0.09, 0.0), "wood")
    for px in (-0.22, 0.22):
        box((0.025, 0.025, 0.24), (px, d / 2 + 0.16, 0.04), "cream")
    awning(0.0, d / 2, 0.56, 0.3, SHINGLE_RED, depth=0.2, drop=0.03)
    door(d / 2, 0.0)
    windows_row(("+y", d / 2), -w / 2, -0.12, 0.2, 1, w=0.12, h=0.14, frame="cream")
    windows_row(("+y", d / 2), 0.12, w / 2, 0.2, 1, w=0.12, h=0.14, frame="cream")
    windows_row(("+x", w / 2), -d / 2, d / 2, 0.2, 2, w=0.12, h=0.14)
    windows_row(("-x", -w / 2), -d / 2, d / 2, 0.2, 2, w=0.12, h=0.14)
    chimney(0.24, -0.12, 0.5, h=0.2)
    box((0.06, 0.4, 0.07), (-w / 2 - 0.05, 0, 0.0), "wood") # firewood stack
    export("house_0")


def house_1():
    """Рабочие: a two-storey brick row house, gable to the street, stoop, two chimneys."""
    w, d, fh = 0.82, 0.78, 0.3
    box((w, d, 0.06), (0, 0, 0), "stone")
    box((w, d, fh * 2), (0, 0, 0.06), "brick")
    box((w + 0.02, d + 0.02, 0.03), (0, 0, 0.06 + fh), "stone") # string course
    top = 0.06 + fh * 2
    gable(w, d, 0.24, (0, 0, top), SHINGLE_BROWN, over=0.05, ridge_x=True)
    gable_ends(w, d, 0.24, (0, 0, top), "brick", ridge_x=True)
    # stoop: steps and a little hood over the door
    for i in range(3):
        box((0.22, 0.05, 0.02 * (3 - i)), (0.2, d / 2 + 0.025 + 0.05 * i, 0.0), "stone")
    door(d / 2, 0.2, w=0.12, h=0.25, material="red")
    awning(0.2, d / 2, 0.24, 0.36, "roof", depth=0.08, drop=0.02)
    windows_row(("+y", d / 2), -w / 2, 0.08, 0.16, 2)
    windows_row(("+y", d / 2), -w / 2, w / 2, 0.16 + fh, 3)
    for sx in (-1, 1):
        windows_row(("+x" if sx > 0 else "-x", sx * w / 2), -d / 2, d / 2, 0.16 + fh, 2)
    windows_row(("-y", -d / 2), -w / 2, w / 2, 0.16 + fh, 3)
    chimney(-0.3, 0.0, top + 0.1, h=0.22)
    chimney(0.3, 0.0, top + 0.1, h=0.22)
    export("house_1")


def house_2():
    """Служащие: a three-storey brownstone with a bay window, cornice, fire escape and a water tank."""
    w, d, fh = 0.86, 0.86, 0.3
    box((w, d, 0.07), (0, 0, 0), "stone")
    box((w, d, fh * 3), (0, 0, 0.07), "darkbrick")
    top = 0.07 + fh * 3
    box((w + 0.07, d + 0.07, 0.05), (0, 0, top), "stone") # cornice
    box((w + 0.03, d + 0.03, 0.06), (0, 0, top + 0.05), "darkbrick") # parapet
    box((w - 0.05, d - 0.05, 0.01), (0, 0, top + 0.05), "roof#6e6a62") # light tar roof
    # bay window over two floors
    box((0.3, 0.1, fh * 2), (-0.18, d / 2 + 0.05, 0.07 + fh), "stone")
    windows_row(("+y", d / 2 + 0.1), -0.33, -0.03, 0.07 + fh + 0.14, 2)
    windows_row(("+y", d / 2 + 0.1), -0.33, -0.03, 0.07 + fh * 2 + 0.14, 2)
    box((0.34, 0.14, 0.03), (-0.18, d / 2 + 0.06, 0.07 + fh * 3 - 0.03), "stone")
    # ground floor shop front with an awning
    box((w - 0.1, 0.012, 0.2), (0, d / 2 + 0.006, 0.09), "windows")
    awning(0, d / 2, w - 0.06, 0.34, AWN_GREEN, depth=0.15, drop=0.05)
    door(d / 2, 0.3, h=0.22)
    windows_row(("+y", d / 2), 0.05, w / 2, 0.07 + fh + 0.14, 1)
    windows_row(("+y", d / 2), 0.05, w / 2, 0.07 + fh * 2 + 0.14, 1)
    for f in range(1, 3):
        for sx in (-1, 1):
            windows_row(("+x" if sx > 0 else "-x", sx * w / 2), -d / 2, d / 2, 0.07 + fh * f + 0.14, 3)
        windows_row(("-y", -d / 2), -w / 2, w / 2, 0.07 + fh * f + 0.14, 3)
    for f in range(1, 3): # fire escape on the side
        z = 0.07 + fh * f
        box((0.08, 0.34, 0.012), (w / 2 + 0.04, 0.0, z), "iron")
        box((0.006, 0.34, 0.05), (w / 2 + 0.08, 0.0, z + 0.012), "iron")
    water_tank(0.18, -0.18, top + 0.06)
    chimney(-0.3, -0.3, top + 0.06, h=0.16)
    box((0.14, 0.14, 0.06), (-0.05, -0.2, top + 0.06), "roof") # roof hatch
    export("house_2")


def house_3():
    """Богачи: an art-deco apartment tower in light stone, set-backs and a green copper crown."""
    w, d = 0.86, 0.86
    box((w, d, 0.08), (0, 0, 0), "darkbrick")
    floors = [(w, d, 0.9), (w * 0.8, d * 0.8, 0.45), (w * 0.58, d * 0.58, 0.3)]
    z = 0.08
    for i, (fw, fd, fhh) in enumerate(floors):
        box((fw, fd, fhh), (0, 0, z), STONE_LIGHT)
        # vertical piers: the deco look
        for k in range(5):
            x = -fw / 2 + fw * (k + 0.5) / 5
            box((0.03, 0.02, fhh), (x, fd / 2 + 0.01, z), "stone")
            box((0.03, 0.02, fhh), (x, -fd / 2 - 0.01, z), "stone")
        nf = max(1, round(fhh / 0.15))
        for f in range(nf):
            zz = z + 0.06 + f * (fhh / nf)
            for side, at in (("+y", fd / 2), ("-y", -fd / 2)):
                windows_row((side, at), -fw / 2, fw / 2, zz, 3, w=0.1, h=0.09, frame=None, sill=False)
            for side, at in (("+x", fw / 2), ("-x", -fw / 2)):
                windows_row((side, at), -fd / 2, fd / 2, zz, 3, w=0.1, h=0.09, frame=None, sill=False)
        box((fw + 0.04, fd + 0.04, 0.03), (0, 0, z + fhh), "cream")
        z += fhh + 0.03
    cyl(0.16, 0.12, (0, 0, z), COPPER, 8, r2=0.1)
    cyl(0.1, 0.18, (0, 0, z + 0.12), COPPER, 8, r2=0.0)
    cyl(0.008, 0.2, (0, 0, z + 0.28), GOLD, 6)
    # grand entrance with a canopy and gold trim
    box((0.3, 0.02, 0.3), (0, d / 2 + 0.01, 0.08), GOLD)
    box((0.24, 0.025, 0.26), (0, d / 2 + 0.012, 0.08), "windows")
    box((0.42, 0.2, 0.03), (0, d / 2 + 0.1, 0.38), "iron")
    export("house_3")


def town_hall():
    """Ратуша: stone civic hall with a columned portico, pediment and a clock tower with a copper dome."""
    w, d, h = 1.5, 1.1, 0.62
    box((w + 0.1, d + 0.1, 0.08), (0, 0, 0), "stone") # plinth
    for i in range(3):
        box((0.7 - i * 0.04, 0.06, 0.08 - i * 0.025), (0, d / 2 + 0.08 + 0.06 * i, 0.0), "stone")
    box((w, d, h), (0, 0, 0.08), "brick")
    box((w + 0.06, d + 0.06, 0.05), (0, 0, 0.08 + h), "stone")
    box((w - 0.02, d - 0.02, 0.06), (0, 0, 0.13 + h), "stone") # attic
    for f in range(2):
        z = 0.2 + f * 0.27
        for side, at in (("+y", d / 2), ("-y", -d / 2)):
            windows_row((side, at), -w / 2, -0.38, z, 2, w=0.1, h=0.17, frame="stone")
            windows_row((side, at), 0.38, w / 2, z, 2, w=0.1, h=0.17, frame="stone")
        for side, at in (("+x", w / 2), ("-x", -w / 2)):
            windows_row((side, at), -d / 2, d / 2, z, 3, w=0.1, h=0.17, frame="stone")
    # portico: six columns and a pediment
    pz = 0.08
    for k in range(6):
        x = -0.36 + k * 0.144
        cyl(0.035, h - 0.04, (x, d / 2 + 0.12, pz), "stone", 10)
    box((0.86, 0.26, 0.06), (0, d / 2 + 0.1, pz + h - 0.04), "stone")
    poly_prism_side([(-0.45, pz + h + 0.02), (0.45, pz + h + 0.02), (0.0, pz + h + 0.2)], d / 2 + 0.22, 0.04, "stone", axis="y")
    box((0.18, 0.02, 0.3), (0, d / 2 + 0.005, 0.08), "paint") # doors
    # clock tower
    tz = 0.19 + h
    box((0.34, 0.34, 0.5), (0, -0.05, tz), "brick")
    box((0.38, 0.38, 0.04), (0, -0.05, tz + 0.5), "stone")
    for side, at in (("+y", 0.12), ("-y", -0.22)):
        face = cyl(0.09, 0.012, (0, 0, 0), "cream", 16)
        face.rotation_euler = (math.pi / 2, 0, 0)
        face.location = (0, at + (0.006 if side == "+y" else -0.006), tz + 0.3)
        hand = box((0.012, 0.004, 0.07), (0, at + (0.014 if side == "+y" else -0.014), tz + 0.3), "iron")
    box((0.3, 0.3, 0.16), (0, -0.05, tz + 0.54), "stone")
    sphere(0.17, (0, -0.05, tz + 0.7), COPPER, 14, half=True)
    cyl(0.008, 0.18, (0, -0.05, tz + 0.86), GOLD, 6)
    box((w - 0.2, d - 0.2, 0.01), (0, 0, 0.19 + h), COPPER) # copper roof
    export("town_hall")


def saloon():
    """Бар: a two-storey clapboard bar with a false front, balcony, swing doors and a sign."""
    w, d = 0.95, 0.8
    box((w, d, 0.05), (0, 0, 0), "wood")
    box((w, d, 0.62), (0, 0, 0.05), CLAP_YELLOW)
    box((w, 0.04, 0.88), (0, d / 2 - 0.02, 0.05), CLAP_YELLOW) # false front, taller than the house
    box((w + 0.03, 0.06, 0.04), (0, d / 2 - 0.02, 0.93), "wood")
    gable(w - 0.04, d - 0.08, 0.16, (0, -0.04, 0.67), SHINGLE_GREEN, over=0.04, ridge_x=False)
    # balcony and porch
    box((w + 0.04, 0.2, 0.025), (0, d / 2 + 0.1, 0.36), "wood")
    for px in (-0.42, -0.14, 0.14, 0.42):
        box((0.025, 0.025, 0.36), (px, d / 2 + 0.18, 0.0), "wood")
        box((0.015, 0.015, 0.12), (px, d / 2 + 0.19, 0.385), "wood")
    box((w + 0.04, 0.012, 0.015), (0, d / 2 + 0.195, 0.49), "wood")
    box((w + 0.04, 0.2, 0.02), (0, d / 2 + 0.1, 0.0), "wood")
    box((0.2, 0.02, 0.22), (0, d / 2 + 0.006, 0.05), "wood") # swing doors
    windows_row(("+y", d / 2), -w / 2, -0.15, 0.18, 1, w=0.2, h=0.16, frame="wood")
    windows_row(("+y", d / 2), 0.15, w / 2, 0.18, 1, w=0.2, h=0.16, frame="wood")
    windows_row(("+y", d / 2), -w / 2, w / 2, 0.48, 3, w=0.12, h=0.15, frame="wood")
    for sx in (-1, 1):
        windows_row(("+x" if sx > 0 else "-x", sx * w / 2), -d / 2, d / 2, 0.3, 2, w=0.12, h=0.16, frame="wood")
    sign("БАР", (0, d / 2 + 0.005, 0.8), 0.13, material=GOLD, board=SIGN)
    for sx in (-0.3, 0.3): # lanterns
        box((0.04, 0.04, 0.06), (sx, d / 2 + 0.19, 0.27), "amber")
    box((0.18, 0.16, 0.12), (0.35, -0.28, 0.67), "wood") # crates of "soda" out back
    export("saloon")


def general_store():
    """Продуктовый магазин: a brick shop with big windows, a striped awning, a sign and produce crates."""
    w, d = 0.95, 0.75
    box((w, d, 0.05), (0, 0, 0), "stone")
    box((w, d, 0.62), (0, 0, 0.05), "red")
    box((w + 0.05, d + 0.05, 0.05), (0, 0, 0.67), "cream")
    box((w - 0.02, d - 0.02, 0.012), (0, 0, 0.72), TAR)
    box((w + 0.01, 0.03, 0.1), (0, d / 2, 0.72), "red") # parapet front
    box((w - 0.12, 0.012, 0.22), (0, d / 2 + 0.006, 0.08), "windows")
    box((w - 0.06, 0.03, 0.02), (0, d / 2 + 0.01, 0.07), "wood")
    door(d / 2, 0.0, w=0.14, h=0.25, material="paint")
    for i in range(6): # striped awning: alternating strips
        x = -w / 2 + 0.06 + i * (w - 0.12) / 6 + (w - 0.12) / 12
        awning(x, d / 2, (w - 0.12) / 6 + 0.001, 0.38, AWN_RED if i % 2 == 0 else "cream#efe6d2", depth=0.18, drop=0.06)
    sign("ПРОДУКТЫ", (0, d / 2 + 0.005, 0.54), 0.085, material="cream", board=SIGN)
    windows_row(("+x", w / 2), -d / 2, d / 2, 0.3, 2)
    windows_row(("-x", -w / 2), -d / 2, d / 2, 0.3, 2)
    for k, c in enumerate(("cream#c8562f", "cream#7aa63c", "cream#e0b43a")): # crates of fruit and veg
        x = -0.38 + k * 0.13
        box((0.11, 0.1, 0.06), (x, d / 2 + 0.12, 0.0), "wood")
        box((0.09, 0.08, 0.02), (x, d / 2 + 0.12, 0.06), c)
    export("general_store")


def warehouse():
    """Склад / торговый пост: a long timber warehouse, gable roof, big sliding doors and a loading dock."""
    w, d = 1.7, 0.95
    box((w, d, 0.1), (0, 0, 0), "stone")
    box((w, d, 0.55), (0, 0, 0.1), "wood#8a6a48")
    gable_ends(w, d, 0.3, (0, 0, 0.65), "wood#8a6a48", ridge_x=True)
    gable(w, d, 0.3, (0, 0, 0.65), TAR, over=0.06, ridge_x=True)
    for x in (-0.45, 0.45): # sliding doors with cross braces
        box((0.36, 0.015, 0.42), (x, d / 2 + 0.008, 0.1), "paint#6b2a20")
        box((0.36, 0.02, 0.025), (x, d / 2 + 0.016, 0.3), "cream")
    box((w * 0.9, 0.22, 0.1), (0, d / 2 + 0.11, 0.0), "wood") # dock
    box((w * 0.9, 0.16, 0.025), (0, d / 2 + 0.1, 0.55), "roof") # dock canopy
    windows_row(("+y", d / 2), -0.15, 0.15, 0.4, 1, w=0.14, h=0.12, frame="cream")
    for x in (-0.75, -0.62, 0.65, 0.77):
        box((0.1, 0.1, 0.1), (x, d / 2 + 0.11, 0.1), "wood")
    cyl(0.05, 0.12, (0.75, d / 2 + 0.11, 0.2), "wood", 10)
    export("warehouse")


def barn():
    """Farm barn: big red gambrel-roof barn with white trim and a silo."""
    w, d = 0.7, 0.95
    box((w, d, 0.42), (0, 0, 0), BARN_RED)
    gambrel(w, d, 0.36, (0, 0, 0.42), "roof#3d3d3d")
    # gambrel end walls
    prof = [(-w / 2, 0.0), (-w * 0.31, 0.22), (0.0, 0.36), (w * 0.31, 0.22), (w / 2, 0.0)]
    for sy in (-1, 1):
        bm = bmesh.new()
        vs = [bm.verts.new((px, sy * d / 2, 0.42 + pz)) for px, pz in prof]
        bm.faces.new(vs if sy > 0 else list(reversed(vs)))
        me = bpy.data.meshes.new("end")
        bm.to_mesh(me)
        bm.free()
        o = bpy.data.objects.new("end", me)
        bpy.context.collection.objects.link(o)
        _finish(o, BARN_RED)
    box((0.3, 0.015, 0.34), (0, d / 2 + 0.008, 0.0), "cream") # door frame
    box((0.26, 0.02, 0.3), (0, d / 2 + 0.012, 0.0), BARN_RED)
    box((0.26, 0.022, 0.02), (0, d / 2 + 0.014, 0.15), "cream")
    box((0.12, 0.02, 0.1), (0, d / 2 + 0.012, 0.52), "cream") # hay loft door
    box((0.1, 0.022, 0.08), (0, d / 2 + 0.014, 0.53), "wood")
    cyl(0.17, 0.95, (w / 2 + 0.2, -0.2, 0.0), "stone#cfc6b5", 14) # silo
    sphere(0.17, (w / 2 + 0.2, -0.2, 0.95), COPPER, 14, half=True)
    for z in (0.2, 0.45, 0.7):
        cyl(0.175, 0.02, (w / 2 + 0.2, -0.2, z), "iron", 14)
    box((0.3, 0.2, 0.12), (-0.05, d / 2 + 0.25, 0.0), "wood#c9a64a") # hay bales
    export("barn")


def mine():
    """Шахта (уголь, железо): a steel headframe with a wheel, an engine house, an ore heap and a cart."""
    box((1.6, 1.0, 0.05), (0, 0, 0), "stone#6b6258")
    # engine house
    box((0.6, 0.5, 0.42), (-0.45, 0.1, 0.05), "brick")
    gable(0.6, 0.5, 0.18, (-0.45, 0.1, 0.47), TAR, ridge_x=True)
    gable_ends(0.6, 0.5, 0.18, (-0.45, 0.1, 0.47), "brick", ridge_x=True)
    windows_row(("+y", 0.35), -0.75, -0.15, 0.25, 2)
    chimney(-0.62, -0.05, 0.6, h=0.5, w=0.1)
    # headframe: four legs leaning in, cross braces, the wheel on top
    hx, hy = 0.38, 0.0
    H = 1.15
    for dx in (-1, 1):
        for dy in (-1, 1):
            leg = box((0.035, 0.035, H), (hx + dx * 0.13, hy + dy * 0.13, 0.05), "iron")
            leg.rotation_euler = (dy * 0.08, -dx * 0.08, 0)
    for z in (0.35, 0.7):
        box((0.3, 0.03, 0.025), (hx, hy + 0.11, z), "iron")
        box((0.3, 0.03, 0.025), (hx, hy - 0.11, z), "iron")
        box((0.03, 0.3, 0.025), (hx + 0.11, hy, z), "iron")
        box((0.03, 0.3, 0.025), (hx - 0.11, hy, z), "iron")
    box((0.2, 0.2, 0.04), (hx, hy, H + 0.02), "iron")
    w_ = cyl(0.16, 0.025, (hx, hy, H + 0.2), "red", 16)
    w_.rotation_euler = (math.pi / 2, 0, 0)
    w_.location = (hx, hy + 0.012, H + 0.2)
    box((0.03, 0.03, 0.2), (hx, hy, H + 0.04), "iron")
    # ore heap and a cart on rails
    sphere(0.28, (0.55, -0.32, 0.02), "stone#2f2c2a", 10, half=True)
    box((0.9, 0.02, 0.01), (0.1, 0.38, 0.05), "iron")
    box((0.9, 0.02, 0.01), (0.1, 0.44, 0.05), "iron")
    box((0.16, 0.1, 0.08), (0.2, 0.41, 0.07), "iron")
    sphere(0.06, (0.2, 0.41, 0.15), "stone#2f2c2a", 8, half=True)
    export("mine")


def brickworks():
    """Кирпичный завод: a domed beehive kiln, a tall square chimney, a drying shed and brick stacks."""
    box((1.6, 0.9, 0.04), (0, 0, 0), "stone#9a7b62")
    sphere(0.32, (-0.45, 0.0, 0.04), "brick", 14, half=True) # kiln dome
    cyl(0.33, 0.12, (-0.45, 0.0, 0.0), "brick", 14)
    box((0.12, 0.04, 0.16), (-0.45, 0.32, 0.04), "iron") # kiln door
    box((0.14, 0.14, 1.2), (-0.05, -0.25, 0.04), "brick") # chimney
    box((0.18, 0.18, 0.05), (-0.05, -0.25, 1.24), "stone")
    box((0.7, 0.4, 0.3), (0.42, 0.1, 0.04), "wood#8a6a48") # drying shed
    gable(0.7, 0.4, 0.14, (0.42, 0.1, 0.34), TAR, ridge_x=True)
    gable_ends(0.7, 0.4, 0.14, (0.42, 0.1, 0.34), "wood#8a6a48", ridge_x=True)
    for k in range(4): # stacks of fired bricks
        x = 0.15 + k * 0.17
        box((0.13, 0.1, 0.12 + (k % 2) * 0.05), (x, 0.38, 0.04), "brick")
    export("brickworks")


def sawmill():
    """Лесопилка / лагерь лесорубов: an open saw shed with a circular saw, log piles and planks."""
    box((1.5, 0.9, 0.03), (0, 0, 0), "wood#6b5236")
    for x in (-0.5, -0.1, 0.3):
        for y in (-0.25, 0.25):
            box((0.04, 0.04, 0.42), (x, y, 0.03), "wood")
    gable(0.9, 0.62, 0.18, (-0.1, 0.0, 0.45), "roof#5a4a3a", ridge_x=True)
    box((0.6, 0.12, 0.08), (-0.1, 0.0, 0.03), "iron") # saw bench
    s = cyl(0.11, 0.01, (-0.1, 0.0, 0.11), "iron#b8bcc0", 18)
    s.rotation_euler = (math.pi / 2, 0, 0)
    s.location = (-0.1, 0.005, 0.15)
    for row in range(3): # log pile
        for k in range(4 - row):
            lg = cyl(0.05, 0.5, (0.55, -0.15 + k * 0.1 + row * 0.05, 0.05 + row * 0.085), "wood#7a5532", 8)
            lg.rotation_euler = (0, math.pi / 2, 0)
            lg.location = (0.55, -0.15 + k * 0.1 + row * 0.05, 0.08 + row * 0.085)
    for k in range(4): # planks
        box((0.55, 0.16, 0.025), (-0.1, 0.38, 0.03 + k * 0.026), "wood#c7a274")
    export("sawmill")


def bakery():
    """Пекарня: a cream brick shop with a big oven chimney, an awning and a ХЛЕБ sign."""
    w, d = 0.9, 0.72
    box((w, d, 0.05), (0, 0, 0), "stone")
    box((w, d, 0.6), (0, 0, 0.05), "stone#d8c49a")
    gable(w, d, 0.2, (0, 0, 0.65), SHINGLE_RED, over=0.05, ridge_x=True)
    gable_ends(w, d, 0.2, (0, 0, 0.65), "stone#d8c49a", ridge_x=True)
    box((w - 0.16, 0.012, 0.2), (0, d / 2 + 0.006, 0.08), "windows")
    door(d / 2, 0.32, w=0.12, h=0.24)
    awning(0, d / 2, w - 0.08, 0.36, "cream#c98a3c", depth=0.16, drop=0.05)
    sign("ХЛЕБ", (0, d / 2 + 0.005, 0.52), 0.1, material="cream", board="paint#5a2e1f")
    windows_row(("+x", w / 2), -d / 2, d / 2, 0.3, 2)
    box((0.16, 0.16, 0.55), (-0.28, -0.15, 0.55), "brick") # oven chimney
    box((0.2, 0.2, 0.04), (-0.28, -0.15, 1.1), "stone")
    export("bakery")


def factory():
    """Фабрика (швейная, консервная, разлив, табак): a sawtooth-roof brick works, a chimney and a loading door."""
    w, d = 1.6, 0.9
    box((w, d, 0.06), (0, 0, 0), "stone")
    box((w, d, 0.45), (0, 0, 0.06), "brick")
    for k in range(4): # sawtooth roof: glazed north faces
        x0 = -w / 2 + k * w / 4
        bm = bmesh.new()
        v = [bm.verts.new(p) for p in [(x0, -d / 2, 0.51), (x0 + w / 4, -d / 2, 0.51), (x0 + w / 4, -d / 2, 0.75),
                                       (x0, d / 2, 0.51), (x0 + w / 4, d / 2, 0.51), (x0 + w / 4, d / 2, 0.75)]]
        bm.faces.new([v[0], v[1], v[2]])
        bm.faces.new([v[3], v[5], v[4]])
        bm.faces.new([v[0], v[3], v[5], v[2]])
        bm.faces.new([v[1], v[4], v[3], v[0]])
        me = bpy.data.meshes.new("tooth")
        bm.to_mesh(me)
        bm.free()
        o = bpy.data.objects.new("tooth", me)
        bpy.context.collection.objects.link(o)
        _finish(o, TAR)
        box((0.012, d, 0.22), (x0 + w / 4 - 0.006, 0, 0.52), "windows") # the glazed upright
    windows_row(("+y", d / 2), -w / 2, w / 2, 0.24, 7, w=0.12, h=0.16)
    windows_row(("-y", -d / 2), -w / 2, w / 2, 0.24, 7, w=0.12, h=0.16)
    box((0.3, 0.015, 0.3), (0.55, d / 2 + 0.008, 0.06), "paint#6b2a20")
    cyl(0.08, 1.25, (-0.62, -0.25, 0.0), "brick", 12, r2=0.06)
    cyl(0.075, 0.05, (-0.62, -0.25, 1.25), "stone", 12)
    export("factory")


def steel_mill():
    """Сталелитейный: a blast furnace with hot stoves, two tall stacks and a long shed."""
    box((1.7, 1.0, 0.04), (0, 0, 0), "stone#5a5550")
    box((1.0, 0.45, 0.4), (0.25, 0.22, 0.04), "darkbrick")
    gable(1.0, 0.45, 0.14, (0.25, 0.22, 0.44), TAR, ridge_x=True)
    gable_ends(1.0, 0.45, 0.14, (0.25, 0.22, 0.44), "darkbrick", ridge_x=True)
    windows_row(("+y", 0.445), -0.2, 0.7, 0.24, 5, w=0.1, h=0.12)
    cyl(0.2, 0.75, (-0.5, -0.15, 0.04), "iron", 14, r2=0.13) # blast furnace
    cyl(0.13, 0.2, (-0.5, -0.15, 0.79), "iron", 14, r2=0.07)
    box((0.06, 0.4, 0.04), (-0.5, 0.05, 0.6), "iron") # skip bridge
    for k in range(3): # hot-blast stoves
        cyl(0.09, 0.6, (-0.2 + k * 0.2, -0.32, 0.04), "iron#3c3f42", 12)
        sphere(0.09, (-0.2 + k * 0.2, -0.32, 0.64), "iron#3c3f42", 12, half=True)
    for k in range(2):
        cyl(0.06, 1.35, (0.55 + k * 0.22, -0.3, 0.04), "brick", 10, r2=0.05)
        box((0.12, 0.12, 0.03), (0.55 + k * 0.22, -0.3, 0.3), "iron")
    box((0.1, 0.06, 0.03), (-0.5, 0.06, 0.05), "amber") # glowing tap hole
    export("steel_mill")


# ---------------------------------------------------------------- civic and industry (second batch)

def mini_hall():
    """Мини-ратуша: a small brick civic office with a two-column porch and a cupola."""
    w, d = 1.5, 0.75
    box((w + 0.06, d + 0.06, 0.06), (0, 0, 0), "stone")
    box((w, d, 0.5), (0, 0, 0.06), "brick")
    box((w + 0.05, d + 0.05, 0.04), (0, 0, 0.56), "stone")
    gable(w, d, 0.2, (0, 0, 0.6), SHINGLE_GREEN, over=0.04, ridge_x=True)
    gable_ends(w, d, 0.2, (0, 0, 0.6), "brick", ridge_x=True)
    for x in (-0.12, 0.12):
        cyl(0.03, 0.44, (x, d / 2 + 0.12, 0.06), "stone", 10)
    box((0.4, 0.2, 0.04), (0, d / 2 + 0.09, 0.5), "stone")
    poly_prism_side([(-0.22, 0.54), (0.22, 0.54), (0.0, 0.66)], d / 2 + 0.18, 0.03, "stone", axis="y")
    box((0.14, 0.02, 0.26), (0, d / 2 + 0.005, 0.06), "paint")
    for side, at in (("+y", d / 2), ("-y", -d / 2)):
        windows_row((side, at), -w / 2, -0.2, 0.28, 2, w=0.1, h=0.16, frame="stone")
        windows_row((side, at), 0.2, w / 2, 0.28, 2, w=0.1, h=0.16, frame="stone")
    box((0.2, 0.2, 0.14), (0, 0, 0.74), "cream")
    sphere(0.12, (0, 0, 0.88), COPPER, 12, half=True)
    cyl(0.006, 0.12, (0, 0, 0.99), GOLD, 6)
    export("mini_hall")


def church():
    """Церковь: a white clapboard church with a tall steeple over the door."""
    w, d = 0.8, 1.4
    box((w + 0.05, d + 0.05, 0.05), (0, 0, 0), "stone")
    box((w, d, 0.55), (0, 0, 0.05), CLAP_WHITE)
    gable(w, d, 0.36, (0, 0, 0.6), SHINGLE_BROWN, over=0.05, ridge_x=False)
    gable_ends(w, d, 0.36, (0, 0, 0.6), CLAP_WHITE, ridge_x=False)
    for side, at in (("+x", w / 2), ("-x", -w / 2)): # tall arched-look windows
        windows_row((side, at), -d / 2 + 0.1, d / 2 - 0.35, 0.2, 3, w=0.1, h=0.26, frame="cream")
    # steeple at the front
    sy = d / 2 - 0.12
    box((0.32, 0.32, 0.95), (0, sy, 0.05), CLAP_WHITE)
    box((0.36, 0.36, 0.04), (0, sy, 1.0), "cream")
    box((0.26, 0.26, 0.24), (0, sy, 1.04), CLAP_WHITE)
    for side, at in (("+y", sy + 0.13), ("-y", sy - 0.13)):
        box((0.12, 0.012, 0.14), (0, at + (0.006 if side == "+y" else -0.006), 1.08), "iron") # belfry openings
    cyl(0.2, 0.6, (0, sy, 1.28), SHINGLE_BROWN, 4, r2=0.0).rotation_euler[2] = math.pi / 4
    cyl(0.006, 0.16, (0, sy, 1.86), GOLD, 6)
    box((0.08, 0.008, 0.008), (0, sy, 1.95), GOLD)
    box((0.16, 0.02, 0.3), (0, d / 2 + 0.05, 0.05), "paint#6b2a20") # doors
    box((0.24, 0.16, 0.03), (0, d / 2 + 0.08, 0.0), "stone")
    export("church")


def school():
    """Школа: a red brick schoolhouse with a bell cupola and a flag pole."""
    w, d = 1.4, 0.85
    box((w + 0.05, d + 0.05, 0.06), (0, 0, 0), "stone")
    box((w, d, 0.62), (0, 0, 0.06), "brick")
    box((w + 0.04, d + 0.04, 0.03), (0, 0, 0.36), "stone")
    gable(w, d, 0.24, (0, 0, 0.68), "roof", over=0.05, ridge_x=True)
    gable_ends(w, d, 0.24, (0, 0, 0.68), "brick", ridge_x=True)
    for z in (0.16, 0.46):
        for side, at in (("+y", d / 2), ("-y", -d / 2)):
            windows_row((side, at), -w / 2, -0.15, z, 3, w=0.11, h=0.16, frame="cream")
            windows_row((side, at), 0.15, w / 2, z, 3, w=0.11, h=0.16, frame="cream")
    box((0.2, 0.02, 0.26), (0, d / 2 + 0.006, 0.06), "paint")
    box((0.28, 0.1, 0.03), (0, d / 2 + 0.05, 0.32), "roof")
    box((0.18, 0.18, 0.18), (0, 0, 0.84), CLAP_WHITE) # bell cupola
    box((0.1, 0.012, 0.1), (0, 0.09, 0.88), "iron")
    cyl(0.15, 0.16, (0, 0, 1.02), "roof", 4, r2=0.0).rotation_euler[2] = math.pi / 4
    cyl(0.008, 0.9, (w / 2 - 0.05, d / 2 + 0.25, 0.0), "iron", 6) # flag pole
    box((0.2, 0.006, 0.12), (w / 2 + 0.05, d / 2 + 0.25, 0.75), "red")
    export("school")


def theatre():
    """Театр: an art-deco picture house with a lit marquee and a tall vertical sign."""
    w, d = 1.3, 1.3
    box((w, d, 0.05), (0, 0, 0), "stone")
    box((w, d, 0.85), (0, 0, 0.05), STONE_LIGHT)
    box((w * 0.6, d * 0.9, 0.18), (0, -0.05, 0.9), STONE_LIGHT) # stepped top
    box((w * 0.3, d * 0.6, 0.14), (0, -0.05, 1.08), STONE_LIGHT)
    for k in range(5): # deco piers
        x = -w / 2 + w * (k + 0.5) / 5
        box((0.05, 0.03, 0.85), (x, d / 2 + 0.015, 0.05), "stone")
    windows_row(("+y", d / 2 + 0.03), -w / 2, w / 2, 0.62, 4, w=0.12, h=0.18, frame=None, sill=False)
    box((w * 0.9, 0.34, 0.08), (0, d / 2 + 0.17, 0.36), "iron") # marquee
    box((w * 0.9, 0.012, 0.1), (0, d / 2 + 0.34, 0.37), "amber")
    sign("ТЕАТР", (0, d / 2 + 0.35, 0.42), 0.075, material=GOLD)
    box((0.12, 0.06, 0.8), (0.45, d / 2 + 0.06, 0.5), AWN_RED) # vertical sign
    box((0.025, 0.065, 0.76), (0.45, d / 2 + 0.07, 0.52), "amber")
    box((0.5, 0.012, 0.26), (0, d / 2 + 0.006, 0.05), "windows") # lobby doors
    for x in (-0.5, 0.5): # poster boards
        box((0.16, 0.015, 0.22), (x, d / 2 + 0.008, 0.08), "cream#c98a3c")
    export("theatre")


def market():
    """Рынок: three canvas stalls with striped awnings, crates of produce and barrels."""
    box((1.8, 0.9, 0.02), (0, 0, 0), "stone#bfae8c")
    for k, (stripe, goods) in enumerate(((AWN_RED, "cream#c8562f"), (AWN_GREEN, "cream#7aa63c"), ("cream#3f6fa0", "cream#e0b43a"))):
        x = -0.6 + k * 0.6
        box((0.46, 0.3, 0.16), (x, 0.0, 0.02), "wood") # counter
        box((0.42, 0.26, 0.03), (x, 0.0, 0.18), goods)
        for px in (-0.21, 0.21):
            for py in (-0.14, 0.14):
                box((0.02, 0.02, 0.42), (x + px, py, 0.02), "wood")
        for i in range(4): # striped roof
            awning(x - 0.18 + i * 0.12, -0.17, 0.121, 0.5, stripe if i % 2 == 0 else "cream#efe6d2", depth=0.36, drop=0.08)
        box((0.12, 0.1, 0.07), (x - 0.12, 0.27, 0.02), "wood")
        box((0.12, 0.1, 0.07), (x + 0.08, 0.28, 0.02), "wood")
    for x in (0.82, 0.7):
        cyl(0.05, 0.12, (x, -0.3, 0.02), "wood", 10)
    export("market")


def cement_works():
    """Цементный завод: three tall cement silos, a long rotary kiln and a dusty shed."""
    box((1.7, 0.9, 0.03), (0, 0, 0), "stone#a9a29a")
    for k in range(3):
        cyl(0.14, 0.95, (-0.62 + k * 0.3, -0.18, 0.03), "stone#cfcac0", 14)
        cyl(0.145, 0.06, (-0.62 + k * 0.3, -0.18, 0.98), "iron", 14, r2=0.06)
    box((0.9, 0.06, 0.05), (-0.32, -0.18, 1.0), "iron") # conveyor over the silos
    kiln = cyl(0.09, 1.0, (0, 0, 0), "iron#6a5e52", 12)
    kiln.rotation_euler = (0, math.pi / 2 - 0.06, 0)
    kiln.location = (0.2, 0.25, 0.2)
    for x in (-0.15, 0.2, 0.55):
        box((0.06, 0.12, 0.14), (x, 0.25, 0.03), "stone")
    box((0.55, 0.38, 0.32), (0.5, -0.18, 0.03), "stone#cfcac0")
    gable(0.55, 0.38, 0.12, (0.5, -0.18, 0.35), TAR, ridge_x=True)
    gable_ends(0.55, 0.38, 0.12, (0.5, -0.18, 0.35), "stone#cfcac0", ridge_x=True)
    windows_row(("+y", 0.01), 0.25, 0.75, 0.18, 2)
    cyl(0.05, 0.75, (0.72, -0.3, 0.35), "brick", 10, r2=0.04)
    export("cement_works")


def glassworks():
    """Стекольный завод: a brick bottle-oven cone with a glowing door and a glass shed."""
    box((1.6, 0.9, 0.03), (0, 0, 0), "stone#9a8a78")
    cyl(0.36, 0.95, (-0.42, 0.0, 0.03), "brick", 16, r2=0.12) # the cone
    cyl(0.13, 0.12, (-0.42, 0.0, 0.98), "brick", 16, r2=0.11)
    box((0.14, 0.05, 0.16), (-0.42, 0.34, 0.03), "amber") # furnace glow
    box((0.75, 0.5, 0.36), (0.38, 0.0, 0.03), "darkbrick")
    gable(0.75, 0.5, 0.14, (0.38, 0.0, 0.39), TAR, ridge_x=True)
    gable_ends(0.75, 0.5, 0.14, (0.38, 0.0, 0.39), "darkbrick", ridge_x=True)
    box((0.6, 0.012, 0.12), (0.38, 0.25, 0.2), "windows")
    for k in range(4): # crates of glass and bottles
        box((0.1, 0.1, 0.08), (0.1 + k * 0.14, 0.36, 0.03), "wood")
        box((0.08, 0.08, 0.02), (0.1 + k * 0.14, 0.36, 0.11), "blue#7fb4c4")
    export("glassworks")


# ---------------------------------------------------------------- props

def crates():
    for (x, y, z, s) in ((-0.17, 0, 0, 0.3), (0.16, 0.03, 0, 0.28), (0.0, 0.0, 0.3, 0.24)):
        box((s, s, s), (x, y, z), "wood")
        box((s + 0.01, 0.02, 0.03), (x, y + s / 2, z + s * 0.45), "wood#7a5532")
        box((s + 0.01, 0.02, 0.03), (x, y - s / 2, z + s * 0.45), "wood#7a5532")
    export("crates")


def barrels():
    for x in (-0.2, 0.0, 0.2):
        cyl(0.09, 0.3, (x, 0, 0), "wood", 12)
        cyl(0.093, 0.02, (x, 0, 0.06), "iron", 12)
        cyl(0.093, 0.02, (x, 0, 0.22), "iron", 12)
    export("barrels")


def lamp():
    cyl(0.04, 0.08, (0, 0, 0), "iron", 8)
    cyl(0.018, 1.0, (0, 0, 0.08), "iron", 8)
    box((0.1, 0.1, 0.14), (0, 0, 1.06), "amber")
    cyl(0.08, 0.06, (0, 0, 1.2), "iron", 4, r2=0.01).rotation_euler[2] = math.pi / 4
    export("lamp")


def fence():
    """A wooden paddock: posts and two rails around a 1.3 x 0.85 rectangle."""
    w, d, h = 1.27, 0.84, 0.27
    for side in ((0, d / 2, w, True), (0, -d / 2, w, True), (w / 2, 0, d, False), (-w / 2, 0, d, False)):
        x, y, l, along_x = side
        n = max(2, int(l / 0.21) + 1)
        for i in range(n):
            t = -l / 2 + l * i / (n - 1)
            box((0.03, 0.03, h), (x + t, y, 0) if along_x else (x, y + t, 0), "wood")
        for z in (0.09, 0.2):
            box((l, 0.015, 0.03), (x, y, z) if along_x else (x, y, z), "cream", rot_z=0 if along_x else math.pi / 2)
    export("fence")


def planter():
    box((0.4, 0.3, 0.1), (0, 0, 0), "stone")
    sphere(0.13, (-0.08, 0, 0.12), "flat#4f8a3c", 8)
    sphere(0.11, (0.09, 0.02, 0.11), "flat#5e9a42", 8)
    export("planter")


# ---------------------------------------------------------------- vehicles
# Length along Blender Y, built nose to +Y; export() turns them to face Godot +Z, the way the game drives. Wheels stay separate objects named
# "wheel_*" with their spin axis along X, so the game can turn them (src/client/vehicle_motion.gd).

def wheel(x, y, r=0.1, wdt=0.07):
    w = cyl(r, wdt, (0, 0, 0), "rubber", 12)
    w.rotation_euler = (0, math.pi / 2, 0)
    w.location = (x, y, r)
    hub = cyl(r * 0.45, wdt + 0.01, (0, 0, 0), "cream", 8)
    hub.rotation_euler = (0, math.pi / 2, 0)
    hub.location = (x, y, r)
    # join hub into the tyre and keep the pair as one wheel object, origin at the axle
    _parts.pop() # the hub (last added) joins the tyre; drop it before the join deletes it
    bpy.ops.object.select_all(action="DESELECT")
    hub.select_set(True)
    w.select_set(True)
    bpy.context.view_layer.objects.active = w
    bpy.ops.object.join()
    w = bpy.context.active_object
    w.name = "wheel_%d" % len([p for p in _parts if p.name.startswith("wheel")])
    bpy.ops.object.transform_apply(location=False, rotation=True, scale=True)
    return w


def car_body(body, cabin, length=1.16, width=0.56, hood="same", roof=None, rear="trunk"):
    """1920s car: running boards, fenders, long hood with a grille, upright cabin."""
    L, W = length, width
    box((W, L * 0.92, 0.16), (0, 0, 0.12), body) # chassis/body
    box((W + 0.08, L * 0.6, 0.02), (0, -0.02, 0.1), "iron") # running boards
    for y in (L * 0.32, -L * 0.32): # fenders over the wheels
        for sx in (-1, 1):
            box((0.1, 0.26, 0.05), (sx * (W / 2 + 0.01), y, 0.2), body)
    box((W * 0.8, L * 0.36, 0.12), (0, L * 0.26, 0.28), body if hood == "same" else hood) # hood
    box((W * 0.7, 0.02, 0.14), (0, L * 0.46, 0.2), "brass") # grille
    for sx in (-1, 1):
        cyl(0.035, 0.03, (0, 0, 0), "amber", 8).location = (sx * W * 0.3, L * 0.47, 0.32) # headlights
        _parts[-1].rotation_euler = (math.pi / 2, 0, 0)
        box((0.05, 0.02, 0.04), (sx * W * 0.38, -L * 0.46, 0.24), "red") # tail lamps
    box((W * 0.86, L * 0.4, 0.24), (0, -L * 0.12, 0.28), cabin) # cabin
    box((W * 0.9, L * 0.44, 0.03), (0, -L * 0.12, 0.52), roof or cabin) # roof
    box((W * 0.78, 0.012, 0.13), (0, L * 0.081, 0.35), "windows") # windscreen
    for sx in (-1, 1):
        box((0.012, L * 0.32, 0.12), (sx * W * 0.43, -L * 0.12, 0.36), "windows")
    if rear == "trunk":
        box((W * 0.7, 0.12, 0.14), (0, -L * 0.42, 0.2), cabin)
    for y in (L * 0.32, -L * 0.32):
        for sx in (-1, 1):
            wheel(sx * (W / 2 - 0.02), y)


def sedan():
    car_body("paint#2f4a5a", "paint#2f4a5a", roof="iron")
    export("sedan")


def taxi():
    car_body("flat#e2b24c", "flat#e2b24c", roof="iron")
    for k in range(6): # checker band
        box((0.565, 0.05, 0.03), (0, -0.25 + k * 0.1, 0.25), "iron" if k % 2 == 0 else "cream")
    box((0.16, 0.06, 0.05), (0, -0.12, 0.55), "amber") # roof sign
    export("taxi")


def police():
    car_body("flat#23272c", "cream", roof="flat#23272c") # the flashing roof lamps are added by police_view.gd
    export("police")


def delivery():
    """Delivery van: short hood, tall box body with a sign panel."""
    L, W = 1.2, 0.58
    box((W, L * 0.92, 0.14), (0, 0, 0.12), "paint#3f6e5b")
    box((W * 0.8, L * 0.26, 0.12), (0, L * 0.33, 0.26), "paint#3f6e5b")
    box((W * 0.7, 0.02, 0.13), (0, L * 0.47, 0.2), "brass")
    box((W, L * 0.62, 0.46), (0, -L * 0.15, 0.26), "cream#e6d8b8") # box body
    box((0.012, L * 0.4, 0.16), (W / 2 + 0.006, -L * 0.18, 0.4), "paint#3f6e5b") # side sign panels
    box((0.012, L * 0.4, 0.16), (-W / 2 - 0.006, -L * 0.18, 0.4), "paint#3f6e5b")
    box((W * 0.8, 0.012, 0.14), (0, L * 0.161, 0.46), "windows")
    for sx in (-1, 1):
        cyl(0.035, 0.03, (0, 0, 0), "amber", 8).location = (sx * W * 0.3, L * 0.47, 0.3)
        _parts[-1].rotation_euler = (math.pi / 2, 0, 0)
        for y in (L * 0.32, -L * 0.32):
            wheel(sx * (W / 2 - 0.02), y)
    export("delivery")


def truck():
    """Goods truck: red cab, wooden flatbed with crates and a sack."""
    L, W = 1.22, 0.62
    box((W * 0.9, L * 0.95, 0.1), (0, 0, 0.12), "iron")
    box((W * 0.8, L * 0.22, 0.12), (0, L * 0.36, 0.22), "red") # hood
    box((W * 0.7, 0.02, 0.13), (0, L * 0.48, 0.18), "brass")
    box((W * 0.86, L * 0.22, 0.3), (0, L * 0.14, 0.22), "red") # cab
    box((W * 0.9, L * 0.26, 0.03), (0, L * 0.14, 0.52), "roof")
    box((W * 0.78, 0.012, 0.13), (0, L * 0.251, 0.36), "windows")
    box((W, L * 0.55, 0.05), (0, -L * 0.2, 0.22), "wood") # bed
    for sx in (-1, 1):
        box((0.03, L * 0.55, 0.1), (sx * (W / 2 - 0.015), -L * 0.2, 0.27), "wood")
    box((0.2, 0.2, 0.16), (-0.12, -0.16, 0.27), "wood#c7a274")
    box((0.18, 0.18, 0.14), (0.13, -0.33, 0.27), "wood#c7a274")
    sphere(0.09, (0.12, -0.1, 0.33), "cream#cdbb8e", 8)
    for sx in (-1, 1):
        cyl(0.035, 0.03, (0, 0, 0), "amber", 8).location = (sx * W * 0.3, L * 0.48, 0.28)
        _parts[-1].rotation_euler = (math.pi / 2, 0, 0)
        for y in (L * 0.34, -L * 0.3):
            wheel(sx * (W / 2 - 0.02), y, r=0.11)
    export("truck")


def tractor():
    box((0.3, 0.5, 0.18), (0, 0.12, 0.18), "red")
    box((0.22, 0.02, 0.14), (0, 0.37, 0.2), "brass")
    cyl(0.025, 0.18, (0, 0.28, 0.36), "iron", 8) # exhaust
    box((0.26, 0.2, 0.06), (0, -0.16, 0.3), "iron")
    box((0.12, 0.1, 0.12), (0, -0.18, 0.36), "flat#2c2c2c") # seat
    for sx in (-1, 1):
        wheel(sx * 0.22, -0.18, r=0.2, wdt=0.1)
        wheel(sx * 0.17, 0.3, r=0.1, wdt=0.07)
    export("tractor")


def tunnel_portal():
    """Портал туннеля: a stone arch with a brick lining and a dark mouth, front (+Y) to the road outside."""
    w, d, h = 1.0, 0.3, 0.75
    box((w, d, h), (0, 0, 0), "stone")
    box((w + 0.08, d + 0.04, 0.07), (0, 0, h), "stone#c7b590") # coping
    box((0.5, 0.05, 0.42), (0, d / 2 - 0.02, 0.0), "flat#1c1a18") # the dark mouth
    arch = cyl(0.25, 0.05, (0, 0, 0), "flat#1c1a18", 16)
    arch.rotation_euler = (math.pi / 2, 0, 0)
    arch.location = (0, d / 2 - 0.02, 0.42)
    ring = cyl(0.3, 0.04, (0, 0, 0), "brick", 16)
    ring.rotation_euler = (math.pi / 2, 0, 0)
    ring.location = (0, d / 2 - 0.005, 0.42)
    for sx in (-1, 1): # brick jambs and buttresses
        box((0.06, 0.05, 0.42), (sx * 0.28, d / 2 + 0.005, 0.0), "brick")
        box((0.14, 0.4, h * 0.8), (sx * (w / 2 - 0.02), 0.04, 0.0), "stone#c7b590")
    box((0.18, 0.02, 0.08), (0, d / 2 + 0.03, 0.6), "cream") # name plate
    lamp_post = cyl(0.015, 0.25, (0.4, d / 2 + 0.06, h - 0.25), "iron", 6)
    box((0.05, 0.05, 0.06), (0.4, d / 2 + 0.06, h), "amber")
    export("tunnel_portal")


# ---------------------------------------------------------------- people
# Chunky figures in the same style, 0.85 tall (the game's scale), facing Blender -Y (= Godot +Z, the way
# the game walks them). Arms and legs stay separate objects named "limb_*", origin at the shoulder/hip,
# so the game can swing them (src/client/police_view.gd).
SKIN = "base#e0b48c"


def limb(name, pivot, objs):
    bpy.ops.object.select_all(action="DESELECT")
    for o in objs:
        _parts.remove(o)
        o.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    if len(objs) > 1:
        bpy.ops.object.join()
    o = bpy.context.active_object
    o.name = name
    bpy.ops.object.transform_apply(location=False, rotation=True, scale=True)
    bpy.context.scene.cursor.location = pivot
    bpy.ops.object.origin_set(type="ORIGIN_CURSOR")
    bpy.context.scene.cursor.location = (0, 0, 0)
    _parts.append(o)
    return o


def person(coat, trousers, hat, long_coat=False, extra=None):
    hip = 0.3
    for side, x in (("l", -0.055), ("r", 0.055)):
        leg = box((0.075, 0.085, hip - 0.04), (x, 0, 0.04), trousers)
        shoe = box((0.08, 0.12, 0.045), (x, -0.015, 0), "base#2a2420")
        limb("limb_leg_" + side, (x, 0, hip), [leg, shoe])
    torso_h = 0.3
    if long_coat: # a coat down to the knees, wider at the hem
        cyl(0.125, 0.2, (0, 0, 0.14), coat, 8, 0.11).scale = (1.0, 0.75, 1.0)
    box((0.22, 0.15, torso_h), (0, 0, hip), coat)
    box((0.225, 0.155, 0.035), (0, 0, hip + 0.02), "base#3a2c22") # belt
    for i in range(3):
        box((0.018, 0.01, 0.018), (0, -0.078, hip + 0.07 + i * 0.07), "brass")
    box((0.075, 0.075, 0.035), (0, 0, hip + torso_h), SKIN) # neck
    head = box((0.135, 0.13, 0.13), (0, 0, hip + torso_h + 0.03), SKIN)
    top = hip + torso_h + 0.16
    if hat == "cap": # a police cap with a peak and a badge
        box((0.15, 0.15, 0.05), (0, 0, top - 0.01), "base#1f2a44")
        box((0.13, 0.06, 0.012), (0, -0.09, top - 0.01), "base#151515")
        box((0.03, 0.01, 0.026), (0, -0.078, top + 0.005), "brass")
    elif hat == "fedora":
        cyl(0.13, 0.014, (0, 0, top - 0.012), "base#4a3a2c", 12)
        cyl(0.075, 0.075, (0, 0, top), "base#5a4636", 10, 0.068)
        cyl(0.077, 0.018, (0, 0, top + 0.004), "base#2a2420", 10)
    elif hat == "bowler":
        cyl(0.11, 0.012, (0, 0, top - 0.01), "base#1e1e1e", 12)
        sphere(0.075, (0, 0, top + 0.01), "base#1e1e1e", 10, half=True)
    shoulder = hip + torso_h - 0.035
    for side, x in (("l", -0.14), ("r", 0.14)):
        arm = box((0.06, 0.07, 0.24), (x, 0, shoulder - 0.24), coat)
        hand = box((0.05, 0.05, 0.05), (x, 0, shoulder - 0.29), SKIN)
        objs = [arm, hand]
        if extra is not None and side == "r":
            objs += extra(x, shoulder)
        limb("limb_arm_" + side, (x, 0, shoulder), objs)


def officer():
    """Городовой: navy coat with brass buttons, peaked cap, a baton at the belt."""
    person("base#2b3a5c", "base#24304a", "cap")
    box((0.02, 0.02, 0.14), (0.12, -0.03, 0.24), "base#3a2c22")
    export("officer")


def detective():
    """Детектив: a long tan trench coat, fedora, a folded newspaper in his hand."""
    def paper(x, shoulder):
        return [box((0.1, 0.02, 0.07), (x, -0.05, shoulder - 0.3), "base#e8dfc8")]
    person("base#b39566", "base#4a4540", "fedora", long_coat=True, extra=paper)
    export("detective")


def inspector():
    """Инспектор: a brown suit, bowler hat, a clipboard."""
    def board(x, shoulder):
        return [box((0.09, 0.015, 0.12), (x, -0.05, shoulder - 0.32), "wood"),
                box((0.075, 0.017, 0.09), (x, -0.052, shoulder - 0.32), "base#efe4cc")]
    person("base#6b4f36", "base#4a3a2c", "bowler", extra=board)
    export("inspector")


MODELS = [house_0, house_1, house_2, house_3, town_hall, saloon, general_store, warehouse, barn, mine,
          brickworks, sawmill, bakery, factory, steel_mill, mini_hall, church, school, theatre, market,
          cement_works, glassworks, crates, barrels, lamp, fence, planter, sedan, taxi, police, delivery,
          truck, tractor, tunnel_portal, officer, detective, inspector]


clear()
for fn in MODELS:
    if ONLY and fn.__name__ not in ONLY:
        continue
    try:
        fn()
    except Exception as e: # one broken model must not stop the rest
        import traceback
        traceback.print_exc()
        print("FAILED", fn.__name__, e)
        _parts = []
        clear()
