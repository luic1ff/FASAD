extends SceneTree
# Resident tiers: districts climb when their basic needs are met, as far as their ring allows,
# fall back (never below their start tier) when neglected, and buy only what their tier needs.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Population = preload("res://src/sim/population.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")


func _fail(msg: String) -> void:
	printerr("FAIL: " + msg)
	quit(1)


func _district_of_type(state: WorldStateScript, type_id: String) -> WorldStateScript.DistrictState:
	for d in state.districts:
		if d.type_id == type_id:
			return d
	return null


# Pretends shops cover (or ignore) every need of the district, then lets residents react for `seconds`.
func _feed(state: WorldStateScript, d: WorldStateScript.DistrictState, sat: float, seconds: int) -> void:
	for _i in range(seconds):
		for g in state.data.consumer_goods:
			d.demand_acc[g] = 10.0
			d.supply_acc[g] = 10.0 * sat
		Population.update(state)


func _initialize() -> void:
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize() or not state.activate_player(0) or not state.activate_player(1):
		_fail("init failed")
		return

	# Rings: farms and slums stay workers, homes can reach clerks, the centre can grow rich.
	var home: WorldStateScript.DistrictState = _district_of_type(state, "residential")
	var farm: WorldStateScript.DistrictState = _district_of_type(state, "farmland")
	var center: WorldStateScript.DistrictState = _district_of_type(state, "center")
	if home == null or farm == null or center == null:
		_fail("map lacks residential / farmland / center")
		return
	if home.tier != 0 or home.max_tier != 1 or farm.max_tier != 0 or center.tier != 1 or center.max_tier != 2:
		_fail("tiers: home %d/%d farm max %d center %d/%d" % [home.tier, home.max_tier, farm.max_tier, center.tier, center.max_tier])
		return
	var home_needs: Array[String] = state.district_needs(home)
	if home_needs.size() != 2 or not home_needs.has("canned") or not home_needs.has("moonshine"):
		_fail("workers need %s" % str(state.district_needs(home)))
		return

	# Fed homes climb to clerks: richer, bigger, and they want soda now.
	var wealth0: float = home.wealth
	var pop0: float = home.base_pop
	var upgrade_sec: int = roundi(state.data.pop_f("upgrade_sec"))
	_feed(state, home, 1.0, upgrade_sec + 2)
	if home.tier != 1 or home.wealth <= wealth0 or home.base_pop <= pop0:
		_fail("home did not grow: tier %d wealth %.2f->%.2f pop %.0f->%.0f" % [home.tier, wealth0, home.wealth, pop0, home.base_pop])
		return
	if not state.district_needs(home).has("soda"):
		_fail("clerks need no soda: %s" % str(state.district_needs(home)))
		return
	var saw_event: bool = false
	for e in state.players[1].events: # public news reaches every player
		if str(e["kind"]) == "tier_up" and (e["params"]["new_needs"] as Array).has("soda"):
			saw_event = true
	if not saw_event:
		_fail("no tier_up event with the new need")
		return
	# ...and never past the ring's ceiling.
	_feed(state, home, 1.0, upgrade_sec * 2)
	if home.tier != 1:
		_fail("home grew past its max tier: %d" % home.tier)
		return

	# Neglected, they fall back to workers, but the centre never drops below its start tier.
	_feed(state, home, 0.0, roundi(state.data.pop_f("downgrade_sec")) + 2)
	if home.tier != 0 or home.wealth != wealth0:
		_fail("home did not fall back: tier %d wealth %.2f" % [home.tier, home.wealth])
		return
	_feed(state, center, 0.0, roundi(state.data.pop_f("downgrade_sec")) * 2)
	if center.tier != center.start_tier:
		_fail("centre fell below its start tier: %d" % center.tier)
		return
	_feed(state, center, 1.0, upgrade_sec + 2)
	if center.tier != 2 or not state.district_needs(center).has("cigars"):
		_fail("centre did not grow rich: tier %d needs %s" % [center.tier, str(state.district_needs(center))])
		return

	# The snapshot tells everyone the tier, its needs and what the next tier will ask for.
	var snap: Dictionary = Snapshot.build_snapshot(state, 0)
	var sd: Dictionary = (snap["districts"] as Array)[home.index]
	if int(sd["tier"]) != 0 or not (sd["basic"] as Array).has("canned") or not (sd["next_basic"] as Array).has("soda"):
		_fail("snapshot district: %s" % str(sd))
		return
	if (sd["satisfaction"] as Dictionary).has("cigars"):
		_fail("workers report cigar satisfaction")
		return

	# A diner among workers sells nothing and says why.
	state.players[0].money = 100000
	var site: Dictionary = {}
	for y in range(state.map.height):
		for x in range(state.map.width):
			var t: Vector2i = Vector2i(x, y)
			if site.is_empty() and state.map.district_at(t) == home.index:
				var rot: int = state.auto_rotation("diner", t)
				if rot >= 0:
					site = {"x": x, "y": y, "rot": rot}
	if site.is_empty():
		_fail("no diner site in the home district")
		return
	var res: Dictionary = Commands.apply_command(state, {"player_id": 0, "action": "build", "building_id": "diner", "x": site["x"], "y": site["y"], "rot": site["rot"]})
	var diner: WorldStateScript.BuildingState = state.building(int(res.get("building_id", -1)))
	if diner == null:
		_fail("diner build failed: %s" % str(res))
		return
	diner.stock["soda"] = 10
	for _i in range(30):
		TickEngine.tick(state)
	if diner.status != "not_needed" or diner.sold_total != 0:
		_fail("diner among workers: status %s sold %d" % [diner.status, diner.sold_total])
		return

	print("home tier %d, centre tier %d, wealth workers %.2f" % [home.tier, center.tier, wealth0])
	print("SUCCESS: tiers test passed.")
	quit(0)
