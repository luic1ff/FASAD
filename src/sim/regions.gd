extends RefCounted
# «Регионы» mode rules (DESIGN.md §4.1): town halls with two building radii, roads laid by players,
# houses with residents that the player upgrades by hand, goods reaching houses from the player's
# storehouses through markets, taxes and workforce. Pure logic, no scene tree.
#
# The geometry rules (zones, radii, deposits) take plain hall dictionaries so the client can run the
# same checks on its snapshot for the build ghost: {owner, kind, level, cx, cy, r_in, r_out}.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")
const CityMapScript = preload("res://src/sim/city_map.gd")
const RegionsTrade = preload("res://src/sim/regions_trade.gd")

const ZONE_NONE: int = 0
const ZONE_OUTER: int = 1
const ZONE_INNER: int = 2


# ---------------------------------------------------------------- halls and zones (shared with the client)

static func hall_radii(data: GameDataScript, type_id: String, level: int) -> Vector2:
	var def: Dictionary = data.building_def(type_id)
	if str(def.get("hall", "")) == "mini":
		var m: Dictionary = data.regions.get("mini_hall", {})
		return Vector2(float(m.get("r_in", 4)), float(m.get("r_out", 8)))
	var lv: Dictionary = data.hall_level(level)
	return Vector2(float(lv.get("r_in", 8)), float(lv.get("r_out", 16)))


static func rect_center(rect: Rect2i) -> Vector2:
	return Vector2(rect.position) + (Vector2(rect.size) - Vector2.ONE) * 0.5


static func hall_entry(data: GameDataScript, type_id: String, owner: int, level: int, rect: Rect2i) -> Dictionary:
	var r: Vector2 = hall_radii(data, type_id, level)
	var c: Vector2 = rect_center(rect)
	return {"owner": owner, "kind": str(data.building_def(type_id).get("hall", "")), "level": level, "cx": c.x, "cy": c.y, "r_in": r.x, "r_out": r.y}


static func halls_of_state(state: WorldStateScript) -> Array:
	var out: Array = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if not b.under and not b.blueprint and state.data.building_def(b.type_id).has("hall"):
			out.append(hall_entry(state.data, b.type_id, b.owner, b.level, Rect2i(b.tile, b.size)))
	return out


# ZONE_INNER / ZONE_OUTER / ZONE_NONE for `pid` at tile `t`.
static func zone_at(halls: Array, pid: int, t: Vector2i) -> int:
	var best: int = ZONE_NONE
	var p: Vector2 = Vector2(t)
	for h_var in halls:
		var h: Dictionary = h_var
		if int(h["owner"]) != pid:
			continue
		var d: float = p.distance_to(Vector2(float(h["cx"]), float(h["cy"])))
		if d <= float(h["r_in"]):
			return ZONE_INNER
		if d <= float(h["r_out"]):
			best = ZONE_OUTER
	return best


# Whose radius the tile lies in (-1 = nobody's land).
static func territory_owner(halls: Array, t: Vector2i) -> int:
	var p: Vector2 = Vector2(t)
	for h_var in halls:
		var h: Dictionary = h_var
		if p.distance_to(Vector2(float(h["cx"]), float(h["cy"]))) <= float(h["r_out"]):
			return int(h["owner"])
	return -1


# "" if a hall of radius r_out centred at c keeps clear of every rival's radius.
static func overlap_reason(halls: Array, pid: int, c: Vector2, r_out: float, map: CityMapScript) -> String:
	for h_var in halls:
		var h: Dictionary = h_var
		if int(h["owner"]) == pid:
			continue
		if c.distance_to(Vector2(float(h["cx"]), float(h["cy"]))) < r_out + float(h["r_out"]):
			var region: int = map.district_at(Vector2i(roundi(float(h["cx"])), roundi(float(h["cy"]))))
			return "слишком близко к чужому городу%s: радиусы не могут пересекаться" % ((" (%s)" % map.district_names[region]) if region >= 0 else "")
	return ""


static func minis_allowed(data: GameDataScript, halls: Array, pid: int) -> int:
	for h_var in halls:
		var h: Dictionary = h_var
		if int(h["owner"]) == pid and str(h["kind"]) == "town":
			return int(data.hall_level(int(h["level"])).get("minis", 1))
	return 0


static func minis_owned(halls: Array, pid: int) -> int:
	var n: int = 0
	for h_var in halls:
		if int((h_var as Dictionary)["owner"]) == pid and str((h_var as Dictionary)["kind"]) == "mini":
			n += 1
	return n


static func has_town(halls: Array, pid: int) -> bool:
	for h_var in halls:
		if int((h_var as Dictionary)["owner"]) == pid and str((h_var as Dictionary)["kind"]) == "town":
			return true
	return false


# Ground, zone, deposit and road rules of a building footprint ("" = fine). Ignores other buildings,
# money and materials: the caller checks those.
static func site_reason(map: CityMapScript, data: GameDataScript, halls: Array, pid: int, type_id: String, rect: Rect2i, rot: int) -> String:
	var def: Dictionary = data.building_def(type_id)
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var t: Vector2i = Vector2i(x, y)
			if map.is_mountain(t):
				return "на горах не строят"
			if not map.in_bounds(t) or not map.is_land(t):
				return "здесь вода"
			if map.is_road(t):
				return "здесь дорога"
	var zone: String = str(def.get("zone", "inner"))
	if zone == "road": # mini town hall: anywhere your road reaches, clear of rivals
		var access: Vector2i = map.front_access(rect, rot)
		if access.x < 0:
			return "поставьте фасадом к дороге"
		if map.road_owner_at(access) != pid:
			return "нужна ваша собственная дорога у фасада"
		if minis_owned(halls, pid) >= minis_allowed(data, halls, pid):
			return "больше мини-ратуш нельзя: улучшите ратушу"
		var r: Vector2 = hall_radii(data, type_id, 1)
		return overlap_reason(halls, pid, rect_center(rect), r.y, map)
	for y2 in range(rect.position.y, rect.end.y):
		for x2 in range(rect.position.x, rect.end.x):
			var z: int = zone_at(halls, pid, Vector2i(x2, y2))
			if zone == "inner" and z != ZONE_INNER:
				return "только во внутреннем (жилом) радиусе ратуши"
			if z == ZONE_NONE:
				return "только в радиусе вашей ратуши"
	if def.has("deposit"):
		var kind: String = str(def["deposit"])
		var on: bool = false
		for y3 in range(rect.position.y, rect.end.y):
			for x3 in range(rect.position.x, rect.end.x):
				if map.deposit_at(Vector2i(x3, y3)) == kind:
					on = true
		if not on:
			var dname: String = str(((data.regions.get("deposits", {}) as Dictionary).get(kind, {}) as Dictionary).get("name", kind))
			return "ставится только на залежь: %s" % dname.to_lower()
	if bool(def.get("mountain", false)) and not map.touches_mountain(rect): # the shaft goes into the rock
		return "шахта ставится вплотную к горе"
	if def.has("resource"):
		var res: String = str(def["resource"])
		if not map.region_has_resource(map.district_at(rect.position), res):
			var rname: String = str(((data.regions.get("resources", {}) as Dictionary).get(res, {}) as Dictionary).get("name", res))
			return "%s в этом регионе не растут" % rname.to_lower()
	if map.front_access(rect, rot).x < 0:
		return "фасад должен выходить на дорогу"
	return ""


# Where a new town may stand: dry land, no road, clear of every rival's radius.
static func found_reason(map: CityMapScript, data: GameDataScript, halls: Array, pid: int, anchor: Vector2i) -> String:
	if has_town(halls, pid):
		return "город уже основан"
	var rect: Rect2i = map.footprint(anchor, data.building_size("town_hall"), 0)
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var t: Vector2i = Vector2i(x, y)
			if map.is_mountain(t):
				return "на горах не строят"
			if not map.in_bounds(t) or not map.is_land(t):
				return "ратуша строится на суше"
			if map.is_road(t):
				return "здесь дорога"
	var r: Vector2 = hall_radii(data, "town_hall", 1)
	return overlap_reason(halls, pid, rect_center(rect), r.y, map)


static func road_tile_reason(map: CityMapScript, t: Vector2i) -> String:
	if not map.in_bounds(t) or map.terrain_at(t) == CityMapScript.SEA:
		return "дорогу в море не проложить"
	if map.is_mountain(t):
		return "через горы дорогу не проложить"
	if map.is_road(t):
		return "здесь уже дорога"
	return ""


# Tiles of a road from a to b: along x first, then along y (an L).
static func road_path(a: Vector2i, b: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var step_x: int = 1 if b.x >= a.x else -1
	var x: int = a.x
	while true:
		out.append(Vector2i(x, a.y))
		if x == b.x:
			break
		x += step_x
	var step_y: int = 1 if b.y >= a.y else -1
	var y: int = a.y
	while y != b.y:
		y += step_y
		out.append(Vector2i(b.x, y))
	return out


static func road_tile_cost(data: GameDataScript, map: CityMapScript, t: Vector2i) -> int:
	return data.reg_i("bridge_cost") if map.terrain_at(t) == CityMapScript.RIVER else data.reg_i("road_cost")


# ---------------------------------------------------------------- storehouses of a region

static func storages_in(state: WorldStateScript, pid: int, region: int) -> Array[WorldStateScript.BuildingState]:
	var out: Array[WorldStateScript.BuildingState] = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and not b.under and not b.blueprint and b.district == region and bool(state.data.building_def(b.type_id).get("storage_all", false)):
			out.append(b)
	return out


static func goods_in(state: WorldStateScript, pid: int, region: int) -> Dictionary:
	var out: Dictionary = {}
	for s in storages_in(state, pid, region):
		for g in s.stock.keys():
			var free: int = s.available(str(g))
			if free > 0:
				out[g] = int(out.get(g, 0)) + free
	return out


static func materials_reason(state: WorldStateScript, pid: int, region: int, materials: Dictionary) -> String:
	if materials.is_empty():
		return ""
	if storages_in(state, pid, region).is_empty():
		return "в этом регионе нет вашего склада — материалы берутся со складов региона (ратуша, мини-ратуша, склад)"
	var have: Dictionary = goods_in(state, pid, region)
	var short: PackedStringArray = []
	for g in materials.keys():
		var need: int = roundi(float(materials[g]))
		if int(have.get(g, 0)) < need:
			short.append("%s %d/%d" % [str((state.data.goods.get(g, {}) as Dictionary).get("name", g)).to_lower(), int(have.get(g, 0)), need])
	if short.is_empty():
		return ""
	return "не хватает на складах региона: " + ", ".join(short) + " — произведите или купите у торговца"


# Takes goods from the region's storehouses (call materials_reason first).
static func take(state: WorldStateScript, pid: int, region: int, materials: Dictionary) -> void:
	for g in materials.keys():
		var left: int = roundi(float(materials[g]))
		for s in storages_in(state, pid, region):
			if left <= 0:
				break
			var n: int = mini(left, s.available(str(g)))
			if n > 0:
				s.stock[g] = s.stock_of(str(g)) - n
				left -= n


# ---------------------------------------------------------------- roads and access

# After roads change: every street building faces (or, for halls, touches) its road again, and
# trucks waiting off the road drive out to their town hall's door.
static func refresh_access(state: WorldStateScript) -> void:
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.under:
			continue
		var rect: Rect2i = Rect2i(b.tile, b.size)
		b.access = state.map.front_access(rect, b.rot)
		if b.access.x < 0 and bool(state.data.building_def(b.type_id).get("any_access", false)):
			for r in range(4):
				var a: Vector2i = state.map.front_access(rect, r)
				if a.x >= 0:
					b.access = a
					break
	state.nets_dirty = true # underground rooms take the street door of their hatch
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.is_idle() and not state.map.is_road(t.tile):
			var hall: WorldStateScript.BuildingState = state.building(state.players[t.owner].hq_id)
			if hall != null and hall.access.x >= 0:
				t.tile = hall.access
				t.pos = Vector2(t.tile)


# ---------------------------------------------------------------- houses

static func is_house(state: WorldStateScript, b: WorldStateScript.BuildingState) -> bool:
	return not b.blueprint and bool(state.data.building_def(b.type_id).get("house", false))


static func house_capacity(state: WorldStateScript, tier: int) -> float:
	return float(state.data.region_tier(tier).get("capacity", 4))


# All needs of a tier: goods (with per-resident rates) and services.
static func tier_needs(data: GameDataScript, tier: int) -> Array[String]:
	var out: Array[String] = []
	for g in (data.region_tier(tier).get("goods", {}) as Dictionary).keys():
		out.append(str(g))
	for s in data.region_tier(tier).get("services", []):
		out.append(str(s))
	return out


# "" if the house may move up a tier right now.
static func upgrade_reason(state: WorldStateScript, b: WorldStateScript.BuildingState) -> String:
	var data: GameDataScript = state.data
	if b.tier >= data.region_tier_count() - 1:
		return "это высший уровень"
	var threshold: float = data.reg_f("upgrade_satisfaction")
	for need in tier_needs(data, b.tier):
		if float(b.needs.get(need, 0.0)) < threshold:
			return "сначала закройте нужды: %s" % need_name(data, need).to_lower()
	if b.residents < house_capacity(state, b.tier) * data.reg_f("upgrade_fill") - 0.01:
		return "дом ещё не заселён"
	return materials_reason(state, b.owner, b.district, data.region_tier(b.tier).get("upgrade", {}))


static func need_name(data: GameDataScript, need: String) -> String:
	if data.goods.has(need):
		return str((data.goods[need] as Dictionary).get("name", need))
	for type_id in data.buildings.keys():
		var svc: Dictionary = (data.buildings[type_id] as Dictionary).get("service", {})
		if str(svc.get("need", "")) == need:
			return str((data.buildings[type_id] as Dictionary).get("name", need))
	return need


static func upgrade_house(state: WorldStateScript, b: WorldStateScript.BuildingState) -> void:
	take(state, b.owner, b.district, state.data.region_tier(b.tier).get("upgrade", {}))
	b.tier += 1
	state.nets_dirty = true


# "" if the town hall may go up a level.
static func hall_upgrade_reason(state: WorldStateScript, b: WorldStateScript.BuildingState) -> String:
	var data: GameDataScript = state.data
	if str(data.building_def(b.type_id).get("hall", "")) != "town":
		return "улучшается только ратуша"
	if b.level >= data.hall_level_count():
		return "ратуша уже на высшем уровне"
	var lv: Dictionary = data.hall_level(b.level)
	var need_tier: int = int(lv.get("need_tier", 0))
	var need_n: int = int(lv.get("need_houses", 0))
	var have: int = 0
	for h_var in state.buildings.values():
		var h: WorldStateScript.BuildingState = h_var
		if h.owner == b.owner and is_house(state, h) and h.tier >= need_tier:
			have += 1
	if have < need_n:
		return "нужно домов «%s»: %d/%d" % [str(data.region_tier(need_tier).get("name", "")), have, need_n]
	var halls: Array = halls_of_state(state)
	var bigger: Vector2 = hall_radii(data, b.type_id, b.level + 1)
	var reason: String = overlap_reason(halls, b.owner, rect_center(Rect2i(b.tile, b.size)), bigger.y, state.map)
	if reason != "":
		return "новый радиус задел бы чужой город"
	return materials_reason(state, b.owner, b.district, lv.get("upgrade", {}))


# ---------------------------------------------------------------- moving buildings

# "" if building `b` may move to `anchor` turned to `rot`: the same rules as building there, with
# its own old tiles counted as free. Town halls stay where the town was founded.
static func move_reason(state: WorldStateScript, b: WorldStateScript.BuildingState, anchor: Vector2i, rot: int) -> String:
	var def: Dictionary = state.data.building_def(b.type_id)
	if b.under or def.has("hall"):
		return "ратушу и подвалы не переносят"
	if rot < 0 or rot > 3 or not state.map.in_bounds(anchor):
		return "здесь нельзя"
	var halls: Array = halls_of_state(state)
	var rect: Rect2i = state.map.footprint(anchor, state.data.building_size(b.type_id), rot)
	var reason: String = site_reason(state.map, state.data, halls, b.owner, b.type_id, rect, rot)
	if reason != "":
		return reason
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var other: int = int(state.tile_to_building.get(Vector2i(x, y), -1))
			if other >= 0 and other != b.id:
				return "участок занят"
	return ""


static func move_building(state: WorldStateScript, b: WorldStateScript.BuildingState, anchor: Vector2i, rot: int) -> void:
	for y in range(b.tile.y, b.tile.y + b.size.y):
		for x in range(b.tile.x, b.tile.x + b.size.x):
			state.tile_to_building.erase(Vector2i(x, y))
	var rect: Rect2i = state.map.footprint(anchor, state.data.building_size(b.type_id), rot)
	b.tile = rect.position
	b.size = rect.size
	b.rot = rot
	b.district = maxi(0, state.map.district_at(anchor))
	for y2 in range(rect.position.y, rect.end.y):
		for x2 in range(rect.position.x, rect.end.x):
			state.tile_to_building[Vector2i(x2, y2)] = b.id
	refresh_access(state)


# ---------------------------------------------------------------- statistics (Anno-style, owner only)

# Per region of `pid`: goods {good: [made/min, used by workshops/min, used by residents/min, in stock]}
# at the current staffing (what the economy does now, not what it did), residents per tier
# [houses, residents, happiness, {need: avg}], and buildings {type: [count, working]}.
static func economy(state: WorldStateScript, pid: int) -> Dictionary:
	var data: GameDataScript = state.data
	var out: Dictionary = {}
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != pid or b.blueprint:
			continue
		var r: Dictionary = _econ_region(out, b.district, data)
		var def: Dictionary = data.building_def(b.type_id)
		var counts: Dictionary = r["buildings"]
		var row: Array = counts.get(b.type_id, [0, 0])
		row[0] = int(row[0]) + 1
		if b.status == "ok":
			row[1] = int(row[1]) + 1
		counts[b.type_id] = row
		var goods: Dictionary = r["goods"]
		if def.has("recipe") and not b.paused and not state.is_sealed(b):
			var recipe: Dictionary = def["recipe"]
			var need: int = data.workers_of(b.type_id)
			var crew: float = 1.0 if need <= 0 else float(b.staff) / float(need)
			var per_min: float = 60.0 / float(recipe["cycle_sec"]) * crew
			for g in (recipe.get("outputs", {}) as Dictionary).keys():
				_econ_add(goods, str(g), 0, float(recipe["outputs"][g]) * per_min)
			for g2 in (recipe.get("inputs", {}) as Dictionary).keys():
				_econ_add(goods, str(g2), 1, float(recipe["inputs"][g2]) * per_min)
		if bool(def.get("storage_all", false)) and not b.under:
			for g3 in b.stock.keys():
				_econ_add(goods, str(g3), 3, float(b.stock_of(str(g3))))
		if is_house(state, b):
			var tiers: Array = r["tiers"]
			var t: Array = tiers[b.tier]
			t[0] = int(t[0]) + 1
			t[1] = float(t[1]) + b.residents
			t[2] = float(t[2]) + b.happiness
			var avg: Dictionary = t[3]
			for n in b.needs.keys():
				if tier_needs(data, b.tier).has(str(n)):
					avg[n] = float(avg.get(n, 0.0)) + float(b.needs[n])
			if b.covered:
				var rates: Dictionary = data.region_tier(b.tier).get("goods", {})
				for g4 in rates.keys():
					_econ_add(goods, str(g4), 2, b.residents * float(rates[g4]))
	for reg in out.keys():
		for t2 in (out[reg] as Dictionary)["tiers"]:
			var tt: Array = t2
			if int(tt[0]) > 0:
				tt[2] = snappedf(float(tt[2]) / float(tt[0]), 0.01)
				for n2 in (tt[3] as Dictionary).keys():
					tt[3][n2] = snappedf(float(tt[3][n2]) / float(tt[0]), 0.01)
		for g5 in ((out[reg] as Dictionary)["goods"] as Dictionary).keys():
			var v: Array = out[reg]["goods"][g5]
			for i in range(3):
				v[i] = snappedf(float(v[i]), 0.1)
	return out


static func _econ_region(out: Dictionary, region: int, data: GameDataScript) -> Dictionary:
	if not out.has(region):
		var tiers: Array = []
		for _t in range(data.region_tier_count()):
			tiers.append([0, 0.0, 0.0, {}])
		out[region] = {"goods": {}, "tiers": tiers, "buildings": {}}
	return out[region]


static func _econ_add(goods: Dictionary, good: String, slot: int, amount: float) -> void:
	var v: Array = goods.get(good, [0.0, 0.0, 0.0, 0.0])
	v[slot] = float(v[slot]) + amount
	goods[good] = v


# ---------------------------------------------------------------- once a second

static func update(state: WorldStateScript) -> void:
	_hire(state)
	RegionsTrade.serve_luxury(state) # before _houses: taxes count the moonshine bonus
	_houses(state)
	RegionsTrade.update(state)


# Hands per resident tier come from the player's own houses; older buildings keep their people first.
static func _hire(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var per_resident: float = data.reg_f("workforce_per_resident")
	var tiers: int = data.region_tier_count()
	var pool_f: Array = [] # player -> PackedFloat32Array per tier
	for p in state.players:
		var row: PackedFloat32Array = PackedFloat32Array()
		row.resize(tiers)
		pool_f.append(row)
		p.workforce_used.fill(0)
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if is_house(state, b): # rioters still work: a riot costs taxes, not the town's hands
			var row2: PackedFloat32Array = pool_f[b.owner]
			row2[b.tier] += b.residents * per_resident
			pool_f[b.owner] = row2
	for p2 in state.players:
		for t in range(tiers):
			p2.workforce[t] = floori((pool_f[p2.player_id] as PackedFloat32Array)[t])
	for b_var2 in state.buildings.values():
		var b2: WorldStateScript.BuildingState = b_var2
		var need: int = data.workers_of(b2.type_id)
		b2.staff = 0
		b2.wage_per_min = 0.0
		if need <= 0 or b2.paused or b2.blueprint or state.is_sealed(b2):
			continue
		var tier: int = clampi(int(data.building_def(b2.type_id).get("workforce", 0)), 0, tiers - 1)
		var p3: WorldStateScript.PlayerState = state.players[b2.owner]
		var take_n: int = mini(need, p3.workforce[tier] - p3.workforce_used[tier])
		if take_n > 0:
			b2.staff = take_n
			p3.workforce_used[tier] += take_n


static func _pool_key(pid: int, region: int, good: String) -> String:
	return "%d|%d|%s" % [pid, region, good]


static func pool_satisfaction(state: WorldStateScript, pid: int, region: int, good: String) -> float:
	var e: PackedFloat64Array = state.pool.get(_pool_key(pid, region, good), PackedFloat64Array())
	if e.is_empty() or e[2] <= 0.0001:
		return 1.0
	return clampf(e[1] / e[2], 0.0, 1.0)


# Markets and services by radius, goods from the storehouses of the house's region, residents,
# riots and taxes.
static func _houses(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var services: Array = [] # [owner, need, centre, radius] of working service buildings
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		var svc: Dictionary = data.building_def(b.type_id).get("service", {})
		if svc.is_empty() or b.paused or b.blueprint or state.is_sealed(b) or b.staff <= 0:
			continue
		services.append([b.owner, str(svc.get("need", "")), rect_center(Rect2i(b.tile, b.size)), float(svc.get("radius", 6))])
	# Demand per player|region|good from covered houses, this second.
	var demand: Dictionary = {}
	var houses: Array[WorldStateScript.BuildingState] = []
	for b_var2 in state.buildings.values():
		var h: WorldStateScript.BuildingState = b_var2
		if not is_house(state, h):
			continue
		houses.append(h)
		var here: Vector2 = Vector2(h.tile)
		var reached: Dictionary = {}
		for s in services:
			if int(s[0]) == h.owner and here.distance_to(s[2] as Vector2) <= float(s[3]):
				reached[str(s[1])] = true
		h.covered = reached.has("market")
		for need in data.region_tier(h.tier).get("services", []):
			h.needs[str(need)] = 1.0 if reached.has(str(need)) else 0.0
		if not h.covered:
			continue
		var goods: Dictionary = data.region_tier(h.tier).get("goods", {})
		for g in goods.keys():
			var key: String = _pool_key(h.owner, h.district, str(g))
			demand[key] = float(demand.get(key, 0.0)) + h.residents * float(goods[g]) / 60.0
	# Feed the demand from the storehouses; remember how well each pool keeps up.
	var decay: float = exp(-1.0 / maxf(1.0, data.reg_f("satisfaction_window_sec")))
	for key_var in demand.keys():
		if not state.pool.has(key_var):
			var fresh: PackedFloat64Array = PackedFloat64Array()
			fresh.resize(3)
			state.pool[key_var] = fresh
	for key_var2 in state.pool.keys():
		var key2: String = str(key_var2)
		var e: PackedFloat64Array = state.pool[key2]
		var want: float = float(demand.get(key2, 0.0))
		var parts: PackedStringArray = key2.split("|")
		var pid: int = int(parts[0])
		var region: int = int(parts[1])
		var good: String = parts[2]
		e[0] += want
		var served: float = 1.0 # share of what fell due this second that the storehouses covered
		if e[0] < 1.0 and want > 0.0: # nothing due yet: counts as served only if there is some in store
			served = 0.0
			for s3 in storages_in(state, pid, region):
				if s3.available(good) > 0:
					served = 1.0
					break
		if e[0] >= 1.0:
			var whole: int = floori(e[0])
			var taken: int = 0
			for s2 in storages_in(state, pid, region):
				var n: int = mini(whole - taken, s2.available(good))
				if n > 0:
					s2.stock[good] = s2.stock_of(good) - n
					taken += n
				if taken >= whole:
					break
			e[0] -= float(taken)
			served = float(taken) / float(whole)
		e[0] = minf(e[0], 1.0 + want * 5.0) # a shortage does not pile up into a later binge
		e[1] = e[1] * decay + want * served
		e[2] = e[2] * decay + want
		state.pool[key2] = e
	# Residents follow happiness; taxes follow residents.
	var min_fill: float = data.reg_f("min_fill")
	var step: float = data.reg_f("residents_per_sec")
	var tax_floor: float = data.reg_f("tax_floor")
	var riot_below: float = data.reg_f("riot_below")
	var taxes: Array[float] = []
	taxes.resize(state.players.size())
	taxes.fill(0.0)
	var rioting: Array[int] = []
	rioting.resize(state.players.size())
	rioting.fill(0)
	for h2 in houses:
		var tier: Dictionary = data.region_tier(h2.tier)
		var total: float = 0.0
		var count: int = 0
		for g2 in (tier.get("goods", {}) as Dictionary).keys():
			var sat: float = pool_satisfaction(state, h2.owner, h2.district, str(g2)) if h2.covered else 0.0
			h2.needs[str(g2)] = sat
			total += sat
			count += 1
		for need2 in tier.get("services", []):
			total += float(h2.needs.get(str(need2), 0.0))
			count += 1
		h2.happiness = total / float(maxi(1, count))
		var cap: float = house_capacity(state, h2.tier)
		var target: float = maxf(1.0, cap * (min_fill + (1.0 - min_fill) * h2.happiness))
		h2.residents = move_toward(h2.residents, target, step)
		# Riots only where a market reaches the house and still brings too little, after a grace period.
		var settled: bool = state.tick_number - h2.last_sale_tick > data.tick_rate * roundi(data.reg_f("riot_grace_sec"))
		h2.riot = h2.covered and settled and h2.happiness < riot_below
		if h2.riot:
			rioting[h2.owner] += 1
		h2.status = "riot" if h2.riot else ("no_market" if not h2.covered else "ok")
		h2.status_good = ""
		if not h2.riot:
			var lux: float = 1.0 + data.reg_f("luxury_tax_bonus") * RegionsTrade.luxury_share(data, h2) if data.regions.has("luxury_tax_bonus") else 1.0
			taxes[h2.owner] += h2.residents * float(tier.get("tax", 1.0)) * (tax_floor + (1.0 - tax_floor) * h2.happiness) * lux / 60.0
	for p in state.players:
		if not p.active:
			continue
		p.tax_debt += taxes[p.player_id]
		var whole2: int = floori(p.tax_debt)
		if whole2 > 0:
			p.tax_debt -= float(whole2)
			p.money += whole2
			state.add_stat(p.player_id, "taxes", float(whole2))
		if rioting[p.player_id] > 0 and state.tick_number - p.riot_event_tick > state.data.tick_rate * 60:
			p.riot_event_tick = state.tick_number
			state.push_event(p.player_id, "riot", {"houses": rioting[p.player_id]})
