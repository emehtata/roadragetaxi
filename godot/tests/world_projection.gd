## Run: godot --headless --path godot --script res://tests/world_projection.gd
## docs/specs/remove-legacy-world-renderers.md phase 2: one Node3D world drawn by the
## gameplay viewport; layer <-> screen maths come from the Camera3D (top-down affine,
## eye frustum), not from a Camera2D or canvas transform.
extends SceneTree

const B3 := preload("res://buildings_3d.gd")

var failed := false


func _initialize() -> void:
	B3.use_shaded()
	var layer = B3.new()
	root.add_child(layer)
	await process_frame  # _ready runs once the tree is up
	test_single_world(layer)
	for size in [Vector2i(1280, 720), Vector2i(900, 900), Vector2i(1600, 500)]:
		root.size = size
		test_top_down(layer)
	test_origin_shift(layer)
	test_eye_frustum(layer)
	test_camera_state()
	print("world_projection: ", "FAIL" if failed else "ok")
	quit(1 if failed else 0)


func check(ok: bool, what: String) -> void:
	if not ok:
		failed = true
		printerr("FAIL: ", what)


func place_top_down(layer, centre: Vector2, view_m: float) -> void:
	B3.view_centre = centre
	B3.view_height = B3.camera_height(view_m)
	layer.windshield_on = false
	layer._camera.position = B3.top_camera_position(centre, B3.view_height, 0.0)
	layer._camera.rotation_degrees = Vector3(-90.0, 0.0, 0.0)


func test_single_world(layer) -> void:
	check(layer._view == root and layer._sprite == null and layer._shadow_view == null, "the gameplay viewport draws the world: no composite or shadow view")
	check(layer._world is Node3D and layer._camera.get_viewport() == root and layer._camera.current, "one Node3D world, one active Camera3D in the gameplay viewport")
	var views := root.find_children("*", "SubViewport", true, false)
	check(views.is_empty(), "no SubViewport anywhere in the world")


func test_top_down(layer) -> void:
	place_top_down(layer, Vector2(4000.0, -2500.0), 80.0)
	var screen := Vector2(root.get_visible_rect().size)
	var affine: Transform2D = layer.screen_transform()
	check((affine * B3.view_centre).distance_to(screen / 2.0) < 0.01, "view centre on the screen centre")
	for offset in [Vector2(0, 0), Vector2(17, -9), Vector2(-30, 12)]:
		var p: Vector2 = B3.view_centre + offset
		check(layer.world_to_screen(p).distance_to(affine * p) < 0.05, "camera projection equals the top-down affine %s %s" % [root.size, offset])
		check(layer.screen_to_world(affine * p).distance_to(p) < 0.01, "screen -> ground round trip")
	var rect: Rect2 = layer.ground_rect()
	check(absf(rect.size.y - 80.0) < 0.01 and absf(rect.size.x / rect.size.y - screen.x / screen.y) < 1e-4, "ground rect: 80 m tall, the window's aspect")
	check(rect.get_center().distance_to(B3.view_centre) < 0.01, "ground rect centred")


func test_origin_shift(layer) -> void:
	root.size = Vector2i(1280, 720)
	place_top_down(layer, Vector2(10.0, 20.0), 60.0)
	var a: Vector2 = layer.world_to_screen(Vector2(15.0, 5.0))
	var shift := Vector2(123456.0, -98765.0)
	place_top_down(layer, Vector2(10.0, 20.0) + shift, 60.0)
	check(layer.world_to_screen(Vector2(15.0, 5.0) + shift).distance_to(a) < 0.5, "an origin shift keeps the projected location")
	check(layer.ground_rect().position.distance_to(Vector2(10.0, 20.0) + shift - layer.ground_rect().size / 2.0) < 0.01, "and the view coverage")


func test_eye_frustum(layer) -> void:
	root.size = Vector2i(1280, 720)
	place_top_down(layer, Vector2(100.0, 50.0), 40.0)  # the interest rect around the taxi
	layer.windshield_on = true
	layer.windshield_elevation = 0.0
	layer._camera.fov = 60.0
	layer._camera.position = Vector3(100.0, 1.4, 50.0)
	layer._camera.look_at(Vector3(100.0, 1.4, -50.0), Vector3.UP)  # north, -z
	check(layer.world_to_screen(Vector2(100.0, 80.0)) == Vector2.INF, "behind the eye: no screen position")
	var ahead: Vector2 = layer.world_to_screen(Vector2(100.0, 30.0))
	check(absf(ahead.x - 640.0) < 0.5 and ahead.y > 360.0, "straight ahead on the centre line, below the horizon")
	check(layer.screen_to_world(ahead).distance_to(Vector2(100.0, 30.0)) < 0.01, "eye screen -> ground round trip")
	check(layer.screen_to_world(Vector2(640.0, 10.0)) == Vector2.INF, "sky has no ground point")
	var rect: Rect2 = layer.ground_rect()
	check(rect.has_point(Vector2(100.0, -190.0)) and not rect.has_point(Vector2(100.0, -400.0)), "frustum coverage is bounded by the range")
	layer.windshield_on = false


func test_camera_state() -> void:
	var state = preload("res://world_camera.gd").new()
	state.viewport = root
	root.size = Vector2i(1280, 720)
	state.position = Vector2(12.0, -7.0)
	state.zoom = Vector2.ONE * 4.0
	state.zoom *= 2.0
	check(state.position == Vector2(12.0, -7.0) and state.zoom.x == 8.0, "the world camera holds the focus and zoom itself")
	check(root.canvas_transform.is_equal_approx(state.screen_transform(Vector2(1280, 720))), "the flat canvas items follow its transform")
	check(state.view_rect(Vector2(1280, 720)).get_center().is_equal_approx(state.position) and is_equal_approx(state.view_rect(Vector2(1280, 720)).size.x, 160.0), "the view rect is the camera's")
	state.viewport = null
	root.canvas_transform = Transform2D.IDENTITY
