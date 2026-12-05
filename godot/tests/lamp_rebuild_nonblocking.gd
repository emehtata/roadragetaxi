## Run: godot --headless --path godot --script res://tests/lamp_rebuild_nonblocking.gd
## A second lamp build never waits for the first worker; only the newest build is applied.
extends SceneTree
const B3 := preload("res://buildings_3d.gd")
const MapChunk := preload("res://map_chunk.gd")

class Layer:
	var added := []
	func add(nodes: Array) -> void: added.append_array(nodes)

var failures := 0
func _initialize() -> void: call_deferred("run")
func check(ok: bool, message: String) -> void:
	if not ok: failures += 1; printerr("FAIL: ", message)

func test_chunk_build_skips_lamp_posts() -> void:
	var chunk := MapChunk.new()
	chunk.street_lights = PackedVector2Array([Vector2(1, 1)])
	chunk._data = {"street_lights": [[1.0, 1.0, 0.0]]}
	check(chunk.set_obstacles({"k": [1.0, -1.0, 0.0, "street_lamp"]}), "knocked lamp reported changed")
	check(chunk._dynamic_3d.get("lamps") == null and chunk._lamp_task == -1, "no lamp node or task")
	chunk.free()

func run() -> void:
	test_chunk_build_skips_lamp_posts()
	var layer := Layer.new()
	B3.current = layer
	var chunk := MapChunk.new()
	chunk.street_lights = PackedVector2Array([Vector2(1, 1)])
	chunk._data = {"street_lights": [[1.0, 1.0, 0.0]]}
	var calls := [0]
	chunk.lamp_arrays_hook = func(_rows, _ground):
		calls[0] += 1
		OS.delay_msec(400 if calls[0] == 1 else 0)
		return {"transforms": [Transform3D.IDENTITY] if calls[0] == 1 else [Transform3D.IDENTITY, Transform3D.IDENTITY]}
	chunk._lamps_3d()
	OS.delay_msec(50)  # the first worker is running
	var started := Time.get_ticks_usec()
	chunk._lamps_3d()
	check(Time.get_ticks_usec() - started < 2000, "second lamps build returns at once")
	for i in 80: await process_frame
	check(chunk._lamp_tasks.is_empty(), "every finished task id reaped")
	check(layer.added.size() == 1, "only the newest build applied")
	if layer.added.size() == 1: check(layer.added[0].get_child(0).multimesh.instance_count == 2, "the second build's result")
	chunk._lamps_3d()  # freed while running: no error
	OS.delay_msec(20)
	chunk.free()
	# a second forest rebuild never waits for the first worker
	chunk = MapChunk.new()
	chunk._forest_rows = [[Vector2.ZERO, "pine", 0.5]]
	var forest_calls := [0]
	chunk.forest_node_hook = func():
		forest_calls[0] += 1
		OS.delay_msec(400 if forest_calls[0] == 1 else 0)
		return Node3D.new()
	root.add_child(chunk)
	chunk._request_forest()
	OS.delay_msec(50)
	chunk._forest_look = []
	started = Time.get_ticks_usec()
	chunk._request_forest()
	check(Time.get_ticks_usec() - started < 2000, "second forest rebuild returns at once")
	started = Time.get_ticks_usec()
	chunk.free()  # freed while workers run: no wait
	check(Time.get_ticks_usec() - started < 2000, "freeing a chunk with running forest tasks returns at once")
	OS.delay_msec(500)
	MapChunk._reap_lamps(MapChunk._lamp_orphans)
	check(MapChunk._lamp_orphans.is_empty(), "orphans reaped once completed")
	B3.current = null
	quit(1 if failures else 0)
