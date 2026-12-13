## The Python regression requires actual process exit after FINAL_QUIT_STARTED.
extends SceneTree
const Chunk := preload('res://map_chunk.gd')
const B3 := preload('res://buildings_3d.gd')
class Shell:
	extends 'res://startup.gd'
	var saves := 0
	var delayed_save := ""
	var pending_save := Callable()
	var music_stops := 0
	var time_remembers := 0
	var server_stops := 0
	var stalled_task := -1
	var shutdown_started := 0
	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		get_tree().auto_accept_quit = false
		_build_shell()
	func _remember_game_time() -> void: time_remembers += 1  # never writes player settings
	func _stop_menu_music() -> void: music_stops += 1
	func _stop_server() -> void:
		server_stops += 1
		super._stop_server()
	func _cleanup() -> void:
		super._cleanup()
		if is_instance_valid(_game):
			var retained: bool = stalled_task < 0 or _game.sim._parsing.values().has(stalled_task) or \
				(_game.map_layer.buildings_3d._person_thread != null and _game.map_layer.buildings_3d._person_thread.is_alive()) or Chunk._lamp_orphans.has(stalled_task)
			print('CLEANUP_COMPLETE music=', music_stops, ' time=', time_remembers, ' server=', server_stops, ' owner_alive=', _game.is_inside_tree(), ' task_retained=', retained)
			if shutdown_started > 0: print('SHUTDOWN_ELAPSED_MS=', Time.get_ticks_msec() - shutdown_started)
	func _can_save() -> bool: return true
	func _save_game(done: Callable) -> void:
		saves += 1
		if delayed_save != "":
			pending_save = done
			return
		await get_tree().process_frame
		done.call(true)
var failures := 0
func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		printerr('FAIL: ', message)
func _initialize() -> void:
	print('FIXTURE_PID=', OS.get_process_id())
	run.call_deferred()
func game(shell: Shell) -> Node:
	var node := preload('res://main.tscn').instantiate()
	shell._game = node
	node.shutdown_forced.connect(shell._cleanup)
	shell.add_child(node)
	node.set_process(false)
	node.sim.set_process(false)
	return node
func pending_work(node: Node) -> Node:
	var chunk := Chunk.new()
	node.add_child(chunk)
	chunk._forest_rows = [[Vector2.ZERO, 'pine', 0.5]]
	chunk.forest_node_hook = func():
		OS.delay_msec(250)
		var tree := Node3D.new()
		tree.set_meta('forest_build_ms', 0.0)
		return tree
	chunk._request_forest()
	chunk.street_lights = PackedVector2Array([Vector2.ONE])
	chunk._data = {'street_lights': [[1.0, 1.0, 0.0]]}
	chunk.lamp_arrays_hook = func(_rows, _ground):
		OS.delay_msec(250)
		return {'transforms': []}
	chunk._lamps_3d()
	chunk._building_task = WorkerThreadPool.add_task(func():
		OS.delay_msec(250)
		chunk._queue_meshes.call_deferred({}, chunk._mesh_build))
	node.sim._parse_chunk('{"type":"chunk","version":3,"chunk_id":"pending","bounds":[0,0,500,500]}')
	var client: SimClient = node.sim
	client._chunk_generations['held'] = -1
	client._parsing[-1] = WorkerThreadPool.add_task(func():
		OS.delay_msec(250)
		client._chunk_parsed.call_deferred('held', -1, {'version': 3}, 0))
	client.chunk_received.connect(func(message):
		check(message.get('chunk_id') != null, 'closing parse result never publishes'))
	var renderer: Node = node.map_layer.buildings_3d
	B3.defer_builds = true
	renderer.place_body('shutdown', func():
		OS.delay_msec(250)
		return {}, Vector2.ZERO, 0.0, 0.0, 0.0, true)
	return chunk
func test_stop_then_restart(shell: Shell) -> void:
	var first := game(shell)
	pending_work(first)
	shell._stop_game()
	await shell._stop_game()
	await process_frame
	check(not is_instance_valid(first), 'first game freed after workers retire')
	var second := game(shell)
	var chunk := Chunk.new()
	second.add_child(chunk)
	chunk._forest_rows = [[Vector2.ZERO, 'pine', 0.5]]
	chunk.forest_node_hook = func():
		var tree := Node3D.new()
		tree.set_meta('forest_build_ms', 0.0)
		return tree
	chunk._request_forest()
	var deadline := Time.get_ticks_msec() + 2000
	while chunk._forest_task >= 0 and Time.get_ticks_msec() < deadline:
		await process_frame
	check(chunk._forest_task == -1, 'second game publishes a new forest result')
	await shell._stop_game()
	await process_frame
func test_repeated_quit_and_pending_work(shell: Shell, mode: String) -> void:
	if mode != 'menu':
		var node := game(shell)
		var chunk := pending_work(node)
		paused = mode == 'paused' or mode == 'save'
		# The workers must already be running when teardown begins.
		OS.delay_msec(30)
		check(chunk._forest_task >= 0, 'forest work queued at quit')
	if mode == 'menu':
		shell._main_menu()
	print('FINAL_QUIT_STARTED')
	if mode == 'menu':
		for child in shell._body.get_children():
			if child is Button and child.text == shell._t('quit'):
				child.pressed.emit()
				child.pressed.emit()
				break
	elif mode == 'window':
		shell.notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
		shell.notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	elif mode == 'save':
		shell._confirm_quit()
		shell._save_and_quit()
		shell._save_and_quit()
		check(shell.saves == 1, 'one save request before exit')
	else:
		shell._discard_quit()
		shell._discard_quit()
func stalled_work(node: Node, kind: String) -> void:
	var started := Semaphore.new()
	var blocked := Semaphore.new()
	var worker := func():
		started.post()
		blocked.wait()  # never released: the test requires OS process termination
	var task := WorkerThreadPool.add_task(worker)
	while not started.try_wait():
		await process_frame
	node.get_parent().stalled_task = task
	if kind == 'combined':
		node.sim._parsing[-2] = WorkerThreadPool.add_task(func(): OS.delay_msec(1500))
		kind = 'person'
	match kind:
		'parse': node.sim._parsing[-1] = task
		'person': node.map_layer.buildings_3d._person_submit('stalled', func() -> Dictionary:
			blocked.wait()  # never released, as the pool task above
			return {})
		'chunk':
			var chunk := Chunk.new()
			node.add_child(chunk)
			chunk._building_task = task
	node.tree_exiting.connect(func(): printerr('OWNER_DESTROYED'))
func stalled_exit(shell: Shell, kind: String, path: String) -> void:
	var node := game(shell)
	await stalled_work(node, kind)
	paused = path == 'paused'
	shell.shutdown_started = Time.get_ticks_msec()
	print('FINAL_QUIT_STARTED')
	match path:
		'window':
			shell.notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
			shell.notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
		'menu_stop':
			shell._stop_game()
			shell._stop_game()
		'direct':
			node.request_quit()
			node.request_quit()
		_:
			shell._discard_quit()
			shell._discard_quit()
func delayed_save(shell: Shell, ack: String) -> void:
	var node := game(shell)
	shell.delayed_save = ack
	paused = true
	shell._confirm_quit()
	shell._save_and_quit()
	shell._save_and_quit()
	await create_timer(3.2).timeout
	check(not node._shutting_down and shell.saves == 1, 'save acknowledgement precedes shutdown deadline')
	print('SAVE_PENDING_ALIVE')
	if ack == 'success':
		await stalled_work(node, 'parse')
		print('SAVE_ACKNOWLEDGED')
		print('FINAL_QUIT_STARTED')
		shell.pending_save.call(true)
	else:
		if ack == 'failure':
			shell.pending_save.call(false)
			check(shell._pause_status.text == shell._t('save_failed'), 'failed save keeps retry choices')
		else:
			# The real save implementation resolves a missing ack with false after its timeout.
			check(shell._quit_save_pending, 'missing acknowledgement stays pending')
			shell.pending_save.call(false)
		check(not shell._quit_save_pending and not node._shutting_down, 'failure does not start shutdown')
		print('SAVE_RETRY_CANCEL_AVAILABLE')
		print('FINAL_QUIT_STARTED')
		shell._cancel_quit()
		shell._quit_game()
func direct_quit_code(shell: Shell) -> void:
	var node := game(shell)
	pending_work(node)
	print('DIRECT_QUIT_CODE=23')
	print('FINAL_QUIT_STARTED')
	node.request_quit(23)
	node.request_quit(23)
func orphan_reap(shell: Shell) -> void:
	var node := game(shell)
	var chunk := Chunk.new()
	node.add_child(chunk)
	var started := Semaphore.new()
	var release := Semaphore.new()
	var task := WorkerThreadPool.add_task(func():
		started.post()
		release.wait())
	chunk._building_task = task
	while not started.try_wait():
		await process_frame
	chunk.free()  # its worker outlives the removed chunk, with no new lamp build
	check(Chunk._lamp_orphans.has(task), 'removed chunk retains its running task')
	node._process(0.0)
	var live_retained := Chunk._lamp_orphans.has(task)
	check(live_retained, 'ordinary frame cleanup retains an incomplete orphan')
	release.post()
	node.set_process(true)
	var deadline := Time.get_ticks_msec() + 2000
	while Chunk._lamp_orphans.has(task) and Time.get_ticks_msec() < deadline:
		await process_frame
	node.set_process(false)
	var complete := not Chunk._lamp_orphans.has(task)
	check(complete, 'ordinary frame cleanup reaps the completed orphan without a lamp rebuild')
	print('ORPHAN_REAP complete=', complete, ' live_retained=', live_retained)
	print('FINAL_QUIT_STARTED')
	node.request_quit(1 if failures else 0)
func run() -> void:
	var args := OS.get_cmdline_user_args()
	var mode := args[0] if not args.is_empty() else 'running'
	var shell := Shell.new()
	root.add_child(shell)
	if mode != 'external' and OS.has_environment('RRT_SHUTDOWN_SERVER_PID'):
		shell._server_pid = int(OS.get_environment('RRT_SHUTDOWN_SERVER_PID'))
	if OS.has_environment('RRT_SHUTDOWN_STATUS_PATH'):
		shell._startup_path = OS.get_environment('RRT_SHUTDOWN_STATUS_PATH')
	if mode.begins_with('stalled_'):
		var parts := mode.trim_prefix('stalled_').split('_', true, 1)
		await stalled_exit(shell, parts[0], parts[1])
		return
	if mode.begins_with('save_delayed_'):
		await delayed_save(shell, mode.trim_prefix('save_delayed_'))
		return
	if mode == 'direct_code':
		direct_quit_code(shell)
		return
	if mode == 'orphan_reap':
		await orphan_reap(shell)
		return
	if mode == 'owned':
		shell._server_pid = int(OS.get_environment('RRT_SHUTDOWN_SERVER_PID'))
	if mode in ['owned', 'external']:
		shell._startup_path = OS.get_environment('RRT_SHUTDOWN_STATUS_PATH')
		mode = 'menu'
	if mode == 'restart':
		await test_stop_then_restart(shell)
		mode = 'menu'
	if failures:
		quit(1)
		return
	await test_repeated_quit_and_pending_work(shell, mode)
