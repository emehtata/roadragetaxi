## Run: godot --headless --path godot --script res://tests/world_render_lifecycle.gd
## docs/specs/remove-legacy-world-renderers.md phase 4 (criteria 9 and 10): repeated camera
## switches, effect redraws and a reload of the 3D layer neither grow the world's batches and
## nodes nor leave a duplicate world or camera behind.
extends SceneTree

const B3 := preload("res://buildings_3d.gd")
const Holidays := preload("res://holiday_layer.gd")
const Entities := preload("res://entity_layer.gd")
const Chunk := preload("res://map_chunk.gd")

var failed := false


func check(ok: bool, what: String) -> void:
	if not ok:
		failed = true
		printerr("FAIL: ", what)


func _initialize() -> void:
	root.size = Vector2i(1280, 720)
	await test_stream_reload_and_state_parity()
	await test_chunk_refresh_and_markings()
	print("world_render_lifecycle: ", "FAIL" if failed else "ok")
	quit(1 if failed else 0)


func world_count() -> int:
	return root.find_children("World3D", "Node3D", true, false).size()


func test_chunk_refresh_and_markings() -> void:
	Chunk.build_async = false
	var map := preload("res://map_layer.gd").new()
	root.add_child(map)
	map._layer_3d()
	var fixture := {"chunk_id": "refresh", "bounds": [0, 0, 100, 100],
		"buildings": [[[10, 10], [30, 10], [30, 30], [10, 30]]],
		"roads": [{"points": [[0, 50], [100, 50]], "half_width_m": 4.0, "drivable": true}],
		"bollards": [[20, 50]], "traffic_lights": [{"id": 1, "x": 25, "y": 50, "angle": 0.0}],
		"soccer_pitches": [[50, 50, 0.0, 50.0, 30.0]]}
	map.add_chunk(fixture.duplicate(true))
	var chunk: Node = map._chunks["refresh"]
	check(chunk.get("_initial_dynamic_updates") is Dictionary, "initial geometry readiness is tracked independently of recurring state refreshes")
	check(chunk.get_children().all(func(node): return not node is Node2D), "supported chunks allocate no world canvas layers")
	check(chunk._marking_view != null and chunk._marking_view.size.x <= 2048 and chunk._marking_view.size.y <= 2048,
		"sports lines retain their bounded texture viewport")
	for i in 12:
		Chunk.drain_ready_meshes(4000)
		await process_frame
	check(chunk._dynamic_3d.has("trees") and chunk._dynamic_3d.has("signals"), "explicit queued refresh builds 3D bollards and signals")
	check(chunk._initial_dynamic_updates.is_empty(), "initial geometry gate closes after its bounded refresh work completes")
	map.set_traffic_lights({"1": "red"})
	check(chunk._dynamic_updates.has("signals") and chunk._initial_dynamic_updates.is_empty(),
		"recurring authoritative signal updates stay queued without reopening initial geometry readiness")
	for i in 12:
		Chunk.drain_ready_meshes(4000)
		await process_frame
	check(chunk._phases.get("1") == "red", "signal refresh preserves the server's phase")
	Chunk.build_async = true
	var copy: Dictionary = fixture.duplicate(true)
	copy["chunk_id"] = "async"
	map.add_chunk(copy)
	var asynchronous: Node = map._chunks["async"]
	check(asynchronous._building_task >= 0, "3D chunk geometry starts on a worker")
	var deadline := Time.get_ticks_msec() + 10000
	while asynchronous._building_task >= 0 and Time.get_ticks_msec() < deadline:
		Chunk.drain_ready_meshes(4000)
		await process_frame
	check(asynchronous._building_task < 0 and not asynchronous.meshes_3d.is_empty(), "the worker publishes through the bounded mesh queue")
	check(asynchronous._volumes.get("stats") == chunk._volumes.get("stats"), "worker and synchronous 3D geometry agree")
	Chunk.build_async = false
	map.free()
	await process_frame
	Chunk.drain_ready_meshes(4000)
	check(world_count() == 0, "chunk refresh teardown leaves no world")


func test_stream_reload_and_state_parity() -> void:
	var layer = B3.new()
	root.add_child(layer)
	await process_frame
	B3.view_height = 60.0
	var map := Node2D.new()
	root.add_child(map)
	var holidays := Holidays.new()
	root.add_child(holidays)
	holidays.setup(map)
	holidays.poles = PackedVector2Array([Vector2(5, 5)])
	holidays._flags = "full"
	holidays.bonfires = PackedVector2Array([Vector2(-20, 3)])
	holidays.sites = PackedVector2Array([Vector2(30, 30)])
	holidays.yards = PackedVector2Array([Vector2(8, -8)])
	var entities := Entities.new()  # outside the tree: only its marks and texts are exercised
	holidays._draw_flags()
	holidays._draw_bonfires()
	holidays._draw_decorations()
	var baseline: int = layer._world.get_child_count()
	var batches: int = layer._fx.size()
	# Repeated camera switches (chase, eye, top-down) and effect redraws: nothing accumulates.
	for round in 30:
		layer.windshield_on = round % 3 != 0
		layer.chase_on = round % 3 == 1
		layer.begin_eye_transition()
		await process_frame
		holidays.clock += 0.1
		holidays._draw_flags()
		holidays._draw_bonfires()
		holidays._draw_decorations()
		entities._marks = layer.fx("entity_marks")
		entities._marks.clear()
		entities._world_text("banner_1", "ILOKAPINA", Vector3.ZERO, 0.0, 0.01, Color.BLACK)
		entities._marks.commit()
		entities._drop_unseen_texts()
	check(layer._fx.size() == batches + 1, "the same effect batches are reused each redraw (%d -> %d)" % [batches, layer._fx.size()])
	check(layer._world.get_child_count() == baseline + 2, "the world gains only the entity batch and its one banner text (%d -> %d)" % [baseline, layer._world.get_child_count()])
	entities._drop_unseen_texts()
	entities._drop_unseen_texts()
	await process_frame
	check(entities._texts.is_empty(), "a text no longer asked for is removed")
	check(world_count() == 1 and root.find_children("*", "Camera3D", true, false).size() == 1, "one world and one camera after the switches")
	# State parity: a scene that ends leaves nothing standing; one that starts again comes back.
	holidays._fx_off("bonfires")
	check(not layer.fx("bonfires").visible, "an ended scene is gone from the world")
	holidays._draw_bonfires()
	check(layer.fx("bonfires").visible, "the same scene returns in the same batch")
	# Reload: a freed layer takes its world, batches and camera with it; the new one is the only one.
	holidays.free()
	entities.free()
	map.free()
	layer.free()
	await process_frame
	check(world_count() == 0 and root.find_children("*", "Camera3D", true, false).is_empty(), "a freed layer leaves no world or camera behind")
	var again = B3.new()
	root.add_child(again)
	await process_frame
	check(world_count() == 1 and again._fx.is_empty() and B3.current == again, "the reloaded layer is the one world, with no stale batches")
	again.free()
