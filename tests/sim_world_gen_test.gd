extends SceneTree
# «Регионы» maps: every seed must give a map that is new, balanced and playable, checked here
# independently of the generator's own report.
#   ... -s res://tests/sim_world_gen_test.gd -- --seeds=200 [--from=1] [--verbose]

const GameDataScript = preload("res://src/sim/game_data.gd")
const CityMapScript = preload("res://src/sim/city_map.gd")
const DIRS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]

var _data: GameDataScript = null


func _arg(name: String, fallback: int) -> int:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return int(a.trim_prefix("--%s=" % name))
	return fallback


func _initialize() -> void:
	_data = GameDataScript.new()
	if not _data.load_all("regions"):
		_fail("data")
		return
	var count: int = _arg("seeds", 12)
	var first: int = _arg("from", 1)
	var verbose: bool = OS.get_cmdline_user_args().has("--verbose")
	var hashes: Dictionary = {}
	var worst_spread: float = 0.0
	var total_ms: int = 0
	var max_ms: int = 0
	var most_attempts: int = 0
	var rejected: Dictionary = {}
	var least_start: float = INF
	var blob_max: int = 0
	for s in range(first, first + count):
		var map: CityMapScript = _make(s)
		if map == null:
			_fail("seed %d: no map" % s)
			return
		var ms: int = int(map.world_report["ms"])
		total_ms += ms
		max_ms = maxi(max_ms, ms)
		most_attempts = maxi(most_attempts, int(map.world_report["attempts"]))
		for why in map.world_report["rejected"]:
			var key: String = str(why).rstrip("0123456789.")
			rejected[key] = int(rejected.get(key, 0)) + 1
		var problem: String = _check(map)
		if problem != "":
			_fail("seed %d: %s" % [s, problem])
			return
		worst_spread = maxf(worst_spread, float(map.world_report["land_spread"]))
		least_start = minf(least_start, float(map.world_report["start_distance"]))
		var h: int = hash(map.terrain) ^ hash(map.district_of)
		if hashes.has(h):
			_fail("seeds %d and %d give the same map" % [s, int(hashes[h])])
			return
		hashes[h] = s
		var blob: PackedByteArray = map.to_blob()
		blob_max = maxi(blob_max, blob.size())
		if s == first:
			var copy: CityMapScript = CityMapScript.new()
			if not copy.from_blob(blob) or copy.terrain != map.terrain or copy.district_of != map.district_of or copy.deposit != map.deposit \
					or copy.forest != map.forest or copy.start_tiles != map.start_tiles or copy.district_names != map.district_names \
					or copy.region_deposits != map.region_deposits or copy.region_resources != map.region_resources or copy.town_sites != map.town_sites:
				_fail("the map sent to players differs from the server's")
				return
			if copy.from_blob(PackedByteArray([1, 2, 3])):
				_fail("damaged map data accepted")
				return
			var again: CityMapScript = _make(s)
			if again.terrain != map.terrain or again.deposit != map.deposit:
				_fail("the same seed gave two maps")
				return
		if verbose:
			print("seed %d: %d regions, spread %.1f%%, attempts %d, %d ms" % [s, map.district_count(), float(map.world_report["land_spread"]) * 100.0, int(map.world_report["attempts"]), ms])
	print("%d maps: land of regions differs by at most %.1f%%, starts at least %d tiles apart" % [count, worst_spread * 100.0, roundi(least_start)])
	print("time avg %d ms, max %d ms; most attempts %d; rejected %s; sent map up to %d KB" % [total_ms / count, max_ms, most_attempts, rejected, blob_max / 1024])
	print("SUCCESS: world generator test passed.")
	quit(0)


func _make(s: int) -> CityMapScript:
	var map: CityMapScript = CityMapScript.new()
	_data.city["seed"] = s
	var t0: int = Time.get_ticks_msec()
	if not map.setup_regions(_data.city, (_data.regions["deposits"] as Dictionary).keys()):
		return null
	map.world_report["ms"] = Time.get_ticks_msec() - t0
	return map


# "" if the map is fair and playable.
func _check(map: CityMapScript) -> String:
	var n: int = map.district_count()
	var w: int = map.width
	var span: Array = _data.city["region_count"]
	if n < int(span[0]) or n > int(span[1]):
		return "%d regions" % n
	# One road network can reach every walkable tile.
	var walk: PackedByteArray = PackedByteArray()
	walk.resize(map.terrain.size())
	var walkable: int = 0
	var land: PackedInt32Array = PackedInt32Array()
	land.resize(n)
	for i in range(map.terrain.size()):
		var t: int = map.terrain[i]
		if t == CityMapScript.LAND or t == CityMapScript.RIVER:
			walk[i] = 1
			walkable += 1
			if map.district_of[i] < 0:
				return "a tile without a region"
			if t == CityMapScript.LAND:
				land[map.district_of[i]] += 1
	var start: int = map.town_sites[0].y * w + map.town_sites[0].x
	var queue: PackedInt32Array = PackedInt32Array([start])
	walk[start] = 0
	var head: int = 0
	while head < queue.size():
		var c: int = queue[head]
		head += 1
		for nb in [c - 1, c + 1, c - w, c + w]:
			if walk[nb] == 1:
				walk[nb] = 0
				queue.append(nb)
	if queue.size() != walkable:
		return "only %d of %d tiles can be joined by road" % [queue.size(), walkable]
	# Equal land.
	var lo: int = 1 << 30
	var hi: int = 0
	var sum: int = 0
	for v in land:
		lo = mini(lo, v)
		hi = maxi(hi, v)
		sum += v
	if float(hi - lo) / (float(sum) / float(n)) > float(_data.city["limits"]["land_spread"]):
		return "land %d..%d" % [lo, hi]
	# Equal resources: one of each group, the other one next door; the same amount of every mineral.
	var next_to: Array = []
	for _k in range(n):
		next_to.append({})
	for y in range(1, map.height - 1):
		for x in range(1, w - 1):
			var i2: int = y * w + x
			if map.terrain[i2] == CityMapScript.SEA or map.terrain[i2] == CityMapScript.MOUNTAIN:
				continue
			for nb2 in [i2 + 1, i2 + w]:
				if map.district_of[nb2] >= 0 and map.district_of[nb2] != map.district_of[i2] and map.terrain[nb2] != CityMapScript.MOUNTAIN:
					next_to[map.district_of[i2]][map.district_of[nb2]] = true
					next_to[map.district_of[nb2]][map.district_of[i2]] = true
	var has: Array = []
	for r in range(n):
		has.append((map.region_deposits[r] as Array) + (map.region_resources[r] as Array))
		if not (has[r] as Array).has("clay") or (has[r] as Array).size() != 1 + (_data.city["resource_groups"] as Array).size():
			return "%s has %s" % [map.district_names[r], has[r]]
	for r2 in range(n):
		for g in _data.city["resource_groups"]:
			var own: int = 0
			for kind in g:
				if (has[r2] as Array).has(kind):
					own += 1
					continue
				var near: bool = false
				for o in (next_to[r2] as Dictionary).keys():
					near = near or (has[int(o)] as Array).has(kind)
				if not near:
					return "%s has no neighbour with %s" % [map.district_names[r2], kind]
			if own != 1:
				return "%s has %d of %s" % [map.district_names[r2], own, g]
	var tiles: Array = []
	var mines: Array = []
	for _k2 in range(n):
		tiles.append({})
		mines.append({})
	for i3 in range(map.deposit.size()):
		if map.deposit[i3] == 0:
			continue
		var kind2: String = map.deposit_kinds[map.deposit[i3] - 1]
		var r3: int = map.district_of[i3]
		tiles[r3][kind2] = int((tiles[r3] as Dictionary).get(kind2, 0)) + 1
		var at: Vector2i = Vector2i(i3 % w, i3 / w)
		if Vector2(at).distance_to(Vector2(map.town_sites[r3])) <= 28.0 and _pit_fits(map, at, kind2 in ["iron", "coal", "stone"]):
			mines[r3][kind2] = true
	var b: Dictionary = _data.city["deposit_blobs"]
	for r4 in range(n):
		for kind3 in map.region_deposits[r4]:
			var want: int = int(b["clay_size"]) * (1 + int(b["clay_far"])) if kind3 == "clay" else int(b["rare_size"]) * (1 + int(b["rare_far"]))
			if int((tiles[r4] as Dictionary).get(kind3, 0)) != want:
				return "%s has %d tiles of %s, not %d" % [map.district_names[r4], int((tiles[r4] as Dictionary).get(kind3, 0)), kind3, want]
			if not (mines[r4] as Dictionary).has(kind3):
				return "%s: no room for a %s mine near the town site" % [map.district_names[r4], kind3]
	# A town hall fits on every site and the suggested starts do not touch.
	for r5 in range(n):
		for d in [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
			if not map.is_land(map.town_sites[r5] + d):
				return "town site of %s is not on land" % map.district_names[r5]
	if map.start_tiles.size() != 4 or float(map.world_report["start_distance"]) < 64.0:
		return "starts too close: %s" % map.world_report["start_distance"]
	return ""


# A 2x2 pit over the tile on dry land, with a road tile to spare beside it; ore also needs the rock.
func _pit_fits(map: CityMapScript, at: Vector2i, rock: bool) -> bool:
	for oy in [-1, 0]:
		for ox in [-1, 0]:
			var rect: Rect2i = Rect2i(at + Vector2i(ox, oy), Vector2i(2, 2))
			var dry: bool = true
			for y in range(2):
				for x in range(2):
					dry = dry and map.is_land(rect.position + Vector2i(x, y))
			if not dry or (rock and not map.touches_mountain(rect)):
				continue
			for k in range(2):
				for t in [Vector2i(k, -1), Vector2i(k, 2), Vector2i(-1, k), Vector2i(2, k)]:
					if map.is_land(rect.position + t):
						return true
	return false


func _fail(msg: String) -> void:
	printerr("FAIL: ", msg)
	quit(1)
