## Road snow on the 3D road path: the mesh UV2.y and the mask texels road.gdshader mixes.
## godot --headless --path godot --script res://tests/road_snow_render.gd --audio-driver Dummy
extends SceneTree

const MapLayer := preload("res://map_layer.gd")
const B3 := preload("res://buildings_3d.gd")
const ROAD := Color(0.33, 0.33, 0.35)
const BRIDGE := Color8(60, 100, 60)
const CENTER := Color8(255, 200, 0)
const FOOT := Color(0.55, 0.52, 0.45)
var failures := 0
var map: Node2D
var road: MeshInstance3D

func _initialize() -> void:
	call_deferred("run")

func check(ok: bool, label: String, got = null) -> void:
	if not ok:
		failures += 1
		printerr("FAIL ", label, " ", got)

## Mesh UV2.y of every road triangle of colour `color` must equal `expected`.
func check_uv2(arrays: Dictionary, color: Color, expected: float, label: String) -> void:
	var colors: PackedColorArray = arrays["road_colors"]
	var uv2: PackedVector2Array = arrays["road_uv2"]
	var seen := 0
	for i in colors.size():
		if colors[i].is_equal_approx(color):
			seen += 1
			check(is_equal_approx(uv2[i].y, expected), label + " uv2.y", uv2[i].y)
	check(seen > 0, label + " has vertices", seen)

## The map redraws changed snow in _process: let a few frames pass.
func snow(depth: float, paths: Array, falling: bool) -> void:
	map.set_road_snow(depth, paths, falling)
	for i in 4:
		await process_frame

func run() -> void:
	var ground := {"rect": Rect2(-1, -10, 32, 20), "roads": [
		[PackedVector2Array([Vector2(0, 0), Vector2(30, 0)]), 2.0, ROAD, 0, CENTER, true, 0, true],
		[PackedVector2Array([Vector2(0, -8), Vector2(30, -8)]), 0.5, FOOT, 0, null, false, 0, false],
	], "bridges": [[PackedVector2Array([Vector2(15, -5), Vector2(15, 5)]), 1.0, BRIDGE, 1, 0, null, false]]}
	var arrays := B3.build([], [], Vector2.ZERO, [], [], ground)
	check_uv2(arrays, ROAD, 1.0, "drivable road")
	check_uv2(arrays, BRIDGE, 1.0, "bridge deck")
	check_uv2(arrays, CENTER, 0.0, "centre line")
	check_uv2(arrays, FOOT, 0.0, "footway")

	map = MapLayer.new()
	root.add_child(map)
	map.add_chunk({"chunk_id": "visual", "bounds": [-1, -10, 31, 10], "roads": [
		{"points": [[0, 0], [30, 0]], "half_width_m": 2.0, "drivable": true, "center": [255, 200, 0, 2]},
		{"points": [[15, -5], [15, 5]], "half_width_m": 1.0, "drivable": true, "layer": 1, "color": [60, 100, 60]},
		{"points": [[0, -8], [30, -8]], "half_width_m": 0.5, "drivable": false},
	]})
	for i in 4:
		await process_frame
	var chunk = map._chunks["visual"]
	road = MeshInstance3D.new()
	road.material_override = ShaderMaterial.new()
	road.material_override.set_meta("snow_cells", true)
	chunk.meshes_3d.append(road)
	var low := Vector2i(floori(chunk._bounds_rect.position.x + chunk._origin.x), floori(chunk._origin.y - chunk._bounds_rect.end.y))
	var texel := func(x: float, y: float) -> float:
		var mask: Image = road.material_override.get_shader_parameter("snow_cells").get_image()
		return mask.get_pixel(int(x) - low.x, int(y) - low.y).r
	await snow(0.0, [], false)
	var dry = road.material_override.get_shader_parameter("snow_cells")
	check(dry == null or texel.call(15, 0) == 0.0, "dry road", dry)
	await snow(3.0, [], true)
	check(texel.call(5, 0) > 0.99, "snowy road", texel.call(5, 0))
	check(texel.call(15, 3) > 0.99, "snowy bridge", texel.call(15, 3))
	await snow(3.0, [[0, 0, 10, 0, 3.0]], true)
	check(texel.call(5, 0) == 0.0, "ploughed segment", texel.call(5, 0))
	check(texel.call(5, 3) > 0.99, "3 m off the lane stays snowy", texel.call(5, 3))
	check(texel.call(25, 0) > 0.99, "untouched segment", texel.call(25, 0))
	await snow(4.5, [[0, 0, 10, 0, 3.0]], true)
	check(absf(texel.call(5, 0) - 0.5) < 0.06, "reaccumulation", texel.call(5, 0))
	await snow(0.0, [], false)
	check(texel.call(5, 0) == 0.0, "melted road", texel.call(5, 0))
	chunk.meshes_3d.erase(road)
	road.free()
	await test_plough_mask_is_feathered_corridor()
	print("SNOW_VISUAL failures=", failures)
	map.free()
	quit(1 if failures else 0)


## Criterion 5: the 3D mask is a feathered capsule round the lane, 1 m a texel.
func test_plough_mask_is_feathered_corridor() -> void:
	var chunk = map._chunks["visual"]
	var road := MeshInstance3D.new()
	road.material_override = ShaderMaterial.new()
	road.material_override.set_meta("snow_cells", true)
	chunk.meshes_3d.append(road)
	await snow(3.0, [[0, 0.5, 30, 0.5, 3.0]], true)  # world (0, 0.5) -> (30, 0.5), on texel centres
	var mask: Image = road.material_override.get_shader_parameter("snow_cells").get_image()
	var low := Vector2i(floori(chunk._bounds_rect.position.x + chunk._origin.x), floori(chunk._origin.y - chunk._bounds_rect.end.y))
	var texel := func(x: float, y: float) -> float: return mask.get_pixel(int(x) - low.x, int(y) - low.y).r
	var centre: float = texel.call(15.5, 0.5)
	var off_3: float = texel.call(15.5, 3.5)
	var off_2: float = texel.call(15.5, 2.5)
	if not (centre == 0.0 and off_3 > 0.99 and off_2 > 0.05 and off_2 < 0.95):
		failures += 1
		printerr("FAIL plough mask centre=", centre, " 3 m=", off_3, " 2 m=", off_2)
	chunk.meshes_3d.erase(road)
	road.free()
