extends RefCounted
# Whole simulation state of one match. Pure data + small helpers, no scene tree.
# Load with preload("res://src/sim/world_state.gd") as WorldStateScript.

const GameDataScript = preload("res://src/sim/game_data.gd")
const CityMapScript = preload("res://src/sim/city_map.gd")

const STAT_CATEGORIES: Array[String] = ["sales", "upkeep", "construction", "wages", "dirty", "laundered"]
const STAT_WINDOW_SEC: int = 60

# Investigation stages (per player per district).
const CASE_NONE: int = 0
const CASE_RUMORS: int = 1
const CASE_CHECK: int = 2
const CASE_SEARCH: int = 3


class PlayerState:
	extends RefCounted
	var player_id: int = 0
	var active: bool = false
	var money: int = 0
	var dirty: int = 0 # cash from basements: bribes and basements only, until laundered
	var upkeep_debt: float = 0.0 # fractional upkeep not yet charged
	var wage_debt: float = 0.0 # fractional wages not yet paid
	var hq_id: int = -1
	var stats: Dictionary = {} # category -> PackedFloat64Array(60), per-second buckets
	var events: Array[Dictionary] = []
	var event_seq: int = 0


class BuildingState:
	extends RefCounted
	var id: int = 0
	var type_id: String = ""
	var owner: int = -1
	var tile: Vector2i = Vector2i.ZERO # top-left tile of the footprint
	var size: Vector2i = Vector2i.ONE # footprint in tiles, already rotated
	var rot: int = 0 # front faces CityMap.DIRS[rot]
	var access: Vector2i = Vector2i.ZERO
	var district: int = 0
	var stock: Dictionary = {} # good -> int
	var reserved_in: Dictionary = {} # good -> int, promised by trucks on the way
	var reserved_out: Dictionary = {} # good -> int, promised to trucks on the way
	var running: bool = false
	var progress: float = 0.0 # ticks of work done this cycle; understaffed buildings add less than 1 per tick
	var staff: int = 0 # workers hired this second
	var wage_per_min: float = 0.0
	var labor_sources: Array[int] = [] # districts within commute range, nearest first
	var paused: bool = false
	var status: String = "ok"
	var status_good: String = ""
	var logistics_issue: String = ""
	var issue_good: String = ""
	var sale_accum: Dictionary = {} # good -> float
	var last_sale_tick: int = 0
	var sold_total: int = 0
	# Two layers: a basement is its own building that shares the host's footprint and street door.
	var host_id: int = -1 # basement: the legal building above it
	var basement_id: int = -1 # legal building: what hides below, -1 none
	var sealed_until: int = 0 # tick: closed by the police after a raid
	# Laundering (legal shops): 0 off, 1 within the plausible limit, 2 over it.
	var launder: int = 0
	var revenue_sec: float = 0.0 # legal takings this second
	var revenue_rate: float = 0.0 # smoothed legal takings per minute
	var launder_acc: float = 0.0 # fractional dollars not yet laundered
	var launder_rate: float = 0.0 # dollars per minute laundered right now (for the panel)
	var launder_limit: float = 0.0 # plausible dollars per minute

	func stock_of(good: String) -> int:
		return int(stock.get(good, 0))

	func available(good: String) -> int:
		return int(stock.get(good, 0)) - int(reserved_out.get(good, 0))

	func is_basement() -> bool:
		return host_id >= 0


class TruckState:
	extends RefCounted
	var id: int = 0
	var owner: int = -1
	var tile: Vector2i = Vector2i.ZERO
	var pos: Vector2 = Vector2.ZERO
	var path: Array[Vector2i] = []
	var path_index: int = 0
	var seg_progress: float = 0.0
	var phase: String = "" # "" idle, "to_source", "to_dest"
	var source_id: int = -1
	var dest_id: int = -1
	var good: String = ""
	var amount: int = 0 # reserved amount for this job
	var cargo: int = 0 # actually loaded

	func is_idle() -> bool:
		return phase == ""


class DistrictState:
	extends RefCounted
	var index: int = 0
	var type_id: String = ""
	var name: String = ""
	var pop: float = 0.0
	var base_pop: float = 0.0
	var wealth: float = 1.0
	var land_price: int = 0
	var demand_acc: Dictionary = {} # good -> decayed demand
	var supply_acc: Dictionary = {} # good -> decayed sold units
	var wage: float = 0.0 # per worker per minute
	var labor: int = 0 # people able to work
	var employed: int = 0
	var jobs: PackedInt32Array = PackedInt32Array() # player -> workers from here
	var sales_acc: PackedFloat32Array = PackedFloat32Array() # player -> decayed units sold here
	var influence: PackedFloat32Array = PackedFloat32Array() # player -> 0..100
	var controller: int = -1 # player holding the district, -1 nobody
	# Residents' tier (0 = Рабочие): grows when basic needs are met, see population.gd.
	var tier: int = 0
	var start_tier: int = 0
	var max_tier: int = 0
	var tier_progress: float = 0.0 # -1..1: towards falling back / growing up
	var police: float = 1.0
	# The underworld, per player: heat 0..100 and the police case it drives.
	var heat: PackedFloat32Array = PackedFloat32Array()
	var case_stage: PackedInt32Array = PackedInt32Array()
	var case_timer: PackedInt32Array = PackedInt32Array() # seconds left for a check or a search
	var case_target: PackedInt32Array = PackedInt32Array() # building id the inspector / warrant is about

	func satisfaction(good: String) -> float:
		var d: float = float(demand_acc.get(good, 0.0))
		if d <= 0.000001:
			return 1.0
		return clampf(float(supply_acc.get(good, 0.0)) / d, 0.0, 1.0)


var data: GameDataScript = null
var map: CityMapScript = null
var tick_number: int = 0
var players: Array[PlayerState] = []
var buildings: Dictionary = {} # id -> BuildingState (insertion ordered = deterministic)
var tile_to_building: Dictionary = {} # Vector2i -> id (street layer only; basements hide under their host)
var trucks: Dictionary = {} # id -> TruckState
var districts: Array[DistrictState] = []
var _next_id: int = 1
var _stat_second: int = -1


func initialize() -> bool:
	data = GameDataScript.new()
	if not data.load_all():
		return false
	map = CityMapScript.new()
	if not map.setup(data.city):
		return false

	tick_number = 0
	_next_id = 1
	_stat_second = -1
	buildings.clear()
	tile_to_building.clear()
	trucks.clear()

	players.clear()
	for i in range(map.start_tiles.size()):
		var p: PlayerState = PlayerState.new()
		p.player_id = i
		for cat in STAT_CATEGORIES:
			var buckets: PackedFloat64Array = PackedFloat64Array()
			buckets.resize(STAT_WINDOW_SEC)
			p.stats[cat] = buckets
		players.append(p)

	districts.clear()
	for i in range(map.district_count()):
		var d: DistrictState = DistrictState.new()
		d.index = i
		d.type_id = map.district_types[i]
		d.name = map.district_names[i]
		var t: Dictionary = data.district_type(d.type_id)
		d.start_tier = int(t.get("start_tier", 1)) - 1
		d.max_tier = int(t.get("max_tier", 1)) - 1
		d.tier = d.start_tier
		d.police = float(t.get("police", 1.0))
		d.wage = float(t.get("wage", 3.0))
		apply_tier(d)
		d.pop = d.base_pop
		d.jobs.resize(players.size())
		d.sales_acc.resize(players.size())
		d.influence.resize(players.size())
		d.heat.resize(players.size())
		d.case_stage.resize(players.size())
		d.case_timer.resize(players.size())
		d.case_target.resize(players.size())
		d.case_target.fill(-1)
		districts.append(d)
	return true


# Population, wealth and land price follow the residents' tier (the type's numbers are for its start tier).
func apply_tier(d: DistrictState) -> void:
	var t: Dictionary = data.district_type(d.type_id)
	var now: Dictionary = data.tier(d.tier)
	var start: Dictionary = data.tier(d.start_tier)
	d.base_pop = float(t["base_pop"]) * float(now["pop_factor"]) / float(start["pop_factor"])
	d.wealth = float(t["wealth"]) * float(now["wealth"])
	d.land_price = roundi(float(t["land_price"]) * float(now["land_factor"]) / float(start["land_factor"]))


# Goods the residents buy right now: basic needs of their tier, then luxuries.
func district_needs(d: DistrictState) -> Array[String]:
	var out: Array[String] = data.tier_basic(d.tier)
	for g in data.tier_luxury(d.tier):
		if not out.has(g):
			out.append(g)
	return out


func max_players() -> int:
	return players.size()


func is_valid_player(pid: int) -> bool:
	return pid >= 0 and pid < players.size() and players[pid].active


# Brings a slot into the match: money, HQ and starter trucks.
func activate_player(pid: int) -> bool:
	if pid < 0 or pid >= players.size():
		return false
	var p: PlayerState = players[pid]
	if p.active:
		return true
	var site: Dictionary = find_site("hq", map.start_tiles[pid], false)
	if site.is_empty():
		return false
	p.active = true
	p.money = data.bal_i("start_money")
	var hq: BuildingState = add_building(pid, "hq", Vector2i(int(site["x"]), int(site["y"])), int(site["rot"]))
	p.hq_id = hq.id
	for _i in range(data.bal_i("start_trucks")):
		add_truck(pid)
	return true


func new_id() -> int:
	var id: int = _next_id
	_next_id += 1
	return id


# "" if `type_id` fits at `anchor` with rotation `rot`: dry land, free, facing a street, right district.
func placement_block_reason(type_id: String, anchor: Vector2i, rot: int, check_district: bool = true) -> String:
	if rot < 0 or rot > 3 or not map.in_bounds(anchor):
		return "здесь нельзя строить"
	var rect: Rect2i = map.footprint(anchor, data.building_size(type_id), rot)
	var ground: String = map.footprint_block_reason(rect, rot)
	if ground != "":
		return ground
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			if tile_to_building.has(Vector2i(x, y)):
				return "участок занят"
	if check_district:
		var d: int = map.district_at(anchor)
		var allowed: Array = data.building_def(type_id).get("allowed_district_types", [])
		if d < 0 or not allowed.has(map.district_types[d]):
			var dname: String = str(data.district_type(map.district_types[d]).get("name", "")) if d >= 0 else ""
			return "нельзя строить в районе «%s»" % dname
	return ""


# First rotation that fits at `anchor`, or -1.
func auto_rotation(type_id: String, anchor: Vector2i, check_district: bool = true) -> int:
	for rot in range(4):
		if placement_block_reason(type_id, anchor, rot, check_district) == "":
			return rot
	return -1


# Nearest place to `near` where the building fits: {x, y, rot} or {} if none.
func find_site(type_id: String, near: Vector2i, check_district: bool = true, max_radius: int = 64) -> Dictionary:
	for r in range(max_radius):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				var t: Vector2i = near + Vector2i(dx, dy)
				var rot: int = auto_rotation(type_id, t, check_district)
				if rot >= 0:
					return {"x": t.x, "y": t.y, "rot": rot}
	return {}


func add_building(owner: int, type_id: String, anchor: Vector2i, rot: int) -> BuildingState:
	var rect: Rect2i = map.footprint(anchor, data.building_size(type_id), rot)
	var b: BuildingState = BuildingState.new()
	b.id = new_id()
	b.type_id = type_id
	b.owner = owner
	b.tile = rect.position
	b.size = rect.size
	b.rot = rot
	b.access = map.front_access(rect, rot)
	b.district = maxi(0, map.district_at(anchor))
	b.last_sale_tick = tick_number
	b.labor_sources = _labor_sources(rect)
	buildings[b.id] = b
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			tile_to_building[Vector2i(x, y)] = b.id
	return b


func remove_building(id: int) -> void:
	if not buildings.has(id):
		return
	var b: BuildingState = buildings[id]
	if b.is_basement():
		var host: BuildingState = building(b.host_id)
		if host != null:
			host.basement_id = -1
		buildings.erase(id)
		return
	if b.basement_id >= 0: # the cellar goes with the house
		remove_building(b.basement_id)
	for y in range(b.tile.y, b.tile.y + b.size.y):
		for x in range(b.tile.x, b.tile.x + b.size.x):
			tile_to_building.erase(Vector2i(x, y))
	buildings.erase(id)


# A hidden basement under `host`: same footprint and street door, its own stock, crew and recipe.
func add_basement(host: BuildingState, type_id: String) -> BuildingState:
	var b: BuildingState = BuildingState.new()
	b.id = new_id()
	b.type_id = type_id
	b.owner = host.owner
	b.tile = host.tile
	b.size = host.size
	b.rot = host.rot
	b.access = host.access
	b.district = host.district
	b.host_id = host.id
	b.last_sale_tick = tick_number
	b.labor_sources = host.labor_sources.duplicate()
	buildings[b.id] = b
	host.basement_id = b.id
	return b


func is_sealed(b: BuildingState) -> bool:
	return b.sealed_until > tick_number


func building(id: int) -> BuildingState:
	return buildings.get(id, null)


func building_at(tile: Vector2i) -> BuildingState:
	if not tile_to_building.has(tile):
		return null
	return buildings.get(int(tile_to_building[tile]), null)


func add_truck(owner: int) -> TruckState:
	var t: TruckState = TruckState.new()
	t.id = new_id()
	t.owner = owner
	var hq: BuildingState = building(players[owner].hq_id)
	t.tile = hq.access if hq != null else map.start_tiles[owner]
	t.pos = Vector2(t.tile)
	trucks[t.id] = t
	return t


func trucks_of(pid: int) -> int:
	var n: int = 0
	for t_var in trucks.values():
		if (t_var as TruckState).owner == pid:
			n += 1
	return n


func free_space(b: BuildingState, good: String) -> int:
	if not data.accepts_good(b.type_id, good):
		return 0
	return data.storage_of(b.type_id) - b.stock_of(good) - int(b.reserved_in.get(good, 0))


func push_event(pid: int, kind: String, params: Dictionary) -> void:
	if pid < 0 or pid >= players.size():
		return
	var p: PlayerState = players[pid]
	p.event_seq += 1
	p.events.append({"seq": p.event_seq, "tick": tick_number, "kind": kind, "params": params})
	while p.events.size() > data.bal_i("max_events"):
		p.events.pop_front()


func add_stat(pid: int, category: String, amount: float) -> void:
	if pid < 0 or pid >= players.size():
		return
	var buckets: PackedFloat64Array = players[pid].stats[category]
	var idx: int = current_second() % STAT_WINDOW_SEC
	buckets[idx] += amount
	players[pid].stats[category] = buckets


func stat_last_minute(pid: int, category: String) -> float:
	var total: float = 0.0
	for v in (players[pid].stats[category] as PackedFloat64Array):
		total += v
	return total


func current_second() -> int:
	return floori(float(tick_number) / float(data.tick_rate))


# Clears the bucket of a new second so the window always covers the last 60 s.
func roll_stat_window() -> void:
	var sec: int = current_second()
	if sec == _stat_second:
		return
	_stat_second = sec
	var idx: int = sec % STAT_WINDOW_SEC
	for p in players:
		for cat in STAT_CATEGORIES:
			var buckets: PackedFloat64Array = p.stats[cat]
			buckets[idx] = 0.0
			p.stats[cat] = buckets


# Districts whose people can reach a building: centre within commute range, nearest first.
func _labor_sources(rect: Rect2i) -> Array[int]:
	var here: Vector2i = rect.position + rect.size / 2
	var limit: int = data.bal_i("commute_tiles")
	var pairs: Array = []
	for i in range(map.district_count()):
		var d: int = map.road_distance(here, map.district_centers[i])
		if d <= limit or i == map.district_at(here):
			pairs.append([d, i])
	pairs.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) < int(b[0]) or (int(a[0]) == int(b[0]) and int(a[1]) < int(b[1])))
	var out: Array[int] = []
	for p in pairs:
		out.append(int(p[1]))
	return out


# ---------------------------------------------------------------- clock

func sim_seconds() -> float:
	return float(tick_number) / float(data.tick_rate)


func _clock_raw() -> float:
	return data.bal_f("start_hour") + sim_seconds() / (data.bal_f("day_length_min") * 60.0) * 24.0


# Hour of day 0..24 (float).
func clock_hour() -> float:
	return fposmod(_clock_raw(), 24.0)


func day_number() -> int:
	return floori(_clock_raw() / 24.0) + 1


# "dawn" | "day" | "dusk" | "night", from balance.json day_phases.
func day_phase() -> String:
	var h: float = clock_hour()
	var phases: Dictionary = data.balance.get("day_phases", {})
	for name in phases.keys():
		var r: Array = phases[name]
		var a: float = float(r[0])
		var b: float = float(r[1])
		if (a < b and h >= a and h < b) or (a > b and (h >= a or h < b)):
			return str(name)
	return "day"


func day_ticks() -> int:
	return roundi(data.bal_f("day_length_min") * 60.0 * float(data.tick_rate))
