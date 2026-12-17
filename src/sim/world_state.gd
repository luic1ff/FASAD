extends RefCounted
# Always load via preload("res://src/sim/world_state.gd") as WorldStateScript (no global class_name).

const BALANCE_PATH: String = "res://data/balance.json"
const BUILDINGS_PATH: String = "res://data/buildings.json"
const RECIPES_PATH: String = "res://data/recipes.json"

var tick_number: int = 0
var balance_data: Dictionary = {}
var buildings_data: Dictionary = {}
var recipes_data: Dictionary = {}

var players: Array = [] # Array[PlayerState]
var heat_grid: Array = [] # [player_id][y][x] -> float (0..100)
var heat_reason_grid: Array = [] # [player_id][y][x] -> String
var shared_pipe_pressure: float = 0.0
var inspector_timer: int = 0
var inspector_target_player: int = -1
var inspector_active: bool = false
var inspector: InspectorState = null
var match_over: bool = false
var winner_player_id: int = -1
var match_end_reason: String = ""
var match_remaining_ticks: int = 0


class PlayerState:
	extends RefCounted
	var player_id: int = 0
	var legal_money: int = 0
	var dirty_money: int = 0
	var stash_capacity: int = 300
	var suspicion: float = 0.0
	var base_distrust: float = 0.0
	var steam_pressure: float = 0.0
	var alibi_total: float = 0.0
	var failed_audits: int = 0
	var bribe_count: int = 0
	var top_grid: Array = [] # Array[Array[String]] (12x12)
	var bottom_grid: Array = [] # Array[Array[String]] (12x12)
	var surface_anomalies: Array = [] # Array[Array[float]] (12x12)
	var local_alibi_grid: Array = [] # Array[Array[float]] (12x12)
	var visible_vent_steam_grid: Array = [] # Array[Array[float]] (12x12)
	var valve_states: Dictionary = {} # Vector2i -> Dictionary
	var sealed_buildings: Dictionary = {} # "layer:x,y" -> int (tick_until)
	var disabled_buildings: Dictionary = {} # "layer:x,y" -> true (switched off by owner)


class InspectorState:
	extends RefCounted
	var player_id: int = 0
	var x: float = 6.0
	var y: float = 6.0
	var facing: float = 0.0
	var state: String = "PATROL"
	var target_player: int = 0
	var target_x: int = 6
	var target_y: int = 6
	var progress: float = 0.0
	var reason: String = "patrol"
	var state_timer: int = 0
	var patrol_index: int = 0
	var evidence_score: float = 0.0


func initialize() -> bool:
	if not _load_json_files():
		return false

	tick_number = 0
	shared_pipe_pressure = 0.0
	match_over = false
	winner_player_id = -1
	match_end_reason = ""
	match_remaining_ticks = int(balance_data.get("match_duration_ticks", 6000))
	_init_players()
	_init_heat_grids()
	_init_inspector()
	return true


func _load_json_files() -> bool:
	balance_data = _load_json(BALANCE_PATH)
	if balance_data.is_empty():
		return false

	buildings_data = _load_json(BUILDINGS_PATH)
	if buildings_data.is_empty():
		return false

	recipes_data = _load_json(RECIPES_PATH)
	if recipes_data.is_empty():
		return false

	return _validate_balance()


func _validate_balance() -> bool:
	var required_positive: Array[String] = ["grid_width", "grid_height", "max_steam_pressure", "max_suspicion", "inspector_interval_ticks", "match_duration_ticks"]
	for key in required_positive:
		var v: Variant = balance_data.get(key, null)
		if (typeof(v) != TYPE_INT and typeof(v) != TYPE_FLOAT) or not is_finite(float(v)) or float(v) <= 0.0:
			printerr("WorldState: balance.json key '", key, "' must be a positive number")
			return false
	var damping: float = float(balance_data.get("steam_damping_factor", -1.0))
	if not is_finite(damping) or damping < 0.0 or damping >= 1.0:
		printerr("WorldState: balance.json 'steam_damping_factor' must be in [0, 1)")
		return false
	return true


func _load_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		printerr("WorldState: File not found: ", path)
		return {}

	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		printerr("WorldState: Failed to open file: ", path)
		return {}

	var text: String = file.get_as_text()
	var json: JSON = JSON.new()
	var error: Error = json.parse(text)
	if error != OK:
		printerr("WorldState: JSON parse error in ", path, " at line ", json.get_error_line(), ": ", json.get_error_message())
		return {}

	var data: Variant = json.get_data()
	if typeof(data) != TYPE_DICTIONARY:
		printerr("WorldState: Root of JSON in ", path, " is not a Dictionary")
		return {}

	return data as Dictionary


func _init_players() -> void:
	players.clear()
	var width: int = int(balance_data.get("grid_width", 12))
	var height: int = int(balance_data.get("grid_height", 12))
	var init_legal: int = int(balance_data.get("initial_legal_money", 1200))
	var init_dirty: int = int(balance_data.get("initial_dirty_money", 350))
	var init_suspicion: float = float(balance_data.get("initial_suspicion", 0.0))
	var base_cap: int = int(balance_data.get("base_stash_capacity", 300))

	for i in range(2):
		var p: PlayerState = PlayerState.new()
		p.player_id = i
		p.legal_money = init_legal
		p.dirty_money = init_dirty
		p.stash_capacity = base_cap
		p.suspicion = init_suspicion
		p.base_distrust = 0.0
		p.steam_pressure = 0.0
		p.bribe_count = 0

		p.top_grid = _create_empty_grid(width, height)
		p.bottom_grid = _create_empty_grid(width, height)
		p.surface_anomalies = _create_float_grid(width, height, 0.0)
		p.local_alibi_grid = _create_float_grid(width, height, 0.0)
		p.visible_vent_steam_grid = _create_float_grid(width, height, 0.0)
		players.append(p)


func _init_heat_grids() -> void:
	heat_grid.clear()
	heat_reason_grid.clear()
	var width: int = int(balance_data.get("grid_width", 12))
	var height: int = int(balance_data.get("grid_height", 12))
	for _i in range(2):
		heat_grid.append(_create_float_grid(width, height, 0.0))
		heat_reason_grid.append(_create_empty_grid(width, height))


func _create_empty_grid(width: int, height: int) -> Array:
	var grid: Array = []
	for y in range(height):
		var row: Array = []
		for x in range(width):
			row.append("")
		grid.append(row)
	return grid


func _create_float_grid(width: int, height: int, val: float) -> Array:
	var grid: Array = []
	for y in range(height):
		var row: Array = []
		for x in range(width):
			row.append(val)
		grid.append(row)
	return grid


func _init_inspector() -> void:
	inspector_timer = int(balance_data.get("inspector_interval_ticks", 60))
	inspector_target_player = 0
	inspector_active = true
	inspector = InspectorState.new()
	inspector.player_id = 0
	inspector.x = float(balance_data.get("grid_width", 12)) * 0.5
	inspector.y = float(balance_data.get("grid_height", 12)) * 0.5
	inspector.state = "PATROL"
	inspector.target_player = 0
	inspector.target_x = int(inspector.x)
	inspector.target_y = int(inspector.y)
	inspector.reason = "patrol"
	inspector.progress = 0.0


static func building_key(layer_name: String, x: int, y: int) -> String:
	return "%s:%d,%d" % [layer_name, x, y]


# Pure query: expired seals are removed by purge_expired_seals() during the tick.
func is_building_sealed(player: PlayerState, layer_name: String, x: int, y: int) -> bool:
	var key: String = building_key(layer_name, x, y)
	if not player.sealed_buildings.has(key):
		return false
	return tick_number < int(player.sealed_buildings[key])


func is_building_active(player: PlayerState, layer_name: String, x: int, y: int) -> bool:
	if player.disabled_buildings.has(building_key(layer_name, x, y)):
		return false
	return not is_building_sealed(player, layer_name, x, y)


func purge_expired_seals() -> void:
	for p_var in players:
		var player: PlayerState = p_var
		for key_var in player.sealed_buildings.keys():
			if tick_number >= int(player.sealed_buildings[key_var]):
				player.sealed_buildings.erase(key_var)
