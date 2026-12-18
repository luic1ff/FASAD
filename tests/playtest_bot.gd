extends SceneTree
# Self-playtest: a greedy scripted player runs one solo match for N game minutes (default 60)
# and prints a report every 5 minutes: money, income, buildings, resident tiers, unlocks, the
# underground. Used to judge pacing and difficulty; fails only on a crash or a dead economy.
# Run: godot --headless --path . -s res://tests/playtest_bot.gd -- --minutes=90

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")

# What the bot wants for every chain, in order: [type, how many per "set"].
const CHAINS: Array = [
	[["farm", 2], ["cannery", 1], ["grocery", 2]],
	[["orchard", 2], ["bottling", 1], ["diner", 2]],
	[["tobacco_farm", 2], ["cigar_factory", 1], ["tobacconist", 2]],
]

var state: WorldStateScript = null
var pid: int = 0
var home: Vector2i = Vector2i.ZERO
var log_lines: PackedStringArray = []
var rejects: Dictionary = {} # reason -> count
var under_started: bool = false
var first_tier_up: float = -1.0
var unlock_at: Dictionary = {} # tier -> minute


func _initialize() -> void:
	var minutes: int = 60
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--minutes="):
			minutes = int(a.trim_prefix("--minutes="))
	state = WorldStateScript.new()
	if not state.initialize() or not state.activate_player(pid):
		printerr("FAIL: init")
		quit(1)
		return
	home = state.map.start_tiles[pid]
	var tr: int = state.data.tick_rate
	var lowest: int = state.players[pid].money
	for sec in range(minutes * 60):
		if sec % 5 == 0:
			_think(float(sec) / 60.0)
		for _t in range(tr):
			TickEngine.tick(state)
		lowest = mini(lowest, state.players[pid].money)
		if sec % 300 == 299:
			_report(float(sec + 1) / 60.0)
	print("\n".join(log_lines))
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid:
			var d: WorldStateScript.DistrictState = state.districts[state.map.district_at(b.tile)]
			print("  %s @%s %s(%s, tier %d, pop %d) status=%s %s issue=%s sold=%d stock=%s staff=%d/%d net=%d hatch=%s access=%s sealed=%s" % [b.type_id, b.tile, d.name, d.type_id, d.tier, roundi(d.pop), b.status, b.status_good, b.logistics_issue, b.sold_total, b.stock, b.staff, int(state.data.building_def(b.type_id).get("workers", 0)), b.net, state.has_hatch(b), b.access, state.is_sealed(b)])
	print("lowest money: %d · first tier-up at %.1f min · unlocks %s" % [lowest, first_tier_up, str(unlock_at)])
	var top: Array = rejects.keys()
	top.sort_custom(func(a: Variant, b: Variant) -> bool: return int(rejects[a]) > int(rejects[b]))
	for r in top.slice(0, 6):
		print("  rejected x%d: %s" % [int(rejects[r]), str(r)])
	if state.players[pid].money < 0 and state.players[pid].dirty <= 0:
		printerr("FAIL: bankrupt")
		quit(1)
		return
	print("SUCCESS: playtest finished")
	quit(0)


func _cmd(c: Dictionary) -> bool:
	c["player_id"] = pid
	var res: Dictionary = Commands.apply_command(state, c)
	if not bool(res.get("ok", false)):
		var r: String = "%s: %s" % [str(c.get("action", "")), str(res.get("reason", res))]
		rejects[r] = int(rejects.get(r, 0)) + 1
		return false
	return true


func _count(type_id: String) -> int:
	var n: int = 0
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and b.type_id == type_id:
			n += 1
	return n


func _own(type_id: String) -> Array[WorldStateScript.BuildingState]:
	var out: Array[WorldStateScript.BuildingState] = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and b.type_id == type_id:
			out.append(b)
	return out


func _net_min() -> float:
	return state.stat_last_minute(pid, "sales") + state.stat_last_minute(pid, "laundered") - state.stat_last_minute(pid, "upkeep") - state.stat_last_minute(pid, "wages")


func _build(type_id: String) -> bool:
	if Commands.build_block_reason(state, pid, type_id, home, 0).begins_with("откроется"):
		return false
	var def: Dictionary = state.data.building_def(type_id)
	var allowed: Array = def.get("allowed_district_types", [])
	var sells: Array = def.get("sells", [])
	var need: int = int(def.get("workers", 0))
	# Rank districts like a player would: shops where the good is missing most, producers where
	# hands are free; nearer home first on ties.
	var ranked: Array = []
	for i in range(state.map.district_count()):
		var d: WorldStateScript.DistrictState = state.districts[i]
		if not allowed.has(d.type_id):
			continue
		var dist: float = state.map.district_center(i).distance_to(Vector2(home))
		if dist > 40.0:
			continue
		var score: float = dist * 0.02
		if not sells.is_empty():
			var g: String = str(sells[0])
			if not state.district_needs(d).has(g):
				continue
			score += float(d.supply_acc.get(g, 0.0)) / maxf(0.001, float(d.demand_acc.get(g, 0.0))) * 3.0
		elif need > 0:
			var free: int = 0
			for j in state._labor_sources(Rect2i(Vector2i(state.map.district_center(i)), Vector2i.ONE)):
				free += maxi(0, state.districts[j].labor - state.districts[j].employed)
			if free < need:
				continue
			score -= minf(float(free), 40.0) * 0.01
		ranked.append([score, i])
	ranked.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	for r in ranked:
		var c: Vector2 = state.map.district_center(int(r[1]))
		var site: Dictionary = state.find_site(type_id, Vector2i(c), true, 12)
		if site.is_empty():
			continue
		var t: Vector2i = Vector2i(int(site["x"]), int(site["y"]))
		var cost: int = Commands.build_cost(state, type_id, t, pid)
		if state.players[pid].money - cost < 300:
			return false
		return _cmd({"action": "build", "building_id": type_id, "x": t.x, "y": t.y, "rot": int(site.get("rot", 0))})
	rejects["no site " + type_id] = int(rejects.get("no site " + type_id, 0)) + 1
	return false


# One decision every 5 seconds: grow the chains set by set, keep trucks, then go underground.
func _think(minute: float) -> void:
	var me: WorldStateScript.PlayerState = state.players[pid]
	var unlocked: int = state.unlocked_tier(pid)
	if not unlock_at.has(unlocked):
		unlock_at[unlocked] = snappedf(minute, 0.1)
	# Trucks: one per three producers/shops.
	var buildings: int = 0
	for b_var in state.buildings.values():
		if (b_var as WorldStateScript.BuildingState).owner == pid and not (b_var as WorldStateScript.BuildingState).under:
			buildings += 1
	if state.trucks_of(pid) * 3 < buildings and me.money > 900:
		_cmd({"action": "buy_truck"})
	# The underground goes first once the first chain runs: rooms hire workers too, oldest first.
	if minute >= 6.0 and _underground(minute):
		return
	# Chains: fill the smallest set first (sets = how many full rounds of the chain we have).
	for chain in CHAINS:
		var sets: int = 999
		for step in chain:
			sets = mini(sets, floori(float(_count(str(step[0]))) / float(int(step[1]))))
		if sets >= 1 and not _wants_more(chain):
			continue
		for step2 in chain:
			if _count(str(step2[0])) < (sets + 1) * int(step2[1]):
				if _build(str(step2[0])):
					return
				break
	# Launder within limits everywhere once there is dirty money.
	if me.dirty > 200:
		for t in ["grocery", "diner", "tobacconist"]:
			for s in _own(t):
				if s.launder == 0:
					_cmd({"action": "set_launder", "x": s.tile.x, "y": s.tile.y, "level": 1})


func _dig_rect(a: Vector2i, b: Vector2i) -> bool:
	return _cmd({"action": "dig", "x": a.x, "y": a.y, "x2": b.x, "y2": b.y})


func _place_under(type_id: String, near: Vector2i) -> bool:
	var size: Vector2i = state.data.building_size(type_id)
	for r in range(0, 4):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				var t: Vector2i = near + Vector2i(dx, dy)
				if Commands.under_build_reason(state, pid, type_id, t, 0) == "":
					return _cmd({"action": "build_under", "building_id": type_id, "x": t.x, "y": t.y, "rot": 0})
	# Dig a pocket next to it and try once more next time.
	_dig_rect(near, near + size + Vector2i(1, 0))
	return false


func _underground(_minute: float) -> bool:
	# One network under the first grocery, where the hands are: trucks drop corn through the shop's
	# hatch, the vat and the still work below, the bar sells upstairs at night.
	var shops: Array[WorldStateScript.BuildingState] = _own("grocery")
	if shops.is_empty():
		return false
	var me: WorldStateScript.PlayerState = state.players[pid]
	var s: WorldStateScript.BuildingState = shops[0]
	var base: Vector2i = s.tile
	# After a raid the tunnels may be cut off from every hatch: dig back to the shop.
	for b_var in state.buildings.values():
		var r: WorldStateScript.BuildingState = b_var
		if r.owner == pid and r.under and not state.has_hatch(r):
			if _dig_rect(base, r.tile):
				return true
	var plan: Array = [["speakeasy", base], ["mash_vat", base + Vector2i(1, 0)], ["still", base + Vector2i(2, 0)], ["stash", base + Vector2i(1, 1)]]
	if state.unlocked_tier(pid) >= 2:
		plan.append(["liquor_room", base + Vector2i(2, 1)])
	if me.dirty > 1500:
		plan.append(["mash_vat", base + Vector2i(1, -1)])
		plan.append(["still", base + Vector2i(2, -1)])
	var have: Dictionary = {}
	for step in plan:
		var t: String = str(step[0])
		have[t] = int(have.get(t, 0)) + 1
		if _count(t) >= int(have[t]):
			continue
		var cost: int = Commands.basement_cost(state, t)
		if me.money + me.dirty < cost + 500:
			return true # save up for it: the scheme comes before more shops
		_place_under(t, step[1])
		return true
	# A bar under every other shop too, fed by trucks.
	if _count("speakeasy") < mini(shops.size(), 3) and me.money + me.dirty > 1200:
		for s2 in shops:
			if state.under_at(s2.tile) == null:
				_dig_rect(s2.tile, s2.tile)
				if _place_under("speakeasy", s2.tile):
					return true
	return false


func _report(minute: float) -> void:
	var me: WorldStateScript.PlayerState = state.players[pid]
	var tiers: PackedStringArray = []
	var max_growth: int = 0
	var heat: float = 0.0
	for d_var in state.districts:
		var d: WorldStateScript.DistrictState = d_var
		max_growth = maxi(max_growth, d.tier - d.start_tier)
		heat = maxf(heat, d.heat[pid])
		if d.tier > d.start_tier:
			tiers.append("%s→%d" % [d.name, d.tier])
	if max_growth > 0 and first_tier_up < 0.0:
		first_tier_up = minute
	var under: int = 0
	var surface: int = 0
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid:
			if b.under:
				under += 1
			else:
				surface += 1
	var cases: int = 0
	for d_var2 in state.districts:
		if (d_var2 as WorldStateScript.DistrictState).case_stage[pid] > 0:
			cases += 1
	log_lines.append("%3d мин | $%6d | грязные %5d | +%4d/мин продажи, %3d отмыто, −%3d содерж., −%3d зарпл. | зданий %2d, под землёй %2d, грузовиков %d | откр. ур.%d | рост: %s | жар %.0f, дел %d" % [
		roundi(minute), me.money, me.dirty, roundi(state.stat_last_minute(pid, "sales")), roundi(state.stat_last_minute(pid, "laundered")),
		roundi(state.stat_last_minute(pid, "upkeep")), roundi(state.stat_last_minute(pid, "wages")), surface, under, state.trucks_of(pid),
		state.unlocked_tier(pid), ", ".join(tiers) if not tiers.is_empty() else "—", heat, cases])


# Grow a chain only when its shops sell out: some reachable district wants more of the good,
# and the shops we have are not sitting on stock.
func _wants_more(chain: Array) -> bool:
	var shop: String = str(chain[chain.size() - 1][0])
	var good: String = str((state.data.building_def(shop).get("sells", [""]) as Array)[0])
	for s in _own(shop):
		if int(s.stock.get(good, 0)) > 8:
			return false
	if state.players[pid].money < 1500:
		return false
	for i in range(state.map.district_count()):
		var d: WorldStateScript.DistrictState = state.districts[i]
		if state.map.district_center(i).distance_to(Vector2(home)) > 40.0 or not state.district_needs(d).has(good):
			continue
		if float(d.supply_acc.get(good, 0.0)) / maxf(0.001, float(d.demand_acc.get(good, 0.0))) < 0.6:
			return true
	return false
