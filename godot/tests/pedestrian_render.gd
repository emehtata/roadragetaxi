## Shared-world Santa figures and golf interpolation stay valid far from the origin.
## godot --headless --path godot --script res://tests/pedestrian_render.gd
extends SceneTree

const Entities := preload("res://entity_layer.gd")
const B3 := preload("res://buildings_3d.gd")
var entities: Node2D
var failed := false


func check(ok: bool, message: String) -> void:
	if not ok:
		failed = true
		printerr("FAIL: ", message)


func run() -> void:
	var renderer := B3.new()
	root.add_child(renderer)
	await process_frame
	entities = Entities.new()
	entities._frame = {"a": {}}
	var bare: Dictionary = B3.person_arrays(Color.RED, "standing", 1.0, "", 0)
	var bare_top: float = Array(bare.verts).reduce(func(height, vertex): return maxf(height, vertex.y), 0.0)
	for distance in [0.0, 5000.0, 100000.0]:
		renderer.begin_cars()
		for i in 36:
			entities._pedestrian(Vector2(distance, distance), i * TAU / 36, {"costume": "santa"}, 0.0)
		entities._people_3d()
		check(renderer._cars_used == 36, "all Santa headings retain their 3D bodies at %s metres" % distance)
		for row in renderer._car_nodes:
			var body: MeshInstance3D = row[0]
			check(body.position.is_equal_approx(B3.to_3d(Vector2(distance, distance), B3.ROAD_M + 0.016))
				and body.mesh.get_aabb().end.y > bare_top + 0.1, "distant Santa retains its raised hat at its authoritative position")
		renderer.end_cars()
	entities.free()
	# Golf balls follow owner ids, even when their owner is outside the visible area.
	var golf := Entities.new()
	root.add_child(golf)
	golf.set_process(false)
	golf.origin = Vector2(60000, 60000)
	golf.view_rect = Rect2(-20, -20, 40, 40)
	var visible := {"id": 1, "x": 60000.0, "y": 60000.0, "heading": 0.0, "activity": "golf",
		"golf": {"ball": [60004.0, 60001.0, 2.0], "pin": [60006.0, 60004.0], "club": "driver", "phase": "flight"}}
	var offscreen := {"id": 2, "x": 61000.0, "y": 61000.0, "heading": 0.0,
		"golf": {"ball": [60012.0, 60000.0, 0.0], "pin": [60015.0, 60000.0], "club": "putter", "phase": "roll"}}
	var later := visible.duplicate(true)
	later.golf.ball = [60006.0, 60003.0, 6.0]
	var player := {"x": 59000.0, "y": 59000.0, "heading": 0.0}
	golf._frame = {"a": {"pedestrians": [visible, offscreen], "player": player},
		"b": {"pedestrians": [offscreen, later], "player": player}, "t": 0.5}
	golf._refresh_entities()
	check(golf.drawn_entities == 2, "the taxi and one visible golfer are dispatched; the offscreen owner stays culled")
	var vertices: PackedVector3Array = golf._marks.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	check(Array(vertices).any(func(vertex): return vertex.distance_to(Vector3(5, 4.05, -2)) < 0.1),
		"the airborne ball blends position and height by owner id")
	check(Array(vertices).any(func(vertex): return vertex.distance_to(Vector3(12, 0.05, 0)) < 0.1),
		"a visible ball remains rendered when its owner is offscreen")
	golf.free()
	renderer.free()
	print("Pedestrian render: ", "FAIL" if failed else "ok")
	quit(1 if failed else 0)


func _initialize() -> void:
	run.call_deferred()
