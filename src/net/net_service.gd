extends Node

const WorldStateScript = preload("res://src/sim/world_state.gd")
const Commands = preload("res://src/sim/commands.gd")
const TickEngine = preload("res://src/sim/tick_engine.gd")
const Snapshot = preload("res://src/sim/snapshot.gd")

const DEFAULT_PORT: int = 7777
const MAX_PLAYERS: int = 2
const TICK_RATE: float = 10.0
const MAX_CATCHUP_TICKS: int = 5
const MAX_INTENTS_PER_PEER_PER_TICK: int = 4
const MAX_QUEUE_SIZE: int = 64
const HELLO_TIMEOUT_SEC: float = 5.0
const HOST_PEER_ID: int = 1

# Whitelist of intent actions and the payload keys each may carry (value = expected type).
const INTENT_SCHEMA: Dictionary = {
	"build": {"building_id": TYPE_STRING, "layer": TYPE_STRING, "x": TYPE_INT, "y": TYPE_INT},
	"toggle_building": {"layer": TYPE_STRING, "x": TYPE_INT, "y": TYPE_INT},
	"toggle_valve": {"x": TYPE_INT, "y": TYPE_INT},
	"sabotage_vent_steam": {},
	"bribe": {},
}

signal snapshot_received(snapshot: Dictionary)
signal command_rejected(reason: String)
signal connection_status_changed(status_text: String, connected: bool, hosting: bool, player_id: int)
signal match_restarted()

var is_server: bool = false
var is_dedicated: bool = false
var is_paused: bool = false
var local_player_id: int = -1

var _peer: ENetMultiplayerPeer = null
var _world_state: WorldStateScript = null
var _peer_to_player: Dictionary = {} # peer_id -> player_id (connected & authenticated only)
var _slot_tokens: Array[String] = [] # player_id -> reconnect token ("" = never claimed)
var _pending_peers: Dictionary = {} # peer_id -> seconds since connect (awaiting hello)
var _rematch_votes: Dictionary = {} # player_id -> true
var _command_queue: Array[Dictionary] = []
var _intents_this_tick: Dictionary = {} # peer_id -> int
var _tick_accumulator: float = 0.0
var _session_token: String = "" # client-side reconnect token


func _ready() -> void:
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)


# ---------------------------------------------------------------- session control

func start_server(port: int = DEFAULT_PORT, dedicated: bool = false) -> Error:
	disconnect_peer(false)
	var state: WorldStateScript = WorldStateScript.new()
	if not state.initialize():
		connection_status_changed.emit("Host failed: data/*.json invalid", false, false, -1)
		return ERR_INVALID_DATA

	_peer = ENetMultiplayerPeer.new()
	var max_remote: int = MAX_PLAYERS if dedicated else MAX_PLAYERS - 1
	var err: Error = _peer.create_server(port, max_remote)
	if err != OK:
		_peer = null
		connection_status_changed.emit("Host failed (%d)" % err, false, false, -1)
		return err

	multiplayer.multiplayer_peer = _peer
	is_server = true
	is_dedicated = dedicated
	is_paused = false
	_world_state = state
	_reset_session_tables()

	if not dedicated:
		_peer_to_player[HOST_PEER_ID] = 0
		_slot_tokens[0] = "host"
		local_player_id = 0
	else:
		local_player_id = -1

	var status: String = "Hosting :%d (P0)" % port if not dedicated else "Dedicated :%d" % port
	connection_status_changed.emit(status, true, true, local_player_id)
	_broadcast_snapshots()
	return OK


func join_server(addr: String, port: int = DEFAULT_PORT) -> Error:
	disconnect_peer(false)
	_peer = ENetMultiplayerPeer.new()
	var err: Error = _peer.create_client(addr, port)
	if err != OK:
		_peer = null
		connection_status_changed.emit("Join failed (%d)" % err, false, false, -1)
		return err

	multiplayer.multiplayer_peer = _peer
	is_server = false
	is_dedicated = false
	local_player_id = -1
	connection_status_changed.emit("Connecting %s:%d..." % [addr, port], false, false, -1)
	return OK


func disconnect_peer(emit_status: bool = true) -> void:
	if _peer != null:
		_peer.close()
		_peer = null
	multiplayer.multiplayer_peer = null
	is_server = false
	is_dedicated = false
	is_paused = false
	local_player_id = -1
	_world_state = null
	_reset_session_tables()
	if emit_status:
		connection_status_changed.emit("Disconnected", false, false, -1)


func _reset_session_tables() -> void:
	_peer_to_player.clear()
	_pending_peers.clear()
	_rematch_votes.clear()
	_command_queue.clear()
	_intents_this_tick.clear()
	_tick_accumulator = 0.0
	_slot_tokens.clear()
	for _i in range(MAX_PLAYERS):
		_slot_tokens.append("")


func _is_session_active() -> bool:
	if _peer == null or multiplayer.multiplayer_peer != _peer:
		return false
	return _peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED


# ---------------------------------------------------------------- public intents

func submit_intent(cmd_type: String, payload: Dictionary = {}) -> void:
	if not _is_session_active():
		command_rejected.emit("not connected (click Host or Join)")
		return
	if is_server:
		# Host path: never RPC ourselves, enqueue directly.
		if is_dedicated:
			command_rejected.emit("dedicated server has no local player")
			return
		_enqueue_intent(HOST_PEER_ID, cmd_type, payload)
	else:
		if local_player_id < 0:
			command_rejected.emit("waiting for player slot")
			return
		_rpc_submit_intent.rpc_id(HOST_PEER_ID, cmd_type, payload)


func request_rematch() -> void:
	if not _is_session_active():
		return
	if is_server:
		if not is_dedicated:
			_register_rematch_vote(HOST_PEER_ID)
	else:
		_rpc_request_rematch.rpc_id(HOST_PEER_ID)


func request_toggle_pause() -> void:
	if not _is_session_active():
		return
	if is_server:
		if not is_dedicated:
			_toggle_pause_from(HOST_PEER_ID)
	else:
		_rpc_request_toggle_pause.rpc_id(HOST_PEER_ID)


# ---------------------------------------------------------------- server logic

func _process(delta: float) -> void:
	if not is_server or _world_state == null:
		return
	_expire_pending_peers(delta)
	_tick_accumulator += delta
	var step: float = 1.0 / TICK_RATE
	var steps: int = 0
	while _tick_accumulator >= step and steps < MAX_CATCHUP_TICKS:
		_tick_accumulator -= step
		steps += 1
		_server_step()
	if steps >= MAX_CATCHUP_TICKS:
		_tick_accumulator = 0.0 # drop backlog instead of spiralling


func _server_step() -> void:
	_intents_this_tick.clear()
	while not _command_queue.is_empty():
		var item: Dictionary = _command_queue.pop_front()
		var sender_id: int = int(item.get("sender_id", HOST_PEER_ID))
		if is_paused:
			_send_rejection(sender_id, "game paused")
			continue
		if not _peer_to_player.has(sender_id):
			continue
		var cmd: Dictionary = (item.get("cmd", {}) as Dictionary).duplicate(true)
		# Authoritative identity: always from the peer table, never from payload.
		cmd["player_id"] = int(_peer_to_player[sender_id])
		var res: Dictionary = Commands.apply_command(_world_state, cmd)
		if not bool(res.get("ok", false)):
			_send_rejection(sender_id, str(res.get("reason", "rejected")))

	if not is_paused:
		TickEngine.tick(_world_state)

	_broadcast_snapshots()


func _enqueue_intent(sender_id: int, cmd_type: String, payload: Dictionary) -> void:
	if not _peer_to_player.has(sender_id):
		return
	var cmd: Dictionary = _sanitize_intent(cmd_type, payload)
	if cmd.is_empty():
		_send_rejection(sender_id, "malformed intent")
		return
	var count: int = int(_intents_this_tick.get(sender_id, 0))
	if count >= MAX_INTENTS_PER_PEER_PER_TICK or _command_queue.size() >= MAX_QUEUE_SIZE:
		_send_rejection(sender_id, "rate limited")
		return
	_intents_this_tick[sender_id] = count + 1
	_command_queue.append({"sender_id": sender_id, "cmd": cmd})


static func _sanitize_intent(cmd_type: String, payload: Dictionary) -> Dictionary:
	if not INTENT_SCHEMA.has(cmd_type):
		return {}
	var schema: Dictionary = INTENT_SCHEMA[cmd_type]
	var cmd: Dictionary = {"action": cmd_type}
	for key_var in schema.keys():
		var key: String = str(key_var)
		if not payload.has(key):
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
	if peer_id == HOST_PEER_ID and is_server and not is_dedicated:
		command_rejected.emit(reason)
	elif _peer_to_player.has(peer_id) or _pending_peers.has(peer_id):
		_rpc_command_rejected.rpc_id(peer_id, reason)


func _broadcast_snapshots() -> void:
	if _world_state == null:
		return
	for peer_id_var in _peer_to_player.keys():
		var peer_id: int = int(peer_id_var)
		var p_id: int = int(_peer_to_player[peer_id])
		var snap: Dictionary = Snapshot.build_snapshot(_world_state, p_id)
		snap["is_paused"] = is_paused
		snap["rematch_votes"] = _rematch_votes.size()
		if peer_id == HOST_PEER_ID and not is_dedicated:
			snapshot_received.emit(snap)
		else:
			_rpc_receive_snapshot.rpc_id(peer_id, snap)


func _toggle_pause_from(peer_id: int) -> void:
	if not _peer_to_player.has(peer_id) or _world_state == null or _world_state.match_over:
		return
	is_paused = not is_paused
	_broadcast_snapshots()


func _register_rematch_vote(peer_id: int) -> void:
	if not _peer_to_player.has(peer_id) or _world_state == null:
		return
	_rematch_votes[int(_peer_to_player[peer_id])] = true
	# Every connected player must agree.
	for p_var in _peer_to_player.values():
		if not _rematch_votes.has(int(p_var)):
			_broadcast_snapshots()
			return
	_reset_match_state()


func _reset_match_state() -> void:
	if not is_server or _world_state == null:
		return
	var fresh: WorldStateScript = WorldStateScript.new()
	if not fresh.initialize():
		_rematch_votes.clear()
		for peer_id_var in _peer_to_player.keys():
			_send_rejection(int(peer_id_var), "rematch failed: data/*.json invalid")
		return
	_world_state = fresh
	_command_queue.clear()
	_rematch_votes.clear()
	is_paused = false
	# New match: release slots of players that are not connected anymore.
	var connected_slots: Array = _peer_to_player.values()
	for slot in range(_slot_tokens.size()):
		if not connected_slots.has(slot):
			_slot_tokens[slot] = ""
	for peer_id_var in _peer_to_player.keys():
		var peer_id: int = int(peer_id_var)
		if peer_id == HOST_PEER_ID and not is_dedicated:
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
	# No slot until the peer identifies itself with _rpc_hello.
	_pending_peers[peer_id] = 0.0


func _on_peer_disconnected(peer_id: int) -> void:
	if not is_server:
		return
	_pending_peers.erase(peer_id)
	if _peer_to_player.has(peer_id):
		var slot: int = int(_peer_to_player[peer_id])
		_rematch_votes.erase(slot)
		# Slot stays reserved by its token: only the same client may reclaim it.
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
		_rpc_command_rejected.rpc_id(peer_id, "server full")
		if _peer != null:
			_peer.disconnect_peer(peer_id)
		return
	if _slot_tokens[slot] == "":
		_slot_tokens[slot] = Crypto.new().generate_random_bytes(16).hex_encode()
	_peer_to_player[peer_id] = slot
	_rpc_assign_player.rpc_id(peer_id, slot, _slot_tokens[slot])
	_broadcast_snapshots()


# ---------------------------------------------------------------- client callbacks

func _on_connected_to_server() -> void:
	connection_status_changed.emit("Connected (handshake...)", true, false, local_player_id)
	_rpc_hello.rpc_id(HOST_PEER_ID, _session_token)


func _on_connection_failed() -> void:
	disconnect_peer(false)
	connection_status_changed.emit("Connection failed", false, false, -1)


func _on_server_disconnected() -> void:
	disconnect_peer(false)
	connection_status_changed.emit("Server disconnected", false, false, -1)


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
	if not is_server or _world_state == null:
		return
	_enqueue_intent(multiplayer.get_remote_sender_id(), cmd_type, payload)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_rematch() -> void:
	if is_server:
		_register_rematch_vote(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_toggle_pause() -> void:
	if is_server:
		_toggle_pause_from(multiplayer.get_remote_sender_id())


# ---------------------------------------------------------------- RPC: server -> client

@rpc("authority", "call_remote", "reliable")
func _rpc_assign_player(player_id: int, token: String) -> void:
	local_player_id = player_id
	_session_token = token
	connection_status_changed.emit("Connected (P%d)" % local_player_id, true, false, local_player_id)


@rpc("authority", "call_remote", "reliable")
func _rpc_receive_snapshot(snap: Dictionary) -> void:
	is_paused = bool(snap.get("is_paused", false))
	snapshot_received.emit(snap)


@rpc("authority", "call_remote", "reliable")
func _rpc_command_rejected(reason: String) -> void:
	command_rejected.emit(reason)


@rpc("authority", "call_remote", "reliable")
func _rpc_match_restarted() -> void:
	match_restarted.emit()
