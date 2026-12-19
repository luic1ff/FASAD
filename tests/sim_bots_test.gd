extends SceneTree
# «Регионы» bots (bot_regions.gd): three computer players on one map play 40 game minutes with the
# same commands as a person. Each must found a town in its own region, lay streets, keep a wood
# chain, grow houses past the first tier and upgrade its hall; nobody goes broke; a bot never acts
# for another slot; thinking stays cheap. Prints each bot's log tail and a summary.
# Run: godot --headless --path . -s res://tests/sim_bots_test.gd [-- --minutes=40]

const WorldStateScript = preload("res://src/sim/world_state.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Regions = preload("res://src/sim/regions.gd")
const BotScript = preload("res://src/sim/bot_regions.gd")

var _failed: bool = false


func _check(ok: bool, msg: String) -> void:
	if not ok:
		_failed = true
		printerr("FAIL: ", msg)


func _initialize() -> void:
	var minutes: int = 40
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--minutes="):
			minutes = int(a.trim_prefix("--minutes="))
	var state: WorldStateScript = WorldStateScript.new()
	_check(state.initialize("regions", 1927, {"regions": 6}), "world")
	var bots: Array = []
	for slot in [1, 2, 3]:
		state.activate_player(slot)
		bots.append(BotScript.new(slot))
	var think_us: int = 0
	var worst_us: int = 0
	var lowest: Array = [99999, 99999, 99999, 99999]
	var tr: int = state.data.tick_rate
	for s in range(minutes * 60 * tr):
		for b in bots:
			var t0: int = Time.get_ticks_usec()
			b.think(state)
			var dt: int = Time.get_ticks_usec() - t0
			think_us += dt
			worst_us = maxi(worst_us, dt)
		TickEngine.tick(state)
		for p in range(4):
			lowest[p] = mini(lowest[p], state.players[p].money)
		if s % (10 * 60 * tr) == 0 and s > 0:
			print("-- minute %d" % (s / tr / 60))
			for b in bots:
				print("   ", _summary(state, b.pid))
	print("== after %d minutes" % minutes)
	var regions: Dictionary = {}
	for b in bots:
		var pid: int = b.pid
		print("bot %d: %s" % [pid, _summary(state, pid)])
		for line in b.log_lines.slice(maxi(0, b.log_lines.size() - 6)):
			print("     ", line)
		var hall: WorldStateScript.BuildingState = state.building(state.players[pid].hq_id)
		_check(hall != null, "bot %d founded a town" % pid)
		if hall == null:
			continue
		_check(not regions.has(hall.district), "bot %d has a region of its own" % pid)
		regions[hall.district] = true
		var houses: int = 0
		var top: int = 0
		for x in state.buildings.values():
			if x.owner == pid and Regions.is_house(state, x):
				houses += 1
				top = maxi(top, x.tier)
		_check(houses >= 8, "bot %d has %d houses" % [pid, houses])
		_check(top >= 1, "bot %d houses reached tier 2" % pid)
		_check(hall.level >= 2, "bot %d upgraded its hall (level %d)" % [pid, hall.level])
		_check(lowest[pid] >= 0, "bot %d never in debt (lowest %d)" % [pid, lowest[pid]])
	var untouched: bool = state.players[0].hq_id < 0
	for x in state.buildings.values():
		if x.owner == 0:
			untouched = false
	_check(untouched, "nobody built for the empty slot 0")
	var calls: int = minutes * 60 * tr * bots.size()
	print("thinking: %.1f us a call on average, worst %.1f ms" % [float(think_us) / float(calls), float(worst_us) / 1000.0])
	_check(worst_us < 250000, "a single decision took %d ms" % (worst_us / 1000))
	if _failed:
		quit(1)
	else:
		print("SUCCESS: bots test passed.")
		quit(0)


func _summary(state: WorldStateScript, pid: int) -> String:
	var p: WorldStateScript.PlayerState = state.players[pid]
	var hall: WorldStateScript.BuildingState = state.building(p.hq_id)
	var counts: Dictionary = {}
	var tiers: Array = [0, 0, 0, 0]
	for x in state.buildings.values():
		if x.owner != pid:
			continue
		if Regions.is_house(state, x):
			tiers[clampi(x.tier, 0, 3)] += 1
		else:
			counts[x.type_id] = int(counts.get(x.type_id, 0)) + 1
	return "$%d, hall %s, houses by tier %s, trucks %d, %s" % [p.money, str(hall.level) if hall != null else "-", tiers, state.trucks_of(pid), counts]
