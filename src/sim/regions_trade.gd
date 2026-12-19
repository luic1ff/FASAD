extends RefCounted
# «Регионы» MVP, once per second: moonshine for the houses near your speakeasies (dirty money),
# general stores selling surplus to residents, the neutral trader with one price per good shared by
# all players, and the match goal. Pure logic on WorldState, no scene tree. See REGIONS_MVP.md.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")
const Underworld = preload("res://src/sim/underworld.gd")

const LUX_WINDOW_SEC: float = 45.0


static func update(state: WorldStateScript) -> void:
	_stores(state)
	_traders(state)
	_recover_market(state)
	_goal(state)


# ---------------------------------------------------------------- moonshine for the houses

static func _working(state: WorldStateScript, b: WorldStateScript.BuildingState) -> bool:
	return not b.paused and not b.blueprint and b.staff > 0 and not state.is_sealed(b)


# Houses reached by a market and within speakeasy_radius of one of their owner's working speakeasies
# drink: each unit sold pays dirty money and leaves heat in the region. Only the owner's own bars.
static func serve_luxury(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var radius: float = float(data.regions.get("speakeasy_radius", 12))
	var bars: Array[WorldStateScript.BuildingState] = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.under and not (data.building_def(b.type_id).get("sells", []) as Array).is_empty() and _working(state, b):
			bars.append(b)
			var empty: bool = true
			for g0 in data.building_def(b.type_id).get("sells", []):
				if b.stock_of(str(g0)) > 0:
					empty = false
			b.status = "no_input" if empty else "ok"
			b.status_good = str((data.building_def(b.type_id).get("sells", []) as Array)[0]) if empty else ""
	var keep: float = exp(-1.0 / LUX_WINDOW_SEC)
	for h_var in state.buildings.values():
		var h: WorldStateScript.BuildingState = h_var
		if h.blueprint or not bool(data.building_def(h.type_id).get("house", false)):
			continue
		var lux: Dictionary = data.region_tier(h.tier).get("luxury", {})
		for g in lux.keys():
			var good: String = str(g)
			var want: float = 0.0
			var bar: WorldStateScript.BuildingState = null
			if h.covered and h.residents > 0.0:
				var best: float = radius + 0.001
				for s in bars:
					if s.owner != h.owner or not (data.building_def(s.type_id).get("sells", []) as Array).has(good):
						continue
					var d: float = Vector2(h.tile).distance_to(Vector2(s.tile))
					if d < best and s.stock_of(good) > 0:
						best = d
						bar = s
				want = h.residents * float(lux[g]) / 60.0 * _phase(state, good)
			var served: float = 0.0
			if bar != null and want > 0.0:
				var acc: float = float(bar.sale_accum.get(good, 0.0)) + want
				served = 1.0
				while acc >= 1.0:
					if bar.stock_of(good) <= 0:
						served = 0.5
						acc = minf(acc, 1.0)
						break
					acc -= 1.0
					_sell_contraband(state, bar, good)
				bar.sale_accum[good] = acc
			var prev: float = float(h.needs.get(good, 0.0))
			h.needs[good] = snappedf(prev * keep + served * (1.0 - keep), 0.001) if want > 0.0 or bar == null else prev


static func _phase(state: WorldStateScript, good: String) -> float:
	var by_phase: Dictionary = (state.data.goods.get(good, {}) as Dictionary).get("demand_by_phase", {})
	return float(by_phase.get(state.day_phase(), 1.0))


static func _sell_contraband(state: WorldStateScript, bar: WorldStateScript.BuildingState, good: String) -> void:
	var data: GameDataScript = state.data
	var price: int = roundi(float((data.regions.get("luxury_price", {}) as Dictionary).get(good, (data.goods.get(good, {}) as Dictionary).get("base_price", 0))))
	bar.stock[good] = bar.stock_of(good) - 1
	bar.sold_total += 1
	bar.last_sale_tick = state.tick_number
	var p: WorldStateScript.PlayerState = state.players[bar.owner]
	p.dirty += price
	state.add_stat(bar.owner, "dirty", float(price))
	var d: WorldStateScript.DistrictState = state.districts[bar.district]
	Underworld.add_heat(d, bar.owner, float(data.building_def(bar.type_id).get("heat_per_sale", 0.0)) * d.police, "sales")


# ---------------------------------------------------------------- general stores

static func storages_in(state: WorldStateScript, pid: int, region: int) -> Array[WorldStateScript.BuildingState]:
	var out: Array[WorldStateScript.BuildingState] = []
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and b.pool == b.id and b.district == region: # one per shared stock
			out.append(b)
	return out


static func _region_stock(stores: Array[WorldStateScript.BuildingState], good: String) -> int:
	var n: int = 0
	for s in stores:
		n += s.available(good)
	return n


static func _take_one(stores: Array[WorldStateScript.BuildingState], good: String) -> bool:
	for s in stores:
		if s.available(good) > 0:
			s.stock[good] = s.stock_of(good) - 1
			return true
	return false


static func _residents_in(state: WorldStateScript, pid: int, region: int) -> float:
	var n: float = 0.0
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and b.district == region and not b.blueprint and bool(state.data.building_def(b.type_id).get("house", false)):
			n += b.residents
	return n


# A store sells what lies in the region's storehouses above `keep` (the houses eat first), faster
# with more residents around. Clean money, and it counts as takings for laundering.
static func _stores(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var cfg: Dictionary = data.reg_dict("store")
	if cfg.is_empty():
		return
	var prices: Dictionary = (data.reg_dict("trader")).get("goods", {})
	var keep: int = int(cfg.get("keep", 15))
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if not bool(data.building_def(b.type_id).get("store", false)) or not _working(state, b):
			continue
		var people: float = _residents_in(state, b.owner, b.district)
		if people <= 0.0:
			b.status = "no_customers"
			continue
		var crew: float = float(b.staff) / float(maxi(1, data.workers_of(b.type_id)))
		b.store_acc += float(cfg.get("sell_per_min", 6)) / 60.0 * crew * minf(1.0, people / 20.0)
		var stores: Array[WorldStateScript.BuildingState] = storages_in(state, b.owner, b.district)
		var sold_any: bool = false
		while b.store_acc >= 1.0:
			var pick: String = ""
			var most: int = keep
			for g in cfg.get("goods", []):
				var n: int = _region_stock(stores, str(g))
				if n > most:
					most = n
					pick = str(g)
			if pick == "" or not _take_one(stores, pick):
				b.store_acc = minf(b.store_acc, 1.0)
				break
			b.store_acc -= 1.0
			var price: int = maxi(1, roundi(float(prices.get(pick, 5)) * float(cfg.get("price_factor", 0.8))))
			state.players[b.owner].money += price
			state.add_sale(b, "store", pick, price)
			b.revenue_sec += float(price)
			b.sold_total += 1
			b.last_sale_tick = state.tick_number
			sold_any = true
		b.status = "ok" if sold_any or b.store_acc < 1.0 else "no_input"


# ---------------------------------------------------------------- the neutral trader

static func price_of(state: WorldStateScript, good: String) -> int:
	var base: float = float((state.data.reg_dict("trader").get("goods", {}) as Dictionary).get(good, 0))
	return maxi(1, roundi(base * float(state.market.get(good, 1.0))))


# What the trader asks when you buy from him: dearer than he pays, so nobody can loop him.
static func buy_price_of(state: WorldStateScript, good: String) -> int:
	var cfg: Dictionary = state.data.reg_dict("trader")
	var base: float = float((cfg.get("goods", {}) as Dictionary).get(good, 0))
	return maxi(1, ceili(base * float(state.market.get(good, 1.0)) * float(cfg.get("buy_markup", 1.5))))


# One unit to or from the trader for the player's money, with the price moving. False = no money.
static func sell_one(state: WorldStateScript, pid: int, good: String) -> bool:
	var cfg: Dictionary = state.data.reg_dict("trader")
	var price: int = price_of(state, good)
	state.players[pid].money += price
	state.add_sale_of(pid, state.players[pid].hq_id, "trade", good, price)
	state.market[good] = maxf(float(cfg.get("min", 0.35)), float(state.market[good]) - float(cfg.get("drop_per_unit", 0.006)))
	return true


static func buy_one(state: WorldStateScript, pid: int, good: String) -> bool:
	var cfg: Dictionary = state.data.reg_dict("trader")
	var price: int = buy_price_of(state, good)
	if state.players[pid].money < price:
		return false
	state.players[pid].money -= price
	state.add_sale_of(pid, state.players[pid].hq_id, "buy", good, price)
	state.market[good] = minf(float(cfg.get("max", 1.6)), float(state.market[good]) + float(cfg.get("drop_per_unit", 0.006)))
	return true


# Trade posts of matches saved before the settlements came; nobody can build one any more.
static func _traders(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var cfg: Dictionary = data.reg_dict("trader")
	var per_sec: int = int(cfg.get("sell_per_sec", 1))
	var buy_sec: int = int(cfg.get("buy_per_sec", 1))
	var drop: float = float(cfg.get("drop_per_unit", 0.006))
	var floor_f: float = float(cfg.get("min", 0.35))
	var top: float = float(cfg.get("max", 1.6))
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if not bool(data.building_def(b.type_id).get("trader", false)) or not _working(state, b):
			continue
		# Buying: the trader's own wagon brings it to your storehouse in this region, nothing to truck.
		if not b.trade_buy.is_empty():
			var stores: Array[WorldStateScript.BuildingState] = storages_in(state, b.owner, b.district)
			var p: WorldStateScript.PlayerState = state.players[b.owner]
			for g2 in b.trade_buy.keys():
				var want: String = str(g2)
				if not state.market.has(want):
					continue
				for _j in range(buy_sec):
					if _region_stock(stores, want) >= int(b.trade_buy[g2]):
						break
					var dest: WorldStateScript.BuildingState = null
					for s in stores:
						if state.free_space(s, want) > 0:
							dest = s
							break
					var cost: int = buy_price_of(state, want)
					if dest == null or p.money < cost:
						break
					p.money -= cost
					state.add_sale(b, "buy", want, cost)
					dest.stock[want] = dest.stock_of(want) + 1
					state.market[want] = minf(top, float(state.market[want]) + drop)
		for g in b.stock.keys():
			var good: String = str(g)
			if not state.market.has(good):
				continue
			var n: int = mini(per_sec, b.available(good))
			for _i in range(n):
				var price: int = price_of(state, good)
				b.stock[good] = b.stock_of(good) - 1
				state.players[b.owner].money += price
				state.add_sale(b, "trade", good, price)
				b.sold_total += 1
				b.last_sale_tick = state.tick_number
				state.market[good] = maxf(floor_f, float(state.market[good]) - drop)


static func _recover_market(state: WorldStateScript) -> void:
	var cfg: Dictionary = state.data.reg_dict("trader")
	var normal: float = float(cfg.get("start", 1.0))
	var step: float = float(cfg.get("recover_per_min", 0.05)) / 60.0
	for g in state.market.keys():
		state.market[g] = move_toward(float(state.market[g]), normal, step)


# ---------------------------------------------------------------- the goal of the match

static func goal_progress(state: WorldStateScript, pid: int) -> Dictionary:
	var goal: Dictionary = state.data.reg_dict("goal")
	if goal.is_empty(): # sandbox match: no goal
		return {}
	var level: int = 0
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.owner == pid and str(state.data.building_def(b.type_id).get("hall", "")) == "town":
			level = maxi(level, b.level)
	return {"hall_level": level, "need_level": int(goal.get("hall_level", 2)), "money": state.players[pid].money, "need_money": int(goal.get("money", 10000))}


static func _goal(state: WorldStateScript) -> void:
	if state.data.reg_dict("goal").is_empty():
		return
	for p in state.players:
		if not p.active or p.goal_done:
			continue
		var g: Dictionary = goal_progress(state, p.player_id)
		if int(g["hall_level"]) >= int(g["need_level"]) and int(g["money"]) >= int(g["need_money"]):
			p.goal_done = true
			var first: bool = state.winner < 0
			if first:
				state.winner = p.player_id
			for other in state.players:
				if other.active:
					state.push_event(other.player_id, "goal", {"player": p.player_id, "first": first, "you": other.player_id == p.player_id})
