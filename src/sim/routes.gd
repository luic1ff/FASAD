extends RefCounted
# «Регионы»: trade routes. A route joins two stops, each a town of yours or a settlement of the neutral
# trader, and says what is unloaded and loaded at each. Its trucks go back and forth on their own, with
# the same two slots and rules as a truck driven by hand (trader.gd). Pure logic, no scene tree.
#
# PlayerState.routes: {"id", "name", "paused", "earned", "stops": [stop, stop]}
# stop: {"kind": "town" | "trader", "at": hall building id | settlement index, "keep": units left to the
#        town, "load": [[good, units], ...], "unload": [good, ...]}

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Trader = preload("res://src/sim/trader.gd")

const NAME_MAX: int = 24


static func _no(reason: String) -> Dictionary:
	return {"ok": false, "reason": reason}


static func find(state: WorldStateScript, pid: int, id: int) -> Dictionary:
	for r in state.players[pid].routes:
		if int(r.get("id", -1)) == id:
			return r
	return {}


static func trucks_on(state: WorldStateScript, pid: int, id: int) -> Array[WorldStateScript.TruckState]:
	var out: Array[WorldStateScript.TruckState] = []
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.owner == pid and t.route == id:
			out.append(t)
	return out


# ---------------------------------------------------------------- editing

# A new route (id < 0) or a change of one. `text` is JSON from a client: nothing in it is trusted.
static func save(state: WorldStateScript, pid: int, id: int, text: String) -> Dictionary:
	var json: JSON = JSON.new() # parse_string would log every broken text a client sends
	if json.parse(text) != OK or not json.data is Dictionary:
		return _no("маршрут повреждён")
	var doc: Dictionary = json.data
	var old: Dictionary = find(state, pid, id)
	if id >= 0 and old.is_empty():
		return _no("такого маршрута нет")
	if old.is_empty() and state.players[pid].routes.size() >= state.data.reg_i("routes_max"):
		return _no("не больше %d маршрутов" % state.data.reg_i("routes_max"))
	var list: Variant = doc.get("stops", null)
	if not list is Array or (list as Array).size() != 2:
		return _no("выберите на карте два места")
	var stops: Array = []
	for s in list:
		var stop: Dictionary = _clean_stop(state, pid, s)
		if stop.has("reason"):
			return _no(str(stop["reason"]))
		stops.append(stop)
	if _same_place(state, stops[0], stops[1]):
		return _no("это одно и то же место")
	var loads: int = 0
	for i in range(2):
		for item in stops[i]["load"]:
			loads += 1
			if not (stops[1 - i]["unload"] as Array).has(item[0]):
				return _no("«%s» грузится, но нигде не выгружается" % _good_name(state, str(item[0])))
	if loads == 0:
		return _no("укажите, что грузить")
	var ids: Array[int] = []
	if doc.get("trucks", []) is Array:
		for v in doc.get("trucks", []):
			if (v is int or v is float) and not ids.has(int(v)) and ids.size() < state.data.reg_i("route_trucks_max"):
				var t: WorldStateScript.TruckState = state.trucks.get(int(v), null)
				if t != null and t.owner == pid:
					ids.append(int(v))
	var title: String = str(doc.get("name", "")).strip_edges().left(NAME_MAX)
	if old.is_empty():
		old = {"id": state.new_id(), "paused": false, "earned": 0}
		state.players[pid].routes.append(old)
	old["name"] = title if title != "" else "Маршрут"
	old["stops"] = stops
	for t2 in trucks_on(state, pid, int(old["id"])):
		if not ids.has(t2.id):
			release(state, t2)
	for tid in ids:
		var t3: WorldStateScript.TruckState = state.trucks[tid]
		if t3.route != int(old["id"]):
			Trader.take_over(state, t3)
			t3.route = int(old["id"])
			t3.route_stop = 0
		t3.route_wait = 0
	return {"ok": true, "route": old["id"]}


static func _good_name(state: WorldStateScript, good: String) -> String:
	return str((state.data.goods.get(good, {}) as Dictionary).get("name", good))


# The stop as the rules allow it, or {"reason"}.
static func _clean_stop(state: WorldStateScript, pid: int, raw: Variant) -> Dictionary:
	if not raw is Dictionary:
		return {"reason": "маршрут повреждён"}
	var s: Dictionary = raw
	var kind: String = str(s.get("kind", ""))
	var at: int = _num(s.get("at", -1))
	if kind == "town":
		var b: WorldStateScript.BuildingState = state.building(at)
		if b == null or b.owner != pid or b.blueprint or not state.data.building_def(b.type_id).has("hall"):
			return {"reason": "остановка — ваша ратуша, мини-ратуша или купец"}
	elif kind != "trader" or at < 0 or at >= state.map.traders.size():
		return {"reason": "остановка — ваша ратуша, мини-ратуша или купец"}
	var out: Dictionary = {"kind": kind, "at": at, "keep": clampi(_num(s.get("keep", 0)), 0, 999), "load": [], "unload": []}
	var seen: Array[String] = []
	if s.get("load", []) is Array:
		for item in s.get("load", []):
			if not item is Array or (item as Array).size() != 2 or seen.size() >= Trader.SLOTS:
				continue
			var good: String = str(item[0])
			if seen.has(good) or not _can_carry(state, kind, good):
				return {"reason": "«%s» здесь не погрузить" % _good_name(state, good)}
			seen.append(good)
			out["load"].append([good, clampi(_num(item[1]), 1, state.data.reg_i("truck_slot"))])
	if s.get("unload", []) is Array:
		for g in s.get("unload", []):
			if (out["unload"] as Array).size() >= Trader.SLOTS or (out["unload"] as Array).has(str(g)):
				continue
			if not _can_carry(state, kind, str(g)):
				return {"reason": "купец не берёт «%s»" % _good_name(state, str(g))}
			out["unload"].append(str(g))
	return out


static func _num(v: Variant) -> int:
	return int(v) if (v is int or v is float) and is_finite(float(v)) else -1


static func _can_carry(state: WorldStateScript, kind: String, good: String) -> bool:
	if not state.data.goods.has(good) or state.data.is_illegal(good):
		return false
	return kind == "town" or state.market.has(good)


static func _same_place(state: WorldStateScript, a: Dictionary, b: Dictionary) -> bool:
	if str(a["kind"]) != str(b["kind"]):
		return false
	if str(a["kind"]) == "trader":
		return int(a["at"]) == int(b["at"])
	return state.building(int(a["at"])).pool == state.building(int(b["at"])).pool


static func delete(state: WorldStateScript, pid: int, id: int) -> Dictionary:
	var r: Dictionary = find(state, pid, id)
	if r.is_empty():
		return _no("такого маршрута нет")
	for t in trucks_on(state, pid, id):
		release(state, t)
	state.players[pid].routes.erase(r)
	return {"ok": true}


static func pause(state: WorldStateScript, pid: int, id: int, on: bool) -> Dictionary:
	var r: Dictionary = find(state, pid, id)
	if r.is_empty():
		return _no("такого маршрута нет")
	r["paused"] = on
	return {"ok": true}


# Off the route: an empty truck goes back to the town's work, a loaded one waits for the player.
static func release(state: WorldStateScript, t: WorldStateScript.TruckState) -> void:
	t.route = -1
	t.route_issue = ""
	Trader.hand_back(state, t.owner, t.id)


# ---------------------------------------------------------------- driving, once a second

static func update(state: WorldStateScript) -> void:
	for t_var in state.trucks.values():
		var t: WorldStateScript.TruckState = t_var
		if t.route < 0 or t.phase != "":
			continue
		var r: Dictionary = find(state, t.owner, t.route)
		if r.is_empty():
			release(state, t)
		elif bool(r["paused"]):
			t.route_issue = "paused"
		else:
			_step(state, t, r)


static func _step(state: WorldStateScript, t: WorldStateScript.TruckState, r: Dictionary) -> void:
	var stop: Dictionary = r["stops"][t.route_stop]
	var door: Vector2i = _door(state, t, stop)
	if door.x < 0:
		t.route_issue = "no_road" if _exists(state, t, stop) else "gone"
		return
	if not _at(state, t, stop):
		_drive(state, t, door)
		return
	var done: bool = _handle(state, t, r, stop)
	var other: Dictionary = r["stops"][1 - t.route_stop]
	if not done and t.route_wait < state.data.reg_i("route_wait_sec"):
		t.route_wait += 1
		t.route_issue = "loading"
		return
	if _on_board(t) == 0 and (other["load"] as Array).is_empty(): # nothing to bring and nothing to fetch there
		t.route_issue = "empty"
		return
	var next: Vector2i = _door(state, t, other)
	if next.x < 0:
		t.route_issue = "no_road" if _exists(state, t, other) else "gone"
		return
	t.route_stop = 1 - t.route_stop
	t.route_wait = 0
	_drive(state, t, next)


static func _drive(state: WorldStateScript, t: WorldStateScript.TruckState, to: Vector2i) -> void:
	t.route_issue = "" if bool(Trader.go(state, t.owner, t.id, to)["ok"]) else "no_road"


# Unloads and loads what it can. True when nothing more is wanted here.
static func _handle(state: WorldStateScript, t: WorldStateScript.TruckState, r: Dictionary, stop: Dictionary) -> bool:
	var pid: int = t.owner
	var money: int = state.players[pid].money
	var town: bool = str(stop["kind"]) == "town"
	var done: bool = true
	var wanted: Array = (stop["unload"] as Array).duplicate()
	if town: # whatever the route does not know (left over from other work) goes into the town's stock
		for s in t.slots:
			if int(s[1]) > 0 and not _known(r, str(s[0])):
				wanted.append(str(s[0]))
	for good in wanted:
		var slot: int = Trader.slot_for(t.slots, good, false)
		if slot < 0:
			continue
		Trader.cargo(state, pid, t.id, good, -int(t.slots[slot][1]))
		if Trader.slot_for(t.slots, good, false) >= 0:
			done = false # the storehouse is full
	for item in stop["load"]:
		var want: String = str(item[0])
		var at: int = Trader.slot_for(t.slots, want, true)
		if at < 0:
			done = false
			continue
		var need: int = int(item[1]) - int(t.slots[at][1])
		if town:
			need = mini(need, state.building(int(stop["at"])).available(want) - int(stop["keep"]))
		if need > 0:
			Trader.cargo(state, pid, t.id, want, need)
		at = Trader.slot_for(t.slots, want, false)
		if at < 0 or int(t.slots[at][1]) < int(item[1]):
			done = false
	r["earned"] = int(r.get("earned", 0)) + state.players[pid].money - money
	return done


static func _known(r: Dictionary, good: String) -> bool:
	for s in r["stops"]:
		if (s["unload"] as Array).has(good):
			return true
	return false


static func _on_board(t: WorldStateScript.TruckState) -> int:
	var n: int = 0
	for s in t.slots:
		n += int(s[1])
	return n


static func _exists(state: WorldStateScript, t: WorldStateScript.TruckState, stop: Dictionary) -> bool:
	if str(stop["kind"]) == "trader":
		return int(stop["at"]) < state.map.traders.size()
	var b: WorldStateScript.BuildingState = state.building(int(stop["at"]))
	return b != null and b.owner == t.owner and b.pool >= 0


# Plots where the stop can be served: the settlement, or every storehouse that shares the town's stock.
static func _plots(state: WorldStateScript, t: WorldStateScript.TruckState, stop: Dictionary) -> Array[Rect2i]:
	var out: Array[Rect2i] = []
	if not _exists(state, t, stop):
		return out
	if str(stop["kind"]) == "trader":
		out.append(state.map.trader_rect(int(stop["at"])))
		return out
	var pool: int = state.building(int(stop["at"])).pool
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.pool == pool and b.owner == t.owner:
			out.append(Rect2i(b.tile, b.size))
	return out


static func _at(state: WorldStateScript, t: WorldStateScript.TruckState, stop: Dictionary) -> bool:
	for r in _plots(state, t, stop):
		if state.map.road_beside(r).has(t.tile):
			return true
	return false


# The nearest road tile beside the stop that the truck can reach, (-1, -1) = none.
static func _door(state: WorldStateScript, t: WorldStateScript.TruckState, stop: Dictionary) -> Vector2i:
	var best: Vector2i = Vector2i(-1, -1)
	var best_d: int = 1 << 30
	for r in _plots(state, t, stop):
		for side in state.map.road_beside(r):
			if state.map.same_network(side, t.tile):
				var d: int = state.map.road_distance(t.tile, side)
				if d < best_d:
					best_d = d
					best = side
	return best
