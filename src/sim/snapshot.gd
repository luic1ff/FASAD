extends RefCounted
# Per-viewer snapshot. Only basic Variant types (Dictionary, Array, int, float, String, bool).
#
# Public: districts (census, residents' tier and needs), every street building's type/owner/tile,
# every truck's position (trucks are seen on the street).
# Private (viewer's own only): money and dirty money, stats, events, building stock/status/staff,
# basements, laundering, truck cargo, influence, heat and police cases per district.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Regions = preload("res://src/sim/regions.gd")
const Trader = preload("res://src/sim/trader.gd")
const RegionsTrade = preload("res://src/sim/regions_trade.gd")

# Keys allowed in another player's entries. Anything else is a fog-of-war leak.
const PUBLIC_PLAYER_KEYS: Array[String] = ["player_id", "active", "bot"] # "bot": everybody may know a seat is played by the computer
# level (town halls) and tier (houses) are seen from the street in «Регионы».
const PUBLIC_BUILDING_KEYS: Array[String] = ["id", "type", "x", "y", "w", "h", "rot", "owner", "level", "tier"]
const PUBLIC_TRUCK_KEYS: Array[String] = ["id", "owner", "x", "y"]
# District keys: public census + the viewer's own my_* standing. Never another player's influence, jobs, heat or case.
const DISTRICT_KEYS: Array[String] = [
	"index", "pop", "base_pop", "wealth", "land_price", "demand_per_min", "satisfaction", "labor", "employed", "wage",
	"tier", "max_tier", "start_tier", "tier_progress", "basic", "luxury", "next_basic",
	"my_influence", "my_jobs", "mine", "my_heat", "my_case", "my_heat_src",
]


static func build_snapshot(state: WorldStateScript, viewer: int) -> Dictionary:
	var snap: Dictionary = {}
	snap["tick"] = state.tick_number
	snap["tick_rate"] = state.data.tick_rate
	snap["viewer"] = viewer
	snap["mode"] = state.mode
	if state.is_regions(): # roads are laid by players: everyone sees them
		snap["road_version"] = state.map.road_version
		snap["roads"] = state.map.road_list()
		var market: Dictionary = {} # the neutral trader's prices are public: everyone sees the glut
		var market_buy: Dictionary = {}
		for g in state.market.keys():
			market[g] = RegionsTrade.price_of(state, str(g))
			market_buy[g] = RegionsTrade.buy_price_of(state, str(g))
		snap["market"] = market
		snap["market_buy"] = market_buy
		snap["winner"] = state.winner

	var players: Array = []
	for p in state.players:
		var e: Dictionary = {"player_id": p.player_id, "active": p.active, "bot": state.bots.has(p.player_id)}
		if p.player_id == viewer:
			e["money"] = p.money
			e["dirty"] = p.dirty
			e["unlocked_tier"] = state.unlocked_tier(p.player_id)
			e["dig_version"] = state.dig_version
			e["dug"] = state.dug_tiles(p.player_id) # your tunnels: nobody else ever gets them
			e["income_min"] = roundi(state.stat_last_minute(p.player_id, "sales"))
			e["upkeep_min"] = roundi(state.stat_last_minute(p.player_id, "upkeep"))
			e["wages_min"] = roundi(state.stat_last_minute(p.player_id, "wages"))
			e["construction_min"] = roundi(state.stat_last_minute(p.player_id, "construction"))
			e["dirty_min"] = roundi(state.stat_last_minute(p.player_id, "dirty"))
			e["laundered_min"] = roundi(state.stat_last_minute(p.player_id, "laundered"))
			e["trucks_total"] = state.trucks_of(p.player_id)
			e["events"] = p.events.duplicate(true)
			e["hq_id"] = p.hq_id
			if state.is_regions():
				_regions_private(state, p, e)
		players.append(e)
	snap["players"] = players

	var phase: String = state.day_phase()
	snap["hour"] = snappedf(state.clock_hour(), 0.01)
	snap["day"] = state.day_number()
	snap["phase"] = phase
	snap["day_length_min"] = state.data.bal_f("day_length_min")
	var districts: Array = []
	var cases: Array = []
	for d in state.districts:
		if state.is_regions(): # a region: your heat and case there; no city census
			var re: Dictionary = {"index": d.index}
			if viewer >= 0 and viewer < d.heat.size():
				re["my_heat"] = snappedf(d.heat[viewer], 0.1)
				re["my_case"] = _case(state, d, viewer)
				var src: Dictionary = {}
				for k in (d.heat_src[viewer] as Dictionary).keys():
					src[k] = snappedf(float(d.heat_src[viewer][k]), 0.1)
				re["my_heat_src"] = src
				if d.case_stage[viewer] != WorldStateScript.CASE_NONE or d.heat[viewer] >= 1.0:
					var row: Dictionary = _case(state, d, viewer)
					row.merge({"district": d.index, "name": d.name, "heat": snappedf(d.heat[viewer], 0.1), "src": src})
					cases.append(row)
			districts.append(re)
			continue
		var demand: Dictionary = {}
		var satisfaction: Dictionary = {}
		var needs: Array[String] = state.district_needs(d)
		for good in needs:
			demand[good] = TickEngine.demand_per_min(state, d, good, phase)
			satisfaction[good] = d.satisfaction(good)
		var next_basic: Array[String] = []
		if d.tier < d.max_tier:
			for g in state.data.tier_basic(d.tier + 1):
				if not state.data.tier_basic(d.tier).has(g):
					next_basic.append(g)
		var de: Dictionary = {
			"index": d.index, "pop": roundi(d.pop), "base_pop": roundi(d.base_pop), "wealth": snappedf(d.wealth, 0.01),
			"land_price": d.land_price, "demand_per_min": demand, "satisfaction": satisfaction,
			"labor": d.labor, "employed": d.employed, "wage": d.wage,
			"tier": d.tier, "max_tier": d.max_tier, "start_tier": d.start_tier, "tier_progress": snappedf(d.tier_progress, 0.01),
			"basic": state.data.tier_basic(d.tier), "luxury": state.data.tier_luxury(d.tier), "next_basic": next_basic,
		}
		if viewer >= 0 and viewer < d.influence.size(): # only your own standing; rivals' stays hidden
			de["my_influence"] = snappedf(d.influence[viewer], 0.1)
			de["my_jobs"] = d.jobs[viewer]
			de["mine"] = d.controller == viewer
			de["my_heat"] = snappedf(d.heat[viewer], 0.1)
			de["my_case"] = _case(state, d, viewer)
			if d.case_stage[viewer] != WorldStateScript.CASE_NONE:
				var crow: Dictionary = _case(state, d, viewer)
				crow.merge({"district": d.index, "heat": snappedf(d.heat[viewer], 0.1)})
				cases.append(crow)
		districts.append(de)
	snap["districts"] = districts
	if viewer >= 0 and viewer < players.size():
		(players[viewer] as Dictionary)["cases"] = cases

	var buildings: Array = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if (b.is_basement() or b.blueprint) and b.owner != viewer:
			continue # a cellar (or a plan on paper) is invisible to everyone but its owner
		var e: Dictionary = {"id": b.id, "type": b.type_id, "x": b.tile.x, "y": b.tile.y, "w": b.size.x, "h": b.size.y, "rot": b.rot, "owner": b.owner}
		if state.is_regions():
			if state.data.building_def(b.type_id).has("hall"):
				e["level"] = b.level
			elif Regions.is_house(state, b):
				e["tier"] = b.tier
		if b.owner == viewer and b.blueprint:
			e["blueprint"] = true
		if b.owner == viewer and state.is_regions() and Regions.is_house(state, b):
			e["residents"] = snappedf(b.residents, 0.1)
			e["happiness"] = snappedf(b.happiness, 0.01)
			e["needs"] = b.needs.duplicate()
			e["riot"] = b.riot
			e["covered"] = b.covered
			e["upgrade_block"] = Regions.upgrade_reason(state, b)
		if b.owner == viewer and state.is_regions() and str(state.data.building_def(b.type_id).get("hall", "")) == "town":
			e["upgrade_block"] = Regions.hall_upgrade_reason(state, b)
		if b.owner == viewer:
			e["stock"] = b.stock.duplicate()
			e["incoming"] = b.reserved_in.duplicate()
			if state.is_regions() and bool(state.data.building_def(b.type_id).get("storage_all", false)):
				e["pool"] = b.pool
			e["status"] = b.status
			e["status_good"] = b.status_good
			e["issue"] = b.logistics_issue
			e["issue_good"] = b.issue_good
			e["paused"] = b.paused
			e["running"] = b.running
			e["progress"] = b.progress
			e["sold_total"] = b.sold_total
			e["staff"] = b.staff
			e["workers"] = state.data.workers_of(b.type_id)
			e["wage_min"] = snappedf(b.wage_per_min, 0.1)
			if b.is_basement():
				e["layer"] = "basement"
				e["net"] = b.net
				e["hatch"] = state.has_hatch(b)
			else:
				e["net"] = b.net
				e["launder"] = b.launder
				e["launder_limit"] = roundi(b.launder_limit)
				e["launder_rate"] = roundi(b.launder_rate)
				e["revenue_min"] = roundi(b.revenue_rate)
				if not b.trade.is_empty():
					e["trade"] = b.trade.duplicate()
				if not b.trade_buy.is_empty():
					e["trade_buy"] = b.trade_buy.duplicate()
				e["sealed"] = maxi(0, ceili(float(b.sealed_until - state.tick_number) / float(state.data.tick_rate)))
		buildings.append(e)
	snap["buildings"] = buildings

	var trucks: Array = []
	var idle: int = 0
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		var e: Dictionary = {"id": t.id, "owner": t.owner, "x": t.pos.x, "y": t.pos.y}
		if t.owner == viewer:
			e["phase"] = t.phase
			e["good"] = t.good
			e["cargo"] = t.cargo
			if t.manual:
				e["slots"] = t.slots.duplicate(true)
				var stop: Dictionary = Trader.stop_of(state, t)
				if stop.has("store"):
					e["store"] = (stop["store"] as WorldStateScript.BuildingState).id
				elif stop.has("trader"):
					e["trader"] = int(stop["trader"])
			elif t.is_idle():
				idle += 1
		trucks.append(e)
	snap["trucks"] = trucks
	if viewer >= 0 and viewer < players.size():
		(players[viewer] as Dictionary)["trucks_idle"] = idle
	return snap


# «Регионы», viewer only: goods in your storehouses per region, hands per tier, taxes.
static func _regions_private(state: WorldStateScript, p: WorldStateScript.PlayerState, e: Dictionary) -> void:
	var storage: Dictionary = {} # region -> {good: n}
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != p.player_id or b.pool != b.id:
			continue
		var per: Dictionary = storage.get(b.district, {})
		for g in b.stock.keys():
			if b.stock_of(str(g)) > 0:
				per[g] = int(per.get(g, 0)) + b.stock_of(str(g))
		storage[b.district] = per
	e["storage"] = storage
	if not p.road_plans.is_empty():
		var plans: PackedInt32Array = PackedInt32Array()
		for t_plan in p.road_plans.keys():
			plans.append((t_plan as Vector2i).y * state.map.width + (t_plan as Vector2i).x)
		e["road_plans"] = plans
	e["storage_cap"] = state.town_capacity(p.player_id)
	e["flow"] = Regions.flow(state, p.player_id)
	var wf: Array = []
	for t in range(state.data.region_tier_count()):
		wf.append([p.workforce[t], p.workforce_used[t]])
	e["workforce"] = wf
	e["taxes_min"] = roundi(state.stat_last_minute(p.player_id, "taxes"))
	e["has_town"] = p.hq_id >= 0
	var routes: Array = []
	for r in p.routes:
		var src: WorldStateScript.BuildingState = state.buildings.get(int(r["src"]), null)
		var dst: WorldStateScript.BuildingState = state.buildings.get(int(r["dst"]), null)
		if src == null or dst == null:
			continue
		routes.append({"src": src.id, "dst": dst.id, "sx": src.tile.x, "sy": src.tile.y, "dx": dst.tile.x, "dy": dst.tile.y, "src_region": src.district, "dst_region": dst.district, "good": r["good"], "target": r["target"], "have": dst.stock_of(str(r["good"])), "issue": str(r.get("issue", ""))})
	e["routes"] = routes
	e["routes_max"] = state.data.reg_i("routes_max")
	e["crate_sec"] = maxi(0, ceili(float(p.crate_ready_tick - state.tick_number) / float(state.data.tick_rate)))
	e["trade_min"] = roundi(state.stat_last_minute(p.player_id, "trade"))
	e["imports_min"] = roundi(state.stat_last_minute(p.player_id, "imports"))
	e["goal"] = RegionsTrade.goal_progress(state, p.player_id)


# The viewer's own case in one district: stage, seconds left, the building it is about, evidence 0..100,
# the rooms on file (ids of the viewer's own rooms) and lawyer delays used. Never anyone else's.
static func _case(state: WorldStateScript, d: WorldStateScript.DistrictState, viewer: int) -> Dictionary:
	var file: Array = []
	for id in (d.case_file[viewer] as Dictionary).keys():
		var b: WorldStateScript.BuildingState = state.building(int(id))
		if b != null and b.owner == viewer:
			file.append(int(id))
	return {"stage": d.case_stage[viewer], "timer": d.case_timer[viewer], "target": d.case_target[viewer],
		"evidence": snappedf(d.evidence[viewer], 0.1), "file": file, "lawyer": d.case_lawyer[viewer]}
