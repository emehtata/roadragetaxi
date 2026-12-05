## Connection to the Python simulation server: loopback TCP, one JSON
## message per line (src/theroadragetrip/protocol.py). Receives the one-off
## "world" header, map "chunk"/"chunk_unload" messages and every tick's
## "state"; sends "command" messages on behalf of `player_id`.
## Reconnects every second while the server is not there.
class_name SimClient
extends Node

signal world_received(message: Dictionary)
signal state_received(message: Dictionary)
signal chunk_received(message: Dictionary)
signal chunk_unloaded(chunk_id: String)
signal connection_changed(connected: bool)

const PROTOCOL_VERSION := 3  # 3: player.air_height and land_bump; 2: knocked_trees

var host := "127.0.0.1"
var port := 8765
var player_id := "local_player"  # the world message says which player this client is
var connected := false
var _closing := false
var parse_usec := 0  # time spent decoding the last message (performance readout)
var save_error_count := 0
var save_count := -1  # the server's saves written (state "save_count"): a save request's acknowledgement
var home_plan: Dictionary = {}

var _peer := StreamPeerTCP.new()
var _buffer := PackedByteArray()
var _retry_in := 0.0
var _seq := 0
var _last_command: Dictionary = {}
var _parsing := {}  # generation -> worker task; every job owns its task
var _chunk_generations := {}  # chunk_id -> newest generation allowed to publish
var _next_generation := 0
var _origin := Vector2.ZERO  # the world message's centre: the worker prepares each chunk for it (MapChunk.prepare)
const CHUNK_PREFIX := "{\"type\":\"chunk\","  # protocol.encode: compact JSON, "type" first
const MapChunk := preload("res://map_chunk.gd")
const Perf := preload("res://perf.gd")


func _process(delta: float) -> void:
	if _closing:
		return
	_peer.poll()
	var status := _peer.get_status()
	if status == StreamPeerTCP.STATUS_CONNECTED:
		if not connected:
			connected = true
			_peer.set_no_delay(true)  # commands are small: sent at once, not held for Nagle (the server does the same)
			connection_changed.emit(true)
		var available := _peer.get_available_bytes()
		if available > 0:
			var result := _peer.get_data(available)
			if result[0] == OK:
				_buffer.append_array(result[1])
				_drain_lines()
	elif status == StreamPeerTCP.STATUS_NONE or status == StreamPeerTCP.STATUS_ERROR:
		if connected:
			connected = false
			_buffer.clear()
			_chunk_generations.clear()  # pending jobs belong to the lost connection
			connection_changed.emit(false)
		_retry_in -= delta
		if _retry_in <= 0.0:
			_retry_in = 1.0
			_peer = StreamPeerTCP.new()
			_peer.connect_to_host(host, port)


func _parse_chunk(line: String) -> void:
	var at := line.find("\"chunk_id\":\"") + 12
	var chunk_id := line.substr(at, line.find("\"", at) - at)
	_next_generation += 1
	var generation := _next_generation
	_chunk_generations[chunk_id] = generation
	var origin := _origin
	_parsing[generation] = WorkerThreadPool.add_task(func():
		var started := Time.get_ticks_usec()
		var message = JSON.parse_string(line)
		if typeof(message) == TYPE_DICTIONARY:
			MapChunk.prepare(message, origin)
		_chunk_parsed.call_deferred(chunk_id, generation, message, Time.get_ticks_usec() - started))


func _chunk_parsed(chunk_id: String, generation: int, message, usec: int) -> void:
	if not _parsing.has(generation):
		return
	if not WorkerThreadPool.is_task_completed(_parsing[generation]):  # never block: retry next frame
		var retry := _chunk_parsed.bind(chunk_id, generation, message, usec)
		if is_inside_tree() and not get_tree().process_frame.is_connected(retry):
			get_tree().process_frame.connect(retry, CONNECT_ONE_SHOT)
		return
	WorkerThreadPool.wait_for_task_completion(_parsing[generation])  # completed: reaps without blocking
	_parsing.erase(generation)
	preload("res://perf.gd").add("parse_chunk", usec)
	if _chunk_generations.get(chunk_id) != generation:
		return
	_chunk_generations.erase(chunk_id)
	if typeof(message) != TYPE_DICTIONARY or message.get("version") != PROTOCOL_VERSION:
		push_warning("Ignoring malformed chunk from the simulation")
		return
	chunk_received.emit(message)


func _exit_tree() -> void:
	_chunk_generations.clear()
	for task in _parsing.values():
		if WorkerThreadPool.is_task_completed(task):
			WorkerThreadPool.wait_for_task_completion(task)  # reap only; never blocks
	_parsing.clear()


func _drain_lines() -> void:
	var start := 0
	while true:
		var newline := _buffer.find(10, start)
		if newline < 0:
			break
		var started := Time.get_ticks_usec()
		var line := _buffer.slice(start, newline).get_string_from_utf8()
		if line.begins_with(CHUNK_PREFIX):  # parsed on a worker thread, delivered when done
			_parse_chunk(line)
			start = newline + 1
			continue
		var message = JSON.parse_string(line)
		parse_usec = Time.get_ticks_usec() - started
		start = newline + 1
		if typeof(message) == TYPE_DICTIONARY:
			preload("res://perf.gd").add("parse_" + str(message.get("type", "?")), parse_usec)
		if typeof(message) != TYPE_DICTIONARY or message.get("version") != PROTOCOL_VERSION:
			push_warning("Ignoring malformed message from the simulation")
			continue
		match message.get("type"):
			"world":
				if message.has("ground_error"):  # terrain on, no DEM found: flat ground, say why
					printerr("ERROR: ", message["ground_error"])
				_chunk_generations.clear()
				_origin = Vector2(message["center"][0], message["center"][1])
				world_received.emit(message)
			"state":
				save_error_count = int(message.get("state", {}).get("save_error_count", save_error_count))
				save_count = int(message.get("state", {}).get("save_count", save_count))
				state_received.emit(message)
			"home_interior":
				home_plan = message.get("plan", {})
			"chunk":
				chunk_received.emit(message)
			"chunk_unload":
				_chunk_generations.erase(message["chunk_id"])
				chunk_unloaded.emit(message["chunk_id"])
	if start > 0:
		_buffer = _buffer.slice(start)


## Hang up (tests): the client notices on the next frame, like a lost
## server, and reconnects a second later.
func drop_connection() -> void:
	_peer.disconnect_from_host()
	connected = false


## Close the server socket before a bounded selftest exits. StreamPeerTCP's
## destructor is not a reliable substitute on Windows after a live exchange.
func close_connection() -> void:
	_closing = true
	if _peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
		_peer.disconnect_from_host()
	for i in 30:  # let the peer finish its close handshake before the scene tree is destroyed
		_peer.poll()
		if _peer.get_status() == StreamPeerTCP.STATUS_NONE:
			break
		await get_tree().process_frame
	# Chunk parsing runs in WorkerThreadPool lambdas that capture this client.
	# Finish them and invalidate their deferred callbacks before quitting; Godot
	# 4.7.2 can access-violate during shutdown if a captured lambda is still live.
	# Bounded: a still-running task must never hang the quit (a blocking wait here deadlocked).
	for i in 60:
		if not _parsing.values().any(func(t): return not WorkerThreadPool.is_task_completed(t)): break
		await get_tree().process_frame
	for task in _parsing.values():
		if WorkerThreadPool.is_task_completed(task): WorkerThreadPool.wait_for_task_completion(task)  # completed: reap only
	_parsing.clear()
	_chunk_generations.clear()
	await get_tree().process_frame
	await get_tree().process_frame
	connected = false


## A player command: the simulation validates and applies it.
func send_command(command: Dictionary) -> void:
	_last_command = command
	if not connected:
		return
	_seq += 1
	_peer.put_data(command_line(command, _seq, player_id).to_utf8_buffer())


func send_pause(paused: bool) -> void:
	_last_command = {}
	if not connected:
		return
	_seq += 1
	var message := {"type": "command", "version": PROTOCOL_VERSION, "seq": _seq,
		"player_id": player_id, "command": {}, "paused": paused}
	_peer.put_data((JSON.stringify(message) + "\n").to_utf8_buffer())


## A phone answer, riding on a command with the current controls (the
## simulation applies it once). False without a connection.
func send_phone(action: String, item_id: String, request_id: int) -> bool:
	if not connected:
		return false
	_seq += 1
	var phone := {"action": action, "item_id": item_id, "request_id": request_id}
	_peer.put_data(command_line(_last_command, _seq, player_id, phone).to_utf8_buffer())
	return true


## Pause menu: the server writes the gig save slot; save_count then grows.
func send_save() -> bool:
	if not connected:
		return false
	_seq += 1
	_peer.put_data(command_line(_last_command, _seq, player_id, {}, "", true).to_utf8_buffer())
	return true


func send_clear_home() -> bool:
	if not connected:
		return false
	_seq += 1
	_peer.put_data(command_line(_last_command, _seq, player_id, {}, "", false, true).to_utf8_buffer())
	return true


func send_home_interior() -> bool:
	home_plan = {}
	if not connected:
		return false
	_seq += 1
	var message := {"type": "command", "version": PROTOCOL_VERSION, "seq": _seq,
		"player_id": player_id, "command": {}, "home_interior": true}
	_peer.put_data((JSON.stringify(message) + "\n").to_utf8_buffer())
	return true


## F12: the server writes the debug JSON (its world) at `path`.
func send_debug_snapshot(path: String) -> bool:
	if not connected:
		return false
	_seq += 1
	_peer.put_data(command_line(_last_command, _seq, player_id, {}, path).to_utf8_buffer())
	return true


static func command_line(command: Dictionary, seq: int, player: String, phone: Dictionary = {}, debug_snapshot := "", save := false, clear_home := false) -> String:
	var message := {"type": "command", "version": PROTOCOL_VERSION, "seq": seq, "player_id": player, "command": command}
	if not phone.is_empty():
		message["phone"] = phone
	if debug_snapshot != "":
		message["debug_snapshot"] = debug_snapshot
	if clear_home:
		message["clear_home"] = true
	if save:
		message["save_game"] = true
	return JSON.stringify(message) + "\n"
