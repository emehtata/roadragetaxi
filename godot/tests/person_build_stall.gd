## A new person look must not build its mesh on the main thread while driving.
## godot --headless --path godot --script res://tests/person_build_stall.gd
extends SceneTree

const B3 := preload("res://buildings_3d.gd")
const Entities := preload("res://entity_layer.gd")
var failed := false


func check(ok: bool, message: String) -> void:
	if not ok:
		failed = true
		printerr("FAIL: ", message)


func run() -> void:
	var renderer := B3.new()
	root.add_child(renderer)
	await process_frame
	B3.defer_builds = true
	B3.sync_person_builds = 0
	for i in 12:  # twelve unseen clothing colours at once, as a crowd crossing a tile edge
		renderer.begin_cars()
		for k in 12:
			renderer.person(Vector2(k, 0), 0.0, Color8(10 + i * 9, 40 + k * 15, 90), "walk_1", 1.0, "", 0.0, k % 8)
		renderer.end_cars()
		await process_frame
	check(B3.sync_person_builds == 0, "%d unseen people built on the main thread" % B3.sync_person_builds)
	var shown := 0
	for tries in 600:  # the workers finish: every look ends up drawn
		renderer.begin_cars()
		for k in 12:
			renderer.person(Vector2(k, 0), 0.0, Color8(10 + 11 * 9, 40 + k * 15, 90), "walk_1", 1.0, "", 0.0, k % 8)
		shown = renderer._cars_used
		renderer.end_cars()
		if shown == 12:
			break
		await create_timer(0.01).timeout
	check(shown == 12, "after the workers finish %d of 12 people are drawn" % shown)
	await player_gait_geometry_advances(renderer)
	await advancing_gait_visibility(renderer)
	await test_person_job_not_starved_by_chunk_tasks(renderer)
	await cold_cache_and_restart(renderer)
	B3.defer_builds = false
	await renderer.stop_workers()  # no worker left running on the freed renderer
	renderer.free()
	print("Person build stall: ", "FAIL" if failed else "ok")
	quit(1 if failed else 0)


func player_gait_geometry_advances(renderer: Node) -> void:
	# Exercise the player's production submission, not only person_pose or mesh IDs.
	var entities := Entities.new()
	entities.process_mode = Node.PROCESS_MODE_DISABLED
	root.add_child(entities)
	entities.view_rect = Rect2(-100, -100, 200, 200)
	var taxi := {"x": 80.0, "y": 80.0, "heading": 0.0, "speed": 0.0}
	var player := {"x": 0.0, "y": 0.0, "heading": 0.0, "speed": 1.4, "facing": 0.0}
	var state := {"player": taxi, "player_pedestrian": player, "on_foot": true, "calendar": {"season": [1.0, 0.0, 0.0, 0.0]}}
	var shapes := [{}, {}, {}]
	for frame in 360:
		var direction: int = frame / 120
		player.x = frame * 0.02 if direction == 0 else (240 - frame) * 0.02 if direction == 1 else 0.0
		player.y = (frame - 240) * 0.02 if direction == 2 else 0.0
		player.facing = PI if direction == 1 else PI / 2.0 if direction == 2 else 0.0
		player.speed = 3.0 if direction == 2 else 1.4
		entities._clock = frame / 60.0
		entities._frame = {"a": state, "b": state, "t": 0.0}
		entities._refresh_entities()
		for row in renderer._car_nodes.slice(0, renderer._cars_used):
			var node: MeshInstance3D = row[0]
			if node.material_override != B3._shared["organic"]: continue
			check(Vector2(node.position.x, node.position.z).distance_to(Vector2(player.x, -player.y)) < 0.001, "player's actual body follows forward/backward/sideways displacement")
			var arrays := node.mesh.surface_get_arrays(0)
			var feet := PackedVector3Array()
			for i in arrays[Mesh.ARRAY_VERTEX].size():
				if int(arrays[Mesh.ARRAY_TEX_UV2][i].x) == 4: feet.append(arrays[Mesh.ARRAY_VERTEX][i])
			shapes[direction][hash(feet)] = true
		await create_timer(0.005).timeout
	for direction in 3:
		check(shapes[direction].size() >= 6, "player feet change through six actual shapes in direction %d (%d seen)" % [direction, shapes[direction].size()])
	entities.first_person = true
	entities._refresh_entities()
	check(renderer._car_nodes.slice(0, renderer._cars_used).all(func(row): return row[0].material_override != B3._shared["organic"]), "player figure stays hidden in first person")
	entities.free()


func advancing_gait_visibility(renderer: Node) -> void:
	# Give each cold look one completed body, then advance to unseen walk/run phases.
	var looks := [Color.YELLOW, Color.BLUE, Color.GREEN]
	for frame in 400:
		renderer.begin_cars()
		for k in looks.size():
			renderer.person(Vector2(k, 0), 0.0, looks[k], "walk_0", 1.0, "", 0.0, k)
		var shown: int = renderer._cars_used
		renderer.end_cars()
		if shown == looks.size(): break
		await create_timer(0.005).timeout
	var meshes := [{}, {}]
	var missing := 0
	B3.sync_person_builds = 0
	for frame in 180:
		renderer.begin_cars()
		for k in looks.size():  # ambient walker, on-foot NPC driver and player
			var ped := Entities.player_walker({"speed": 1.4 if frame < 90 else 3.0})
			var pose := Entities.person_pose(ped, frame / 60.0)
			renderer.person(Vector2(k + frame * 0.02, 0), 0.0, looks[k], pose, 1.0, "", 0.0, k)
		if renderer._cars_used != looks.size(): missing += 1
		for k in renderer._cars_used:
			var row: Array = renderer._car_nodes[k]
			check(Vector2(row[0].position.x, row[0].position.z).distance_to(Vector2(k + frame * 0.02, 0)) < 0.001, "walking body follows its current position")
			check(row[0].visible and row[0].mesh.get_surface_count() > 0, "drawn walking body has a visible nonempty mesh")
			meshes[0 if frame < 90 else 1][row[0].mesh.get_instance_id()] = true
		renderer.end_cars()
		await create_timer(0.005).timeout
	check(missing == 0, "advancing walking/running gait lost bodies on %d frames" % missing)
	for gait in 2:
		check(meshes[gait].size() >= 18, "all six %s phases publish for each look (%d seen)" % ["walk" if gait == 0 else "run", meshes[gait].size()])
	check(B3.sync_person_builds == 0, "advancing gait built %d bodies synchronously" % B3.sync_person_builds)
	for frame in 100:  # no look is requested again: obsolete gait work still retires fairly
		renderer.begin_cars()
		renderer.end_cars()
		if renderer._person_jobs.is_empty(): break
		await create_timer(0.005).timeout
	check(renderer._person_jobs.is_empty(), "completed work publishes even after its exact gait stops being requested")


func test_person_job_not_starved_by_chunk_tasks(renderer: Node) -> void:
	# Chunk builds run 5-20 s each on the shared pool: every pool thread busy must not delay a new person.
	var release := Semaphore.new()
	var tasks := []
	var count := OS.get_processor_count() * 4
	for i in count:
		tasks.append(WorkerThreadPool.add_task(func(): release.wait()))
	await create_timer(0.1).timeout  # the pool threads are all inside the dummy tasks
	var drawn := -1
	B3.sync_person_builds = 0
	for frame in 600:  # frame count is load-dependent: bound the work done on the main thread instead
		renderer.begin_cars()
		renderer.person(Vector2.ZERO, 0.0, Color8(201, 7, 133), "walk_2", 1.0, "", 0.0, 3)
		var used: int = renderer._cars_used
		renderer.end_cars()
		if used == 1 and drawn < 0: drawn = frame
		if drawn >= 0: break
		await create_timer(0.016).timeout
	check(drawn >= 0, "a new person pose is published from the worker queue while every pool thread runs a long task")
	check(B3.sync_person_builds == 0, "pool-starved person built %d bodies on the main thread" % B3.sync_person_builds)
	for i in count:
		release.post()
	for task in tasks:
		WorkerThreadPool.wait_for_task_completion(task)


func cold_cache_and_restart(renderer: Node) -> void:
	var retained := B3._car_meshes.duplicate()
	# A full shared cache must not erase every other person's completed pose.
	var sample: Array = B3._car_meshes.values()[0]
	for i in 1025: B3._car_meshes["old-look-%d" % i] = sample
	renderer.begin_cars()
	renderer.person(Vector2.ZERO, 0.0, Color.PURPLE, "run_5")
	renderer.end_cars()
	check(B3._car_meshes.size() >= 1024, "cache turnover preserves completed bodies instead of clearing all %d looks" % retained.size())
	await renderer.stop_workers()
	var next := B3.new()
	root.add_child(next)
	B3._car_meshes.clear()
	var shown := 0
	for frame in 400:
		next.begin_cars()
		next.person(Vector2.ZERO, 0.0, Color.YELLOW, Entities.person_pose({"speed": 3.0}, frame / 60.0))
		shown += next._cars_used
		next.end_cars()
		await create_timer(0.005).timeout
		if shown > 60: break
	check(shown > 60, "cold second renderer publishes advancing gait")
	await next.stop_workers()
	next.free()


func _initialize() -> void:
	run.call_deferred()
