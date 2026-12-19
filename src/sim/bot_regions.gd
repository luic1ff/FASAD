extends RefCounted
# A computer player for «Регионы» (DESIGN.md §13): it takes an empty slot and plays with the same
# commands as a person (Commands.apply_command), no money or goods from thin air. It looks only at
# what its owner could see: its own towns, storehouses and money, the public map and the town halls
# everybody sees. Nothing from rivals' hidden data is read.
#
# Character "greedy" (жадный, the economist): founds a town in a free region, lays a street grid,
# keeps a wood chain going, builds houses, then for every tier its houses reach it works out from the
# data which buildings make each need (and what feeds them), builds those, upgrades houses and the
# town hall, buys trucks as the town grows. The other characters of §13 come with crews and politics.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const Regions = preload("res://src/sim/regions.gd")

const THINK_SEC: int = 2 # one decision every two game seconds
const GRID: int = 5 # street spacing: blocks four tiles deep fit two rows of buildings back to back
const MAX_RING: int = 3
const RESERVE: int = 120 # money kept for upkeep and wages
const HOUSE_CAP: int = 80
const LOW_CAP: int = 30 # houses of the first tier: past this the bot upgrades instead of building more
const BLOCKED_SEC: int = 40 # after "nowhere to put it", leave that building alone for a while

var pid: int = 0
var character: String = "greedy"
var log_lines: PackedStringArray = [] # what it did, for tests and debugging
var _next_think: int = 0
var _ring: int = 0
var _ring_queue: Array = [] # road segments still to lay: [a, b]
var _blocked: Dictionary = {} # type_id -> tick when it may try again
var _producers: Dictionary = {} # good -> Array[String] building types whose recipe makes it
var _services: Dictionary = {} # need -> building type that serves it
var _region: int = -1 # the region of my town hall: materials come from its storehouses
var _broke_since: int = -1


func _init(slot: int, kind: String = "greedy") -> void:
	pid = slot
	character = kind


# Called by the server once a game second (or more often): it decides now and then.
func think(state: WorldStateScript) -> void:
	if not state.is_regions() or pid >= state.players.size() or not state.players[pid].active:
		return
	if state.tick_number < _next_think:
		return
	_next_think = state.tick_number + THINK_SEC * maxi(1, state.data.tick_rate)
	if _producers.is_empty():
		_index(state)
	var hall: WorldStateScript.BuildingState = _hall(state)
	if hall == null:
		_found(state)
		return
	if not _ring_queue.is_empty():
		_lay_next_road(state)
		return
	if _ring == 0:
		_plan_ring(state, hall, 1)
		return
	_region = hall.district
	if _money_trouble(state):
		return
	_upgrades(state, hall)
	_trucks(state)
	var want: String = _next_want(state, hall)
	if want != "":
		_build(state, hall, want)


func _log(state: WorldStateScript, text: String) -> void:
	log_lines.append("%d:%02d %s" % [state.tick_number / maxi(1, state.data.tick_rate) / 60, state.tick_number / maxi(1, state.data.tick_rate) % 60, text])
	if log_lines.size() > 400:
		log_lines.remove_at(0)


func _cmd(state: WorldStateScript, action: String, args: Dictionary) -> Dictionary:
	var c: Dictionary = args.duplicate()
	c["action"] = action
	c["player_id"] = pid
	return Commands.apply_command(state, c)


# ---------------------------------------------------------------- what the data says

func _index(state: WorldStateScript) -> void:
	for t_var in state.data.buildings.keys():
		var t: String = str(t_var)
		var def: Dictionary = state.data.building_def(t)
		if t.begins_with("_") or not bool(def.get("buildable", true)) or bool(def.get("under", false)):
			continue
		var outs: Dictionary = (def.get("recipe", {}) as Dictionary).get("outputs", {})
		for g in outs.keys():
			if not _producers.has(g):
				_producers[g] = []
			(_producers[g] as Array).append(t)
		var service: Dictionary = def.get("service", {})
		if service.has("need"):
			_services[str(service["need"])] = t


# Units a building makes (or eats) of a good per minute.
func _rate(state: WorldStateScript, type_id: String, good: String, inputs: bool) -> float:
	var recipe: Dictionary = state.data.building_def(type_id).get("recipe", {})
	var part: Dictionary = recipe.get("inputs" if inputs else "outputs", {})
	return float(part.get(good, 0.0)) * 60.0 / maxf(1.0, float(recipe.get("cycle_sec", 15)))


# ---------------------------------------------------------------- my own things

func _hall(state: WorldStateScript) -> WorldStateScript.BuildingState:
	var b: WorldStateScript.BuildingState = state.building(state.players[pid].hq_id)
	return b if b != null and b.owner == pid else null


func _mine(state: WorldStateScript, type_id: String) -> int:
	var n: int = 0
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and b.type_id == type_id and not b.under:
			n += 1
	return n


func _houses(state: WorldStateScript) -> Array[WorldStateScript.BuildingState]:
	var out: Array[WorldStateScript.BuildingState] = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and Regions.is_house(state, b):
			out.append(b)
	return out


func _low_houses(state: WorldStateScript) -> int:
	var n: int = 0
	for h in _houses(state):
		if h.tier == 0:
			n += 1
	return n


func _top_tier(houses: Array[WorldStateScript.BuildingState]) -> int:
	var top: int = 0
	for h in houses:
		top = maxi(top, h.tier)
	return top


# Free hands of one resident tier: farms want Селяне, brickworks Рабочие and so on.
func _free(state: WorldStateScript, tier: int) -> int:
	var p: WorldStateScript.PlayerState = state.players[pid]
	if tier < 0 or tier >= p.workforce.size():
		return 0
	return p.workforce[tier] - (p.workforce_used[tier] if tier < p.workforce_used.size() else 0)


# Hands a house of this tier gives when full.
func _hands(state: WorldStateScript, tier: int) -> int:
	return ceili(Regions.house_capacity(state, tier) * float(state.data.regions.get("workforce_per_resident", 1.0)))


# ---------------------------------------------------------------- founding and streets

# A free region near its start: the recommended site there, or the nearest dry spot that is allowed.
func _found(state: WorldStateScript) -> void:
	var halls: Array = Regions.halls_of_state(state)
	var taken: Dictionary = {}
	for h_var in halls:
		var h: Dictionary = h_var
		taken[state.map.district_at(Vector2i(int(h["cx"]), int(h["cy"])))] = true
	var start: Vector2i = state.map.start_tiles[pid]
	var order: Array = []
	for r in range(state.map.town_sites.size()):
		if not taken.has(r):
			order.append([Vector2(state.map.town_sites[r]).distance_to(Vector2(start)), r])
	order.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	for o in order:
		var site: Vector2i = state.map.town_sites[int(o[1])]
		for rad in range(12):
			for dy in range(-rad, rad + 1):
				for dx in range(-rad, rad + 1):
					if maxi(absi(dx), absi(dy)) != rad:
						continue
					var t: Vector2i = site + Vector2i(dx, dy)
					if Regions.found_reason(state.map, state.data, halls, pid, t) == "" and _dry_around(state, t):
						if bool(_cmd(state, "found_town", {"x": t.x, "y": t.y}).get("ok", false)):
							_log(state, "основал город в регионе %s" % state.map.district_names[int(o[1])])
							return


# Room for a street grid around the hall: mostly land, little mountain.
func _dry_around(state: WorldStateScript, t: Vector2i) -> bool:
	var bad: int = 0
	for y in range(-6, 8, 2):
		for x in range(-6, 8, 2):
			var p: Vector2i = t + Vector2i(x, y)
			if not state.map.is_land(p) or state.map.is_mountain(p):
				bad += 1
	return bad <= 6


# Ring k of the grid: every street from the main row/column outwards, as segments the server can lay.
func _plan_ring(state: WorldStateScript, hall: WorldStateScript.BuildingState, k: int) -> void:
	_ring = k
	var a: Vector2i = hall.access if hall.access.x >= 0 else hall.tile + Vector2i(0, -1)
	var reach: int = GRID * k + 1
	for j in range(-k, k + 1):
		var y: int = a.y + GRID * j
		_ring_queue.append([Vector2i(a.x, y), Vector2i(a.x - reach, y)])
		_ring_queue.append([Vector2i(a.x + 1, y), Vector2i(a.x + reach, y)])
	for i in range(-k, k + 1):
		var x: int = a.x + GRID * i
		_ring_queue.append([Vector2i(x, a.y), Vector2i(x, a.y - reach)])
		_ring_queue.append([Vector2i(x, a.y), Vector2i(x, a.y + reach)])
	_log(state, "размечает улицы, кольцо %d" % k)


func _lay_next_road(state: WorldStateScript) -> void:
	var seg: Array = _ring_queue.pop_front()
	var a: Vector2i = seg[0]
	var b: Vector2i = seg[1]
	if state.players[pid].money < RESERVE + 2 * a.distance_to(b) * state.data.reg_i("road_cost"):
		_ring_queue.push_front(seg) # wait for money
		return
	# From the end that touches a street already: a segment that starts in the hall or water is laid from the other end.
	var from_a: bool = state.map.is_road(a) or not state.map.is_road(b)
	_cmd(state, "build_road", {"x": a.x, "y": a.y, "x2": b.x, "y2": b.y} if from_a else {"x": b.x, "y": b.y, "x2": a.x, "y2": a.y})


# ---------------------------------------------------------------- what to build next

func _next_want(state: WorldStateScript, hall: WorldStateScript.BuildingState) -> String:
	var houses: Array[WorldStateScript.BuildingState] = _houses(state)
	var top: int = _top_tier(houses)
	var low: int = 0
	for h in houses:
		if h.tier == 0:
			low += 1
	var room: bool = houses.size() < HOUSE_CAP and low < LOW_CAP
	var w: String = _ensure(state, "wood", 1 + houses.size() / 14)
	if w != "":
		return w
	_unpause(state)
	if houses.size() < 4:
		w = _pick(state, "house")
		if w != "":
			return w
	if _services.has("market") and _mine(state, str(_services["market"])) == 0:
		w = _pick(state, str(_services["market"]))
		if w != "":
			return w
	var level_need: Dictionary = state.data.hall_level(hall.level) # what the next level asks for
	if hall.level >= state.data.hall_level_count():
		level_need = {}
	# What every tier present wants: as many makers as the houses really eat (a third on top).
	var demand: Dictionary = {} # good -> units a minute
	for h in houses:
		var goods: Dictionary = state.data.region_tier(h.tier).get("goods", {})
		for g in goods.keys():
			demand[g] = float(demand.get(g, 0.0)) + float(goods[g]) * Regions.house_capacity(state, h.tier)
	for t in range(top + 1):
		var at_least: int = 0
		for h in houses:
			if h.tier >= t:
				at_least += 1
		for need in Regions.tier_needs(state.data, t):
			var maker: String = _maker(state, need)
			var sets: int = 1
			if maker != "":
				sets = maxi(1, ceili(float(demand.get(need, 0.0)) * 1.3 / maxf(0.01, _rate(state, maker, need, false))))
			if _services.has(need):
				if _mine(state, str(_services[need])) < maxi(1, at_least / 16):
					w = _pick(state, str(_services[need]))
					if w != "":
						return w
			else:
				w = _ensure(state, need, sets)
				if w != "":
					return w
	# Surplus bread and clothes are money: a shop sells what lies above the stock to the houses around.
	if houses.size() >= 8 and _store_type(state) != "" and _mine(state, _store_type(state)) < 1 + houses.size() / 20:
		w = _pick(state, _store_type(state))
		if w != "":
			return w
	if _free(state, 0) < _hands(state, 0) + 3 and room: # spare Селяне to upgrade with
		w = _pick(state, "house")
		if w != "":
			return w
	# Materials for the next house tier and the next hall level.
	var mats: Dictionary = (state.data.region_tier(top).get("upgrade", {}) as Dictionary).duplicate()
	mats.merge(level_need.get("upgrade", {}) as Dictionary)
	for g in mats.keys():
		w = _ensure(state, str(g), 1)
		if w != "":
			return w
	if houses.size() < int(level_need.get("need_houses", 8)) + 4 and room:
		w = _pick(state, "house")
		if w != "":
			return w
	if _mine(state, "warehouse") == 0 and state.buildings.size() > 0 and houses.size() >= 10:
		w = _pick(state, "warehouse")
		if w != "":
			return w
	if room and state.players[pid].money > 400:
		w = _pick(state, "house")
		if w != "":
			return w
	return ""


# The shop that sells surplus to residents (region_buildings.json "store": true), "" if none.
func _store_type(state: WorldStateScript) -> String:
	for t_var in state.data.buildings.keys():
		if bool(state.data.building_def(str(t_var)).get("store", false)) and state.unlock_block_reason(pid, str(t_var)) == "":
			return str(t_var)
	return ""


# type_id itself if its materials are in the storehouses, else what makes the missing one, else "".
func _pick(state: WorldStateScript, type_id: String) -> String:
	if int(_blocked.get(type_id, -1)) > state.tick_number:
		return ""
	var m: String = _materials_first(state, type_id, 0)
	if m == "#":
		return ""
	return m if m != "" else type_id


# The next building that makes `good` (inputs before the factory), or "" when n of its makers stand.
func _ensure(state: WorldStateScript, good: String, n: int, depth: int = 0) -> String:
	if depth > 5:
		return ""
	var maker: String = _maker(state, good)
	if maker == "":
		return ""
	var have: int = _mine(state, maker)
	if have < n: # its building materials first: no farms for a factory that cannot be built yet
		var m: String = _materials_first(state, maker, depth)
		if m != "":
			return "" if m == "#" else m
	var target: int = maxi(n, have) if have >= n else n
	for input in (state.data.building_def(maker).get("recipe", {}) as Dictionary).get("inputs", {}).keys():
		var feeder: String = _maker(state, str(input))
		if feeder == "":
			continue
		var per: float = _rate(state, feeder, str(input), false)
		var need: int = ceili(float(mini(target, have + 1)) * _rate(state, maker, str(input), true) / maxf(0.01, per))
		var w: String = _ensure(state, str(input), need, depth + 1)
		if w != "":
			return w
	return maker if have < n else ""


# The building that makes a missing material of type_id, "#" if the material is on its way or out of
# reach (leave this one for now), "" if everything is in the storehouses.
func _materials_first(state: WorldStateScript, type_id: String, depth: int) -> String:
	var mats: Dictionary = state.data.materials_of(type_id)
	if mats.is_empty() or _region < 0:
		return ""
	var have: Dictionary = Regions.goods_in(state, pid, _region)
	for g in mats.keys():
		if int(have.get(g, 0)) >= roundi(float(mats[g])):
			continue
		var maker: String = _maker(state, str(g))
		if maker == "":
			return "#"
		var w: String = _ensure(state, str(g), maxi(1, _mine(state, maker)), depth + 1)
		return w if w != "" else "#"
	return ""


# Short of money: build nothing but houses, and after a minute in the red pause the buildings that
# stand idle (no input or a full store), they still cost upkeep. True = nothing else this time.
func _money_trouble(state: WorldStateScript) -> bool:
	var money: int = state.players[pid].money
	if money >= 0:
		_broke_since = -1
		return false
	if _broke_since < 0:
		_broke_since = state.tick_number
	if state.tick_number - _broke_since > 60 * maxi(1, state.data.tick_rate):
		for b_var in state.buildings.values():
			var b: WorldStateScript.BuildingState = b_var
			if b.owner == pid and not b.paused and b.status in ["no_input", "output_full"]:
				if bool(_cmd(state, "toggle_building", {"x": b.tile.x, "y": b.tile.y}).get("ok", false)):
					_log(state, "в минусе: приостановил %s" % b.type_id)
					break
	return true


# A building I may build now that makes the good: unlocked, not recently unplaceable.
func _maker(state: WorldStateScript, good: String) -> String:
	for t_var in _producers.get(good, []):
		var t: String = str(t_var)
		if state.unlock_block_reason(pid, t) != "":
			continue
		if int(_blocked.get(t, -1)) > state.tick_number:
			continue
		return t
	return ""


# Buildings paused while in the red go back to work once the money is back.
func _unpause(state: WorldStateScript) -> void:
	if state.players[pid].money < 600:
		return
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and b.paused:
			_cmd(state, "toggle_building", {"x": b.tile.x, "y": b.tile.y})
			return


func _build(state: WorldStateScript, hall: WorldStateScript.BuildingState, type_id: String) -> void:
	var cost: int = int(state.data.building_def(type_id).get("cost", 0))
	if state.players[pid].money < cost + RESERVE:
		return # save up
	if Regions.materials_reason(state, pid, hall.district, state.data.materials_of(type_id)) != "":
		return # the wood chain is on it
	var def: Dictionary = state.data.building_def(type_id)
	if int(def.get("workers", 0)) > _free(state, int(def.get("workforce", 0))):
		if int(def.get("workforce", 0)) == 0 and type_id != "house" and _houses(state).size() < HOUSE_CAP:
			_build(state, hall, "house") # more Селяне first
		return # higher tiers come from upgraded houses
	var site: Dictionary = _site(state, hall, type_id)
	if site.is_empty() and def.has("deposit") and _road_to_deposit(state, hall, str(def["deposit"])):
		return # a street to the deposit first
	if site.is_empty():
		_blocked[type_id] = state.tick_number + BLOCKED_SEC * maxi(1, state.data.tick_rate)
		if _ring < MAX_RING:
			_plan_ring(state, hall, _ring + 1)
		return
	var res: Dictionary = _cmd(state, "build", {"building_id": type_id, "x": site["x"], "y": site["y"], "rot": site["rot"]})
	if bool(res.get("ok", false)):
		_log(state, "строит %s" % type_id)
	else:
		_blocked[type_id] = state.tick_number + BLOCKED_SEC * maxi(1, state.data.tick_rate)


# The free spot nearest the hall where it may stand, facing one of my streets.
func _site(state: WorldStateScript, hall: WorldStateScript.BuildingState, type_id: String) -> Dictionary:
	var centre: Vector2i = hall.tile + hall.size / 2
	var reach: int = GRID * MAX_RING + 3
	var halls: Array = Regions.halls_of_state(state) # once: the full check walks every building for it
	var size: Vector2i = state.data.building_size(type_id)
	for r in range(1, reach):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				var t: Vector2i = centre + Vector2i(dx, dy)
				if state.tile_to_building.has(t) or state.map.is_road(t) or not _near_my_road(state, t):
					continue
				for rot in range(4):
					var rect: Rect2i = state.map.footprint(t, size, rot)
					if _free_rect(state, rect) and Regions.site_reason(state.map, state.data, halls, pid, type_id, rect, rot) == "":
						if Commands.build_block_reason(state, pid, type_id, t, rot) == "": # the full check, as the server does it
							return {"x": t.x, "y": t.y, "rot": rot}
	return {}


# A street from my nearest road to the side of the nearest deposit of this kind inside my outer radius.
var _deposit_roads: Dictionary = {} # deposit tile -> true: already tried
func _road_to_deposit(state: WorldStateScript, hall: WorldStateScript.BuildingState, kind: String) -> bool:
	var centre: Vector2i = hall.tile + hall.size / 2
	var reach: int = int(state.data.hall_level(hall.level).get("r_out", 16))
	var best: Vector2i = Vector2i(-1, -1)
	var best_d: float = INF
	for y in range(-reach, reach + 1):
		for x in range(-reach, reach + 1):
			var t: Vector2i = centre + Vector2i(x, y)
			if state.map.deposit_at(t) != kind or state.tile_to_building.has(t) or _deposit_roads.has(t):
				continue
			var d: float = Vector2(t).distance_to(Vector2(centre))
			if d < best_d and d <= float(reach) - 1.0:
				best = t
				best_d = d
	if best.x < 0:
		return false
	_deposit_roads[best] = true
	var from: Vector2i = Vector2i(-1, -1)
	var from_d: float = INF
	for y in range(-reach - 4, reach + 5):
		for x in range(-reach - 4, reach + 5):
			var r: Vector2i = centre + Vector2i(x, y)
			if state.map.road_owner_at(r) == pid and Vector2(r).distance_to(Vector2(best)) < from_d:
				from = r
				from_d = Vector2(r).distance_to(Vector2(best))
	if from.x < 0:
		return false
	var side: Vector2i = best + Vector2i(signi(from.x - best.x) * 2, 0) if absi(from.x - best.x) > absi(from.y - best.y) else best + Vector2i(0, signi(from.y - best.y) * 2)
	_ring_queue.append([from, side])
	_log(state, "ведёт дорогу к залежи: %s" % kind)
	return true


func _free_rect(state: WorldStateScript, rect: Rect2i) -> bool:
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			if state.tile_to_building.has(Vector2i(x, y)):
				return false
	return true


func _near_my_road(state: WorldStateScript, t: Vector2i) -> bool:
	for d in [Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -2), Vector2i(2, 0), Vector2i(0, 2), Vector2i(-2, 0)]:
		if state.map.road_owner_at(t + d) == pid:
			return true
	return false


# ---------------------------------------------------------------- growth

func _upgrades(state: WorldStateScript, hall: WorldStateScript.BuildingState) -> void:
	if Regions.hall_upgrade_reason(state, hall) == "":
		if bool(_cmd(state, "upgrade_hall", {"x": hall.tile.x, "y": hall.tile.y}).get("ok", false)):
			_log(state, "улучшил ратушу до %d ур." % hall.level)
	# One house at a time, and only while its tier keeps enough free hands for the work it does now.
	for h in _houses(state):
		if _free(state, h.tier) < _hands(state, h.tier) + 1 or Regions.upgrade_reason(state, h) != "":
			continue
		if bool(_cmd(state, "upgrade_house", {"x": h.tile.x, "y": h.tile.y}).get("ok", false)):
			_log(state, "повысил дом до уровня %d" % (h.tier + 1))
		return


func _trucks(state: WorldStateScript) -> void:
	var makers: int = 0
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and (state.data.building_def(b.type_id).get("recipe", {}) as Dictionary).size() > 0:
			makers += 1
	if state.trucks_of(pid) < 2 + makers / 3 and state.players[pid].money > state.data.bal_i("truck_cost") + 600:
		if bool(_cmd(state, "buy_truck", {}).get("ok", false)):
			_log(state, "купил грузовик")
