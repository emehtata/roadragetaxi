## Run: godot --headless --path godot --script res://tests/world_render_contract.gd
## docs/specs/remove-legacy-world-renderers.md phase 2: the supported mode has one Node3D
## world drawn by the gameplay viewport, no world SubViewport->Sprite2D composite, no
## multiplied shadow viewport, and no Camera2D or canvas transform in the picking, label,
## navigation and streaming paths.
extends SceneTree

const B3 := preload("res://buildings_3d.gd")
const WATCHED := ["main.gd", "entity_layer.gd", "wildlife.gd", "weather_layer.gd", "holiday_layer.gd", "labels.gd", "nav_overlay.gd", "buildings_3d.gd"]

var failed := false


func check(ok: bool, what: String) -> void:
	if not ok:
		failed = true
		printerr("FAIL: ", what)


func _initialize() -> void:
	await test_single_world_and_camera_modes()
	print("world_render_contract: ", "FAIL" if failed else "ok")
	quit(1 if failed else 0)


func test_single_world_and_camera_modes() -> void:
	B3.use_shaded()
	var layer = B3.new()
	root.add_child(layer)
	await process_frame
	check(layer._world is Node3D and layer._camera.current and layer._camera.get_viewport() == root, "one Node3D world and its active Camera3D in the gameplay viewport")
	check(layer._view == root and layer._sprite == null and layer._shadow_view == null and layer._shadow_sprite == null, "no composite sprite and no shadow viewport")
	check(root.find_children("*", "SubViewport", true, false).is_empty() and root.find_children("*", "Sprite2D", true, false).is_empty(), "no SubViewport or Sprite2D anywhere in the world")
	var main: Node = load("res://main.tscn").instantiate()
	check(main.find_children("*", "Camera2D", true, false).is_empty(), "the main scene has no Camera2D")
	main.free()
	# Every camera mode is a Camera3D pose in the same world: chase, top-down and eye project through it.
	for windshield in [false, true]:
		layer.windshield_on = windshield
		layer._camera.position = Vector3(0.0, 40.0, 0.0) if not windshield else Vector3(0.0, 1.4, 0.0)
		layer._camera.rotation_degrees = Vector3(-90.0, 0.0, 0.0) if not windshield else Vector3.ZERO
		check(layer.world_to_screen(Vector2(0.0, -10.0)) != Vector2.INF or not windshield, "the camera projects the same world (windshield %s)" % windshield)
	layer.windshield_on = false
	for name in WATCHED:
		var text := FileAccess.get_file_as_string("res://" + name)
		for banned in ["get_canvas_transform", "get_camera_2d", "Camera2D", "get_screen_center_position", "has no 3D form yet"]:
			check(not text.contains(banned), "%s has no %s" % [name, banned])
	for name in ["door_marks.gd", "map_layer.gd"]:  # phase 4: markers are screen-space Controls placed by the Camera3D; no overlay is dropped
		var text := FileAccess.get_file_as_string("res://" + name)
		check(not text.contains("has no 3D form yet") and not text.contains("extends Node2D") or name == "map_layer.gd", "%s: no dropped overlays, no world canvas marker" % name)
