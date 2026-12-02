## Real CharacterBody3D movement in the generated interior's isolated physics world.
extends SceneTree

const View := preload("res://home_first_person.gd")
const Walk := preload("res://home_plan.gd")
var failures := 0

class Shell extends 'res://startup.gd':
	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		_build_shell()

class Client extends SimClient:
	var reply: Dictionary
	var requests := 0
	func _process(_delta: float) -> void:
		pass
	func send_home_interior() -> bool:
		requests += 1
		home_plan = reply
		return true



func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL: ", message)


func _initialize() -> void:
	call_deferred("_run")


func settle_hint(view) -> void:
	for frame in 5:
		view._process(0.0)
		await process_frame


func check_hint_bounds(view, expected: String) -> void:
	var hint: Label = view._hint
	var rect := hint.get_global_rect()
	check(hint.text == expected, "complete localized hint and conditional prompts retained")
	check(rect.position.x >= 12.0 and rect.end.x <= root.size.x - 12.0 + 0.1, "hint fits horizontal margins " + view.language + " " + str(root.size))
	check(rect.position.y >= 0.0 and rect.end.y <= root.size.y - 12.0 + 0.1, "hint retains bottom clearance")
	check(hint.get_visible_line_count() == hint.get_line_count(), "all hint lines visible")
	check(hint.size.y + 0.1 >= hint.get_minimum_size().y, "hint has full text height")


func test_hint_wraps_all_prompts(view) -> void:
	var text := View.T
	var near_door := Vector3(view._door.x, 0.01, -view._door.y)
	for language in ["en", "fi", "de"]:
		view.language = language
		for dimensions in [Vector2i(640, 480), Vector2i(1280, 720)]:
			root.size = dimensions
			view.player.position = near_door
			view.player.controls_enabled = false
			view.is_home = false
			await settle_hint(view)
			check_hint_bounds(view, text.text("home_first_person_hint", language) + " · " + text.text("house_leave_prompt", language) + " · " + text.text("home_choose_hint", language) + " · " + text.text("home_mouse_resume", language))
			for flags in 8:
				view.player.position = near_door if flags & 1 else near_door + Vector3(20, 0, 0)
				view.is_home = not bool(flags & 2)
				view.player.controls_enabled = not bool(flags & 4)
				await settle_hint(view)
				var expected: String = text.text("home_first_person_hint", language)
				for option in [[1, "house_leave_prompt"], [2, "home_choose_hint"], [4, "home_mouse_resume"]]:
					if flags & option[0]:
						expected += " · " + text.text(option[1], language)
				check_hint_bounds(view, expected)



func test_hint_resize_and_reset(view) -> void:
	for language in ["en", "fi", "de"]:
		view.language = language
		for dimensions in [Vector2i(1280, 720), Vector2i(640, 480), Vector2i(1280, 720)]:
			root.size = dimensions
			view.player.position = Vector3(view._door.x, 0.01, -view._door.y)
			view.player.controls_enabled = false
			view.is_home = false
			await settle_hint(view)
			var long_height: float = view._hint.size.y
			view.player.position += Vector3(20.0, 0.0, 0.0)
			view.player.controls_enabled = true
			view.is_home = true
			await settle_hint(view)
			check_hint_bounds(view, View.T.text("home_first_person_hint", language))
			check(view._hint.get_line_count() == 1 and view._hint.size.y <= long_height, "short hint restores natural height")
			var short_rect: Rect2 = view._hint.get_global_rect()
			await settle_hint(view)
			check(view._hint.get_global_rect().is_equal_approx(short_rect), "repeated layout does not drift")
	view.player.controls_enabled = false

func _run() -> void:
	var plans: Array = JSON.parse_string(FileAccess.get_file_as_string("res://tests/data/home_plans.json"))
	var view := View.new()
	view._recenter_mouse = false
	root.add_child(view)
	var exterior := Camera2D.new()
	root.add_child(exterior)
	exterior.position = Vector2(17, 29)
	var original_camera := exterior.transform
	for plan in plans:
		check(view.enter(plan), str(plan["building_id"]) + ": safe spawn")
		if not view.visible:
			continue
		var player = view.player
		player.controls_enabled = false
		for i in 15:
			await physics_frame
		check(player.is_on_floor() and absf(player.position.y) < 0.03, "gravity settles capsule on floor")
		var shape := PhysicsShapeQueryParameters3D.new()
		shape.shape = player.get_child(0).shape
		shape.transform = player.global_transform * player.get_child(0).transform
		shape.exclude = [player.get_rid()]
		# Move slightly up so resting floor contact is not counted as wall penetration.
		shape.transform.origin.y += 0.02
		check(player.get_world_3d().direct_space_state.intersect_shape(shape).is_empty(), "spawn capsule clears walls and lintel")
		view.leave()
		check(view.get_child_count() == 0 and view.player == null, "exit releases world and controller")
	check(view.enter(plans[0]), "movement test enters")
	var p = view.player
	p.controls_enabled = false
	p.set_physics_process(false)
	await test_hint_wraps_all_prompts(view)
	await test_hint_resize_and_reset(view)
	view.language = "en"
	await physics_frame
	await physics_frame
	var hall: Array = plans[0]["rooms"][0]["label_at"]
	for direction in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1), Vector2(1, 1)]:
		p.position = Vector3(hall[0], 0.01, -hall[1])
		p.rotation.y = 0
		p.velocity = Vector3.ZERO
		var before: Vector3 = p.position
		p.walk(direction, 1.0 / 60)
		var travelled: float = Vector2(p.position.x - before.x, p.position.z - before.z).length()
		check(absf(travelled - p.walking_speed / 60.0) < 0.005, "all four directions and diagonal have equal horizontal speed")
	p.look(Vector2(100, 10000))
	check(p.rotation.y < 0 and is_equal_approx(p.head.rotation.x, deg_to_rad(-85)), "mouse yaw and lower pitch clamp")
	p.look(Vector2(0, -20000))
	check(is_equal_approx(p.head.rotation.x, deg_to_rad(85)) and p.rotation.z == 0, "upper pitch clamp and no roll")
	p.position = Vector3(hall[0], 0.01, -hall[1])
	p.rotation.y = PI / 2.0
	p.velocity = Vector3.ZERO
	var facing_start: Vector3 = p.position
	p.walk(Vector2(0, -1), 1.0 / 60)
	check(p.position.x < facing_start.x and absf(p.position.z - facing_start.z) < 0.001, "forward follows yaw, not camera pitch")
	# Walk through every internal door, and then drive into its adjacent solid wall.
	for door in plans[0]["doors"]:
		if int(door["rooms"][0]) == -1:
			continue
		var a := Vector2(door["points"][0][0], door["points"][0][1])
		var b := Vector2(door["points"][1][0], door["points"][1][1])
		var middle := (a + b) / 2.0
		var n := (b - a).orthogonal().normalized()
		p.rotation.y = 0
		p.velocity = Vector3.ZERO
		p.position = Vector3(middle.x - n.x * 0.7, 0.01, -middle.y + n.y * 0.7)
		for i in 30:
			p.walk(Vector2(n.x, -n.y), 1.0 / 60)
		check((Vector2(p.position.x, -p.position.z) - middle).dot(n) > 0.6, "capsule walks through internal door")
		var solid := middle + (b - a).normalized() * 1.0
		p.position = Vector3(solid.x - n.x * 0.7, 0.01, -solid.y + n.y * 0.7)
		p.velocity = Vector3.ZERO
		for i in 30:
			p.walk(Vector2(n.x, -n.y), 1.0 / 60)
		check((Vector2(p.position.x, -p.position.z) - solid).dot(n) < -0.3, "solid wall stops capsule")
	var entrance := Walk.front_door(plans[0])
	var inward: Vector2 = entrance["inward"]
	var inside: Vector2 = entrance["middle"] + inward * 0.6
	p.position = Vector3(inside.x, 0.01, -inside.y)
	p.rotation.y = 0
	p.velocity = Vector3.ZERO
	for i in 40:
		p.walk(Vector2(-inward.x, inward.y), 1.0 / 60)
	check((Vector2(p.position.x, -p.position.z) - entrance["middle"]).dot(inward) > 0.25 and p.position.y > -0.02, "front door threshold prevents falling into the exterior void")
	view.capture_mouse()
	print("home_first_person: display=%s mouse_mode=%d" % [DisplayServer.get_name(), Input.mouse_mode])
	if DisplayServer.get_name() != "headless":
		check(Input.mouse_mode == Input.MOUSE_MODE_CAPTURED, "entry captures cursor")
		var capture_warp := InputEventMouseMotion.new()
		capture_warp.screen_relative = Vector2(10000, 10000)
		var captured_yaw: float = p.rotation.y
		view.handle_input(capture_warp)
		view._process(1.0 / 60)
		check(is_equal_approx(p.rotation.y, captured_yaw), "capture recenter motion does not turn the camera")
		for scale in [1.0, 9.0, 24.0]:
			var motion := InputEventMouseMotion.new()
			motion.relative = Vector2(10, 4)
			motion.screen_relative = Vector2(10, 4)
			var transformed: InputEventMouseMotion = motion.xformed_by(Transform2D.IDENTITY.scaled(Vector2.ONE * scale))
			p.head.rotation.x = 0
			var yaw: float = p.rotation.y
			for step in 5:
				view.handle_input(transformed)
			view._process(1.0 / 60)
			check(is_equal_approx(p.rotation.y, yaw - 50.0 * p.mouse_sensitivity), "repeated mouse yaw is independent of viewport scale")
			check(is_equal_approx(p.head.rotation.x, -20.0 * p.mouse_sensitivity), "mouse pitch uses screen pixels once")
	if DisplayServer.get_name() != "headless":
		var burst := InputEventMouseMotion.new()
		burst.screen_relative = Vector2(100000, 0)
		var before_burst: float = p.rotation.y
		for i in 20:
			view.handle_input(burst)
		view._process(1.0 / 60)
		check(absf(p.rotation.y - before_burst) <= View.MAX_LOOK_SPEED / 60.0 + 0.0001, "large X11 motion bursts cannot spin multiple turns in a frame")
		var after_burst: float = p.rotation.y
		view._process(1.0 / 60)
		check(is_equal_approx(p.rotation.y, after_burst), "excess mouse motion cannot keep spinning later frames")
	view.set_paused(true)
	check(not p.controls_enabled and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "pause releases cursor and movement")
	view.set_paused(false)
	check(p.controls_enabled, "resume restores exploration")
	view._notification(NOTIFICATION_APPLICATION_FOCUS_OUT)
	check(not p.controls_enabled, "focus loss stops movement")
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	check(view.handle_input(click) and p.controls_enabled, "click recaptures after focus loss")
	if DisplayServer.get_name() == "X11":
		view.release_mouse()
		view._recenter_mouse = true
		view.capture_mouse()
		check(Input.mouse_mode == Input.MOUSE_MODE_CONFINED_HIDDEN, "X11 bypasses captured raw input")
		var center := Vector2(DisplayServer.window_get_size()) / 2.0
		for offset in [Vector2(20, 10), Vector2(-20, -10), Vector2.ZERO]:
			var yaw: float = p.rotation.y
			var pitch: float = p.head.rotation.x
			DisplayServer.warp_mouse(center + offset)
			view._process(1.0 / 60)
			check(is_equal_approx(p.rotation.y, yaw - offset.x * p.mouse_sensitivity), "X11 cursor motion preserves horizontal direction")
			check(is_equal_approx(p.head.rotation.x, pitch - offset.y * p.mouse_sensitivity), "X11 cursor motion preserves vertical direction")
	view.leave()
	check(Input.mouse_mode == Input.MOUSE_MODE_VISIBLE and exterior.transform == original_camera, "exit restores cursor and preserves exterior camera")
	var invalid: Dictionary = plans[0].duplicate(true)
	invalid["footprint"] = [[100, 100], [101, 100], [101, 101], [100, 101]]
	check(not view.enter(invalid) and not view.visible, "invalid spawn fails without leaving resources")
	check(view.get_child_count() == 0, "failed entry leaves no world")
	for malformed in [{}, {"error": "home_unavailable"}, {"footprint": []}, {"footprint": [[0, 0], [1, 0], [1, 1]], "rooms": []}]:
		check(not view.enter(malformed) and view.get_child_count() == 0, "malformed or error plan leaves no invisible interior")
	var no_door: Dictionary = plans[0].duplicate(true)
	no_door.erase("doors")
	check(not view.enter(no_door) and view.get_child_count() == 0, "missing door is safely rejected")
	var no_walls: Dictionary = plans[0].duplicate(true)
	no_walls.erase("walls")
	check(not view.enter(no_walls), "missing walls cannot open an unbounded interior")
	view.free()
	exterior.free()
	# Exercise the game's actual entry, input, pause and mode-selection paths.
	var shell := Shell.new()
	root.add_child(shell)
	var game = load("res://main.tscn").instantiate()
	game.get_node("SimClient").set_script(Client)
	shell._game = game
	shell.add_child(game)
	shell._panel.visible = false
	game.set_process(false)
	game.sim.reply = plans[0]
	game.map_layer._layer_3d()
	game.set_interior_options(0.003)
	var state := {"home_door": {"indoors": true, "is_home": true}}
	game._home_view(state)
	check(game.sim.requests == 1, "entry requests the selected house's plan")
	game._home_view(state)
	check(game.home_first_person.visible, "game always enters first-person mode")
	check(game._home_world_hidden and not game.map_layer.buildings_3d._world.visible, "opaque interior suspends hidden exterior drawing")
	game.set_language("de")
	check(game.home_first_person.language == "de", "language changes reach the active supported interior")
	game.set_language("en")
	var capture := Input.mouse_mode
	game.phone.is_open = true
	game._refresh_chase_mouse()
	check(Input.mouse_mode == capture and game.home_first_person.player.controls_enabled, "hidden exterior phone offers cannot steal indoor mouse ownership")
	game.phone.is_open = false
	var key := InputEventKey.new()
	key.physical_keycode = KEY_W
	key.keycode = KEY_W
	key.pressed = true
	Input.parse_input_event(key)
	Input.flush_buffered_events()
	check(Input.is_action_pressed("interior_forward"), "W uses the indoor Input Map action")
	game._input(key)
	if DisplayServer.get_name() != "headless":
		game.home_first_person.release_mouse()
		game.home_first_person._recenter_mouse = false
		game.home_first_person.capture_mouse()
		var motion := InputEventMouseMotion.new()
		motion.relative = Vector2(10, 4)
		motion.screen_relative = Vector2(10, 4)
		game.home_first_person.handle_input(motion)  # discard the first capture motion
		var yaw: float = game.home_first_person.player.rotation.y
		for i in 5:
			Input.parse_input_event(motion.duplicate())
			Input.flush_buffered_events()
		game.home_first_person._process(1.0 / 60)
		check(is_equal_approx(game.home_first_person.player.rotation.y, yaw - 0.15), "window mouse input reaches indoor look exactly once")
	var release := key.duplicate()
	release.pressed = false
	Input.parse_input_event(release)
	Input.flush_buffered_events()
	check(not game.drive.any_held(), "indoor movement does not reach exterior driving")
	game.set_interior_paused(true)
	check(not game.home_first_person.player.controls_enabled, "game pause stops controller")
	game.set_interior_paused(false)
	check(game.home_first_person.player.controls_enabled, "game resume restores controller")
	if DisplayServer.get_name() != "headless":
		shell._pause_menu()
		check(paused and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE and not game.home_first_person.player.can_process(), "Escape menu releases cursor and pauses physics")
		shell._pause_menu()  # returning from settings rebuilds the same menu
		shell._resume()
		check(not paused and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED, "menu resume recaptures cursor after navigating settings")
	key = InputEventKey.new()
	key.keycode = KEY_E
	key.pressed = true
	game._unhandled_input(key)
	check(game._home_door_pending, "E at entrance requests the existing server exit")
	game._home_view({"home_door": {"indoors": false}})
	check(not game.home_first_person.visible and game.home_first_person.get_child_count() == 0, "server exit tears down the 3D view")
	check(not game._home_world_hidden and game.map_layer.buildings_3d._world.visible, "exit restores exterior visibility")
	game.sim.reply = plans[4]
	game.set_interior_options(0.003)
	game._home_view(state)
	game._home_view(state)
	check(game.sim.requests == 2 and game.home_first_person.visible, "a different house always uses a fresh 3D plan")
	game._home_view({"home_door": {"indoors": false}})
	game.set_interior_options(0.002)
	game.sim.reply = invalid
	game._home_view(state)
	game._home_view(state)
	check(not game.home_first_person.visible and game._home_entry_rejected and game._home_door_pending, "unsafe spawn stays outside and requests authoritative exit")
	game._home_door_pending = false
	game._home_view(state)
	check(not game._home_door_pending and game.sim.requests == 3, "rejected entry neither repeats exit nor reloads plan")
	game._home_view({"home_door": {"indoors": false}})
	check(not game._home_entry_rejected, "server exit acknowledgement restores outdoors")
	game.sim.reply = plans[0]
	game._home_view(state)
	game._home_view(state)
	game._home_view({"home_door": {"indoors": false}})
	game.sim.reply = {}
	game._home_view(state)
	game._home_plan_started = Time.get_ticks_msec() - 10001
	game._home_view(state)
	check(game._home_entry_rejected and game._home_door_pending and not game.home_first_person.visible, "timed-out loading requests safe authoritative exit")
	game._on_connection(false)
	check(not game._home_entry_rejected and not game._home_plan_asked, "disconnect clears the rejected request lifecycle")
	check(not game.home_first_person.visible and game.home_first_person.player == null, "disconnect releases interior and mouse")
	# Drain the real game's opening phone sound before shutting down the audio mixer.
	for voice in game.audio.get_children():
		if voice is AudioStreamPlayer or voice is AudioStreamPlayer2D:
			voice.stop()
	await physics_frame
	await physics_frame
	shell._game = null
	game.queue_free()
	shell.queue_free()
	await process_frame
	print("HOME_FIRST_PERSON: %d plans, %d failures" % [plans.size(), failures])
	quit(1 if failures else 0)
