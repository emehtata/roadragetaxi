## Supported launches always render 3D; retired selectors reject before startup.
extends SceneTree

const MapChunk := preload("res://map_chunk.gd")
const Buildings3D := preload("res://buildings_3d.gd")
var failures := 0


func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL: ", message)


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var game: Node = load("res://main.tscn").instantiate()
	root.add_child(game)
	await process_frame

	test_default_is_3d(game)
	test_camera_keys(game)
	test_on_foot_3_and_1_first_person(game)
	test_on_foot_2_top_down(game)
	test_on_foot_i_inert(game)
	test_removed_selectors_reject()
	print("release_3d_default: %d failures" % failures)
	quit(1 if failures else 0)


func test_default_is_3d(game: Node) -> void:
	var renderer: Node = game.map_layer.buildings_3d
	check(renderer != null and renderer._world is Node3D, "no args: shared 3D world exists")
	check(renderer._view == root and renderer._camera.current, "no args: gameplay viewport owns the active 3D camera")


func test_camera_keys(game: Node) -> void:
	var player := {"x": 0.0, "y": 0.0, "heading": 0.0, "speed": 8.0, "state": "DRIVING"}
	game.entities._frame = {"a": {"player": player}, "b": {"player": player}, "t": 0.0}
	game.entities._frame["a"]["on_foot"] = false
	var key := InputEventKey.new()
	key.pressed = true
	key.keycode = KEY_I
	game._unhandled_input(key)
	check(not game._windshield.visible, "KEY_I driving: no windshield view")
	for code in [KEY_3, KEY_1, KEY_2]:
		key.keycode = code
		game._unhandled_input(key)
		check(game._windshield.visible == (code != KEY_2), "key %d: 3D view %s" % [code, code != KEY_2])
		check(game.map_layer.buildings_3d.chase_on == (code == KEY_1), "key %d: chase camera only on 1" % code)

func press(game: Node, code: Key) -> void:
	var key := InputEventKey.new()
	key.pressed = true
	key.keycode = code
	game._unhandled_input(key)


func go_on_foot(game: Node) -> void:
	game.entities._frame["a"]["on_foot"] = true
	game.entities._frame["b"]["on_foot"] = true


func test_on_foot_3_and_1_first_person(game: Node) -> void:
	go_on_foot(game)
	for code in [KEY_3, KEY_1]:
		press(game, code)
		check(game._windshield.visible, "on foot key %d: first-person walking" % code)


func test_on_foot_2_top_down(game: Node) -> void:
	go_on_foot(game)
	press(game, KEY_3)
	press(game, KEY_2)
	check(not game._windshield.visible, "on foot key 2: top-down map")


func test_on_foot_i_inert(game: Node) -> void:
	go_on_foot(game)
	for start in [KEY_3, KEY_2]:
		press(game, start)
		var shown: bool = game._windshield.visible
		var mode: int = game.camera_modes.mode
		press(game, KEY_I)
		check(game._windshield.visible == shown and game.camera_modes.mode == mode, "on foot KEY_I after %d: inert" % start)


func test_removed_selectors_reject() -> void:
	for selector in [["--outdoor-2d"], ["--buildings", "2d"], ["--buildings=2d"]]:
		var out := []
		var args := PackedStringArray(["--headless", "--path", ProjectSettings.globalize_path("res://"), "--"])
		args.append_array(PackedStringArray(selector))
		var code := OS.execute(OS.get_executable_path(), args, out, true)
		var output := "".join(out)
		check(code == 2 and output.contains("Unsupported option") and output.contains("make run"), "retired selector rejects with guidance: %s (%d) %s" % [selector, code, output.right(1000)])
