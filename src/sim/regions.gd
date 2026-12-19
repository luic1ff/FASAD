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
const Logistics = preload("res://src/sim/logistics.gd")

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


# Halls as `pid` draws with them: the standing ones and their own mini halls on paper.
static func plan_halls(state: WorldStateScript, pid: int) -> Array:
	var out: Array = halls_of_state(state)
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.blueprint and b.owner == pid and state.data.building_def(b.type_id).has("hall"):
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
# `plan` = a drawing on paper: roads and the number of mini halls are checked when it is built.
static func site_reason(map: CityMapScript, data: GameDataScript, halls: Array, pid: int, type_id: String, rect: Rect2i, rot: int, plan: bool = false) -> String:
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
			if map.trader_at(t) >= 0:
				return "здесь поселение купца"
	var zone: String = str(def.get("zone", "inner"))
	if zone == "road": # mini town hall: anywhere your road reaches, clear of rivals
		if not plan and not _own_road_beside(map, rect, pid):
			return "нужна ваша дорога рядом, с любой стороны"
		if not plan and minis_owned(halls, pid) >= minis_allowed(data, halls, pid):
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
	if not plan and map.any_access(rect, rot).x < 0:
		return "рядом нужна дорога, с любой стороны"
	return ""


static func _own_road_beside(map: CityMapScript, rect: Rect2i, pid: int) -> bool:
	for y in range(rect.position.y - 1, rect.end.y + 1):
		for x in range(rect.position.x - 1, rect.end.x + 1):
			var side_x: bool = x < rect.position.x or x >= rect.end.x
			var side_y: bool = y < rect.position.y or y >= rect.end.y
			if side_x != side_y and map.is_road(Vector2i(x, y)) and map.road_owner_at(Vector2i(x, y)) == pid:
				return true
	return false


# The region whose storehouses a building belongs to: the one of the town that covers the tile, so a
# house just over the border still lives with the town hall next to it.
static func town_region(map: CityMapScript, halls: Array, pid: int, t: Vector2i) -> int:
	var own: int = map.district_at(t)
	var best: int = own
	var best_d: float = INF
	for h_var in halls:
		var h: Dictionary = h_var
		var c: Vector2 = Vector2(float(h["cx"]), float(h["cy"]))
		var d: float = Vector2(t).distance_to(c)
		if int(h["owner"]) != pid or d > float(h["r_out"]):
			continue
		var r: int = map.district_at(Vector2i(floori(c.x), floori(c.y)))
		if r == own:
			return own
		if d < best_d:
			best_d = d
			best = r
	return best


# Where the materials of a new building come from. A mini town hall in a region where you own no hall
# yet is paid for by the town hall's storehouses, or no second region could ever be settled.
static func pay_region(map: CityMapScript, data: GameDataScript, halls: Array, pid: int, type_id: String, t: Vector2i) -> int:
	if not data.building_def(type_id).has("hall"):
		return town_region(map, halls, pid, t)
	var own: int = map.district_at(t)
	var home: int = own
	for h_var in halls:
		var h: Dictionary = h_var
		if int(h["owner"]) != pid:
			continue
		var r: int = map.district_at(Vector2i(floori(float(h["cx"])), floori(float(h["cy"]))))
		if r == own:
			return own
		if str(h["kind"]) == "town":
			home = r
	return home


# ---------------------------------------------------------------- dragging out a strip of buildings (shared)

# Anchors of the buildings a drag from a to b lays out: one row or two side by side, never three, so
# that every one of them can have a road.
static func strip_anchors(map: CityMapScript, size: Vector2i, rot: int, a: Vector2i, b: Vector2i, most: int) -> Array[Vector2i]:
	var s: Vector2i = map.footprint(a, size, rot).size
	var n: Vector2i = Vector2i(floori(float(absi(b.x - a.x)) / float(s.x)) + 1, floori(float(absi(b.y - a.y)) / float(s.y)) + 1)
	if absi(b.x - a.x) >= absi(b.y - a.y):
		n.y = mini(n.y, 2)
	else:
		n.x = mini(n.x, 2)
	var dir: Vector2i = Vector2i(1 if b.x >= a.x else -1, 1 if b.y >= a.y else -1)
	var out: Array[Vector2i] = []
	var along_x: bool = n.x >= n.y
	for i in range(n.x if along_x else n.y):
		for j in range(n.y if along_x else n.x):
			if out.size() < most:
				out.append(a + (Vector2i(i, j) if along_x else Vector2i(j, i)) * s * dir)
	return out


# Turns a building of a strip towards a road without changing its footprint.
static func strip_rotation(map: CityMapScript, size: Vector2i, rot: int, anchor: Vector2i) -> int:
	for turn in range(4):
		if turn % 2 == 1 and size.x != size.y:
			continue
		var r: int = (rot + turn) % 4
		if map.front_access(map.footprint(anchor, size, r), r).x >= 0:
			return r
	return rot


static func drag_rect(a: Vector2i, b: Vector2i) -> Rect2i:
	var lo: Vector2i = a.min(b)
	return Rect2i(lo, a.max(b) - lo + Vector2i.ONE)


# What tearing a building down gives back: {"money": n, "materials": {good: n}}.
static func refund_of(data: GameDataScript, type_id: String, tier: int) -> Dictionary:
	var share: float = data.reg_f("demolish_refund")
	var sum: Dictionary = data.materials_of(type_id).duplicate()
	if bool(data.building_def(type_id).get("house", false)):
		for t in range(tier): # the upgrades went into the house too
			var up: Dictionary = data.region_tier(t).get("upgrade", {})
			for g in up.keys():
				sum[g] = float(sum.get(g, 0)) + float(up[g])
	var back: Dictionary = {}
	for g2 in sum.keys():
		var n: int = roundi(float(sum[g2]) * share)
		if n > 0:
			back[g2] = n
	return {"money": roundi(float(data.building_def(type_id).get("cost", 0)) * share), "materials": back}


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
			if map.trader_at(t) >= 0:
				return "здесь поселение купца"
	var r: Vector2 = hall_radii(data, "town_hall", 1)
	return overlap_reason(halls, pid, rect_center(rect), r.y, map)


static func road_tile_reason(map: CityMapScript, t: Vector2i) -> String:
	if not map.in_bounds(t) or map.terrain_at(t) == CityMapScript.SEA:
		return "дорогу в море не проложить"
	if map.is_road(t):
		return "здесь уже дорога"
	if map.trader_at(t) >= 0:
		return "здесь поселение купца: дорога подходит к нему с любой стороны"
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
	if map.is_mountain(t):
		return data.reg_i("tunnel_cost")
	return data.reg_i("bridge_cost") if map.terrain_at(t) == CityMapScript.RIVER else data.reg_i("road_cost")


# Bricks a road tile takes: only tunnels through mountains need them.
static func road_tile_bricks(data: GameDataScript, map: CityMapScript, t: Vector2i) -> int:
	return data.reg_i("tunnel_bricks") if map.is_mountain(t) else 0


# ---------------------------------------------------------------- storehouses of a region

static func storages_in(state: WorldStateScript, pid: int, region: int) -> Array[WorldStateScript.BuildingState]:
	var out: Array[WorldStateScript.BuildingState] = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and b.pool == b.id and b.district == region: # one building speaks for the whole town
			out.append(b)
	return out


# Town hall first, then mini halls, then warehouses.
static func _storage_rank(state: WorldStateScript, b: WorldStateScript.BuildingState) -> int:
	return int({"town": 0, "mini": 1}.get(str(state.data.building_def(b.type_id).get("hall", "")), 2))


# The town hall, mini town halls and warehouses of one region that a road connects share one stock: the
# very same dictionaries. A warehouse is only a nearer place to unload. Call after anything that
# changes roads or storehouses, and after loading a match. `pool` is the id of the hall in charge.
static func refresh_pools(state: WorldStateScript) -> void:
	var all: Array[WorldStateScript.BuildingState] = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if not b.under and not b.blueprint and bool(state.data.building_def(b.type_id).get("storage_all", false)):
			all.append(b)
	all.sort_custom(func(a: WorldStateScript.BuildingState, c: WorldStateScript.BuildingState) -> bool:
		var ra: int = _storage_rank(state, a)
		var rc: int = _storage_rank(state, c)
		return a.id < c.id if ra == rc else ra < rc)
	var heads: Array[WorldStateScript.BuildingState] = []
	var claimed: Dictionary = {} # pools whose head is gone -> already taken over
	for b2 in all:
		# Whose goods are in b2.stock: its own, or a copy / reference of the old head's.
		var owns: bool = b2.pool == -1 or b2.pool == b2.id
		if not owns and not state.buildings.has(b2.pool) and not claimed.has(b2.pool):
			claimed[b2.pool] = true
			owns = true
		var goods: Dictionary = b2.stock if owns else {}
		var head: WorldStateScript.BuildingState = null
		for h in heads:
			if h.owner == b2.owner and h.district == b2.district and state.map.same_network(h.access, b2.access):
				head = h
				break
		if head == null:
			b2.stock = goods
			b2.reserved_in = {}
			b2.reserved_out = {}
			b2.pool = b2.id if _storage_rank(state, b2) < 2 else -1 # a warehouse without a hall waits for a road
			if b2.pool >= 0:
				heads.append(b2)
			continue
		if not is_same(goods, head.stock):
			for g in goods.keys():
				head.stock[g] = head.stock_of(str(g)) + int(goods[g])
		b2.stock = head.stock
		b2.reserved_in = head.reserved_in
		b2.reserved_out = head.reserved_out
		b2.pool = head.id
	# Reservations start again from what the trucks are doing.
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.is_idle():
			continue
		var src: WorldStateScript.BuildingState = state.building(t.source_id)
		var dst: WorldStateScript.BuildingState = state.building(t.dest_id)
		if t.phase == "to_source" and src != null and all.has(src):
			src.reserved_out[t.good] = int(src.reserved_out.get(t.good, 0)) + t.amount
		if dst != null and all.has(dst):
			dst.reserved_in[t.good] = int(dst.reserved_in.get(t.good, 0)) + t.amount


# Before a storehouse goes: its trucks turn to the nearest one that shares the stock.
static func redirect_trucks(state: WorldStateScript, gone: WorldStateScript.BuildingState) -> void:
	var next: WorldStateScript.BuildingState = null
	var best: int = 1 << 30
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b != gone and b.pool >= 0 and b.pool == gone.pool:
			var d: int = state.map.road_distance(b.access, gone.access)
			if d < best:
				best = d
				next = b
	if next == null:
		return
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.source_id == gone.id:
			t.source_id = next.id
			if t.phase == "to_source":
				Logistics._set_path(state, t, next.access)
		if t.dest_id == gone.id:
			t.dest_id = next.id
			if t.phase == "to_dest":
				Logistics._set_path(state, t, next.access)


# Puts goods into the region's stock, as far as there is room.
static func give(state: WorldStateScript, pid: int, region: int, materials: Dictionary) -> void:
	for g in materials.keys():
		var left: int = int(materials[g])
		for s in storages_in(state, pid, region):
			var n: int = clampi(state.free_space(s, str(g)), 0, left)
			if n > 0:
				s.stock[g] = s.stock_of(str(g)) + n
				left -= n


# A finished building: its town and, for a storehouse, the shared stock.
static func settle(state: WorldStateScript, b: WorldStateScript.BuildingState) -> void:
	if not state.data.building_def(b.type_id).has("hall"):
		b.district = maxi(0, town_region(state.map, halls_of_state(state), b.owner, b.tile))
	if bool(state.data.building_def(b.type_id).get("storage_all", false)):
		refresh_pools(state)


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
		return "в этом регионе нет вашей ратуши: материалы берутся из её хранилища"
	var have: Dictionary = goods_in(state, pid, region)
	var short: PackedStringArray = []
	for g in materials.keys():
		var need: int = roundi(float(materials[g]))
		if int(have.get(g, 0)) < need:
			short.append("%s %d/%d" % [str((state.data.goods.get(g, {}) as Dictionary).get("name", g)).to_lower(), int(have.get(g, 0)), need])
	if short.is_empty():
		return ""
	return "не хватает в хранилище: " + ", ".join(short) + " — произведите или купите у купца"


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
		b.access = state.map.any_access(rect, b.rot)
	state.nets_dirty = true # underground rooms take the street door of their hatch
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.is_idle() and not state.map.is_road(t.tile):
			var hall: WorldStateScript.BuildingState = state.building(state.players[t.owner].hq_id)
			if hall != null and hall.access.x >= 0:
				t.tile = hall.access
				t.pos = Vector2(t.tile)
	refresh_pools(state)


# ---------------------------------------------------------------- houses

static func is_house(state: WorldStateScript, b: WorldStateScript.BuildingState) -> bool:
	return not b.blueprint and bool(state.data.building_def(b.type_id).get("house", false))


static func house_capacity(state: WorldStateScript, tier: int) -> float:
	return float(state.data.region_tier(tier).get("capacity", 4))


# Needs by choice of a tier: services, then goods sold by your speakeasies.
static func tier_options(data: GameDataScript, tier: int) -> Array[String]:
	var out: Array[String] = []
	for s in data.region_tier(tier).get("optional", []):
		out.append(str(s))
	for g in (data.region_tier(tier).get("luxury", {}) as Dictionary).keys():
		out.append(str(g))
	return out


# What the needs by choice bring this house now: {"tax", "happy", "room"} (shared with the client).
static func optional_bonus(data: GameDataScript, tier: int, needs: Dictionary) -> Dictionary:
	var all: Dictionary = data.reg_dict("optional_bonus")
	var out: Dictionary = {"tax": 0.0, "happy": 0.0, "room": 0}
	for need in tier_options(data, tier):
		var part: Dictionary = all.get(need, {})
		var share: float = float(needs.get(need, 0.0))
		out["tax"] = float(out["tax"]) + float(part.get("tax", 0.0)) * share
		out["happy"] = float(out["happy"]) + float(part.get("happy", 0.0)) * share
		if share > 0.9:
			out["room"] = int(out["room"]) + int(part.get("room", 0))
	return out


# What a tier must have: goods (with per-resident rates) and services.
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
	if b.under or (def.has("hall") and not b.blueprint):
		return "ратушу и подвалы не переносят"
	if rot < 0 or rot > 3 or not state.map.in_bounds(anchor):
		return "здесь нельзя"
	var halls: Array = plan_halls(state, b.owner) if b.blueprint else halls_of_state(state)
	var rect: Rect2i = state.map.footprint(anchor, state.data.building_size(b.type_id), rot)
	var reason: String = site_reason(state.map, state.data, halls, b.owner, b.type_id, rect, rot, b.blueprint)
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
	b.district = maxi(0, town_region(state.map, halls_of_state(state), b.owner, b.tile))
	for y2 in range(rect.position.y, rect.end.y):
		for x2 in range(rect.position.x, rect.end.x):
			state.tile_to_building[Vector2i(x2, y2)] = b.id
	refresh_access(state)


# ---------------------------------------------------------------- once a second

static func update(state: WorldStateScript) -> void:
	_hire(state)
	RegionsTrade.serve_luxury(state) # before _houses: taxes count the moonshine bonus
	_houses(state)
	RegionsTrade.update(state)


# The player's money per minute right now. Taxes and upkeep are the current rates, so a new building shows
# at once; trade comes and goes, so it is what the last minute brought. One-off spending is left out.
static func flow(state: WorldStateScript, pid: int) -> Dictionary:
	var data: GameDataScript = state.data
	var taxes: float = 0.0
	var upkeep: float = 0.0
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != pid or b.blueprint:
			continue
		taxes += b.tax_per_min
		upkeep += float(data.building_def(b.type_id).get("upkeep_per_min", 0.0)) * (data.bal_f("paused_upkeep_factor") if b.paused else 1.0)
	var out: Dictionary = {
		"taxes": roundi(taxes), "buildings": -roundi(upkeep), "trucks": -roundi(float(state.trucks_of(pid)) * data.bal_f("truck_upkeep_per_min")),
		"stores": roundi(state.stat_last_minute(pid, "sales")), "trade": roundi(state.stat_last_minute(pid, "trade")) - roundi(state.stat_last_minute(pid, "imports")),
		"laundered": roundi(state.stat_last_minute(pid, "laundered")),
	}
	var net: int = 0
	for k in out.keys():
		net += int(out[k])
	out["net"] = net
	out["once"] = roundi(state.stat_last_minute(pid, "construction"))
	return out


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
		for part in ["services", "optional"]:
			for need in data.region_tier(h.tier).get(part, []):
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
		var extra: Dictionary = optional_bonus(data, h2.tier, h2.needs)
		h2.happiness = minf(1.0, total / float(maxi(1, count)) + float(extra["happy"]))
		var cap: float = house_capacity(state, h2.tier) + float(extra["room"])
		var target: float = maxf(1.0, cap * (min_fill + (1.0 - min_fill) * h2.happiness))
		h2.residents = move_toward(h2.residents, target, step)
		# Riots only where a market reaches the house and still brings too little, after a grace period.
		var settled: bool = state.tick_number - h2.last_sale_tick > data.tick_rate * roundi(data.reg_f("riot_grace_sec"))
		h2.riot = h2.covered and settled and h2.happiness < riot_below
		if h2.riot:
			rioting[h2.owner] += 1
		h2.status = "riot" if h2.riot else ("no_market" if not h2.covered else "ok")
		h2.status_good = ""
		h2.tax_per_min = 0.0
		if not h2.riot:
			var lux: float = 1.0 + float(extra["tax"])
			h2.tax_per_min = h2.residents * float(tier.get("tax", 1.0)) * (tax_floor + (1.0 - tax_floor) * h2.happiness) * lux
			taxes[h2.owner] += h2.tax_per_min / 60.0
	for p in state.players:
		if not p.active:
			continue
		# Taxes and upkeep meet first: only what is left moves the money, up or down.
		p.tax_debt += taxes[p.player_id] - p.upkeep_debt
		state.add_stat(p.player_id, "taxes", taxes[p.player_id])
		state.add_stat(p.player_id, "upkeep", p.upkeep_debt)
		p.upkeep_debt = 0.0
		var whole2: int = int(p.tax_debt)
		p.tax_debt -= float(whole2)
		p.money += whole2
		if rioting[p.player_id] > 0 and state.tick_number - p.riot_event_tick > state.data.tick_rate * 60:
			p.riot_event_tick = state.tick_number
			state.push_event(p.player_id, "riot", {"houses": rioting[p.player_id]})
