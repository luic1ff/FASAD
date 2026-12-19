extends RefCounted
# A saved match: the whole WorldState in one compressed blob, and back. Pure logic, no nodes or files:
# NetService writes the bytes to user://saves. Every script variable of the world, its players,
# buildings, trucks and districts is stored by name, so a new field is saved without touching this file.
# The game data is read again from data/*.json with the match's own settings; the map comes from its
# blob (regions) or its fixed seed (city), and the roads are laid again on top.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")
const CityMapScript = preload("res://src/sim/city_map.gd")
const MatchOptions = preload("res://src/sim/match_options.gd")
const Regions = preload("res://src/sim/regions.gd")
const Trader = preload("res://src/sim/trader.gd")

const FORMAT: int = 1
const MAX_BYTES: int = 256 * 1024 * 1024
# Rebuilt on load, or plain caches: not written.
const SKIP_WORLD: Array[String] = ["data", "map", "_dug_cache", "players", "buildings", "trucks", "districts"]


static func save(state: WorldStateScript, title: String = "") -> PackedByteArray:
	var world: Dictionary = _fields(state, SKIP_WORLD)
	var players: Array = []
	for p in state.players:
		players.append(_fields(p))
	var buildings: Array = []
	for b in state.buildings.values():
		buildings.append(_fields(b))
	var trucks: Array = []
	for t in state.trucks.values():
		trucks.append(_fields(t))
	var districts: Array = []
	for d in state.districts:
		districts.append(_fields(d))
	var doc: Dictionary = {
		"format": FORMAT, "mode": state.mode, "title": title, "saved_at": Time.get_datetime_string_from_system(false, true),
		"options": state.options.duplicate(true), "seed": state.map.world_seed,
		"map": state.map.to_blob() if state.is_regions() else PackedByteArray(),
		"roads": state.map.road_owner if state.is_regions() else PackedInt32Array(),
		"world": world, "players": players, "buildings": buildings, "trucks": trucks, "districts": districts,
	}
	var raw: PackedByteArray = var_to_bytes(doc)
	var out: PackedByteArray = PackedByteArray()
	out.resize(4)
	out.encode_u32(0, raw.size())
	out.append_array(raw.compress(FileAccess.COMPRESSION_ZSTD))
	return out


# What the save menu shows without loading the whole match: {title, saved_at, mode, tick}. Empty if damaged.
static func header(bytes: PackedByteArray) -> Dictionary:
	var doc: Dictionary = _unpack(bytes)
	if doc.is_empty():
		return {}
	return {"title": str(doc.get("title", "")), "saved_at": str(doc.get("saved_at", "")), "mode": str(doc.get("mode", "")),
		"tick": int((doc.get("world", {}) as Dictionary).get("tick_number", 0))}


# The saved world, or null if the file is damaged or the data files no longer fit it.
static func load_world(bytes: PackedByteArray) -> WorldStateScript:
	var doc: Dictionary = _unpack(bytes)
	if doc.is_empty() or int(doc.get("format", 0)) != FORMAT:
		return null
	var state: WorldStateScript = WorldStateScript.new()
	state.mode = str(doc.get("mode", GameDataScript.MODE_CITY))
	state.data = GameDataScript.new()
	if not state.data.load_all(state.mode):
		return null
	state.map = CityMapScript.new()
	if state.is_regions():
		state.options = MatchOptions.clean(state.data.regions, doc.get("options", {}))
		MatchOptions.apply(state.data.regions, state.data.city, state.options)
		state.data.city["seed"] = int(doc.get("seed", 0))
		if not state.map.from_blob(doc.get("map", PackedByteArray())):
			return null
		state.map.world_seed = int(doc.get("seed", 0))
		var roads: PackedInt32Array = doc.get("roads", PackedInt32Array())
		if roads.size() != state.map.width * state.map.height:
			return null
		for i in range(roads.size()):
			if roads[i] >= 0:
				state.map.set_road(Vector2i(i % state.map.width, i / state.map.width), roads[i])
	elif not state.map.setup(state.data.city):
		return null
	_restore(state, doc.get("world", {}))
	state.players.clear()
	for f in doc.get("players", []):
		var p: WorldStateScript.PlayerState = WorldStateScript.PlayerState.new()
		_restore(p, f)
		state.players.append(p)
	state.buildings.clear()
	for f in doc.get("buildings", []):
		var b: WorldStateScript.BuildingState = WorldStateScript.BuildingState.new()
		_restore(b, f)
		state.buildings[b.id] = b
	for p2 in state.players: # routes saved before they had stops
		for i2 in range(p2.routes.size() - 1, -1, -1):
			if not p2.routes[i2].has("stops"):
				p2.routes.remove_at(i2)
	state.trucks.clear()
	for f in doc.get("trucks", []):
		var t: WorldStateScript.TruckState = WorldStateScript.TruckState.new()
		_restore(t, f)
		state.trucks[t.id] = t
	state.districts.clear()
	for f in doc.get("districts", []):
		var d: WorldStateScript.DistrictState = WorldStateScript.DistrictState.new()
		_restore(d, f)
		state.districts.append(d)
	if state.is_regions():
		if state.map.traders.is_empty(): # saved before the settlements came
			state.map.traders = Trader.place(state.map, clampi(roundi(float(state.map.district_count()) / 3.0), 2, 4), state.tile_to_building)
		Regions.refresh_pools(state) # the towns share their stock by reference again
	state._dug_cache.clear()
	state.nets_dirty = true
	if state.players.size() != state.map.start_tiles.size() or state.districts.size() != state.map.district_count():
		return null
	return state


static func _unpack(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() < 8:
		return {}
	var raw_size: int = bytes.decode_u32(0)
	if raw_size <= 0 or raw_size > MAX_BYTES:
		return {}
	var raw: PackedByteArray = bytes.slice(4).decompress(raw_size, FileAccess.COMPRESSION_ZSTD)
	if raw.size() != raw_size:
		return {}
	var v: Variant = bytes_to_var(raw) # no objects: plain values only
	return v if v is Dictionary else {}


# Every script variable of obj by name (deep copies, so the save does not change with the game).
static func _fields(obj: Object, skip: Array[String] = []) -> Dictionary:
	var out: Dictionary = {}
	for prop in obj.get_property_list():
		if int(prop["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE == 0:
			continue
		var n: String = str(prop["name"])
		if skip.has(n):
			continue
		var v: Variant = obj.get(n)
		if v is Object:
			continue
		out[n] = v.duplicate(true) if (v is Array or v is Dictionary) else v
	return out


# Back into obj: typed arrays are filled in place, fields the save does not know keep their defaults.
static func _restore(obj: Object, fields: Variant) -> void:
	if not fields is Dictionary:
		return
	var known: Dictionary = {}
	for prop in obj.get_property_list():
		if int(prop["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE != 0:
			known[str(prop["name"])] = int(prop["type"])
	for k in (fields as Dictionary).keys():
		var n: String = str(k)
		if not known.has(n):
			continue
		var v: Variant = fields[k]
		var cur: Variant = obj.get(n)
		if cur is Array and v is Array:
			(cur as Array).assign(v)
		elif typeof(cur) == typeof(v) or cur == null:
			obj.set(n, v)
		elif (cur is int or cur is float) and (v is int or v is float):
			obj.set(n, v)
