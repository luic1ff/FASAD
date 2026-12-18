extends RefCounted
@warning_ignore_start("integer_division")
# Static city geometry, generated deterministically from data/city_map.json:
# an island with a ragged coast, a river crossed by a few bridges, organic districts,
# avenues across the city and streets subdivided per district (dense centre, big farm fields).
# Server and every client build the same map from the same seed.

const SEA: int = 0
const LAND: int = 1
const RIVER: int = 2
const MOUNTAIN: int = 3 # «Регионы»: rock nobody builds or lays roads on; ore lies at its foot
# Building rotation r: the front faces DIRS[r] (tile delta from the building to its road).
const DIRS: Array[Vector2i] = [Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0)]

var width: int = 0
var height: int = 0
var terrain: PackedByteArray = PackedByteArray()
var roads: PackedByteArray = PackedByteArray()
var district_of: PackedInt32Array = PackedInt32Array() # -1 on water
var district_types: Array[String] = [] # district index -> type id
var district_names: Array[String] = []
var district_centers: Array[Vector2i] = []
var district_sizes: PackedInt32Array = PackedInt32Array()
var start_tiles: Array[Vector2i] = []
var bridges: Array[Vector2i] = []
var avenues_x: Array[int] = []
var avenues_y: Array[int] = []
# «Регионы» mode (setup_regions): players lay every road themselves; districts are the regions.
var is_world: bool = false
var road_owner: PackedInt32Array = PackedInt32Array() # tile -> player who built the road, -1 none
var road_version: int = 0
var forest: PackedByteArray = PackedByteArray() # 1 = woods (decor; buildings clear it)
var deposit: PackedByteArray = PackedByteArray() # 0 none, else 1 + index into deposit_kinds
var deposit_kinds: Array[String] = []
var region_resources: Array = [] # region -> Array[String] crops that grow only there
var region_deposits: Array = [] # region -> Array[String] mineral kinds placed there
var region_sizes: PackedFloat32Array = PackedFloat32Array()

var _astar: AStarGrid2D = null
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _noise: FastNoiseLite = FastNoiseLite.new()
var _block_of_type: Dictionary = {}


func setup(city: Dictionary) -> bool:
	var size: Array = city.get("size", [])
	if size.size() != 2:
		printerr("CityMap: 'size' must be [w, h]")
		return false
	width = int(size[0])
	height = int(size[1])
	_rng.seed = int(city.get("seed", 1))
	_noise.seed = int(city.get("seed", 1))
	_noise.frequency = 1.0
	_noise.fractal_octaves = 3
	for type_id in (city.get("district_types", {}) as Dictionary).keys():
		_block_of_type[str(type_id)] = int((city["district_types"][type_id] as Dictionary).get("block", 4))
	terrain = PackedByteArray()
	terrain.resize(width * height)
	roads = PackedByteArray()
	roads.resize(width * height)
	district_of = PackedInt32Array()
	district_of.resize(width * height)
	district_of.fill(-1)

	_gen_coast(city)
	_gen_river(city.get("river", {}))
	_drop_small_land(int(city.get("min_land_tiles", 30)))
	if not _gen_districts(city):
		return false
	_gen_streets(city)
	_keep_main_road_network()
	_compute_district_centers()

	start_tiles.clear()
	for s_var in city.get("start_positions", []):
		var near: Array = (s_var as Dictionary).get("near", [])
		if near.size() != 2:
			printerr("CityMap: bad start position ", s_var)
			return false
		start_tiles.append(nearest_lot(_frac_tile(near)))
	if start_tiles.is_empty():
		printerr("CityMap: no start positions")
		return false

	_astar = AStarGrid2D.new()
	_astar.region = Rect2i(0, 0, width, height)
	_astar.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	_astar.default_compute_heuristic = AStarGrid2D.HEURISTIC_MANHATTAN
	_astar.default_estimate_heuristic = AStarGrid2D.HEURISTIC_MANHATTAN
	_astar.update()
	for y in range(height):
		for x in range(width):
			if not is_road(Vector2i(x, y)):
				_astar.set_point_solid(Vector2i(x, y), true)
	return true


# ---------------------------------------------------------------- the regions world

# The «Регионы» world: continent, rivers, lakes, forests, regions grown around weighted seeds,
# mineral deposits per region and no roads at all. Deterministic from world["seed"].
func setup_regions(world: Dictionary, deposit_names: Array) -> bool:
	is_world = true
	var size: Array = world.get("size", [])
	if size.size() != 2:
		printerr("CityMap: world 'size' must be [w, h]")
		return false
	width = int(size[0])
	height = int(size[1])
	_rng.seed = int(world.get("seed", 1))
	_noise.seed = int(world.get("seed", 1))
	_noise.frequency = 1.0
	_noise.fractal_octaves = 3
	var n: int = width * height
	terrain = PackedByteArray()
	terrain.resize(n)
	roads = PackedByteArray()
	roads.resize(n)
	road_owner = PackedInt32Array()
	road_owner.resize(n)
	road_owner.fill(-1)
	district_of = PackedInt32Array()
	district_of.resize(n)
	district_of.fill(-1)
	forest = PackedByteArray()
	forest.resize(n)
	deposit = PackedByteArray()
	deposit.resize(n)
	deposit_kinds.clear()
	for k in deposit_names:
		deposit_kinds.append(str(k))
	bridges.clear()

	_gen_coast(world)
	for r_var in world.get("rivers", []):
		_gen_river(r_var)
	_gen_lakes(world.get("lakes", {}))
	_drop_small_land(int(world.get("min_land_tiles", 200)))
	_gen_regions(world)
	_gen_mountains(world)
	_gen_forest(world.get("forest", {}))
	_gen_deposits(world)
	_compute_region_centers()

	start_tiles.clear()
	for s_var in world.get("start_positions", []):
		var near: Array = (s_var as Dictionary).get("near", [])
		if near.size() != 2:
			printerr("CityMap: bad start position ", s_var)
			return false
		start_tiles.append(_nearest_land(_frac_tile(near)))
	if start_tiles.is_empty():
		printerr("CityMap: no start positions")
		return false

	_astar = AStarGrid2D.new()
	_astar.region = Rect2i(0, 0, width, height)
	_astar.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	_astar.default_compute_heuristic = AStarGrid2D.HEURISTIC_MANHATTAN
	_astar.default_estimate_heuristic = AStarGrid2D.HEURISTIC_MANHATTAN
	_astar.update()
	_astar.fill_solid_region(_astar.region, true)
	return true


func _gen_lakes(cfg: Dictionary) -> void:
	if cfg.is_empty():
		return
	var freq: float = float(cfg.get("frequency", 0.05))
	var threshold: float = float(cfg.get("threshold", 0.6))
	for y in range(height):
		for x in range(width):
			var i: int = y * width + x
			if terrain[i] == LAND and _noise.get_noise_2d(float(x) * freq + 311.0, float(y) * freq - 97.0) > threshold:
				terrain[i] = RIVER


# Weighted regions: each tile joins the seed with the smallest warped distance / size, so a region
# of size 160 grows about twice as wide as one of 80. Borders wobble with noise.
func _gen_regions(world: Dictionary) -> void:
	district_types.clear()
	district_names.clear()
	region_resources.clear()
	region_deposits.clear()
	region_sizes = PackedFloat32Array()
	var seeds: Array[Vector2] = []
	for r_var in world.get("regions", []):
		var r: Dictionary = r_var
		district_types.append(str(r["type"]))
		district_names.append(str(r.get("name", "")))
		var at: Array = r["at"]
		seeds.append(Vector2(float(at[0]) * float(width), float(at[1]) * float(height)))
		region_sizes.append(float(r["size"]))
		var res: Array[String] = []
		for c in r.get("resources", []):
			res.append(str(c))
		region_resources.append(res)
		var deps: Array[String] = []
		for d in r.get("deposits", []):
			deps.append(str(d))
		region_deposits.append(deps)
	var warp: float = float(world.get("region_warp", 10.0))
	for y in range(height):
		for x in range(width):
			var i: int = y * width + x
			if terrain[i] == SEA:
				continue
			var p: Vector2 = Vector2(x, y) + Vector2(
				_noise.get_noise_2d(float(x) * 0.02, float(y) * 0.02 + 50.0) * warp,
				_noise.get_noise_2d(float(x) * 0.02 + 70.0, float(y) * 0.02) * warp)
			var best: int = 0
			var best_d: float = INF
			for k in range(seeds.size()):
				var d: float = p.distance_to(seeds[k]) / region_sizes[k]
				if d < best_d:
					best_d = d
					best = k
			district_of[i] = best
	district_sizes = PackedInt32Array()
	district_sizes.resize(district_types.size())
	for i2 in range(width * height):
		if district_of[i2] >= 0:
			district_sizes[district_of[i2]] += 1


# Ridges of rock from ridged noise; every region that has ore (iron, coal, limestone) gets at least
# one massif, because that ore is only found at the foot of a mountain.
func _gen_mountains(world: Dictionary) -> void:
	var cfg: Dictionary = world.get("mountains", {})
	if cfg.is_empty():
		return
	var freq: float = float(cfg.get("frequency", 0.02))
	var ridge: float = float(cfg.get("ridge", 0.9))
	var mask_freq: float = float(cfg.get("mask_frequency", 0.008))
	var mask_min: float = float(cfg.get("mask", 0.1))
	var coast_gap: int = int(cfg.get("coast_gap", 4))
	for y in range(height):
		for x in range(width):
			var i: int = y * width + x
			if terrain[i] != LAND:
				continue
			var v: float = 1.0 - absf(_noise.get_noise_2d(float(x) * freq + 900.0, float(y) * freq - 300.0))
			var m: float = _noise.get_noise_2d(float(x) * mask_freq - 50.0, float(y) * mask_freq + 777.0)
			if v > ridge and m > mask_min and _far_from_water(Vector2i(x, y), coast_gap):
				terrain[i] = MOUNTAIN
	var ore: Array = cfg.get("ore_kinds", ["iron", "coal", "stone"])
	var massif: int = int(cfg.get("massif_tiles", 70))
	var counts: PackedInt32Array = PackedInt32Array()
	counts.resize(district_types.size())
	for i2 in range(width * height):
		if terrain[i2] == MOUNTAIN and district_of[i2] >= 0:
			counts[district_of[i2]] += 1
	for r in range(district_types.size()):
		var needs: bool = false
		for k in region_deposits[r]:
			if ore.has(str(k)):
				needs = true
		if not needs or counts[r] >= massif / 2:
			continue
		var start: Vector2i = district_centers_guess(r)
		var blob: Array[int] = [start.y * width + start.x]
		var guard: int = 0
		while blob.size() < massif and guard < massif * 12:
			guard += 1
			var from: int = blob[_rng.randi() % blob.size()]
			var nbrs: Array[int] = _neighbors_i(from)
			var nb: int = nbrs[_rng.randi() % nbrs.size()]
			if terrain[nb] == LAND and district_of[nb] == r and not blob.has(nb) and _far_from_water(Vector2i(nb % width, nb / width), coast_gap):
				blob.append(nb)
		if blob.size() > 4:
			for t in blob:
				terrain[t] = MOUNTAIN


func _far_from_water(t: Vector2i, gap: int) -> bool:
	for dy in range(-gap, gap + 1, 2):
		for dx in range(-gap, gap + 1, 2):
			var n: Vector2i = t + Vector2i(dx, dy)
			if not in_bounds(n) or terrain[_i(n)] == SEA or terrain[_i(n)] == RIVER:
				return false
	return true


# A land tile of the region well inside it (its seed area), for placing a massif.
func district_centers_guess(region: int) -> Vector2i:
	var sum: Vector2 = Vector2.ZERO
	var n: int = 0
	for i in range(width * height):
		if district_of[i] == region and terrain[i] == LAND:
			sum += Vector2(i % width, i / width)
			n += 1
	var mean: Vector2i = Vector2i((sum / float(maxi(1, n))).round())
	var best: Vector2i = mean
	var best_d: int = 1 << 30
	for i2 in range(width * height):
		if district_of[i2] == region and terrain[i2] == LAND and _far_from_water(Vector2i(i2 % width, i2 / width), 4):
			var p: Vector2i = Vector2i(i2 % width, i2 / width) - mean
			var d: int = p.x * p.x + p.y * p.y
			if d < best_d:
				best_d = d
				best = Vector2i(i2 % width, i2 / width)
	return best


func is_mountain(t: Vector2i) -> bool:
	return in_bounds(t) and terrain[_i(t)] == MOUNTAIN


# True if any tile of the rect touches a mountain (side by side).
func touches_mountain(rect: Rect2i) -> bool:
	for y in range(rect.position.y - 1, rect.end.y + 1):
		for x in range(rect.position.x - 1, rect.end.x + 1):
			var inside: bool = x >= rect.position.x and x < rect.end.x and y >= rect.position.y and y < rect.end.y
			var corner: bool = (x < rect.position.x or x >= rect.end.x) and (y < rect.position.y or y >= rect.end.y)
			if not inside and not corner and is_mountain(Vector2i(x, y)):
				return true
	return false


func _gen_forest(cfg: Dictionary) -> void:
	if cfg.is_empty():
		return
	var freq: float = float(cfg.get("frequency", 0.03))
	var threshold: float = float(cfg.get("threshold", 0.1))
	var detail: float = float(cfg.get("detail", 0.3))
	for y in range(height):
		for x in range(width):
			var i: int = y * width + x
			if terrain[i] != LAND:
				continue
			var v: float = _noise.get_noise_2d(float(x) * freq - 400.0, float(y) * freq + 230.0) + _noise.get_noise_2d(float(x) * 0.3, float(y) * 0.3) * detail
			if v > threshold:
				forest[i] = 1


# Blobs of each mineral the region lists: clay everywhere, rarer kinds where the map says so.
func _gen_deposits(world: Dictionary) -> void:
	var blobs: Dictionary = world.get("deposit_blobs", {})
	var clay_cfg: Array = blobs.get("clay", [4, 5, 9])
	var rare_cfg: Array = blobs.get("rare", [3, 4, 8])
	var ore: Array = (world.get("mountains", {}) as Dictionary).get("ore_kinds", [])
	var tiles_of: Array = [] # region -> Array[int] land tiles
	var foot_of: Array = [] # region -> Array[int] land tiles beside a mountain
	for _k in range(district_types.size()):
		tiles_of.append([])
		foot_of.append([])
	for i in range(width * height):
		if terrain[i] == LAND and district_of[i] >= 0:
			(tiles_of[district_of[i]] as Array).append(i)
			for n in _neighbors_i(i):
				if terrain[n] == MOUNTAIN:
					(foot_of[district_of[i]] as Array).append(i)
					break
	for r in range(district_types.size()):
		var land: Array = tiles_of[r]
		if land.is_empty():
			continue
		for kind in region_deposits[r]:
			var kind_index: int = deposit_kinds.find(str(kind))
			if kind_index < 0:
				continue
			var cfg: Array = clay_cfg if str(kind) == "clay" else rare_cfg
			var at_foot: bool = ore.has(str(kind)) and not (foot_of[r] as Array).is_empty()
			var pool: Array = foot_of[r] if at_foot else land
			for _b in range(int(cfg[0])):
				var start: int = int(pool[_rng.randi() % pool.size()])
				var want: int = _rng.randi_range(int(cfg[1]), int(cfg[2]))
				var blob: Array[int] = [start]
				var guard: int = 0
				while blob.size() < want and guard < want * 8:
					guard += 1
					var from: int = blob[_rng.randi() % blob.size()]
					var nbrs: Array[int] = _neighbors_i(from)
					var nb: int = nbrs[_rng.randi() % nbrs.size()]
					if terrain[nb] == LAND and district_of[nb] == r and not blob.has(nb) and (not at_foot or _near_mountain(nb)):
						blob.append(nb)
				for t in blob:
					deposit[t] = kind_index + 1
					forest[t] = 0


func _near_mountain(i: int) -> bool:
	for n in _neighbors_i(i):
		if terrain[n] == MOUNTAIN:
			return true
		for n2 in _neighbors_i(n):
			if terrain[n2] == MOUNTAIN:
				return true
	return false


func forest_at(t: Vector2i) -> bool:
	return in_bounds(t) and forest[_i(t)] == 1


# Mineral kind under the tile ("" if none).
func deposit_at(t: Vector2i) -> String:
	if not in_bounds(t) or deposit.is_empty():
		return ""
	var v: int = deposit[_i(t)]
	return deposit_kinds[v - 1] if v > 0 and v <= deposit_kinds.size() else ""


func region_has_resource(region: int, resource: String) -> bool:
	return region >= 0 and region < region_resources.size() and (region_resources[region] as Array).has(resource)


func road_owner_at(t: Vector2i) -> int:
	return road_owner[_i(t)] if in_bounds(t) and not road_owner.is_empty() else -1


var _path_len: Dictionary = {} # (from, to) tile index pair -> road tiles to drive, for this road_version
var _path_len_version: int = -1


# How far a truck really drives from road tile a to road tile b (1 << 29 if no road joins them).
# Cached until the roads change.
func path_length(a: Vector2i, b: Vector2i) -> int:
	if a == b:
		return 0
	if _path_len_version != road_version:
		_path_len.clear()
		_path_len_version = road_version
	var key: int = (_i(a) << 32) | _i(b)
	if _path_len.has(key):
		return int(_path_len[key])
	var path: Array[Vector2i] = find_path(a, b)
	var n: int = path.size() - 1 if path.size() > 1 else (1 << 29)
	_path_len[key] = n
	_path_len[(_i(b) << 32) | _i(a)] = n
	return n


var _comp: PackedInt32Array = PackedInt32Array()
var _comp_version: int = -1


# True if trucks can drive from road tile a to road tile b (same connected road network).
func same_network(a: Vector2i, b: Vector2i) -> bool:
	if not is_road(a) or not is_road(b):
		return false
	if _comp_version != road_version or _comp.size() != width * height:
		_comp.resize(width * height)
		_comp.fill(-1)
		var next: int = 0
		for start in range(width * height):
			if roads[start] == 0 or _comp[start] >= 0:
				continue
			var stack: Array[int] = [start]
			_comp[start] = next
			while not stack.is_empty():
				var i: int = stack.pop_back()
				for n in _neighbors_i(i):
					if roads[n] == 1 and _comp[n] < 0:
						_comp[n] = next
						stack.append(n)
			next += 1
		_comp_version = road_version
	return _comp[_i(a)] == _comp[_i(b)]


# Lays (owner >= 0) or lifts (owner < 0) a road tile of the regions world and updates pathfinding.
func set_road(t: Vector2i, owner: int) -> void:
	if not in_bounds(t):
		return
	var i: int = _i(t)
	var on: bool = owner >= 0
	roads[i] = 1 if on else 0
	road_owner[i] = owner
	if on and terrain[i] == RIVER:
		if not bridges.has(t):
			bridges.append(t)
	else:
		bridges.erase(t)
	if _astar != null:
		_astar.set_point_solid(t, not on)
	road_version += 1


var _road_cache: PackedInt32Array = PackedInt32Array()
var _road_cache_version: int = -1


# Road tiles as tile_index * 8 + owner: compact list for snapshots (cached per road_version).
func road_list() -> PackedInt32Array:
	if _road_cache_version == road_version:
		return _road_cache
	var out: PackedInt32Array = PackedInt32Array()
	for i in range(roads.size()):
		if roads[i] == 1:
			out.append(i * 8 + maxi(0, road_owner[i]))
	_road_cache = out
	_road_cache_version = road_version
	return out


# Centre of each region: its own tile nearest to the mean (one pass, then a short spiral).
func _compute_region_centers() -> void:
	district_centers.clear()
	var sums: Array[Vector2] = []
	for _k in range(district_types.size()):
		sums.append(Vector2.ZERO)
	for i in range(width * height):
		if district_of[i] >= 0:
			sums[district_of[i]] += Vector2(i % width, i / width)
	for k in range(district_types.size()):
		var mean: Vector2i = Vector2i((sums[k] / float(maxi(1, district_sizes[k]))).round())
		var found: Vector2i = mean
		var done: bool = district_at(mean) == k and is_land(mean)
		var r: int = 1
		while not done and r < maxi(width, height):
			for dy in range(-r, r + 1):
				for dx in range(-r, r + 1):
					if done or maxi(absi(dx), absi(dy)) != r:
						continue
					var t: Vector2i = mean + Vector2i(dx, dy)
					if district_at(t) == k and is_land(t):
						found = t
						done = true
			r += 1
		district_centers.append(found)


var _client_roads: Dictionary = {} # client side: tile index -> owner, as of the last applied list


# Brings the roads in line with a snapshot list (client side): only tiles that changed are touched,
# so another player laying a road costs a few tiles, not a pass over the whole world.
func apply_road_list(list: PackedInt32Array, version: int) -> void:
	var now: Dictionary = {}
	for v in list:
		now[v >> 3] = v & 7
	for idx in _client_roads.keys():
		if not now.has(idx):
			set_road(Vector2i(int(idx) % width, int(idx) / width), -1)
	for idx2 in now.keys():
		if int(_client_roads.get(idx2, -1)) != int(now[idx2]):
			set_road(Vector2i(int(idx2) % width, int(idx2) / width), int(now[idx2]))
	_client_roads = now
	road_version = version


# ---------------------------------------------------------------- queries

func in_bounds(t: Vector2i) -> bool:
	return t.x >= 0 and t.y >= 0 and t.x < width and t.y < height


func _i(t: Vector2i) -> int:
	return t.y * width + t.x


func terrain_at(t: Vector2i) -> int:
	return int(terrain[_i(t)]) if in_bounds(t) else SEA


func is_land(t: Vector2i) -> bool:
	return terrain_at(t) == LAND


func is_water(t: Vector2i) -> bool:
	return in_bounds(t) and terrain[_i(t)] != LAND


func is_road(t: Vector2i) -> bool:
	return in_bounds(t) and roads[_i(t)] == 1


func is_bridge(t: Vector2i) -> bool:
	return is_road(t) and terrain[_i(t)] == RIVER


func is_lot(t: Vector2i) -> bool:
	return is_land(t) and roads[_i(t)] == 0


# A lot that touches a street (a house can face it); the rest are yards and parks.
func is_street_lot(t: Vector2i) -> bool:
	if not is_lot(t):
		return false
	for d in DIRS:
		if is_road(t + d):
			return true
	return false


func district_count() -> int:
	return district_types.size()


func district_at(t: Vector2i) -> int:
	return district_of[_i(t)] if in_bounds(t) else -1


func district_center(index: int) -> Vector2:
	return Vector2(district_centers[index])


func road_distance(a: Vector2i, b: Vector2i) -> int:
	return absi(a.x - b.x) + absi(a.y - b.y)


func nearest_lot(near: Vector2i) -> Vector2i:
	var best: Vector2i = near
	var best_d: int = 1 << 30
	for y in range(height):
		for x in range(width):
			var t: Vector2i = Vector2i(x, y)
			if is_street_lot(t):
				var d: int = (t - near).length_squared()
				if d < best_d:
					best_d = d
					best = t
	return best


# ---------------------------------------------------------------- building footprints

# Rect covered by a building of `size` (width along its front, depth) placed at `anchor` with rotation `rot`.
func footprint(anchor: Vector2i, size: Vector2i, rot: int) -> Rect2i:
	var s: Vector2i = size if rot % 2 == 0 else Vector2i(size.y, size.x)
	return Rect2i(anchor - Vector2i((s.x - 1) >> 1, (s.y - 1) >> 1), s)


# Road tile in front of the rect's front side (closest to the middle), or (-1, -1).
func front_access(rect: Rect2i, rot: int) -> Vector2i:
	var cells: Array[Vector2i] = []
	match rot:
		0:
			for x in range(rect.position.x, rect.end.x):
				cells.append(Vector2i(x, rect.position.y - 1))
		2:
			for x in range(rect.position.x, rect.end.x):
				cells.append(Vector2i(x, rect.end.y))
		1:
			for y in range(rect.position.y, rect.end.y):
				cells.append(Vector2i(rect.end.x, y))
		_:
			for y in range(rect.position.y, rect.end.y):
				cells.append(Vector2i(rect.position.x - 1, y))
	var mid: float = float(cells.size() - 1) * 0.5
	var best: Vector2i = Vector2i(-1, -1)
	var best_d: float = INF
	for i in range(cells.size()):
		if is_road(cells[i]) and absf(float(i) - mid) < best_d:
			best_d = absf(float(i) - mid)
			best = cells[i]
	return best


# "" if the ground allows the rect (ignores other buildings and district rules).
func footprint_block_reason(rect: Rect2i, rot: int) -> String:
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var t: Vector2i = Vector2i(x, y)
			if is_water(t) or not in_bounds(t):
				return "здесь вода"
			if is_road(t):
				return "здесь дорога"
	if front_access(rect, rot) == Vector2i(-1, -1):
		return "фасад должен выходить на улицу"
	return ""


# Path over road tiles, including both ends. Empty if unreachable.
func find_path(from_tile: Vector2i, to_tile: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if not is_road(from_tile) or not is_road(to_tile):
		return out
	if from_tile == to_tile:
		out.append(from_tile)
		return out
	for p in _astar.get_id_path(from_tile, to_tile):
		out.append(p)
	return out


# ---------------------------------------------------------------- generation

func _frac_tile(f: Array) -> Vector2i:
	return Vector2i(clampi(roundi(float(f[0]) * float(width)), 0, width - 1), clampi(roundi(float(f[1]) * float(height)), 0, height - 1))


func _gen_coast(city: Dictionary) -> void:
	var coast: Dictionary = city.get("coast", {})
	var margin: int = int(city.get("margin", 3))
	var c: Vector2 = Vector2(width, height) * 0.5
	var r: float = float(coast.get("radius", 0.44)) * float(mini(width, height))
	var amp: float = float(coast.get("noise", 0.1)) * float(mini(width, height))
	var freq: float = float(coast.get("noise_freq", 2.5))
	var stretch_arr: Array = coast.get("stretch", [1.0, 1.0])
	var stretch: Vector2 = Vector2(float(stretch_arr[0]), float(stretch_arr[1]))
	for y in range(height):
		for x in range(width):
			var p: Vector2 = Vector2(x, y) + Vector2(0.5, 0.5)
			var d: float = ((p - c) / stretch).length()
			var n: float = _noise.get_noise_2d(p.x / float(width) * freq, p.y / float(height) * freq)
			var inside: bool = x >= margin and y >= margin and x < width - margin and y < height - margin
			terrain[y * width + x] = LAND if inside and d < r + n * amp else SEA


func _gen_river(river: Dictionary) -> void:
	if river.is_empty():
		return
	var size: Vector2 = Vector2(width, height)
	var a: Vector2 = Vector2(float(river["from"][0]), float(river["from"][1])) * size
	var b: Vector2 = Vector2(float(river["to"][0]), float(river["to"][1])) * size
	var perp: Vector2 = (b - a).normalized().orthogonal()
	var half: float = float(river.get("width", 2)) * 0.5
	var waves: float = float(river.get("meander_waves", 2.0))
	var amp: float = float(river.get("meander", 3.0))
	var steps: int = int(a.distance_to(b) * 3.0)
	for i in range(steps + 1):
		var t: float = float(i) / float(steps)
		var p: Vector2 = a.lerp(b, t) + perp * (sin(t * PI * waves) * amp + _noise.get_noise_2d(t * 6.0, 9.7) * amp * 0.5)
		var ri: int = ceili(half) + 1
		for dy in range(-ri, ri + 1):
			for dx in range(-ri, ri + 1):
				var tile: Vector2i = Vector2i(floori(p.x) + dx, floori(p.y) + dy)
				if in_bounds(tile) and terrain[_i(tile)] == LAND and (Vector2(tile) + Vector2(0.5, 0.5)).distance_to(p) <= half:
					terrain[_i(tile)] = RIVER


func _drop_small_land(min_tiles: int) -> void:
	var seen: PackedByteArray = PackedByteArray()
	seen.resize(width * height)
	for start in range(width * height):
		if seen[start] == 1 or terrain[start] != LAND:
			continue
		var comp: Array[int] = []
		var stack: Array[int] = [start]
		seen[start] = 1
		while not stack.is_empty():
			var i: int = stack.pop_back()
			comp.append(i)
			for n in _neighbors_i(i):
				if seen[n] == 0 and terrain[n] == LAND:
					seen[n] = 1
					stack.append(n)
		if comp.size() < min_tiles:
			for i2 in comp:
				terrain[i2] = SEA


func _neighbors_i(i: int) -> Array[int]:
	var out: Array[int] = []
	var x: int = i % width
	var y: int = i / width
	if x > 0:
		out.append(i - 1)
	if x < width - 1:
		out.append(i + 1)
	if y > 0:
		out.append(i - width)
	if y < height - 1:
		out.append(i + width)
	return out


# Districts grow from their seeds over land (never across water); noisy step costs make borders organic.
func _gen_districts(city: Dictionary) -> bool:
	district_types.clear()
	district_names.clear()
	var warp: float = float(city.get("district_warp", 1.0))
	var cost: PackedFloat32Array = PackedFloat32Array()
	cost.resize(width * height)
	cost.fill(INF)
	var heap: Array = [] # [cost, index]
	var seeds: Array[Vector2i] = []
	for d_var in city.get("districts", []):
		var d: Dictionary = d_var
		district_types.append(str(d["type"]))
		district_names.append(str(d.get("name", "")))
		var at: Array = d.get("at", [0.5, 0.5])
		var seed_tile: Vector2i = _nearest_land(_frac_tile(at))
		seeds.append(seed_tile)
		var si: int = _i(seed_tile)
		if cost[si] > 0.0:
			cost[si] = 0.0
			district_of[si] = district_types.size() - 1
			_heap_push(heap, [0.0, si])
	while not heap.is_empty():
		var top: Array = _heap_pop(heap)
		var c: float = float(top[0])
		var i: int = int(top[1])
		if c > cost[i]:
			continue
		for n in _neighbors_i(i):
			if terrain[n] != LAND:
				continue
			var nx: float = float(n % width)
			var ny: float = float(n / width)
			var step: float = 1.0 + (_noise.get_noise_2d(nx * 0.13, ny * 0.13) + 1.0) * warp
			if c + step < cost[n]:
				cost[n] = c + step
				district_of[n] = district_of[i]
				_heap_push(heap, [c + step, n])
	# Land no seed could reach (cut off by water): nearest seed as the crow flies.
	for i2 in range(width * height):
		if terrain[i2] == LAND and district_of[i2] < 0:
			var p: Vector2i = Vector2i(i2 % width, i2 / width)
			var best: int = 0
			for s in range(seeds.size()):
				if (seeds[s] - p).length_squared() < (seeds[best] - p).length_squared():
					best = s
			district_of[i2] = best
	district_sizes = PackedInt32Array()
	district_sizes.resize(district_types.size())
	for i3 in range(width * height):
		if district_of[i3] >= 0:
			district_sizes[district_of[i3]] += 1
	for k in range(district_sizes.size()):
		if district_sizes[k] == 0:
			printerr("CityMap: district '%s' got no land" % district_names[k])
			return false
	return true


func _nearest_land(near: Vector2i) -> Vector2i:
	if is_land(near):
		return near
	for r in range(1, maxi(width, height)):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) == r and is_land(near + Vector2i(dx, dy)):
					return near + Vector2i(dx, dy)
	return near


func _heap_push(heap: Array, item: Array) -> void:
	heap.append(item)
	var i: int = heap.size() - 1
	while i > 0:
		var parent: int = (i - 1) >> 1
		if float(heap[parent][0]) <= float(heap[i][0]):
			break
		var tmp: Array = heap[parent]
		heap[parent] = heap[i]
		heap[i] = tmp
		i = parent


func _heap_pop(heap: Array) -> Array:
	var top: Array = heap[0]
	var last: Array = heap.pop_back()
	if heap.is_empty():
		return top
	heap[0] = last
	var i: int = 0
	while true:
		var l: int = i * 2 + 1
		var r: int = l + 1
		var m: int = i
		if l < heap.size() and float(heap[l][0]) < float(heap[m][0]):
			m = l
		if r < heap.size() and float(heap[r][0]) < float(heap[m][0]):
			m = r
		if m == i:
			break
		var tmp: Array = heap[m]
		heap[m] = heap[i]
		heap[i] = tmp
		i = m
	return top


# Avenues cut the whole city; each superblock is then split by streets until its blocks
# fit the district's "block" size. Every split street runs wall to wall, so all streets join.
func _gen_streets(city: Dictionary) -> void:
	var spacing: Array = city.get("avenue_spacing", [10, 14])
	avenues_x = _avenue_lines(width, int(spacing[0]), int(spacing[1]))
	avenues_y = _avenue_lines(height, int(spacing[0]), int(spacing[1]))
	for x in avenues_x:
		for y in range(height):
			_mark_road(Vector2i(x, y))
	for y2 in avenues_y:
		for x2 in range(width):
			_mark_road(Vector2i(x2, y2))
	_gen_bridges(int(city.get("bridge_every", 2)), int(city.get("max_bridge_length", 4)))
	var xs: Array[int] = [-1]
	xs.append_array(avenues_x)
	xs.append(width)
	var ys: Array[int] = [-1]
	ys.append_array(avenues_y)
	ys.append(height)
	for iy in range(ys.size() - 1):
		for ix in range(xs.size() - 1):
			_split_block(Rect2i(xs[ix] + 1, ys[iy] + 1, xs[ix + 1] - xs[ix] - 1, ys[iy + 1] - ys[iy] - 1), 0)


func _avenue_lines(extent: int, lo: int, hi: int) -> Array[int]:
	var out: Array[int] = []
	var pos: int = _rng.randi_range(lo / 2, lo)
	while pos < extent - 3:
		out.append(pos)
		pos += _rng.randi_range(lo, hi)
	return out


func _mark_road(t: Vector2i) -> void:
	if is_land(t):
		roads[_i(t)] = 1


# Every bridge_every-th place where an avenue meets the river gets a bridge: few crossings, worth fighting for.
func _gen_bridges(every: int, max_len: int) -> void:
	bridges.clear()
	var crossings: Array = [] # Array of Array[Vector2i]
	for x in avenues_x:
		var run: Array[Vector2i] = []
		for y in range(height):
			var t: Vector2i = Vector2i(x, y)
			if terrain_at(t) == RIVER:
				run.append(t)
			else:
				if not run.is_empty() and is_land(t) and is_land(run[0] - Vector2i(0, 1)):
					crossings.append(run)
				run = []
	for y2 in avenues_y:
		var run2: Array[Vector2i] = []
		for x2 in range(width):
			var t2: Vector2i = Vector2i(x2, y2)
			if terrain_at(t2) == RIVER:
				run2.append(t2)
			else:
				if not run2.is_empty() and is_land(t2) and is_land(run2[0] - Vector2i(1, 0)):
					crossings.append(run2)
				run2 = []
	crossings.sort_custom(func(a: Array, b: Array) -> bool: return (a[0] as Vector2i).x < (b[0] as Vector2i).x)
	var n: int = 0
	for c_var in crossings:
		var c: Array = c_var
		if c.size() > max_len:
			continue
		if n % maxi(1, every) == 0:
			for t3 in c:
				roads[_i(t3)] = 1
				bridges.append(t3)
		n += 1


func _split_block(rect: Rect2i, depth: int) -> void:
	if rect.size.x <= 0 or rect.size.y <= 0 or depth > 8:
		return
	var limit: int = _block_limit(rect)
	if limit <= 0:
		return
	var split_x: bool = rect.size.x > limit and (rect.size.x >= rect.size.y or rect.size.y <= limit)
	var split_y: bool = not split_x and rect.size.y > limit
	if split_x and rect.size.x >= 5:
		var cut: int = rect.position.x + _cut_offset(rect.size.x)
		for y in range(rect.position.y, rect.end.y):
			_mark_road(Vector2i(cut, y))
		_split_block(Rect2i(rect.position.x, rect.position.y, cut - rect.position.x, rect.size.y), depth + 1)
		_split_block(Rect2i(cut + 1, rect.position.y, rect.end.x - cut - 1, rect.size.y), depth + 1)
	elif split_y and rect.size.y >= 5:
		var cut2: int = rect.position.y + _cut_offset(rect.size.y)
		for x in range(rect.position.x, rect.end.x):
			_mark_road(Vector2i(x, cut2))
		_split_block(Rect2i(rect.position.x, rect.position.y, rect.size.x, cut2 - rect.position.y), depth + 1)
		_split_block(Rect2i(rect.position.x, cut2 + 1, rect.size.x, rect.end.y - cut2 - 1), depth + 1)


# Where to cut a run of `n` lots: near the middle, both sides at least 2 lots.
func _cut_offset(n: int) -> int:
	var lo: int = maxi(2, n / 2 - n / 4)
	var hi: int = mini(n - 3, n / 2 + n / 4)
	return _rng.randi_range(lo, maxi(lo, hi))


# Block size of the district that owns most of the rect's land; 0 if the rect is all water.
func _block_limit(rect: Rect2i) -> int:
	var counts: Dictionary = {}
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var d: int = district_at(Vector2i(x, y))
			if d >= 0:
				counts[d] = int(counts.get(d, 0)) + 1
	var best: int = -1
	for d_var in counts.keys():
		if best < 0 or int(counts[d_var]) > int(counts[best]):
			best = int(d_var)
	if best < 0:
		return 0
	return int(_block_of_type.get(district_types[best], 4))


# Streets cut off by the coast or the river become lots again: trucks must reach every road.
func _keep_main_road_network() -> void:
	var comp_of: PackedInt32Array = PackedInt32Array()
	comp_of.resize(width * height)
	comp_of.fill(-1)
	var sizes: Array[int] = []
	for start in range(width * height):
		if roads[start] == 0 or comp_of[start] >= 0:
			continue
		var id: int = sizes.size()
		var count: int = 0
		var stack: Array[int] = [start]
		comp_of[start] = id
		while not stack.is_empty():
			var i: int = stack.pop_back()
			count += 1
			for n in _neighbors_i(i):
				if roads[n] == 1 and comp_of[n] < 0:
					comp_of[n] = id
					stack.append(n)
		sizes.append(count)
	var main: int = 0
	for k in range(sizes.size()):
		if sizes[k] > sizes[main]:
			main = k
	for i2 in range(width * height):
		if roads[i2] == 1 and comp_of[i2] != main:
			roads[i2] = 0
			if terrain[i2] == RIVER:
				bridges.erase(Vector2i(i2 % width, i2 / width))


func _compute_district_centers() -> void:
	district_centers.clear()
	var sums: Array[Vector2] = []
	for _k in range(district_types.size()):
		sums.append(Vector2.ZERO)
	for i in range(width * height):
		if district_of[i] >= 0:
			sums[district_of[i]] += Vector2(i % width, i / width)
	for k in range(district_types.size()):
		var mean: Vector2 = sums[k] / float(maxi(1, district_sizes[k]))
		# The mean of a crescent can fall outside it: use the district's own tile nearest to it.
		var best: Vector2i = Vector2i(roundi(mean.x), roundi(mean.y))
		var best_d: float = INF
		for i2 in range(width * height):
			if district_of[i2] == k:
				var d: float = Vector2(i2 % width, i2 / width).distance_squared_to(mean)
				if d < best_d:
					best_d = d
					best = Vector2i(i2 % width, i2 / width)
		district_centers.append(best)
