extends RefCounted
# «Регионы»: the neutral trader's settlements and trucks driven by hand. A settlement stands on the map
# from the start (CityMap.traders); players lay a road to it, send a truck and sell or buy there. The
# price of a good is one for all players and settlements (regions_trade.gd).
#
# A truck with an order is `manual`: the town's dispatcher leaves it alone until it is handed back.
# It has two slots, one good in each. Pure logic, no scene tree.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const CityMapScript = preload("res://src/sim/city_map.gd")
const Logistics = preload("res://src/sim/logistics.gd")
const RegionsTrade = preload("res://src/sim/regions_trade.gd")

const SLOTS: int = 2


# ---------------------------------------------------------------- where the settlements stand

# Picks `count` places of 3x3 flat tiles: away from the recommended town sites, so nobody has the trader
# at the door, and from each other. The same map always gets the same places. `taken` = occupied tiles.
static func place(map: CityMapScript, count: int, taken: Dictionary = {}) -> Array[Vector2i]:
	var spots: Array[Vector2i] = []
	for y in range(8, map.height - 8, 3):
		for x in range(8, map.width - 8, 3):
			if _flat(map, Vector2i(x, y), taken):
				spots.append(Vector2i(x, y))
	var home: PackedFloat32Array = PackedFloat32Array() # distance to the nearest town site
	for s in spots:
		var d: float = INF
		for site in map.town_sites:
			d = minf(d, Vector2(s).distance_to(Vector2(site)))
		home.append(d)
	var out: Array[Vector2i] = []
	for _n in range(count):
		var best: int = -1
		var best_score: float = -INF
		for i in range(spots.size()):
			# About 30 tiles from the nearest town site: a road worth laying, not a whole game. Then far from the others.
			var near: float = -absf(home[i] - 30.0) * 3.0
			var score: float = near
			if out.is_empty():
				score -= Vector2(spots[i]).distance_to(Vector2(map.width, map.height) * 0.5) * 0.5
			for o in out:
				score = minf(score, near + minf(Vector2(spots[i]).distance_to(Vector2(o)), 150.0) - 150.0)
			if score > best_score:
				best_score = score
				best = i
		if best < 0:
			break
		out.append(spots[best])
	return out


static func _flat(map: CityMapScript, c: Vector2i, taken: Dictionary) -> bool:
	for y in range(c.y - 2, c.y + 3):
		for x in range(c.x - 2, c.x + 3):
			var t: Vector2i = Vector2i(x, y)
			if not map.is_land(t) or map.is_mountain(t) or map.deposit_at(t) != "" or taken.has(t) or map.is_road(t):
				return false
	return true


# ---------------------------------------------------------------- orders

static func _no(reason: String) -> Dictionary:
	return {"ok": false, "reason": reason}


static func _truck(state: WorldStateScript, pid: int, id: int) -> WorldStateScript.TruckState:
	var t: WorldStateScript.TruckState = state.trucks.get(id, null)
	return t if t != null and t.owner == pid else null


# Drops what the dispatcher gave the truck; goods already on board go into the first slot.
static func take_over(state: WorldStateScript, t: WorldStateScript.TruckState) -> void:
	if not t.manual:
		t.slots = []
		for _i in range(SLOTS):
			t.slots.append(["", 0])
		if t.phase == "to_source":
			Logistics._release(state.building(t.source_id), "out", t.good, t.amount)
		if t.phase != "":
			Logistics._release(state.building(t.dest_id), "in", t.good, t.amount)
		if t.cargo > 0:
			t.slots[0] = [t.good, t.cargo]
	var ahead: bool = t.seg_progress > 0.5 and t.path_index < t.path.size() - 1
	var on: Vector2i = t.path[t.path_index + 1] if ahead else t.tile
	Logistics._clear_job(t)
	t.seg_progress = 0.0
	t.path_index = 0
	t.tile = on
	t.pos = Vector2(on)
	t.manual = true


# Drive to a road tile, one of your buildings or a settlement.
static func go(state: WorldStateScript, pid: int, id: int, target: Vector2i) -> Dictionary:
	var t: WorldStateScript.TruckState = _truck(state, pid, id)
	if t == null:
		return _no("это не ваш грузовик")
	if not state.map.is_road(t.tile):
		return _no("грузовику некуда ехать: проложите дорогу от ратуши")
	var goal: Vector2i = Vector2i(-1, -1)
	var rect: Rect2i = Rect2i()
	var i: int = state.map.trader_at(target)
	if i >= 0:
		rect = state.map.trader_rect(i)
	elif state.map.is_road(target):
		goal = target
	else:
		var b: WorldStateScript.BuildingState = state.building_at(target)
		if b == null or b.owner != pid or b.blueprint:
			return _no("укажите дорогу, свою ратушу, склад или купца")
		rect = Rect2i(b.tile, b.size)
	if goal.x < 0: # the nearest road tile beside it that this truck can reach
		var best: int = 1 << 30
		for side in state.map.road_beside(rect):
			if state.map.same_network(side, t.tile):
				var d: int = state.map.path_length(t.tile, side)
				if d < best:
					best = d
					goal = side
		if goal.x < 0:
			return _no("к купцу нет дороги: проложите её до поселения" if i >= 0 else "туда нет дороги")
	elif not state.map.same_network(goal, t.tile):
		return _no("туда нет дороги")
	take_over(state, t)
	if goal != t.tile:
		t.path = state.map.find_path(t.tile, goal)
		if not t.path.is_empty():
			t.phase = "manual"
	return {"ok": true}


# Back to work for the town. Only empty: goods never vanish.
static func hand_back(state: WorldStateScript, pid: int, id: int) -> Dictionary:
	var t: WorldStateScript.TruckState = _truck(state, pid, id)
	if t == null or not t.manual:
		return _no("этим грузовиком и так управляет город")
	for s in t.slots:
		if int(s[1]) > 0:
			return _no("сначала разгрузите грузовик")
	take_over(state, t)
	t.route = -1
	t.slots = []
	t.manual = false
	return {"ok": true}


# What a waiting truck stands next to: {"store": building} or {"trader": index} or {}.
static func stop_of(state: WorldStateScript, t: WorldStateScript.TruckState) -> Dictionary:
	if not t.manual or t.phase != "":
		return {}
	for i in range(state.map.traders.size()):
		if state.map.road_beside(state.map.trader_rect(i)).has(t.tile):
			return {"trader": i}
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == t.owner and b.pool >= 0 and state.map.road_beside(Rect2i(b.tile, b.size)).has(t.tile):
			return {"store": b}
	return {}


# n > 0 takes goods on board, n < 0 gives them away: at your storehouse they move, at the trader they
# are bought and sold unit by unit, the price changing with each.
static func cargo(state: WorldStateScript, pid: int, id: int, good: String, n: int) -> Dictionary:
	var t: WorldStateScript.TruckState = _truck(state, pid, id)
	if t == null:
		return _no("это не ваш грузовик")
	var stop: Dictionary = stop_of(state, t)
	if stop.is_empty():
		return _no("грузовик должен стоять у вашего хранилища или у купца")
	if n == 0 or not state.data.goods.has(good):
		return _no("нечего грузить")
	var slot: int = slot_for(t.slots, good, n > 0)
	if slot < 0:
		return _no("оба места заняты другим товаром" if n > 0 else "этого товара нет в грузовике")
	var have: int = int(t.slots[slot][1])
	var most: int = mini(n, state.data.reg_i("truck_slot") - have) if n > 0 else mini(-n, have)
	if most <= 0:
		return _no("место заполнено")
	var moved: int = 0
	var why: String = ""
	if stop.has("store"):
		var b: WorldStateScript.BuildingState = stop["store"]
		moved = clampi(most, 0, b.available(good) if n > 0 else state.free_space(b, good))
		b.stock[good] = b.stock_of(good) + (-moved if n > 0 else moved)
		why = "в хранилище этого нет" if n > 0 else "хранилище полно"
	else:
		if not state.market.has(good):
			return _no("купец этим не торгует")
		for _i in range(most):
			if not (RegionsTrade.buy_one(state, pid, good) if n > 0 else RegionsTrade.sell_one(state, pid, good)):
				why = "не хватает денег"
				break
			moved += 1
	if moved <= 0:
		return _no(why)
	have += moved if n > 0 else -moved
	t.slots[slot] = [good, have] if have > 0 else ["", 0]
	return {"ok": true, "count": moved}


# The slot that holds the good; for loading also an empty one. -1 = none.
static func slot_for(slots: Array, good: String, loading: bool) -> int:
	for i in range(slots.size()):
		if str(slots[i][0]) == good:
			return i
	if loading:
		for i2 in range(slots.size()):
			if int(slots[i2][1]) == 0:
				return i2
	return -1
