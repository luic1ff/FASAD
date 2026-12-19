extends RefCounted
# Truck dispatch and movement. Goods never teleport: every unit rides a truck along roads.
#
# Dispatch, per player:
#   1) consumers (recipe inputs, shop goods) pull from the nearest producer or storage;
#   2) producers push surplus to the nearest storage (HQ / warehouse).
# Reservations (reserved_in / reserved_out) keep two trucks from chasing the same goods.
# Demolished buildings are noticed lazily when a truck arrives.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")


static func dispatch(state: WorldStateScript) -> void:
	for p in state.players:
		if p.active:
			_dispatch_player(state, p.player_id)


static func _dispatch_player(state: WorldStateScript, pid: int) -> void:
	var data: GameDataScript = state.data
	var truck_cap: int = data.bal_i("truck_capacity")
	var min_load: int = data.bal_i("min_truck_load")
	var idle: Array[WorldStateScript.TruckState] = []
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.owner == pid and t.is_idle() and not t.manual:
			idle.append(t)

	# 0) «Регионы»: standing routes between your storehouses come first
	_routes(state, pid, idle)

	# 1) pull requests, most starved buildings first (stable by id), so scarce goods are shared
	var requests: Array[Dictionary] = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != pid:
			continue
		b.logistics_issue = ""
		b.issue_good = ""
		if b.paused or b.blueprint or (b.under and not state.has_hatch(b)):
			continue
		var trader: bool = bool(data.building_def(b.type_id).get("trader", false))
		for good in data.requests_of(b.type_id):
			if trader and not b.trade.has(good): # a trade post takes only the goods you put on sale
				continue
			var need: int = state.free_space(b, good)
			var have: int = b.stock_of(good) + int(b.reserved_in.get(good, 0))
			if need <= 0 or (need < min_load and have > 0):
				continue
			requests.append({"b": b, "good": good, "have": have})
	requests.sort_custom(func(a: Dictionary, c: Dictionary) -> bool:
		if int(a["have"]) != int(c["have"]):
			return int(a["have"]) < int(c["have"])
		return (a["b"] as WorldStateScript.BuildingState).id < (c["b"] as WorldStateScript.BuildingState).id)

	for r in requests:
		var b: WorldStateScript.BuildingState = r["b"]
		var good: String = r["good"]
		var need: int = state.free_space(b, good)
		var have: int = b.stock_of(good)
		var waiting: bool = int(b.reserved_in.get(good, 0)) > 0
		var source: WorldStateScript.BuildingState = _best_source(state, b, good)
		if source == null:
			if not waiting:
				_set_issue(b, "short_supply" if _has_producer(state, b, good) else "no_source", good)
			continue
		var amount: int = mini(mini(truck_cap, need), _spare(state, source, b, good))
		if amount < min_load and have > 0:
			continue
		if idle.is_empty():
			if not waiting:
				_set_issue(b, "no_trucks", good)
			continue
		var truck: WorldStateScript.TruckState = _take_nearest(state, idle, source.access)
		if truck == null:
			if not waiting:
				_set_issue(b, "no_trucks", good)
			continue
		_assign(state, truck, source, b, good, amount)

	# 2) push surplus to storage
	var push_fraction: float = data.bal_f("push_fraction")
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != pid or b.blueprint or data.is_storage(b.type_id) or b.access.x < 0:
			continue
		var threshold: int = maxi(min_load, ceili(float(data.storage_of(b.type_id)) * push_fraction))
		for good in data.offers_of(b.type_id):
			var avail: int = b.available(good)
			if avail < threshold:
				continue
			var dest: WorldStateScript.BuildingState = _best_storage(state, b, good)
			if dest == null:
				continue
			if idle.is_empty():
				return
			var amount: int = mini(mini(truck_cap, avail), state.free_space(dest, good))
			if amount < min_load:
				continue
			var truck2: WorldStateScript.TruckState = _take_nearest(state, idle, b.access)
			if truck2 != null:
				_assign(state, truck2, b, dest, good, amount)


# What a source may give this destination: a storehouse keeps the trade post's reserve for its town.
static func _spare(state: WorldStateScript, src: WorldStateScript.BuildingState, dest: WorldStateScript.BuildingState, good: String) -> int:
	var n: int = src.available(good)
	if bool(state.data.building_def(dest.type_id).get("trader", false)) and state.data.is_storage(src.type_id):
		n -= int(dest.trade.get(good, 0))
	return maxi(0, n)


# Routes: carry a good from one storehouse to another while the destination holds fewer than target.
static func _routes(state: WorldStateScript, pid: int, idle: Array[WorldStateScript.TruckState]) -> void:
	var p: WorldStateScript.PlayerState = state.players[pid]
	var truck_cap: int = state.data.bal_i("truck_capacity")
	var min_load: int = state.data.bal_i("min_truck_load")
	for r in p.routes:
		if idle.is_empty():
			return
		var src: WorldStateScript.BuildingState = state.buildings.get(int(r["src"]), null)
		var dst: WorldStateScript.BuildingState = state.buildings.get(int(r["dst"]), null)
		var good: String = str(r["good"])
		if src == null or dst == null or src.owner != pid or dst.owner != pid or src.blueprint or dst.blueprint:
			continue
		if src.pool >= 0 and src.pool == dst.pool: # a road joined them: one stock now
			r["issue"] = ""
			continue
		if src.access.x < 0 or dst.access.x < 0 or not state.map.same_network(src.access, dst.access):
			r["issue"] = "no_road"
			continue
		var short: int = int(r["target"]) - dst.stock_of(good) - int(dst.reserved_in.get(good, 0))
		var amount: int = mini(mini(truck_cap, short), mini(src.available(good), state.free_space(dst, good)))
		if amount < mini(min_load, short) or amount <= 0:
			r["issue"] = "" if short <= 0 else "empty"
			continue
		var truck: WorldStateScript.TruckState = _take_nearest(state, idle, src.access)
		if truck == null:
			return
		r["issue"] = ""
		_assign(state, truck, src, dst, good, amount)


static func _set_issue(b: WorldStateScript.BuildingState, issue: String, good: String) -> void:
	if b.logistics_issue == "":
		b.logistics_issue = issue
		b.issue_good = good


static func _best_source(state: WorldStateScript, dest: WorldStateScript.BuildingState, good: String) -> WorldStateScript.BuildingState:
	var data: GameDataScript = state.data
	var dest_is_storage: bool = data.is_storage(dest.type_id)
	var min_load: int = data.bal_i("min_truck_load")
	var best: WorldStateScript.BuildingState = null
	var best_score: int = 1 << 30
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != dest.owner or b.id == dest.id or b.available(good) <= 0 or b.access.x < 0:
			continue
		if b.net >= 0 and b.net == dest.net: # the same tunnels carry it, no truck needed
			continue
		if not state.map.same_network(b.access, dest.access): # no road between them (yet)
			continue
		if not data.offers_of(b.type_id).has(good):
			continue
		if dest_is_storage and data.is_storage(b.type_id):
			continue
		if _spare(state, b, dest, good) <= 0:
			continue
		var score: int = state.map.path_length(b.access, dest.access) # by road, not as the crow flies
		if b.available(good) < min_load:
			score += 10000 # prefer a full load when one exists
		if score < best_score:
			best_score = score
			best = b
	return best


# True if the player owns anything that makes or stores this good (it is just empty right now).
static func _has_producer(state: WorldStateScript, dest: WorldStateScript.BuildingState, good: String) -> bool:
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == dest.owner and b.id != dest.id and not state.data.is_storage(b.type_id) and state.data.offers_of(b.type_id).has(good):
			return true
	return false


static func _best_storage(state: WorldStateScript, src: WorldStateScript.BuildingState, good: String) -> WorldStateScript.BuildingState:
	var best: WorldStateScript.BuildingState = null
	var best_dist: int = 1 << 30
	var min_load: int = state.data.bal_i("min_truck_load")
	var at_home: bool = false # «Регионы»: goods stay in their own town; only routes carry them to another
	if state.is_regions():
		for h_var in state.buildings.values():
			var h: WorldStateScript.BuildingState = h_var
			if h.owner == src.owner and h.pool >= 0 and h.district == src.district:
				at_home = true
				break
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner != src.owner or b.blueprint or not state.data.is_storage(b.type_id) or b.access.x < 0 or (b.net >= 0 and b.net == src.net):
			continue
		if state.is_regions() and (b.pool < 0 or (at_home and b.district != src.district)):
			continue
		if state.free_space(b, good) < min_load:
			continue
		if not state.map.same_network(src.access, b.access):
			continue
		var dist: int = state.map.path_length(src.access, b.access) # the nearest storehouse by road
		if dist < best_dist:
			best_dist = dist
			best = b
	return best


# Nearest idle truck that can drive to `target`; null if none can.
static func _take_nearest(state: WorldStateScript, idle: Array[WorldStateScript.TruckState], target: Vector2i) -> WorldStateScript.TruckState:
	var best_i: int = -1
	var best_dist: int = 1 << 30
	for i in range(idle.size()):
		if not state.map.same_network(idle[i].tile, target):
			continue
		var d: int = state.map.road_distance(idle[i].tile, target)
		if d < best_dist:
			best_dist = d
			best_i = i
	if best_i < 0:
		return null
	var t: WorldStateScript.TruckState = idle[best_i]
	idle.remove_at(best_i)
	return t


static func _assign(state: WorldStateScript, t: WorldStateScript.TruckState, source: WorldStateScript.BuildingState, dest: WorldStateScript.BuildingState, good: String, amount: int) -> void:
	source.reserved_out[good] = int(source.reserved_out.get(good, 0)) + amount
	dest.reserved_in[good] = int(dest.reserved_in.get(good, 0)) + amount
	t.phase = "to_source"
	t.source_id = source.id
	t.dest_id = dest.id
	t.good = good
	t.amount = amount
	t.cargo = 0
	_set_path(state, t, source.access)


static func _set_path(state: WorldStateScript, t: WorldStateScript.TruckState, target: Vector2i) -> void:
	t.path = state.map.find_path(t.tile, target)
	t.path_index = 0
	t.seg_progress = 0.0
	if t.path.is_empty():
		t.path.append(t.tile) # unreachable: arrive immediately and let arrival logic cancel


static func _release(b: WorldStateScript.BuildingState, field: String, good: String, amount: int) -> void:
	if b == null:
		return
	var dict: Dictionary = b.reserved_in if field == "in" else b.reserved_out
	dict[good] = maxi(0, int(dict.get(good, 0)) - amount)


static func _clear_job(t: WorldStateScript.TruckState) -> void:
	t.phase = ""
	t.source_id = -1
	t.dest_id = -1
	t.good = ""
	t.amount = 0
	t.cargo = 0
	t.path.clear()


static func move_trucks(state: WorldStateScript) -> void:
	var step: float = state.data.bal_f("truck_speed_tiles_per_sec") / float(state.data.tick_rate)
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.path.is_empty():
			continue
		t.seg_progress += step
		while t.seg_progress >= 1.0 and t.path_index < t.path.size() - 1:
			t.path_index += 1
			t.seg_progress -= 1.0
		if t.path_index >= t.path.size() - 1:
			t.tile = t.path[t.path.size() - 1]
			t.pos = Vector2(t.tile)
			t.path.clear()
			_arrive(state, t)
		else:
			var a: Vector2i = t.path[t.path_index]
			var b: Vector2i = t.path[t.path_index + 1]
			t.tile = a
			t.pos = Vector2(a).lerp(Vector2(b), t.seg_progress)


static func _arrive(state: WorldStateScript, t: WorldStateScript.TruckState) -> void:
	if t.phase == "manual": # an order of the player: stop and wait
		t.phase = ""
		t.path_index = 0
		t.seg_progress = 0.0
		return
	var source: WorldStateScript.BuildingState = state.building(t.source_id)
	var dest: WorldStateScript.BuildingState = state.building(t.dest_id)
	if t.phase == "to_source":
		if source == null or dest == null:
			_release(source, "out", t.good, t.amount)
			_release(dest, "in", t.good, t.amount)
			_clear_job(t)
			return
		var loaded: int = clampi(source.stock_of(t.good), 0, t.amount)
		source.stock[t.good] = source.stock_of(t.good) - loaded
		_release(source, "out", t.good, t.amount)
		if loaded <= 0:
			_release(dest, "in", t.good, t.amount)
			_clear_job(t)
			return
		t.cargo = loaded
		t.phase = "to_dest"
		_set_path(state, t, dest.access)
	elif t.phase == "to_dest":
		if dest == null:
			state.push_event(t.owner, "cargo_lost", {"good": t.good, "amount": t.cargo})
			_clear_job(t)
			return
		var space: int = state.capacity(dest) - dest.stock_of(t.good)
		var delivered: int = mini(t.cargo, maxi(0, space))
		dest.stock[t.good] = dest.stock_of(t.good) + delivered
		_release(dest, "in", t.good, t.amount)
		if delivered < t.cargo:
			state.push_event(t.owner, "cargo_lost", {"good": t.good, "amount": t.cargo - delivered})
		_clear_job(t)
