extends SceneTree
# Stage 2: digging tunnels, underground rooms, tunnel flow and hatches, dirty money, laundering,
# heat and the police case (rumours -> watch -> check -> warrant -> raid of rooms on file), bribes,
# a lawyer, a scapegoat, and no leaks to a rival.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Underworld = preload("res://src/sim/underworld.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")


func _fail(msg: String) -> void:
	printerr("FAIL: " + msg)
	quit(1)


func _run(state: WorldStateScript, seconds: float) -> void:
	for _i in range(roundi(seconds * float(state.data.tick_rate))):
		TickEngine.tick(state)


func _cmd(state: WorldStateScript, pid: int, action: String, args: Dictionary) -> Dictionary:
	var c: Dictionary = args.duplicate()
	c["player_id"] = pid
	c["action"] = action
	return Commands.apply_command(state, c)


func _build(state: WorldStateScript, pid: int, type_id: String) -> WorldStateScript.BuildingState:
	var site: Dictionary = state.find_site(type_id, state.map.start_tiles[pid])
	if site.is_empty():
		return null
	var res: Dictionary = _cmd(state, pid, "build", {"building_id": type_id, "x": site["x"], "y": site["y"]})
	return state.building(int(res.get("building_id", -1)))


func _at(b: WorldStateScript.BuildingState) -> Dictionary:
	return {"x": b.tile.x, "y": b.tile.y}


func _has_event(state: WorldStateScript, pid: int, kind: String) -> bool:
	for e in state.players[pid].events:
		if str(e["kind"]) == kind:
			return true
	return false


# Jumps the clock to the evening, when the bars fill up.
func _set_evening(state: WorldStateScript) -> void:
	var day: int = state.day_ticks()
	var hour: float = 20.0
	var raw_ticks: int = roundi((hour - state.data.bal_f("start_hour")) / 24.0 * float(day))
	state.tick_number = (raw_ticks + day) % day


func _initialize() -> void:
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize() or not state.activate_player(0) or not state.activate_player(1):
		_fail("init failed")
		return
	state.players[0].money = 100000
	state.players[1].money = 100000

	# Contraband never sits in a legal warehouse; a stash keeps it.
	if state.data.accepts_good("warehouse", "moonshine") or not state.data.accepts_good("stash", "moonshine"):
		_fail("storage rules for moonshine")
		return

	var farm: WorldStateScript.BuildingState = _build(state, 0, "farm")
	var shop: WorldStateScript.BuildingState = _build(state, 0, "grocery")
	var rival_shop: WorldStateScript.BuildingState = _build(state, 1, "grocery")
	if farm == null or shop == null or rival_shop == null:
		_fail("could not build farm / grocery")
		return

	# Digging: only from under your own building or from your tunnels, never under a rival's door.
	if bool(_cmd(state, 0, "dig", _at(rival_shop)).get("ok", false)):
		_fail("dug an entrance under a rival's shop")
		return
	var lone: Vector2i = Vector2i(-1, -1)
	for dy in range(4, 12):
		var t: Vector2i = farm.tile + Vector2i(dy, dy)
		if state.map.in_bounds(t) and state.map.is_land(t) and state.building_at(t) == null:
			lone = t
			break
	if lone.x < 0 or bool(_cmd(state, 0, "dig", {"x": lone.x, "y": lone.y}).get("ok", false)):
		_fail("dug a tile far from any entrance")
		return
	var money0: int = state.players[0].money
	var dug: Dictionary = _cmd(state, 0, "dig", {"x": farm.tile.x, "y": farm.tile.y, "x2": farm.tile.x + 1, "y2": farm.tile.y + 1})
	var dig_cost: int = state.data.bal_i("dig_cost_per_tile")
	if int(dug.get("dug", 0)) != 4 or state.players[0].money != money0 - 4 * dig_cost:
		_fail("dig under the farm: %s" % str(dug))
		return
	if not bool(_cmd(state, 0, "dig", _at(shop)).get("ok", false)):
		_fail("could not dig under own shop")
		return

	# Rooms: only underground, only on your dug tiles, bars need a door through your shop, unlocks by tier.
	if bool(_cmd(state, 0, "build", {"building_id": "still", "x": farm.tile.x + 3, "y": farm.tile.y}).get("ok", false)):
		_fail("an underground room was built on the street")
		return
	if bool(_cmd(state, 0, "build_under", {"building_id": "speakeasy", "x": farm.tile.x, "y": farm.tile.y}).get("ok", false)):
		_fail("a speakeasy without a shop door")
		return
	var locked: Dictionary = _cmd(state, 0, "build_under", {"building_id": "liquor_room", "x": farm.tile.x, "y": farm.tile.y, "rot": 1})
	if bool(locked.get("ok", false)) or str(locked.get("reason", "")).find("откроется") < 0:
		_fail("liquor room is not locked behind clerks: %s" % str(locked))
		return
	state.players[0].dirty = 200
	var money1: int = state.players[0].money
	var r_vat: Dictionary = _cmd(state, 0, "build_under", {"building_id": "mash_vat", "x": farm.tile.x, "y": farm.tile.y})
	var r_still: Dictionary = _cmd(state, 0, "build_under", {"building_id": "still", "x": farm.tile.x + 1, "y": farm.tile.y})
	var r_stash: Dictionary = _cmd(state, 0, "build_under", {"building_id": "stash", "x": farm.tile.x, "y": farm.tile.y + 1})
	var r_bar: Dictionary = _cmd(state, 0, "build_under", {"building_id": "speakeasy", "x": shop.tile.x, "y": shop.tile.y})
	for r in [r_vat, r_still, r_stash, r_bar]:
		if not bool((r as Dictionary).get("ok", false)):
			_fail("room build refused: %s" % str(r))
			return
	var paid: int = 0
	for t in ["mash_vat", "still", "stash", "speakeasy"]:
		paid += Commands.basement_cost(state, t)
	if state.players[0].dirty != 0 or state.players[0].money != money1 - (paid - 200):
		_fail("rooms not paid dirty-first: dirty %d money %d" % [state.players[0].dirty, money1 - state.players[0].money])
		return
	if bool(_cmd(state, 0, "build_under", {"building_id": "still", "x": farm.tile.x, "y": farm.tile.y}).get("ok", false)):
		_fail("two rooms on one tile")
		return
	var vat: WorldStateScript.BuildingState = state.building(int(r_vat["building_id"]))
	var still: WorldStateScript.BuildingState = state.building(int(r_still["building_id"]))
	var bar: WorldStateScript.BuildingState = state.building(int(r_bar["building_id"]))
	state.refresh_networks()
	if state.building_at(farm.tile) != farm or not state.has_hatch(still) or still.net != farm.net or bar.net != shop.net or still.net == bar.net:
		_fail("network wiring: farm net %d still net %d bar net %d" % [farm.net, still.net, bar.net])
		return

	# Fog of war: the rival sees the farm and the shop, never tunnels or rooms.
	var rsnap: Dictionary = Snapshot.build_snapshot(state, 1)
	for e in rsnap["buildings"]:
		if int(e["owner"]) == 0 and (state.data.is_basement(str(e["type"])) or e.has("layer") or e.has("net")):
			_fail("rival sees underground: %s" % str(e))
			return
	if (rsnap["players"][0] as Dictionary).has("dug") or (rsnap["players"][1]["dug"] as Array).size() != 0:
		_fail("rival sees tunnels")
		return
	var mysnap: Dictionary = Snapshot.build_snapshot(state, 0)
	if (mysnap["players"][0]["dug"] as Array).size() != 5:
		_fail("owner does not see their tunnels")
		return

	# Corn goes down the farm's hatch to the vat, mash through the tunnel to the still, a truck takes
	# the moonshine to the bar under the shop, evening drinkers pay dirty cash.
	_set_evening(state)
	_run(state, 180.0)
	if vat.sold_total != 0 or bar.sold_total <= 0 or state.players[0].dirty <= 0:
		_fail("no moonshine trade: bar sold %d, dirty %d (vat %s %s, still %s %s, bar %s)" % [bar.sold_total, state.players[0].dirty, vat.status, str(vat.stock), still.status, str(still.stock), bar.status])
		return
	var dirty_heat: float = state.districts[still.district].heat[0] + state.districts[shop.district].heat[0]
	if dirty_heat <= 0.0:
		_fail("a working still and bar left no heat")
		return
	var snap0: Dictionary = Snapshot.build_snapshot(state, 0)
	var snap1: Dictionary = Snapshot.build_snapshot(state, 1)
	if not (snap0["players"][0] as Dictionary).has("dirty") or (snap1["players"][0] as Dictionary).has("dirty"):
		_fail("dirty money visibility")
		return
	if float(snap1["districts"][still.district]["my_heat"]) != 0.0:
		_fail("rival heat leaks into another player's view")
		return

	# Laundering through the grocery: dirty turns clean minus the fee, within the plausible limit.
	var dirty0: int = state.players[0].dirty
	if not bool(_cmd(state, 0, "set_launder", {"x": shop.tile.x, "y": shop.tile.y, "level": 1}).get("ok", false)):
		_fail("set_launder refused")
		return
	if bool(_cmd(state, 0, "set_launder", {"x": farm.tile.x, "y": farm.tile.y, "level": 1}).get("ok", false)):
		_fail("a farm launders money")
		return
	bar.paused = true
	still.paused = true
	vat.paused = true
	_run(state, 30.0)
	var washed: float = state.stat_last_minute(0, "laundered")
	if state.players[0].dirty >= dirty0 or washed <= 0.0 or shop.launder_limit <= 0.0:
		_fail("laundering: dirty %d -> %d, washed %.0f, limit %.0f" % [dirty0, state.players[0].dirty, washed, shop.launder_limit])
		return
	if float(dirty0 - state.players[0].dirty) > shop.launder_limit * 0.5 + 3.0:
		_fail("laundered over the limit at level 1")
		return
	_cmd(state, 0, "set_launder", {"x": shop.tile.x, "y": shop.tile.y, "level": 0})
	bar.paused = false

	# The case: rumours, then a detective outside the street building nearest the still (the farm).
	var d: WorldStateScript.DistrictState = state.districts[still.district]
	d.heat[0] = 40.0
	Underworld.update(state)
	if d.case_stage[0] != WorldStateScript.CASE_RUMORS or not _has_event(state, 0, "case_rumors"):
		_fail("no rumours at heat 40: stage %d" % d.case_stage[0])
		return
	d.heat[0] = 70.0
	Underworld.update(state)
	if d.case_stage[0] != WorldStateScript.CASE_WATCH or d.case_target[0] != farm.id or not _has_event(state, 0, "case_watch"):
		_fail("no detective at the farm: stage %d target %d" % [d.case_stage[0], d.case_target[0]])
		return
	# Everything shut down while he watches: nothing goes in his notebook.
	for _i in range(state.data.bal_i("case_watch_sec") + 2):
		d.heat[0] = 70.0
		Underworld.update(state)
	if d.evidence[0] > 0.0 or not (d.case_file[0] as Dictionary).is_empty() or d.case_stage[0] != WorldStateScript.CASE_WATCH:
		_fail("quiet rooms gave evidence %.1f, file %s, stage %d" % [d.evidence[0], str(d.case_file[0]), d.case_stage[0]])
		return
	# A working still: evidence piles up, the still goes on file, an inspector comes, then a warrant.
	still.paused = false
	still.running = true
	var seen_check: bool = false
	for _i in range(3000):
		d.heat[0] = 70.0
		still.running = true
		Underworld.update(state)
		seen_check = seen_check or d.case_stage[0] == WorldStateScript.CASE_CHECK
		if d.case_stage[0] == WorldStateScript.CASE_SEARCH:
			break
	if not seen_check or d.case_stage[0] != WorldStateScript.CASE_SEARCH or not _has_event(state, 0, "case_search"):
		_fail("working still never led to a warrant: stage %d evidence %.1f" % [d.case_stage[0], d.evidence[0]])
		return
	if not (d.case_file[0] as Dictionary).has(still.id) or (d.case_file[0] as Dictionary).has(vat.id):
		_fail("case file should hold the working still only: %s" % str(d.case_file[0]))
		return
	var snap_case: Dictionary = Snapshot.build_snapshot(state, 0)["districts"][d.index]["my_case"]
	if not (snap_case.get("file", []) as Array).has(still.id) or float(snap_case.get("evidence", 0.0)) < state.data.bal_f("case_warrant_evidence"):
		_fail("the player does not see their own case file: %s" % str(snap_case))
		return
	if (Snapshot.build_snapshot(state, 1)["districts"][d.index]["my_case"] as Dictionary).get("file", []).size() > 0:
		_fail("a rival sees the case file")
		return
	# A lawyer buys time (twice per warrant, clean money); the judge takes dirty money unless the case is loud.
	var timer0: int = d.case_timer[0]
	if not bool(_cmd(state, 0, "lawyer", {"district": d.index}).get("ok", false)) or d.case_timer[0] != timer0 + state.data.bal_i("lawyer_sec"):
		_fail("lawyer did not delay the warrant")
		return
	_cmd(state, 0, "lawyer", {"district": d.index})
	if bool(_cmd(state, 0, "lawyer", {"district": d.index}).get("ok", false)):
		_fail("a third lawyer delay")
		return
	state.players[0].dirty = state.data.bal_i("bribe_judge") + 5
	d.evidence[0] = state.data.bal_f("bribe_judge_max_evidence") + 5.0
	if bool(_cmd(state, 0, "bribe", {"district": d.index}).get("ok", false)):
		_fail("a judge took money on a loud case")
		return
	d.evidence[0] = state.data.bal_f("case_warrant_evidence")
	state.players[0].dirty = 10
	if bool(_cmd(state, 0, "bribe", {"district": d.index}).get("ok", false)):
		_fail("bribed the judge without the cash")
		return
	state.players[0].dirty = state.data.bal_i("bribe_judge") + 5
	if not bool(_cmd(state, 0, "bribe", {"district": d.index}).get("ok", false)) or d.case_stage[0] != WorldStateScript.CASE_RUMORS or state.players[0].dirty != 5:
		_fail("judge bribe: stage %d dirty %d" % [d.case_stage[0], state.players[0].dirty])
		return

	# The raid: the next warrant runs out with the still in place; only rooms on file are lost.
	for _i in range(3000):
		d.heat[0] = 70.0
		still.running = true
		Underworld.update(state)
		if d.case_stage[0] == WorldStateScript.CASE_SEARCH:
			break
	if d.case_stage[0] != WorldStateScript.CASE_SEARCH:
		_fail("no second warrant: stage %d" % d.case_stage[0])
		return
	state.players[0].dirty = 1000
	var money_raid: int = state.players[0].money
	for _i in range(d.case_timer[0] + 1):
		Underworld.update(state)
	if state.building(still.id) != null or state.dug_by(still.tile) >= 0:
		_fail("raid left the still or its tunnel in place")
		return
	if state.building(vat.id) == null:
		_fail("the raid took a room that was never on file")
		return
	if not state.is_sealed(farm) or not _has_event(state, 0, "raid") or not _has_event(state, 1, "raid_news"):
		_fail("raid effects: sealed %s" % str(state.is_sealed(farm)))
		return
	if state.players[0].dirty != 1000 - floori(1000.0 * state.data.bal_f("raid_dirty_seize")) or state.players[0].money != money_raid - state.data.bal_i("raid_fine"):
		_fail("raid seizure: dirty %d money %d" % [state.players[0].dirty, state.players[0].money - money_raid])
		return
	if state.building(bar.id) == null:
		_fail("the raid on the farm reached a bar far away")
		return
	if bool(_cmd(state, 0, "toggle_building", _at(farm)).get("ok", false)):
		_fail("unsealed a sealed farm")
		return

	# A fall guy: during the next check the vat is given up, a fine is paid, the case closes.
	vat.paused = false
	for _i in range(3000):
		d.heat[0] = 70.0
		vat.running = true
		Underworld.update(state)
		if d.case_stage[0] == WorldStateScript.CASE_CHECK and (d.case_file[0] as Dictionary).has(vat.id):
			break
	if d.case_stage[0] != WorldStateScript.CASE_CHECK:
		_fail("no check on the vat: stage %d" % d.case_stage[0])
		return
	var money_fall: int = state.players[0].money
	if not bool(_cmd(state, 0, "scapegoat", {"district": d.index}).get("ok", false)) or state.building(vat.id) != null:
		_fail("scapegoat did not give up the vat")
		return
	if d.case_stage[0] != WorldStateScript.CASE_RUMORS or state.players[0].money != money_fall - state.data.bal_i("scapegoat_fine") or not _has_event(state, 0, "scapegoat"):
		_fail("scapegoat: stage %d money %d" % [d.case_stage[0], state.players[0].money - money_fall])
		return

	# Burning a bar before the police come: gone, nothing to find.
	if not bool(_cmd(state, 0, "burn_under", _at(shop)).get("ok", false)) or state.building(bar.id) != null:
		_fail("burn_under")
		return
	# Without its shop above, a room has no hatch to the street.
	var r_bar2: Dictionary = _cmd(state, 0, "build_under", {"building_id": "stash", "x": shop.tile.x, "y": shop.tile.y})
	_cmd(state, 0, "demolish", _at(shop))
	state.refresh_networks()
	var stash2: WorldStateScript.BuildingState = state.building(int(r_bar2.get("building_id", -1)))
	if stash2 == null or state.has_hatch(stash2):
		_fail("room kept a hatch after its shop was demolished")
		return

	print("dirty earned, laundered %.0f/min, raid ok" % washed)
	print("SUCCESS: underworld test passed.")
	quit(0)
