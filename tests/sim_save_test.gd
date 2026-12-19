extends SceneTree
# Saved matches (save_game.gd): a «Регионы» match with towns, roads, houses and trucks is saved and
# loaded; the loaded world gives the same snapshot for every player, and after more play both worlds
# are still the same (nothing lost that the simulation uses). Also the old «Город» mode, a damaged
# file and the menu header.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")
const SaveGame = preload("res://src/sim/save_game.gd")

var _failed: bool = false


func _check(ok: bool, msg: String) -> void:
	if not ok:
		_failed = true
		printerr("FAIL: ", msg)


func _cmd(state: WorldStateScript, pid: int, action: String, args: Dictionary) -> Dictionary:
	var cmd: Dictionary = args.duplicate()
	cmd["player_id"] = pid
	cmd["action"] = action
	return Commands.apply_command(state, cmd)


func _run(state: WorldStateScript, seconds: int) -> void:
	for _i in range(state.data.tick_rate * seconds):
		TickEngine.tick(state)


func _land_near(state: WorldStateScript, near: Vector2i) -> Vector2i:
	for r in range(60):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				var t: Vector2i = near + Vector2i(dx, dy)
				var ok: bool = true
				for yy in range(-7, 8):
					for xx in range(-14, 15):
						if not state.map.is_land(t + Vector2i(xx, yy)) or state.map.is_mountain(t + Vector2i(xx, yy)):
							ok = false
				if ok:
					return t
	return near


# The same snapshot for every player, byte for byte.
func _same(a: WorldStateScript, b: WorldStateScript, when: String) -> void:
	_check(a.tick_number == b.tick_number, "%s: tick %d vs %d" % [when, a.tick_number, b.tick_number])
	for pid in range(a.players.size()):
		var sa: PackedByteArray = var_to_bytes(Snapshot.build_snapshot(a, pid))
		var sb: PackedByteArray = var_to_bytes(Snapshot.build_snapshot(b, pid))
		if sa != sb:
			var da: Dictionary = Snapshot.build_snapshot(a, pid)
			var db: Dictionary = Snapshot.build_snapshot(b, pid)
			var diff: Array = []
			for k in da.keys():
				if var_to_bytes(da[k]) != var_to_bytes(db.get(k)):
					diff.append(k)
			_check(false, "%s: player %d snapshot differs in %s" % [when, pid, diff])
			return


func _regions() -> void:
	var a: WorldStateScript = WorldStateScript.new()
	_check(a.initialize("regions", 4242, {"regions": 5, "start_money": 15000, "goal": "long"}), "regions world")
	a.activate_player(0)
	a.activate_player(1)
	for pid in [0, 1]:
		var home: Vector2i = _land_near(a, a.map.start_tiles[pid])
		_check(bool(_cmd(a, pid, "found_town", {"x": home.x, "y": home.y}).get("ok", false)), "found town %d" % pid)
		var hy: int = home.y + 2
		_cmd(a, pid, "build_road", {"x": home.x - 10, "y": hy, "x2": home.x + 10, "y2": hy})
		for i in range(6):
			_cmd(a, pid, "build", {"building_id": "house", "x": home.x - 8 + i * 2, "y": hy + 1, "rot": 0})
		_cmd(a, pid, "build", {"building_id": "lumberjack", "x": home.x + 6, "y": hy - 3, "rot": 0})
	_run(a, 240)
	var bytes: PackedByteArray = SaveGame.save(a, "Тест")
	var head: Dictionary = SaveGame.header(bytes)
	_check(str(head.get("title", "")) == "Тест" and str(head.get("mode", "")) == "regions" and int(head.get("tick", -1)) == a.tick_number, "header %s" % head)
	var b: WorldStateScript = SaveGame.load_world(bytes)
	_check(b != null, "regions save loads")
	if b == null:
		return
	_check(b.buildings.size() == a.buildings.size() and b.trucks.size() == a.trucks.size(), "buildings %d/%d, trucks %d/%d" % [b.buildings.size(), a.buildings.size(), b.trucks.size(), a.trucks.size()])
	_check(b.players[0].money == a.players[0].money and b.options == a.options, "money and options kept")
	_same(a, b, "right after loading")
	_run(a, 300)
	_run(b, 300)
	_same(a, b, "after 5 more minutes")
	print("SAVE regions: %d bytes, %d buildings, %d trucks, tick %d" % [bytes.size(), b.buildings.size(), b.trucks.size(), b.tick_number])


func _city() -> void:
	var a: WorldStateScript = WorldStateScript.new()
	_check(a.initialize("city", 0), "city world")
	a.activate_player(0)
	_run(a, 120)
	var b: WorldStateScript = SaveGame.load_world(SaveGame.save(a))
	_check(b != null, "city save loads")
	if b == null:
		return
	_same(a, b, "city after loading")
	_run(a, 120)
	_run(b, 120)
	_same(a, b, "city after 2 more minutes")


func _initialize() -> void:
	_regions()
	_city()
	var junk: PackedByteArray = PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8, 9])
	_check(SaveGame.load_world(junk) == null and SaveGame.header(junk).is_empty(), "a damaged file is refused")
	if _failed:
		quit(1)
	else:
		print("SUCCESS: save test passed.")
		quit(0)
