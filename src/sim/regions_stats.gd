extends RefCounted
# Statistics of the «Регионы» mode (the statistics window): what each town hall's land makes, stores,
# earns and houses right now, and one sample per game minute for the charts. Owner only: a report is
# built when its player asks for it (NetService.request_stats), it is never part of a snapshot.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")
const Regions = preload("res://src/sim/regions.gd")

const HISTORY_MIN: int = 90 # minutes of samples kept
const LOAD_SEC: float = 45.0 # a building's load is its working time smoothed over about this long
const SALES_SEC: int = 60


# Once a second: how busy every workshop is, old sales out of the log, a sample every minute.
static func update(state: WorldStateScript) -> void:
	var k: float = 1.0 - exp(-1.0 / LOAD_SEC)
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		var need: int = state.data.workers_of(b.type_id)
		var crew: float = 1.0 if need <= 0 else float(b.staff) / float(need)
		var busy: bool = b.running and b.status == "ok" and not b.paused and not b.blueprint
		b.work_load = lerpf(b.work_load, crew if busy else 0.0, k)
	var now: int = state.current_second()
	while not state.sales_log.is_empty() and int(state.sales_log[0][0]) <= now - SALES_SEC:
		state.sales_log.pop_front()
	if now > 0 and now % 60 == 0:
		_sample(state, now / 60)


static func _sample(state: WorldStateScript, minute: int) -> void:
	for p in state.players:
		if not p.active or p.hq_id < 0:
			continue
		var halls: Dictionary = {}
		var econ: Dictionary = economy(state, p.player_id)
		for id in econ.keys():
			var goods: Dictionary = {}
			for g in (econ[id]["goods"] as Dictionary).keys():
				var v: Array = econ[id]["goods"][g]
				goods[g] = [v[0], snappedf(float(v[2]) + float(v[3]), 0.1), v[4]]
			var people: Array = []
			for t in econ[id]["tiers"]:
				people.append(roundi(float(t[1])))
			halls[id] = {"g": goods, "p": people}
		p.stats_history.append({"m": minute, "h": halls})
		while p.stats_history.size() > HISTORY_MIN:
			p.stats_history.pop_front()


# The town hall a building belongs to: the one whose radius holds it (relatively nearest), else the nearest.
static func _hall_of(halls: Array, b: WorldStateScript.BuildingState) -> int:
	var c: Vector2 = Regions.rect_center(Rect2i(b.tile, b.size))
	var best: int = -1
	var best_d: float = INF
	for h_var in halls:
		var h: Dictionary = h_var
		var d: float = c.distance_to(Vector2(float(h["cx"]), float(h["cy"])))
		var score: float = d / float(h["r_out"]) if d <= float(h["r_out"]) + 1.0 else 1000.0 + d
		if score < best_d:
			best_d = score
			best = int(h["id"])
	return best


static func _own_halls(state: WorldStateScript, pid: int) -> Array:
	var out: Array = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and not b.under and not b.blueprint and state.data.building_def(b.type_id).has("hall"):
			var h: Dictionary = Regions.hall_entry(state.data, b.type_id, pid, b.level, Rect2i(b.tile, b.size))
			h["id"] = b.id
			h["region"] = b.district
			h["x"] = b.tile.x
			h["y"] = b.tile.y
			out.append(h)
	return out


# Per town hall of `pid` (id -> ...):
#   goods {good: [made/min, made/min at full work, used by workshops/min, wanted by residents/min, in store, room for]}
#   tiers [[houses, residents, capacity, happiness sum, hands, hands at work, taxes/min, {need: sum}], ...]
#   makers [[id, type, x, y, status, status good, load, paused, hands, workers], ...] every workshop
#   upkeep {type: [count, money/min]}
static func economy(state: WorldStateScript, pid: int) -> Dictionary:
	var data: GameDataScript = state.data
	var halls: Array = _own_halls(state, pid)
	var out: Dictionary = {}
	for h in halls:
		var tiers: Array = []
		for _t in range(data.region_tier_count()):
			tiers.append([0, 0.0, 0, 0.0, 0.0, 0, 0.0, {}])
		out[int(h["id"])] = {"goods": {}, "tiers": tiers, "makers": [], "upkeep": {}}
	if halls.is_empty():
		return out
	var per_resident: float = data.reg_f("workforce_per_resident")
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != pid or b.blueprint:
			continue
		var e: Dictionary = out[_hall_of(halls, b)]
		var goods: Dictionary = e["goods"]
		var def: Dictionary = data.building_def(b.type_id)
		var upkeep: float = float(def.get("upkeep_per_min", 0.0)) * (data.bal_f("paused_upkeep_factor") if b.paused else 1.0)
		if upkeep > 0.0:
			var u: Array = (e["upkeep"] as Dictionary).get(b.type_id, [0, 0.0])
			e["upkeep"][b.type_id] = [int(u[0]) + 1, float(u[1]) + upkeep]
		if data.workers_of(b.type_id) > 0:
			var wt: Array = e["tiers"][clampi(int(def.get("workforce", 0)), 0, data.region_tier_count() - 1)]
			wt[5] = int(wt[5]) + b.staff
		if def.has("recipe"):
			var recipe: Dictionary = def["recipe"]
			var cycles: float = 60.0 / float(recipe["cycle_sec"])
			for g in (recipe.get("outputs", {}) as Dictionary).keys():
				var full: float = float(recipe["outputs"][g]) * cycles
				_add(goods, str(g), 0, full * b.work_load)
				_add(goods, str(g), 1, full)
			for g2 in (recipe.get("inputs", {}) as Dictionary).keys():
				_add(goods, str(g2), 2, float(recipe["inputs"][g2]) * cycles * (0.0 if b.paused else 1.0))
			(e["makers"] as Array).append([b.id, b.type_id, b.tile.x, b.tile.y, b.status, b.status_good, snappedf(b.work_load, 0.01), b.paused, b.staff, data.workers_of(b.type_id)])
		if b.pool == b.id: # the shared stock counts once
			var room: int = state.capacity(b)
			for g3 in data.goods.keys():
				if data.accepts_good(b.type_id, str(g3)) and (b.stock_of(str(g3)) > 0 or goods.has(g3)):
					_add(goods, str(g3), 4, float(b.stock_of(str(g3))))
			e["room"] = int(e.get("room", 0)) + room
		if Regions.is_house(state, b):
			var t: Array = e["tiers"][b.tier]
			t[0] = int(t[0]) + 1
			t[1] = float(t[1]) + b.residents
			t[2] = int(t[2]) + roundi(Regions.house_capacity(state, b.tier)) + int(Regions.optional_bonus(data, b.tier, b.needs)["room"])
			t[3] = float(t[3]) + b.happiness
			t[4] = float(t[4]) + b.residents * per_resident
			t[6] = float(t[6]) + b.tax_per_min
			for n in Regions.tier_needs(data, b.tier) + Regions.tier_options(data, b.tier):
				t[7][n] = float((t[7] as Dictionary).get(n, 0.0)) + float(b.needs.get(n, 0.0))
			if b.covered:
				var rates: Dictionary = data.region_tier(b.tier).get("goods", {})
				for g4 in rates.keys():
					_add(goods, str(g4), 3, b.residents * float(rates[g4]))
	for id in out.keys():
		for g5 in (out[id]["goods"] as Dictionary).keys():
			var v: Array = out[id]["goods"][g5]
			for i in range(4):
				v[i] = snappedf(float(v[i]), 0.1)
			v[4] = roundi(float(v[4]))
			v[5] = int(out[id].get("room", 0))
	return out


static func _add(goods: Dictionary, good: String, slot: int, amount: float) -> void:
	if not goods.has(good):
		goods[good] = [0.0, 0.0, 0.0, 0.0, 0.0, 0]
	goods[good][slot] = float(goods[good][slot]) + amount


# Everything the statistics window shows to `pid`; history only after minute `since` (the client keeps the rest).
static func report(state: WorldStateScript, pid: int, since: int) -> Dictionary:
	var econ: Dictionary = economy(state, pid)
	var halls: Array = _own_halls(state, pid)
	var rows: Array = []
	for h in halls:
		rows.append({"id": h["id"], "kind": h["kind"], "level": h["level"], "region": h["region"], "x": h["x"], "y": h["y"]})
	var sales: Dictionary = {} # hall -> kind -> good -> [units, money]
	for s_var in state.sales_log:
		var s: Array = s_var
		if int(s[1]) != pid:
			continue
		var b: WorldStateScript.BuildingState = state.building(int(s[2]))
		if b == null:
			continue
		var hall: int = _hall_of(halls, b)
		if not sales.has(hall):
			sales[hall] = {"store": {}, "trade": {}, "buy": {}}
		var of_kind: Dictionary = sales[hall][s[3]]
		var row: Array = of_kind.get(s[4], [0, 0.0])
		of_kind[s[4]] = [int(row[0]) + 1, float(row[1]) + float(s[5])]
	var on_sale: Dictionary = {} # good -> trade posts that sell it
	for b_var in state.buildings.values():
		var post: WorldStateScript.BuildingState = b_var
		if post.owner == pid and not post.blueprint and bool(state.data.building_def(post.type_id).get("trader", false)):
			for g in post.trade.keys():
				on_sale[g] = int(on_sale.get(g, 0)) + 1
	var history: Array = []
	for sample in state.players[pid].stats_history:
		if int(sample["m"]) > since:
			history.append(sample)
	var trucks: int = state.trucks_of(pid)
	return {
		"player": pid, "minute": floori(float(state.current_second()) / 60.0), "halls": rows, "econ": econ, "sales": sales,
		"market": state.market.duplicate(), "on_sale": on_sale, "history": history,
		"trucks": [trucks, float(trucks) * state.data.bal_f("truck_upkeep_per_min")],
		"construction": roundi(state.stat_last_minute(pid, "construction")),
		"laundered": roundi(state.stat_last_minute(pid, "laundered")),
	}
