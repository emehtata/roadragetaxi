## The static map, streamed in chunks ("chunk" / "chunk_unload" messages;
## Python decides which). Each chunk is one child canvas item drawn once
## when it arrives, so loading or dropping one never redraws the others.
## Coordinates are metres relative to `origin` (world y north -> Godot y
## down), so large map coordinates don't lose float precision.
extends Node2D

const MapChunk := preload("res://map_chunk.gd")
const Buildings3D := preload("res://buildings_3d.gd")
# shortcut: two whole chunks per frame; split further if one dense chunk exceeds 5 ms.
const SNOW_REDRAW_CHUNKS_PER_FRAME := 2

var origin := Vector2.ZERO
static var test_speed_cameras: Array = []  # [id, x, y, heading] rows from a scenario ("test_speed_camera")
var road_snow := 0.0
var plowed_paths: Array = []
var snowing := false
var _snow_baselines: Dictionary = {}  # preserve a new area's clean start across chunk refreshes
var _snow_redraws: Dictionary = {}
var _shop_light_updates: Dictionary = {}
var wetness := 0.0  # road wetness as last applied (bucketed, see set_wetness)
var px_per_m := 9.0  # the camera zoom, for the chunks' pixel-sized points
var phases: Dictionary = {}  # traffic-light phases as last applied (state "traffic_lights")
var knocked: Dictionary = {}  # knocked posts: key -> [x, y, angle, kind] (state "knocked_posts")
var broken_hedges: Dictionary = {}
var _last_hedge_damage: Array = []
var _last_obstacles := []
var _last_trees := []
var fallen_trees: Dictionary = {}  # obstacle_key -> angle (state "knocked_trees")
var season := [0.0, 0.0, 1.0, 0.0]  # [winter, spring, summer, autumn] as last applied
var lights_on := false
var sports_hours := false  # state calendar.sports_lights: 07-22, when floodlights may burn
var _fields_frozen = null
var _lake_ice = null
var _trees_leafless := false
var arena_lights_on := false
var building_view_centre := Vector2.ZERO
var shadows_enabled := true


## Floodlights: in their hours, when the street lights are on, on the surface.
func set_sports_hours(on: bool) -> void:
	sports_hours = on


func _floods_enabled() -> bool:
	return sports_hours and lights_on and map_level == 0


func set_arena_lights(on: bool) -> void:
	if on == arena_lights_on:
		return
	arena_lights_on = on
	if buildings_3d != null:
		buildings_3d.set_arena_lights(on)


var _chunks: Dictionary = {}  # chunk_id -> MapChunk
var map_level := 0  # the taxi's map level (state player.map_level): 0 surface, < 0 underground
var flash = null  # the flashing speed camera (state speed_camera_flash)
var buildings_3d: Node2D = null  # owner of the shared 3D world


func _ready() -> void:
	_layer_3d()


## Made on first use: main.gd reads --buildings after this node's _ready.
func _layer_3d() -> Node2D:
	if buildings_3d == null:
		buildings_3d = Buildings3D.new()  # its sprites carry their own z (7, lit windows 21)
		add_child(buildings_3d)
		buildings_3d.set_shadows_enabled(shadows_enabled)
		buildings_3d.set_arena_lights(arena_lights_on)
		buildings_3d.set_snow(float(season[0]))
		buildings_3d.set_wetness(wetness)
	return buildings_3d


func add_building_meshes(chunk: Node) -> void:
	if not chunk.meshes_3d.is_empty():
		_layer_3d().add(chunk.meshes_3d)


func set_origin(world_origin: Vector2) -> void:
	origin = world_origin
	clear()
	queue_redraw()
	_refresh_knocked_posts()


func clear() -> void:
	for chunk in _chunks.values():
		_free_chunk(chunk)
	_chunks.clear()
	_snow_redraws.clear()
	_shop_light_updates.clear()


## A chunk's buildings into the shared group, farthest from the current view
## centre first. Nearer radial volumes then cover farther ones.
func set_building_view(view_centre: Vector2) -> void:
	if view_centre.is_equal_approx(building_view_centre):
		return
	building_view_centre = view_centre
	for chunk in _chunks.values():
		chunk.set_building_view(view_centre)
## godot-lights-01: how much artificial light shows (Daylight.artificial,
## 0 by day .. 1 at night) and the ambient multiply - continuous, no redraw:
## the pools fade in by their group's alpha, the buildings darken in their
## own material (their composite is unshaded), the windows light up.
var light_level := 0.0


var _ambient := Color.WHITE  # the world's ambient multiply (set_light): the ground's clear colour takes it too


func set_light(level: float, ambient: Color) -> void:
	_ambient = Color(ambient, 1.0)
	_layer_3d().set_light(level, ambient)
	light_level = level
	lights_on = level > 0.01


func _free_chunk(chunk: Node) -> void:
	for node in chunk.meshes_3d:
		node.free()
	chunk.meshes_3d = []
	chunk.drop_stale_buildings()
	MapChunk.drop_queued(chunk)
	chunk.queue_free()


## rrt-018-shadows: the sun for the 3D buildings' shadows (Buildings3D.set_sun).
func set_shadows_enabled(on: bool) -> void:
	shadows_enabled = on
	if buildings_3d != null:
		buildings_3d.set_shadows_enabled(on)


func set_sun(altitude_deg: float, azimuth_deg: float, cloud_cover: float) -> void:
	_layer_3d().set_sun(altitude_deg, azimuth_deg, cloud_cover)


func set_celestial_light(altitude_deg: float, azimuth_deg: float, strength: float) -> void:
	_layer_3d().set_celestial_light(altitude_deg, azimuth_deg, strength)


func set_sky_bodies(sun_alt: float, sun_az: float, moon_alt: float, moon_az: float, moon_illum: float, eclipse := {}) -> void:
	_layer_3d().set_sky_bodies(sun_alt, sun_az, moon_alt, moon_az, moon_illum, eclipse)


## A chunk and its street-light pools (which live in the pool group), gone now.
func chunk_count() -> int:
	return _chunks.size()


## Static holiday spots of chunk list `key` in the view: house yards, or Midsummer bonfires.
func holiday_yards(view: Rect2, limit := 64, key := "holiday_yards") -> PackedVector2Array:
	var result := PackedVector2Array()
	var scanned := 0
	for chunk in _chunks.values():
		if not view.intersects(chunk._bounds_rect):
			continue
		for row in chunk._data.get(key, []):
			scanned += 1
			if scanned > 2048:  # shortcut: cap dense-yard queries; index them if this hides visible yards.
				return result
			var at := MapMath.point(origin, row[0], row[1])
			if view.has_point(at):
				result.append(at)
				if result.size() >= limit:
					return result
	return result


func christmas_houses(view: Rect2, limit := 48) -> Array:
	var result: Array = []
	var scanned := 0
	for chunk in _chunks.values():
		if not view.intersects(chunk._bounds_rect):
			continue
		var buildings: Array = chunk._data.get("buildings", [])
		var styles: Array = chunk._data.get("building_styles", [])
		for i in mini(buildings.size(), styles.size()):
			scanned += 1
			if scanned > 2048:  # shortcut: cap dense-house queries; index them if visible houses are missed.
				return result
			var style: Array = styles[i]
			if style.size() > 6 and int(style[6]) == 1 and not buildings[i].is_empty() and MapChunk._rect(buildings[i]).intersects(view):
				var entrances := PackedVector2Array()
				for entrance in style[3]:
					entrances.append(MapMath.point(origin, entrance[0], entrance[1]))
				result.append([buildings[i], float(style[2]), entrances])
				if result.size() >= limit:
					return result
	return result


func holiday_hiding_spots(view: Rect2, limit := 48) -> PackedVector2Array:
	var result := PackedVector2Array()
	var scanned := 0
	for chunk in _chunks.values():
		if not view.intersects(chunk._bounds_rect):
			continue
		for tree in chunk._data.get("trees", []):
			scanned += 1
			if scanned > 2048:  # shortcut: cap scenery search; index it if dense maps miss visible elves.
				return result
			var at := MapMath.point(origin, tree[0], tree[1])
			if posmod(hash(Vector2i(roundi(tree[0]), roundi(tree[1]))), 5) == 0:
				at += Vector2(2.0, -1.0)
				if view.has_point(at):
					result.append(at)
					if result.size() >= limit:
						return result
		for building in chunk._data.get("buildings", []):
			scanned += 1
			if scanned > 2048:
				return result
			if building.is_empty():
				continue
			var centre := Vector2.ZERO
			for point in building:
				centre += point
			centre /= building.size()
			var key := Vector2i(roundi(centre.x), roundi(centre.y))
			var h := hash(key)
			if posmod(h, 8) != 0:
				continue
			var edge: Vector2 = building[posmod(h / 8, building.size())]
			var at := edge + (edge - centre).normalized() * 2.0
			if view.has_point(at):
				result.append(at)
				if result.size() >= limit:
					return result
	return result


func has_chunk(chunk_id: String) -> bool:
	return _chunks.has(chunk_id)


## Returns false for a chunk already loaded (it isn't rebuilt).
func add_chunk(message: Dictionary) -> bool:
	var chunk_id: String = message["chunk_id"]
	if _chunks.has(chunk_id):
		return false
	for camera: Array in test_speed_cameras:  # visual tests only: a camera at a mapped position, in its own 500 m cell
		if chunk_id == "%d_%d" % [floori(camera[1] / 500.0), floori(camera[2] / 500.0)]:
			message["speed_cameras"] = message.get("speed_cameras", []) + [camera]
	var chunk := MapChunk.new()
	chunk.name = "Chunk_" + chunk_id
	chunk._building_view = building_view_centre
	# Ice state before setup: setup builds the 3D ground (water colour) once, out of the tree.
	if _fields_frozen != null:
		chunk.set_fields_frozen(bool(_fields_frozen))
	if _lake_ice != null:
		chunk.set_lake_ice(bool(_lake_ice))
	chunk.setup(message, origin)
	if not _snow_baselines.has(chunk_id):
		_snow_baselines[chunk_id] = 0.0 if snowing else road_snow
	chunk.snow_baseline = float(_snow_baselines[chunk_id])
	chunk.set_wetness(wetness)
	chunk.set_road_snow(road_snow, plowed_paths)
	chunk.set_px_per_m(px_per_m)
	chunk.set_phases(phases)
	chunk.set_obstacles(knocked)
	chunk.set_fallen(fallen_trees)
	chunk.set_broken_hedges(broken_hedges)
	chunk.set_season(season)
	chunk.set_trees_leafless(_trees_leafless)
	chunk.set_flash(flash)
	add_child(chunk)
	add_building_meshes(chunk)
	_chunks[chunk_id] = chunk
	_snow_redraws.erase(chunk_id)  # its initial draw already uses the latest snow
	return true


func set_px_per_m(value: float) -> void:
	if is_equal_approx(value, px_per_m):
		return
	px_per_m = value
	for chunk in _chunks.values():
		chunk.set_px_per_m(px_per_m)


## The simulation's traffic-light phases this tick; chunks redraw only
## posts whose phase changed. Nothing here computes a phase.
func set_traffic_lights(value: Dictionary) -> void:
	if value == phases:
		return
	phases = value
	for chunk in _chunks.values():
		chunk.set_phases(phases)


func set_broken_hedges(rows: Array) -> void:
	if rows == _last_hedge_damage:
		return
	_last_hedge_damage = rows.duplicate(true)
	broken_hedges = {}
	for row in rows:
		broken_hedges[MapChunk.hedge_key(["hedge", row[1], row[0]])] = row[2]
	for chunk in _chunks.values():
		chunk.set_broken_hedges(broken_hedges)


## The simulation's knocked posts this tick (a list that only grows, so
## usually unchanged): chunks redraw only their own.
func set_obstacles(knocked_posts: Array) -> void:
	if knocked_posts == _last_obstacles:
		return
	_last_obstacles = knocked_posts
	knocked = {}
	for post in knocked_posts:
		knocked[MapChunk.obstacle_key(post[0], post[1])] = post
	for chunk in _chunks.values():
		chunk.set_obstacles(knocked)
	_refresh_knocked_posts()


## The simulation's felled trees ([x, y, angle], state "knocked_trees").
## Pushed to the loaded chunks when it changes and to each chunk as it
## loads; the server stands a chunk's trees up when it unloads the chunk.
func set_knocked_trees(trees: Array) -> void:
	if trees == _last_trees:
		return
	_last_trees = trees
	fallen_trees = {}
	for tree in trees:
		fallen_trees[MapChunk.obstacle_key(tree[0], tree[1])] = float(tree[2])
	for chunk in _chunks.values():
		chunk.set_fallen(fallen_trees)


## A post hit hard lies bent over the way the taxi went
## (a street lamp 4 m, a bollard 0.9 m).
func _refresh_knocked_posts() -> void:
	if buildings_3d == null:
		return
	var fx = buildings_3d.fx("knocked_posts")
	fx.clear()
	if map_level != 0:
		fx.commit()
		return
	for post in knocked.values():
		var at := MapMath.point(origin, post[0], post[1])
		var length := 4.0 if post[3] == "street_lamp" else 0.9
		var end := at + Vector2(cos(post[2]), -sin(post[2])) * length
		fx.line(Buildings3D.to_3d(at, deck_height(at, 0, false) + 0.15), Buildings3D.to_3d(end, deck_height(end, 0, false) + 0.15), 0.25, Color8(88, 90, 92))
	fx.commit()


func set_fields_frozen(frozen: bool) -> void:
	if _fields_frozen == frozen:
		return
	_fields_frozen = frozen
	for chunk in _chunks.values():
		chunk.set_fields_frozen(frozen)


func set_lake_ice(holds: bool) -> void:
	if _lake_ice == holds:
		return
	_lake_ice = holds
	for chunk in _chunks.values():
		chunk.set_lake_ice(holds)


func set_trees_leafless(leafless: bool) -> void:
	if _trees_leafless == leafless:
		return
	_trees_leafless = leafless
	for chunk in _chunks.values():
		chunk.set_trees_leafless(leafless)


## The server's season weights (state calendar.season): ground, water and
## trees recolour - about once a game day.
func set_season(weights: Array) -> void:
	if weights.size() != 4 or weights == season:
		return
	season = weights
	if buildings_3d != null:
		buildings_3d.set_snow(float(season[0]))
	for chunk in _chunks.values():
		chunk.set_season(season)


## Whether a working street light is within `radius` of `at` (layer
## coordinates): reflectors and long beams. Only chunks near `at` are looked at.
func lamp_near(at: Vector2, radius: float) -> bool:
	var around := Rect2(at - Vector2(radius, radius), Vector2(radius, radius) * 2.0)
	for chunk in _chunks.values():
		if chunk._bounds_rect.size != Vector2.ZERO and not chunk._bounds_rect.intersects(around):
			continue
		# Every light sits in its own cell's list (light_cells), so the cells under the circle's box cover it.
		var low := Vector2i((around.position / chunk.LIGHT_CELL_M).floor())
		var high := Vector2i((around.end / chunk.LIGHT_CELL_M).floor())
		for x in range(low.x, high.x + 1):
			for y in range(low.y, high.y + 1):
				for i in chunk.light_cells.get(Vector2i(x, y), []):
					if chunk.street_lights[i].distance_squared_to(at) <= radius * radius and not chunk._broken.has(i):
						return true
	return false


## How much street light falls on a point, 0 (none) .. ~1.5 (several
## lamps): each working lamp within its pool's reach adds (1 - d/reach)²,
## the shape of its pool. For lighting what stands on the street (vehicles).
func light_at(at: Vector2) -> float:
	if map_level != 0:
		return 0.0  # surface lamps and sports fields do not illuminate another map level
	var total := 0.0
	var around := Rect2(at - Vector2(20, 20), Vector2(40, 40))
	for chunk in _chunks.values():
		if chunk._bounds_rect.size != Vector2.ZERO and not chunk._bounds_rect.intersects(around):
			continue
		var lights: Array = chunk._data.get("street_lights", [])
		for i in chunk.light_cells.get(Vector2i((at / chunk.LIGHT_CELL_M).floor()), []):
			if chunk._broken.has(i):
				continue
			var reach := float(lights[i][3]) if i < lights.size() and lights[i].size() > 3 else 10.0
			var d: float = chunk.street_lights[i].distance_to(at)
			if d < reach:
				total += (1.0 - d / reach) * (1.0 - d / reach)
		if _floods_enabled():  # under the floodlights: near daylight
			for ring in chunk._data.get("floodlit", []):
				if Geometry2D.is_point_in_polygon(at, ring):
					return FLOODLIGHT_ON_PEOPLE
	return minf(total, 1.5)


## At most nine neighbouring 500 m chunks; counts are O(1), no per-light scans.
func sky_pollution_at(at: Vector2) -> float:
	var world := Vector2(origin.x+at.x,origin.y-at.y)
	var cell := Vector2i(floori(world.x/500.0),floori(world.y/500.0))
	var lamps := 0
	var buildings := 0
	for x in range(cell.x-1,cell.x+2):
		for y in range(cell.y-1,cell.y+2):
			var chunk = _chunks.get("%d_%d"%[x,y])
			if chunk==null: continue
			lamps += maxi(0,chunk.street_lights.size()-chunk._broken.size())
			buildings += chunk._data.get("buildings",[]).size()
	var context := clampf(float(lamps)/250.0+float(buildings)/600.0,0,1)
	return maxf(context,clampf(light_at(at)/1.5,0,1))


const FLOODLIGHT_ON_PEOPLE := 3.0  # light_at in a floodlit field: saturates vehicle_light to near white


## 3D buildings: canopies in view project with the camera, so they redraw each frame.
## The weather's road wetness 0..1 (state "weather.wetness"). Applied in
## steps of 3/255 overlay alpha, so a slowly
## drying road doesn't touch every chunk every tick.
func set_wetness(value: float) -> bool:
	var stepped := roundf(clampf(value, 0.0, 1.0) * 30.0) / 30.0
	if is_equal_approx(stepped, wetness):
		return false
	wetness = stepped
	if buildings_3d != null:
		buildings_3d.set_wetness(wetness)
	for chunk in _chunks.values():
		chunk.set_wetness(wetness)
	return true


func set_road_snow(depth: float, paths: Array, falling := true) -> void:
	snowing = falling
	if depth == road_snow and paths == plowed_paths:
		return
	road_snow = depth
	plowed_paths = paths
	for chunk in _chunks.values():
		var id: String = chunk._data["chunk_id"]
		_snow_baselines[id] = minf(float(_snow_baselines[id]), depth)
		chunk.snow_baseline = float(_snow_baselines[id])
		if chunk.set_road_snow(depth, paths, false):
			_snow_redraws[id] = true
	set_process(not _snow_redraws.is_empty() or not _shop_light_updates.is_empty())


## rtx-scene-readiness step 4 (--outdoor-3d): the nearest working street
## lamps, open shops and lit sports fields around the view to the 3D view's
## light pools - again when the view has moved 5 m, the lights changed or
## half a second has passed (lamps get knocked down, shops open).
var _lights_3d_key := [Vector2.INF, -1.0, 0]
const LIGHTS_3D_MARGIN_M := 30.0


func update_lights_3d(view: Rect2, level: float) -> void:
	var now := Time.get_ticks_msec()
	var key: Array = _lights_3d_key
	if view.get_center().distance_to(key[0]) < 5.0 and is_equal_approx(level, key[1]) and now - int(key[2]) < 500:
		return
	_lights_3d_key = [view.get_center(), level, now]
	var centre := view.get_center()
	var area := view.grow(LIGHTS_3D_MARGIN_M)
	var lamps: Array = []
	var shops: Array = []
	var floods: Array = []
	for chunk in _chunks.values():
		if chunk._bounds_rect.size != Vector2.ZERO and not chunk._bounds_rect.intersects(area):
			continue
		var rows: Array = chunk._data.get("street_lights", [])
		for i in chunk.street_lights.size():
			var at: Vector2 = chunk.street_lights[i]
			if area.has_point(at) and not chunk._broken.has(i):
				var direction := Vector2(cos(float(rows[i][2])), -sin(float(rows[i][2]))) if i < rows.size() else Vector2.RIGHT
				lamps.append([at, float(rows[i][3]) if i < rows.size() and rows[i].size() > 3 else 10.0, at.distance_squared_to(centre), Buildings3D.street_light_position(at, direction, chunk.ground_heights)])
		var styles: Array = chunk._data.get("building_styles", [])
		var footprints: Array = chunk._data.get("buildings", [])
		for i in mini(styles.size(), footprints.size()):
			if styles[i].size() > 8 and int(styles[i][8]) == 1:  # an open shop (shop_lights, set_shop_lights)
				var footprint := chunk._points(footprints[i]) as PackedVector2Array
				var middle := Vector2.ZERO
				for p in footprint:
					middle += p / footprint.size()
				if area.has_point(middle):
					shops.append([middle, 9.0, middle.distance_squared_to(centre)])
		if _floods_enabled():
			for ring in chunk._data.get("floodlit", []):
				var middle := Vector2.ZERO
				for p in ring:
					middle += p / ring.size()
				var reach := 0.0
				for p in ring:
					reach = maxf(reach, middle.distance_to(p))
				if area.grow(reach).has_point(middle):
					floods.append([middle, reach, middle.distance_squared_to(centre)])
	for rows in [lamps, shops, floods]:
		rows.sort_custom(func(p, q): return p[2] < q[2])
	_layer_3d().set_area_lights(level, lamps, shops, floods)


## Step 5 (--outdoor-3d): how high a vehicle on layer `layer` rides at `at`:
## its bridge deck (ramped toward the deck's ends), the ground, or below it in a tunnel.
## `road` false: the plain ground/deck height, for things standing on terrain (lamps).
func deck_height(at: Vector2, layer: int, road := true) -> float:
	var grid := {}
	var bumps := []
	var ends := PackedVector2Array()
	var ramps := PackedFloat32Array()
	for chunk in _chunks.values():
		if chunk._bounds_rect.has_point(at):
			bumps = chunk.ground_bumps  # only the chunk under `at`
		if not chunk.ground_heights.is_empty() and chunk._bounds_rect.has_point(at):
			grid = chunk.ground_heights
		if layer > 0 and chunk._bounds_rect.grow(Buildings3D.RAMP_M).has_point(at):
			ends.append_array(chunk.bridge_ends)
			ramps.append_array(chunk.bridge_ramps)
	return Buildings3D.road_surface_height(at, layer, ends, grid, bumps, ramps) if road else Buildings3D.deck_base(at, layer, ends, grid, PackedVector2Array(), ramps)


## Step 6: a train's height at `at`: its rails on the ground (DEM), up DECK_M on a rail deck (a railway bridge). `ferry`: the
## drawn water surface there instead (the road mesh's water areas).
func rail_height(at: Vector2, ferry := false) -> float:
	var grid := {}
	var on_deck := false
	var ends := PackedVector2Array()
	var tops := PackedFloat32Array()
	for chunk in _chunks.values():
		if chunk._bounds_rect.size == Vector2.ZERO or chunk._bounds_rect.has_point(at):
			if not chunk.ground_heights.is_empty():
				grid = chunk.ground_heights
			if not ferry and not on_deck:
				for deck in chunk._data.get("rail_decks", []):
					if Geometry2D.is_point_in_polygon(at, chunk._points(deck)):
						on_deck = true
						break
		if chunk._bounds_rect.grow(Buildings3D.RAMP_M + 4.0).has_point(at):
			ends.append_array(chunk.rail_bridge_ends)
			tops.append_array(chunk.rail_bridge_tops)
	if ferry:
		return Buildings3D.surface_height(Buildings3D.AREAS_TOP_M, grid, at)
	if on_deck:
		return Buildings3D.rail_deck_height(at, ends, grid, tops) + Buildings3D.RAIL_M
	return Buildings3D.surface_height(Buildings3D.RAIL_M, grid, at)


func set_shop_lights(states: Dictionary) -> void:
	for id in states:
		var chunk = _chunks.get(id)
		if chunk != null and chunk._data.get("_shop_lights", []) != states[id]:
			_shop_light_updates[id] = states[id]
		else:
			_shop_light_updates.erase(id)
	if not _shop_light_updates.is_empty():
		set_process(true)


func _process(_delta: float) -> void:
	var remaining := SNOW_REDRAW_CHUNKS_PER_FRAME
	for id in _snow_redraws.keys():
		_snow_redraws.erase(id)
		var chunk = _chunks.get(id)
		if chunk != null:
			chunk.redraw_road_snow()
			remaining -= 1
			if remaining == 0:
				break
	# Opening/closing changes rebuild only building batches, one chunk per frame.
	for id in _shop_light_updates.keys():
		var chunk = _chunks.get(id)
		if chunk == null:
			_shop_light_updates.erase(id)
		elif chunk._building_task < 0:
			var rows: Array = _shop_light_updates[id]
			_shop_light_updates.erase(id)
			chunk.set_shop_lights(rows)
			break
	set_process(not _snow_redraws.is_empty() or not _shop_light_updates.is_empty())


## A chunk the server resent (changed) swapped in for the drawn one in the
## same frame, so there is no hole; its old buildings stay until the new
## chunk's are built (MapChunk.keep_until_built). A new chunk is just added.
func replace_chunk(message: Dictionary) -> void:
	var old = _chunks.get(message["chunk_id"])
	var keep: Array = []
	if old != null:
		keep = old.stale_buildings + old.meshes_3d
		old.stale_buildings = []
		old.meshes_3d = []
		remove_chunk(message["chunk_id"])
	add_chunk(message)
	_chunks[message["chunk_id"]].keep_until_built(keep)


## rrt-019: the loaded chunks' nightclubs ([x, y, weekly open intervals]):
## a chunk's go with it, so nothing to keep in step.
func nightclubs() -> Array:
	var clubs: Array = []
	for chunk in _chunks.values():
		clubs.append_array(chunk._data.get("nightclubs", []))
	return clubs


func remove_chunk(chunk_id: String) -> bool:
	if not _chunks.has(chunk_id):
		return false
	_free_chunk(_chunks[chunk_id])
	_chunks.erase(chunk_id)
	return true


## The taxi's map level (state player.map_level): the underground view.
func set_map_level(level: int) -> void:
	if level == map_level:
		return
	map_level = level
	_layer_3d().set_map_level(level)
	_refresh_knocked_posts()


## The flashing speed camera, to the chunks (only theirs redraw).
func set_flash(index) -> void:
	if index == flash:
		return
	flash = index
	for chunk in _chunks.values():
		chunk.set_flash(flash)


## Whether `at` (layer coordinates) is under a road on a higher layer than
## `layer`: headlights there
## are hidden by the bridge above.
func covered(at: Vector2, layer: int) -> bool:
	for chunk in _chunks.values():
		if chunk._bounds_rect.size != Vector2.ZERO and not chunk._bounds_rect.grow(50.0).has_point(at):
			continue
		for road in chunk.elevated_roads():
			if road[0] > layer and road[1].grow(road[2]).has_point(at):
				var points: PackedVector2Array = road[3]
				for i in points.size() - 1:
					if Geometry2D.get_closest_point_to_segment(at, points[i], points[i + 1]).distance_to(at) <= road[2]:
						return true
	return false
