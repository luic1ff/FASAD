extends SceneTree
# «Регионы»: the economy has no dead ends.
# 1) Data graph: starting from Селяне with no goods at all, every building, every tier upgrade and
#    every town hall level becomes reachable using only your own production (deposits count as
#    "somewhere on the map", the trader is not needed). Every good a tier wants is producible by then.
#    Every recipe input is produced by something and every product is used by something.
# 2) Live: a town that spent all its boards can still build a lumberjack and a sawmill and gets
#    boards back; a region without a storehouse explains why nothing can be built there; the trader
#    sells what you lack into your storehouse, dearer than he buys, and the price goes up for all.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Regions = preload("res://src/sim/regions.gd")
const RegionsTrade = preload("res://src/sim/regions_trade.gd")

var _state: WorldStateScript = null
var _failed: bool = false


func _fail(msg: String) -> void:
	if not _failed:
		printerr("FAIL: ", msg)
		_failed = true
	quit(1)


func _initialize() -> void:
	var data: GameDataScript = GameDataScript.new()
	if not data.load_all("regions"):
		_fail("regions data does not load")
		return
	if not _check_graph(data):
		return
	if not _check_live():
		return
	print("SUCCESS: regions economy test passed.")
	quit(0)


# --- 1. data graph -------------------------------------------------------------------------------

func _recipe(def: Dictionary) -> Dictionary:
	return def.get("recipe", {}) as Dictionary


func _check_graph(data: GameDataScript) -> bool:
	var ids: Array[String] = []
	for k in data.buildings.keys():
		if not data.is_basement(str(k)) and str(k) != "town_hall":
			ids.append(str(k))
	var made: Dictionary = {} # goods you can make yourself
	var built: Dictionary = {}
	var tier: int = 1 # highest resident tier you have (1 = Селяне)
	var hall: int = 1
	var log: PackedStringArray = []
	var changed: bool = true
	while changed:
		changed = false
		for id in ids:
			if built.has(id):
				continue
			var def: Dictionary = data.building_def(id)
			if data.unlock_tier(id) > tier:
				continue
			if int(def.get("workforce", 0)) > tier - 1: # workers of that tier must exist
				continue
			var ok: bool = true
			for g in data.materials_of(id).keys():
				if not made.has(str(g)):
					ok = false
			for g2 in (_recipe(def).get("inputs", {}) as Dictionary).keys():
				if not made.has(str(g2)):
					ok = false
			if not ok:
				continue
			built[id] = tier
			changed = true
			log.append("%s@%d" % [id, tier])
			for g3 in (_recipe(def).get("outputs", {}) as Dictionary).keys():
				made[str(g3)] = true
		# Tier upgrade: needs its upgrade materials and the goods/services the current tier wants.
		if tier < data.region_tier_count():
			var cur: Dictionary = data.region_tier(tier - 1)
			var ok2: bool = true
			for g4 in (cur.get("upgrade", {}) as Dictionary).keys():
				if not made.has(str(g4)):
					ok2 = false
			for g5 in (cur.get("goods", {}) as Dictionary).keys():
				if not made.has(str(g5)):
					ok2 = false
			for svc in cur.get("services", []):
				if not _service_built(data, built, str(svc)):
					ok2 = false
			if ok2:
				tier += 1
				changed = true
				log.append("TIER %d" % tier)
		if hall < data.hall_level_count():
			var lvl: Dictionary = data.hall_level(hall)
			var ok3: bool = tier >= int(lvl.get("need_tier", 1))
			for g6 in (lvl.get("upgrade", {}) as Dictionary).keys():
				if not made.has(str(g6)):
					ok3 = false
			if ok3:
				hall += 1
				changed = true
				log.append("HALL %d" % hall)
	print("ECONOMY PATH ", " > ".join(log))
	for id2 in ids:
		if not built.has(id2):
			var def2: Dictionary = data.building_def(id2)
			_fail("building '%s' is never reachable (unlock tier %d, workers of tier %d, materials %s, inputs %s)" % [id2, data.unlock_tier(id2), int(def2.get("workforce", 0)) + 1, data.materials_of(id2), _recipe(def2).get("inputs", {})])
			return false
	if tier < data.region_tier_count():
		_fail("resident tier %d is never reached" % (tier + 1))
		return false
	if hall < data.hall_level_count():
		_fail("town hall level %d is never reached" % (hall + 1))
		return false
	# Every tier's wants are producible no later than that tier exists.
	for t in range(data.region_tier_count()):
		for g7 in (data.region_tier(t).get("goods", {}) as Dictionary).keys():
			if not made.has(str(g7)):
				_fail("tier %d wants '%s' but nobody makes it" % [t + 1, g7])
				return false
	# The wood chain itself must not need boards: a town with zero boards must never be stuck.
	for id3 in ["lumberjack", "lumber_camp"]:
		if not data.materials_of(id3).is_empty():
			_fail("'%s' needs materials %s: a town with no boards is stuck" % [id3, data.materials_of(id3)])
			return false
	# No orphan goods: every input is produced somewhere, every product is wanted somewhere.
	var used: Dictionary = {}
	for t2 in range(data.region_tier_count()):
		var td: Dictionary = data.region_tier(t2)
		for g8 in (td.get("goods", {}) as Dictionary).keys():
			used[str(g8)] = true
		for g9 in (td.get("upgrade", {}) as Dictionary).keys():
			used[str(g9)] = true
		for g10 in (td.get("luxury", {}) as Dictionary).keys():
			used[str(g10)] = true
	for l in range(1, data.hall_level_count() + 1):
		for g11 in (data.hall_level(l).get("upgrade", {}) as Dictionary).keys():
			used[str(g11)] = true
	for k2 in data.buildings.keys():
		var d2: Dictionary = data.building_def(str(k2))
		for g12 in data.materials_of(str(k2)).keys():
			used[str(g12)] = true
		for g13 in (_recipe(d2).get("inputs", {}) as Dictionary).keys():
			used[str(g13)] = true
	for g14 in (data.reg_dict("trader").get("goods", {}) as Dictionary).keys():
		used[str(g14)] = true
	for id4 in ids:
		for g15 in (_recipe(data.building_def(id4)).get("outputs", {}) as Dictionary).keys():
			if not used.has(str(g15)):
				_fail("'%s' makes '%s' but nobody needs it" % [id4, g15])
				return false
	# Nothing opens before it is useful: a building's product must be wanted (by residents, an upgrade,
	# the town hall, or as an input/material of something open) no later than the building unlocks.
	var first: Dictionary = {} # good -> lowest tier that needs it
	for t3 in range(data.region_tier_count()):
		var td2: Dictionary = data.region_tier(t3)
		for g16 in (td2.get("goods", {}) as Dictionary).keys():
			first[str(g16)] = mini(int(first.get(str(g16), 99)), t3 + 1)
		for g17 in (td2.get("upgrade", {}) as Dictionary).keys():
			first[str(g17)] = mini(int(first.get(str(g17), 99)), t3 + 1)
		for g18 in (td2.get("luxury", {}) as Dictionary).keys():
			first[str(g18)] = mini(int(first.get(str(g18), 99)), t3 + 1)
	for l2 in range(1, data.hall_level_count() + 1):
		var lv: Dictionary = data.hall_level(l2)
		for g19 in (lv.get("upgrade", {}) as Dictionary).keys():
			first[str(g19)] = mini(int(first.get(str(g19), 99)), int(lv.get("need_tier", 1)))
	var users: Array[String] = ids.duplicate()
	users.append_array(data.under_rooms())
	for u in users:
		var tu: int = data.unlock_tier(u)
		for g20 in (_recipe(data.building_def(u)).get("inputs", {}) as Dictionary).keys():
			first[str(g20)] = mini(int(first.get(str(g20), 99)), tu)
		for g21 in data.materials_of(u).keys():
			first[str(g21)] = mini(int(first.get(str(g21), 99)), tu)
	for id5 in ids:
		for g22 in (_recipe(data.building_def(id5)).get("outputs", {}) as Dictionary).keys():
			if int(first.get(str(g22), 99)) > data.unlock_tier(id5):
				_fail("'%s' opens at tier %d but nobody needs '%s' before tier %d: it clutters the build bar" % [id5, data.unlock_tier(id5), g22, int(first.get(str(g22), 99))])
				return false
	# Each tier wants only goods whose whole chain is open by then.
	for t4 in range(data.region_tier_count()):
		for g23 in (data.region_tier(t4).get("goods", {}) as Dictionary).keys():
			for id6 in ids:
				if (_recipe(data.building_def(id6)).get("outputs", {}) as Dictionary).has(g23) and data.unlock_tier(id6) > t4 + 1:
					_fail("tier %d wants '%s' but '%s' opens only at tier %d" % [t4 + 1, g23, id6, data.unlock_tier(id6)])
					return false
	return true


func _service_built(data: GameDataScript, built: Dictionary, need: String) -> bool:
	for id in built.keys():
		if str((data.building_def(str(id)).get("service", {}) as Dictionary).get("need", "")) == need:
			return true
	return false


# --- 2. live -------------------------------------------------------------------------------------

func _cmd(pid: int, action: String, args: Dictionary) -> Dictionary:
	var cmd: Dictionary = args.duplicate()
	cmd["player_id"] = pid
	cmd["action"] = action
	return Commands.apply_command(_state, cmd)


func _run(seconds: int) -> void:
	for _i in range(_state.data.tick_rate * seconds):
		TickEngine.tick(_state)


func _land_near(near: Vector2i) -> Vector2i:
	for r in range(60):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				var t: Vector2i = near + Vector2i(dx, dy)
				var ok: bool = true
				for yy in range(-6, 7):
					for xx in range(-6, 7):
						if not _state.map.is_land(t + Vector2i(xx, yy)):
							ok = false
				if ok:
					return t
	return near


func _site(pid: int, type_id: String, near: Vector2i) -> Dictionary:
	for r in range(30):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				var t: Vector2i = near + Vector2i(dx, dy)
				for rot in range(4):
					if Commands.build_block_reason(_state, pid, type_id, t, rot) == "":
						return {"x": t.x, "y": t.y, "rot": rot}
	return {}


func _build(pid: int, type_id: String, near: Vector2i) -> WorldStateScript.BuildingState:
	var site: Dictionary = _site(pid, type_id, near)
	if site.is_empty():
		_fail("no site for %s: %s" % [type_id, Commands.build_block_reason(_state, pid, type_id, near, 0)])
		return null
	var res: Dictionary = _cmd(pid, "build", {"building_id": type_id, "x": site["x"], "y": site["y"], "rot": site["rot"]})
	if not bool(res.get("ok", false)):
		_fail("build %s: %s" % [type_id, res])
		return null
	return _state.building(int(res["building_id"]))



var _houses: Array[WorldStateScript.BuildingState] = []


func _tick_people() -> void:
	for h in _houses:
		h.residents = 4.0
		h.riot = false
	_run(1)


func _check_live() -> bool:
	_state = WorldStateScript.new()
	if not _state.initialize("regions"):
		_fail("regions world does not initialize")
		return false
	if not _state.activate_player(0):
		_fail("activate failed")
		return false
	var home: Vector2i = _land_near(_state.map.start_tiles[0])
	if not bool(_cmd(0, "found_town", {"x": home.x, "y": home.y}).get("ok", false)):
		_fail("found_town failed: %s" % _cmd(0, "found_town", {"x": home.x, "y": home.y}))
		return false
	var hall: WorldStateScript.BuildingState = _state.building(_state.players[0].hq_id)
	var region: int = hall.district
	_state.players[0].money = 20000
	var hy: int = hall.tile.y + 2
	_cmd(0, "build_road", {"x": home.x - 13, "y": hy, "x2": home.x + 14, "y2": hy})
	for sx in [-12, -8, -4, 5, 9, 13]:
		_cmd(0, "build_road", {"x": home.x + int(sx), "y": hy - 7, "x2": home.x + int(sx), "y2": hy + 7})
	# Hands: three houses of Селяне (kept full; feeding them is not what this test is about).
	hall.stock["wood"] = 40
	for i in range(3):
		var h: WorldStateScript.BuildingState = _build(0, "house", home + Vector2i(2 + i, 4))
		if h == null:
			return false
		_houses.append(h)
	_tick_people()
	# Spend every board: the town must still be able to make more.
	hall.stock["wood"] = 0
	var p: WorldStateScript.PlayerState = _state.players[0]
	var jack: WorldStateScript.BuildingState = _build(0, "lumberjack", home + Vector2i(-6, 4))
	if jack == null:
		return false
	var mill: WorldStateScript.BuildingState = _build(0, "lumber_camp", home + Vector2i(-6, 7))
	if mill == null:
		return false
	var boards_before: int = int(Regions.goods_in(_state, 0, region).get("wood", 0))
	for _s in range(240):
		_tick_people()
	var boards_after: int = int(Regions.goods_in(_state, 0, region).get("wood", 0))
	if boards_after <= boards_before:
		_fail("lumberjack + sawmill made no boards from zero (%d -> %d)" % [boards_before, boards_after])
		return false
	print("BOARDS from zero in 4 min: ", boards_after)
	# A region without your storehouse says so instead of "0/6 boards".
	var other: int = -1
	for r in range(_state.districts.size()):
		if r != region and Regions.storages_in(_state, 0, r).is_empty():
			other = r
			break
	if other >= 0:
		var why: String = Regions.materials_reason(_state, 0, other, {"wood": 2})
		if why.find("нет вашей ратуши") < 0:
			_fail("no-storehouse reason is unclear: '%s'" % why)
			return false
	var lack: String = Regions.materials_reason(_state, 0, region, {"brick": 5})
	if lack.find("купца") < 0:
		_fail("shortage reason does not say where to get it: '%s'" % lack)
		return false
	# Buying from the trader.
	hall.stock["wood"] = 30
	_state.data.buildings["trade_post"]["buildable"] = true # only old saves have one now
	var post: WorldStateScript.BuildingState = _build(0, "trade_post", home + Vector2i(10, 0))
	if post == null:
		return false
	var res: Dictionary = _cmd(0, "set_trade", {"x": post.tile.x, "y": post.tile.y, "good": "brick", "keep": 12, "buy": 1})
	if not bool(res.get("ok", false)):
		_fail("set_trade buy: %s" % res)
		return false
	if not post.trade.is_empty() or int(post.trade_buy.get("brick", 0)) != 12:
		_fail("buy order not stored: sell %s buy %s" % [post.trade, post.trade_buy])
		return false
	var sell_price: int = RegionsTrade.price_of(_state, "brick")
	var buy_price: int = RegionsTrade.buy_price_of(_state, "brick")
	if buy_price <= sell_price:
		_fail("trader sells brick for %d but buys for %d: an endless money loop" % [buy_price, sell_price])
		return false
	var money0: int = p.money
	var factor0: float = float(_state.market["brick"])
	for _s2 in range(20):
		_tick_people()
	var bricks: int = int(Regions.goods_in(_state, 0, region).get("brick", 0))
	if bricks < 12:
		_fail("trader brought only %d bricks, wanted 12" % bricks)
		return false
	if p.money >= money0:
		_fail("buying bricks cost nothing")
		return false
	if float(_state.market["brick"]) <= factor0:
		_fail("buying did not raise the shared price")
		return false
	if _state.stat_last_minute(0, "imports") <= 0.0:
		_fail("imports are not counted in the report")
		return false
	# Switching the same good to selling drops the buy order.
	_cmd(0, "set_trade", {"x": post.tile.x, "y": post.tile.y, "good": "brick", "keep": 20})
	if not post.trade_buy.is_empty() or int(post.trade.get("brick", -1)) != 20:
		_fail("switching brick to selling kept the buy order")
		return false
	print("TRADER brick buy $%d sell $%d, bought %d" % [buy_price, sell_price, bricks])
	return true
