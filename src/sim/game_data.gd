extends RefCounted
# Loads and validates every data/*.json file. Balance numbers live ONLY there.

const BALANCE_PATH: String = "res://data/balance.json"
const GOODS_PATH: String = "res://data/goods.json"
const BUILDINGS_PATH: String = "res://data/buildings.json"
const CITY_MAP_PATH: String = "res://data/city_map.json"
const POPULATION_PATH: String = "res://data/population.json"
# «Регионы» mode: its own buildings, world and balance (underground rooms still come from BUILDINGS_PATH).
const REGION_BUILDINGS_PATH: String = "res://data/region_buildings.json"
const WORLD_MAP_PATH: String = "res://data/world_map.json"
const REGIONS_PATH: String = "res://data/regions.json"
const MODE_CITY: String = "city"
const MODE_REGIONS: String = "regions"

const REQUIRED_BALANCE_KEYS: Array[String] = [
	"tick_rate", "sim_speeds", "start_money", "start_trucks", "max_trucks", "truck_cost",
	"truck_upkeep_per_min", "truck_capacity", "truck_speed_tiles_per_sec", "min_truck_load",
	"push_fraction", "dispatch_interval_ticks", "demolish_refund_ratio", "paused_upkeep_factor",
	"price_wealth_exp", "pop_growth_per_min", "pop_min_ratio", "pop_max_ratio",
	"satisfaction_window_sec", "sales_burst_cap", "no_customers_sec", "max_events",
	"launder_fee", "launder_sales_share", "launder_over_factor", "heat_launder_over_per_dollar",
	"heat_truck_per_min", "heat_decay_per_min", "heat_decay_ratio_per_min",
	"case_rumor_heat", "case_drop_heat", "case_check_heat", "case_check_sec", "case_watch_sec", "watch_radius",
	"watch_room_per_min", "watch_truck_per_min", "facade_evidence_mult", "case_check_evidence", "check_found_evidence",
	"check_clean_evidence", "case_warrant_evidence", "evidence_decay_per_min", "search_clean_keep",
	"bribe_inspector_evidence", "bribe_judge_evidence", "bribe_judge_max_evidence", "lawyer_cost", "lawyer_sec",
	"lawyer_max", "scapegoat_fine", "scapegoat_keep",
	"case_search_sec", "check_clean_heat", "search_clean_heat", "bribe_inspector", "bribe_inspector_heat",
	"bribe_judge", "bribe_judge_heat", "raid_seal_sec", "raid_dirty_seize", "raid_fine", "raid_heat_after",
	"dig_cost_per_tile", "dig_max_per_command", "tunnel_carry_per_sec", "check_radius", "search_radius", "raid_collapse_radius",
]
const REQUIRED_POPULATION_KEYS: Array[String] = [
	"upgrade_satisfaction", "upgrade_pop_ratio", "downgrade_satisfaction", "upgrade_sec", "downgrade_sec", "luxury_pop_bonus",
]

var balance: Dictionary = {}
var goods: Dictionary = {}
var buildings: Dictionary = {}
var city: Dictionary = {}
var population: Dictionary = {}
var mode: String = MODE_CITY
var regions: Dictionary = {} # data/regions.json («Регионы» mode only)
var region_tiers: Array = [] # resident tiers of the «Регионы» mode, lowest first
var tiers: Array = [] # resident tiers, lowest first (population.json)
var tick_rate: int = 1
var consumer_goods: Array[String] = []
var illegal_goods: Array[String] = []
var basement_types: Array[String] = []

var _requests: Dictionary = {} # type_id -> Array[String] goods the building pulls in by truck
var _offers: Dictionary = {} # type_id -> Array[String] goods trucks may take away
var _accepts: Dictionary = {} # type_id -> Array[String] goods it can store


# mode "city" (default) or "regions": the regions mode swaps the street buildings and the map
# (`city` then holds data/world_map.json) and adds data/regions.json.
func load_all(game_mode: String = MODE_CITY) -> bool:
	mode = game_mode
	balance = _load_json(BALANCE_PATH)
	goods = _strip_comments(_load_json(GOODS_PATH))
	buildings = _strip_comments(_load_json(BUILDINGS_PATH))
	city = _load_json(CITY_MAP_PATH)
	population = _load_json(POPULATION_PATH)
	if balance.is_empty() or goods.is_empty() or buildings.is_empty() or city.is_empty() or population.is_empty():
		return false
	tiers = population.get("tiers", [])
	if not _validate():
		return false
	if mode == MODE_REGIONS:
		var street: Dictionary = _strip_comments(_load_json(REGION_BUILDINGS_PATH))
		city = _load_json(WORLD_MAP_PATH)
		regions = _strip_comments(_load_json(REGIONS_PATH))
		if street.is_empty() or city.is_empty() or regions.is_empty():
			return false
		for type_id in buildings.keys(): # keep the underground rooms, swap everything on the street
			if str((buildings[type_id] as Dictionary).get("layer", "")) == "basement":
				street[type_id] = buildings[type_id]
		buildings = street
		var overrides: Dictionary = regions.get("basement_overrides", {})
		for room in overrides.keys(): # a speakeasy here opens through a saloon and sells only moonshine
			if buildings.has(room):
				var def: Dictionary = (buildings[room] as Dictionary).duplicate(true)
				var over: Dictionary = overrides[room]
				for k in over.keys():
					def[k] = over[k].duplicate() if over[k] is Array else over[k]
				buildings[room] = def
		region_tiers = regions.get("tiers", [])
		if not _validate_regions():
			return false
	elif mode != MODE_CITY:
		return _fail("unknown game mode '%s'" % mode)
	tick_rate = int(balance["tick_rate"])
	_index_goods_and_buildings()
	return true


# "_comment"-style keys document the JSON files; they are not data.
static func _strip_comments(d: Dictionary) -> Dictionary:
	for k in d.keys():
		if str(k).begins_with("_"):
			d.erase(k)
	return d


static func _load_json(path: String) -> Dictionary:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		printerr("GameData: cannot open ", path)
		return {}
	var json: JSON = JSON.new()
	if json.parse(file.get_as_text()) != OK:
		printerr("GameData: JSON error in ", path, " line ", json.get_error_line(), ": ", json.get_error_message())
		return {}
	var data: Variant = json.get_data()
	if typeof(data) != TYPE_DICTIONARY:
		printerr("GameData: root of ", path, " must be an object")
		return {}
	return data as Dictionary


func _fail(msg: String) -> bool:
	printerr("GameData: ", msg)
	return false


static func _is_number(v: Variant) -> bool:
	return (typeof(v) == TYPE_INT or typeof(v) == TYPE_FLOAT) and is_finite(float(v))


func _validate() -> bool:
	for key in REQUIRED_BALANCE_KEYS:
		if not balance.has(key):
			return _fail("balance.json is missing '%s'" % key)
		if key != "sim_speeds" and (not _is_number(balance[key]) or float(balance[key]) < 0.0):
			return _fail("balance.json '%s' must be a non-negative number" % key)
	if int(balance["tick_rate"]) < 1 or int(balance["truck_capacity"]) < 1 or float(balance["truck_speed_tiles_per_sec"]) <= 0.0:
		return _fail("tick_rate, truck_capacity and truck_speed_tiles_per_sec must be positive")
	if int(balance["dispatch_interval_ticks"]) < 1 or float(balance["satisfaction_window_sec"]) <= 0.0:
		return _fail("dispatch_interval_ticks and satisfaction_window_sec must be positive")
	if typeof(balance["sim_speeds"]) != TYPE_ARRAY or (balance["sim_speeds"] as Array).is_empty():
		return _fail("sim_speeds must be a non-empty array")

	for good_id in goods.keys():
		var g: Dictionary = goods[good_id]
		if bool(g.get("consumer", false)):
			for key in ["base_price", "demand_per_1000_per_min", "wealth_demand_exp", "importance"]:
				if not _is_number(g.get(key, null)):
					return _fail("good '%s' needs numeric '%s'" % [good_id, key])

	for type_id in buildings.keys():
		var b: Dictionary = buildings[type_id]
		for key in ["cost", "upkeep_per_min", "storage", "height"]:
			if not _is_number(b.get(key, null)):
				return _fail("building '%s' needs numeric '%s'" % [type_id, key])
		if b.has("recipe"):
			var r: Dictionary = b["recipe"]
			if not _is_number(r.get("cycle_sec", null)) or float(r["cycle_sec"]) <= 0.0:
				return _fail("building '%s' recipe needs positive cycle_sec" % type_id)
			for side in ["inputs", "outputs"]:
				for good_id in (r.get(side, {}) as Dictionary).keys():
					if not goods.has(good_id):
						return _fail("building '%s' uses unknown good '%s'" % [type_id, good_id])
		for good_id in b.get("sells", []):
			if not goods.has(good_id) or not bool(goods[good_id].get("consumer", false)):
				return _fail("building '%s' sells non-consumer good '%s'" % [type_id, good_id])
			if bool(goods[good_id].get("illegal", false)) and str(b.get("layer", "")) != "basement":
				return _fail("building '%s' sells illegal '%s' but is not a basement" % [type_id, good_id])
		for good_id in b.get("stores", []):
			if not goods.has(good_id):
				return _fail("building '%s' stores unknown good '%s'" % [type_id, good_id])
		for h in b.get("front", []):
			if not buildings.has(str(h)) or str((buildings[str(h)] as Dictionary).get("layer", "")) == "basement":
				return _fail("basement '%s' has a bad front '%s'" % [type_id, str(h)])
		var unlock: Variant = b.get("unlock_tier", 1)
		if not _is_number(unlock) or int(unlock) < 1:
			return _fail("building '%s' needs unlock_tier >= 1" % type_id)

	if tiers.is_empty():
		return _fail("population.json must list tiers")
	for key in REQUIRED_POPULATION_KEYS:
		if not _is_number(population.get(key, null)):
			return _fail("population.json needs numeric '%s'" % key)
	for t_var in tiers:
		var t: Dictionary = t_var
		for key in ["wealth", "pop_factor", "land_factor"]:
			if not _is_number(t.get(key, null)) or float(t[key]) <= 0.0:
				return _fail("tier '%s' needs positive '%s'" % [str(t.get("name", "?")), key])
		for side in ["basic", "luxury"]:
			for good_id in t.get(side, []):
				if not goods.has(str(good_id)) or not bool((goods[str(good_id)] as Dictionary).get("consumer", false)):
					return _fail("tier '%s' needs unknown consumer good '%s'" % [str(t.get("name", "?")), str(good_id)])

	if not _is_number(city.get("seed", null)) or (city.get("size", []) as Array).size() != 2:
		return _fail("city_map.json needs numeric 'seed' and 'size' [w, h]")
	var types: Dictionary = city.get("district_types", {})
	var districts: Array = city.get("districts", [])
	if districts.is_empty():
		return _fail("city_map.json must list districts")
	for d in districts:
		if not types.has(str((d as Dictionary).get("type", ""))) or ((d as Dictionary).get("at", []) as Array).size() != 2:
			return _fail("bad district in city_map.json (needs known 'type' and 'at' [x, y]): " + str(d))
	for type_id in types.keys():
		var dt: Dictionary = types[type_id]
		var start_t: int = int(dt.get("start_tier", 1))
		var max_t: int = int(dt.get("max_tier", 1))
		if start_t < 1 or max_t < start_t or max_t > tiers.size():
			return _fail("district type '%s' needs 1 <= start_tier <= max_tier <= %d" % [type_id, tiers.size()])
	for type_id in buildings.keys():
		var fp: Array = (buildings[type_id] as Dictionary).get("size", [1, 1])
		if fp.size() != 2 or int(fp[0]) < 1 or int(fp[1]) < 1:
			return _fail("building '%s' needs 'size' [w, d] >= 1" % type_id)
	if not buildings.has("hq"):
		return _fail("buildings.json must define 'hq'")
	return true


func _validate_regions() -> bool:
	for key in ["start_money", "start_trucks", "road_cost", "bridge_cost", "tunnel_cost", "tunnel_bricks", "road_max_per_command", "workforce_per_resident",
			"min_fill", "residents_per_sec", "tax_floor", "riot_below", "riot_grace_sec", "satisfaction_window_sec", "upgrade_satisfaction", "upgrade_fill"]:
		if not _is_number(regions.get(key, null)) or float(regions[key]) < 0.0:
			return _fail("regions.json needs non-negative '%s'" % key)
	if region_tiers.is_empty():
		return _fail("regions.json must list tiers")
	var services: Array[String] = []
	for type_id in buildings.keys():
		var b: Dictionary = buildings[type_id]
		for key in ["cost", "upkeep_per_min", "storage", "height"]:
			if not _is_number(b.get(key, null)):
				return _fail("building '%s' needs numeric '%s'" % [type_id, key])
		for good_id in (b.get("materials", {}) as Dictionary).keys():
			if not goods.has(good_id):
				return _fail("building '%s' needs unknown material '%s'" % [type_id, good_id])
		for side in ["inputs", "outputs"]:
			for good_id2 in ((b.get("recipe", {}) as Dictionary).get(side, {}) as Dictionary).keys():
				if not goods.has(good_id2):
					return _fail("building '%s' uses unknown good '%s'" % [type_id, good_id2])
		if b.has("service"):
			services.append(str((b["service"] as Dictionary).get("need", "")))
		if b.has("deposit") and not (regions.get("deposits", {}) as Dictionary).has(str(b["deposit"])):
			return _fail("building '%s' needs unknown deposit '%s'" % [type_id, str(b["deposit"])])
		if int(b.get("workforce", 0)) < 0 or int(b.get("workforce", 0)) >= region_tiers.size():
			return _fail("building '%s' has a bad workforce tier" % type_id)
	if not buildings.has("town_hall") or not buildings.has("house"):
		return _fail("region_buildings.json must define 'town_hall' and 'house'")
	for t_var in region_tiers:
		var t: Dictionary = t_var
		if not _is_number(t.get("capacity", null)) or not _is_number(t.get("tax", null)):
			return _fail("region tier '%s' needs numeric capacity and tax" % str(t.get("name", "?")))
		for good_id in (t.get("goods", {}) as Dictionary).keys():
			if not goods.has(good_id):
				return _fail("region tier '%s' needs unknown good '%s'" % [str(t.get("name", "?")), good_id])
		for need in t.get("services", []):
			if not services.has(str(need)):
				return _fail("region tier '%s' needs service '%s' that no building gives" % [str(t.get("name", "?")), str(need)])
		for good_id2 in (t.get("upgrade", {}) as Dictionary).keys():
			if not goods.has(good_id2):
				return _fail("region tier upgrade needs unknown good '%s'" % good_id2)
	if (regions.get("town_hall_levels", []) as Array).is_empty():
		return _fail("regions.json must list town_hall_levels")
	if (city.get("size", []) as Array).size() != 2 or not _is_number(city.get("seed", null)):
		return _fail("world_map.json needs 'size' [w, h] and 'seed'")
	if not (city.get("district_types", {}) as Dictionary).has("region"):
		return _fail("world_map.json needs the district type 'region'")
	var count: Array = city.get("region_count", [])
	if count.size() != 2 or int(count[0]) < 4 or int(count[1]) < int(count[0]):
		return _fail("world_map.json needs 'region_count' [from, to], at least 4")
	if (city.get("region_names", []) as Array).size() < int(count[1]):
		return _fail("world_map.json needs at least %d region_names" % int(count[1]))
	for g_var in city.get("resource_groups", []):
		var group: Array = g_var
		if group.size() != 2:
			return _fail("a resource group in world_map.json must list two kinds: " + str(group))
		for kind in group:
			if not (regions.get("deposits", {}) as Dictionary).has(str(kind)) and not (regions.get("resources", {}) as Dictionary).has(str(kind)):
				return _fail("world_map.json uses unknown resource '%s'" % str(kind))
	return true


func is_regions() -> bool:
	return mode == MODE_REGIONS


func reg_f(key: String) -> float:
	return float(regions[key])


func reg_i(key: String) -> int:
	return roundi(float(regions[key]))


func region_tier(index: int) -> Dictionary:
	return region_tiers[clampi(index, 0, region_tiers.size() - 1)]


func region_tier_count() -> int:
	return region_tiers.size()


func reg_dict(key: String) -> Dictionary:
	return regions.get(key, {})


# Underground rooms a player may dig out in this mode («Регионы» offers only its MVP set).
func under_rooms() -> Array[String]:
	var out: Array[String] = []
	if is_regions() and regions.has("underground_rooms"):
		for t in regions["underground_rooms"]:
			if is_basement(str(t)):
				out.append(str(t))
		return out
	out.append_array(basement_types)
	return out


# Town hall level (1-based) -> {r_in, r_out, minis, upgrade, need_tier, need_houses}.
func hall_level(level: int) -> Dictionary:
	var levels: Array = regions.get("town_hall_levels", [])
	return levels[clampi(level - 1, 0, levels.size() - 1)]


func hall_level_count() -> int:
	return (regions.get("town_hall_levels", []) as Array).size()


func materials_of(type_id: String) -> Dictionary:
	return building_def(type_id).get("materials", {})


func _index_goods_and_buildings() -> void:
	consumer_goods.clear()
	illegal_goods.clear()
	basement_types.clear()
	for good_id in goods.keys():
		if bool(goods[good_id].get("consumer", false)):
			consumer_goods.append(str(good_id))
		if bool(goods[good_id].get("illegal", false)):
			illegal_goods.append(str(good_id))
	for type_id in buildings.keys():
		var b: Dictionary = buildings[type_id]
		if str(b.get("layer", "")) == "basement":
			basement_types.append(str(type_id))
		var inputs: Dictionary = (b.get("recipe", {}) as Dictionary).get("inputs", {})
		var outputs: Dictionary = (b.get("recipe", {}) as Dictionary).get("outputs", {})
		var sells: Array = b.get("sells", [])
		var requests: Array[String] = []
		var offers: Array[String] = []
		var accepts: Array[String] = []
		if bool(b.get("storage_all", false)): # a legal warehouse never keeps contraband
			for good_id in goods.keys():
				if not illegal_goods.has(str(good_id)):
					offers.append(str(good_id))
					accepts.append(str(good_id))
		elif b.has("stores"): # a hidden stash keeps only what it lists
			for good_id in b["stores"]:
				offers.append(str(good_id))
				accepts.append(str(good_id))
		else:
			for good_id in inputs.keys():
				requests.append(str(good_id))
			for good_id in sells:
				if not outputs.has(good_id) and not requests.has(str(good_id)):
					requests.append(str(good_id))
			for good_id in outputs.keys():
				if not sells.has(good_id):
					offers.append(str(good_id))
			for good_id in requests:
				accepts.append(good_id)
			for good_id in outputs.keys():
				if not accepts.has(str(good_id)):
					accepts.append(str(good_id))
		_requests[type_id] = requests
		_offers[type_id] = offers
		_accepts[type_id] = accepts


# ---------------------------------------------------------------- accessors

func bal_i(key: String) -> int:
	return roundi(float(balance[key]))


func bal_f(key: String) -> float:
	return float(balance[key])


func per_min_to_per_tick(per_min: float) -> float:
	return per_min / (60.0 * float(tick_rate))


func seconds_to_ticks(seconds: float) -> int:
	return maxi(1, roundi(seconds * float(tick_rate)))


func building_def(type_id: String) -> Dictionary:
	return buildings.get(type_id, {})


func is_storage(type_id: String) -> bool:
	return bool(building_def(type_id).get("storage_all", false)) or building_def(type_id).has("stores")


func requests_of(type_id: String) -> Array[String]:
	return _requests.get(type_id, [] as Array[String])


func offers_of(type_id: String) -> Array[String]:
	return _offers.get(type_id, [] as Array[String])


func accepts_good(type_id: String, good_id: String) -> bool:
	return (_accepts.get(type_id, []) as Array).has(good_id)


func storage_of(type_id: String) -> int:
	return roundi(float(building_def(type_id).get("storage", 0)))


func district_type(type_id: String) -> Dictionary:
	return (city.get("district_types", {}) as Dictionary).get(type_id, {})


# Footprint in tiles: x = width along the front (street side), y = depth.
func building_size(type_id: String) -> Vector2i:
	var fp: Array = building_def(type_id).get("size", [1, 1])
	return Vector2i(int(fp[0]), int(fp[1]))


func workers_of(type_id: String) -> int:
	return int(building_def(type_id).get("workers", 0))


# Demand multiplier of a consumer good at a time of day ("dawn" | "day" | "dusk" | "night").
func demand_factor(good: String, phase: String) -> float:
	return float(((goods.get(good, {}) as Dictionary).get("demand_by_phase", {}) as Dictionary).get(phase, 1.0))


func is_illegal(good: String) -> bool:
	return illegal_goods.has(good)


func is_basement(type_id: String) -> bool:
	return str(building_def(type_id).get("layer", "")) == "basement"


# Surface building types a basement's door may open through ('front'); empty = no door needed.
func front_of(type_id: String) -> Array[String]:
	var out: Array[String] = []
	for t in building_def(type_id).get("front", []):
		out.append(str(t))
	return out


# Resident tier (1 = Рабочие) a player must sell to before this building can be built.
func unlock_tier(type_id: String) -> int:
	return int(building_def(type_id).get("unlock_tier", 1))


func pop_f(key: String) -> float:
	return float(population[key])


func tier_count() -> int:
	return tiers.size()


func tier(index: int) -> Dictionary:
	return tiers[clampi(index, 0, tiers.size() - 1)]


func tier_basic(index: int) -> Array[String]:
	var out: Array[String] = []
	for g in tier(index).get("basic", []):
		out.append(str(g))
	return out


func tier_luxury(index: int) -> Array[String]:
	var out: Array[String] = []
	for g in tier(index).get("luxury", []):
		out.append(str(g))
	return out
