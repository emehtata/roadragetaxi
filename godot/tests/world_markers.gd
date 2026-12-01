## Run: godot --headless --path godot --script res://tests/world_markers.gd
## docs/specs/remove-legacy-world-renderers.md phase 4: dynamic effects live in the shared 3D
## world, and world markers (picking, labels, door marks, the target arrow) project through the
## live Camera3D from the top-down, chase and eye cameras.
extends SceneTree

const B3 := preload("res://buildings_3d.gd")
const Labels := preload("res://labels.gd")
const Holidays := preload("res://holiday_layer.gd")
const Entities := preload("res://entity_layer.gd")
const Doors := preload("res://door_marks.gd")

var failed := false


func check(ok: bool, what: String) -> void:
	if not ok:
		failed = true
		printerr("FAIL: ", what)


func _initialize() -> void:
	B3.use_shaded()
	var layer = B3.new()
	root.add_child(layer)
	await process_frame
	root.size = Vector2i(1280, 720)
	await process_frame
	B3.view_height = 60.0
	test_fx_batch(layer)
	test_holiday_scenes(layer)
	test_markers_in_every_camera(layer)
	test_elevated_picking(layer)
	test_label_occlusion()
	test_tracks(layer)
	print("world_markers: ", "FAIL" if failed else "ok")
	quit(1 if failed else 0)


func test_fx_batch(layer) -> void:
	var fx = layer.fx("test")
	check(layer.fx("test") == fx and fx.get_parent() == layer._world, "one named batch, in the shared 3D world")
	fx.clear()
	fx.commit()
	check(not fx.visible and fx.mesh == null, "an empty batch is hidden")
	fx.ring(Vector3(0, 0.1, 0), 2.0, 0.1, Color.WHITE)
	fx.disc(Vector3.ZERO, 1.0, Color.RED, 8)
	fx.line(Vector3.ZERO, Vector3(0, 3, 0), 0.2, Color.BLUE)
	fx.blob(Vector3(0, 1, 0), 0.5, 0.5, Color.GREEN)
	fx.commit()
	check(fx.visible and fx.mesh != null and fx.mesh.get_aabb().size.y >= 3.0, "ring, disc, upright line and blob upload as geometry with height")
	check(fx.layers & layer._camera.cull_mask != 0, "the gameplay camera sees the batch")


func test_holiday_scenes(layer) -> void:
	var map := Node2D.new()
	root.add_child(map)
	var holidays := Holidays.new()
	root.add_child(holidays)
	holidays.setup(map)
	holidays.poles = PackedVector2Array([Vector2(5, 5)])
	holidays._flags = "full"
	holidays._wind = Vector2(4, 0)
	holidays._draw_flags()
	var flags = layer.fx("flags")
	check(flags.mesh != null and flags.mesh.get_aabb().size.y > 8.0, "a flagpole and its flag stand 9 m up in the 3D world")
	holidays.bonfires = PackedVector2Array([Vector2(-20, 3)])
	holidays._draw_bonfires()
	check(layer.fx("bonfires").mesh != null and layer.fx("bonfires").mesh.get_aabb().size.y > 4.0, "a bonfire's flames rise in the 3D world")
	holidays.sites = PackedVector2Array([Vector2(30, 30)])
	holidays.clock = Holidays.RISE_S + 1.0 - fposmod(absf(30.0 * 0.17 + 30.0 * 0.31), Holidays.CYCLE_S)
	holidays._draw_fireworks()
	check(layer.fx("fireworks").mesh != null and layer.fx("fireworks").mesh.get_aabb().position.y > 20.0, "a firework bursts high above its launch point")
	holidays.yards = PackedVector2Array([Vector2(8, -8)])
	holidays._draw_decorations()
	check(layer.fx("decorations").mesh != null, "halloween yard decorations are 3D")
	holidays.ghosts = PackedVector2Array([Vector2(0, -15)])
	holidays._draw_ghosts()
	check(layer.fx("ghosts").mesh != null, "ghosts hover in 3D")
	holidays._fx_off("flags")
	check(not layer.fx("flags").visible, "a scene that ends leaves nothing in the world")
	holidays.free()
	map.free()


## The eye camera 1.4 m up looking north (-Z) and the top-down camera over the same spot.
func test_markers_in_every_camera(layer) -> void:
	var project := Callable(layer, "project_marker")
	layer.windshield_on = true
	layer.windshield_elevation = 0.0
	layer._camera.position = Vector3(0.0, 1.4, 0.0)
	layer._camera.rotation_degrees = Vector3.ZERO
	var ahead: Vector2 = project.call(Vector2(0.0, -12.0), 0.9)
	check(ahead != Vector2.INF and absf(ahead.x - root.get_visible_rect().size.x / 2.0) < 1.0, "eye camera: a point dead ahead projects to the screen centre column")
	check(project.call(Vector2(0.0, 12.0), 0.9) == Vector2.INF, "eye camera: a point behind it does not project (markers are culled)")
	# Picking through the camera: a pedestrian 12 m ahead, a bus 30 m ahead and to the right, one behind.
	var entities := Entities.new()
	entities.px_per_m = 5.0
	var state := {"pedestrians": [{"id": 7, "x": 0.0, "y": 12.0, "heading": 0.0}, {"id": 9, "x": 0.0, "y": -12.0, "heading": 0.0}],
		"npcs": [{"id": 8, "x": 6.0, "y": 30.0, "heading": 0.0, "length_m": 12.0}]}
	entities._frame = {"a": state, "b": state, "t": 0.0}
	check(entities.entity_at(ahead, project) == {"kind": "pedestrian", "id": 7}, "eye camera: clicking the person ahead selects them")
	check(entities.entity_at(ahead + Vector2(-300.0, 0.0), project).is_empty(), "eye camera: clicking elsewhere selects nobody")
	check(entities.entity_at(Vector2(640.0, 360.0), project).get("id") != 9, "eye camera: the person behind the camera cannot be picked")
	entities.free()
	# Labels: decluttered through the same projection; a label behind the camera is dropped.
	var font := ThemeDB.fallback_font
	var shown := Labels.declutter([[0.0, -12.0, "Ahead Street", 4], [0.0, 12.0, "Behind Street", 4]], project, Vector2(root.get_visible_rect().size), font, 2)
	check(shown.map(func(l): return l[1]) == ["Ahead Street"], "eye camera: labels ahead show, labels behind do not")
	# Door marks use the projection too.
	var marks := Doors.new()
	marks.show_doors({"available": true, "doors": [[0.0, 12.0, 0.0, true]]}, Vector2.ZERO, project)
	check(marks.visible and marks.project.call(marks.doors[0][0], 1.0) != Vector2.INF, "eye camera: a door ahead has a screen position")
	marks.free()
	# Top-down: the same calls equal the map affine.
	layer.windshield_on = false
	B3.view_centre = Vector2.ZERO
	B3.view_height = B3.camera_height(80.0)
	layer._camera.position = B3.top_camera_position(Vector2.ZERO, B3.view_height, 0.0)
	layer._camera.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
	var affine: Transform2D = layer.screen_transform()
	check((project.call(Vector2(10.0, -5.0)) as Vector2).distance_to(affine * Vector2(10.0, -5.0)) < 0.1, "top-down camera: markers sit where the map affine puts them")


func test_elevated_picking(layer) -> void:
	layer.windshield_on = true
	layer.windshield_elevation = 0.0
	layer._camera.position = Vector3(0, 1.4, 0)
	layer._camera.rotation_degrees = Vector3.ZERO
	var entities := Entities.new()
	entities.deck_height = func(_at: Vector2, level: int, _road := true) -> float: return 5.0 if level == 2 else 0.0
	entities.rail_height = func(_at: Vector2, _ferry := false) -> float: return 5.0
	var state := {"pedestrians": [{"id": 71, "x": 0.0, "y": 20.0, "heading": 0.0, "layer": 2}],
		"npcs": [{"id": 81, "x": 6.0, "y": 20.0, "heading": 0.0, "length_m": 4.5, "layer": 2}],
		"trains": [{"id": "bridge-train", "cars": [[-8.0, 30.0, 0.0, 5.0, "standard"]]}]}
	entities._frame = {"a": state, "b": state, "t": 0.0}
	var project := Callable(layer, "project_marker")
	check(entities.entity_at(layer.world_to_screen(Vector2(0, -20), 5.9), project) == {"kind": "pedestrian", "id": 71}, "picking follows a pedestrian's bridge deck height")
	check(entities.entity_at(layer.world_to_screen(Vector2(6, -20), 5.8), project) == {"kind": "npc", "id": 81}, "picking follows a vehicle's bridge deck height")
	check(entities.entity_at(layer.world_to_screen(Vector2(-8, -30), 6.5), project) == {"kind": "train", "id": "bridge-train"}, "picking follows a train's rail deck height")
	entities.free()


func test_label_occlusion() -> void:
	var tall := PackedVector2Array([Vector2(-5, -20), Vector2(5, -20), Vector2(5, -10), Vector2(-5, -10)])
	var rect := Rect2(Vector2(-5, -20), Vector2(10, 10))
	var wall: Array = [[tall, rect, 12.0]]
	var low: Array = [[tall, rect, 0.2]]
	var eye := Vector2.ZERO
	check(Labels.building_hides(eye, 1.4, Vector2(0, -30), wall), "a tall building between the eye camera and a label hides it")
	check(not Labels.building_hides(eye, 1.4, Vector2(0, -30), low), "a kerb-high wall does not")
	check(not Labels.building_hides(eye, 1.4, Vector2(0, -15), wall), "the building holding the label does not hide it")
	check(not Labels.building_hides(eye, 1.4, Vector2(30, -30), wall), "a label beside the building shows")
	check(not Labels.building_hides(eye, 100.0, Vector2(0, -30), wall), "seen from high above, nothing stands in the way")


func test_tracks(layer) -> void:
	var owner := Node2D.new()
	root.add_child(owner)
	layer.track(owner, PackedVector2Array([Vector2(0, 0), Vector2(5, 0)]), PackedColorArray([Color.WHITE]), 0.3)
	var node: MeshInstance3D = layer._tracks[owner.get_instance_id()]
	check(node.mesh != null and node.get_parent() == layer._world and node.mesh.get_aabb().size.x > 4.9, "a tyre track is a strip in the shared world")
	owner.free()
	check(node.is_queued_for_deletion() or not is_instance_valid(node), "its strip goes with its trail (no leak)")
