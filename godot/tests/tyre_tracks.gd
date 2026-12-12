## Run: godot --headless --path godot --script res://tests/tyre_tracks.gd
## docs/specs/driving-performance-stalls.md A3: a new tyre-mark point costs bounded work.
extends SceneTree

const B3 := preload("res://buildings_3d.gd")
const Entities := preload("res://entity_layer.gd")

var failed := false
var height_calls := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		failed = true
		printerr("FAIL: ", what)


func _initialize() -> void:
	await process_frame
	test_new_point_cost_bounded()
	test_marks_follow_deck_height()
	quit(1 if failed else 0)


func test_new_point_cost_bounded() -> void:
	var layer := B3.new()
	root.add_child(layer)
	var entities := Entities.new()
	root.add_child(entities)
	entities.set_process(false)
	entities.px_per_m = 0.01
	entities.deck_height = func(_at: Vector2, _layer: int, _road := true) -> float:
		height_calls += 1
		return 0.0
	var worst := 0
	var slowest := 0
	for i in 200:
		var state := {"player": {"x": i * 0.6, "y": 0.0, "heading": 0.0}, "on_foot": false, "tire_mark": {"kind": "rubber", "intensity": 1.0}}
		entities._frame = {"a": state, "b": state, "t": 0.0}
		height_calls = 0
		var t0 := Time.get_ticks_usec()
		entities._lay_track()
		slowest = maxi(slowest, Time.get_ticks_usec() - t0)
		worst = maxi(worst, height_calls)
	check(entities._track_points >= 200 and worst <= 100, "a new point costs bounded height calls, worst %d" % worst)
	print("SLOWEST_POINT_USEC=", slowest)
	print("WORST_HEIGHT_CALLS_PER_POINT=", worst)
	entities.free()
	layer.free()


## The mesh sits on whatever height the callback gives (a bridge deck), unchanged by the segment size.
func test_marks_follow_deck_height() -> void:
	var layer := B3.new()
	root.add_child(layer)
	var entities := Entities.new()
	root.add_child(entities)
	entities.set_process(false)
	entities.px_per_m = 0.01
	entities.deck_height = func(_at: Vector2, _layer: int, _road := true) -> float: return 5.0
	for i in 40:
		var state := {"player": {"x": i * 0.6, "y": 0.0, "heading": 0.0}, "on_foot": false, "tire_mark": {"kind": "rubber", "intensity": 1.0}}
		entities._frame = {"a": state, "b": state, "t": 0.0}
		entities._lay_track()
	var low := INF
	for trail in entities._trails:
		var mesh: ArrayMesh = layer._tracks[trail[2].get_instance_id()].mesh
		if mesh != null:
			for v: Vector3 in mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]:
				low = minf(low, v.y)
	check(low >= 5.0, "tyre marks lie on the deck height 5.0, lowest vertex %.2f" % low)
	entities.free()
	layer.free()
