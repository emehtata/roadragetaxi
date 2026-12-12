## One streamed chunk owns geometry in MapLayer's shared 3D world.
## Workers prepare immutable geometry; the main thread uploads it in bounded
## steps. Authoritative state changes queue deduplicated dynamic refreshes
## under the same budget rather than depending on canvas draw callbacks.
## `_marking_view` is retained solely to texture depth-tested sports surfaces.
## Puddle/ripple placement and other shared geometry helpers remain available
## to the 3D weather and gameplay presentation consumers.
extends Node2D

const CANOPY_KINDS := {"forest": 0, "wood": 0, "scrub": 1, "shrubbery": 1, "wetland": 2}  # retained mask/placement kinds
const CANOPY_MARGIN_M := 3.5  # the canopy drawn past the forest outline: room for its edge crowns
const RS := preload("res://render_style.gd")
const Detail := preload("res://chunk_detail.gd")  # godot-16: the rest of the static world's drawing
const BS := preload("res://building_style.gd")
const B3 := preload("res://buildings_3d.gd")
const Perf := preload("res://perf.gd")
const BRIDGE_Z_MAX := 3
const SHALLOW_WATER_M := 6.0  # the lighter band along a shore
const SPRING_ICE_COLORS := [Color8(225, 236, 241), Color8(205, 224, 232), Color8(238, 243, 244)]
const SPRING_ICE_EDGE := Color8(185, 207, 218)
const SPRING_ICE_SPACING_M := 24.0

var _data: Dictionary = {}
var _origin := Vector2.ZERO
var _bounds := PackedVector2Array()  # chunk rectangle in layer coordinates (clipping)
var ground_heights := {}  # the DEM ground grid (prepare; Buildings3D.ground_height), empty: flat
var ground_bumps: Array = []  # speed bumps as Buildings3D.bumps_of rows: the drawn shape, and the height cars ride over
var bridge_ends := PackedVector2Array()  # step 5: where this chunk's bridges meet lower roads (bridge_ends_of)
var bridge_ramps := PackedFloat32Array()  # ramp length per bridge_ends entry (bridge_ends_of)
var rail_bridge_tops := PackedFloat32Array()  # the deck top above the ground per rail_bridge_ends entry
var rail_columns := PackedVector2Array()  # column points under rail spans
var rail_bridge_ends := PackedVector2Array()  # Elevated rail approach points, in chunk coordinates
var _dynamic_3d := {}  # --outdoor-3d: "trees", "railings" -> their 3D node, rebuilt as the 2D layer would redraw
var _bounds_rect := Rect2()
var _roads_by_z: Dictionary = {}  # z -> [road]
var _puddle_spots: Array = []  # [{"at", "radius", "reveal", "shape"}]
var _water_ripple_spots: Array = []  # cached once; weather_layer animates their rings
var _wetness := 0.0
var _road_snow := 0.0
var snow_baseline := 0.0
var _snow_cover := 0.0
## Ploughed lanes (the server's plowed_paths) shown here: [world a, world b, cover], cover != _snow_cover.
var _plowed_cover: Array = []
const PLOUGH_RADIUS_M := 1.75  # PLOUGH_BLADE_M / 2 (weather.py)
const PLOUGH_FEATHER_M := 1.5  # the 3D mask's ramp, centred 2 m off the lane: under 2 texels bilinear filtering steps
const PLOUGH_SEGMENTS_PER_FRAME := 64
var _snow_mask_build := 0
var _snow_mask: Image  # the 3D snow mask, painted lane by lane (_road_snow_3d)
var _snow_mask_cover := -1.0
var _snow_mask_paths: Array = []  # the lanes painted on _snow_mask
var _snow_cells: Dictionary = {}
var _px_per_m := 9.0
var _phases: Dictionary = {}  # post id (String) -> phase as last drawn
var _fallen: Dictionary = {}  # obstacle_key -> angle: trees the server felled (set_fallen; standing again when the chunk reloads)
var _hedge_damage: Dictionary = {}
var _knocked: Dictionary = {}  # keys of this chunk's bollards lying flat
var drivable_roads: Array = []  # [Rect2, key] per drivable road: the night tint counts them (main.gd)
var street_lights := PackedVector2Array()  # positions, for reflectors and long beams
var light_cells := {}  # Vector2i LIGHT_CELL_M cell -> [indices of the street lights reaching into it] (MapLayer.light_at)
const LIGHT_CELL_M := 20.0
var _broken := PackedInt32Array()  # indices of this chunk's street lights that are knocked down
var _season := [0.0, 0.0, 1.0, 0.0]  # [winter, spring, summer, autumn] (state calendar.season)
var _fields_frozen = null  # explicit server ice state; old servers use the winter weight
var _lake_ice = null  # server lake_ice_holds (modelled thickness); old servers: snow or field ice
var _trees_leafless := false
var _forest_rows: Array = []  # --outdoor-3d: forest_trees, [layer point, kind, variation]
var _forest_task := -1
var _forest_build := 0
var _forest_results := {}  # each worker owns its result until the matching deferred publish
const FOREST_KIT_CELL_M := 32.0
var _forest_detail_cell := Vector2i(2147483647,2147483647)
var _forest_detail_at := Vector2.INF
var _lamp_task := -1  # the 3D lamp posts' arrays, built on a worker
var _lamp_build := 0  # the newest lamp build: an older one's arrays are dropped
var _lamp_tasks: Array[int] = []  # every live lamp task id; reaped only once completed
static var quitting := false  # set at exit: queued worker tasks skip their work
var _dead := [false]  # shared with worker closures; set when this chunk is freed
static var _lamp_orphans: Array[int] = []  # ids of freed chunks' tasks still running
var forest_node_hook := Callable()  # tests: replaces the forest worker build (returns a Node3D)
var lamp_arrays_hook := Callable()  # tests: replaces B3.lamp_posts_arrays(rows, ground_heights)
var forest_ms := [0.0, 0.0]  # the 3D forest's CPU time: placement, instance build (worker threads)
var _forest_look := []  # the season and leaflessness the 3D forest was built for
var _season_layers: Array[Node2D] = []  # landuse and islands: their green kinds follow the season
var _site_details := {}  # area index -> cached decorative positions; snow redraws only change colours
var _flash = null  # the flashing speed camera's id (state speed_camera_flash)
var stale_buildings: Array = []  # the replaced chunk's building nodes, shown until ours are built (keep_until_built)
var _dynamic_updates := {}  # kind -> true; drained with the shared mesh upload budget
var _initial_dynamic_updates := {}  # initial geometry gate; recurring phase/flash updates do not reopen it
static var ready_refreshes: Array[WeakRef] = []


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:  # light nodes of a chunk without lights never joined the tree
		_dead[0] = true
		for t in _lamp_tasks:
			if not WorkerThreadPool.is_task_completed(t): print("QUIT chunk_predelete kind=lamp id=", t)
		if _building_task >= 0 and not WorkerThreadPool.is_task_completed(_building_task): print("QUIT chunk_predelete kind=building id=", _building_task)
		if _forest_task >= 0 and not WorkerThreadPool.is_task_completed(_forest_task): print("QUIT chunk_predelete kind=forest id=", _forest_task)
		if _building_task >= 0: _lamp_orphans.append(_building_task)  # never wait: reaped later
		if _forest_task >= 0: _lamp_orphans.append(_forest_task)
		for result: Dictionary in _forest_results.values():
			var node = result.get("node")
			if is_instance_valid(node) and node.get_parent() == null: node.free()
		_forest_results.clear()
		_lamp_orphans.append_array(_lamp_tasks)  # still running: reaped by a later _reap_lamps
		_lamp_tasks.clear()
		_reap_lamps(_lamp_orphans)
		for node in meshes_3d:
			if is_instance_valid(node) and node.get_parent() == null:
				node.free()
		for node in _dynamic_3d.values():
			if is_instance_valid(node):
				if node.is_inside_tree(): node.queue_free()
				else: node.free()


func stop_workers() -> void:
	if _dead[0]:
		return
	_dead[0] = true
	_mesh_build += 1
	_lamp_build += 1
	drop_queued(self)
	if _building_task >= 0:
		_lamp_orphans.append(_building_task)
		_building_task = -1
	if _forest_task >= 0:
		_lamp_orphans.append(_forest_task)
		_forest_task = -1
	_lamp_orphans.append_array(_lamp_tasks)
	_lamp_tasks.clear()


func setup(message: Dictionary, origin: Vector2) -> void:
	var started := Time.get_ticks_usec()
	if message.get("prepared", {}).get("origin") != origin:
		prepare(message, origin)
		Perf.add("chunk_prepare_main", Time.get_ticks_usec() - started)
	var prepared: Dictionary = message["prepared"]
	message.erase("prepared")
	_data = message
	_origin = origin
	_bounds_rect = prepared["bounds_rect"]
	_bounds = prepared["bounds"]
	drivable_roads = prepared["drivable_roads"]
	_roads_by_z = prepared["roads_by_z"]
	_snow_cells = prepared["snow_cells"]
	street_lights = prepared["street_lights"]
	light_cells = prepared["light_cells"]
	_setup_world(prepared)
	Perf.add("chunk_layers", Time.get_ticks_usec() - started)
## The supported world allocates only sports-line texture producers. Dynamic
## meshes use the same bounded upload queue as static chunk meshes.
func _setup_world(prepared: Dictionary) -> void:
	_forest_rows = prepared["forest_trees"]
	forest_ms[0] = prepared.get("forest_place_ms", 0.0)
	_puddle_spots = prepared["puddle_spots"]
	bridge_ends = prepared.get("bridge_ends", PackedVector2Array())
	bridge_ramps = prepared.get("bridge_ramps", PackedFloat32Array())
	rail_bridge_ends = prepared.get("rail_bridge_ends", PackedVector2Array())
	rail_bridge_tops = prepared.get("rail_bridge_tops", PackedFloat32Array())
	rail_columns = prepared.get("rail_columns", PackedVector2Array())
	ground_bumps = prepared.get("bumps", [])
	ground_heights = prepared.get("ground_heights", {})
	_water_ripple_spots = prepared["water_ripple_spots"]
	for kind in ["volleyball_courts", "tennis_courts", "soccer_pitches", "rinks"]:
		if _data.get(kind, []).is_empty():
			continue
		var draw: Callable
		match kind:
			"volleyball_courts": draw = func(node): Detail.draw_volleyball_courts(self, node)
			"tennis_courts": draw = func(node): Detail.draw_tennis_courts(self, node)
			"soccer_pitches": draw = func(node): Detail.draw_soccer_markings(self, node)
			"rinks": draw = func(node): Detail.draw_rink_markings(self, node)
		_season_layers.append(_add_marking_layer(draw))
	for update in [["trees", ["trees", "bollards", "scenery_objects", "landuse"]], ["railings", ["railings"]],
			["signs", ["signs", "speed_cameras"]], ["signals", ["traffic_lights"]],
			["fuel_boards", ["fuel_stations"]], ["points", ["roadworks", "taxi_stands"]], ["bus_signs", ["bus_stops"]]]:
		if update[1].any(func(key): return not _data.get(key, []).is_empty()):
			_queue_dynamic(update[0])
			if _dynamic_updates.has(update[0]):
				_initial_dynamic_updates[update[0]] = true
	_set_forest_view(_building_view)
	_build_world()


func _queue_dynamic(kind: String) -> void:
	if kind == "trees" and _forest_rows.is_empty() and _data.get("trees", []).is_empty() and _data.get("bollards", []).is_empty() and _data.get("scenery_objects", []).is_empty():
		return
	if kind == "railings" and _data.get("railings", []).is_empty():
		return
	if _dynamic_updates.is_empty():
		ready_refreshes.append(weakref(self))
	_dynamic_updates[kind] = true


func _refresh_dynamic(kind: String) -> void:
	match kind:
		"trees": _trees_3d()
		"railings": _refresh_railings()
		"signs": Detail.refresh_signs(self, _flash)
		"signals": _refresh_signals()
		"fuel_boards": _refresh_fuel_boards()
		"points": _refresh_points()
		"bus_signs": Detail.refresh_bus_stops(self)


static func road_z(layer: int) -> int:
	return 1 if layer <= 0 else 7 + mini(layer, BRIDGE_Z_MAX)


## setup()'s data part, nodes aside, kept in message["prepared"]: pure, so the
## worker that parses a chunk runs it (SimClient) - 10-20 ms of a dense chunk's
## setup, off the main thread. setup() runs it for a message not prepared for
## its origin.
static func prepare(message: Dictionary, origin: Vector2) -> void:
	var bounds_rect := Rect2()
	var bounds := PackedVector2Array()
	var corners: Array = message.get("bounds", [])
	if corners.size() == 4:
		var a := MapMath.point(origin, corners[0], corners[1])
		var b := MapMath.point(origin, corners[2], corners[3])
		bounds_rect = Rect2(Vector2(minf(a.x, b.x), minf(a.y, b.y)), (b - a).abs())
		bounds = PackedVector2Array([bounds_rect.position, Vector2(bounds_rect.end.x, bounds_rect.position.y),
			bounds_rect.end, Vector2(bounds_rect.position.x, bounds_rect.end.y)])
	var drivable: Array = []
	var roads_by_z := {}
	for road in message.get("roads", []):
		if road.get("drivable", false) and road["points"].size() >= 2:
			var box := Rect2(MapMath.point(origin, road["points"][0][0], road["points"][0][1]), Vector2.ZERO)
			for point in road["points"]:
				box = box.expand(MapMath.point(origin, point[0], point[1]))
			drivable.append([box, "%s,%s" % [road["points"][0][0], road["points"][0][1]]])
		var z := road_z(int(road.get("layer", 0)))
		if not roads_by_z.has(z):
			roads_by_z[z] = []
		roads_by_z[z].append(road)
	var puddles := puddle_spots(message.get("roads", []), bounds_rect, origin)  # from the raw coordinates
	var bridge_ramps := PackedFloat32Array()
	var bridge_ends := bridge_ends_of(message.get("roads", []), origin, bridge_ramps)  # whole ways: every chunk a bridge crosses agrees
	var rail_bridge_ends := _to_points(message["rail_bridge_ends"], origin) if message.has("rail_bridge_ends") else rail_bridge_ends_of(message.get("rail_bridges", []), [], origin)
	var rail_bridge_tops := PackedFloat32Array(message.get("rail_bridge_tops", []))
	var rail_columns := _to_points(message.get("rail_columns", []), origin)
	var shared := {}  # world point -> true where two ways meet (or a way meets itself): smooth_road keeps them
	var seen := {}
	for road in message.get("roads", []):
		var mine := {}
		for point in road["points"]:
			var key := Vector2(point[0], point[1])
			if seen.has(key) or mine.has(key):
				shared[key] = true
			mine[key] = true
		seen.merge(mine)
	for road in message.get("roads", []):  # whole ways in world metres: every chunk smooths a way alike
		road["points"] = smooth_road(road["points"], shared, minf(0.5, 0.25 * float(road.get("half_width_m", 1.5))))
	var points := _compact(message, origin)
	if not bounds.is_empty():
		_clip_to_bounds(message, bounds, bounds_rect, roads_by_z)
	var snow_cells := {}
	for z in roads_by_z:
		roads_by_z[z].sort_custom(_drawn_before)
		for road in roads_by_z[z]:
			if road.get("drivable", false) and int(road.get("layer", 0)) >= 0:
				road["snow_segments"] = _road_snow_segments(road["points"], origin)
				for cell in road["snow_segments"]:
					snow_cells[cell] = true
	var lights := PackedVector2Array()
	for light in message.get("street_lights", []):
		lights.append(MapMath.point(origin, light[0], light[1]))
	var cells := light_cells_for(lights, message.get("street_lights", []))
	var grid := {}
	var raw: Dictionary = message.get("ground_heights", {})
	if not raw.is_empty():
		grid = {"origin": Vector2(raw["origin"][0] - origin.x, raw["origin"][1] - origin.y), "step": float(raw["step"]),
			"cols": int(raw["cols"]), "heights": PackedFloat32Array(raw["heights"])}
	message["prepared"] = {"ground_heights": grid, "origin": origin, "bounds_rect": bounds_rect, "bounds": bounds, "drivable_roads": drivable,
		"roads_by_z": roads_by_z, "snow_cells": snow_cells, "street_lights": lights, "light_cells": cells, "puddle_spots": puddles, "bridge_ends": bridge_ends, "bridge_ramps": bridge_ramps, "rail_bridge_ends": rail_bridge_ends, "rail_bridge_tops": rail_bridge_tops, "rail_columns": rail_columns,
		"bumps": B3.bumps_of(message.get("speed_bumps", []), origin), "water_ripple_spots": water_ripple_spots(message.get("waters", []), origin), "points": points,
		# Rasterised here, on the parse worker: on the main thread it was a 60-115 ms hitch per forest chunk.
		"forest_trees": []}
	if message.get("landuse", []).any(_is_forest):
		var mask := forest_mask(message, bounds_rect, origin)
		var started := Time.get_ticks_usec()
		message["prepared"]["forest_trees"] = forest_trees(mask, bounds_rect, origin)
		message["prepared"]["forest_place_ms"] = (Time.get_ticks_usec() - started) / 1000.0


const FOREST_CELL_M := 4.5  # forest_trees: one candidate tree per cell of this world grid


static func _hash(x: float, y: float) -> float:
	return fposmod(sin(x * 127.1 + y * 311.7) * 43758.5453, 1.0)


## The 3D forest: deterministic trees on the forest mask's red (forest)
## pixels only - roads, buildings, water and parking are already cut out.
## One candidate per FOREST_CELL_M world cell, jittered and thinned by a
## patchy density, its species from a stand type per 60 m patch (pine,
## spruce or mixed), all hashed from world coordinates: the same trees
## whichever chunk origin asks. Rows [layer point, kind, variation].
static func forest_trees(mask: Image, bounds_rect: Rect2, origin: Vector2) -> Array:
	var out := []
	var west := origin.x + bounds_rect.position.x
	var south := origin.y - bounds_rect.end.y
	for i in range(floori(west / FOREST_CELL_M), ceili((west + bounds_rect.size.x) / FOREST_CELL_M)):
		for j in range(floori(south / FOREST_CELL_M), ceili((south + bounds_rect.size.y) / FOREST_CELL_M)):
			var density := 0.45 + 0.5 * _hash(floorf(i / 6.0) + 0.37, floorf(j / 6.0) - 0.71)  # thinner and denser stands
			if _hash(i + 0.13, j + 0.29) > density:
				continue
			var x := (i + 0.1 + 0.8 * _hash(i + 0.5, j)) * FOREST_CELL_M
			var y := (j + 0.1 + 0.8 * _hash(i, j + 0.5)) * FOREST_CELL_M
			var at := MapMath.point(origin, x, y)
			var px := floori(at.x - bounds_rect.position.x)
			var py := floori(at.y - bounds_rect.position.y)
			if px < 0 or py < 0 or px >= mask.get_width() or py >= mask.get_height() or mask.get_pixel(px, py).r < 0.5:
				continue
			var stand := _hash(floorf(x / 60.0) + 0.91, floorf(y / 60.0) + 0.17)  # Finnish stands: pine-led, spruce-led, mixed
			var roll := _hash(i + 0.77, j + 0.61)
			var kind := "pine"
			if stand < 0.45:
				kind = "pine" if roll < 0.8 else "birch" if roll < 0.9 else "spruce"
			elif stand < 0.75:
				kind = "spruce" if roll < 0.75 else "birch" if roll < 0.9 else "pine"
			else:
				kind = "pine" if roll < 0.4 else "spruce" if roll < 0.7 else "birch"
			out.append([at, kind, _hash(i + 0.33, j + 0.47)])
	return out


const SMOOTH_MIN_BEND := 0.0523599  # 3 deg: straighter knots stay as they are
const SMOOTH_MAX_BEND := 0.785398  # 45 deg: sharper bends are corners, kept sharp
const SMOOTH_STEP_TURN := 0.0698132  # 4 deg per sample


## A road's world points [[x, y], ...] with its gentle bends (3-45 deg) rounded by a centripetal
## Catmull-Rom spline (render only: the server's road geometry is unchanged). The ends, the knots in
## `fixed` (Vector2 keys: junctions), sharper corners and every original point stay bit-identical;
## a segment whose curve would stray more than `max_off` m from it stays straight.
static func smooth_road(points: Array, fixed: Dictionary, max_off := 0.5) -> Array:
	var n := points.size()
	if n < 3:
		return points
	var p := PackedVector2Array()
	for q in points:
		p.append(Vector2(q[0], q[1]))
	var bend := PackedFloat32Array()
	bend.resize(n)
	var soft := PackedByteArray()
	soft.resize(n)
	for k in range(1, n - 1):
		var a := p[k] - p[k - 1]
		var b := p[k + 1] - p[k]
		bend[k] = absf(a.angle_to(b)) if a.length() > 1e-3 and b.length() > 1e-3 else PI
		soft[k] = 1 if bend[k] >= SMOOTH_MIN_BEND and bend[k] <= SMOOTH_MAX_BEND and not fixed.has(p[k]) else 0
	var out := [points[0]]
	for i in n - 1:
		if soft[i] or soft[i + 1]:
			var p0 := p[i - 1] if soft[i] else 2.0 * p[i] - p[i + 1]  # a kept knot: the curve leaves along its segment
			var p3 := p[i + 2] if soft[i + 1] else 2.0 * p[i + 1] - p[i]
			var turn := (bend[i] * soft[i] + bend[i + 1] * soft[i + 1]) / 2.0
			var count := clampi(mini(ceili(turn / SMOOTH_STEP_TURN), ceili(p[i].distance_to(p[i + 1]) / 2.0)), 1, 16)
			var samples := []
			for s in range(1, count):
				var at := _catmull_rom(p0, p[i], p[i + 1], p3, float(s) / count)
				if at.distance_to(Geometry2D.get_closest_point_to_segment(at, p[i], p[i + 1])) > max_off:
					samples.clear()  # it would overshoot: this segment stays straight
					break
				samples.append([at.x, at.y])
			out.append_array(samples)
		out.append(points[i + 1])
	return out


## Centripetal (alpha 0.5) Catmull-Rom between p1 and p2, u in 0..1 (Barry-Goldman).
static func _catmull_rom(p0: Vector2, p1: Vector2, p2: Vector2, p3: Vector2, u: float) -> Vector2:
	var t1 := sqrt(maxf(p0.distance_to(p1), 1e-4))
	var t2 := t1 + sqrt(maxf(p1.distance_to(p2), 1e-4))
	var t3 := t2 + sqrt(maxf(p2.distance_to(p3), 1e-4))
	var t := lerpf(t1, t2, u)
	var a1 := p0.lerp(p1, t / t1)
	var a2 := p1.lerp(p2, (t - t1) / (t2 - t1))
	var a3 := p2.lerp(p3, (t - t2) / (t3 - t2))
	var b1 := a1.lerp(a2, t / t2)
	var b2 := a2.lerp(a3, (t - t1) / (t3 - t1))
	return b1.lerp(b2, (t - t1) / (t2 - t1))


## The DEM ground's height at layer point `at` on a prepared grid (0 without one).
static func ground_height(grid: Dictionary, at: Vector2) -> float:
	return B3.ground_height(grid, at)


## rtx-scene-readiness step 5: where bridge ways (layer > 0) meet a lower road
## at one of their ends, in layer coordinates - the 3D decks ramp down to these
## (buildings_3d.deck_height). From the whole ways the server sends to every
## chunk they touch, so neighbouring chunks agree.
## `ramps` (out): each end's ramp length, the way's `ramp_m` (a short bridge) else RAMP_M.
static func bridge_ends_of(roads: Array, origin: Vector2, ramps := PackedFloat32Array()) -> PackedVector2Array:
	var at := {}  # a rounded point -> [[layer, road index, x, y]] of every way point there
	for index in roads.size():
		var layer := int(roads[index].get("layer", 0))
		for point in roads[index]["points"]:
			var key := Vector2i(roundi(point[0]), roundi(point[1]))
			if not at.has(key):
				at[key] = []
			at[key].append([layer, index, point[0], point[1]])
	var ends := PackedVector2Array()
	for index in roads.size():
		var layer := int(roads[index].get("layer", 0))
		if layer <= 0 or roads[index]["points"].size() < 2:
			continue
		for point in [roads[index]["points"][0], roads[index]["points"][-1]]:
			var lower := false
			var continues := false
			for dx in range(-1, 2):  # snap within 1 m, not exact rounding
				for dy in range(-1, 2):
					for other in at.get(Vector2i(roundi(point[0]) + dx, roundi(point[1]) + dy), []):
						if other[1] == index or Vector2(other[2] - point[0], other[3] - point[1]).length() > 1.0:
							continue
						lower = lower or other[0] < layer
						continues = continues or other[0] >= layer
			if lower or not continues:  # meets a lower road, or no bridge way carries on from it (chain end)
				ends.append(MapMath.point(origin, point[0], point[1]))
				ramps.append(float(roads[index].get("ramp_m", B3.RAMP_M)))
	return ends


## Legacy chunks without server-prepared endpoints: derive their bridge chain
## ends before clipping. Ground rail geometry cannot change bridge height.
static func rail_bridge_ends_of(bridges: Array, _lines: Array, origin: Vector2) -> PackedVector2Array:
	var at := {}
	for index in bridges.size():
		for point in bridges[index]:
			var key := Vector2(point[0], point[1])
			if not at.has(key):
				at[key] = {}
			at[key][index] = true
	var ends := PackedVector2Array()
	for line in bridges:
		if line.size() < 2 or line[0] == line[-1]:
			continue
		for point in [line[0], line[-1]]:
			if at[Vector2(point[0], point[1])].size() == 1:
				ends.append(MapMath.point(origin, point[0], point[1]))
	return ends


static func _is_forest(area) -> bool:
	return area.size() > 3 and CANOPY_KINDS.has(str(area[3]))


## A canopy kind's channel in the mask (and the shader's kind): red forest, green scrub, blue wetland.
static func canopy_kind(area) -> int:
	return int(CANOPY_KINDS.get(str(area[3]), -1)) if area.size() > 3 else -1


## Every polyline and polygon kept as a PackedVector2Array in layer
## coordinates instead of the parsed JSON (an Array of 2-number Arrays per
## point, ~10x the memory): one conversion at load, and the drawing uses
## them directly (godot-16: the chunk data alone had grown by ~20 MiB).
static func _compact(data: Dictionary, origin: Vector2) -> int:
	var count := 0  # the points converted: what the chunk's first draw costs grows with
	for road in data.get("roads", []):
		road["points"] = _to_points(road["points"], origin)
		count += road["points"].size()
	for key in ["waters", "water_lines", "buildings", "parking", "curbs", "construction_fences", "railways", "rail_bridges", "rail_decks", "piers", "canopies", "floodlit"]:
		var lines: Array = data.get(key, [])
		for i in lines.size():
			lines[i] = _to_points(lines[i], origin)
			count += lines[i].size()
	for band in data.get("shore_waves", []):
		band["points"] = _to_points(band["points"], origin)
		count += band["points"].size()
	for railing in data.get("railings", []):
		if railing.size() < 4:
			var key := hedge_key(railing)  # preserve world identity before converting points to chunk coordinates
			if railing.size() < 3:
				railing.append(0)
			railing.append(key)
	for key_index in [["railings", 1], ["landuse", 2], ["traffic_islands", 2], ["level_roads", 1]]:
		for entry in data.get(key_index[0], []):
			entry[key_index[1]] = _to_points(entry[key_index[1]], origin)
			count += entry[key_index[1]].size()
	return count


## godot-18: roads, water and railway tracks are in every chunk they
## touch, whole - a long road made each such chunk's layer kilometres wide,
## so the renderer counted it visible and batched all of it every frame.
## Each chunk keeps only its own share; neighbours meet at the border.
## Road drawing order within a z: lower layers first, then narrower first - a
## wider road is drawn over the driveways and side streets ending on its centre
## line, so they stop at its edge.
static func _drawn_before(p: Dictionary, q: Dictionary) -> bool:
	var lp := int(p.get("layer", 0))
	var lq := int(q.get("layer", 0))
	if lp != lq:
		return lp < lq
	# The more important road on top (the server's rank: class, then paved), then the wider.
	var rp := int(p.get("rank", 0))
	var rq := int(q.get("rank", 0))
	if rp != rq:
		return rp < rq
	return float(p.get("half_width_m", 1.5)) < float(q.get("half_width_m", 1.5))


static func _clip_to_bounds(data: Dictionary, bounds: PackedVector2Array, bounds_rect: Rect2, roads_by_z: Dictionary) -> void:
	var roads: Array = []
	for road in data.get("roads", []):
		for piece in Geometry2D.intersect_polyline_with_polygon(road["points"], bounds):
			if piece.size() >= 2:
				var part: Dictionary = road.duplicate()
				part["points"] = piece
				roads.append(part)
	data["roads"] = roads
	for z in roads_by_z:  # the layers' lists, refilled in place
		roads_by_z[z].clear()
	for road in roads:
		var z := road_z(int(road.get("layer", 0)))
		if roads_by_z.has(z):
			roads_by_z[z].append(road)
	for key in ["railways", "rail_bridges", "water_lines"]:
		var pieces: Array = []
		for line in data.get(key, []):
			for piece in Geometry2D.intersect_polyline_with_polygon(line, bounds):
				if piece.size() >= 2:
					pieces.append(piece)
		data[key] = pieces
	# Clip before triangulation: lake rings can contain thousands of vertices.
	var waters: Array = []
	for water in data.get("waters", []):
		if water.size() >= 3 and _rect(water).intersects(bounds_rect, true):
			for piece in Geometry2D.intersect_polygons(water, bounds):
				if not Geometry2D.triangulate_polygon(piece).is_empty():
					waters.append(piece)
	data["waters"] = waters
	var shore_waves: Array = []
	for band in data.get("shore_waves", []):
		for line in Geometry2D.intersect_polyline_with_polygon(band["points"], bounds):
			shore_waves.append({"distance": band["distance"], "points": line})
	data["shore_waves"] = shore_waves


static func _rect_polygon(rect: Rect2) -> PackedVector2Array:
	return PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)])


static func _rect(points: PackedVector2Array) -> Rect2:
	var rect := Rect2(points[0], Vector2.ZERO)
	for point in points:
		rect = rect.expand(point)
	return rect


## A child canvas item at z; `draw` is called with that node to draw into.
## `in_3d`: --outdoor-3d draws this layer's content in its 3D view (map_chunk
## ground, buildings_3d._ground), so it is hidden there; any other layer under
## the opaque view (z < 7) is lifted above it as a 2D overlay, in its order,
## below the entities (12), until it gets its own 3D form (rtx-scene-readiness 5-6).
## `marking`: --outdoor-3d draws it into the chunk's marking texture, laid on
## the 3D ground under the people (sports-court and rink markings).
## Each light in every cell its pool reaches (a square around its reach,
## street light [x, y, direction, reach m]; 10 m without one): a point's
## lights are its own cell's, not the whole chunk's.
func _add_marking_layer(draw: Callable) -> Node2D:
	var node := Node2D.new()
	node.draw.connect(draw.bind(node))
	_marking_root().add_child(node)
	return node


func set_wetness(wetness: float) -> void:
	_wetness = wetness


static func light_cells_for(lights: PackedVector2Array, data: Array) -> Dictionary:
	var cells := {}
	for i in lights.size():
		var reach := float(data[i][3]) if i < data.size() and data[i].size() > 3 else 10.0
		var low := Vector2i(((lights[i] - Vector2(reach, reach)) / LIGHT_CELL_M).floor())
		var high := Vector2i(((lights[i] + Vector2(reach, reach)) / LIGHT_CELL_M).floor())
		for x in range(low.x, high.x + 1):
			for y in range(low.y, high.y + 1):
				if not cells.has(Vector2i(x, y)):
					cells[Vector2i(x, y)] = []
				cells[Vector2i(x, y)].append(i)
	return cells


## Weather: overlays and puddles follow wetness 0..1.
## Screen pixels per metre (the camera zoom): the point layers keep
## their pixel sizes, so they redraw when it changes.
func set_px_per_m(value: float) -> void:
	if is_equal_approx(value, _px_per_m):
		return
	_px_per_m = value


## The simulation's phases ({post id: phase}, state "traffic_lights"):
## redraws the posts only when one of this chunk's own lights changed.
## Returns whether it did.
func set_phases(phases: Dictionary) -> bool:
	if _data.get("traffic_lights", []).is_empty():
		return false
	var changed := false
	for post in _data["traffic_lights"]:
		var id := str(int(post["id"]))  # JSON numbers arrive as floats: str(0.0) is "0.0"
		var phase: String = phases.get(id, "")
		if _phases.get(id, "") != phase:
			_phases[id] = phase
			changed = true
	if changed:
		_queue_dynamic("signals")
	return changed


static func hedge_key(railing: Array) -> String:
	if railing.size() > 3:
		return str(railing[3])
	var key := str(int(railing[2]) if railing.size() > 2 else 0) + ":"
	for point in railing[1]:
		key += "%.1f,%.1f;" % [float(point[0]), float(point[1])]
	return key


func set_broken_hedges(damage: Dictionary) -> void:
	var own := {}
	for railing in _data.get("railings", []):
		var key := hedge_key(railing)
		if railing[0] in ["hedge", "wood_fence"] and damage.has(key):
			own[key] = damage[key]
	if own != _hedge_damage:
		_hedge_damage = own
		_queue_dynamic("railings")


## The simulation's knocked posts ({obstacle_key: ...}): redraws this
## chunk's trees and posts only if one of its own changed. Returns whether it did.
func set_obstacles(knocked: Dictionary) -> bool:
	var broken := PackedInt32Array()  # a knocked street lamp is the light at its spot
	for post in knocked.values():
		if post[3] == "street_lamp" and not street_lights.is_empty():
			var at := MapMath.point(_origin, post[0], post[1])
			for i in street_lights.size():
				if street_lights[i].distance_squared_to(at) < 0.01:
					broken.append(i)
	var lamps_changed: bool = broken != _broken
	if lamps_changed:
		_broken = broken
	if _data.get("bollards", []).is_empty():
		return lamps_changed
	var own_knocked := {}
	for post in _data.get("bollards", []):
		var key := obstacle_key(post[0], post[1])
		if knocked.has(key):
			own_knocked[key] = true
	if own_knocked == _knocked:
		return false
	_knocked = own_knocked
	_queue_dynamic("trees")
	return true


## The simulation's felled trees ({obstacle_key: angle}): redraws the
## trees only if one of this chunk's own changed.
func set_fallen(fallen: Dictionary) -> void:
	var own := {}
	for tree in _data.get("trees", []):
		var key := obstacle_key(tree[0], tree[1])
		if fallen.has(key):
			own[key] = fallen[key]
	if own == _fallen:
		return
	_fallen = own
	_queue_dynamic("trees")


var _elevated = null


## Roads above ground level (layer > 0): [layer, bounds, half width,
## points], made on the first headlight check, then kept.
func elevated_roads() -> Array:
	if _elevated == null:
		_elevated = []
		for road in _data.get("roads", []):
			if int(road.get("layer", 0)) > 0 and road["points"].size() >= 2:
				var points := _points(road["points"])
				var box := Rect2(points[0], Vector2.ZERO)
				for point in points:
					box = box.expand(point)
				_elevated.append([int(road["layer"]), box, float(road.get("half_width_m", 3.0)), points])
	return _elevated


var _label_candidates = null


## The chunk's labels in layer coordinates ([x, y, text, category]), made
## once (labels.gd redraws often while driving).
func label_candidates() -> Array:
	if _label_candidates == null:
		_label_candidates = []
		for label in _data.get("labels", []):
			var at := MapMath.point(_origin, label[0], label[1])
			_label_candidates.append([at.x, at.y, label[2], label[3]])
	return _label_candidates


var _volumes: Dictionary = {}  # completed 3D geometry statistics
var _building_view := Vector2.ZERO


## Build shared 3D meshes with cached source assets and bounded worker/upload queues.
func _build_world() -> void:
	if _data.get("bus_stops", []).any(func(stop): return stop.get("shelter") != null):
		B3.prop_model_surfaces("bus_stop_shelter")
	for kind: String in ["carousel", "swing_carousel", "ferris_wheel"]:
		if _data.get("attractions", []).any(func(row): return row[0] == kind):
			B3.prop_model_surfaces(kind)
	if _data.get("scenery_objects", []).any(func(row): return row[2] == "swing"):
		B3.swing_surfaces()  # instantiate/merge once before any chunk worker reads the cache
	if _data.get("scenery_objects", []).any(func(row): return row[2] == "slide"):
		B3.prop_model_surfaces("slide")
	if _data.get("scenery_objects", []).any(func(row): return row[2] == "spring_rider"):
		B3.prop_model_surfaces("spring_rider")
	if _data.get("scenery_objects", []).any(func(row): return row[2] == "climbing_frame"):
		B3.prop_model_surfaces("climbing_frame")
	if _data.get("scenery_objects", []).any(func(row): return row[2] == "seesaw"):
		B3.prop_model_surfaces("seesaw")
	for kind: String in ["caravan_with_car", "caravan", "tent", "camper_van", "picnic_table"]:
		if _data.get("scenery_objects", []).any(func(row): return row[2] == kind):
			B3.prop_model_surfaces(kind)
	var started := Time.get_ticks_usec()
	var buildings: Array = _data.get("buildings", [])
	var sites: Array = _data.get("construction_fences", [])  # each gets a tower crane in 3D
	var styles: Array = _data.get("building_styles", [])
	var origin := _origin
	var landmarks: Array = []  # their 3D shapes join the building mesh
	for obj in _data.get("scenery_objects", []):
		if obj[2] == "landmark":
			landmarks.append([MapMath.point(origin, obj[0], obj[1]), float(obj[3]), obj[4]])
	var ground := {}
	var roads: Array = []
	for road in _data.get("roads", []):
		if int(road.get("layer", 0)) == 0:
			var color: Color = Detail._rgb(road["color"]) if road.has("color") else (Color(0.33, 0.33, 0.35) if road.get("drivable", false) else Color(0.55, 0.52, 0.45))
			var center = road.get("center")  # [r, g, b, 2 solid / dashed]
			roads.append([_points(road["points"]), maxf(0.3, float(road.get("half_width_m", 1.5))), color, int(road.get("rank", 0)),
				Detail._rgb(center) if center != null else null, center != null and int(center[3]) == 2,
				int(road.get("surface_texture", 0)), road.get("drivable", false)])
	var islands: Array = []
	for island in _data.get("traffic_islands", []):
		islands.append([_points(island[2]), seasonal_color(Detail._rgb(island[0]), _season) if int(island[1]) > 0 else Detail._rgb(island[0])])
	var curbs: Array = []
	for curb in _data.get("curbs", []):
		curbs.append(_points(curb))
	var stripes: Array = []  # zebra crossings (Detail.draw_road_features): 0.5 m stripes, 0.9 m apart
	for c in _data.get("crossings", []):
		var at := MapMath.point(_origin, c[0], c[1])
		var along := Vector2(cos(c[2]), -sin(c[2]))
		var across := Vector2(-along.y, along.x)
		var count := maxi(3, int(float(c[3]) / 0.9))
		for i in count:
			var centre: Vector2 = at + across * (-(count - 1) * 0.9 / 2.0 + i * 0.9)
			stripes.append([centre - along * float(c[4]) / 2.0, centre + along * float(c[4]) / 2.0])
	var bumps: Array = ground_bumps
	var puddles: Array = []  # [centre, radius, rim shape, reveal wetness]: the road shader grows them with the weather
	for spot in _puddle_spots:
		if int(spot.get("z", 1)) == 1:
			puddles.append([spot["at"], float(spot["radius"]), spot["shape"], float(spot["reveal"])])
	var areas: Array = []  # [polygon, colour, water], drawn in this order (the 2D layers')
	for area in _data.get("landuse", []):
		var color := Detail._rgb(area[0])
		if int(area[1]) > 0:
			color = seasonal_color(color, _season)
		areas.append([_points(area[2]), color, false])
	for space in _data.get("parking", []):
		areas.append([_points(space), Color8(72, 75, 74), false])
	for water in _data.get("waters", []):
		areas.append([_points(water), water_color(Color(0.20, 0.26, 0.29)), water_ice() < 0.5])
	var bridges: Array = []  # step 5: the decks
	for road in _data.get("roads", []):
		if int(road.get("layer", 0)) > 0:
			var center = road.get("center")
			bridges.append([_points(road["points"]), maxf(0.3, float(road.get("half_width_m", 1.5))),
				Detail._rgb(road["color"]) if road.has("color") else Color(0.33, 0.33, 0.35), int(road.get("layer", 1)), int(road.get("rank", 0)),
				Detail._rgb(center) if center != null else null, center != null and int(center[3]) == 2])
	var guardrails: Array = []
	for r in _data.get("guardrails", []):  # bridge guardrails carry no layer: the common first one
		guardrails.append([MapMath.point(_origin, r[0], r[1]), MapMath.point(_origin, r[2], r[3]), 1])
	var canopies: Array = []
	for index in _data.get("canopies", []).size():
		canopies.append([_points(_data["canopies"][index]), Detail.canopy_height(self, index)])
	var shelters: Array = []
	for stop in _data.get("bus_stops", []):
		for key in ["shelter", "bench"]:
			if stop.get(key) != null:
				shelters.append([_points(stop[key]), key])
	var pumps: Array = []
	for station in _data.get("fuel_stations", []):
		var at := MapMath.point(_origin, station["x"], station["y"])
		var along := Vector2(cos(station["angle"]), -sin(station["angle"]))
		for offset: float in ([-0.85, 0.85] if station["is_area"] else [0.0]):
			pumps.append([at + along * offset, along])
	ground = {"rect": _bounds_rect, "roads": roads, "areas": areas, "islands": islands, "curbs": curbs, "stripes": stripes,
		"level_roads": _data.get("level_roads", []).map(func(road): return [road[0], _points(road[1]), maxf(0.3, float(road[2])), Detail._rgb(road[3])]),
		"bumps": bumps, "puddles": puddles, "bridges": bridges, "bridge_ends": bridge_ends, "bridge_ramps": bridge_ramps, "guardrails": guardrails, "ground_heights": ground_heights,
		"rail_decks": _data.get("rail_decks", []).map(func(d): return _points(d)), "piers": _data.get("piers", []).map(func(d): return _points(d)),
		"rail_tracks": _data.get("rail_bridges", []).map(func(d): return _points(d)), "rail_bridge_ends": rail_bridge_ends, "rail_bridge_tops": rail_bridge_tops, "rail_columns": rail_columns,
		"canopies": canopies, "site_fences": _data.get("construction_fences", []).map(func(d): return _points(d)),
		"shelters": shelters, "pumps": pumps,
		"props": _data.get("scenery_objects", []).filter(func(o): return B3.PROPS.has(str(o[2]))).map(
			func(o): return [MapMath.point(_origin, o[0], o[1]), float(o[3]), str(o[2])] + ([float(o[4])] if (o[2] == "camper_van" or B3.GAP_KINDS.has(o[2])) and o.size() > 4 else [B3.PROPS["bench"][0], int(o[4])] if o[2] == "bench" and o.size() > 4 else [])),
		"power_lines": _data.get("power_lines", []).map(func(line): return _points(line)),
		"rail_lines": _data.get("railways", []).map(func(line): return _points(line)),
		"shore_foam": _data.get("shore_waves", []).map(func(band): return [band["points"], float(band["distance"]) / SHALLOW_WATER_M]) \
			if _season[0] < 1.0 else [],
		"site_details": _site_detail_rows(), "snow": float(_season[0]),
		"attractions": _data.get("attractions", []).map(func(ride): return [str(ride[0]), PackedVector2Array(ride[1].map(func(p): return MapMath.point(_origin, p[0], p[1])))]),
		"nets": _data.get("volleyball_courts", []).map(func(court):
			var frame := Detail.RinkFrame.new(self, court, float(court[3]), float(court[4]))
			return [frame.at(0, -.47), frame.at(0, .47)]),
		"bus_bays": _data.get("bus_stops", []).map(func(stop): return [_points(stop["bay"]), Detail._rgb(stop["color"]) if stop.has("color") else Color8(82, 82, 78)])}
	Perf.add("chunk_ground_dict", Time.get_ticks_usec() - started)
	if not (buildings.is_empty() and sites.is_empty() and landmarks.is_empty() and ground.is_empty()):
		if not build_async:
			_meshes_ready(_build_3d_timed(buildings, styles, origin, sites, landmarks, ground))
		else:
			_mesh_build += 1
			var build_id := _mesh_build
			var self_ref: WeakRef = weakref(self)
			var dead := _dead
			_building_task = WorkerThreadPool.add_task(func():
				if dead[0] or quitting: return
				var arrays := _build_3d_timed(buildings, styles, origin, sites, landmarks, ground)
				var chunk: Variant = self_ref.get_ref()  # freed meanwhile: nothing to publish
				if chunk != null: chunk._queue_meshes.call_deferred(arrays, build_id))
		return
## The buildings of the chunk this one replaces (a resend after the map
## grew) stay until this chunk's own are built on the worker, so they don't
## blink; with nothing to build, they go at once.
func keep_until_built(nodes: Array) -> void:
	stale_buildings.append_array(nodes)
	if _building_task < 0:
		drop_stale_buildings()


func drop_stale_buildings() -> void:
	for node in stale_buildings:
		if is_instance_valid(node):
			node.free()
	stale_buildings = []


static var build_async := true  # tests build in place
static var language := "en"  # unnamed fuel stations' board (main._apply_language)
static var forest_canopy := true  # off (graphics setting): forests keep their flat fill, no crowns - for software rendering
var meshes_3d: Array = []  # buildings_3d.meshes, added to MapLayer's 3D building layer


func set_shop_lights(rows: Array) -> void:
	_data["_shop_lights"] = rows
	var styles: Array = _data.get("building_styles", []).duplicate(true)
	var changed := false
	for row in rows:
		var index := int(row[0])
		if index < 0 or index >= styles.size():
			continue
		var style: Array = styles[index]
		var status := clampi(int(row[1]), -1, 1)
		if (int(style[8]) if style.size() > 8 else -1) == status:
			continue
		while style.size() < 9:
			style.append(0)  # index 7 is the existing arena/glasshouse flag
		style[8] = status
		changed = true
	if not changed:
		return
	_data["building_styles"] = styles
	stale_buildings.append_array(meshes_3d)
	meshes_3d = []
	_build_world()


static func _build_3d_timed(buildings: Array, styles: Array, origin: Vector2, sites: Array = [], landmarks: Array = [], ground := {}) -> Dictionary:
	var started := Time.get_ticks_usec()
	var arrays := B3.build(buildings, styles, origin, sites, landmarks, ground)
	arrays["build_usec"] = Time.get_ticks_usec() - started
	return arrays


## --outdoor-3d: the chunk's road snow on its road mesh, as the 2D roads
## show it - the chunk's cover, the ploughed lanes as capsules of radius
## PLOUGH_RADIUS_M with a PLOUGH_FEATHER_M linear edge centred 0.25 m outside - one R8 texel a metre
## (at most 512 x 512) in its own road material copy (road.gdshader's
## snow_cells). PLOUGH_SEGMENTS_PER_FRAME lanes a frame; the rest wait a frame.
func _road_snow_3d() -> void:
	var materials: Array[ShaderMaterial] = []
	for node in meshes_3d:
		if not node is MeshInstance3D or not node.material_override is ShaderMaterial:
			continue
		var material: ShaderMaterial = node.material_override
		if material == B3._shared.get("road"):
			material = B3.road_material_copy()
			node.material_override = material
		elif not material.has_meta("snow_cells"):
			continue
		material.set_meta("snow_cells", true)
		materials.append(material)
	if materials.is_empty():
		return
	_snow_mask_build += 1
	var build := _snow_mask_build
	var low := Vector2i(floori(_bounds_rect.position.x + _origin.x), floori(_origin.y - _bounds_rect.end.y))
	var high := Vector2i(floori(_bounds_rect.end.x + _origin.x), floori(_origin.y - _bounds_rect.position.y))
	var size := (high - low + Vector2i.ONE).clampi(1, 512)  # 500 m chunks (map_chunks.CHUNK_SIZE_M)
	var paths := _plowed_cover.duplicate()
	# A plough moving on only grows the newest lane: paint just that onto the mask (a capsule
	# grown along its own line covers the old one); anything else repaints from scratch.
	var done := _snow_mask_paths.size()
	var start := 0
	if _snow_mask != null and _snow_mask_cover == _snow_cover and done > 0 and done <= paths.size() \
			and paths.slice(0, done - 1) == _snow_mask_paths.slice(0, done - 1) \
			and paths[done - 1][0] == _snow_mask_paths[done - 1][0] and paths[done - 1][2] == _snow_mask_paths[done - 1][2]:
		start = done - 1
	else:
		_snow_mask = Image.create(size.x, size.y, false, Image.FORMAT_R8)
		_snow_mask.fill(Color(_snow_cover, 0, 0))
		_snow_mask_cover = _snow_cover
	var edge := PLOUGH_RADIUS_M + 0.25 - PLOUGH_FEATHER_M * 0.5
	var reach := edge + PLOUGH_FEATHER_M
	for i in range(start, paths.size()):
		if i > start and (i - start) % PLOUGH_SEGMENTS_PER_FRAME == 0 and is_inside_tree():
			_upload_snow_mask(materials, low, size)
			await get_tree().process_frame
			if build != _snow_mask_build:
				return
		var a: Vector2 = paths[i][0] - Vector2(low)
		var b: Vector2 = paths[i][1] - Vector2(low)
		var cover: float = paths[i][2]
		var from := Vector2i((a.min(b) - Vector2.ONE * reach).floor()).maxi(0)
		var to := Vector2i((a.max(b) + Vector2.ONE * reach).ceil()).min(size - Vector2i.ONE)
		for y in range(from.y, to.y + 1):
			for x in range(from.x, to.x + 1):
				var p := Vector2(x + 0.5, y + 0.5)
				var t := clampf((p.distance_to(Geometry2D.get_closest_point_to_segment(p, a, b)) - edge) / PLOUGH_FEATHER_M, 0.0, 1.0)
				var value := lerpf(cover, _snow_cover, t)
				if value < _snow_mask.get_pixel(x, y).r:
					_snow_mask.set_pixel(x, y, Color(value, 0, 0))
		_snow_mask_paths = paths.slice(0, i + 1)
	_snow_mask_paths = paths
	_upload_snow_mask(materials, low, size)


func _upload_snow_mask(materials: Array[ShaderMaterial], low: Vector2i, size: Vector2i) -> void:
	var texture := ImageTexture.create_from_image(_snow_mask)
	for material in materials:
		material.set_shader_parameter("snow_cells", texture)
		material.set_shader_parameter("cell_map", Vector4(_origin.x - low.x, _origin.y - low.y, size.x, size.y))


# Worker results wait here instead of all running in one deferred flush: main
# applies them under its chunk budget (drain_ready_meshes), one surface per
# step, at least one step per frame.
static var ready_meshes: Array = []  # [chunk, arrays, build id, steps left, instances built]
var _mesh_build := 0  # the newest async 3D build: an older one's arrays are dropped


func _queue_meshes(arrays: Dictionary, build_id := -1) -> void:
	if _dead[0]: return
	ready_meshes.append([self, arrays, _mesh_build if build_id < 0 else build_id, null, []])


## Remove a chunk's queued work (it is being freed), with any surfaces built so far.
static func drop_queued(chunk) -> void:
	chunk._forest_build += 1  # an unloaded chunk cannot publish a pending camera-cell result
	ready_refreshes = ready_refreshes.filter(func(ref): return ref.get_ref() != chunk)
	chunk._dynamic_updates.clear()
	chunk._initial_dynamic_updates.clear()
	for entry in ready_meshes.filter(func(e): return e[0] == chunk):
		_free_nodes(entry[4])
	ready_meshes = ready_meshes.filter(func(e): return e[0] != chunk)


static func _free_nodes(nodes: Array) -> void:
	for node in nodes:
		if is_instance_valid(node):
			node.free()


## The build in progress first (its surfaces are half built), then the chunk nearest the camera.
static func _sort_ready_meshes() -> void:
	if ready_meshes.size() < 2: return
	var keyed: Array = []
	for i in ready_meshes.size():
		var entry: Array = ready_meshes[i]
		var near: float = -1.0 if entry[3] != null else (entry[0]._bounds_rect.get_center().distance_squared_to(entry[0]._building_view) if is_instance_valid(entry[0]) else -1.0)
		keyed.append([near, i])
	keyed.sort()  # arrays compare element-wise: distance, then arrival order
	ready_meshes = keyed.map(func(k): return ready_meshes[k[1]])


static func drain_ready_meshes(budget_usec: int) -> int:
	var started := Time.get_ticks_usec()
	var spent := 0
	while not ready_refreshes.is_empty() and (spent == 0 or spent < budget_usec):
		var ref: WeakRef = ready_refreshes.pop_front()
		var chunk = ref.get_ref()
		if chunk != null and not chunk.is_queued_for_deletion() and not chunk._dynamic_updates.is_empty():
			var kind: String = chunk._dynamic_updates.keys()[0]
			chunk._dynamic_updates.erase(kind)
			chunk._refresh_dynamic(kind)
			chunk._initial_dynamic_updates.erase(kind)
			if not chunk._dynamic_updates.is_empty():
				ready_refreshes.append(ref)
		spent = Time.get_ticks_usec() - started
	_sort_ready_meshes()
	while not ready_meshes.is_empty() and (spent == 0 or spent < budget_usec):
		var step_started := Time.get_ticks_usec()
		var entry: Array = ready_meshes[0]
		if not is_instance_valid(entry[0]) or entry[2] != entry[0]._mesh_build:
			ready_meshes.pop_front()
			_free_nodes(entry[4])
		elif entry[3] == null:
			entry[3] = B3.mesh_steps(entry[1])
			Perf.add("chunk_mesh_steps", Time.get_ticks_usec() - step_started)
		elif not entry[3].is_empty():
			entry[4].append_array(entry[3].pop_front().call())
			Perf.add("chunk_mesh_surface", Time.get_ticks_usec() - step_started)
		else:
			ready_meshes.pop_front()
			entry[0]._meshes_done(entry[1], entry[4])
		spent = Time.get_ticks_usec() - started
	return spent


func _meshes_ready(arrays: Dictionary) -> void:
	_meshes_done(arrays, B3.meshes(arrays))


func _meshes_done(arrays: Dictionary, instances: Array) -> void:
	var started := Time.get_ticks_usec()
	if _building_task >= 0:
		_lamp_orphans.append(_building_task)  # finishing: reaped without blocking
		_building_task = -1
	Perf.add("chunk_build_worker", arrays.get("build_usec", 0))
	meshes_3d = instances
	var snow_started := Time.get_ticks_usec()
	_road_snow_3d()
	Perf.add("chunk_road_snow", Time.get_ticks_usec() - snow_started)  # up to its first yield
	_volumes = {"stats": arrays["stats"]}  # the vertices live in the meshes
	if is_inside_tree():
		get_parent().add_building_meshes(self)
	drop_stale_buildings()
	Perf.add("chunk_meshes_main", Time.get_ticks_usec() - started)  # attaching the built surfaces


var _building_task := -1


func set_building_view(view_centre: Vector2) -> void:
	_building_view = view_centre
	_set_forest_view(view_centre)


## The buildings' triangles go to the renderer, which keeps its own copy:
## ours is dropped after the draw (half the memory), rebuilt - identically -
## should the node ever be redrawn. The hulls (headlights) stay.
## Night windows: from
## darkness 0.25, fading in to 165/255 by 0.5 - a modulate, never a redraw.
static func _triangles_colored(node: Node2D, points: PackedVector2Array, indices: PackedInt32Array, colors: PackedColorArray) -> void:
	if not indices.is_empty():
		RenderingServer.canvas_item_add_triangle_array(node.get_canvas_item(), indices, points, colors)


## Which speed camera flashes (state speed_camera_flash, or null): this
## chunk redraws its cameras only if that changes for one of them.
func set_flash(index) -> bool:
	if index == _flash or _data.get("speed_cameras", []).is_empty():
		return false
	_flash = index
	_queue_dynamic("signs")
	return true


## Street lights shine at night only (darkness > 0.25):
## shown or hidden, never redrawn for it.
func fields_frozen() -> bool:
	return bool(_fields_frozen) if _fields_frozen != null else float(_season[0]) >= Detail.FIELDS_FROZEN_WINTER_WEIGHT


## Lakes are ice when the server's modelled ice holds a car; old servers:
## with snow cover or, snowless, in thermal winter like the fields.
func water_ice() -> float:
	if _lake_ice != null:
		return 1.0 if _lake_ice else 0.0
	return maxf(clampf(_season[0], 0.0, 1.0), 1.0 if fields_frozen() else 0.0)


## Open water's colour, lerped to ice by water_ice().
func water_color(open: Color) -> Color:
	return open.lerp(Color8(232, 240, 244), water_ice())


func set_lake_ice(holds: bool) -> void:
	if _lake_ice == holds:
		return
	_lake_ice = holds
	for node in _season_layers:
		node.queue_redraw()
	_refresh_3d_ground()


func set_fields_frozen(frozen: bool) -> void:
	if _fields_frozen == frozen:
		return
	_fields_frozen = frozen
	for node in _season_layers:
		node.queue_redraw()
	_refresh_3d_ground()


func set_trees_leafless(leafless: bool) -> void:
	if _trees_leafless == leafless:
		return
	_trees_leafless = leafless
	_queue_dynamic("trees")
	for node in _season_layers:
		node.queue_redraw()
	_refresh_3d_ground()


## The season's weights (state calendar.season): water, trees and their
## colours follow (water freezes to ice). They change about once a game day, not with the clock.
func set_season(weights: Array) -> bool:
	if weights == _season or weights.size() != 4:
		return false
	_season = weights
	_queue_dynamic("trees")
	_queue_dynamic("railings")
	for node in _season_layers:
		node.queue_redraw()
	_refresh_3d_ground()
	return true


## A summer colour through the season's palettes, by weight.
static func seasonal_color(summer: Color, weights: Array) -> Color:
	var c := [summer.r8, summer.g8, summer.b8]
	var winter := Color8(mini(245, 218 + c[0] / 10), mini(245, 218 + c[1] / 10), mini(245, 218 + c[2] / 10))
	var spring := Color8(mini(255, int(c[0] * 0.82 + 62)), mini(255, int(c[1] * 0.82 + 62)), mini(255, int(c[2] * 0.82 + 62)))
	var autumn := Color8(mini(210, int(c[0] * 1.35 + 38)), mini(170, int(c[1] * 0.92 + 24)), mini(105, int(c[2] * 0.55 + 18)))
	var palettes := [winter, spring, summer, autumn]
	var out := [0.0, 0.0, 0.0]
	for i in 4:
		out[0] += palettes[i].r8 * weights[i]
		out[1] += palettes[i].g8 * weights[i]
		out[2] += palettes[i].b8 * weights[i]
	return Color8(clampi(roundi(out[0]), 0, 255), clampi(roundi(out[1]), 0, 255), clampi(roundi(out[2]), 0, 255))


## How the state names a static obstacle: its position at 0.1 m, as both
## the chunks and the state round it.
static func obstacle_key(x: float, y: float) -> String:
	return "%.1f,%.1f" % [x, y]


func _px(pixels: float) -> float:
	return pixels / _px_per_m


func _points(line) -> PackedVector2Array:
	return _to_points(line, _origin)


static func _to_points(line, origin: Vector2) -> PackedVector2Array:
	if typeof(line) == TYPE_PACKED_VECTOR2_ARRAY:  # already converted (_compact)
		return line
	var points := PackedVector2Array()
	for point in line:
		points.append(MapMath.point(origin, point[0], point[1]))
	return points


## Position-seeded plates keep their places when neighbouring chunks load or unload.
static func spring_ice_floes(polygon: PackedVector2Array, origin: Vector2, chance := 0.34) -> Array:
	if polygon.size() < 3:
		return []
	var world_rect := _rect(polygon)
	world_rect.position = Vector2(origin.x + world_rect.position.x, origin.y - world_rect.end.y)
	var floes: Array = []
	var rng := RandomNumberGenerator.new()
	for grid_y in range(floori(world_rect.position.y / SPRING_ICE_SPACING_M), ceili(world_rect.end.y / SPRING_ICE_SPACING_M)):
		for grid_x in range(floori(world_rect.position.x / SPRING_ICE_SPACING_M), ceili(world_rect.end.x / SPRING_ICE_SPACING_M)):
			rng.seed = hash(Vector2i(grid_x, grid_y))
			if rng.randf() >= chance:
				continue
			var world := Vector2(grid_x + rng.randf_range(0.15, 0.85), grid_y + rng.randf_range(0.15, 0.85)) * SPRING_ICE_SPACING_M
			var at := MapMath.point(origin, world.x, world.y)
			if Geometry2D.is_point_in_polygon(at, polygon):
				floes.append({"at": at, "rx": rng.randf_range(1.3, 3.2), "ry": rng.randf_range(0.7, 1.8),
					"angle": rng.randf_range(0.0, TAU), "color": SPRING_ICE_COLORS[rng.randi_range(0, SPRING_ICE_COLORS.size() - 1)]})
	return floes


static func water_ripple_spots(waters: Array, origin: Vector2) -> Array:
	var spots: Array = []
	for water in waters:
		for floe in spring_ice_floes(water, origin, 1.0):
			spots.append({"at": floe["at"], "radius": floe["rx"], "reveal": 0.0, "phase": floe["angle"] / TAU})
	return spots


# Bake visibility once per chunk; crowns cover vehicles, with roads and clearings cut out.
static func forest_mask(data: Dictionary, bounds_rect: Rect2, origin: Vector2) -> Image:
	var image := Image.create(maxi(1, ceili(bounds_rect.size.x)), maxi(1, ceili(bounds_rect.size.y)), false, Image.FORMAT_RGB8)
	image.fill(Color.BLACK)
	for area in data.get("landuse", []):
		var kind := canopy_kind(area)
		_mask_polygon(image, bounds_rect, _to_points(area[2], origin), [Color.RED, Color.GREEN, Color.BLUE][kind] if kind >= 0 else Color.BLACK)
	for key in ["waters", "buildings", "parking"]:
		for polygon in data.get(key, []):
			_mask_polygon(image, bounds_rect, _to_points(polygon, origin), Color.BLACK)
	for road in data.get("roads", []):
		for polygon in Geometry2D.offset_polyline(_to_points(road["points"], origin), float(road.get("half_width_m", 1.5)) + 2.0, Geometry2D.JOIN_ROUND, Geometry2D.END_ROUND):
			_mask_polygon(image, bounds_rect, polygon, Color.BLACK)
	for railway in data.get("railways", []):
		for polygon in Geometry2D.offset_polyline(_to_points(railway, origin), 4.0):
			_mask_polygon(image, bounds_rect, polygon, Color.BLACK)
	return image


static func _mask_polygon(image: Image, bounds_rect: Rect2, polygon: PackedVector2Array, color: Color) -> void:
	if polygon.size() < 3:
		return
	var low := image.get_height()
	var high := 0
	for point in polygon:
		low = mini(low, floori(point.y - bounds_rect.position.y))
		high = maxi(high, ceili(point.y - bounds_rect.position.y))
	for row in range(maxi(0, low), mini(image.get_height(), high)):
		var y := bounds_rect.position.y + row + 0.5
		var crossings: Array[float] = []
		var previous := polygon[-1]
		for point in polygon:
			if (point.y > y) != (previous.y > y):
				crossings.append(point.x + (y - point.y) * (previous.x - point.x) / (previous.y - point.y) - bounds_rect.position.x)
			previous = point
		crossings.sort()
		for i in range(0, crossings.size() - 1, 2):
			var start := clampi(ceili(crossings[i] - 0.5), 0, image.get_width())
			var end := clampi(ceili(crossings[i + 1] - 0.5), 0, image.get_width())
			if end > start:
				image.fill_rect(Rect2i(start, row, end - start, 1), color)


## Chunk preparation runs on the parsing worker; snowfall never resamples roads.
static func _road_snow_segments(points: PackedVector2Array, origin: Vector2) -> Dictionary:
	var segments := {}
	for i in range(points.size() - 1):
		var start := points[i]
		var end := points[i + 1]
		var steps := maxi(1, ceili(start.distance_to(end) / 2.0))
		for j in steps:
			var a := start.lerp(end, float(j) / steps)
			var b := start.lerp(end, float(j + 1) / steps)
			var world := origin + Vector2((a.x + b.x) * 0.5, -(a.y + b.y) * 0.5)
			var cell := Vector2i(floori(world.x / 10.0), floori(world.y / 10.0))
			if not segments.has(cell):
				segments[cell] = PackedVector2Array()
			segments[cell].append(a)
			segments[cell].append(b)
	return segments


func set_road_snow(depth: float, paths: Array, redraw := true) -> bool:
	_road_snow = roundf(depth * 10.0) / 10.0
	var cover := _visible_snow_cover(snow_baseline)
	var cleared := []
	var area := _bounds_rect.grow(PLOUGH_RADIUS_M + PLOUGH_FEATHER_M)
	for path in paths:
		var a := Vector2(float(path[0]), float(path[1]))
		var b := Vector2(float(path[2]), float(path[3]))
		if not area.intersects(Rect2(MapMath.point(_origin, a.x, a.y), Vector2.ZERO).expand(MapMath.point(_origin, b.x, b.y)).grow(0.01)):
			continue
		var path_cover := _visible_snow_cover(maxf(snow_baseline, roundf(float(path[4]) * 10.0) / 10.0))
		if path_cover != cover and _near_snow_cells(a, b):
			cleared.append([a, b, path_cover])
	if cover == _snow_cover and cleared == _plowed_cover:
		return false
	_snow_cover = cover
	_plowed_cover = cleared
	if redraw:
		redraw_road_snow()
	return true


## A lane from world a to b crosses a 10 m cell with snow-eligible road.
func _near_snow_cells(a: Vector2, b: Vector2) -> bool:
	var from := ((a.min(b) - Vector2.ONE * 2.0) / 10.0).floor()
	var to := ((a.max(b) + Vector2.ONE * 2.0) / 10.0).floor()
	for x in range(int(from.x), int(to.x) + 1):
		for y in range(int(from.y), int(to.y) + 1):
			if _snow_cells.has(Vector2i(x, y)):
				return true
	return false


func _visible_snow_cover(baseline: float) -> float:
	return roundf(clampf((_road_snow - baseline) / 3.0, 0.0, 1.0) * 30.0) / 30.0


func redraw_road_snow() -> void:
	_road_snow_3d()


## White strokes over drivable roads, tinted by the node's modulate.
const TREE_CROWNS := {
	"spruce": [Color8(14, 45, 20), Color8(18, 52, 24), Color8(24, 61, 30)],
	"pine": [Color8(38, 72, 27), Color8(45, 82, 30), Color8(53, 91, 35)],
	"birch": [Color8(25, 78, 29), Color8(34, 101, 35), Color8(48, 119, 42), Color8(63, 112, 34)],
}


## A tree's look from its kind and variation: crown colour and radius in metres, trunk colour.
static func tree_style(kind: String, variation: float) -> Dictionary:
	var palette: Array = TREE_CROWNS.get(kind, TREE_CROWNS["birch"])
	var size := 0.72 + variation * 0.62
	var trunk := Color8(222, 218, 206)
	if kind == "pine":
		trunk = Color8(112 + int(20 * variation), 70 + int(14 * variation), 36)
	elif kind != "birch":
		trunk = Color8(78 + int(22 * variation), 52 + int(18 * variation), 27)
	return {"crown": palette[mini(palette.size() - 1, int(variation * palette.size()))],
		"radius": (1.9 if kind == "pine" else 2.2) * size, "trunk": trunk, "trunk_width": 0.7 * size}


## A tree: an irregular crown blob seeded by the
## tree's position (same shape every redraw); a felled tree lies 3.2 m
## along the way it was hit, trunk showing. Then the standing bollards.
## A named landmark's 2D shapes (the server's assets/landmarks.json, whose
## _help lists the shapes): metres from its point, times its scale. Its 3D
## shapes are buildings_3d's, or their footprints here without the 3D layer.
## The decorative scenery objects, in metres with minimum pixel sizes.
const PLAY_COLOURS := [Color8(214, 58, 46), Color8(245, 190, 40), Color8(46, 112, 196), Color8(62, 158, 76)]
const PLAY_STEEL := Color8(70, 76, 82)
const PLAY_WOOD := Color8(150, 104, 60)
const PLAY_SHADOW := Color8(25, 30, 28, 90)


## One piece of playground equipment seen from above, about real size in
## metres, along +x (the playground's long edge).
## Railings: hedges and walls solid, fences and
## railings dashed (0.8 m on, 0.4 m off).
## One fence line: [the dark rail, light slats, a post every other slat] as line pairs.
static func fence_lines(points: PackedVector2Array) -> Array:
	var rails := PackedVector2Array()
	var slats := PackedVector2Array()
	var posts := PackedVector2Array()
	for i in points.size() - 1:
		rails.append_array(PackedVector2Array([points[i], points[i + 1]]))
	var pieces := dashes(points, 0.8, 0.4)
	for i in pieces.size():
		var dash: Array = pieces[i]
		slats.append_array(PackedVector2Array([dash[0], dash[1]]))
		if i % 2 == 0:
			var side: Vector2 = (dash[1] - dash[0]).normalized().orthogonal() * 0.25
			posts.append_array(PackedVector2Array([dash[0] - side, dash[0] + side]))
	return [rails, slats, posts]


## Batch each stroke style: a city has thousands of fences.
## --outdoor-3d: this chunk's trees (as the 2D crowns: seasonal colour, a
## leafless birch's bare crown, a felled one lying) and standing bollards as
## buildings_3d instances, rebuilt when the layer would redraw.
func _tree_row(kind: String, variation: float, weights: Array = [], leafless := -1) -> Array:
	return _tree_row_of(kind, variation, _season if weights.is_empty() else weights, _trees_leafless if leafless < 0 else bool(leafless))


static func _tree_row_of(kind: String, variation: float, season: Array, bare: bool) -> Array:
	var style := tree_style(kind, variation)
	var crown: Color = style["crown"]
	var radius: float = style["radius"]
	if kind == "pine" or kind == "spruce":
		crown = crown.lerp(Color8(226, 234, 238), clampf(season[0], 0.0, 1.0))
	elif bare and kind == "birch":
		crown = Color8(91, 70, 48).lerp(Color8(226, 234, 238), 0.6 * clampf(season[0], 0.0, 1.0))
		radius *= 0.6
	else:
		crown = seasonal_color(crown, season)
	return [Vector2.ZERO, kind, radius, crown, style["trunk"], NAN, bare and kind == "birch"]


func _trees_3d() -> void:
	var rows: Array = []
	for tree in _data.get("trees", []):
		var row := _tree_row(str(tree[2]), float(tree[3]))
		var key := obstacle_key(tree[0], tree[1])
		row[0] = MapMath.point(_origin, tree[0], tree[1])
		row[5] = float(_fallen[key]) if _fallen.has(key) else NAN
		rows.append(row)
	_request_forest()
	for obj in _data.get("scenery_objects", []):
		if obj[2] == "shrub":
			rows.append([MapMath.point(_origin, obj[0], obj[1]), "shrub", 0.6, seasonal_color(Color8(52, 96, 44), _season), Color.BLACK, NAN])
	var bollards := PackedVector2Array()
	for post in _data.get("bollards", []):
		if not _knocked.has(obstacle_key(post[0], post[1])):
			bollards.append(MapMath.point(_origin, post[0], post[1]))
	_set_dynamic_3d("trees", B3.trees_node(rows, bollards, ground_heights))


## --outdoor-3d: biergarten tables and graves (Detail.site_detail_positions) for the 3D props.
func _site_detail_rows() -> Array:
	var rows: Array = []
	var areas: Array = _data.get("landuse", [])
	for index in areas.size():
		var area = areas[index]
		if area.size() <= 3:
			continue
		if not _site_details.has(index):
			_site_details[index] = Detail.site_detail_positions(_points(area[2]), str(area[3]), _origin)
		for at in _site_details[index]:
			rows.append([at, str(area[3])])
	return rows


## --outdoor-3d: the season, frozen fields or leafless trees changed - the
## chunk's 3D ground is built again (its landuse colours, ice, foam), the old
## meshes kept until the new ones are ready, and its markings drawn again.
func _refresh_3d_ground() -> void:
	if false or not is_inside_tree():
		return
	stale_buildings.append_array(meshes_3d)
	meshes_3d = []
	_build_world()
	if _marking_view != null:
		_marking_view.render_target_update_mode = SubViewport.UPDATE_ONCE


## --outdoor-3d: the courts' and rinks' markings, drawn once into a texture
## over their bounding box (up to 10 px a metre, at most 2048 px) and laid
## on the 3D ground between the landuse and the roads.
var _marking_view: SubViewport = null


## The courts' marking plane: on the draped ground (the highest of its corners and centre) like the
## landuse layers it lies on; flat ground keeps the old height.
static func marking_height(grid: Dictionary, box: Rect2) -> float:
	var h: float = B3.AREAS_TOP_M + 0.001
	if grid.is_empty():
		return h
	var top := -INF
	for at in [box.get_center(), box.position, box.end, Vector2(box.position.x, box.end.y), Vector2(box.end.x, box.position.y)]:
		top = maxf(top, B3.terrain_mesh_height(grid, at))
	return B3.road_lift(h) + top


func _marking_root() -> Node2D:
	if _marking_view != null:
		return _marking_view.get_child(0)
	var box := Rect2()
	for key in ["volleyball_courts", "tennis_courts", "soccer_pitches", "rinks"]:
		for court in _data.get(key, []):
			var centre := MapMath.point(_origin, court[0], court[1])
			var reach := 0.5 * Vector2(float(court[3]), float(court[4])).length() + 3.0
			var court_box := Rect2(centre - Vector2(reach, reach), Vector2(reach, reach) * 2.0)
			box = court_box if box.size == Vector2.ZERO else box.merge(court_box)
	var px_per_m := minf(10.0, 2048.0 / maxf(maxf(box.size.x, box.size.y), 1.0))
	_marking_view = SubViewport.new()
	_marking_view.transparent_bg = true
	_marking_view.size = Vector2i((box.size * px_per_m).ceil()).max(Vector2i.ONE)
	_marking_view.render_target_update_mode = SubViewport.UPDATE_ONCE
	_marking_view.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_LINEAR
	var root := Node2D.new()
	root.transform = Transform2D(0.0, Vector2(px_per_m, px_per_m), 0.0, -box.position * px_per_m)
	_marking_view.add_child(root)
	add_child(_marking_view)
	var plane := MeshInstance3D.new()
	var quad := PlaneMesh.new()
	quad.size = box.size
	plane.mesh = quad
	var material := StandardMaterial3D.new()
	material.albedo_texture = _marking_view.get_texture()
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.roughness = 0.9
	plane.material_override = material
	plane.layers = B3.LAYER_BUILDINGS
	plane.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	plane.position = B3.to_3d(box.get_center(), marking_height(ground_heights, box))
	_set_dynamic_3d.call_deferred("markings", plane)
	return root


## Step 6: this chunk's working street lamps' posts (a knocked-down one goes).
func _lamps_3d() -> void:
	if _dead[0] or quitting: return
	var rows: Array = []
	var lights: Array = _data.get("street_lights", [])
	for i in street_lights.size():
		if not _broken.has(i) and i < lights.size():
			rows.append([street_lights[i], Vector2(cos(float(lights[i][2])), -sin(float(lights[i][2])))])
	if not build_async:
		_set_dynamic_3d("lamps", B3.lamp_posts_node(rows, ground_heights))
		return
	B3.street_light_mesh()  # prepare shared resources before the worker
	# Workers calculate placements; the main thread uploads one instance batch.
	_lamp_build += 1
	var build_id := _lamp_build
	_reap_lamps(_lamp_tasks)
	_reap_lamps(_lamp_orphans)
	var self_ref: WeakRef = weakref(self)
	var hook: Callable = lamp_arrays_hook
	var dead := _dead
	_lamp_task = WorkerThreadPool.add_task(func():
		if dead[0] or quitting: return
		var arrays: Dictionary = hook.call(rows, ground_heights) if hook.is_valid() else B3.lamp_posts_arrays(rows, ground_heights)
		var chunk: Variant = self_ref.get_ref()  # freed meanwhile: nothing to publish
		if chunk != null: chunk._lamps_ready.call_deferred(arrays, build_id))
	_lamp_tasks.append(_lamp_task)


## Reaps finished tasks without blocking; a running one stays in `ids`.
static func _reap_lamps(ids: Array[int]) -> void:
	for id in ids.duplicate():
		if WorkerThreadPool.is_task_completed(id):
			WorkerThreadPool.wait_for_task_completion(id)  # completed: reaps without blocking
			ids.erase(id)


func _lamps_ready(arrays: Dictionary, build_id: int) -> void:
	_reap_lamps(_lamp_tasks)
	if _dead[0] or build_id != _lamp_build:
		return
	_lamp_task = -1
	var started := Time.get_ticks_usec()
	_set_dynamic_3d("lamps", B3.lamp_posts_from_arrays(arrays))
	Perf.add("chunk_lamps_main", Time.get_ticks_usec() - started)


## Only cell crossings change the GLB subset; far chunks use one stable disabled key.
func _set_forest_view(centre: Vector2) -> void:
	if _forest_rows.is_empty(): return
	var world := Vector2(_origin.x+centre.x,_origin.y-centre.y)
	var cell := Vector2i(floori(world.x/FOREST_KIT_CELL_M),floori(world.y/FOREST_KIT_CELL_M))
	var at := MapMath.point(_origin,(cell.x+.5)*FOREST_KIT_CELL_M,(cell.y+.5)*FOREST_KIT_CELL_M)
	if not _bounds_rect.grow(B3.FOREST_KIT_RADIUS_M).has_point(at):
		cell = Vector2i(2147483646,2147483646)
		at = Vector2.INF
	if cell == _forest_detail_cell: return
	_forest_detail_cell = cell; _forest_detail_at = at
	if is_inside_tree(): _request_forest()


func _request_forest() -> void:
	if _dead[0] or quitting: return
	var look := [_season,_trees_leafless,_forest_detail_cell]
	if _forest_rows.is_empty() or _forest_look == look: return
	_forest_look = [_season.duplicate(),_trees_leafless,_forest_detail_cell]
	_forest_build += 1
	var build_id := _forest_build
	if _forest_task >= 0: _lamp_orphans.append(_forest_task)  # stale result is dropped by build_id
	_reap_lamps(_lamp_orphans)
	B3._tree_mesh("trunk")
	if _forest_detail_at.is_finite():
		for kind: String in ["pine","spruce","birch"]: B3.nature_mesh(kind)
	var season := _season.duplicate()
	var leafless := _trees_leafless
	var detail_at := _forest_detail_at
	var result := {}
	_forest_results[build_id] = result
	var self_ref: WeakRef = weakref(self)
	var rows_in := _forest_rows
	var ground := ground_heights
	var hook: Callable = forest_node_hook
	var dead := _dead
	_forest_task = WorkerThreadPool.add_task(func():
		if dead[0] or quitting: return
		var node: Node3D = hook.call() if hook.is_valid() else _forest_node(rows_in,ground,season,leafless,detail_at)
		result["node"] = node
		var chunk: Variant = self_ref.get_ref()
		if chunk != null: chunk._forest_ready.call_deferred(node,build_id)
		else: node.call_deferred("free"))  # worker thread: no queue_free (needs a SceneTree, not thread-safe)


static func _forest_node(rows_in: Array, ground: Dictionary, season: Array, leafless: bool, detail_at: Vector2) -> Node3D:
	var started := Time.get_ticks_usec()
	var rows := []
	for tree in rows_in:
		var row := _tree_row_of(tree[1],tree[2],season,leafless)
		row[0] = tree[0]
		row[2] *= 1.15 + .35 * tree[2]
		rows.append(row)
	var node := B3.forest_node(rows,ground,detail_at)
	node.set_meta("forest_build_ms",(Time.get_ticks_usec()-started)/1000.0)
	return node


func _forest_ready(node: Node3D, build_id: int) -> void:
	_forest_results.erase(build_id)
	if _dead[0] or build_id != _forest_build or not is_inside_tree():
		node.free()
		return
	_lamp_orphans.append(_forest_task)  # finishing: reaped without blocking
	_forest_task = -1
	forest_ms[1] = node.get_meta("forest_build_ms")
	_set_dynamic_3d("forest",node)


func _set_dynamic_3d(name: String, node: Node3D) -> void:
	if _dynamic_3d.has(name) and is_instance_valid(_dynamic_3d[name]):
		_dynamic_3d[name].queue_free()
	_dynamic_3d.erase(name)
	if node != null and B3.current != null:
		B3.current.add([node])
		_dynamic_3d[name] = node
	elif node != null:
		node.free()


## The 3D rows [kind, points]: what is left of broken hedges and wooden fences, whole ones otherwise.
func railing_rows() -> Array:
	var rows: Array = []
	for railing in _data.get("railings", []):
		var kind := str(railing[0]) if railing[0] in ["hedge", "wall", "boards"] else "fence"
		var parts: Array = _hedge_damage.get(hedge_key(railing), [railing[1]]) if railing[0] in ["hedge", "wood_fence"] else [railing[1]]
		for part in parts:
			rows.append([kind, _points(part)])
	return rows


func _refresh_railings() -> void:
	_set_dynamic_3d("railings", B3.railings_node(railing_rows(), ground_heights))
## Overlapping leafy crowns, shaded at their edges, batched once per chunk.
static func hedge_foliage(segments: PackedVector2Array) -> Array:
	var points := PackedVector2Array()
	var indices := PackedInt32Array()
	var colors := PackedColorArray()
	for i in range(0, segments.size() - 1, 2):
		var a := segments[i]
		var b := segments[i + 1]
		var steps := maxi(1, ceili(a.distance_to(b) / 0.45))
		for j in steps + 1:
			var seed_value := float(i * 19 + j)
			var at := a.lerp(b, float(j) / steps)
			var radius := 0.43 + 0.08 * sin(seed_value * 2.4)
			var base := points.size()
			points.append(at + Vector2(-0.08, -0.10))
			colors.append(Color8(115, 155, 68).lerp(Color8(89, 132, 53), (sin(seed_value * 1.7) + 1.0) * 0.5))
			for k in 8:
				var angle := TAU * k / 8.0
				var reach := radius * (1.0 + 0.13 * sin(seed_value + k * 2.7))
				points.append(at + Vector2(cos(angle), sin(angle)) * reach)
				colors.append(Color8(48, 85, 35).lerp(Color8(73, 112, 42), (sin(angle - 2.0) + 1.0) * 0.5))
				indices.append_array(PackedInt32Array([base, base + 1 + k, base + 1 + (k + 1) % 8]))
	return [points, indices, colors]


## Street lights: each light's pool, a 270-degree fan
## toward its road, added onto the tinted scene. godot-final-09: the fans
## go straight into one triangle array - one draw for the chunk - and simply
## add where they overlap, at a low alpha so a dense junction stays a warm
## pool rather than white. (They used to be boolean-cut into disjoint pieces
## on a worker at dusk - up to 260 ms - and drawn as ~2,500 separate
## polygons: ~7 ms a night frame on llvmpipe.) Broken lamps are left out.
const POOL_CORE := Color(0.26, 0.24, 0.195)  # added at the lamp: LED, near white, a little warm (~3500 K)
const POOL_MID := Color(0.075, 0.068, 0.054)  # the inner ring: a quick falloff, no wide haze
const POOL_EDGE := Color(0, 0, 0)  # ... fading to nothing at the reach
const POOL_STEPS := 16
const POOL_INNER := 0.42  # the inner ring's share of the pool
const POOL_SPREAD := 1.0  # the pool's half-length along the road, x reach: neighbouring lamps (12 m apart) overlap
const EMISSIVE := preload("res://emissive.tres")  # unshaded: lamps, signals and boards glow through the night


## Floodlit sports places (state calendar.sports_lights): the whole field
## brightly lit, added over the ground.
const FLOODLIGHT := Color(0.95, 0.93, 0.85, 0.22)


const FLOODLIGHT_POOL := 1.6  # a floodlight pool: the street lights' pool, this much brighter


## The working lamps' pools as one triangle list: [points, indices, each
## pool's centre index]. A pool is a soft ellipse leaning toward its road
## (the lamp's direction): a centre, an inner ring and an outer ring that
## fades to nothing - no straight fan edges (it reads as light,
## not a wedge).
static func pool_fans(positions: PackedVector2Array, lights: Array, broken: PackedInt32Array) -> Array:
	var points := PackedVector2Array()
	var triangles := PackedInt32Array()
	var centres := PackedInt32Array()
	for i in positions.size():
		if broken.has(i) or i >= lights.size():
			continue
		var light: Array = lights[i]
		var reach := float(light[3])
		var along := Vector2(cos(light[2]), -sin(light[2]))  # toward the road
		var across := Vector2(-along.y, along.x)
		var middle: Vector2 = positions[i] + along * reach * 0.22
		var all_round: bool = light.size() > 4 and int(light[4]) == 1  # a parking pole: a circle round it
		var stretch_along := 0.8
		var stretch_across := POOL_SPREAD
		if all_round:
			middle = positions[i]
			stretch_along = 0.9
			stretch_across = 0.9
		var centre := points.size()
		centres.append(centre)
		points.append(positions[i])
		for ring in [POOL_INNER, 1.0]:
			for k in POOL_STEPS:
				var angle := TAU * k / POOL_STEPS
				points.append(middle + (along * cos(angle) * stretch_along + across * sin(angle) * stretch_across) * reach * ring)
		for k in POOL_STEPS:
			var next := (k + 1) % POOL_STEPS
			var inner := centre + 1
			var outer := centre + 1 + POOL_STEPS
			triangles.append_array(PackedInt32Array([centre, inner + k, inner + next]))
			triangles.append_array(PackedInt32Array([inner + k, outer + k, outer + next, inner + k, outer + next, inner + next]))
	return [points, triangles, centres]


static func _box(polygon: PackedVector2Array) -> Rect2:
	var box := Rect2(polygon[0], Vector2.ZERO)
	for point in polygon:
		box = box.expand(point)
	return box


## A triangle list drawn in one colour, as one command.
static func _triangles(node: Node2D, points: PackedVector2Array, triangles: PackedInt32Array, color: Color) -> void:
	if triangles.is_empty():
		return
	var colors := PackedColorArray()
	colors.resize(points.size())
	colors.fill(color)
	RenderingServer.canvas_item_add_triangle_array(node.get_canvas_item(), triangles, points, colors)


## Construction fences: the site's outline as a
## dashed hazard fence (1.5 m dashes, 1 m gaps, continuous round the ring).
## [from, to] pieces of a polyline: `dash` long, `gap` apart, the pattern
## carried over the corners.
static func dashes(points: PackedVector2Array, dash: float, gap: float) -> Array:
	var pieces: Array = []
	var phase := 0.0  # distance into the current dash+gap period
	for i in points.size() - 1:
		var a := points[i]
		var b := points[i + 1]
		var length := a.distance_to(b)
		var done := 0.0
		while done < length:
			var step := minf(length - done, (dash - phase) if phase < dash else (dash + gap - phase))
			if phase < dash:
				pieces.append([a.lerp(b, done / length), a.lerp(b, (done + step) / length)])
			done += step
			phase = fmod(phase + step, dash + gap)
	return pieces


## "fuel" pumps: red pumps with a
## display, two side by side for an area station, along its angle.
## Fuel station signs: a pin over the pumps and a
## board with the station's name and the simulation's price, in pixels.
func _refresh_fuel_boards() -> void:
	var rows: Array = []
	for station in _data["fuel_stations"]:
		var along := Vector2(cos(station["angle"]), -sin(station["angle"]))
		rows.append(["fuel", MapMath.point(_origin, station["x"], station["y"]) - along.orthogonal() * 2.5, along.orthogonal(), fuel_board_text(station)])
	_set_dynamic_3d("fuel_boards", B3.plates_node(rows, ground_heights))
static func fuel_board_text(station: Dictionary) -> String:
	return "%s  %.2f €/L" % [station.get("name", I18n.text("fuel_station", language)), station["price_cents"] / 100.0]


## Roadworks (barriers at both ends, cones between) and taxi stands
## (a yellow TAXI sign on a pole).
func _refresh_points() -> void:
	var rows: Array = []
	for work in _data.get("roadworks", []):
		var start := MapMath.point(_origin, work["start"][0], work["start"][1])
		var end := MapMath.point(_origin, work["end"][0], work["end"][1])
		var half := float(work["half_width_m"])
		var closed: bool = work["lane_closed"]
		var length := maxf(start.distance_to(end), 0.001)
		var normal := (end - start).orthogonal() / length
		for point in [start, end]:
			rows.append(["barrier", point + normal * half * 0.5 if closed else point, normal, half if closed else half * 2.0])
		var steps := maxi(2, int(length / 25.0))
		for i in steps + 1:
			rows.append(["cone", start.lerp(end, float(i) / steps) + (normal * half * 0.5 if closed else Vector2.ZERO), Vector2.RIGHT])
	for stand in _data.get("taxi_stands", []):
		rows.append(["taxi", MapMath.point(_origin, stand[0], stand[1]), Vector2.RIGHT])
		rows.append(["taxi", MapMath.point(_origin, stand[0], stand[1]), Vector2.DOWN])
	_set_dynamic_3d("points", B3.plates_node(rows, ground_heights))
## One roadwork zone in screen metres: yellow barriers at the ends asked for
## (across the closed half, or the whole road), cones between - on the
## right-hand half when a lane is closed (the server's closed lane).
static func draw_roadwork(node: CanvasItem, start: Vector2, end: Vector2, half_width_m: float, closed: bool,
		px_per_m: float, barriers := [true, true]) -> void:
	var px := func(pixels: float) -> float: return pixels / px_per_m
	var length := maxf(start.distance_to(end), 0.001)
	var normal := Vector2(-(end.y - start.y), end.x - start.x) / length
	var barrier := maxf(px.call(2.0), half_width_m)
	for i in 2:
		if barriers[i]:
			var point := start if i == 0 else end
			node.draw_line(point if closed else point - normal * barrier, point + normal * barrier, Color8(235, 190, 35), maxf(px.call(2.0), 2.0))
	var steps := maxi(2, int(length * px_per_m / maxf(18.0, 25.0 * px_per_m)))
	var cone_r := maxf(px.call(2.0), 0.35)
	for i in steps + 1:
		var c := start.lerp(end, float(i) / steps) + (normal * barrier * 0.5 if closed else Vector2.ZERO)
		node.draw_colored_polygon(PackedVector2Array([c + Vector2(0, -cone_r * 2.0), c + Vector2(-cone_r, cone_r), c + Vector2(cone_r, cone_r)]), Color8(245, 105, 25))
		node.draw_line(c - Vector2(cone_r / 2.0, 0), c + Vector2(cone_r / 2.0, 0), Color8(255, 220, 120), maxf(px.call(1.0), cone_r / 2.0))


## Which lamps a phase lights: [red, yellow, green]. Unknown (no phase
## sent: the post is far from the player) lights none.
static func lamps(phase: String) -> Array:
	return [phase in ["red", "red+yellow", "all-red"], phase in ["yellow", "red+yellow"], phase == "green"]


## Traffic lights: a 7 x 18 px housing along the
## traffic, red end toward the intersection, lamps by the server's phase.
func _refresh_signals() -> void:
	var rows: Array = []
	for post in _data["traffic_lights"]:
		var angle := float(post["angle"])
		rows.append([MapMath.point(_origin, post["x"], post["y"]), Vector2(-cos(angle), sin(angle)), lamps(_phases.get(str(int(post["id"])), ""))])
	_set_dynamic_3d("signals", B3.signals_node(rows, ground_heights))
## Where this chunk's puddles are: a 40 % chance per drivable road, one spot on one segment, offset sideways,
## a radius and the wetness that reveals it - seeded from the road's own
## geometry so every chunk and every session agrees (chunks carry no OSM
## ids). Only
## spots inside `bounds` are kept: the road may be in other chunks too.
static func puddle_spots(roads: Array, bounds: Rect2, origin: Vector2) -> Array:
	var spots: Array = []
	var rng := RandomNumberGenerator.new()
	for road in roads:
		var points: Array = road.get("points", [])
		if not road.get("drivable", false) or points.size() < 2:
			continue
		rng.seed = hash(points)
		# One chance per PUDDLE_STRETCH_M of road, not one per way: a way can
		# be a whole street, which left about one puddle a screen.
		var lengths := PackedFloat32Array()
		var total := 0.0
		for i in points.size() - 1:
			total += Vector2(points[i][0], points[i][1]).distance_to(Vector2(points[i + 1][0], points[i + 1][1]))
			lengths.append(total)
		for chance in maxi(1, int(total / RS.PUDDLE_STRETCH_M)):
			if rng.randf() > RS.PUDDLE_CHANCE_PER_WAY:
				continue
			var s := rng.randf_range(0.0, total)  # where along the road
			var index := 0
			while index < lengths.size() - 1 and lengths[index] < s:
				index += 1
			var a := Vector2(points[index][0], points[index][1])
			var b := Vector2(points[index + 1][0], points[index + 1][1])
			var segment := b - a
			var start := lengths[index] - segment.length()
			var along := clampf((s - start) / segment.length(), 0.0, 1.0) if segment.length() > 0.0 else 0.0
			var perp := Vector2(-segment.y, segment.x).normalized() if segment.length() > 0.0 else Vector2.ZERO
			var half_width := float(road.get("half_width_m", 3.0))
			var world := a + segment * along + perp * rng.randf_range(-0.5, 0.5) * half_width * 0.6
			var at := MapMath.point(origin, world.x, world.y)
			var radius := rng.randf_range(RS.PUDDLE_MIN_RADIUS_M, minf(RS.PUDDLE_MAX_RADIUS_M, half_width * 0.9))
			var reveal := rng.randf_range(RS.PUDDLE_REVEAL_MIN, RS.PUDDLE_REVEAL_MAX)
			var shape: Array = []
			for i in RS.PUDDLE_SHAPE_POINTS:
				shape.append(1.0 + rng.randf_range(-RS.PUDDLE_SHAPE_JITTER, RS.PUDDLE_SHAPE_JITTER))
			var phase := rng.randf()  # the ripple's place in its 2.4 s cycle
			if bounds.size == Vector2.ZERO or bounds.has_point(at):
				spots.append({"at": at, "radius": maxf(RS.PUDDLE_MIN_RADIUS_M, radius), "reveal": reveal, "shape": shape, "phase": phase,
					"z": road_z(int(road.get("layer", 0)))})
	return spots


## Wide lines gathered into one triangle array: CanvasItem.draw_polyline is
## a draw call per line, which the Compatibility renderer doesn't batch
## (rrt-019.1: ~700 calls for one chunk's roads). The same triangles as
## Godot 4.7's canvas_item_add_polyline / add_line without antialiasing,
## drawn in the order added.
class Strokes:
	var points := PackedVector2Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var uvs := PackedVector2Array()

	func polyline(line: PackedVector2Array, color: Color, width: float, uv := Vector2.ZERO) -> void:
		var count := line.size()
		if count < 2:
			return
		var loop := line[0].is_equal_approx(line[count - 1])
		var first := Vector2.ZERO
		for i in range(1, count):
			first = (line[i] - line[i - 1]).normalized()
			if not first.is_zero_approx():
				break
		var last := Vector2.ZERO
		for i in range(count - 1, 0, -1):
			last = (line[i] - line[i - 1]).normalized()
			if not last.is_zero_approx():
				break
		var base := points.size()
		var previous := Vector2.ZERO
		for i in count:
			var direction := previous
			if i < count - 1:
				direction = (line[i + 1] - line[i]).normalized()
				if direction.is_zero_approx():
					direction = previous
			if i == 0 and loop:
				previous = last
			elif i == count - 1 and loop:
				previous = first
			var offset: Vector2
			if i == 0 and not loop:
				offset = first.orthogonal()
			elif i == count - 1 and not loop:
				offset = last.orthogonal()
			else:
				offset = Strokes.edge_offset(direction, previous)
			offset *= width * 0.5
			points.append(line[i] + offset)
			points.append(line[i] - offset)
			colors.append(color)
			colors.append(color)
			previous = direction
		for i in range(count - 1):  # the strip's triangles
			var k := base + i * 2
			indices.append_array([k, k + 1, k + 2, k + 1, k + 2, k + 3])
		_append_uv(base, uv)

	## Godot's compute_polyline_edge_offset_clamped: the joint's bisector, its miter at most 3x.
	static func edge_offset(direction: Vector2, previous: Vector2) -> Vector2:
		var bisector := (previous * direction.length() - direction * previous.length()).normalized()
		var length := 1.0
		var sine := sin(atan2(bisector.cross(previous), bisector.dot(previous)))
		if not is_zero_approx(sine) and not direction.is_equal_approx(previous):
			length = clampf(1.0 / sine, -3.0, 3.0)
		else:
			bisector = direction.orthogonal()
		if bisector.is_zero_approx():
			bisector = direction.orthogonal()
		return bisector * length

	## draw_multiline: a quad per segment.
	func multiline(segments: PackedVector2Array, color: Color, width: float, uv := Vector2.ZERO) -> void:
		for i in range(0, segments.size() - 1, 2):
			var t := (segments[i] - segments[i + 1]).orthogonal().normalized() * width * 0.5
			var k := points.size()
			points.append_array([segments[i] + t, segments[i] - t, segments[i + 1] - t, segments[i + 1] + t])
			colors.append_array([color, color, color, color])
			indices.append_array([k, k + 1, k + 2, k, k + 2, k + 3])
			_append_uv(k, uv)

	## draw_colored_polygon: the same triangulation; nothing if it fails.
	## `at` moves the outline after triangulating it (small shapes keep their edges near zero).
	func polygon(outline: PackedVector2Array, color: Color, at := Vector2.ZERO, uv := Vector2.ZERO) -> void:
		var k := points.size()
		for i in Geometry2D.triangulate_polygon(outline):
			indices.append(k + i)
		for point in outline:
			points.append(point + at)
			colors.append(color)
		_append_uv(k, uv)

	func _append_uv(start: int, value: Vector2) -> void:
		if uvs.is_empty() and value == Vector2.ZERO:
			return
		uvs.resize(points.size())
		for i in range(start, points.size()):
			uvs[i] = value

	func draw(node: CanvasItem) -> void:
		if not indices.is_empty():
			RenderingServer.canvas_item_add_triangle_array(node.get_canvas_item(), indices, points, colors, uvs)
