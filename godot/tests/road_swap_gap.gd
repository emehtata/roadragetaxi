## Docs/specs/signal-posts-underground.md criterion 4: while a visible chunk rebuilds
## (resend, ground refresh), every frame still has a road surface in the tree.
extends SceneTree
const MapChunk = preload("res://map_chunk.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("run")


func roads_in_tree(map: Node) -> int:
	var n := 0
	for node in map.buildings_3d.find_children("*", "MeshInstance3D", true, false):
		if node.is_inside_tree() and node.visible and node.get_meta("chunk_geometry", false) and node.mesh != null:
			for i in node.mesh.get_surface_count():
				var m = node.mesh.surface_get_material(i) if node.material_override == null else node.material_override
				if m in preload("res://buildings_3d.gd").road_materials(): n += 1
	return n


func run() -> void:
	var map := preload("res://map_layer.gd").new()
	root.add_child(map)
	var msg := {"chunk_id": "a", "bounds": [0, 0, 100, 100], "roads": [{"points": [[0, 5], [100, 5]], "half_width_m": 3.0, "drivable": true}], "buildings": [[[10, 20], [30, 20], [30, 40], [10, 40]]]}
	for mode in ["replace", "season"]:
		map.clear()
		map.add_chunk(msg.duplicate(true))
		for i in 120:
			MapChunk.drain_ready_meshes(4000)
			await process_frame
		var base := roads_in_tree(map)
		print(mode, " roads before: ", base)
		if mode == "replace": map.replace_chunk(msg.duplicate(true))
		else: map._chunks["a"]._refresh_3d_ground()
		var lows := []
		for i in 120:
			lows.append(roads_in_tree(map))
			MapChunk.drain_ready_meshes(4000)
			await process_frame
		print(mode, " per-frame road meshes: ", lows.slice(0, 12), " min ", lows.min())
		if base == 0 or lows.min() == 0: failures += 1
	quit(1 if failures else 0)
