extends SceneTree
const MapLayer = preload("res://map_layer.gd")
const MapChunk = preload("res://map_chunk.gd")
const B3 = preload("res://buildings_3d.gd")
var failed := 0

func check(ok: bool, message: String) -> void:
	if not ok:
		failed += 1
		push_error(message)

func _initialize() -> void:
	var ends := PackedVector2Array([Vector2.ZERO, Vector2(200, 0)])
	var chain := [[[0, 0], [100, 0]], [[100, 0], [200, 0]]]
	var derived := MapChunk.rail_bridge_ends_of(chain, [], Vector2.ZERO)
	var unrelated := MapChunk.rail_bridge_ends_of(chain, [[[0, 0], [-60, 0]], [[-9000, 1], [8000, 1]]], Vector2.ZERO)
	check(derived == unrelated and derived == ends, "unrelated ground tracks must not move bridge approaches")
	var map := MapLayer.new()
	var chunk := MapChunk.new()
	chunk._bounds_rect = Rect2(-50, -50, 300, 100)
	chunk._data = {"rail_decks": [[[0, -2], [200, -2], [200, 2], [0, 2]]]}
	chunk.rail_bridge_ends = ends
	map._chunks["test"] = chunk
	check(absf(map.rail_height(Vector2(-0.1, 0)) - map.rail_height(Vector2(0.1, 0))) <= 0.05, "train support is continuous at the real bridge/ground join")
	check(is_equal_approx(map.rail_height(Vector2(100, 0)), B3.DECK_M + B3.RAIL_M), "bridge reaches the current deck height")
	chunk.ground_heights = {"origin": Vector2(-50, -50), "step": 100.0, "cols": 4, "heights": PackedFloat32Array([10, 10, 10, 10, 10, 10, 10, 10])}
	check(absf(map.rail_height(Vector2(-0.1, 0)) - map.rail_height(Vector2(0.1, 0))) <= 0.05, "DEM road lift cannot add a step at the rail bridge join")
	chunk.ground_heights = {}
	# Only the covering chunk should provide the support grid; an endpoint can
	# be supplied by a neighbouring chunk outside the sample's ownership bounds.
	chunk.rail_bridge_ends = PackedVector2Array()
	var neighbour := MapChunk.new()
	neighbour._bounds_rect = Rect2(-50, -50, 50, 100)
	neighbour.rail_bridge_ends = ends
	map._chunks["neighbour"] = neighbour
	check(map.rail_height(Vector2(10, 0)) < 1.0, "neighbour approach metadata must survive a chunk seam")
	var forward_height := map.rail_height(Vector2(10, 0))
	map._chunks = {"neighbour": neighbour, "test": chunk}
	check(is_equal_approx(map.rail_height(Vector2(10, 0)), forward_height), "chunk arrival order cannot change rail support")
	chunk.rail_bridge_ends = ends
	var out := {"deck": PackedVector3Array(), "deck_colors": PackedColorArray()}
	B3._structures(out, {"rail_decks": [PackedVector2Array([Vector2(0, -2), Vector2(200, -2), Vector2(200, 2), Vector2(0, 2)])], "rail_bridge_ends": ends})
	var middle := 0
	for vertex: Vector3 in out.deck:
		if vertex.x > 10.0 and vertex.x < 35.0:
			middle += 1
			var h := B3.rail_deck_height(Vector2(vertex.x, vertex.z), ends)
			check(vertex.y <= h + 0.001 and vertex.y >= -0.001, "ballast, slab edges and retaining walls stay under train support")
	check(middle > 0, "long deck triangles are split across the approach")
	map._chunks.clear()
	chunk.free()
	neighbour.free()
	map.free()
	if failed == 0:
		print("rail bridge checks passed")
	quit(1 if failed else 0)
