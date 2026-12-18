extends RefCounted
# Per-viewer snapshot. Only basic Variant types (Dictionary, Array, int, float, String, bool).
#
# Public: districts (census, residents' tier and needs), every street building's type/owner/tile,
# every truck's position (trucks are seen on the street).
# Private (viewer's own only): money and dirty money, stats, events, building stock/status/staff,
# basements, laundering, truck cargo, influence, heat and police cases per district.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")

# Keys allowed in another player's entries. Anything else is a fog-of-war leak.
const PUBLIC_PLAYER_KEYS: Array[String] = ["player_id", "active"]
const PUBLIC_BUILDING_KEYS: Array[String] = ["id", "type", "x", "y", "w", "h", "rot", "owner"]
const PUBLIC_TRUCK_KEYS: Array[String] = ["id", "owner", "x", "y"]
# District keys: public census + the viewer's own my_* standing. Never another player's influence, jobs, heat or case.
const DISTRICT_KEYS: Array[String] = [
	"index", "pop", "base_pop", "wealth", "land_price", "demand_per_min", "satisfaction", "labor", "employed", "wage",
	"tier", "max_tier", "start_tier", "tier_progress", "basic", "luxury", "next_basic",
	"my_influence", "my_jobs", "mine", "my_heat", "my_case",
]


static func build_snapshot(state: WorldStateScript, viewer: int) -> Dictionary:
	var snap: Dictionary = {}
	snap["tick"] = state.tick_number
	snap["tick_rate"] = state.data.tick_rate
	snap["viewer"] = viewer

	var players: Array = []
	for p in state.players:
		var e: Dictionary = {"player_id": p.player_id, "active": p.active}
		if p.player_id == viewer:
			e["money"] = p.money
			e["dirty"] = p.dirty
			e["unlocked_tier"] = state.unlocked_tier(p.player_id)
			e["dig_version"] = state.dig_version
			e["dug"] = _dug_tiles(state, p.player_id) # your tunnels: nobody else ever gets them
			e["income_min"] = roundi(state.stat_last_minute(p.player_id, "sales"))
			e["upkeep_min"] = roundi(state.stat_last_minute(p.player_id, "upkeep"))
			e["wages_min"] = roundi(state.stat_last_minute(p.player_id, "wages"))
			e["construction_min"] = roundi(state.stat_last_minute(p.player_id, "construction"))
			e["dirty_min"] = roundi(state.stat_last_minute(p.player_id, "dirty"))
			e["laundered_min"] = roundi(state.stat_last_minute(p.player_id, "laundered"))
			e["trucks_total"] = state.trucks_of(p.player_id)
			e["events"] = p.events.duplicate(true)
			e["hq_id"] = p.hq_id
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
			de["my_case"] = {"stage": d.case_stage[viewer], "timer": d.case_timer[viewer], "target": d.case_target[viewer]}
			if d.case_stage[viewer] != WorldStateScript.CASE_NONE:
				cases.append({"district": d.index, "stage": d.case_stage[viewer], "timer": d.case_timer[viewer], "target": d.case_target[viewer], "heat": snappedf(d.heat[viewer], 0.1)})
		districts.append(de)
	snap["districts"] = districts
	if viewer >= 0 and viewer < players.size():
		(players[viewer] as Dictionary)["cases"] = cases

	var buildings: Array = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.is_basement() and b.owner != viewer:
			continue # a cellar is invisible to everyone but its owner
		var e: Dictionary = {"id": b.id, "type": b.type_id, "x": b.tile.x, "y": b.tile.y, "w": b.size.x, "h": b.size.y, "rot": b.rot, "owner": b.owner}
		if b.owner == viewer:
			e["stock"] = b.stock.duplicate()
			e["incoming"] = b.reserved_in.duplicate()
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
			if t.is_idle():
				idle += 1
		trucks.append(e)
	snap["trucks"] = trucks
	if viewer >= 0 and viewer < players.size():
		(players[viewer] as Dictionary)["trucks_idle"] = idle
	return snap


# Tile indices (y * width + x) of the viewer's dug tiles.
static func _dug_tiles(state: WorldStateScript, pid: int) -> Array:
	var out: Array = []
	for i in range(state.under_owner.size()):
		if state.under_owner[i] == pid:
			out.append(i)
	return out
