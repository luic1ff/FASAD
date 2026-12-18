extends Node
# Autoload. Authoritative server + client transport.
# Solo is the same server with no network peer: one code path for every mode.

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")

const DEFAULT_PORT: int = 7777
const MAX_CATCHUP_STEPS: int = 5
const MAX_INTENTS_PER_PEER_PER_STEP: int = 4
const MAX_QUEUE_SIZE: int = 64
const HELLO_TIMEOUT_SEC: float = 5.0
const HOST_PEER_ID: int = 1

# Whitelist of intent actions and the payload keys each may carry (value = expected type).
const OPTIONAL_INTENT_KEYS: Array[String] = ["rot", "x2", "y2", "all", "blueprint", "buy"] # missing = server picks
const INTENT_SCHEMA: Dictionary = {
	"build": {"building_id": TYPE_STRING, "x": TYPE_INT, "y": TYPE_INT, "rot": TYPE_INT, "blueprint": TYPE_INT},
	"demolish": {"x": TYPE_INT, "y": TYPE_INT},
	"toggle_building": {"x": TYPE_INT, "y": TYPE_INT},
	"buy_truck": {},
	"dig": {"x": TYPE_INT, "y": TYPE_INT, "x2": TYPE_INT, "y2": TYPE_INT},
	"build_under": {"building_id": TYPE_STRING, "x": TYPE_INT, "y": TYPE_INT, "rot": TYPE_INT},
	"toggle_under": {"x": TYPE_INT, "y": TYPE_INT},
	"burn_under": {"x": TYPE_INT, "y": TYPE_INT},
	"set_launder": {"x": TYPE_INT, "y": TYPE_INT, "level": TYPE_INT},
	"bribe": {"district": TYPE_INT},
	"found_town": {"x": TYPE_INT, "y": TYPE_INT},
	"build_road": {"x": TYPE_INT, "y": TYPE_INT, "x2": TYPE_INT, "y2": TYPE_INT},
	"demolish_road": {"x": TYPE_INT, "y": TYPE_INT},
	"upgrade_house": {"x": TYPE_INT, "y": TYPE_INT, "all": TYPE_INT},
	"upgrade_hall": {"x": TYPE_INT, "y": TYPE_INT},
	"move_building": {"x": TYPE_INT, "y": TYPE_INT, "x2": TYPE_INT, "y2": TYPE_INT, "rot": TYPE_INT},
	"realize_blueprints": {"x": TYPE_INT, "y": TYPE_INT, "all": TYPE_INT},
	"set_trade": {"x": TYPE_INT, "y": TYPE_INT, "good": TYPE_STRING, "keep": TYPE_INT, "buy": TYPE_INT},
	"set_route": {"x": TYPE_INT, "y": TYPE_INT, "x2": TYPE_INT, "y2": TYPE_INT, "good": TYPE_STRING, "target": TYPE_INT},
	"plant_crate": {"x": TYPE_INT, "y": TYPE_INT},
}

signal snapshot_received(snapshot: Dictionary)
signal command_rejected(reason: String)
signal connection_status_changed(status_text: String, connected: bool, hosting: bool, player_id: int)
signal match_restarted()

var is_server: bool = false
var is_dedicated: bool = false
var is_solo: bool = false
var is_paused: bool = false
var game_mode: String = "city" # "city" | "regions" (data/world_map.json); clients learn it from snapshots
var sim_speed: int = 1
var local_player_id: int = -1

var _peer: MultiplayerPeer = null # ENet on a LAN, WebSocket for online rooms behind the lobby
var room_code: String = "" # online room this client is in ("" = none): shown so friends can join
var _remote_step: int = 0
const WS_BUFFER: int = 8 * 1024 * 1024
const REMOTE_SNAPSHOT_EVERY: int = 2 # online peers get every 2nd snapshot (5 per second)
var _world_state: WorldStateScript = null
var _peer_to_player: Dictionary = {} # peer_id -> player_id (connected & authenticated only)
var _slot_tokens: Array[String] = [] # player_id -> reconnect token ("" = never claimed)
var _pending_peers: Dictionary = {} # peer_id -> seconds since connect (awaiting hello)
var _rematch_votes: Dictionary = {} # player_id -> true
var _command_queue: Array[Dictionary] = []
var _intents_this_step: Dictionary = {} # peer_id -> int
var _tick_accumulator: float = 0.0
var _session_token: String = "" # client-side reconnect token


func _ready() -> void:
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)


# ---------------------------------------------------------------- session control

func start_solo(mode: String = "city") -> Error:
	disconnect_peer(false)
	var err: Error = _create_world(mode)
	if err != OK:
		return err
	is_server = true
	is_solo = true
	_claim_host_slot()
	connection_status_changed.emit("Одиночная игра", true, true, local_player_id)
	_broadcast_snapshots()
	return OK


func start_server(port: int = DEFAULT_PORT, dedicated: bool = false, mode: String = "city", websocket: bool = false) -> Error:
	disconnect_peer(false)
	var err: Error = _create_world(mode)
	if err != OK:
		return err
	var slots: int = _world_state.max_players()
	if websocket: # an online room: only the lobby on this machine reaches it, it proxies the players' wss://
		var ws: WebSocketMultiplayerPeer = WebSocketMultiplayerPeer.new()
		ws.inbound_buffer_size = WS_BUFFER
		ws.outbound_buffer_size = WS_BUFFER
		ws.max_queued_packets = 4096
		err = ws.create_server(port, "127.0.0.1")
		_peer = ws
	else:
		var enet: ENetMultiplayerPeer = ENetMultiplayerPeer.new()
		err = enet.create_server(port, slots if dedicated else slots - 1)
		_peer = enet
	if err != OK:
		_peer = null
		_world_state = null
		connection_status_changed.emit("Не удалось открыть сервер (%d)" % err, false, false, -1)
		return err
	multiplayer.multiplayer_peer = _peer
	is_server = true
	is_dedicated = dedicated
	if not dedicated:
		_claim_host_slot()
	var status: String = "Сервер :%d" % port if dedicated else "Хост :%d (игрок %d)" % [port, local_player_id + 1]
	connection_status_changed.emit(status, true, true, local_player_id)
	_broadcast_snapshots()
	return OK


# Online room through the lobby: url = wss://host/play/CODE.
func join_url(url: String, code: String = "") -> Error:
	disconnect_peer(false)
	var ws: WebSocketMultiplayerPeer = WebSocketMultiplayerPeer.new()
	ws.inbound_buffer_size = WS_BUFFER
	ws.outbound_buffer_size = WS_BUFFER
	ws.max_queued_packets = 4096
	var err: Error = ws.create_client(url, TLSOptions.client() if url.begins_with("wss://") else null)
	if err != OK:
		connection_status_changed.emit("Не удалось подключиться (%d)" % err, false, false, -1)
		return err
	_peer = ws
	room_code = code
	multiplayer.multiplayer_peer = _peer
	connection_status_changed.emit("Подключение к комнате %s..." % code, false, false, -1)
	return OK


func join_server(addr: String, port: int = DEFAULT_PORT) -> Error:
	disconnect_peer(false)
	var enet: ENetMultiplayerPeer = ENetMultiplayerPeer.new()
	_peer = enet
	var err: Error = enet.create_client(addr, port)
	if err != OK:
		_peer = null
		connection_status_changed.emit("Не удалось подключиться (%d)" % err, false, false, -1)
		return err
	multiplayer.multiplayer_peer = _peer
	connection_status_changed.emit("Подключение к %s:%d..." % [addr, port], false, false, -1)
	return OK


func disconnect_peer(emit_status: bool = true) -> void:
	if _peer != null:
		_peer.close()
		_peer = null
	multiplayer.multiplayer_peer = null
	room_code = ""
	is_server = false
	is_dedicated = false
	is_solo = false
	is_paused = false
	sim_speed = 1
	local_player_id = -1
	_world_state = null
	_reset_session_tables(0)
	if emit_status:
		connection_status_changed.emit("Отключено", false, false, -1)


func _create_world(mode: String = "city") -> Error:
	game_mode = mode
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize(mode):
		connection_status_changed.emit("Ошибка данных: проверьте data/*.json", false, false, -1)
		return ERR_INVALID_DATA
	_world_state = state
	is_paused = false
	sim_speed = 1
	_reset_session_tables(state.max_players())
	return OK


func _claim_host_slot() -> void:
	_peer_to_player[HOST_PEER_ID] = 0
	_slot_tokens[0] = "host"
	_world_state.activate_player(0)
	local_player_id = 0


func _reset_session_tables(slots: int) -> void:
	_peer_to_player.clear()
	_pending_peers.clear()
	_rematch_votes.clear()
	_command_queue.clear()
	_intents_this_step.clear()
	_tick_accumulator = 0.0
	_slot_tokens.clear()
	for _i in range(slots):
		_slot_tokens.append("")


func _is_session_active() -> bool:
	if is_solo:
		return _world_state != null
	if _peer == null or multiplayer.multiplayer_peer != _peer:
		return false
	return _peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED


func _has_local_player() -> bool:
	return is_server and not is_dedicated


# Pause and speed belong to one human: solo, or a host still alone on the server.
func _time_control_allowed() -> bool:
	return _peer_to_player.size() <= 1 and _pending_peers.is_empty()


# ---------------------------------------------------------------- public requests

func submit_intent(cmd_type: String, payload: Dictionary = {}) -> void:
	if not _is_session_active():
		command_rejected.emit("нет соединения")
		return
	if is_server:
		if not _has_local_player():
			command_rejected.emit("у выделенного сервера нет своего игрока")
			return
		_enqueue_intent(HOST_PEER_ID, cmd_type, payload)
	else:
		if local_player_id < 0:
			command_rejected.emit("ожидание слота")
			return
		_rpc_submit_intent.rpc_id(HOST_PEER_ID, cmd_type, payload)


func request_toggle_pause() -> void:
	if not _is_session_active():
		return
	if is_server:
		if _has_local_player():
			_toggle_pause_from(HOST_PEER_ID)
	else:
		_rpc_request_toggle_pause.rpc_id(HOST_PEER_ID)


func request_set_speed(speed: int) -> void:
	if not _is_session_active():
		return
	if is_server:
		if _has_local_player():
			_set_speed_from(HOST_PEER_ID, speed)
	else:
		_rpc_request_set_speed.rpc_id(HOST_PEER_ID, speed)


func request_rematch() -> void:
	if not _is_session_active():
		return
	if is_server:
		if _has_local_player():
			_register_rematch_vote(HOST_PEER_ID)
	else:
		_rpc_request_rematch.rpc_id(HOST_PEER_ID)


# ---------------------------------------------------------------- server loop

func _process(delta: float) -> void:
	if not is_server or _world_state == null:
		return
	_expire_pending_peers(delta)
	_tick_accumulator += delta
	var step: float = 1.0 / float(_world_state.data.tick_rate)
	var steps: int = 0
	while _tick_accumulator >= step and steps < MAX_CATCHUP_STEPS:
		_tick_accumulator -= step
		steps += 1
		_server_step()
	if steps >= MAX_CATCHUP_STEPS:
		_tick_accumulator = 0.0 # drop backlog instead of spiralling


func _server_step() -> void:
	_intents_this_step.clear()
	while not _command_queue.is_empty():
		var item: Dictionary = _command_queue.pop_front()
		var sender_id: int = int(item.get("sender_id", HOST_PEER_ID))
		if not _peer_to_player.has(sender_id):
			continue
		var cmd: Dictionary = (item.get("cmd", {}) as Dictionary).duplicate(true)
		# Authoritative identity: always from the peer table, never from the payload.
		cmd["player_id"] = int(_peer_to_player[sender_id])
		var res: Dictionary = Commands.apply_command(_world_state, cmd)
		if not bool(res.get("ok", false)):
			_send_rejection(sender_id, str(res.get("reason", "отказано")))

	if not is_paused:
		for _i in range(sim_speed):
			TickEngine.tick(_world_state)
	_broadcast_snapshots()


func _enqueue_intent(sender_id: int, cmd_type: String, payload: Dictionary) -> void:
	if not _peer_to_player.has(sender_id):
		return
	var cmd: Dictionary = _sanitize_intent(cmd_type, payload)
	if cmd.is_empty():
		_send_rejection(sender_id, "некорректная команда")
		return
	var count: int = int(_intents_this_step.get(sender_id, 0))
	if count >= MAX_INTENTS_PER_PEER_PER_STEP or _command_queue.size() >= MAX_QUEUE_SIZE:
		_send_rejection(sender_id, "слишком много команд")
		return
	_intents_this_step[sender_id] = count + 1
	_command_queue.append({"sender_id": sender_id, "cmd": cmd})


static func _sanitize_intent(cmd_type: String, payload: Dictionary) -> Dictionary:
	if not INTENT_SCHEMA.has(cmd_type):
		return {}
	var schema: Dictionary = INTENT_SCHEMA[cmd_type]
	var cmd: Dictionary = {"action": cmd_type}
	for key_var in schema.keys():
		var key: String = str(key_var)
		if not payload.has(key):
			if OPTIONAL_INTENT_KEYS.has(key):
				continue
			return {}
		var value: Variant = payload[key]
		var expected: int = int(schema[key])
		if expected == TYPE_INT:
			if typeof(value) == TYPE_INT:
				cmd[key] = value
			elif typeof(value) == TYPE_FLOAT and is_finite(float(value)) and float(value) == floorf(float(value)):
				cmd[key] = int(value)
			else:
				return {}
		elif expected == TYPE_STRING:
			if typeof(value) != TYPE_STRING and typeof(value) != TYPE_STRING_NAME:
				return {}
			var s: String = str(value)
			if s.length() > 32:
				return {}
			cmd[key] = s
	return cmd


func _send_rejection(peer_id: int, reason: String) -> void:
	if peer_id == HOST_PEER_ID and _has_local_player():
		command_rejected.emit(reason)
	elif _peer_to_player.has(peer_id) or _pending_peers.has(peer_id):
		_rpc_command_rejected.rpc_id(peer_id, reason)


func _broadcast_snapshots() -> void:
	if _world_state == null:
		return
	var time_control: bool = _time_control_allowed()
	_remote_step += 1
	for peer_id_var in _peer_to_player.keys():
		var peer_id: int = int(peer_id_var)
		var local: bool = peer_id == HOST_PEER_ID and _has_local_player()
		if not local and _peer is WebSocketMultiplayerPeer and _remote_step % REMOTE_SNAPSHOT_EVERY != 0:
			continue # over the internet half the snapshots are plenty: trucks glide between them
		var snap: Dictionary = Snapshot.build_snapshot(_world_state, int(_peer_to_player[peer_id]))
		snap["is_paused"] = is_paused
		snap["sim_speed"] = sim_speed
		snap["sim_speeds"] = (_world_state.data.balance["sim_speeds"] as Array).duplicate()
		snap["time_control"] = time_control
		snap["rematch_votes"] = _rematch_votes.size()
		snap["humans"] = _peer_to_player.size()
		if peer_id == HOST_PEER_ID and _has_local_player():
			snapshot_received.emit(snap)
		else:
			_rpc_receive_snapshot.rpc_id(peer_id, snap)


func _toggle_pause_from(peer_id: int) -> void:
	if not _peer_to_player.has(peer_id) or not _time_control_allowed():
		_send_rejection(peer_id, "пауза только в одиночной игре")
		return
	is_paused = not is_paused
	_broadcast_snapshots()


func _set_speed_from(peer_id: int, speed: int) -> void:
	if not _peer_to_player.has(peer_id) or not _time_control_allowed():
		_send_rejection(peer_id, "скорость меняется только в одиночной игре")
		return
	if not (_world_state.data.balance["sim_speeds"] as Array).has(float(speed)) and not (_world_state.data.balance["sim_speeds"] as Array).has(speed):
		return
	sim_speed = speed
	is_paused = false
	_broadcast_snapshots()


func _register_rematch_vote(peer_id: int) -> void:
	if not _peer_to_player.has(peer_id) or _world_state == null:
		return
	_rematch_votes[int(_peer_to_player[peer_id])] = true
	for p_var in _peer_to_player.values():
		if not _rematch_votes.has(int(p_var)):
			_broadcast_snapshots()
			return
	_reset_match_state()


func _reset_match_state() -> void:
	var fresh: WorldStateScript = WorldStateScript.new()
	if not fresh.initialize(game_mode):
		_rematch_votes.clear()
		for peer_id_var in _peer_to_player.keys():
			_send_rejection(int(peer_id_var), "ошибка данных: проверьте data/*.json")
		return
	_world_state = fresh
	_command_queue.clear()
	_rematch_votes.clear()
	is_paused = false
	sim_speed = 1
	# New match: release slots of players that left; re-seat those still here.
	var connected_slots: Array = _peer_to_player.values()
	for slot in range(_slot_tokens.size()):
		if connected_slots.has(slot):
			_world_state.activate_player(slot)
		else:
			_slot_tokens[slot] = ""
	for peer_id_var in _peer_to_player.keys():
		var peer_id: int = int(peer_id_var)
		if peer_id == HOST_PEER_ID and _has_local_player():
			match_restarted.emit()
		else:
			_rpc_match_restarted.rpc_id(peer_id)
	_broadcast_snapshots()


func _expire_pending_peers(delta: float) -> void:
	for peer_id_var in _pending_peers.keys():
		var peer_id: int = int(peer_id_var)
		var t: float = float(_pending_peers[peer_id]) + delta
		_pending_peers[peer_id] = t
		if t > HELLO_TIMEOUT_SEC:
			_pending_peers.erase(peer_id)
			if _peer != null:
				_peer.disconnect_peer(peer_id)


func _on_peer_connected(peer_id: int) -> void:
	if not is_server:
		return
	_pending_peers[peer_id] = 0.0 # no slot until the peer identifies itself with _rpc_hello
	is_paused = false # a second human joined: time control ends
	sim_speed = 1


func _on_peer_disconnected(peer_id: int) -> void:
	if not is_server:
		return
	_pending_peers.erase(peer_id)
	if _peer_to_player.has(peer_id):
		_rematch_votes.erase(int(_peer_to_player[peer_id]))
		# The slot stays reserved by its token: only the same client may reclaim it.
		_peer_to_player.erase(peer_id)


func _assign_slot(peer_id: int, token: String) -> void:
	var connected_slots: Array = _peer_to_player.values()
	var slot: int = -1
	if token != "":
		for i in range(_slot_tokens.size()):
			if _slot_tokens[i] == token and not connected_slots.has(i):
				slot = i
				break
	if slot < 0:
		for i in range(_slot_tokens.size()):
			if _slot_tokens[i] == "" and not connected_slots.has(i):
				slot = i
				break
	if slot < 0:
		_rpc_command_rejected.rpc_id(peer_id, "сервер заполнен")
		if _peer != null:
			_peer.disconnect_peer(peer_id)
		return
	if _slot_tokens[slot] == "":
		_slot_tokens[slot] = Crypto.new().generate_random_bytes(16).hex_encode()
	_world_state.activate_player(slot)
	_peer_to_player[peer_id] = slot
	_rpc_assign_player.rpc_id(peer_id, slot, _slot_tokens[slot])
	_broadcast_snapshots()


# ---------------------------------------------------------------- client callbacks

func _on_connected_to_server() -> void:
	connection_status_changed.emit("Подключено, вход...", true, false, local_player_id)
	_rpc_hello.rpc_id(HOST_PEER_ID, _session_token)


func _on_connection_failed() -> void:
	disconnect_peer(false)
	connection_status_changed.emit("Не удалось подключиться", false, false, -1)


func _on_server_disconnected() -> void:
	disconnect_peer(false)
	connection_status_changed.emit("Сервер отключился", false, false, -1)


# ---------------------------------------------------------------- RPC: client -> server

@rpc("any_peer", "call_remote", "reliable")
func _rpc_hello(token: String) -> void:
	if not is_server or _world_state == null:
		return
	var sender_id: int = multiplayer.get_remote_sender_id()
	if not _pending_peers.has(sender_id):
		return
	_pending_peers.erase(sender_id)
	_assign_slot(sender_id, token)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_submit_intent(cmd_type: String, payload: Dictionary) -> void:
	if is_server and _world_state != null:
		_enqueue_intent(multiplayer.get_remote_sender_id(), cmd_type, payload)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_rematch() -> void:
	if is_server:
		_register_rematch_vote(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_toggle_pause() -> void:
	if is_server:
		_toggle_pause_from(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_set_speed(speed: int) -> void:
	if is_server:
		_set_speed_from(multiplayer.get_remote_sender_id(), speed)


# ---------------------------------------------------------------- RPC: server -> client

@rpc("authority", "call_remote", "reliable")
func _rpc_assign_player(player_id: int, token: String) -> void:
	local_player_id = player_id
	_session_token = token
	connection_status_changed.emit("В игре (игрок %d)" % (local_player_id + 1), true, false, local_player_id)


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_snapshot(snap: Dictionary) -> void:
	is_paused = bool(snap.get("is_paused", false))
	sim_speed = int(snap.get("sim_speed", 1))
	snapshot_received.emit(snap)


@rpc("authority", "call_remote", "reliable")
func _rpc_command_rejected(reason: String) -> void:
	command_rejected.emit(reason)


@rpc("authority", "call_remote", "reliable")
func _rpc_match_restarted() -> void:
	match_restarted.emit()
