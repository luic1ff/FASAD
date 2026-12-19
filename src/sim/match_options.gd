extends RefCounted
# Match settings of a «Регионы» game (data/regions.json "match_options"): start money and wood, how many
# regions, police strength and the goal. Pure data: the server applies them to its own copy of the game
# data before the map is made; clients only see the result (map, money, goal in the snapshot).

const KEYS: Array[String] = ["start_money", "start_wood", "regions", "police", "goal", "bots"]


# The defaults of every option.
static func defaults(regions: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var spec: Dictionary = regions.get("match_options", {})
	for k in KEYS:
		out[k] = (spec.get(k, {}) as Dictionary).get("default", null)
	return out


# Unknown keys dropped, every value checked against what the menu offers; anything wrong = the default.
static func clean(regions: Dictionary, raw: Dictionary) -> Dictionary:
	var spec: Dictionary = regions.get("match_options", {})
	var out: Dictionary = defaults(regions)
	for k in KEYS:
		if not raw.has(k) or not spec.has(k):
			continue
		var s: Dictionary = spec[k]
		var v: Variant = raw[k]
		match k:
			"regions":
				if (v is int or v is float) and (int(v) == 0 or (int(v) >= int(s.get("min", 4)) and int(v) <= int(s.get("max", 12)))):
					out[k] = int(v)
			"goal":
				if v is String and (s.get("choices", {}) as Dictionary).has(v):
					out[k] = v
			_:
				if v is int or v is float:
					for c in (s.get("choices", []) as Array):
						if is_equal_approx(float(c), float(v)):
							out[k] = c
	return out


# Writes the options into this game's data (a private copy per world). `city` = world_map.json.
static func apply(regions: Dictionary, city: Dictionary, opts: Dictionary) -> void:
	var spec: Dictionary = regions.get("match_options", {})
	if opts.get("start_money") != null:
		regions["start_money"] = int(opts["start_money"])
	if opts.get("start_wood") != null:
		var goods: Dictionary = (regions.get("start_goods", {}) as Dictionary).duplicate()
		goods["wood"] = int(opts["start_wood"])
		regions["start_goods"] = goods
	var n: int = int(opts.get("regions", 0))
	if n > 0: # same land per region: the map grows or shrinks with the number of regions
		var base: int = int((spec.get("regions", {}) as Dictionary).get("base_regions", 11))
		var size: Array = city.get("size", [420, 380])
		var k: float = sqrt(float(n) / float(base))
		city["size"] = [roundi(float(size[0]) * k), roundi(float(size[1]) * k)]
		city["region_count"] = [n, n]
	if opts.get("police") != null:
		var types: Dictionary = (city.get("district_types", {}) as Dictionary).duplicate(true)
		for t in types.keys():
			var d: Dictionary = types[t]
			d["police"] = float(d.get("police", 1.0)) * float(opts["police"])
		city["district_types"] = types
	var goal_id: String = str(opts.get("goal", ""))
	var goals: Dictionary = (spec.get("goal", {}) as Dictionary).get("choices", {})
	if goals.has(goal_id):
		regions["goal"] = (goals[goal_id] as Dictionary).duplicate()


# One line for the menu and the loading screen.
static func describe(opts: Dictionary) -> String:
	var n: int = int(opts.get("regions", 0))
	return "$%d · доски %d · %s · полиция ×%s · цель: %s · ботов %d" % [int(opts.get("start_money", 0)), int(opts.get("start_wood", 0)), "регионов %d" % n if n > 0 else "регионов 10–12", str(opts.get("police", 1.0)), {"none": "нет", "short": "короткая", "long": "длинная"}.get(str(opts.get("goal", "")), "?"), int(opts.get("bots", 0))]
