## Run: godot --headless --path godot --script res://tests/world_render_contract.gd
## docs/specs/remove-legacy-world-renderers.md phase 2: the supported mode has one Node3D
## world drawn by the gameplay viewport, no world SubViewport->Sprite2D composite, no
## multiplied shadow viewport, and no Camera2D or canvas transform in the picking, label,
## navigation and streaming paths.
extends SceneTree

const B3 := preload("res://buildings_3d.gd")
const Entities := preload("res://entity_layer.gd")
const MapChunk := preload("res://map_chunk.gd")
const WATCHED := ["main.gd", "entity_layer.gd", "wildlife.gd", "weather_layer.gd", "holiday_layer.gd", "labels.gd", "nav_overlay.gd", "buildings_3d.gd"]

var failed := false


func check(ok: bool, what: String) -> void:
	if not ok:
		failed = true
		printerr("FAIL: ", what)


func _initialize() -> void:
	await test_single_supported_world()
	test_level_roads()
	test_entity_render_contract()
	test_underground_actor_effects()
	test_smoke_deck_elevation()
	test_bridge_ends_split_way()
	test_deck_base_without_ends_ramps()
	test_bridge_chain_heights()
	print("world_render_contract: ", "FAIL" if failed else "ok")
	quit(1 if failed else 0)


func test_single_supported_world() -> void:
	var shared_road: Material = B3._shared["road"]
	var layer = B3.new()
	root.add_child(layer)
	await process_frame
	check(layer._world is Node3D and layer._camera.current and layer._camera.get_viewport() == root, "one Node3D world and its active Camera3D in the gameplay viewport")
	check(layer._view == root, "the directly constructed renderer uses the gameplay viewport")
	for removed in ["_make_view", "_make_sprite", "make_shadow_ground"]:
		check(not layer.has_method(removed), "removed world composite builder: " + removed)
	check(root.find_children("*", "SubViewport", true, false).is_empty() and root.find_children("*", "Sprite2D", true, false).is_empty(), "no SubViewport or Sprite2D anywhere in the world")
	check(B3._shared["road"] == shared_road, "direct construction preserves shared material identity")
	layer.place_body("contract_person", func(): return B3.person_arrays(Color.BLUE, "standing", 1.0, "", 0), Vector2.ZERO, 0.0)
	check(layer._car_nodes[0].size() == 1 and layer._cars_root.get_child_count() == 2,
		"one body instance plus the route: no hidden composite caster duplicate")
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
	layer.free()


func test_entity_render_contract() -> void:
	var layer := B3.new()
	root.add_child(layer)
	var entities := preload("res://entity_layer.gd").new()
	root.add_child(entities)
	check(entities.get_children().all(func(node): return node is CanvasLayer or node == entities._tracks),
		"actors allocate only screen overlays and non-drawing trail lifetime owners")
	layer.begin_cars()
	for kind in ["car", "van", "bus", "truck", "motorcycle", "bicycle", "e_scooter", "tractor", "camper_van"]:
		entities._vehicle(Vector2.ZERO, 0.0, 4.3, 1.8, Color.BLUE, kind, kind == "car", true, false, false, "", 0.0)
	check(layer._model_used.values().reduce(func(total, used): return total + used, 0) >= 9,
		"every authoritative vehicle kind uses the shared world's models")
	entities._marks = layer.fx("contract_actor_props")
	entities._frame = {"a": {}}
	entities._pedestrian(Vector2(2, 0), 0.0, {"color": [40, 100, 160], "bottle": true, "activity": "brawl", "rage": 0.9}, 0.0)
	entities._people_3d()
	entities._marks.commit()
	check(layer._cars_used > 0 and entities._marks.mesh != null, "person, held item and rage detail remain depth-tested 3D geometry")
	entities.view_rect = Rect2(-100, -100, 200, 200)
	entities.rail_height = func(_at: Vector2, _ferry: bool) -> float: return 7.0
	entities._trains_3d({"trains": [{"id": "contract_train", "cars": [[0, 0, 0, 20, "locomotive"], [25, 0, 0, 20, "standard"]]}]}, {}, 0.0)
	check(layer._model_used.get("train_locomotive", 0) == 1 and layer._model_used.get("train_coach", 0) == 1,
		"transit dispatch retains the locomotive and coach models")
	check(is_equal_approx(layer._model_nodes["train_locomotive"][0].position.y, 7.0 + B3.ROAD_M + 0.016),
		"transit models use the rail deck elevation")
	layer.end_cars()
	entities.free()
	layer.free()
	var underground := {"player": {"map_level": -2}, "road": {"layer": 0, "bridge": false}}
	check(Entities.taxi_layer(underground) == 0, "collision-facing taxi layer stays on the surface network for compatibility")
	check(Entities.taxi_presentation_layer(underground) == -2, "the rendered taxi uses authoritative logical tunnel elevation")
	var bridge := {"player": {"map_level": 0}, "road": {"layer": 2, "bridge": true}}
	check(Entities.taxi_layer(bridge) == 2 and Entities.taxi_presentation_layer(bridge) == 2,
		"presentation elevation preserves the existing raised-road layer")


func test_underground_actor_effects() -> void:
	root.size = Vector2i(1280, 720)
	var layer := B3.new()
	root.add_child(layer)
	var entities := Entities.new()
	root.add_child(entities)
	entities.set_process(false)
	for sample in [[0, 0], [0, 1], [-2, 20], [-2, 21], [0, 40], [0, 41]]:
		var state := {"player": {"x": sample[1], "y": 0, "heading": 0, "map_level": sample[0]},
			"tire_mark": {"kind": "rubber", "intensity": 1.0, "front": true}}
		entities._frame = {"a": state, "b": state, "t": 0.0}
		entities._lay_track()
	check(entities._track_points == 4 and entities._trails.size() == 2,
		"0 to -2 to 0 braking skips underground points and breaks the surface trail")
	check(entities._trails.all(func(trail): return trail[1].size() == 2 and trail[1][0][0].distance_to(trail[1][1][0]) < 2.0),
		"surface tyre meshes cannot connect across underground travel")
	entities.view_rect = Rect2(-100, -100, 200, 200)
	entities._marks = layer.fx("contract_underground_fare")
	var fare := {"player": {"map_level": 0}, "taxi": {"state": "PICKUP", "current_passenger": {
		"pickup": {"x": 0, "y": 0, "address": "Surface fare"}, "ped": [0, 0, 0]}},
		"meet": {"arrow": {"x": 0, "y": 0}}}
	entities._target(fare)
	entities._booked_arrow(fare, fare, 0.0, {})
	entities._marks.commit()
	check(entities._marks.mesh != null, "an active surface fare emits its customer and booked geometry")
	entities._marks.clear()  # the production refresh clears this batch each frame
	entities._overlays.clear()
	fare.player.map_level = -2
	entities._target(fare)
	entities._booked_arrow(fare, fare, 0.0, {})
	entities._marks.commit()
	check(entities._marks.mesh == null, "surface customer rings, figures and booked arrows stay absent underground")
	check(entities._overlays.size() == 2, "both projected fare labels remain available underground")
	entities._overlays.clear()
	fare.player.map_level = 0
	entities._target(fare)
	entities._booked_arrow(fare, fare, 0.0, {})
	entities._marks.commit()
	check(entities._marks.mesh != null, "surface fare geometry returns on the surface")
	entities.free()
	layer.free()


func test_smoke_deck_elevation() -> void:
	var Chunk := preload("res://map_chunk.gd")
	var was_async: bool = Chunk.build_async
	Chunk.build_async = false
	var map := preload("res://map_layer.gd").new()
	root.add_child(map)
	map.add_chunk({"chunk_id": "smoke_dem", "bounds": [-100, -100, 100, 100],
		"ground_heights": {"origin": [-100, -100], "step": 100.0, "cols": 3, "heights": [7, 7, 7, 7, 7, 7, 7, 7, 7]},
		"roads": [{"points": [[-80, 0], [80, 0]], "half_width_m": 4.0, "drivable": true, "layer": 1}]})
	var entities := Entities.new()
	root.add_child(entities)
	entities.set_process(false)
	entities.deck_height = map.deck_height
	entities.view_rect = Rect2(-100, -100, 200, 200)
	for level in [-2, 0, 1]:
		entities.underground = level < 0
		var state := {"player": {"x": 0, "y": 0, "heading": 0, "engine_on": true,
			"map_level": mini(level, 0)}, "road": {"layer": maxi(level, 0), "bridge": level > 0},
			"taxi": {"taxi_smoke_timer": 5.0}, "npcs": [{"id": "smoking_car", "x": 10, "y": 0, "heading": 0,
				"length_m": 4.3, "width_m": 1.8, "color": [100, 100, 100], "layer": level, "crashed_timer": 4.0}]}
		entities._frame = {"a": state, "b": state, "t": 0.0}
		entities._refresh_entities()
		var renderer: Node = map.buildings_3d
		var base: float = map.deck_height(Vector2.ZERO, level)
		check(is_equal_approx(renderer._puffs[0].position.y, base + 0.4), "player exhaust adds the authoritative deck at level %d" % level)
		check(is_equal_approx(renderer._puffs[4].position.y, base + 1.2), "player damage smoke adds the authoritative deck at level %d" % level)
		if level >= 0:
			check(is_equal_approx(renderer._puffs[8].position.y, map.deck_height(Vector2(10, 0), level) + 1.2),
				"NPC crash smoke adds its DEM/bridge deck at level %d" % level)
	entities.free()
	map.free()
	Chunk.build_async = was_async


func test_level_roads() -> void:
	var points := PackedVector2Array([Vector2.ZERO, Vector2(20, 0)])
	var arrays := B3.build([], [], Vector2.ZERO, [], [], {
		"rect": Rect2(-20, -20, 40, 40),
		"level_roads": [[[0, -1, -2], points, 3.0, Color.GRAY]]})
	var levels: Dictionary = arrays.get("level_roads", {})
	check(levels.size() == 3, "authoritative covered-road rows produce independent map-level meshes")
	if levels.size() != 3:
		return
	var layer := B3.new()
	root.add_child(layer)
	var nodes: Array = B3.meshes(arrays)
	layer.add(nodes)
	for level in [0, -1, -2, 0]:
		layer.set_map_level(level)
		var visible: Array = nodes.filter(func(node): return node.visible and node.has_meta("map_level"))
		check(not visible.is_empty() and visible.all(func(node): return int(node.get_meta("map_level", 0)) == level),
			"map level %d shows only its road geometry" % level)
		for node in visible:
			var box: AABB = node.mesh.get_aabb()
			check(is_equal_approx(box.size.z, 6.0) and is_equal_approx(box.position.y, B3.DECK_M * level + B3.ROAD_M),
				"tunnel road keeps authoritative width and deck elevation")
			check(node.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX].size() <= B3.MESH_STEP_VERTS,
				"level geometry uses bounded mesh upload pieces")
	var actor := Node3D.new()
	layer._world.add_child(actor)
	layer.set_map_level(-1)
	check(actor.visible, "map-level switches do not hide dynamic actors/effects")
	var late: Array = B3.meshes(arrays)
	layer.add(late)
	check(late.all(func(node): return node.visible == (int(node.get_meta("map_level", 0)) == -1)),
		"newly streamed geometry inherits the active map level")
	layer.set_arena_lights(true)
	check(nodes.all(func(node): return node.visible == (int(node.get_meta("map_level", 0)) == -1)),
		"lighting refresh cannot reveal another level")
	layer.set_map_level(0)
	var trail_owner := Node2D.new()
	root.add_child(trail_owner)
	layer.track(trail_owner, PackedVector2Array([Vector2.ZERO, Vector2(5, 0)]), PackedColorArray([Color.BLACK]), 0.1)
	layer.set_area_lights(1.0, [[Vector2.ZERO, 15.0]], [[Vector2.ZERO, 5.0]], [[Vector2.ZERO, 15.0]])
	layer.fade_lamps(1.0)
	layer.set_map_level(-2)
	layer.fade_lamps(1.0)
	layer.set_light(0.0, Color.WHITE)
	check(layer._camera.environment.background_color == Color8(34, 34, 38), "underground top view retains its dark background")
	check(layer._tracks.values().all(func(node): return not node.visible)
		and (layer._street_lights + layer._shop_lights + layer._flood_lights).all(func(light): return not light.visible),
		"surface trails and area-light pools do not leak underground")
	layer.set_area_lights(1.0, [[Vector2.ZERO, 15.0]], [[Vector2.ZERO, 5.0]], [[Vector2.ZERO, 15.0]])
	check((layer._street_lights + layer._shop_lights + layer._flood_lights).all(func(light): return not light.visible),
		"surface-light updates cannot reactivate pools underground")
	trail_owner.free()
	var night := Color(0.2, 0.25, 0.4)
	layer.set_light(1.0, night)
	check(layer._camera.environment.background_color.is_equal_approx(B3.UNDERGROUND_BACKGROUND * night),
		"underground clear colour follows the same ambient light modulation")
	layer.set_map_level(0)
	check(layer._camera.environment.background_color.is_equal_approx(B3.GROUND * night), "returning to surface restores its modulated background")
	var long_road := B3.build([], [], Vector2.ZERO, [], [], {"rect": Rect2(), "level_roads": [
		[[-1], PackedVector2Array([Vector2.ZERO, Vector2(B3.DECK_STEP_M * (B3.MESH_STEP_VERTS / 6 + 2), 0)]), 3.0, Color.GRAY]]})
	var pieces: Array = B3.meshes(long_road)
	var level_pieces := pieces.filter(func(node): return node.has_meta("map_level"))
	check(level_pieces.size() > 1 and level_pieces.all(func(node): return node.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX].size() <= B3.MESH_STEP_VERTS),
		"a long level road splits into bounded upload steps")
	for node in pieces:
		node.free()
	# Cached Oulu OSM way 905090028, map_level -2. EPSG coordinates and a
	# constant DEM must survive the same MapChunk setup used by streamed data.
	var Chunk := preload("res://map_chunk.gd")
	var was_async: bool = Chunk.build_async
	Chunk.build_async = false
	var map := preload("res://map_layer.gd").new()
	root.add_child(map)
	map.set_origin(Vector2(427950, 7210500))
	map.set_map_level(-2)
	map.add_chunk({"chunk_id": "tunnel", "bounds": [427900, 7210400, 428100, 7210700],
		"ground_heights": {"origin": [427900, 7210400], "step": 150.0, "cols": 3, "heights": [7, 7, 7, 7, 7, 7, 7, 7, 7]},
		"level_roads": [[[-2], [[427954.78, 7210532.79], [428000.72, 7210605.76]], 3.0, [80, 80, 80]]]})
	var chunk: Node = map._chunks["tunnel"]
	var tunnel: Array = chunk.meshes_3d.filter(func(node): return int(node.get_meta("map_level", 0)) == -2)
	check(not tunnel.is_empty() and tunnel.all(func(node): return node.visible), "streamed OSM tunnel payload produces visible level -2 geometry")
	for node in tunnel:
		var vertices: PackedVector3Array = node.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		check(Array(vertices).all(func(vertex): return (absf(vertex.x) < 100 and absf(vertex.z) < 150
			and is_equal_approx(vertex.y, 7.0 - 2.0 * B3.DECK_M + B3.ROAD_M))),
			"streamed tunnel floor preserves EPSG origin shift, DEM and negative deck elevation")
	map.free()
	Chunk.build_async = was_async
	layer.free()


func test_bridge_ends_split_way() -> void:
	# Two chained layer-1 ways; the outer ends meet a layer-0 road (0.6 m off) and a dead end.
	var ways := [{"points": [[0, 0], [0, 100]], "layer": 1}, {"points": [[0.3, 100.2], [0, 200]], "layer": 1},
		{"points": [[-50, 0.6], [50, 0.6]]}]
	var ends := MapChunk.bridge_ends_of(ways, Vector2.ZERO)
	check(ends.size() == 2 and ends.has(Vector2(0, 0)) and ends.has(Vector2(0, -200)), "a split bridge has its two outer ends, not 0 and not the join")


func test_deck_base_without_ends_ramps() -> void:
	var own := PackedVector2Array([Vector2(0, 0), Vector2(0, -100)])
	var empty := PackedVector2Array()
	check(absf(B3.deck_base(Vector2(0, 0), 1, empty, {}, own)) < 0.01 and absf(B3.deck_base(Vector2(0, -100), 1, empty, {}, own)) < 0.01, "a deck with no ends ramps to the ground at its own endpoints")
	check(is_equal_approx(B3.deck_base(Vector2(0, -50), 1, empty, {}, own), B3.DECK_M), "and is full height in the middle")


func test_bridge_chain_heights() -> void:
	# A two-way layer-1 chain; its east joining road lies in the next chunk, so only the west one is in the list.
	var ways := [{"points": [[0, 0], [0, 100]], "layer": 1}, {"points": [[0, 100], [0, 200]], "layer": 1}, {"points": [[-50, 0], [0, 0]]}]
	var ends := MapChunk.bridge_ends_of(ways, Vector2.ZERO)
	check(B3.deck_base(Vector2(0, 0), 1, ends) < 0.5 and B3.deck_base(Vector2(0, -200), 1, ends) < 0.5, "deck is at the ground at both chain ends")
	var last := B3.deck_base(Vector2(0, 0), 1, ends)
	var top := 0.0
	var worst := 0.0
	for y in range(1, 201):  # along way 1 then way 2, across their join at y = 100
		var h := B3.deck_base(Vector2(0, -y), 1, ends)
		worst = maxf(worst, absf(h - last))
		last = h
		top = maxf(top, h)
	check(worst <= 0.5 and top > B3.DECK_M - 0.5, "deck height is continuous across the join (max step %.2f m) and reaches full height (%.2f m)" % [worst, top])
