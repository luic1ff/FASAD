extends RefCounted
# Whole simulation state of one match. Pure data + small helpers, no scene tree.
# Load with preload("res://src/sim/world_state.gd") as WorldStateScript.

const Trader = preload("res://src/sim/trader.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")
const CityMapScript = preload("res://src/sim/city_map.gd")
const MatchOptions = preload("res://src/sim/match_options.gd")

const STAT_CATEGORIES: Array[String] = ["sales", "upkeep", "construction", "wages", "dirty", "laundered", "taxes", "trade", "imports"]
const STAT_WINDOW_SEC: int = 60

# Investigation stages (per player per district).
const CASE_NONE: int = 0
const CASE_RUMORS: int = 1
const CASE_CHECK: int = 2
const CASE_SEARCH: int = 3 # the warrant: the judge signs, then the raid
const CASE_WATCH: int = 4 # a detective tails one of your street buildings and writes down what he sees


class PlayerState:
	extends RefCounted
	var player_id: int = 0
	var active: bool = false
	var money: int = 0
	var dirty: int = 0 # cash from basements: bribes and basements only, until laundered
	var road_plans: Dictionary = {} # «Регионы»: tiles of roads drawn on paper (Vector2i -> true), seen only by their owner
	var upkeep_debt: float = 0.0 # fractional upkeep not yet charged
	var wage_debt: float = 0.0 # fractional wages not yet paid
	var hq_id: int = -1
	var stats: Dictionary = {} # category -> PackedFloat64Array(60), per-second buckets
	var events: Array[Dictionary] = []
	var event_seq: int = 0
	# «Регионы»: hq_id is the town hall (-1 until the town is founded); hands per resident tier.
	var workforce: PackedInt32Array = PackedInt32Array()
	var workforce_used: PackedInt32Array = PackedInt32Array()
	var tax_debt: float = 0.0
	var riot_event_tick: int = -100000
	# «Регионы» MVP: trade routes (routes.gd), the next tick a crate
	# may be planted, and whether this player reached the match goal.
	var routes: Array[Dictionary] = []
	var crate_ready_tick: int = 0
	var goal_done: bool = false
	var stats_history: Array[Dictionary] = [] # one sample a minute for the statistics charts (RegionsStats)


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
	# Two layers: an underground room sits on its owner's dug tiles; goods reach it through tunnels
	# and hatches (your surface buildings above the same tunnel network).
	var under: bool = false
	var net: int = -1 # tunnel network: rooms in it, or the network a surface building opens into
	var sealed_until: int = 0 # tick: closed by the police after a raid
	# Laundering (legal shops): 0 off, 1 within the plausible limit, 2 over it.
	var launder: int = 0
	var revenue_sec: float = 0.0 # legal takings this second
	var revenue_rate: float = 0.0 # smoothed legal takings per minute
	var launder_acc: float = 0.0 # fractional dollars not yet laundered
	var launder_rate: float = 0.0 # dollars per minute laundered right now (for the panel)
	var launder_limit: float = 0.0 # plausible dollars per minute
	# «Регионы»: town hall level; a house's resident tier, people and how well its needs are met.
	var level: int = 1
	var tier: int = 0
	var residents: float = 0.0
	var happiness: float = 0.0
	var needs: Dictionary = {} # need (good or service) -> 0..1
	var riot: bool = false
	var covered: bool = false # a working market reaches the house
	# «Регионы» planning mode: a blueprint stands on the map but does nothing until it is built.
	var blueprint: bool = false
	# «Регионы» MVP: a trade post's orders (good -> units to keep in your storehouses); a store's fractional sales.
	var trade: Dictionary = {}
	var pool: int = -1 # «Регионы» storehouse: id of the hall whose stock it shares (regions.gd), -1 = cut off
	var trade_buy: Dictionary = {} # trade post: good -> keep your storehouses in this region topped up to this
	var store_acc: float = 0.0
	var work_load: float = 0.0 # «Регионы» statistics: smoothed share of the time a workshop works, 0..1
	var tax_per_min: float = 0.0 # what a house pays now

	func stock_of(good: String) -> int:
		return int(stock.get(good, 0))

	func available(good: String) -> int:
		return int(stock.get(good, 0)) - int(reserved_out.get(good, 0))

	func is_basement() -> bool:
		return under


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
	var manual: bool = false # driven by the player (trader.gd): the dispatcher leaves it alone
	var slots: Array = [] # manual: two of [good, units]
	var route: int = -1 # id of the trade route it works on (routes.gd)
	var route_stop: int = 0 # the stop it is at or going to
	var route_wait: int = 0 # seconds spent at the stop
	var route_issue: String = "" # why it stands: "no_road", "gone", "loading", "empty", "paused"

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
	var heat_src: Array[Dictionary] = [] # player -> {source: heat added, decaying}: where the heat comes from
	var evidence: PackedFloat32Array = PackedFloat32Array() # player -> 0..100: what the case can prove
	var case_file: Array[Dictionary] = [] # player -> {room building id: true}: rooms the police can point at
	var case_lawyer: PackedInt32Array = PackedInt32Array() # player -> lawyer delays used on this warrant

	func satisfaction(good: String) -> float:
		var d: float = float(demand_acc.get(good, 0.0))
		if d <= 0.000001:
			return 1.0
		return clampf(float(supply_acc.get(good, 0.0)) / d, 0.0, 1.0)


var data: GameDataScript = null
var map: CityMapScript = null
var mode: String = GameDataScript.MODE_CITY
# «Регионы»: goods flowing from storehouses to houses, key "pid|region|good" -> PackedFloat64Array [acc, supplied, demanded].
var pool: Dictionary = {}
# «Регионы»: the neutral trader's price factor per good, shared by all players; the first player to reach the goal.
var market: Dictionary = {}
var winner: int = -1
var bots: Dictionary = {} # «Регионы»: slot -> character of the computer player in it (bot_regions.gd)
var options: Dictionary = {} # «Регионы»: match settings this world was made with (match_options.gd)
var sales_log: Array = [] # «Регионы»: last minute of clean sales and purchases [second, player, building, "store"|"trade"|"buy", good, price]
var _dug_cache: Dictionary = {} # pid -> [dig_version, Array]
var tick_number: int = 0
var players: Array[PlayerState] = []
var buildings: Dictionary = {} # id -> BuildingState (insertion ordered = deterministic)
var tile_to_building: Dictionary = {} # Vector2i -> id (street layer)
var under_to_building: Dictionary = {} # Vector2i -> id (underground rooms)
var under_owner: PackedInt32Array = PackedInt32Array() # tile index -> player who dug it, -1 rock
var under_net: PackedInt32Array = PackedInt32Array() # tile index -> network id, -1 rock
var net_hatches: Dictionary = {} # network id -> Array[int] surface building ids above it
var nets_dirty: bool = true
var dig_version: int = 0
var trucks: Dictionary = {} # id -> TruckState
var districts: Array[DistrictState] = []
var _next_id: int = 1
var _stat_second: int = -1


# world_seed: the «Регионы» map of this match; 0 = the fixed one from data/world_map.json (tests).
func initialize(game_mode: String = GameDataScript.MODE_CITY, world_seed: int = 0, match_options: Dictionary = {}) -> bool:
	mode = game_mode
	data = GameDataScript.new()
	if not data.load_all(game_mode):
		return false
	map = CityMapScript.new()
	if is_regions():
		options = MatchOptions.clean(data.regions, match_options)
		MatchOptions.apply(data.regions, data.city, options)
		if world_seed != 0:
			data.city["seed"] = world_seed
		if not map.setup_regions(data.city, (data.regions.get("deposits", {}) as Dictionary).keys()):
			return false
	elif not map.setup(data.city):
		return false
	pool.clear()
	_dug_cache.clear()
	market.clear()
	sales_log.clear()
	winner = -1
	if is_regions():
		var trader: Dictionary = data.reg_dict("trader")
		map.traders = Trader.place(map, clampi(roundi(float(map.district_count()) / 3.0), 2, 4))
		for g in (trader.get("goods", {}) as Dictionary).keys():
			market[str(g)] = float(trader.get("start", 1.0))

	tick_number = 0
	_next_id = 1
	_stat_second = -1
	buildings.clear()
	tile_to_building.clear()
	under_to_building.clear()
	under_owner.resize(map.width * map.height)
	under_owner.fill(-1)
	under_net.resize(map.width * map.height)
	under_net.fill(-1)
	net_hatches.clear()
	nets_dirty = true
	dig_version = 0
	trucks.clear()

	players.clear()
	for i in range(map.start_tiles.size()):
		var p: PlayerState = PlayerState.new()
		p.player_id = i
		for cat in STAT_CATEGORIES:
			var buckets: PackedFloat64Array = PackedFloat64Array()
			buckets.resize(STAT_WINDOW_SEC)
			p.stats[cat] = buckets
		p.workforce.resize(maxi(1, data.region_tier_count()))
		p.workforce_used.resize(maxi(1, data.region_tier_count()))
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
		d.evidence.resize(players.size())
		d.case_lawyer.resize(players.size())
		for _p in range(players.size()):
			d.heat_src.append({})
			d.case_file.append({})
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


func is_regions() -> bool:
	return mode == GameDataScript.MODE_REGIONS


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
	if is_regions(): # the town hall comes later: the player picks where to found the town
		p.active = true
		p.money = data.reg_i("start_money")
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
	b.access = map.any_access(rect, rot) if is_regions() else map.front_access(rect, rot)
	b.district = maxi(0, map.district_at(anchor))
	b.last_sale_tick = tick_number
	b.labor_sources = _labor_sources(rect)
	buildings[b.id] = b
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			tile_to_building[Vector2i(x, y)] = b.id
	nets_dirty = true # it may stand over a tunnel: a new hatch
	return b


func remove_building(id: int) -> void:
	if not buildings.has(id):
		return
	var b: BuildingState = buildings[id]
	var index: Dictionary = under_to_building if b.under else tile_to_building
	for y in range(b.tile.y, b.tile.y + b.size.y):
		for x in range(b.tile.x, b.tile.x + b.size.x):
			index.erase(Vector2i(x, y))
	buildings.erase(id)
	nets_dirty = true


# ---------------------------------------------------------------- the underground

# Tile indices of `pid`'s dug tiles, recomputed only after digging or a cave-in.
func dug_tiles(pid: int) -> Array:
	var cached: Array = _dug_cache.get(pid, [])
	if not cached.is_empty() and int(cached[0]) == dig_version:
		return cached[1]
	var out: Array = []
	for i in range(under_owner.size()):
		if under_owner[i] == pid:
			out.append(i)
	_dug_cache[pid] = [dig_version, out]
	return out


func tile_index(t: Vector2i) -> int:
	return t.y * map.width + t.x


func dug_by(t: Vector2i) -> int:
	return under_owner[tile_index(t)] if map.in_bounds(t) else -1


# "" if `pid` may dig this tile: dry land, solid rock, and next to their tunnels or under their own
# building (that is an entrance).
func dig_block_reason(pid: int, t: Vector2i) -> String:
	if not map.in_bounds(t) or not map.is_land(t):
		return "под водой не копают"
	if dug_by(t) >= 0:
		return "уже вырыто" if dug_by(t) == pid else "здесь чужие туннели"
	var above: BuildingState = building_at(t)
	if above != null and above.owner == pid and can_be_hatch(above):
		return ""
	for dir in CityMapScript.DIRS:
		if dug_by(t + dir) == pid:
			return ""
	if is_regions():
		return "копать можно от своих туннелей или из-под квадрата 2×2 из своих домов"
	return "копать можно от своих туннелей или из-под своего здания"


# A surface building that may open into tunnels below. In «Регионы» only a house that is part of a
# 2×2 square of its owner's houses: a lone house or a factory cannot hide a cellar.
func can_be_hatch(b: BuildingState) -> bool:
	if not is_regions():
		return true
	if b.blueprint or not bool(data.building_def(b.type_id).get("house", false)):
		return false
	for oy in [-1, 0]:
		for ox in [-1, 0]:
			var full: bool = true
			for dy in [0, 1]:
				for dx in [0, 1]:
					var n: BuildingState = building_at(b.tile + Vector2i(ox + dx, oy + dy))
					if n == null or n.owner != b.owner or n.blueprint or not bool(data.building_def(n.type_id).get("house", false)):
						full = false
			if full:
				return true
	return false


func dig(pid: int, t: Vector2i) -> void:
	under_owner[tile_index(t)] = pid
	nets_dirty = true
	dig_version += 1


# Caves in a tile (police raid): whatever room stood on it is lost with it.
func collapse(t: Vector2i) -> void:
	if dug_by(t) < 0:
		return
	if under_to_building.has(t):
		remove_building(int(under_to_building[t]))
	under_owner[tile_index(t)] = -1
	nets_dirty = true
	dig_version += 1


# "" if an underground room of `type_id` fits: every tile dug by `pid` and free, and (bars) a door
# through one of the player's own shops above.
func under_block_reason(pid: int, type_id: String, anchor: Vector2i, rot: int) -> String:
	if rot < 0 or rot > 3 or not map.in_bounds(anchor):
		return "здесь нельзя"
	var rect: Rect2i = map.footprint(anchor, data.building_size(type_id), rot)
	var fronts: Array[String] = data.front_of(type_id)
	var has_door: bool = fronts.is_empty()
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var t: Vector2i = Vector2i(x, y)
			if dug_by(t) != pid:
				return "сначала выройте здесь помещение"
			if under_to_building.has(t):
				return "место под землёй занято"
			var above: BuildingState = building_at(t)
			if above != null and above.owner == pid and fronts.has(above.type_id):
				has_door = true
	if not has_door:
		var names: PackedStringArray = []
		for ft in fronts:
			names.append(str(data.building_def(ft).get("name", ft)))
		return "нужен вход: поставьте под своим магазином (%s)" % ", ".join(names)
	return ""


func add_under(owner: int, type_id: String, anchor: Vector2i, rot: int) -> BuildingState:
	var rect: Rect2i = map.footprint(anchor, data.building_size(type_id), rot)
	var b: BuildingState = BuildingState.new()
	b.id = new_id()
	b.type_id = type_id
	b.owner = owner
	b.under = true
	b.tile = rect.position
	b.size = rect.size
	b.rot = rot
	b.access = Vector2i(-1, -1) # set by refresh_networks: the street door of its nearest hatch
	b.district = maxi(0, map.district_at(rect.position + rect.size / 2))
	b.last_sale_tick = tick_number
	b.labor_sources = _labor_sources(rect)
	buildings[b.id] = b
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			under_to_building[Vector2i(x, y)] = b.id
	nets_dirty = true
	return b


func under_at(t: Vector2i) -> BuildingState:
	if not under_to_building.has(t):
		return null
	return buildings.get(int(under_to_building[t]), null)


# Tunnel networks (flood fill of each player's dug tiles), hatches over them, and the street door
# every underground room uses for trucks: the nearest hatch of its network.
func refresh_networks() -> void:
	if not nets_dirty:
		return
	nets_dirty = false
	under_net.fill(-1)
	net_hatches.clear()
	var next_net: int = 0
	for i in range(under_owner.size()):
		if under_owner[i] < 0 or under_net[i] >= 0:
			continue
		var pid: int = under_owner[i]
		var stack: Array[int] = [i]
		under_net[i] = next_net
		while not stack.is_empty():
			var c: int = stack.pop_back()
			var ct: Vector2i = Vector2i(c % map.width, floori(float(c) / float(map.width)))
			for dir in CityMapScript.DIRS:
				var nt: Vector2i = ct + dir
				if not map.in_bounds(nt):
					continue
				var ni: int = tile_index(nt)
				if under_owner[ni] == pid and under_net[ni] < 0:
					under_net[ni] = next_net
					stack.append(ni)
		next_net += 1
	for b_var in buildings.values():
		var b: BuildingState = b_var
		b.net = -1
		if b.under:
			b.net = under_net[tile_index(b.tile)]
			continue
		if not can_be_hatch(b): # «Регионы»: the square above was broken up, the hatch is shut
			continue
		for y in range(b.tile.y, b.tile.y + b.size.y):
			for x in range(b.tile.x, b.tile.x + b.size.x):
				var idx: int = tile_index(Vector2i(x, y))
				if under_owner[idx] == b.owner:
					b.net = under_net[idx]
		if b.net >= 0:
			if not net_hatches.has(b.net):
				net_hatches[b.net] = []
			(net_hatches[b.net] as Array).append(b.id)
	for b_var2 in buildings.values():
		var u: BuildingState = b_var2
		if not u.under:
			continue
		u.access = Vector2i(-1, -1)
		var best: int = 1 << 30
		var here: Vector2i = u.tile + u.size / 2
		for h_id in net_hatches.get(u.net, []):
			var h: BuildingState = building(int(h_id))
			var dist: int = absi(h.tile.x - here.x) + absi(h.tile.y - here.y)
			if dist < best:
				best = dist
				u.access = h.access


func has_hatch(b: BuildingState) -> bool:
	return b.access.x >= 0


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
	if hq != null and hq.access.x < 0: # a fresh town hall with no road yet: the trucks wait in its yard
		t.tile = hq.tile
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
	return capacity(b) - b.stock_of(good) - int(b.reserved_in.get(good, 0))


# Units of each good a building holds. «Регионы» storehouses share their town's stock: its size grows
# only with the level of the town hall.
func capacity(b: BuildingState) -> int:
	if is_regions() and bool(data.building_def(b.type_id).get("storage_all", false)):
		return town_capacity(b.owner)
	return data.storage_of(b.type_id)


func town_capacity(pid: int) -> int:
	var hall: BuildingState = building(players[pid].hq_id)
	return data.reg_i("storage_base") + data.reg_i("storage_per_level") * ((hall.level if hall != null else 1) - 1)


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


# Goods for clean money: kind "store" (general store) and "trade" (to the neutral trader) bring it, "buy" (from him) costs it.
func add_sale(b: BuildingState, kind: String, good: String, price: int) -> void:
	add_sale_of(b.owner, b.id, kind, good, price)


func add_sale_of(pid: int, building_id: int, kind: String, good: String, price: int) -> void:
	add_stat(pid, {"store": "sales", "trade": "trade", "buy": "imports"}[kind], float(price))
	sales_log.append([current_second(), pid, building_id, kind, good, price])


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
	if is_regions(): # hands come from the player's own houses (regions.gd), not from districts
		return [] as Array[int]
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


# ---------------------------------------------------------------- progression

# Highest resident tier (1 = Рабочие) the player sells to: it unlocks buildings (unlock_tier).
func unlocked_tier(pid: int) -> int:
	var best: int = 1
	if is_regions(): # your best house: a house of Рабочие unlocks unlock_tier 2, and so on
		for h_var in buildings.values():
			var h: BuildingState = h_var
			if h.owner == pid and not h.blueprint and bool(data.building_def(h.type_id).get("house", false)):
				best = maxi(best, h.tier + 1)
		return best
	for b_var in buildings.values():
		var b: BuildingState = b_var
		if b.owner != pid or b.under or not data.building_def(b.type_id).has("sells"):
			continue
		best = maxi(best, districts[b.district].tier + 1)
	return best


func unlock_block_reason(pid: int, type_id: String) -> String:
	var need: int = data.unlock_tier(type_id)
	if need <= unlocked_tier(pid):
		return ""
	if is_regions():
		return "откроется, когда у вас будет дом жителей «%s»" % str(data.region_tier(need - 1).get("name", ""))
	return "откроется, когда у вас будет магазин у жителей «%s»" % str(data.tier(need - 1).get("name", ""))
