extends Node3D
# «Регионы»: the police you can see. Built only from what the snapshot already gives this player:
#   - your heat per region  -> patrol cars cruise the roads there (more heat, more patrols);
#   - your cases            -> a check: an inspector's car drives up to the address, parks, the inspector
#                              waits at the door, a blue ring shows how far the check reaches, red pins
#                              mark your running rooms inside it;
#                              a search: three squad cars race in with sirens, officers and a striped
#                              cordon close the building, the ring turns red and pulses;
#   - the raid event        -> dust bursts where the rooms cave in, officers carry crates to the cars,
#                              «ОБЛАВА» over the address; the building stays boarded up while sealed;
#   - rivals' raids (news)  -> only sirens cruising in that region: the papers never name the owner.
# Nothing here reaches the simulation; rivals' cases are never in this player's snapshot.

const CityMapScript = preload("res://src/sim/city_map.gd")
const Underworld = preload("res://src/sim/underworld.gd")

const VehicleMotionScript = preload("res://src/client/vehicle_motion.gd")
const CASE_CHECK: int = 2
const CASE_SEARCH: int = 3
const TILE: float = 2.0
const LANE: float = 0.42 # metres right of the road's middle
const PATROL_SPEED: float = 1.5 # tiles per second
const RUSH_SPEED: float = 3.2
const MAX_PATROLS: int = 10
const RAID_SHOW_SEC: float = 30.0
const NEWS_SEC: float = 90.0
const RED: Color = Color(1.0, 0.12, 0.08)
const BLUE: Color = Color(0.2, 0.38, 1.0)

var _view: Node3D
var _map: CityMapScript
var _data: Object
var _kit: Object
var _police_cfg: Dictionary = {}

var _time: float = 0.0
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _road_version: int = -1
var _roads_of_region: Dictionary = {} # region -> Array[Vector2i]
var _cars: Array = [] # Dictionary per car, see _new_car
var _scenes: Dictionary = {} # target building id -> Dictionary, see _scene_for
var _raids: Array = [] # Dictionary: root, until
var _seals: Dictionary = {} # building id -> Node3D boards
var _last_seq: int = -1
var _raided: Dictionary = {} # district -> time of its raid event (this player)
var _news: Dictionary = {} # district -> time until rivals' raid sirens cruise there
var _target_of: Dictionary = {} # district -> last checked/searched building id
var _mats: Dictionary = {}


func setup(view: Node3D, map: CityMapScript, data: Object, kit: Object) -> void:
	_view = view
	_map = map
	_data = data
	_kit = kit
	_rng.seed = 1931
	_police_cfg = {"model": str((_kit.get("visuals") as Dictionary).get("underworld", {}).get("police_model", "res://assets/period/police.tscn")), "length": 1.05}


# ---------------------------------------------------------------- snapshot

func apply(snap: Dictionary) -> void:
	var rv: int = int(snap.get("road_version", 0))
	if rv != _road_version:
		_road_version = rv
		_index_roads()
	var me: Dictionary = _view.call("my_player")
	if _last_seq < 0: # joining: old events are history, not news
		for ev_var in me.get("events", []):
			_last_seq = maxi(_last_seq, int((ev_var as Dictionary).get("seq", 0)))
		_last_seq = maxi(_last_seq, 0)
	for ev_var in me.get("events", []):
		var ev: Dictionary = ev_var
		if int(ev.get("seq", 0)) <= _last_seq:
			continue
		_last_seq = int(ev["seq"])
		var region: int = _region_named(str((ev.get("params", {}) as Dictionary).get("district", "")))
		match str(ev.get("kind", "")):
			"raid":
				_raided[region] = _time
			"raid_news":
				_news[region] = _time + NEWS_SEC
	var buildings: Dictionary = _view.get("_buildings_by_id")
	_sync_scenes(me.get("cases", []), buildings)
	_sync_patrols(snap.get("districts", []))
	_sync_seals(buildings)


func _region_named(name: String) -> int:
	for i in range(_map.district_count()):
		if _map.district_names[i] == name:
			return i
	return -1


func _index_roads() -> void:
	_roads_of_region.clear()
	for y in range(_map.height):
		for x in range(_map.width):
			var t: Vector2i = Vector2i(x, y)
			if _map.is_road(t):
				var r: int = _map.district_at(t)
				if not _roads_of_region.has(r):
					_roads_of_region[r] = []
				(_roads_of_region[r] as Array).append(t)


# ---------------------------------------------------------------- cases: check, search, raid

func _sync_scenes(cases: Array, buildings: Dictionary) -> void:
	var wanted: Dictionary = {} # target -> case
	for c_var in cases:
		var c: Dictionary = c_var
		var stage: int = int(c.get("stage", 0))
		var target: int = int(c.get("target", -1))
		if stage < CASE_CHECK or not buildings.has(target):
			continue
		_target_of[int(c["district"])] = target
		if not wanted.has(target) or stage > int((wanted[target] as Dictionary)["stage"]):
			wanted[target] = c
	for id_var in _scenes.keys():
		if wanted.has(id_var):
			continue
		var sc: Dictionary = _scenes[id_var]
		var raided_at: float = float(_raided.get(int(sc["district"]), -999.0))
		if _time - raided_at < 5.0:
			_start_raid(sc)
		else:
			_end_scene(sc, true)
		_scenes.erase(id_var)
	for target in wanted.keys():
		var c2: Dictionary = wanted[target]
		var sc2: Dictionary = _scenes.get(target, {})
		if sc2.is_empty():
			sc2 = _scene_for(int(target), buildings[target], int(c2["district"]))
			_scenes[target] = sc2
		var stage2: int = int(c2["stage"])
		if stage2 != int(sc2["stage"]):
			_set_stage(sc2, stage2, buildings)
		var label: Label3D = sc2["label"]
		label.text = "%s  ·  %d с" % ["ОБЫСК" if stage2 == CASE_SEARCH else "ПРОВЕРКА", int(c2.get("timer", 0))]


func _scene_for(target: int, b: Dictionary, district: int) -> Dictionary:
	var r: Rect2i = _rect(b)
	var root: Node3D = Node3D.new()
	add_child(root)
	var center: Vector3 = _view.call("rect_center", r)
	var label: Label3D = _label3d(64, Color.WHITE)
	label.position = center + Vector3(0, 5.2, 0)
	root.add_child(label)
	var door: Vector2i = _door_road(r, int(b.get("rot", 0)))
	return {"target": target, "district": district, "rect": r, "rot": int(b.get("rot", 0)), "root": root, "label": label, "center": center,
		"door": door, "stage": 0, "cars": [], "ring": null, "pins": [], "dressing": null}


func _set_stage(sc: Dictionary, stage: int, buildings: Dictionary) -> void:
	sc["stage"] = stage
	var root: Node3D = sc["root"]
	var r: Rect2i = sc["rect"]
	var search: bool = stage == CASE_SEARCH
	if sc["ring"] != null:
		(sc["ring"] as Node).queue_free()
	var radius: int = int(_data.call("bal_i", "search_radius" if search else "check_radius"))
	var ring_r: float = float(radius) + float(maxi(r.size.x, r.size.y)) * 0.5
	var ring: MeshInstance3D = _view.call("_ring", sc["center"], ring_r, Color(RED, 0.55) if search else Color(0.55, 0.75, 1.0, 0.5), 0.35)
	root.add_child(ring)
	sc["ring"] = ring
	(sc["label"] as Label3D).modulate = Color(1.0, 0.45, 0.38) if search else Color(0.7, 0.85, 1.0)
	for p in sc["pins"]:
		(p as Node).queue_free()
	sc["pins"] = []
	for e_var in buildings.values(): # your rooms the police would find from this address
		var e: Dictionary = e_var
		if str(e.get("layer", "")) != "basement":
			continue
		if not search and (bool(e.get("paused", false)) or bool(_data.call("is_storage", str(e["type"])))):
			continue
		if Underworld.rect_gap(r, _rect(e)) > radius:
			continue
		var pin: Node3D = _risk_pin(_view.call("rect_center", _rect(e)))
		root.add_child(pin)
		(sc["pins"] as Array).append(pin)
	if sc["dressing"] != null:
		(sc["dressing"] as Node).queue_free()
	var dressing: Node3D = Node3D.new()
	root.add_child(dressing)
	sc["dressing"] = dressing
	if search:
		_cordon(dressing, r)
		var spots: Array[Vector3] = _around(r, 4, 1.25)
		for i in range(spots.size()):
			dressing.add_child(_figure(spots[i], sc["center"], Color(0.1, 0.14, 0.3), true))
	else:
		var spot: Array[Vector3] = _around(r, 1, 0.9, int(sc["rot"]))
		dressing.add_child(_figure(spot[0], sc["center"], Color(0.32, 0.25, 0.18), false))
	var want_cars: int = 3 if search else 1
	var have: int = (sc["cars"] as Array).size()
	for i in range(have, want_cars):
		var car: Dictionary = _rush_car(sc, i, float(i - have) * 1.4)
		if not car.is_empty():
			(sc["cars"] as Array).append(car)
	for car_var in sc["cars"]:
		(car_var as Dictionary)["siren"] = search


# A car that drives from further down the road to a spot by the door.
func _rush_car(sc: Dictionary, slot: int, delay: float) -> Dictionary:
	var door: Vector2i = sc["door"]
	if door.x < 0:
		return {}
	var tree: Dictionary = _road_tree(door, 16)
	var park: Vector2i = _park_tile(tree, door, slot)
	var start: Vector2i = _far_tile(tree, 10 + slot * 2)
	var path: Array[Vector2i] = _path_to(tree, start, door)
	if park != door: # the last steps: from the door to this car's own spot
		path.append(park)
	var car: Dictionary = _new_car(path, RUSH_SPEED, -1)
	car["mode"] = "arrive"
	car["delay"] = delay
	car["node"].visible = delay <= 0.0
	return car


func _end_scene(sc: Dictionary, drive_off: bool) -> void:
	for car_var in sc["cars"]:
		var car: Dictionary = car_var
		if drive_off and not (car["path"] as Array).is_empty():
			var back: Array[Vector2i] = []
			for t in car["path"]:
				back.push_front(t)
			car["path"] = back
			car["i"] = 0
			car["t"] = 0.0
			car["mode"] = "leave"
			car["siren"] = false
			car["speed"] = PATROL_SPEED * 1.4
		else:
			car["mode"] = "leave"
			car["path"] = []
	(sc["root"] as Node).queue_free()


func _start_raid(sc: Dictionary) -> void:
	var root: Node3D = Node3D.new()
	add_child(root)
	var label: Label3D = _label3d(96, Color(1.0, 0.3, 0.22))
	label.text = "ОБЛАВА"
	label.position = (sc["center"] as Vector3) + Vector3(0, 6.0, 0)
	root.add_child(label)
	var flash: OmniLight3D = OmniLight3D.new()
	flash.name = "Flash"
	flash.light_color = Color(1.0, 0.6, 0.3)
	flash.light_energy = 8.0
	flash.omni_range = 18.0
	flash.position = (sc["center"] as Vector3) + Vector3(0, 3.0, 0)
	root.add_child(flash)
	for p in sc["pins"]: # the rooms cave in: dust from the ground above each
		root.add_child(_dust((p as Node3D).position))
	root.add_child(_dust(sc["center"]))
	_cordon(root, sc["rect"])
	var spots: Array[Vector3] = _around(sc["rect"], 5, 1.3)
	for s in spots:
		root.add_child(_figure(s, sc["center"], Color(0.1, 0.14, 0.3), true))
	# Crates carried out to the parked cars, over and over while the raid lasts.
	for car_var in sc["cars"]:
		var car: Dictionary = car_var
		car["siren"] = true
		var crate: MeshInstance3D = _box(Vector3(0.38, 0.3, 0.38), Color(0.5, 0.34, 0.18))
		crate.set_meta("from", (sc["center"] as Vector3) + Vector3(0, 0.6, 0))
		crate.set_meta("to", (car["node"] as Node3D).position + Vector3(0, 0.6, 0))
		crate.set_meta("phase", _rng.randf())
		crate.add_to_group("police_crates")
		root.add_child(crate)
	_raids.append({"root": root, "until": _time + RAID_SHOW_SEC, "cars": sc["cars"], "flash": flash})
	(sc["ring"] as Node).reparent(root)
	(sc["root"] as Node).queue_free()


# ---------------------------------------------------------------- patrols

func _sync_patrols(districts: Array) -> void:
	var rumor: float = float(_data.call("bal_f", "case_rumor_heat"))
	var check: float = float(_data.call("bal_f", "case_check_heat"))
	var want: Dictionary = {} # region -> [count, sirens]
	var total: int = 0
	for d_var in districts:
		var d: Dictionary = d_var
		var i: int = int(d.get("index", -1))
		var heat: float = float(d.get("my_heat", 0.0))
		var n: int = 0
		if heat >= rumor:
			n = 1 if heat < check else 2
		var sirens: bool = float(_news.get(i, 0.0)) > _time
		if sirens:
			n = maxi(n, 2)
		if n > 0 and _roads_of_region.has(i):
			n = mini(n, MAX_PATROLS - total)
			total += n
			want[i] = [n, sirens]
	var have: Dictionary = {}
	for car_var in _cars:
		var car: Dictionary = car_var
		if str(car["mode"]) != "patrol":
			continue
		var reg: int = int(car["region"])
		if not want.has(reg) or int(have.get(reg, 0)) >= int((want[reg] as Array)[0]):
			car["mode"] = "leave"
			car["path"] = []
			continue
		have[reg] = int(have.get(reg, 0)) + 1
		car["siren"] = bool((want[reg] as Array)[1])
	for reg2 in want.keys():
		for _k in range(int(have.get(reg2, 0)), int((want[reg2] as Array)[0])):
			var roads: Array = _roads_of_region[reg2]
			var start: Vector2i = roads[_rng.randi() % roads.size()]
			var car2: Dictionary = _new_car([start], PATROL_SPEED, int(reg2))
			car2["siren"] = bool((want[reg2] as Array)[1])


func _new_car(path: Array[Vector2i], speed: float, region: int) -> Dictionary:
	var node: Node3D = _kit.call("vehicle", _police_cfg)
	add_child(node)
	var h: float = float(node.get_meta("height", 0.5))
	var red: MeshInstance3D = _box(Vector3(0.14, 0.07, 0.1), RED, true)
	red.position = Vector3(-0.1, h + 0.04, 0.0)
	var blue: MeshInstance3D = _box(Vector3(0.14, 0.07, 0.1), BLUE, true)
	blue.position = Vector3(0.1, h + 0.04, 0.0)
	node.add_child(red)
	node.add_child(blue)
	if not path.is_empty():
		node.position = _lane_pos(path, 0, 0.0)
	var car: Dictionary = {"node": node, "path": path, "i": 0, "t": 0.0, "speed": speed, "mode": "patrol", "region": region,
		"motion": VehicleMotionScript.new(node, 0.0), "siren": false, "red": red, "blue": blue, "light": null, "delay": 0.0, "fade": 1.0}
	_cars.append(car)
	return car


# ---------------------------------------------------------------- per frame

func _process(delta: float) -> void:
	_time += delta
	var flash_red: bool = fmod(_time, 0.5) < 0.25
	var lights_used: int = 0
	var gone: Array = []
	for car_var in _cars:
		var car: Dictionary = car_var
		var node: Node3D = car["node"]
		if float(car["delay"]) > 0.0:
			car["delay"] = float(car["delay"]) - delta
			node.visible = float(car["delay"]) <= 0.0
			continue
		_drive(car, delta)
		var siren: bool = bool(car["siren"])
		_light_box(car["red"], siren and flash_red, siren)
		_light_box(car["blue"], siren and not flash_red, siren)
		var want_light: bool = siren and lights_used < 6
		if want_light:
			lights_used += 1
			if car["light"] == null:
				var l: OmniLight3D = OmniLight3D.new()
				l.omni_range = 7.0
				l.light_energy = 2.5
				l.position = Vector3(0, 1.0, 0)
				node.add_child(l)
				car["light"] = l
			(car["light"] as OmniLight3D).light_color = RED if flash_red else BLUE
		elif car["light"] != null:
			(car["light"] as Node).queue_free()
			car["light"] = null
		if str(car["mode"]) == "leave" and (car["path"] as Array).size() <= 1:
			car["fade"] = float(car["fade"]) - delta * 1.5
			node.scale = Vector3.ONE * maxf(0.01, float(car["fade"]))
			if float(car["fade"]) <= 0.0:
				gone.append(car)
	for car2 in gone:
		(car2["node"] as Node).queue_free()
		_cars.erase(car2)
	for sc_var in _scenes.values():
		var sc: Dictionary = sc_var
		if int(sc["stage"]) == CASE_SEARCH and sc["ring"] != null:
			var pulse: float = 0.35 + 0.3 * (0.5 + 0.5 * sin(_time * 5.0))
			(((sc["ring"] as MeshInstance3D).mesh as PrimitiveMesh).material as StandardMaterial3D).albedo_color.a = pulse
		for p in sc["pins"]:
			(p as Node3D).get_child(0).scale = Vector3.ONE * (1.0 + 0.15 * sin(_time * 6.0))
	for crate_var in get_tree().get_nodes_in_group("police_crates"):
		var crate: Node3D = crate_var
		if not is_ancestor_of(crate):
			continue
		var ph: float = fmod(_time * 0.4 + float(crate.get_meta("phase")), 1.0)
		var a: Vector3 = crate.get_meta("from")
		var b: Vector3 = crate.get_meta("to")
		crate.position = a.lerp(b, ph) + Vector3(0, 0.25 * sin(ph * PI), 0)
	var done: Array = []
	for raid_var in _raids:
		var raid: Dictionary = raid_var
		var flash: OmniLight3D = raid["flash"]
		if is_instance_valid(flash):
			flash.light_energy = maxf(0.0, flash.light_energy - delta * 4.0)
		if _time >= float(raid["until"]):
			done.append(raid)
	for raid2 in done:
		for car_var2 in raid2["cars"]:
			var car3: Dictionary = car_var2
			car3["mode"] = "leave"
			car3["siren"] = false
			car3["path"] = []
		(raid2["root"] as Node).queue_free()
		_raids.erase(raid2)


func _drive(car: Dictionary, delta: float) -> void:
	var path: Array = car["path"]
	var node: Node3D = car["node"]
	if str(car["mode"]) == "patrol" and int(car["i"]) >= path.size() - 1:
		_extend_patrol(car)
		path = car["path"]
	if int(car["i"]) >= path.size() - 1:
		if str(car["mode"]) == "arrive":
			car["mode"] = "parked"
		return
	car["t"] = float(car["t"]) + delta * float(car["speed"])
	while float(car["t"]) >= 1.0 and int(car["i"]) < path.size() - 1:
		car["t"] = float(car["t"]) - 1.0
		car["i"] = int(car["i"]) + 1
	if int(car["i"]) >= path.size() - 1:
		car["t"] = 0.0
	var pos: Vector3 = _lane_pos(path, int(car["i"]), float(car["t"]))
	(car["motion"] as RefCounted).call("drive_to", pos, delta) # nose, wheels, body rock


# A patrol drives on: the next few road tiles of a random walk that avoids turning back.
func _extend_patrol(car: Dictionary) -> void:
	var path: Array = car["path"]
	var cur: Vector2i = path[path.size() - 1]
	var prev: Vector2i = path[path.size() - 2] if path.size() >= 2 else Vector2i(-9999, -9999)
	var fresh: Array[Vector2i] = [cur]
	if path.size() >= 2:
		fresh.push_front(prev)
	for _s in range(8):
		var options: Array[Vector2i] = []
		for d in CityMapScript.DIRS:
			var n: Vector2i = cur + d
			if _map.is_road(n) and n != prev:
				options.append(n)
		if options.is_empty():
			if not _map.is_road(prev):
				break
			options.append(prev) # dead end: turn round
		var nxt: Vector2i = options[_rng.randi() % options.size()]
		prev = cur
		cur = nxt
		fresh.append(cur)
	car["path"] = fresh
	car["i"] = 1 if fresh.size() >= 2 and path.size() >= 2 else 0
	car["t"] = 0.0
	if fresh.size() < 2:
		car["path"] = [cur, cur]


# Position on the right-hand side of the road between path[i] and path[i+1].
func _lane_pos(path: Array, i: int, t: float) -> Vector3:
	var a: Vector2i = path[clampi(i, 0, path.size() - 1)]
	var b: Vector2i = path[clampi(i + 1, 0, path.size() - 1)]
	var pa: Vector3 = _view.call("tile_to_world", Vector2(a))
	var pb: Vector3 = _view.call("tile_to_world", Vector2(b))
	var f: Vector3 = pb - pa
	var side: Vector3 = Vector3.ZERO
	if f.length_squared() > 0.0001:
		f = f.normalized()
		side = Vector3(-f.z, 0.0, f.x) * LANE
	return pa.lerp(pb, t) + side + Vector3(0, 0.02, 0)


# ---------------------------------------------------------------- roads

# The road tile in front of the building's door (or the nearest road next to it).
func _door_road(r: Rect2i, rot: int) -> Vector2i:
	var dir: Vector2i = CityMapScript.DIRS[clampi(rot, 0, 3)]
	var mid: Vector2i = r.position + r.size / 2
	var front: Vector2i
	if dir.x != 0:
		front = Vector2i(r.position.x - 1 if dir.x < 0 else r.end.x, mid.y)
	else:
		front = Vector2i(mid.x, r.position.y - 1 if dir.y < 0 else r.end.y)
	if _map.is_road(front):
		return front
	var best: Vector2i = Vector2i(-1, -1)
	var best_d: int = 1 << 20
	for y in range(r.position.y - 2, r.end.y + 2):
		for x in range(r.position.x - 2, r.end.x + 2):
			var t: Vector2i = Vector2i(x, y)
			if _map.is_road(t):
				var dd: int = absi(t.x - front.x) + absi(t.y - front.y)
				if dd < best_d:
					best_d = dd
					best = t
	return best


# Breadth-first over roads from `from`: tile -> [parent, steps].
func _road_tree(from: Vector2i, depth: int) -> Dictionary:
	var tree: Dictionary = {from: [from, 0]}
	var front: Array[Vector2i] = [from]
	for step in range(1, depth + 1):
		var next: Array[Vector2i] = []
		for t in front:
			for d in CityMapScript.DIRS:
				var n: Vector2i = t + d
				if _map.is_road(n) and not tree.has(n):
					tree[n] = [t, step]
					next.append(n)
		if next.is_empty():
			break
		front = next
	return tree


func _far_tile(tree: Dictionary, steps: int) -> Vector2i:
	var best: Vector2i = tree.keys()[0]
	var best_s: int = -1
	var keys: Array = tree.keys()
	keys.shuffle()
	for t in keys:
		var s: int = int((tree[t] as Array)[1])
		if s == steps:
			return t
		if s > best_s and s < steps:
			best_s = s
			best = t
	return best


func _park_tile(tree: Dictionary, door: Vector2i, slot: int) -> Vector2i:
	if slot == 0:
		return door
	var near: Array[Vector2i] = []
	for t in tree.keys():
		if int((tree[t] as Array)[1]) == 1:
			near.append(t)
	near.sort()
	return near[(slot - 1) % near.size()] if not near.is_empty() else door


func _path_to(tree: Dictionary, start: Vector2i, door: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var t: Vector2i = start
	for _i in range(64):
		out.append(t)
		if t == door:
			break
		t = (tree[t] as Array)[0]
	return out


# ---------------------------------------------------------------- sealed buildings

func _sync_seals(buildings: Dictionary) -> void:
	var seen: Dictionary = {}
	for e_var in buildings.values():
		var e: Dictionary = e_var
		if int(e.get("sealed", 0)) <= 0 or str(e.get("layer", "")) == "basement":
			continue
		var id: int = int(e["id"])
		seen[id] = true
		if not _seals.has(id):
			_seals[id] = _boards(_rect(e), int(e.get("rot", 0)))
	for id_var in _seals.keys():
		if not seen.has(id_var):
			(_seals[id_var] as Node).queue_free()
			_seals.erase(id_var)


func _boards(r: Rect2i, rot: int) -> Node3D:
	var root: Node3D = Node3D.new()
	add_child(root)
	var dir: Vector2i = CityMapScript.DIRS[clampi(rot, 0, 3)]
	var center: Vector3 = _view.call("rect_center", r)
	var half: float = TILE * float(r.size.x if dir.x != 0 else r.size.y) * 0.5
	var face: Vector3 = center + Vector3(float(dir.x), 0, float(dir.y)) * (half + 0.08)
	for k in [-1.0, 1.0]: # two planks nailed across the door
		var plank: MeshInstance3D = _box(Vector3(1.3, 0.14, 0.05), Color(0.55, 0.38, 0.2))
		plank.position = face + Vector3(0, 0.7, 0)
		plank.rotation.y = atan2(float(dir.x), float(dir.y))
		plank.rotate_object_local(Vector3.FORWARD, k * 0.6)
		root.add_child(plank)
	return root


# ---------------------------------------------------------------- props

func _rect(e: Dictionary) -> Rect2i:
	return Rect2i(int(e["x"]), int(e["y"]), int(e.get("w", 1)), int(e.get("h", 1)))


# `count` points around a footprint, `gap` tiles out; with `rot` >= 0, at the door side only.
func _around(r: Rect2i, count: int, gap: float, rot: int = -1) -> Array[Vector3]:
	var center: Vector3 = _view.call("rect_center", r)
	var hx: float = TILE * float(r.size.x) * 0.5 + gap
	var hz: float = TILE * float(r.size.y) * 0.5 + gap
	var out: Array[Vector3] = []
	if rot >= 0:
		var d: Vector2i = CityMapScript.DIRS[clampi(rot, 0, 3)]
		out.append(center + Vector3(float(d.x) * hx, 0, float(d.y) * hz))
		return out
	for i in range(count):
		var a: float = TAU * (float(i) + 0.5) / float(count)
		out.append(center + Vector3(cos(a) * hx, 0, sin(a) * hz))
	return out


# Striped sawhorses round the building, a little out from its walls.
func _cordon(parent: Node3D, r: Rect2i) -> void:
	var center: Vector3 = _view.call("rect_center", r)
	var hx: float = TILE * float(r.size.x) * 0.5 + 0.7
	var hz: float = TILE * float(r.size.y) * 0.5 + 0.7
	var pts: Array[Vector3] = []
	var nx: int = maxi(2, r.size.x * 2)
	var nz: int = maxi(2, r.size.y * 2)
	for i in range(nx + 1):
		var x: float = -hx + 2.0 * hx * float(i) / float(nx)
		pts.append(Vector3(x, 0, -hz))
		pts.append(Vector3(x, 0, hz))
	for j in range(1, nz):
		var z: float = -hz + 2.0 * hz * float(j) / float(nz)
		pts.append(Vector3(-hx, 0, z))
		pts.append(Vector3(hx, 0, z))
	for p in pts:
		var horse: Node3D = Node3D.new()
		horse.position = center + p
		horse.rotation.y = 0.0 if absf(p.z) >= hz - 0.01 else PI * 0.5
		for k in range(3):
			var bar: MeshInstance3D = _box(Vector3(0.24, 0.07, 0.06), Color(0.95, 0.95, 0.9) if k % 2 == 0 else Color(0.85, 0.12, 0.08))
			bar.position = Vector3(-0.24 + 0.24 * float(k), 0.32, 0)
			horse.add_child(bar)
		for s in [-0.3, 0.3]:
			var leg: MeshInstance3D = _box(Vector3(0.04, 0.32, 0.04), Color(0.3, 0.22, 0.14))
			leg.position = Vector3(s, 0.16, 0)
			horse.add_child(leg)
		parent.add_child(horse)


# A standing figure: police (blue coat, cap) or the inspector (brown coat, hat), facing the building.
func _figure(at: Vector3, look: Vector3, coat: Color, police: bool) -> Node3D:
	var root: Node3D = Node3D.new()
	root.position = at
	var body: MeshInstance3D = MeshInstance3D.new()
	var cap: CapsuleMesh = CapsuleMesh.new()
	cap.radius = 0.13
	cap.height = 0.62
	body.mesh = cap
	body.material_override = _mat(coat)
	body.position = Vector3(0, 0.31, 0)
	root.add_child(body)
	var head: MeshInstance3D = MeshInstance3D.new()
	var sph: SphereMesh = SphereMesh.new()
	sph.radius = 0.09
	sph.height = 0.18
	head.mesh = sph
	head.material_override = _mat(Color(0.86, 0.68, 0.55))
	head.position = Vector3(0, 0.71, 0)
	root.add_child(head)
	var hat: MeshInstance3D = _box(Vector3(0.2, 0.06, 0.2) if police else Vector3(0.24, 0.05, 0.24), Color(0.06, 0.08, 0.16) if police else Color(0.2, 0.15, 0.1))
	hat.position = Vector3(0, 0.8, 0)
	root.add_child(hat)
	var flat: Vector3 = Vector3(look.x, at.y, look.z)
	if flat.distance_to(at) > 0.01:
		root.look_at_from_position(at, flat, Vector3.UP)
	return root


# A red beacon over a room of yours the police would find.
func _risk_pin(at: Vector3) -> Node3D:
	var root: Node3D = Node3D.new()
	root.position = at
	var beam: MeshInstance3D = MeshInstance3D.new()
	var cyl: CylinderMesh = CylinderMesh.new()
	cyl.top_radius = 0.08
	cyl.bottom_radius = 0.22
	cyl.height = 3.0
	beam.mesh = cyl
	var m: StandardMaterial3D = StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(1.0, 0.2, 0.12, 0.45)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	beam.material_override = m
	beam.position = Vector3(0, 1.5, 0)
	beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(beam)
	var mark: Label3D = _label3d(56, Color(1.0, 0.35, 0.25))
	mark.text = "!"
	mark.position = Vector3(0, 3.4, 0)
	root.add_child(mark)
	return root


func _dust(at: Vector3) -> CPUParticles3D:
	var p: CPUParticles3D = CPUParticles3D.new()
	p.position = at + Vector3(0, 0.2, 0)
	p.amount = 40
	p.lifetime = 4.0
	p.one_shot = false
	p.explosiveness = 0.6
	p.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	p.emission_sphere_radius = 1.2
	p.direction = Vector3.UP
	p.spread = 35.0
	p.initial_velocity_min = 0.6
	p.initial_velocity_max = 1.6
	p.gravity = Vector3(0, 0.15, 0)
	p.scale_amount_min = 0.8
	p.scale_amount_max = 2.2
	var curve: Curve = Curve.new()
	curve.add_point(Vector2(0, 0.3))
	curve.add_point(Vector2(0.3, 1.0))
	curve.add_point(Vector2(1, 1.4))
	p.scale_amount_curve = curve
	var grad: Gradient = Gradient.new()
	grad.set_color(0, Color(0.55, 0.47, 0.38, 0.75))
	grad.set_color(1, Color(0.45, 0.42, 0.38, 0.0))
	p.color_ramp = grad
	var quad: QuadMesh = QuadMesh.new()
	quad.size = Vector2(0.9, 0.9)
	var m: StandardMaterial3D = StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.vertex_color_use_as_albedo = true
	var img: Image = Image.create(32, 32, false, Image.FORMAT_RGBA8) # soft round puff
	for y in range(32):
		for x in range(32):
			var d: float = Vector2(x - 15.5, y - 15.5).length() / 15.5
			img.set_pixel(x, y, Color(1, 1, 1, clampf(1.0 - d, 0.0, 1.0) * clampf(1.0 - d, 0.0, 1.0)))
	m.albedo_texture = ImageTexture.create_from_image(img)
	quad.material = m
	p.mesh = quad
	return p


func _label3d(size: int, color: Color) -> Label3D:
	var l: Label3D = Label3D.new()
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.fixed_size = false
	l.pixel_size = 0.012
	l.font_size = size
	l.outline_size = maxi(8, size / 5)
	l.outline_modulate = Color(0.05, 0.04, 0.04, 0.9)
	l.modulate = color
	return l


func _box(size: Vector3, color: Color, emissive: bool = false) -> MeshInstance3D:
	var mi: MeshInstance3D = MeshInstance3D.new()
	var bm: BoxMesh = BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	if emissive:
		var m: StandardMaterial3D = StandardMaterial3D.new()
		m.albedo_color = color.darkened(0.5)
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = 0.0
		mi.material_override = m
	else:
		mi.material_override = _mat(color)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


func _light_box(mi: MeshInstance3D, on: bool, active: bool) -> void:
	var m: StandardMaterial3D = mi.material_override
	m.emission_energy_multiplier = 6.0 if on else (0.0 if not active else 0.3)


func _mat(c: Color) -> StandardMaterial3D:
	var key: String = c.to_html()
	if not _mats.has(key):
		var m: StandardMaterial3D = StandardMaterial3D.new()
		m.albedo_color = c
		m.roughness = 0.85
		_mats[key] = m
	return _mats[key]
