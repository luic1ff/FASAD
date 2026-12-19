extends RefCounted
# One fixed simulation step. Order: stats window, production, sales, trucks, upkeep, then once a
# second people (hiring, wages, influence), residents (growth, tiers) and the underworld
# (laundering, heat, police).

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")
const Logistics = preload("res://src/sim/logistics.gd")
const Society = preload("res://src/sim/society.gd")
const Population = preload("res://src/sim/population.gd")
const Underworld = preload("res://src/sim/underworld.gd")
const Regions = preload("res://src/sim/regions.gd")
const Routes = preload("res://src/sim/routes.gd")
const RegionsStats = preload("res://src/sim/regions_stats.gd")


static func tick(state: WorldStateScript) -> void:
	state.tick_number += 1
	state.roll_stat_window()
	state.refresh_networks()
	_production(state)
	if not state.is_regions(): # in «Регионы» houses take goods from storehouses (regions.gd)
		_sales(state)
	if state.tick_number % state.data.bal_i("dispatch_interval_ticks") == 0:
		Logistics.dispatch(state)
	Logistics.move_trucks(state)
	_upkeep(state)
	if state.tick_number % state.data.tick_rate == 0:
		if state.is_regions():
			Regions.update(state)
			Routes.update(state)
			RegionsStats.update(state)
		else:
			Society.update(state)
			Population.update(state)
		Underworld.update(state)


# 0..1: how much of its crew a building has. Buildings that need nobody always work at full speed.
static func staff_ratio(state: WorldStateScript, b: WorldStateScript.BuildingState) -> float:
	var need: int = state.data.workers_of(b.type_id)
	return 1.0 if need <= 0 else float(b.staff) / float(need)


static func _production(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var no_customer_ticks: int = data.seconds_to_ticks(data.bal_f("no_customers_sec"))
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		var def: Dictionary = data.building_def(b.type_id)
		if b.blueprint:
			b.status = "blueprint"
			b.status_good = ""
			continue
		if state.is_sealed(b):
			b.status = "sealed"
			b.status_good = ""
			continue
		if b.paused:
			b.status = "paused"
			b.status_good = ""
			continue
		if def.has("house"):
			continue # its status (riot, no market) comes from regions.gd
		if def.has("recipe"):
			_run_recipe(state, b, def)
		elif def.has("sells"):
			_shop_status(state, b, def, no_customer_ticks)
		elif def.has("service") and staff_ratio(state, b) <= 0.0:
			b.status = "no_workers"
			b.status_good = ""
		else:
			b.status = "ok"
			b.status_good = ""


static func _run_recipe(state: WorldStateScript, b: WorldStateScript.BuildingState, def: Dictionary) -> void:
	var data: GameDataScript = state.data
	var recipe: Dictionary = def["recipe"]
	var inputs: Dictionary = recipe.get("inputs", {})
	var outputs: Dictionary = recipe.get("outputs", {})
	var storage: int = data.storage_of(b.type_id)
	var crew: float = staff_ratio(state, b)
	if b.running:
		if crew <= 0.0:
			b.status = "no_workers"
			b.status_good = ""
			return
		b.progress += crew # half a crew works half as fast
		if b.progress >= float(data.seconds_to_ticks(float(recipe["cycle_sec"]))):
			for good in outputs.keys():
				b.stock[good] = mini(storage, b.stock_of(good) + roundi(float(outputs[good])))
			b.running = false
			b.progress = 0.0
	if b.running:
		b.status = "ok"
		b.status_good = ""
		return
	for good in inputs.keys():
		if b.stock_of(good) < roundi(float(inputs[good])):
			b.status = "no_input"
			b.status_good = str(good)
			return
	var sells: Array = def.get("sells", [])
	for good in outputs.keys():
		if b.stock_of(good) + roundi(float(outputs[good])) > storage:
			b.status = "no_customers" if sells.has(good) else "output_full"
			b.status_good = str(good)
			return
	if crew <= 0.0:
		b.status = "no_workers"
		b.status_good = ""
		return
	for good in inputs.keys():
		b.stock[good] = b.stock_of(good) - roundi(float(inputs[good]))
	b.running = true
	b.progress = 0.0
	b.status = "ok"
	b.status_good = ""


static func _shop_status(state: WorldStateScript, b: WorldStateScript.BuildingState, def: Dictionary, no_customer_ticks: int) -> void:
	var needs: Array[String] = state.district_needs(state.districts[b.district])
	for good_var in def.get("sells", []):
		var good: String = str(good_var)
		if not needs.has(good): # e.g. cigars among workers: nobody here buys them (yet)
			b.status = "not_needed"
			b.status_good = good
			return
		if b.stock_of(good) <= 0:
			b.status = "no_input"
			b.status_good = good
			return
		if staff_ratio(state, b) <= 0.0:
			b.status = "no_workers"
			b.status_good = ""
			return
		if state.tick_number - b.last_sale_tick > no_customer_ticks:
			b.status = "no_customers"
			b.status_good = good
			return
	b.status = "ok"
	b.status_good = ""


# Residents buy only in their own district and only what their tier needs; demand is split evenly
# between shops that have stock. Contraband pays dirty money and leaves heat behind.
static func _sales(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var decay: float = exp(-1.0 / (data.bal_f("satisfaction_window_sec") * float(data.tick_rate)))
	var burst_cap: float = data.bal_f("sales_burst_cap")
	var price_exp: float = data.bal_f("price_wealth_exp")

	# district index -> good -> Array of shops with stock
	var shops: Dictionary = {}
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.paused or state.is_sealed(b):
			continue
		for good_var in data.building_def(b.type_id).get("sells", []):
			var good: String = str(good_var)
			if b.stock_of(good) <= 0:
				continue
			if not shops.has(b.district):
				shops[b.district] = {}
			var per_good: Dictionary = shops[b.district]
			if not per_good.has(good):
				per_good[good] = []
			(per_good[good] as Array).append(b)

	var phase: String = state.day_phase()
	var heat_phase: float = float((data.balance.get("heat_phase", {}) as Dictionary).get(phase, 1.0))
	for d in state.districts:
		for p in range(d.sales_acc.size()):
			d.sales_acc[p] *= decay
		var needs: Array[String] = state.district_needs(d)
		for good in data.consumer_goods:
			var demand: float = demand_per_tick(state, d, good, phase) if needs.has(good) else 0.0
			var sold: int = 0
			var sellers: Array = (shops.get(d.index, {}) as Dictionary).get(good, [])
			if demand > 0.0 and not sellers.is_empty():
				var price: int = price_of(state, d, good)
				var illegal: bool = data.is_illegal(good)
				var share: float = demand / float(sellers.size())
				for s_var in sellers:
					var s: WorldStateScript.BuildingState = s_var
					var acc: float = minf(burst_cap, float(s.sale_accum.get(good, 0.0)) + share * staff_ratio(state, s))
					var heat_per_sale: float = float(data.building_def(s.type_id).get("heat_per_sale", 0.0)) * d.police * heat_phase
					while acc >= 1.0 and s.stock_of(good) > 0:
						acc -= 1.0
						s.stock[good] = s.stock_of(good) - 1
						s.last_sale_tick = state.tick_number
						s.sold_total += 1
						sold += 1
						d.sales_acc[s.owner] += 1.0
						if illegal:
							state.players[s.owner].dirty += price
							state.add_stat(s.owner, "dirty", float(price))
							Underworld.add_heat(d, s.owner, heat_per_sale, "sales")
						else:
							state.players[s.owner].money += price
							state.add_stat(s.owner, "sales", float(price))
							s.revenue_sec += float(price)
					s.sale_accum[good] = acc
			d.demand_acc[good] = float(d.demand_acc.get(good, 0.0)) * decay + demand
			d.supply_acc[good] = float(d.supply_acc.get(good, 0.0)) * decay + float(sold)


static func demand_per_min(state: WorldStateScript, d: WorldStateScript.DistrictState, good: String, phase: String) -> float:
	var g: Dictionary = state.data.goods[good]
	return d.pop / 1000.0 * float(g["demand_per_1000_per_min"]) * pow(d.wealth, float(g["wealth_demand_exp"])) * state.data.demand_factor(good, phase)


static func demand_per_tick(state: WorldStateScript, d: WorldStateScript.DistrictState, good: String, phase: String) -> float:
	return state.data.per_min_to_per_tick(demand_per_min(state, d, good, phase))


static func price_of(state: WorldStateScript, d: WorldStateScript.DistrictState, good: String) -> int:
	return maxi(1, roundi(float(state.data.goods[good]["base_price"]) * pow(d.wealth, state.data.bal_f("price_wealth_exp"))))


static func _upkeep(state: WorldStateScript) -> void:
	var data: GameDataScript = state.data
	var paused_factor: float = data.bal_f("paused_upkeep_factor")
	var per_player: Array[float] = []
	per_player.resize(state.players.size())
	per_player.fill(0.0)
	for b_var in state.buildings.values():
		var b: WorldStateScript.BuildingState = b_var
		if b.blueprint:
			continue
		var per_min: float = float(data.building_def(b.type_id).get("upkeep_per_min", 0.0))
		if b.paused:
			per_min *= paused_factor
		per_player[b.owner] += data.per_min_to_per_tick(per_min)
	var truck_tick: float = data.per_min_to_per_tick(data.bal_f("truck_upkeep_per_min"))
	for t_var in state.trucks.values():
		per_player[(t_var as WorldStateScript.TruckState).owner] += truck_tick
	for p in state.players:
		if not p.active:
			continue
		p.upkeep_debt += per_player[p.player_id]
		if state.is_regions(): # settled against the taxes once a second (regions.gd)
			continue
		var whole: int = floori(p.upkeep_debt)
		if whole > 0:
			p.upkeep_debt -= float(whole)
			p.money -= whole
			state.add_stat(p.player_id, "upkeep", float(whole))


