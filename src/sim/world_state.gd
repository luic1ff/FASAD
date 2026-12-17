class_name WorldState
extends RefCounted

const BALANCE_PATH: String = "res://data/balance.json"
const BUILDINGS_PATH: String = "res://data/buildings.json"
const RECIPES_PATH: String = "res://data/recipes.json"

var tick_number: int = 0
var balance_data: Dictionary = {}
var buildings_data: Dictionary = {}
var recipes_data: Dictionary = {}

var players: Array = [] # Array[PlayerState]
var shared_pipe_pressure: float = 0.0
var inspector_timer: int = 0
var inspector_target_player: int = -1
var inspector_active: bool = false

class PlayerState:
	extends RefCounted
	var player_id: int = 0
	var legal_money: int = 0
	var dirty_money: int = 0
	var suspicion: float = 0.0
	var steam_pressure: float = 0.0
	var top_grid: Array = [] # Array[Array[String]] (12x12)
	var bottom_grid: Array = [] # Array[Array[String]] (12x12)
	var valve_states: Dictionary = {} # Vector2i -> Dictionary (state/flow)

func initialize() -> bool:
	if not _load_json_files():
		return false
	
	_init_players()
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
	var init_legal: int = int(balance_data.get("initial_legal_money", 1000))
	var init_dirty: int = int(balance_data.get("initial_dirty_money", 200))
	var init_suspicion: float = float(balance_data.get("initial_suspicion", 0.0))
	
	for i in range(2):
		var p: PlayerState = PlayerState.new()
		p.player_id = i
		p.legal_money = init_legal
		p.dirty_money = init_dirty
		p.suspicion = init_suspicion
		p.steam_pressure = 0.0
		
		p.top_grid = _create_empty_grid(width, height)
		p.bottom_grid = _create_empty_grid(width, height)
		players.append(p)

func _create_empty_grid(width: int, height: int) -> Array:
	var grid: Array = []
	for y in range(height):
		var row: Array = []
		for x in range(width):
			row.append("")
		grid.append(row)
	return grid

func _init_inspector() -> void:
	inspector_timer = int(balance_data.get("inspector_interval_ticks", 60))
	inspector_target_player = -1
	inspector_active = false
