extends RefCounted
@warning_ignore_start("integer_division")
# Generator of the «Регионы» world: a new continent for every match, with no region better than another.
# Only the server runs it; clients receive the finished map (CityMap.to_blob), so rounding differences
# between machines can never give two players different maps.
#
# How fairness is reached (all numbers in data/world_map.json):
#   1. terrain from noise: coast, rivers, lakes, mountain ridges; every walkable tile is reachable by road;
#   2. regions are a power diagram: the weights of its seeds are adjusted until every region holds the
#      same amount of buildable land (mountains and water do not count);
#   3. every region gets exactly one resource of each group (coal or iron, limestone or sand, fruit or
#      tobacco), and the ones it lacks are always found in a region next door;
#   4. every region gets a good town site, with clay and its own minerals at the same distances from it;
#   5. the result is measured (`report`) and thrown away if any limit is broken: the next attempt runs.

const SEA: int = 0
const LAND: int = 1
const RIVER: int = 2
const MOUNTAIN: int = 3

var width: int = 0
var height: int = 0
var terrain: PackedByteArray = PackedByteArray()
var district_of: PackedInt32Array = PackedInt32Array()
var forest: PackedByteArray = PackedByteArray()
var deposit: PackedByteArray = PackedByteArray()
var deposit_kinds: Array[String] = []
var names: Array[String] = []
var resources: Array = [] # region -> Array[String]
var deposits: Array = [] # region -> Array[String], clay first
var sizes: PackedInt32Array = PackedInt32Array() # region -> all its tiles
var centers: Array[Vector2i] = []
var town_sites: Array[Vector2i] = [] # region -> the recommended place for a town hall
var start_tiles: Array[Vector2i] = [] # player -> town site of a region far from the other players'
var report: Dictionary = {} # measurements of the accepted map, see _measure

var _cfg: Dictionary = {}
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _noise: FastNoiseLite = FastNoiseLite.new()
var _n: int = 0 # tiles
var _count: int = 0 # regions
var _neighbours: Array = [] # region -> Array[int] regions a road can lead to directly
var _fail: String = ""


func generate(world: Dictionary, kinds: Array, world_seed: int) -> bool:
	_cfg = world
	width = int((world["size"] as Array)[0])
	height = int((world["size"] as Array)[1])
	_n = width * height
	deposit_kinds.clear()
	for k in kinds:
		deposit_kinds.append(str(k))
	_noise.frequency = 1.0
	_noise.fractal_octaves = 3
	var rejected: Array[String] = []
	var attempts: int = int(world.get("max_attempts", 30))
	for attempt in range(attempts):
		_rng.seed = hash([world_seed, attempt])
		_noise.seed = int(_rng.randi() & 0x7fffffff)
		_fail = ""
		if _attempt():
			report["seed"] = world_seed
			report["attempts"] = attempt + 1
			report["rejected"] = rejected
			return true
		rejected.append(_fail)
	printerr("WorldGen: no balanced map for seed ", world_seed, " in ", attempts, " attempts: ", rejected)
	return false


func _attempt() -> bool:
	terrain = PackedByteArray()
	terrain.resize(_n)
	district_of = PackedInt32Array()
	district_of.resize(_n)
	district_of.fill(-1)
	forest = PackedByteArray()
	forest.resize(_n)
	deposit = PackedByteArray()
	deposit.resize(_n)
	_coast()
	_rivers()
	_lakes()
	_keep_continent()
	_mountains()
	_fill_pockets()
	var divided: bool = false
	for _layout in range(int(_cfg.get("layouts", 4))): # new borders are cheaper than a new continent
		_pick_regions()
		divided = _divide() and _find_town_sites() and _find_neighbours() and _deal_resources()
		if divided:
			break
	if not divided:
		return false
	if not _place_deposits():
		return false
	_forests()
	_sizes_and_centers()
	if not _measure():
		return false
	_pick_starts()
	return true


# ---------------------------------------------------------------- terrain

func _coast() -> void:
	var c: Dictionary = _cfg.get("coast", {})
	var margin: int = int(_cfg.get("margin", 4))
	var mid: Vector2 = Vector2(width, height) * 0.5
	var r: float = float(c.get("radius", 0.47)) * float(mini(width, height))
	var amp: float = float(c.get("noise", 0.07)) * float(mini(width, height))
	var freq: float = float(c.get("noise_freq", 3.0))
	var st: Array = c.get("stretch", [1.0, 1.0])
	var stretch: Vector2 = Vector2(float(st[0]), float(st[1]))
	for y in range(margin, height - margin):
		for x in range(margin, width - margin):
			var p: Vector2 = Vector2(x + 0.5, y + 0.5)
			var d: float = ((p - mid) / stretch).length()
			if d < r + _noise.get_noise_2d(p.x / float(width) * freq, p.y / float(height) * freq) * amp:
				terrain[y * width + x] = LAND


# A main river right across the continent at a random angle and a tributary that joins it.
func _rivers() -> void:
	var c: Dictionary = _cfg.get("rivers", {})
	if c.is_empty():
		return
	var size: Vector2 = Vector2(width, height)
	var mid: Vector2 = size * 0.5
	var angle: float = _rng.randf_range(0.0, TAU)
	var dir: Vector2 = Vector2.from_angle(angle)
	var side: Vector2 = dir.orthogonal()
	var shift: float = _rng.randf_range(-1.0, 1.0) * float(c.get("shift", 0.12)) * size.y
	var a: Vector2 = mid + side * shift - dir * size.length() * 0.5
	var b: Vector2 = mid + side * shift + dir * size.length() * 0.5
	var meander: float = float(c.get("meander", 9.0))
	_river(a, b, float(c.get("width", 2.2)), meander)
	var join: Vector2 = a.lerp(b, _rng.randf_range(0.4, 0.6))
	var away: Vector2 = side.rotated(_rng.randf_range(-0.5, 0.5)) * (-1.0 if shift > 0.0 else 1.0)
	_river(join + away * size.length() * 0.5, join, float(c.get("tributary_width", 1.6)), meander * 0.7)


func _river(a: Vector2, b: Vector2, w: float, meander: float) -> void:
	var perp: Vector2 = (b - a).normalized().orthogonal()
	var waves: float = _rng.randf_range(2.0, 4.0)
	var phase: float = _rng.randf_range(0.0, 50.0)
	var half: float = w * 0.5
	var steps: int = int(a.distance_to(b) * 3.0)
	var ri: int = ceili(half) + 1
	for i in range(steps + 1):
		var t: float = float(i) / float(steps)
		var p: Vector2 = a.lerp(b, t) + perp * (sin(t * PI * waves) * meander + _noise.get_noise_2d(t * 6.0, phase) * meander * 0.8)
		for dy in range(-ri, ri + 1):
			for dx in range(-ri, ri + 1):
				var x: int = floori(p.x) + dx
				var y: int = floori(p.y) + dy
				if x < 0 or y < 0 or x >= width or y >= height or terrain[y * width + x] != LAND:
					continue
				if Vector2(x + 0.5, y + 0.5).distance_to(p) <= half:
					terrain[y * width + x] = RIVER


func _lakes() -> void:
	var c: Dictionary = _cfg.get("lakes", {})
	if c.is_empty():
		return
	var freq: float = float(c.get("frequency", 0.045))
	var threshold: float = float(c.get("threshold", 0.62))
	for y in range(height):
		for x in range(width):
			if terrain[y * width + x] == LAND and _noise.get_noise_2d(x * freq + 311.0, y * freq - 97.0) > threshold:
				terrain[y * width + x] = RIVER


# Islands off the coast are dropped: there are no ships yet, nobody could use them.
func _keep_continent() -> void:
	var comp: Array = _components([LAND, RIVER])
	var main: PackedInt32Array = comp[0]
	var keep: PackedByteArray = PackedByteArray()
	keep.resize(_n)
	for i in main:
		keep[i] = 1
	for i2 in range(_n):
		if keep[i2] == 0:
			terrain[i2] = SEA


func _mountains() -> void:
	var c: Dictionary = _cfg.get("mountains", {})
	var freq: float = float(c.get("frequency", 0.018))
	var ridge: float = float(c.get("ridge", 0.85))
	var mask_freq: float = float(c.get("mask_frequency", 0.007))
	var mask: float = float(c.get("mask", 0.15))
	var gap: int = int(c.get("coast_gap", 4))
	for y in range(height):
		for x in range(width):
			var i: int = y * width + x
			if terrain[i] != LAND or _noise.get_noise_2d(x * mask_freq - 50.0, y * mask_freq + 777.0) <= mask:
				continue
			if 1.0 - absf(_noise.get_noise_2d(x * freq + 900.0, y * freq - 300.0)) > ridge and _clear_of_water(x, y, gap):
				terrain[i] = MOUNTAIN


func _clear_of_water(x: int, y: int, gap: int) -> bool:
	for dy in range(-gap, gap + 1, 2):
		for dx in range(-gap, gap + 1, 2):
			var nx: int = x + dx
			var ny: int = y + dy
			if nx < 0 or ny < 0 or nx >= width or ny >= height:
				return false
			var t: int = terrain[ny * width + nx]
			if t == SEA or t == RIVER:
				return false
	return true


# Valleys closed in by mountains turn to rock: whatever stays walkable can be joined by roads and bridges.
func _fill_pockets() -> void:
	var comps: Array = _components([LAND, RIVER])
	for k in range(1, comps.size()):
		for i in comps[k]:
			terrain[i] = MOUNTAIN


# Connected areas made of the given terrain kinds, the largest first.
func _components(kinds: Array) -> Array:
	var ok: PackedByteArray = PackedByteArray()
	ok.resize(_n)
	for i in range(_n):
		if kinds.has(terrain[i]):
			ok[i] = 1
	return _flood(ok)


func _flood(ok: PackedByteArray) -> Array:
	var out: Array = []
	var best: int = -1
	for start in range(_n):
		if ok[start] != 1:
			continue
		var list: PackedInt32Array = PackedInt32Array([start])
		ok[start] = 2
		var head: int = 0
		while head < list.size():
			var i: int = list[head]
			head += 1
			var x: int = i % width
			if x > 0 and ok[i - 1] == 1:
				ok[i - 1] = 2
				list.append(i - 1)
			if x < width - 1 and ok[i + 1] == 1:
				ok[i + 1] = 2
				list.append(i + 1)
			if i >= width and ok[i - width] == 1:
				ok[i - width] = 2
				list.append(i - width)
			if i < _n - width and ok[i + width] == 1:
				ok[i + width] = 2
				list.append(i + width)
		out.append(list)
		if best < 0 or list.size() > (out[best] as PackedInt32Array).size():
			best = out.size() - 1
	if best > 0:
		var tmp: PackedInt32Array = out[0]
		out[0] = out[best]
		out[best] = tmp
	return out


# ---------------------------------------------------------------- equal regions

func _pick_regions() -> void:
	var range_arr: Array = _cfg.get("region_count", [11, 11])
	_count = _rng.randi_range(int(range_arr[0]), int(range_arr[1]))
	var pool: Array = (_cfg.get("region_names", []) as Array).duplicate()
	names.clear()
	for _i in range(_count):
		var k: int = _rng.randi() % pool.size()
		names.append(str(pool[k]))
		pool.remove_at(k)


func _warped(x: float, y: float, warp: float) -> Vector2:
	return Vector2(x + _noise.get_noise_2d(x * 0.02, y * 0.02 + 50.0) * warp, y + _noise.get_noise_2d(x * 0.02 + 70.0, y * 0.02) * warp)


# Power diagram on a coarse grid: seeds move to the middle of their region (Lloyd), weights grow for
# regions short of buildable land and shrink for the others. Then every tile joins its region.
func _divide() -> bool:
	var step: int = int(_cfg.get("divide_step", 6))
	var warp: float = float(_cfg.get("region_warp", 14.0))
	var pts: PackedVector2Array = PackedVector2Array()
	var load_of: PackedFloat32Array = PackedFloat32Array()
	var total: float = 0.0
	for cy in range(0, height, step):
		for cx in range(0, width, step):
			var land: int = 0
			for y in range(cy, mini(cy + step, height)):
				for x in range(cx, mini(cx + step, width)):
					if terrain[y * width + x] == LAND:
						land += 1
			if land > 0:
				pts.append(_warped(cx + step * 0.5, cy + step * 0.5, warp))
				load_of.append(float(land))
				total += float(land)
	var target: float = total / float(_count)
	# Seeds far from each other (best of many candidates each time).
	var seeds: PackedVector2Array = PackedVector2Array()
	for _k in range(_count):
		var best: Vector2 = pts[_rng.randi() % pts.size()]
		var best_d: float = -1.0
		for _c in range(12 if not seeds.is_empty() else 1):
			var p: Vector2 = pts[_rng.randi() % pts.size()]
			var d: float = INF
			for s in seeds:
				d = minf(d, p.distance_squared_to(s))
			if d > best_d:
				best_d = d
				best = p
		seeds.append(best)
	var weights: PackedFloat32Array = PackedFloat32Array()
	weights.resize(_count)
	var rounds: int = int(_cfg.get("divide_rounds", 60))
	for it in range(rounds):
		var mass: PackedFloat32Array = PackedFloat32Array()
		mass.resize(_count)
		var sum: PackedVector2Array = PackedVector2Array()
		sum.resize(_count)
		for i in range(pts.size()):
			var p2: Vector2 = pts[i]
			var bk: int = 0
			var bd: float = INF
			for k in range(_count):
				var d2: float = p2.distance_squared_to(seeds[k]) - weights[k]
				if d2 < bd:
					bd = d2
					bk = k
			mass[bk] += load_of[i]
			sum[bk] += p2 * load_of[i]
		var worst: float = 0.0
		for k2 in range(_count):
			worst = maxf(worst, absf(mass[k2] - target) / target)
			if it < rounds / 3 and mass[k2] > 0.0:
				seeds[k2] = seeds[k2].lerp(sum[k2] / mass[k2], 0.6)
			weights[k2] += (target - mass[k2]) / PI * (0.5 if it < rounds / 3 else 0.35)
		if it > rounds / 3 and worst < 0.02:
			break
	for y2 in range(height):
		for x2 in range(width):
			var i2: int = y2 * width + x2
			if terrain[i2] == SEA:
				continue
			var p3: Vector2 = _warped(x2 + 0.5, y2 + 0.5, warp)
			var bk2: int = 0
			var bd2: float = INF
			for k3 in range(_count):
				var d3: float = p3.distance_squared_to(seeds[k3]) - weights[k3]
				if d3 < bd2:
					bd2 = d3
					bk2 = k3
			district_of[i2] = bk2
	_join_fragments()
	var spread: float = _land_spread()
	if spread > float((_cfg.get("limits", {}) as Dictionary).get("land_spread", 0.12)):
		_fail = "land spread %.2f" % spread
		return false
	return true


# A bit of a region cut off by a ridge or a bay goes to the region it can actually be reached from.
func _join_fragments() -> void:
	var loose: PackedByteArray = PackedByteArray() # 1 = not in its region's main part
	loose.resize(_n)
	var todo: PackedByteArray = PackedByteArray()
	todo.resize(_n)
	for i in range(_n):
		if terrain[i] == LAND or terrain[i] == RIVER:
			todo[i] = 1
			loose[i] = 1
	var main_part: Array = []
	main_part.resize(_count)
	for start in range(_n):
		if todo[start] == 0:
			continue
		var r: int = district_of[start]
		var list: PackedInt32Array = PackedInt32Array([start])
		todo[start] = 0
		var at: int = 0
		while at < list.size():
			var c0: int = list[at]
			at += 1
			for n0 in [c0 - 1, c0 + 1, c0 - width, c0 + width]: # the margin of sea keeps these in bounds
				if todo[n0] == 1 and district_of[n0] == r:
					todo[n0] = 0
					list.append(n0)
		if main_part[r] == null or list.size() > (main_part[r] as PackedInt32Array).size():
			main_part[r] = list
	for part in main_part:
		if part != null:
			for i2 in part:
				loose[i2] = 0
	var queue: PackedInt32Array = PackedInt32Array()
	for i3 in range(_n):
		if loose[i3] == 0 and (terrain[i3] == LAND or terrain[i3] == RIVER):
			for n in _around(i3):
				if loose[n] == 1:
					queue.append(i3)
					break
	var head: int = 0
	while head < queue.size():
		var c: int = queue[head]
		head += 1
		for n2 in _around(c):
			if loose[n2] == 1:
				loose[n2] = 0
				district_of[n2] = district_of[c]
				queue.append(n2)


func _around(i: int) -> PackedInt32Array:
	var out: PackedInt32Array = PackedInt32Array()
	var x: int = i % width
	if x > 0:
		out.append(i - 1)
	if x < width - 1:
		out.append(i + 1)
	if i >= width:
		out.append(i - width)
	if i < _n - width:
		out.append(i + width)
	return out


func _land_of_regions() -> PackedInt32Array:
	var out: PackedInt32Array = PackedInt32Array()
	out.resize(_count)
	for i in range(_n):
		if terrain[i] == LAND and district_of[i] >= 0:
			out[district_of[i]] += 1
	return out


# (largest - smallest) / average amount of buildable land.
func _land_spread() -> float:
	var land: PackedInt32Array = _land_of_regions()
	var lo: int = 1 << 30
	var hi: int = 0
	var sum: int = 0
	for v in land:
		lo = mini(lo, v)
		hi = maxi(hi, v)
		sum += v
	return float(hi - lo) / maxf(1.0, float(sum) / float(_count))


# ---------------------------------------------------------------- town sites

# The best place for a town in every region: open ground for the houses and around it, away from the
# borders, as near the middle of the region as possible.
func _find_town_sites() -> bool:
	var c: Dictionary = _cfg.get("town_site", {})
	var inner: int = int(c.get("inner", 8))
	var outer: int = int(c.get("outer", 16))
	var need_in: float = float(c.get("inner_open", 0.97))
	var need_out: float = float(c.get("outer_open", 0.85))
	# Summed-area table of buildable land: any square is counted in four look-ups.
	var sw: int = width + 1
	var sat: PackedInt32Array = PackedInt32Array()
	sat.resize(sw * (height + 1))
	for y in range(height):
		var row: int = 0
		for x in range(width):
			if terrain[y * width + x] == LAND:
				row += 1
			sat[(y + 1) * sw + x + 1] = sat[y * sw + x + 1] + row
	var sum: PackedVector2Array = PackedVector2Array()
	sum.resize(_count)
	var num: PackedInt32Array = _land_of_regions()
	for i in range(_n):
		if terrain[i] == LAND and district_of[i] >= 0:
			sum[district_of[i]] += Vector2(i % width, i / width)
	var best: PackedFloat32Array = PackedFloat32Array()
	best.resize(_count)
	best.fill(-INF)
	town_sites.clear()
	for _k in range(_count):
		town_sites.append(Vector2i(-1, -1))
	for y2 in range(outer + 1, height - outer - 1, 2):
		for x2 in range(outer + 1, width - outer - 1, 2):
			var r: int = district_of[y2 * width + x2]
			if r < 0 or terrain[y2 * width + x2] != LAND:
				continue
			var open_in: float = _share(sat, sw, x2, y2, inner)
			if open_in < need_in:
				continue
			var open_out: float = _share(sat, sw, x2, y2, outer)
			if open_out < need_out:
				continue
			if _square_land(x2 - 1, y2 - 1, 4) < 16: # the hall itself and a street around it
				continue
			var inside: bool = true
			for d in [Vector2i(outer, 0), Vector2i(-outer, 0), Vector2i(0, outer), Vector2i(0, -outer), Vector2i(11, 11), Vector2i(-11, 11), Vector2i(11, -11), Vector2i(-11, -11)]:
				if district_of[(y2 + d.y) * width + x2 + d.x] != r:
					inside = false
					break
			if not inside:
				continue
			var off: float = Vector2(x2, y2).distance_to(sum[r] / float(maxi(1, num[r])))
			var score: float = open_in + open_out - off * 0.02
			if score > best[r]:
				best[r] = score
				town_sites[r] = Vector2i(x2, y2)
	for r2 in range(_count):
		if town_sites[r2].x < 0:
			_fail = "no town site"
			return false
	return true


func _square_land(x0: int, y0: int, side: int) -> int:
	var n: int = 0
	for y in range(y0, y0 + side):
		for x in range(x0, x0 + side):
			if terrain[y * width + x] == LAND:
				n += 1
	return n


static func _share(sat: PackedInt32Array, sw: int, x: int, y: int, r: int) -> float:
	var n: int = sat[(y + r + 1) * sw + x + r + 1] - sat[(y - r) * sw + x + r + 1] - sat[(y + r + 1) * sw + x - r] + sat[(y - r) * sw + x - r]
	return float(n) / float((2 * r + 1) * (2 * r + 1))


# ---------------------------------------------------------------- neighbours and resources

# Regions are neighbours if a road can cross their border along at least border_min tiles.
func _find_neighbours() -> bool:
	var touch: Dictionary = {} # a * 100 + b -> tiles
	for i in range(_n - width):
		var a: int = district_of[i]
		if a < 0 or terrain[i] == MOUNTAIN:
			continue
		for n in [i + 1, i + width]:
			var b: int = district_of[n]
			if b >= 0 and b != a and terrain[n] != MOUNTAIN:
				var key: int = mini(a, b) * 100 + maxi(a, b)
				touch[key] = int(touch.get(key, 0)) + 1
	_neighbours.clear()
	for _k in range(_count):
		_neighbours.append([] as Array[int])
	var need: int = int((_cfg.get("limits", {}) as Dictionary).get("border_min", 12))
	for key2 in touch.keys():
		if int(touch[key2]) >= need:
			var a2: int = int(key2) / 100
			var b2: int = int(key2) % 100
			(_neighbours[a2] as Array[int]).append(b2)
			(_neighbours[b2] as Array[int]).append(a2)
	var least: int = int((_cfg.get("limits", {}) as Dictionary).get("neighbours_min", 2))
	for r in range(_count):
		if (_neighbours[r] as Array).size() < least:
			_fail = "region with %d neighbours" % (_neighbours[r] as Array).size()
			return false
	return true


# One resource of every group for each region, half of the regions each way; swaps until whatever a
# region lacks is next door. Regions therefore differ in kind, never in number or in reach.
func _deal_resources() -> bool:
	deposits.clear()
	resources.clear()
	for _k in range(_count):
		deposits.append(["clay"] as Array[String])
		resources.append([] as Array[String])
	for g_var in _cfg.get("resource_groups", []):
		var group: Array = g_var
		var side: PackedByteArray = PackedByteArray()
		side.resize(_count)
		var order: Array[int] = []
		for k in range(_count):
			order.append(k)
		_shuffle(order)
		var flip: int = _rng.randi() % 2 # an odd region out goes to a random side
		for k2 in range(_count):
			side[order[k2]] = (k2 + flip) % 2
		var bad: int = _lacking(side)
		var tries: int = 0
		while bad > 0 and tries < 2000:
			tries += 1
			var a: int = _rng.randi() % _count
			var b: int = _rng.randi() % _count
			if side[a] == side[b]:
				continue
			var was: int = side[a]
			side[a] = side[b]
			side[b] = was
			var now: int = _lacking(side)
			if now <= bad:
				bad = now
			else:
				side[b] = side[a]
				side[a] = was
		if bad > 0:
			_fail = "resources out of reach"
			return false
		for r in range(_count):
			var kind: String = str(group[side[r]])
			if deposit_kinds.has(kind):
				(deposits[r] as Array[String]).append(kind)
			else:
				(resources[r] as Array[String]).append(kind)
	return true


func _lacking(side: PackedByteArray) -> int:
	var bad: int = 0
	for r in range(_count):
		var found: bool = false
		for n in _neighbours[r]:
			if side[n] != side[r]:
				found = true
				break
		if not found:
			bad += 1
	return bad


func _shuffle(a: Array) -> void:
	for i in range(a.size() - 1, 0, -1):
		var j: int = _rng.randi() % (i + 1)
		var t: Variant = a[i]
		a[i] = a[j]
		a[j] = t


# ---------------------------------------------------------------- deposits

# The same set for every region: for each mineral one deposit at a set distance from the town site and
# the same number of others anywhere in the region, all of one size. Ore needs a mountain: where none
# stands at the right distance, a small massif is raised.
func _place_deposits() -> bool:
	var ore: Array = (_cfg.get("mountains", {}) as Dictionary).get("ore_kinds", [])
	var blobs: Dictionary = _cfg.get("deposit_blobs", {})
	for r in range(_count):
		for kind in deposits[r]:
			if ore.has(kind) and _spots(r, kind, blobs.get("near_ore", [14, 26]), true).size() < 12:
				if not _raise_massif(r):
					_fail = "no room for a massif"
					return false
	_fill_pockets()
	for r2 in range(_count):
		for kind2 in deposits[r2]:
			var is_ore: bool = ore.has(kind2)
			var size: int = int(blobs.get("clay_size" if kind2 == "clay" else "rare_size", 7))
			var ring: Array = blobs.get("near_clay" if kind2 == "clay" else "near_ore", [10, 14])
			var near: PackedInt32Array = _spots(r2, kind2, ring, is_ore)
			if not _put(near, r2, kind2, size, is_ore):
				_fail = "no near %s" % kind2
				return false
			var far: PackedInt32Array = _spots(r2, kind2, [int(ring[1]) + 4, 1 << 20], is_ore)
			for _b in range(int(blobs.get("clay_far" if kind2 == "clay" else "rare_far", 2))):
				if not _put(far if not far.is_empty() else near, r2, kind2, size, is_ore):
					_fail = "no far %s" % kind2
					return false
	return true


# Tiles of region r, between the two distances from its town site, where a deposit may start.
func _spots(r: int, _kind: String, ring: Array, at_foot: bool) -> PackedInt32Array:
	var out: PackedInt32Array = PackedInt32Array()
	var site: Vector2i = town_sites[r]
	var lo: float = float(ring[0])
	var hi: float = float(ring[1])
	var reach: int = mini(int(hi), maxi(width, height))
	for y in range(maxi(1, site.y - reach), mini(height - 1, site.y + reach + 1)):
		for x in range(maxi(1, site.x - reach), mini(width - 1, site.x + reach + 1)):
			var i: int = y * width + x
			if terrain[i] != LAND or district_of[i] != r or deposit[i] != 0:
				continue
			var d: float = Vector2(x - site.x, y - site.y).length()
			if d < lo or d > hi:
				continue
			if at_foot and not _mine_fits(x, y):
				continue
			out.append(i)
	return out


# A 2x2 mine over this tile can stand on dry land with its side against the rock.
func _mine_fits(x: int, y: int) -> bool:
	var i: int = y * width + x
	if terrain[i - 1] != MOUNTAIN and terrain[i + 1] != MOUNTAIN and terrain[i - width] != MOUNTAIN and terrain[i + width] != MOUNTAIN:
		return false
	for oy in [-1, 0]:
		for ox in [-1, 0]:
			var c: int = i + oy * width + ox
			if terrain[c] == LAND and terrain[c + 1] == LAND and terrain[c + width] == LAND and terrain[c + width + 1] == LAND:
				return true
	return false


# Grows a deposit of exactly `size` tiles from a random spot of the list.
func _put(spots: PackedInt32Array, r: int, kind: String, size: int, at_foot: bool) -> bool:
	if spots.is_empty():
		return false
	for _try in range(25):
		var start: int = spots[_rng.randi() % spots.size()]
		if deposit[start] != 0:
			continue
		var blob: PackedInt32Array = PackedInt32Array([start])
		var guard: int = 0
		while blob.size() < size and guard < size * 20:
			guard += 1
			var around: PackedInt32Array = _around(blob[_rng.randi() % blob.size()])
			var nb: int = around[_rng.randi() % around.size()]
			if terrain[nb] == LAND and district_of[nb] == r and deposit[nb] == 0 and not blob.has(nb) and (not at_foot or _near_rock(nb)):
				blob.append(nb)
		if blob.size() < size:
			continue
		for t in blob:
			deposit[t] = deposit_kinds.find(kind) + 1
		return true
	return false


func _near_rock(i: int) -> bool:
	for n in _around(i):
		if terrain[n] == MOUNTAIN:
			return true
		for n2 in _around(n):
			if terrain[n2] == MOUNTAIN:
				return true
	return false


# A compact mountain of massif_tiles at the ore distance from the town site of region r.
func _raise_massif(r: int) -> bool:
	var c: Dictionary = _cfg.get("mountains", {})
	var size: int = int(c.get("massif_tiles", 45))
	var ring: Array = (_cfg.get("deposit_blobs", {}) as Dictionary).get("near_ore", [14, 26])
	var radius: float = sqrt(float(size) / PI)
	var dist: float = (float(ring[0]) + float(ring[1])) * 0.5 + radius * 0.5
	var site: Vector2i = town_sites[r]
	for _try in range(60):
		var at: Vector2 = Vector2(site) + Vector2.from_angle(_rng.randf_range(0.0, TAU)) * (dist + _rng.randf_range(-2.0, 2.0))
		var tiles: PackedInt32Array = PackedInt32Array()
		var fine: bool = true
		var ri: int = ceili(radius * 1.35) + 2
		for dy in range(-ri, ri + 1):
			for dx in range(-ri, ri + 1):
				var x: int = roundi(at.x) + dx
				var y: int = roundi(at.y) + dy
				var d: float = Vector2(dx, dy).length()
				if d > radius * 1.35 + 2.0:
					continue
				if x < 2 or y < 2 or x >= width - 2 or y >= height - 2 or district_of[y * width + x] != r or terrain[y * width + x] != LAND:
					fine = false # keep a clear margin around it: no pockets, room for the mines
					break
				if d < radius * (1.0 + _noise.get_noise_2d(x * 0.21, y * 0.21) * 0.7):
					tiles.append(y * width + x)
			if not fine:
				break
		if not fine or tiles.size() < size / 2:
			continue
		for t in tiles:
			terrain[t] = MOUNTAIN
		return true
	return false


func _forests() -> void:
	var c: Dictionary = _cfg.get("forest", {})
	var freq: float = float(c.get("frequency", 0.03))
	var threshold: float = float(c.get("threshold", 0.12))
	var detail: float = float(c.get("detail", 0.35))
	for y in range(height):
		for x in range(width):
			var i: int = y * width + x
			if terrain[i] == LAND and deposit[i] == 0 and _noise.get_noise_2d(x * freq - 400.0, y * freq + 230.0) + _noise.get_noise_2d(x * 0.3, y * 0.3) * detail > threshold:
				forest[i] = 1


func _sizes_and_centers() -> void:
	sizes = PackedInt32Array()
	sizes.resize(_count)
	var sum: PackedVector2Array = PackedVector2Array()
	sum.resize(_count)
	for i in range(_n):
		var r: int = district_of[i]
		if r >= 0:
			sizes[r] += 1
			sum[r] += Vector2(i % width, i / width)
	var best: PackedFloat32Array = PackedFloat32Array()
	best.resize(_count)
	best.fill(INF)
	centers.clear()
	for k in range(_count):
		sum[k] /= float(maxi(1, sizes[k]))
		centers.append(town_sites[k])
	for i2 in range(_n):
		var r2: int = district_of[i2]
		if r2 >= 0 and terrain[i2] == LAND:
			var d: float = Vector2(i2 % width, i2 / width).distance_squared_to(sum[r2])
			if d < best[r2]:
				best[r2] = d
				centers[r2] = Vector2i(i2 % width, i2 / width)


# ---------------------------------------------------------------- measuring

# What every region really got, read back from the finished map. False if a limit is broken.
func _measure() -> bool:
	var limits: Dictionary = _cfg.get("limits", {})
	var blobs: Dictionary = _cfg.get("deposit_blobs", {})
	var land: PackedInt32Array = _land_of_regions()
	var rows: Array = []
	for r in range(_count):
		rows.append({"name": names[r], "land": land[r], "tiles": {}, "near": {}, "neighbours": (_neighbours[r] as Array).size(), "resources": (resources[r] as Array).duplicate()})
	for i in range(_n):
		if deposit[i] == 0:
			continue
		var r2: int = district_of[i]
		var kind: String = deposit_kinds[deposit[i] - 1]
		var row: Dictionary = rows[r2]
		row["tiles"][kind] = int((row["tiles"] as Dictionary).get(kind, 0)) + 1
		var d: float = Vector2(i % width, i / width).distance_to(Vector2(town_sites[r2]))
		row["near"][kind] = minf(d, float((row["near"] as Dictionary).get(kind, INF)))
	var spread: float = _land_spread()
	report = {"regions": rows, "land_spread": spread}
	if spread > float(limits.get("land_spread", 0.12)):
		_fail = "final land spread %.2f" % spread
		return false
	for r3 in range(_count):
		for kind2 in deposits[r3]:
			var ring: Array = blobs.get("near_clay" if kind2 == "clay" else "near_ore", [10, 14])
			if float((rows[r3]["near"] as Dictionary).get(kind2, INF)) > float(ring[1]):
				_fail = "%s too far" % kind2
				return false
	return true


# The four regions farthest from each other become the suggested starts, in random order.
func _pick_starts() -> void:
	var want: int = int(_cfg.get("players", 4))
	var best: Array[int] = []
	var best_d: float = -1.0
	var pick: Array[int] = []
	for k in range(want):
		pick.append(k)
	while true:
		var least: float = INF
		for a in range(want):
			for b in range(a + 1, want):
				least = minf(least, Vector2(town_sites[pick[a]]).distance_to(Vector2(town_sites[pick[b]])))
		if least > best_d:
			best_d = least
			best = pick.duplicate()
		var i: int = want - 1
		while i >= 0 and pick[i] == _count - want + i:
			i -= 1
		if i < 0:
			break
		pick[i] += 1
		for j in range(i + 1, want):
			pick[j] = pick[j - 1] + 1
	_shuffle(best)
	start_tiles.clear()
	for r in best:
		start_tiles.append(town_sites[r])
	report["start_distance"] = best_d
