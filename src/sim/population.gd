extends RefCounted
# Residents, once per second: districts grow when fed and climb resident tiers when their basic
# needs stay met (Рабочие -> Служащие -> Богачи), as far as their place in the city allows
# (max_tier per district type: the centre can grow rich, farms and slums cannot).
# Pure logic on WorldState, no scene tree.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const GameDataScript = preload("res://src/sim/game_data.gd")


static func update(state: WorldStateScript) -> void:
	for d in state.districts:
		var basic: float = basic_satisfaction(state, d)
		_grow(state, d, basic)
		_evolve(state, d, basic)


# 0..1: weighted share of the tier's basic needs that shops cover.
static func basic_satisfaction(state: WorldStateScript, d: WorldStateScript.DistrictState) -> float:
	var weight_sum: float = 0.0
	var sat_sum: float = 0.0
	for good in state.data.tier_basic(d.tier):
		var w: float = maxf(0.05, float(state.data.goods[good].get("importance", 1.0)))
		weight_sum += w
		sat_sum += w * d.satisfaction(good)
	return sat_sum / weight_sum if weight_sum > 0.0 else 1.0


static func luxury_satisfaction(state: WorldStateScript, d: WorldStateScript.DistrictState) -> float:
	var goods: Array[String] = state.data.tier_luxury(d.tier)
	if goods.is_empty():
		return 0.0
	var total: float = 0.0
	for good in goods:
		total += d.satisfaction(good)
	return total / float(goods.size())


# Well-fed districts grow, neglected ones shrink; luxuries raise the ceiling.
static func _grow(state: WorldStateScript, d: WorldStateScript.DistrictState, basic: float) -> void:
	var data: GameDataScript = state.data
	var rate_per_sec: float = data.bal_f("pop_growth_per_min") / 60.0
	var cap: float = data.bal_f("pop_max_ratio") * (1.0 + data.pop_f("luxury_pop_bonus") * luxury_satisfaction(state, d))
	d.pop = clampf(d.pop + d.pop * rate_per_sec * (basic * 2.0 - 1.0), d.base_pop * data.bal_f("pop_min_ratio"), d.base_pop * cap)


static func _evolve(state: WorldStateScript, d: WorldStateScript.DistrictState, basic: float) -> void:
	var data: GameDataScript = state.data
	var up_ok: bool = d.tier < d.max_tier and basic >= data.pop_f("upgrade_satisfaction") and d.pop >= d.base_pop * data.pop_f("upgrade_pop_ratio")
	var down: bool = d.tier > d.start_tier and basic < data.pop_f("downgrade_satisfaction")
	if up_ok:
		d.tier_progress = minf(1.0, maxf(0.0, d.tier_progress) + 1.0 / maxf(1.0, data.pop_f("upgrade_sec")))
		if d.tier_progress >= 1.0:
			_set_tier(state, d, d.tier + 1)
	elif down:
		d.tier_progress = maxf(-1.0, minf(0.0, d.tier_progress) - 1.0 / maxf(1.0, data.pop_f("downgrade_sec")))
		if d.tier_progress <= -1.0:
			_set_tier(state, d, d.tier - 1)
	else: # neither: progress slowly fades back to zero
		d.tier_progress = move_toward(d.tier_progress, 0.0, 0.5 / maxf(1.0, data.pop_f("upgrade_sec")))


static func _set_tier(state: WorldStateScript, d: WorldStateScript.DistrictState, new_tier: int) -> void:
	var old: int = d.tier
	d.tier = clampi(new_tier, d.start_tier, d.max_tier)
	d.tier_progress = 0.0
	state.apply_tier(d)
	var params: Dictionary = {"district": d.name, "tier": d.tier, "tier_name": str(state.data.tier(d.tier).get("name", ""))}
	var kind: String = "tier_up" if d.tier > old else "tier_down"
	if kind == "tier_up":
		var fresh: Array[String] = []
		for g in state.data.tier_basic(d.tier):
			if not state.data.tier_basic(old).has(g):
				fresh.append(g)
		params["new_needs"] = fresh
	for p in state.players: # the city's news is public
		if p.active:
			state.push_event(p.player_id, kind, params)
