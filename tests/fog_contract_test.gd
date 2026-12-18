extends SceneTree
# Fog-of-war contract: other players' entries expose only public keys,
# snapshots hold only basic Variant types, network intents are sanitized.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")
const NetServiceScript = preload("res://src/net/net_service.gd")


static func check_snapshot(snap: Dictionary, viewer: int) -> String:
	var type_err: String = _check_basic_types(snap, "snap")
	if type_err != "":
		return type_err
	var sections: Dictionary = {
		"players": [Snapshot.PUBLIC_PLAYER_KEYS, "player_id"],
		"buildings": [Snapshot.PUBLIC_BUILDING_KEYS, "owner"],
		"trucks": [Snapshot.PUBLIC_TRUCK_KEYS, "owner"],
	}
	for section in sections.keys():
		var allowed: Array = sections[section][0]
		var owner_key: String = sections[section][1]
		for e_var in snap.get(section, []):
			var e: Dictionary = e_var
			if int(e.get(owner_key, -1)) == viewer:
				continue
			for k in e.keys():
				if not allowed.has(str(k)):
					return "%s entry of player %d leaks '%s'" % [section, int(e.get(owner_key, -1)), str(k)]
	# Districts are shared, so they may carry only public census data plus the viewer's own standing.
	for d_var in snap.get("districts", []):
		for k2 in (d_var as Dictionary).keys():
			if not Snapshot.DISTRICT_KEYS.has(str(k2)):
				return "district entry leaks '%s'" % str(k2)
	return ""


static func _check_basic_types(value: Variant, path: String) -> String:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING:
			return ""
		TYPE_ARRAY:
			var arr: Array = value
			for i in range(arr.size()):
				var err: String = _check_basic_types(arr[i], "%s[%d]" % [path, i])
				if err != "":
					return err
			return ""
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			for k in dict.keys():
				if typeof(k) != TYPE_STRING:
					return "non-string key at %s: %s" % [path, str(k)]
				var err2: String = _check_basic_types(dict[k], path + "." + str(k))
				if err2 != "":
					return err2
			return ""
	return "non-basic Variant type %d at %s" % [typeof(value), path]


func _fail(msg: String) -> void:
	printerr("FAIL: ", msg)
	quit(1)


func _initialize() -> void:
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize():
		_fail("init failed")
		return
	for pid in range(2):
		state.activate_player(pid)
	var rival_shop: Vector2i = Vector2i(-1, -1)
	for spec in [[0, "farm"], [0, "cannery"], [0, "grocery"], [1, "grocery"]]:
		var pid2: int = int(spec[0])
		var site: Dictionary = state.find_site(str(spec[1]), state.map.start_tiles[pid2])
		var cmd: Dictionary = {"player_id": pid2, "action": "build", "building_id": str(spec[1]), "x": int(site.get("x", -1)), "y": int(site.get("y", -1))}
		if pid2 == 1:
			rival_shop = Vector2i(int(cmd["x"]), int(cmd["y"]))
		if not bool(Commands.apply_command(state, cmd).get("ok", false)):
			_fail("setup failed: %s" % cmd)
			return

	for t in range(600):
		TickEngine.tick(state)
		if t % 20 != 0:
			continue
		for viewer in range(2):
			var err: String = check_snapshot(Snapshot.build_snapshot(state, viewer), viewer)
			if err != "":
				_fail("tick %d viewer %d: %s" % [t, viewer, err])
				return

	var own: Dictionary = Snapshot.build_snapshot(state, 0)
	var me: Dictionary = (own["players"] as Array)[0]
	if not me.has("money") or not me.has("events"):
		_fail("own player entry lost private data")
		return
	var rival: Dictionary = (own["players"] as Array)[1]
	if rival.has("money"):
		_fail("rival money visible")
		return

	var clean: Dictionary = NetServiceScript._sanitize_intent("build", {"building_id": "cannery", "x": 3.0, "y": 4, "player_id": 1, "evil": [1]})
	if clean.has("player_id") or clean.has("evil") or int(clean.get("x", -1)) != 3:
		_fail("sanitize kept forbidden keys: %s" % clean)
		return
	if not NetServiceScript._sanitize_intent("build", {"building_id": "cannery", "x": [1], "y": 0}).is_empty():
		_fail("sanitize accepted an Array coordinate")
		return
	if not NetServiceScript._sanitize_intent("give_money", {}).is_empty():
		_fail("sanitize accepted an unknown action")
		return
	if bool(Commands.apply_command(state, {"player_id": [0], "action": "build", "x": {}, "y": []}).get("ok", true)):
		_fail("malformed command accepted")
		return
	if bool(Commands.apply_command(state, {"player_id": 0, "action": "demolish", "x": rival_shop.x, "y": rival_shop.y}).get("ok", true)):
		_fail("player demolished a rival building")
		return

	print("SUCCESS: fog contract test passed.")
	quit(0)
