## The Python regression requires actual process exit after FINAL_QUIT_STARTED.
extends SceneTree
const Chunk := preload('res://map_chunk.gd')
const B3 := preload('res://buildings_3d.gd')
class Shell:
	extends 'res://startup.gd'
	var saves := 0
	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		get_tree().auto_accept_quit = false
		_build_shell()
	func _remember_game_time() -> void: pass  # fixture never writes player settings
	func _can_save() -> bool: return true
	func _save_game(done: Callable) -> void:
		saves += 1
		await get_tree().process_frame
		done.call(true)
var failures := 0
func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		printerr('FAIL: ', message)
func _initialize() -> void: run.call_deferred()
func game(shell: Shell) -> Node:
	var node := preload('res://main.tscn').instantiate()
	shell._game = node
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
func run() -> void:
	var args := OS.get_cmdline_user_args()
	var mode := args[0] if not args.is_empty() else 'running'
	var shell := Shell.new()
	root.add_child(shell)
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
