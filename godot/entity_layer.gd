## Moving things from "state" messages, redrawn every frame from the
## interpolation buffer (StateBuffer): positions and headings are blended
## between the two states around the render time; everything discrete (an
## entity appearing, its colour, a train's cars, lamps) comes from the
## earlier one.
##
## Everything is drawn in metres. Draw order: pedestrians,
## the job target, the taxi, NPC vehicles, smoke, then trains on top.
## Entities outside the visible area (plus a margin) are skipped. Text and
## a few minimum sizes are in screen pixels.
extends Node2D

const RS := preload("res://render_style.gd")
const Buildings3D := preload("res://buildings_3d.gd")
const T := preload("res://i18n.gd")
const MapChunk := preload("res://map_chunk.gd")  # its static roadwork drawing, shared with live roadworks
const CULL_MARGIN_M := 30.0
const TWO_WHEELERS := ["motorcycle", "bicycle"]
const INDOORS := ["entering_building", "in_building"]

var origin := Vector2.ZERO
var buffer := StateBuffer.new()
var show_route := false  # N, from NavOverlay (main.gd)
var _route_source = null  # the last state's navigation.points, as received
var route_layers := PackedInt32Array()  # its points' road layers (route_3d.gd)
var _route_points := PackedVector2Array()  # ... in layer coordinates
var px_per_m := 9.0  # the camera's zoom (main.gd): screen pixels per metre
var drawn_entities := 0  # last frame (performance readout)
var interp_usec := 0  # time spent sampling and blending last frame
var view_rect := Rect2()  # visible area in this layer's coordinates, with margin

var _frame: Dictionary = {}  # this frame's sample: {"a", "b", "t"}
var _clock := 0.0  # local seconds, for purely presentational loops (exhaust puffs)
var _exhaust := 0.0  # the taxi's eased throttle, how hard its exhaust puffs
var _font: Font
var reflectors_on := false  # the sun below -7.5 degrees (main.gd, from state calendar)
var lamp_near := func(_at: Vector2, _radius: float) -> bool: return false  # MapLayer.lamp_near
var light_at := func(_at: Vector2) -> float: return 0.0  # MapLayer.light_at: street light on a point
var ambient := Color.WHITE  # the world's ambient multiply (main.gd): lit vehicles are pre-brightened against it
var _tint = null  # while a vehicle is drawn: its light (ambient + street light); its shapes go to _cars
var _cars: Node2D  # the vehicles, unshaded: each tinted by its own light instead of the world's ambient
var _route_node: Node2D  # the navigation route, unshaded (_draw_route)
# People (and pucks) are drawn unshaded, each tinted by the light where they
# stand (ambient + street lights + floodlights, like the vehicles), so a
# floodlit rink shows its jerseys; text bubbles and tags go on _overlay,
# unshaded and untinted, never dimmed by the night. _draw collects both
# (_people_rows, _overlays); the helpers draw on _canvas with _lit colours.
var _people: Node2D
var _overlay: Node2D
var _people_rows: Array = []  # [position, heading, ped, animation time]
var elves := PackedVector2Array()  # Christmas elves peeking right now (holiday_layer.gd): people in elf costume
var _tennis_balls: Array = []
var _beach_balls: Array = []  # interpolated position, height and drawing scale
var _golf_rows: Array = []  # interpolated ball ground position, height, pin, holed
var _dog_rows: Array = []  # [owner position, dog position, heading, dog]
var _puck_frame: Array = []  # [a, b, t] for _pucks
var _overlays: Array[Callable] = []
var _marks: Node = null  # the shared world's ground-mark batch for this frame (world_fx_3d.gd); null in the legacy canvas view
var _texts := {}  # key -> Label3D: world text (banners, signs) alive this frame
var _canvas: CanvasItem = self
var _lit_tint := Color.WHITE
var _route_now := PackedVector2Array()
const ROUTE_NIGHT_VISIBILITY := 0.55  # 0: as dark as the night, 1: as clear as by day
var _car_shapes: Array = []  # [kind, ...] this frame: ["poly", points, fill, outline, width], ["circle", ...], ["line", ...]
const STREET_LIGHT_ON_VEHICLES := 0.55  # how strongly a lamp lights a car, like the pool on the road
var language := "en"
var _reflectors: Node2D  # made in _ready (an instance never in the tree leaks nothing)
var first_person := false  # walking in first person (main.gd): the walker's own figure would fill the eye camera
var underground := false  # the taxi below ground (state player.map_level): only it and the walker are shown
var covered := func(_at: Vector2, _layer: int) -> bool: return false  # MapLayer.covered (headlights under a bridge)
var _trains: Node2D  # trains, z 14: above the canopies and rail bridges (z 13), drawn last
var _trains_drawn := 0
var _ferries: Node2D  # ferries, z -1 (TRACKS_UNDER_3D_Z with 3D car bodies): under the vehicles on their decks
var _brawl_punches := {}  # brawl id -> [last action seq seen, when its punch began]
const BRAWL_JACKETS := [[40, 40, 48], [120, 30, 30]]
const PLAYER_JACKET := [255, 217, 64]  # the player's own on-foot colour
var _tracks: Node2D  # tyre tracks, z 10 (before roadworks and signs); z 6 under the 3D cars (TRACKS_UNDER_3D_Z)
const TRACKS_UNDER_3D_Z := -6  # 12 - 6: under the 3D building view's cars (7), over the roads and puddles (5)
var _trails: Array = []  # [kind, [[position, heading, intensity, front, snowfall when laid], ...], its Node2D]
const TRACK_SEGMENT := 200  # points per trail segment: a new point redraws only its own segment
const TRACK_SNOW_COVER_S := 120.0  # seconds of snowfall that cover a tyre track completely
var _snowfall := 0.0  # seconds it has snowed (real time) since the client started
var _snow_clock := 0.0
var _snow_drawn := 0.0
var _track_points := 0
var _last_track = null  # where the last mark was laid (null: the trail is broken)
var _last_track_px := 0.0
# Vehicle lamps: drawn unshaded (the night's ambient multiply leaves them
# bright) and, as it gets dark, with an additive glow - tail lamps a red
# halo, brake lamps a bigger, brighter one, the reversing lamp a white wash
# behind the car (godot-lights-01 style).
var light_level := 0.0  # Daylight.artificial (main.gd)
var _lamps: Node2D
var _glow: Node2D
var _lamp_polys: Array = []  # [points, colour] this frame
var _cars_under: Node2D  # vehicles under a bridge: below the decks (z 2+), their shapes and lamps
var _under_shapes: Array = []
var _under_lamps: Array = []
var glow_points := PackedVector2Array()
var glow_colors := PackedColorArray()
var glow_triangles := PackedInt32Array()
const GLOW_STEPS := 10
const TAIL_GLOW := [Color(0.30, 0.03, 0.02), 0.9]  # added colour at the lamp, reach in metres
const BRAKE_GLOW := [Color(0.65, 0.05, 0.03), 2.2]
const REVERSE_GLOW := [Color(0.55, 0.55, 0.50), 4.5]
const TAXI_SIGN_GLOW := [Color(0.35, 0.30, 0.05), 1.6]  # the roof light of a free taxi, a small yellow halo
var body_style := 0  # an NPC car's body (CAR_SHAPES), from its id: the same car keeps its look
var vehicle_id: Variant = 0  # the drawn NPC's id: Buildings3D.model_variant picks its model from it
# Car bodies from above, in half-lengths from the centre (+ front): windshield
# front, roof front, roof rear, rear window rear, roof half-width, an extra.
const CAR_SHAPES := [
	[0.42, 0.12, -0.42, -0.62, 0.74, ""],  # sedan (the taxi)
	[0.40, 0.10, -0.58, -0.76, 0.76, ""],  # hatchback: the roof runs far back
	[0.42, 0.12, -0.74, -0.88, 0.76, "rails"],  # estate: a long roof, roof rails
	[0.40, 0.16, -0.66, -0.80, 0.80, "rails"],  # SUV: big, boxy roof
	[0.46, 0.20, -0.16, -0.24, 0.76, "bed"],  # pickup: a short cab, an open bed
	[0.18, -0.06, -0.36, -0.52, 0.64, "stripes"],  # sports coupe: long bonnet, small cabin
	[0.36, 0.06, -0.46, -0.66, 0.76, ""],  # city car
]
const VAN_SHAPE := [0.78, 0.56, -0.96, -0.96, 0.84, "door"]  # a van: short nose, one long roof
var _under := false  # the vehicle being drawn is under a bridge: 2D, below the deck (no 3D body) - not with --outdoor-3d
var _layer := 0  # the vehicle being drawn's map layer: --outdoor-3d rides it at its deck height
var _player_air := [0.0, 0.0, false]  # [air_height, land_bump, airborne] of the player's state, interpolated: the server's hop
var _player_speed := 0.0
var air_height := 0.0  # m the player's taxi is above the road this frame (0 on it)
var _driven := false  # drawing the player's own taxi (NPC taxis are is_taxi too)
var log_poses := false  # visual_test.gd: pose_log lists this frame's 3D bodies as [kind, layer position, layer, id, on rails]
var pose_log: Array = []
var last_pitch := {}  # vehicle kind -> the largest pitch (rad) of a 3D body of that kind drawn this frame: what visual_test.gd's slope scenario reads
var _tilts := {}  # body id (or "taxi") -> Vector2(pitch, roll) of its 3D body, eased (body_pose)
var deck_height := func(_at: Vector2, _layer: int, _road := true) -> float: return 0.0  # map_layer.deck_height (main.gd)
var taxi_sign_on := false  # the taxi being drawn is free for a fare (its roof light lit)
var ploughing := false  # snowing: tractors carry a plough blade and a flashing beacon
var smoke_enabled := true
const TRACK_STYLES := {  # [faint, dark, width m]
	"rubber": [Color8(110, 110, 110), Color8(28, 28, 28), 0.24], "dirt": [Color8(150, 138, 118), Color8(105, 68, 38), 0.75],
	"sand": [Color8(222, 208, 170), Color8(178, 158, 114), 0.75], "snow": [Color8(214, 226, 232), Color8(142, 169, 181), 0.30],
}


func _ready() -> void:
	_font = ThemeDB.fallback_font
	_reflectors = Node2D.new()
	_reflectors.z_index = 10  # above the night tint (20): 12 + 10
	_reflectors.draw.connect(_draw_reflectors)
	add_child(_reflectors)
	_trains = Node2D.new()
	_trains.z_index = 2
	_trains.draw.connect(_draw_trains)
	add_child(_trains)
	_ferries = Node2D.new()
	_ferries.z_index = -1
	_ferries.draw.connect(_draw_ferries)
	add_child(_ferries)
	_tracks = Node2D.new()
	_tracks.z_index = -2
	add_child(_tracks)
	_glow = Node2D.new()
	var add := CanvasItemMaterial.new()
	add.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	add.light_mode = CanvasItemMaterial.LIGHT_MODE_UNSHADED
	_glow.material = add
	_glow.draw.connect(func(): if not glow_triangles.is_empty():
		RenderingServer.canvas_item_add_triangle_array(_glow.get_canvas_item(), glow_triangles, glow_points, glow_colors))
	add_child(_glow)
	_route_node = Node2D.new()
	_route_node.material = preload("res://emissive.tres")
	_route_node.draw.connect(_draw_route)
	add_child(_route_node)  # before the vehicles' node: under them
	_people = Node2D.new()  # before the vehicles' node: under them
	_people.material = preload("res://emissive.tres")
	_people.draw.connect(_draw_people)
	add_child(_people)
	_cars = Node2D.new()
	_cars.material = preload("res://emissive.tres")  # lit by vehicle_light, not the ambient multiply
	_cars.draw.connect(func(): _paint(_cars, _car_shapes))
	add_child(_cars)
	var overlay_layer := CanvasLayer.new()  # screen space: bubbles and tags are placed by the Camera3D projection
	overlay_layer.layer = 1
	add_child(overlay_layer)
	_overlay = Node2D.new()
	_overlay.material = preload("res://emissive.tres")
	_overlay.draw.connect(func():
		_canvas = _overlay
		for overlay in _overlays:
			overlay.call()
		_canvas = self)
	overlay_layer.add_child(_overlay)
	_cars_under = Node2D.new()
	_cars_under.z_index = -11  # 12 - 11: ground roads (1), under every bridge deck
	_cars_under.material = preload("res://emissive.tres")
	_cars_under.draw.connect(func():
		_paint(_cars_under, _under_shapes)
		_paint_lamps(_cars_under, _under_lamps))
	add_child(_cars_under)
	_lamps = Node2D.new()
	_lamps.material = preload("res://emissive.tres")
	_lamps.draw.connect(func(): _paint_lamps(_lamps, _lamp_polys))
	add_child(_lamps)


## A point on the ground (+ `up` metres) in the shared world.
func _g(at: Vector2, up := 0.0, layer := 0) -> Vector3:
	return Buildings3D.to_3d(at, float(deck_height.call(at, layer, false)) + up)


## World text on the shared 3D world (banners, signs), alive while it is asked for each frame.
func _world_text(key: String, text: String, at: Vector3, yaw: float, pixel_size: float, color: Color) -> void:
	var label: Label3D = _texts.get(key)
	if label == null:
		label = Label3D.new()
		label.layers = 1
		label.shaded = false
		label.double_sided = true
		label.outline_size = 0
		label.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_marks.get_parent().add_child(label)
		_texts[key] = label
	label.text = text
	label.pixel_size = pixel_size
	label.modulate = color
	label.position = at
	label.rotation.y = yaw
	label.set_meta("seen", true)


func _drop_unseen_texts() -> void:
	for key in _texts.keys():
		var label: Label3D = _texts[key]
		if label.has_meta("seen"):
			label.remove_meta("seen")
		else:
			label.queue_free()
			_texts.erase(key)


func now() -> float:
	return Time.get_ticks_usec() / 1000000.0


## The state the picture currently shows (discrete values: HUD, sound).
func shown_state() -> Dictionary:
	return _frame.get("a", {})


## Visible walkers at their interpolated positions, for presentation effects.
func pedestrian_positions(limit := 64) -> Array[Vector2]:
	var result: Array[Vector2] = []
	if _frame.is_empty():
		return result
	var a: Dictionary = _frame["a"]
	var b: Dictionary = _frame["b"]
	var scanned := 0
	for key in ["pedestrians", "npcs"]:
		var later := _by_id(b.get(key, []))
		for person in a.get(key, []):
			if scanned >= 256:  # shortcut: first 256 state walkers only; raise if dense scenes lack haunt targets.
				return result
			scanned += 1
			if key == "npcs" and not person.get("is_on_foot", false):
				continue
			var p := StateBuffer.blend(person, later.get(person["id"], person), _frame["t"], origin)
			if view_rect.has_point(Vector2(p.x, p.y)):
				result.append(Vector2(p.x, p.y))
				if result.size() >= limit:
					return result
	if a.get("on_foot", false):
		var p := StateBuffer.blend(a["player_pedestrian"], b.get("player_pedestrian", a["player_pedestrian"]), _frame["t"], origin)
		result.append(Vector2(p.x, p.y))
	return result


## The player's interpolated position (the camera follows it).
## The taxi's velocity in canvas metres per second (y down); zero on foot.
func player_velocity() -> Vector2:
	if _frame.is_empty() or _frame["a"].get("on_foot", false):
		return Vector2.ZERO
	var player: Dictionary = _frame["a"]["player"]
	return _forward(float(player.get("heading", 0.0))) * float(player.get("speed", 0.0))


func player_position() -> Vector2:
	if _frame.is_empty():
		return Vector2.ZERO
	var key := "player_pedestrian" if _frame["a"].get("on_foot", false) else "player"
	var p := StateBuffer.blend(_frame["a"][key], _frame["b"].get(key, _frame["a"][key]), _frame["t"], origin)
	return Vector2(p.x, p.y)


## The taxi as drawn this frame - centre, heading, length, width, speed - for
## what the client decides alone (trees it knocks over); {} on foot or underground.
func player_body() -> Dictionary:
	if _frame.is_empty() or _frame["a"].get("on_foot", false) or int(_frame["a"]["player"].get("map_level", 0)) != 0:
		return {}
	var a: Dictionary = _frame["a"]["player"]
	var p := StateBuffer.blend(a, _frame["b"].get("player", a), _frame["t"], origin)
	return {"position": Vector2(p.x, p.y), "heading": p.z, "length": float(a.get("length_m", 4.0)),
		"width": float(a.get("width_m", 1.8)), "speed": absf(float(a.get("speed", 0.0))), "layer": taxi_layer(_frame["a"])}


## The taxi model's map layer (a bridge's or a tunnel's; else the ground).
static func taxi_layer(state: Dictionary) -> int:
	var road: Dictionary = state.get("road", {}) if typeof(state.get("road")) == TYPE_DICTIONARY else {}
	return int(road.get("layer", 0)) if road.get("bridge", false) or int(road.get("layer", 0)) < 0 else 0


func entity_position(kind: String, id) -> Vector2:
	if _frame.is_empty():
		return Vector2.INF
	if kind == "train":
		for train in _frame["a"].get("trains", []):
			if train.get("id") == id and not train.get("cars", []).is_empty():
				return MapMath.point(origin, train["cars"][0][0], train["cars"][0][1])
		return Vector2.INF
	var key := "pedestrians" if kind == "pedestrian" else "npcs"
	var later := _by_id(_frame["b"].get(key, []))
	for row in _frame["a"].get(key, []):
		if row.get("id") == id:
			var p := StateBuffer.blend(row, later.get(id, row), _frame["t"], origin)
			return Vector2(p.x, p.y)
	if kind == "pedestrian":
		var later_npcs := _by_id(_frame["b"].get("npcs", []))
		for npc in _frame["a"].get("npcs", []):
			for person in npc.get("occupants", []):
				if person.get("id") == id:
					var p := StateBuffer.blend(npc, later_npcs.get(npc["id"], npc), _frame["t"], origin)
					return Vector2(p.x, p.y)
	return Vector2.INF


## The entity under a screen pixel. `project` maps (layer point, metres up, surface elevation) to the screen through
## the live camera (Buildings3D.project_marker), so picking works from every camera.
func entity_at(screen: Vector2, project: Callable) -> Dictionary:
	if _frame.is_empty() or underground:
		return {}
	var a: Dictionary = _frame["a"]
	var b: Dictionary = _frame["b"]
	for key in ["pedestrians", "npcs"]:
		var later := _by_id(b.get(key, []))
		var best := {}
		var distance := INF
		for row in a.get(key, []):
			if row.get("thief", false):  # thieves stay anonymous: not inspectable
				continue
			if key == "npcs" and not row.get("is_on_foot", false) and not drawn_as_vehicle(row):
				continue
			var p := StateBuffer.blend(row, later.get(row["id"], row), _frame["t"], origin)
			var at := Vector2(p.x, p.y)
			var on_foot: bool = key == "pedestrians" or row.get("is_on_foot", false)
			var elevation := float(deck_height.call(at, int(row.get("layer", 0)), not on_foot))
			var centre: Vector2 = project.call(at, 0.9 if on_foot else 0.8, elevation)
			if centre == Vector2.INF:
				continue
			var pixels := screen.distance_to(centre)
			var metre: float = centre.distance_to(project.call(at + Vector2.RIGHT, 0.9 if on_foot else 0.8, elevation))  # pixels per metre here
			var radius := 12.0 if on_foot else maxf(12.0, float(row.get("length_m", 4.5)) * metre * 0.5)
			if pixels <= radius and pixels < distance:
				best = {"kind": "pedestrian" if key == "pedestrians" else "npc", "id": row["id"]}
				distance = pixels
		if not best.is_empty():
			return best
	var later_trains := _by_id(b.get("trains", []))
	for train in a.get("trains", []):
		var next: Dictionary = later_trains.get(train["id"], train)
		for i in train.get("cars", []).size():
			var car: Array = train["cars"][i]
			var to: Array = next["cars"][i] if next.get("cars", []).size() == train["cars"].size() else car
			var centre := MapMath.point(origin, lerpf(car[0], to[0], _frame["t"]), lerpf(car[1], to[1], _frame["t"]))
			var along := _forward(lerp_angle(car[2], to[2], _frame["t"])) * float(car[3]) * 0.5
			var elevation := float(rail_height.call(centre))
			var near: Vector2 = project.call(centre - along, 1.5, elevation)
			var far: Vector2 = project.call(centre + along, 1.5, elevation)
			if near == Vector2.INF or far == Vector2.INF:
				continue
			var reach := maxf(12.0, near.distance_to(project.call(centre - along + Vector2.RIGHT, 1.5, elevation)) * 1.6)  # the car's width on screen, 12 px at least
			if screen.distance_to(Geometry2D.get_closest_point_to_segment(screen, near, far)) <= reach:
				return {"kind": "train", "id": train["id"]}
	return {}


## The job's target this frame (pickup or drop-off, as TaxiManager.get_current_target),
## or {} - shared with the screen-space arrow and compass (nav_overlay.gd).
static func current_target(state: Dictionary) -> Dictionary:
	var taxi: Dictionary = state.get("taxi", {})
	var passenger = taxi.get("current_passenger")
	if typeof(passenger) != TYPE_DICTIONARY:
		return {}
	match taxi.get("state", ""):
		"PICKUP", "WALKING":
			return passenger.get("pickup", {}).merged({"is_pickup": true})
		"DROPOFF":
			return passenger.get("dropoff", {}).merged({"is_pickup": false})
	return {}


## This frame's picture: main.gd calls it once per frame before placing
## the camera, so the camera and every drawn entity use the same sample.
## (Sampling in this node's own _process ran after main's - the camera then
## followed the previous frame's taxi: up to ~5 px of wobble at 30 km/h with
## uneven frame times, godot-08.)
var drop_traffic := false  # visual tests only: draw no server pedestrians or NPC cars
var extra_npcs: Array = []  # drawn as NPCs on top of the server's (visual_test.gd lineup)
var extra_trains: Array = []  # and trains (a lineup tram)
var extra_pedestrians: Array = []  # and people (visual_test.gd "bench_sitter")


func update_frame(delta: float) -> void:
	_clock += delta
	_frame = buffer.sample(now())
	if drop_traffic and not _frame.is_empty():  # a visual test's clear street (visual_test.gd): no other walkers or cars
		_frame = _frame.duplicate()
		for key in ["a", "b"]:
			var cleared: Dictionary = _frame[key].duplicate()
			cleared["npcs"] = []
			cleared["pedestrians"] = []
			_frame[key] = cleared
	if not (extra_npcs.is_empty() and extra_trains.is_empty() and extra_pedestrians.is_empty()) and not _frame.is_empty():  # a visual test's fixed lineup (visual_test.gd)
		_frame = _frame.duplicate()
		for key in ["a", "b"]:
			var state: Dictionary = _frame[key].duplicate()
			state["npcs"] = state.get("npcs", []) + extra_npcs
			state["trains"] = state.get("trains", []) + extra_trains
			state["pedestrians"] = state.get("pedestrians", []) + extra_pedestrians
			_frame[key] = state
	queue_redraw()
	if _reflectors != null and (reflectors_on or _reflectors_drawn):
		_reflectors.queue_redraw()
	if _trains != null:
		_trains.queue_redraw()
		_ferries.queue_redraw()
		_lay_track()


## The server says each tick whether the taxi marks the ground (state
## tire_mark: kind, intensity, front); the trail follows the drawn taxi,
## a point every 0.5 m or 4 degrees, at most 4000
## points (the oldest trails go, down to 3500); the oldest go once a
## viewport diagonal away.
func _lay_track() -> void:
	_tracks.z_index = TRACKS_UNDER_3D_Z if Buildings3D.current != null else -2  # 3D car bodies: the tracks go under them
	_ferries.z_index = TRACKS_UNDER_3D_Z if Buildings3D.current != null else -1  # and the ferries, under the cars on their decks
	if not is_equal_approx(_last_track_px, px_per_m):
		_last_track_px = px_per_m
		for trail in _trails:  # line widths are in pixels
			trail[2].queue_redraw()
	if _frame.is_empty():
		return
	var a: Dictionary = _frame["a"]
	var now := Time.get_ticks_msec() / 1000.0
	if _snow_clock > 0.0 and str(a.get("weather", {}).get("weather_type", "")) == "snow":
		_snowfall += now - _snow_clock  # fresh snow covers the tracks laid before it
		if _snowfall - _snow_drawn > 0.25:
			_snow_drawn = _snowfall
			_bury_tracks()
	_snow_clock = now
	var mark = a.get("tire_mark")
	if typeof(mark) != TYPE_DICTIONARY or a.get("on_foot", false):
		_last_track = null
		return
	var taxi := StateBuffer.blend(a["player"], _frame["b"].get("player", a["player"]), _frame["t"], origin)
	var at := Vector2(taxi.x, taxi.y)
	var kind := str(mark.get("kind", "rubber"))
	if _last_track == null or _trails.is_empty() or _trails[-1][0] != kind:
		_new_trail(kind, [])
	elif at.distance_to(_last_track[0]) < 0.5 and absf(angle_difference(taxi.z, _last_track[1])) < deg_to_rad(4.0):
		return
	elif _trails[-1][1].size() >= TRACK_SEGMENT:  # full: carry on in a new segment from its last point
		_new_trail(kind, [_trails[-1][1][-1]])
		_track_points += 1
	_trails[-1][1].append([at, taxi.z, float(mark.get("intensity", 1.0)), bool(mark.get("front", false)), _snowfall])
	_last_track = [at, taxi.z]
	_track_points += 1
	# Out of view is gone for good: tracks are looks only, never played back.
	var view_m := get_viewport_rect().size.length() / maxf(px_per_m, 0.001)
	while _trails.size() > 1 and _trails[0][1][-1][0].distance_to(at) > view_m:
		var gone: Array = _trails.pop_front()
		_track_points -= gone[1].size()
		gone[2].queue_free()
	if _track_points > 4000:
		while not _trails.is_empty() and _track_points > 3500:
			var oldest: Array = _trails.pop_front()
			_track_points -= oldest[1].size()
			oldest[2].queue_free()
	_trails[-1][2].queue_redraw()


func _new_trail(kind: String, points: Array) -> void:
	var node := Node2D.new()
	_tracks.add_child(node)
	var trail := [kind, points, node]
	node.draw.connect(_draw_trail.bind(trail))
	_trails.append(trail)


## How much of a track point fresh snow has covered, 0..1.
func _snow_cover(point: Array) -> float:
	return clampf((_snowfall - point[4]) / TRACK_SNOW_COVER_S, 0.0, 1.0)


## Fresh snow fades each segment as a whole (its modulate: no redraw) by its
## newest point, and a segment snowed over completely goes.
func _bury_tracks() -> void:
	for trail in _trails:
		var cover := _snow_cover(trail[1][-1])
		trail[2].modulate.a = 1.0 - cover
		if Buildings3D.opaque:
			trail[2].queue_redraw()  # the 3D track takes the fade on its redraw
		if cover >= 1.0:
			_track_points -= trail[1].size()
			trail[2].queue_free()
	_trails = _trails.filter(func(trail): return _snow_cover(trail[1][-1]) < 1.0)


## One trail segment's tyre lines: the rear axle (1.2 m behind the centre),
## the front one too where the fronts locked; faint to dark by intensity.
func _draw_trail(trail: Array) -> void:
	var started := Time.get_ticks_usec()
	var node: Node2D = trail[2]
	var style: Array = TRACK_STYLES.get(trail[0], TRACK_STYLES["rubber"])
	var points := PackedVector2Array()
	var colors := PackedColorArray()
	var previous = null
	for point in trail[1]:
		if previous != null:
			var color: Color = style[0].lerp(style[1], point[2])
			for axle: float in ([-1.2, 1.2] if point[3] else [-1.2]):
				for side: float in [-0.72, 0.72]:
					points.append(previous[0] + _forward(previous[1]) * axle + _right(previous[1]) * side)
					points.append(point[0] + _forward(point[1]) * axle + _right(point[1]) * side)
					colors.append(color)
		previous = point
	if Buildings3D.opaque and Buildings3D.current != null:  # --outdoor-3d: on the road in the 3D view, under the cars
		Buildings3D.current.track(node, points, colors, style[2], func(at: Vector2) -> float: return float(deck_height.call(at, 0)))
	elif not colors.is_empty():
		node.draw_multiline_colors(points, colors, maxf(_px(3.0), style[2]))
	preload("res://perf.gd").add("tracks_draw", Time.get_ticks_usec() - started)


func _process(_delta: float) -> void:
	view_rect = Buildings3D.view_rect(get_viewport_rect().size).grow(CULL_MARGIN_M)


var _reflectors_drawn := false


## Reflectors: at deep night a bright
## point on everyone not lit - not in the taxi's beam cone, not within 10 m
## of a working street light.
func _draw_reflectors() -> void:
	_reflectors_drawn = reflectors_on and not _frame.is_empty()
	var fx: Node = Buildings3D.current.fx("reflectors") if Buildings3D.opaque and Buildings3D.current != null else null
	if fx != null:
		fx.clear()
		fx.commit()  # nothing yet: hidden when the night ends
	if not _reflectors_drawn:
		return
	var a: Dictionary = _frame["a"]
	var b: Dictionary = _frame["b"]
	var t: float = _frame["t"]
	var taxi := StateBuffer.blend(a["player"], b.get("player", a["player"]), t, origin)
	var walkers: Array = []
	var later := _by_id(b.get("pedestrians", []))
	for ped in a.get("pedestrians", []):
		walkers.append(StateBuffer.blend(ped, later.get(ped["id"], ped), t, origin))
	var later_npcs := _by_id(b.get("npcs", []))
	for npc in a.get("npcs", []):
		if npc.get("is_on_foot", false):
			walkers.append(StateBuffer.blend(npc, later_npcs.get(npc["id"], npc), t, origin))
	if a.get("on_foot", false):
		walkers.append(StateBuffer.blend(a["player_pedestrian"], b.get("player_pedestrian", a["player_pedestrian"]), t, origin))
	var area := view_rect.grow(15.0 - CULL_MARGIN_M)
	for walker in walkers:
		var at := Vector2(walker.x, walker.y)
		if area.has_point(at) and not reflector_lit(at, Vector2(taxi.x, taxi.y), taxi.z) and not lamp_near.call(at, 10.0):
			if fx != null:  # a bright point on the walker's jacket, in the shared world
				fx.blob(_g(at, 1.0), 0.12, 0.12, Color8(255, 255, 245), 6)
			else:
				_circle(_reflectors, at, maxf(_px(1.0), 0.35), Color8(255, 255, 245))
	if fx != null:
		fx.commit()


## Owned dogs at the same interpolated positions used by the renderer.
func dogs() -> Array:
	var result: Array = []
	if _frame.is_empty():
		return result
	var later := _by_id(_frame["b"].get("pedestrians", []))
	for ped in _frame["a"].get("pedestrians", []):
		var dog: Dictionary = ped.get("dog", {})
		if dog.is_empty():
			continue
		var next: Dictionary = later.get(ped["id"], ped).get("dog", dog)
		var at := MapMath.point(origin, lerpf(float(dog["x"]), float(next.get("x", dog["x"])), _frame["t"]),
			lerpf(float(dog["y"]), float(next.get("y", dog["y"])), _frame["t"]))
		result.append([ped["id"], at])
	return result


## Driving NPCs: [[id, interpolated layer position, npc row], ...].
func npc_cars() -> Array:
	var cars: Array = []
	if _frame.is_empty():
		return cars
	var a: Dictionary = _frame["a"]
	var later := _by_id(_frame["b"].get("npcs", []))
	for npc in a.get("npcs", []):
		if npc.get("is_on_foot", false) or npc.get("state", "") in ["PARKED", "CRASHED"]:
			continue
		var p := StateBuffer.blend(npc, later.get(npc["id"], npc), _frame["t"], origin)
		cars.append([npc["id"], Vector2(p.x, p.y), npc])
	return cars


## In the taxi's headlight cone: ahead within
## 15 m, sideways within 1.5 m + 0.35 per metre ahead.
static func reflector_lit(at: Vector2, taxi: Vector2, heading: float) -> bool:
	var delta := at - taxi
	var ahead := delta.dot(_forward(heading))
	return ahead > 0.0 and ahead <= 15.0 and absf(delta.dot(_right(heading))) <= 1.5 + ahead * 0.35


## Headlight beams, in metres: two beams per vehicle
## with its engine on (the taxi first, then NPCs near the view, at most 80),
## each a quad and round cap: dipped 15 m, high 150 m across both lanes.
## Polygons in layer coordinates, from this frame's sample.
func headlight_beams() -> Array:
	var polygons: Array = []
	for source in headlight_sources():
		if source[5]:  # a train: two long, straight beams from its nose
			polygons.append_array(beam_polygons(source[0], source[1], source[2], source[4], true))
		else:
			polygons.append_array(beam_polygons(source[0], source[1], maxf(_px(3.0), source[2]), source[4], false, source[3]))
	return polygons


## Every shining headlight pair this frame, the taxi first: [centre (a
## train: behind its nose), heading, width, centre to the front bumper, beam
## length, is a train, height of its deck (step 5), one centred beam (a two-wheeler)] - the 2D beams' and the 3D spot lights' (buildings_3d.set_headlights) source.
func headlight_sources() -> Array:
	var sources: Array = []
	if _frame.is_empty():
		return sources
	var a: Dictionary = _frame["a"]
	var b: Dictionary = _frame["b"]
	var t: float = _frame["t"]
	var vehicles: Array = []  # [position, heading, width, is_npc, length]
	var player: Dictionary = a["player"]
	var road: Dictionary = a.get("road", {}) if typeof(a.get("road")) == TYPE_DICTIONARY else {}
	if player.get("engine_on", false):
		var p := StateBuffer.blend(player, b.get("player", player), t, origin)
		# Under a higher road: no beams - unless on a bridge itself.
		if road.get("bridge", false) or not covered.call(Vector2(p.x, p.y), int(road.get("layer", 0))):
			vehicles.append([Vector2(p.x, p.y), p.z, player.get("width_m", 1.8), false, player.get("length_m", 4.0),
				int(road.get("layer", 0)) if road.get("bridge", false) else 0])
	var later := _by_id(b.get("npcs", []))
	var area := view_rect.grow(HIGH_BEAM_M - CULL_MARGIN_M)
	for npc in a.get("npcs", []):
		if npc.get("is_on_foot", false) or npc.get("state", "") == "PARKED":
			continue
		var p := StateBuffer.blend(npc, later.get(npc["id"], npc), t, origin)
		var layer := int(npc.get("layer", 0))  # an NPC on a raised layer counts as on its bridge
		if area.has_point(Vector2(p.x, p.y)) and not underground and (layer > 0 or not covered.call(Vector2(p.x, p.y), layer)):
			vehicles.append([Vector2(p.x, p.y), p.z, npc.get("width_m", 1.8), true, npc.get("length_m", 4.0), layer,
				npc.get("vehicle_type", "") in TWO_WHEELERS])
	var shown := view_rect.grow(HIGH_BEAM_M - CULL_MARGIN_M)
	for vehicle in vehicles:
		if sources.size() >= 80:
			break
		var c: Vector2 = vehicle[0]
		if not shown.has_point(c):
			continue
		var length := beam_length(lamp_near.call(c, 22.0), oncoming(vehicle, vehicles))
		sources.append([c, vehicle[1], vehicle[2], vehicle[4] * 0.5, length, false, float(deck_height.call(c, vehicle[5])),
			vehicle.size() > 6 and vehicle[6]])
	if not underground:
		var later_trains := _by_id(b.get("trains", []))
		for train in a.get("trains", []):
			var nose := train_nose(train, later_trains.get(train["id"], train), t, origin)
			if not nose.is_empty() and shown.grow(TRAIN_BEAM_M).has_point(nose[0]):
				sources.append([nose[0], nose[1], RS.TRAIN_WIDTH_M, 0.0, TRAIN_BEAM_M, true])
	return sources


const TRAIN_BEAM_M := 60.0
const HIGH_BEAM_M := 150.0


## A train's headlights: two long beams from the nose of its lead car (the
## first car, facing the way it runs), standing or moving; [] without cars.
static func train_beams(train: Dictionary, next: Dictionary, t: float, origin: Vector2) -> Array:
	var nose := train_nose(train, next, t, origin)
	return [] if nose.is_empty() else beam_polygons(nose[0], nose[1], RS.TRAIN_WIDTH_M, TRAIN_BEAM_M, true)


## Where a train's beams start (just behind its lead car's nose) and its heading: [position, heading], [] without cars.
static func train_nose(train: Dictionary, next: Dictionary, t: float, origin: Vector2) -> Array:
	var cars: Array = train.get("cars", [])
	if cars.is_empty():
		return []
	var car: Array = cars[0]
	if str(car[4]) == "ferry":  # no train headlights
		return []
	var to: Array = next.get("cars", cars)[0] if not next.get("cars", []).is_empty() else car
	var heading := lerp_angle(float(car[2]), float(to[2]), t)
	var f := _forward(heading)
	var nose := MapMath.point(origin, lerpf(car[0], to[0], t), lerpf(car[1], to[1], t)) + f * float(car[3]) / 2.0
	return [nose - f * (1.0 + RS.TRAIN_WIDTH_M * 0.55), heading]


## Automatic high beam, the taxi's as every NPC's: 150 m on a dark road, dipped to 15 m within 22 m of a street
## light or with a vehicle coming the other way.
static func beam_length(near_street_light: bool, has_oncoming: bool) -> float:
	return 15.0 if near_street_light or has_oncoming else HIGH_BEAM_M


## Another vehicle within high-beam reach ahead, heading the other way.
static func oncoming(vehicle: Array, vehicles: Array) -> bool:
	var f := _forward(vehicle[1])
	for other in vehicles:
		if other == vehicle:
			continue
		var delta: Vector2 = other[0] - vehicle[0]
		var distance := delta.length()
		if distance > 0.1 and distance <= HIGH_BEAM_M and delta.dot(f) / distance > 0.2 and f.dot(_forward(other[1])) < -0.5:
			return true
	return false


## One vehicle's two beams and caps (a quad and a circle per side).
## half_length: centre to the front bumper (a bus's lamps are 5.5 m ahead, not a car's 2).
static func beam_polygons(c: Vector2, heading: float, width: float, length: float, straight := false, half_length := 0.0) -> Array:
	var f := _forward(heading)
	var r := _right(heading)
	var front := c + f * maxf(1.0 + width * 0.55, half_length)
	var high := not straight and length > 15.0
	var polygons: Array = []
	var lamps := []
	var tips := []
	for side: float in [-1.0, 1.0]:
		var side_v := r * side
		var lamp := front + side_v * width * 0.35
		# Keep left/right endpoints ordered: crossed tips overlap the additive beams.
		var tip := c + f * length + r * (2.25 if side < 0.0 else 3.0)  # kerb bias
		if high:
			tip = c + f * length  # High beams illuminate both lanes, without the dipped beam's kerb bias.
		var near := lamp + side_v * minf(4.5 * 0.08, width * 0.10)
		if straight:  # a train's: straight ahead, each from just past the centre line outward - they overlap over the track
			tip = c + f * length - side_v * 0.5
			near = lamp - side_v * (width * 0.35 + 0.3)
		var far_width := 22.5 if high else 4.5 * 1.7
		polygons.append(PackedVector2Array([lamp, near, tip + side_v * far_width, tip]))
		lamps.append(lamp)
		tips.append(tip)
		var cap := PackedVector2Array()
		for i in 12:
			cap.append(tip + side_v * far_width * 0.5 + Vector2(cos(TAU * i / 12.0), sin(TAU * i / 12.0)) * far_width * 0.5)
		polygons.append(cap)
	# Between the two beams: lit too (the road straight ahead was a dark wedge).
	polygons.append(PackedVector2Array([lamps[0], lamps[1], tips[1], tips[0]]))
	return polygons


## The taxi's roof sign is lit while it is free for a fare, off with a fare
## on (from the job until the drop-off).
static func taxi_sign_lit(taxi: Dictionary) -> bool:
	return not (taxi.get("current_passenger") is Dictionary)


## NPC vehicles drawn as vehicles: not police (their own look), not
## drivers on foot, nor the far level-of-detail band.
static func drawn_as_vehicle(npc: Dictionary) -> bool:
	return not npc.get("is_police", false) and not npc.get("is_on_foot", false) and npc.get("lod_level", 0) < 2


static func is_reversing(speed: float) -> bool:
	return speed < -0.05


func _by_id(items: Array) -> Dictionary:
	var found := {}
	for item in items:
		found[item["id"]] = item
	return found


## Screen pixels -> metres at the current zoom.
func _px(pixels: float) -> float:
	return pixels / px_per_m


static func _forward(heading: float) -> Vector2:
	return Vector2(cos(heading), -sin(heading))


static func _right(heading: float) -> Vector2:
	return Vector2(sin(heading), cos(heading))


## Vehicle-local rectangle (+long is forward, +lat is the vehicle's right side), as a polygon.
## A quad across the car: `front_half` wide at `front`, `rear_half` at `rear`.
static func _trapezoid(c: Vector2, f: Vector2, r: Vector2, front: float, rear: float, front_half: float, rear_half: float) -> PackedVector2Array:
	return PackedVector2Array([c + f * front + r * front_half, c + f * front - r * front_half,
		c + f * rear - r * rear_half, c + f * rear + r * rear_half])


static func _rect(c: Vector2, f: Vector2, r: Vector2, front: float, rear: float, half_width: float) -> PackedVector2Array:
	return PackedVector2Array([c + f * front + r * half_width, c + f * front - r * half_width,
		c + f * rear - r * half_width, c + f * rear + r * half_width])


func _poly(points: PackedVector2Array, fill: Color, outline = null, width := -1.0) -> void:
	if _tint != null:  # a vehicle's: lit by its own light, drawn on _cars
		_car_shapes.append(["poly", points, _lit(fill), _lit(outline) if outline != null else null, width])
		return
	if not drawable(points):
		return
	draw_colored_polygon(points, fill)
	if outline != null:
		var closed := points.duplicate()
		closed.append(points[0])
		draw_polyline(closed, outline, width)


## A vehicle body by type (two-wheelers a body and rider),
## then its lamps (_draw_vehicle_lights).
## A vehicle's light: the world's ambient plus the street light on it, the
## LED pool's colour - its colours are multiplied by this (drawn unshaded),
## so under a lamp a yellow taxi is a brighter yellow, not the night's grey
## olive; white by day.
static func vehicle_light(light: float, ambient_color: Color) -> Color:
	var lamp := Color(1.0, 0.93, 0.78) * (maxf(light, 0.0) * STREET_LIGHT_ON_VEHICLES)
	return Color(minf(ambient_color.r + lamp.r, 1.0), minf(ambient_color.g + lamp.g, 1.0), minf(ambient_color.b + lamp.b, 1.0))


## A lamp's soft halo: a fan bright at `at` (glow[0] × level), nothing at
## glow[1] metres; none by day.
static func lamp_glow(at: Vector2, glow: Array, level: float, points: PackedVector2Array,
		colors: PackedColorArray, triangles: PackedInt32Array) -> void:
	if level <= 0.01:
		return
	var centre := points.size()
	points.append(at)
	colors.append(Color(glow[0] * level, 1.0))
	for k in GLOW_STEPS:
		var angle := TAU * k / GLOW_STEPS
		points.append(at + Vector2(cos(angle), sin(angle)) * float(glow[1]))
		colors.append(Color(0, 0, 0, 1))
		triangles.append_array(PackedInt32Array([centre, centre + 1 + k, centre + 1 + (k + 1) % GLOW_STEPS]))


func _vehicle(c: Vector2, heading: float, length: float, width: float, color: Color, kind: String,
		is_taxi: bool, engine_on: bool, braking: bool, reversing: bool, turn_signal: String, signal_elapsed: float, fallen := false,
		under := false, layer := 0) -> void:
	_tint = vehicle_light(light_level * float(light_at.call(c)), ambient)  # lit by the street lights it stands under
	_under = under and not Buildings3D.opaque  # --outdoor-3d: in 3D at its own height, the deck above it hides it
	_layer = layer
	if Buildings3D.opaque:
		under = false
	var shapes := _car_shapes
	var lamps := _lamp_polys
	var level := light_level
	if under:  # under a bridge: drawn below its deck, lamps and all; no halos (they'd shine through it)
		_car_shapes = _under_shapes
		_lamp_polys = _under_lamps
		light_level = 0.0  # in the body only the halos read it
	_vehicle_body(c, heading, length, width, color, kind, is_taxi, engine_on, braking, reversing, turn_signal, signal_elapsed, fallen)
	_car_shapes = shapes
	_lamp_polys = lamps
	light_level = level
	_tint = null


static func _paint(node: Node2D, shapes: Array) -> void:
	for shape in shapes:
		match shape[0]:
			"poly":
				var indices := body_triangles(shape[1])
				if indices.is_empty():
					continue
				RenderingServer.canvas_item_add_triangle_array(node.get_canvas_item(), indices, shape[1], PackedColorArray([shape[2]]))
				if shape[3] != null:
					var closed: PackedVector2Array = shape[1].duplicate()
					closed.append(shape[1][0])
					node.draw_polyline(closed, shape[3], shape[4])
			"circle":
				_circle(node, shape[1], shape[2], shape[3])
			"line":
				node.draw_line(shape[1], shape[2], shape[3], shape[4])


## Body parts are convex: avoid the polygon triangulator's coordinate precision limits.
static func body_triangles(points: PackedVector2Array) -> PackedInt32Array:
	var indices := PackedInt32Array()
	if not drawable(points):
		return indices
	for i in range(1, points.size() - 1):
		indices.append_array(PackedInt32Array([0, i, i + 1]))
	return indices


## Lamps are quads already: submit their two triangles directly, avoiding
## Godot's polygon triangulator for sub-pixel shapes far from the origin.
static func lamp_mesh(lamps: Array) -> Array:
	var points := PackedVector2Array()
	var colors := PackedColorArray()
	var triangles := PackedInt32Array()
	for lamp in lamps:
		if lamp[0].size() != 4 or not drawable(lamp[0]):
			continue
		var base := points.size()
		points.append_array(lamp[0])
		colors.append_array(PackedColorArray([lamp[1], lamp[1], lamp[1], lamp[1]]))
		triangles.append_array(PackedInt32Array([base, base + 1, base + 2, base, base + 2, base + 3]))
	return [points, colors, triangles]


static func _paint_lamps(node: Node2D, lamps: Array) -> void:
	var mesh := lamp_mesh(lamps)
	if not mesh[2].is_empty():
		RenderingServer.canvas_item_add_triangle_array(node.get_canvas_item(), mesh[2], mesh[0], mesh[1])


## A polygon Godot can triangulate: finite points, some area. A lamp or a
## body part shrunk to a line (no width, a bad heading) is skipped instead
## of "Invalid polygon data, triangulation failed".
static func drawable(points: PackedVector2Array) -> bool:
	if points.size() < 3:
		return false
	# Points are 32-bit floats kilometres from the origin (~0.5 mm steps at
	# 5 km): a tiny lamp there that passes fixed limits still fails Godot's
	# triangulation. The limits grow with the distance - 5 mm at 5 km.
	var tolerance := maxf(1e-4, (absf(points[0].x) + absf(points[0].y)) * 1e-6)
	var tolerance_sq := tolerance * tolerance
	var winding := 0.0
	for i in points.size():
		var a := points[i]
		var b := points[(i + 1) % points.size()]
		var c := points[(i + 2) % points.size()]
		if not (is_finite(a.x) and is_finite(a.y)) or a.distance_squared_to(b) <= tolerance_sq:
			return false
		var cross := (b - a).cross(c - b)
		if absf(cross) <= tolerance_sq:
			return false
		if winding == 0.0:
			winding = signf(cross)
		elif cross * winding < 0.0:
			return false
	return true


func _lit(color: Color) -> Color:
	return Color(minf(color.r * _tint.r, 1.0), minf(color.g * _tint.g, 1.0), minf(color.b * _tint.b, 1.0), color.a)


## A trailer's body between two states: [x, y, heading, length, width, kind].
func _trailer(a: Array, b: Array, t: float) -> void:
	var c := Vector2(lerpf(a[0], b[0], t) - origin.x, -(lerpf(a[1], b[1], t) - origin.y))
	if Buildings3D.opaque and Buildings3D.current != null:  # step 6: a 3D caravan, its tail lights with its tow's engine
		Buildings3D.current.vehicle("trailer", c, lerp_angle(a[2], b[2], t), float(a[3]), float(a[4]), Color.WHITE, Buildings3D.LAMPS_ON)
		return
	_tint = vehicle_light(light_level * float(light_at.call(c)), ambient)  # lit like a vehicle (_vehicle)
	_trailer_body(c, lerp_angle(a[2], b[2], t), float(a[3]), float(a[4]), str(a[5]))
	_tint = null


## A caravan from above: the white body, its window and stripes, the
## drawbar reaching forward to the hitch, and its own tail lights.
func _trailer_body(c: Vector2, heading: float, length: float, width: float, _kind: String) -> void:
	var f := _forward(heading)
	var r := _right(heading)
	var hl := length * 0.5
	var hw := width * 0.5
	var box := Color8(238, 234, 220)
	_car_shapes.append(["line", c + f * hl, c + f * (hl + 0.9), _lit(Color8(165, 168, 162)), maxf(_px(1.5), hw * 0.14)])  # the drawbar
	_poly(_rect(c, f, r, hl, -hl, hw), box, RS.OUTLINE)
	_poly(_rect(c, f, r, hl * 0.92, -hl * 0.92, hw * 0.84), box.lightened(0.05))
	_poly(_rect(c, f, r, hl * 0.55, hl * 0.2, hw * 0.34), Color8(120, 150, 160))  # the roof window
	for side: float in [1.0, -1.0]:
		_car_shapes.append(["line", c + f * hl * 0.9 + r * hw * 0.8 * side, c - f * hl * 0.9 + r * hw * 0.8 * side,
			_lit(Color8(156, 108, 66)), maxf(_px(1.0), hw * 0.07)])
		_poly(_rect(c - f * hl * 0.97 + r * hw * 0.7 * side, f, r, hl * 0.03, -hl * 0.03, hw * 0.16), Color8(183, 45, 39))  # tail lights


func _vehicle_body(c: Vector2, heading: float, length: float, width: float, color: Color, kind: String,
		is_taxi: bool, engine_on: bool, braking: bool, reversing: bool, turn_signal: String, signal_elapsed: float, fallen := false) -> void:
	length = maxf(length, _px(5.0))
	width = maxf(width, _px(2.5))
	if Buildings3D.opaque and Buildings3D.current != null and kind in VEHICLES_3D:  # step 6: every vehicle in the 3D view
		var pose := body_pose(c, heading, length, width, _layer, "taxi" if _driven else vehicle_id)
		if log_poses:
			pose_log.append([kind, c, _layer, vehicle_id, false])
		if absf(pose.y) >= absf(float(last_pitch.get(kind, 0.0))):
			last_pitch[kind] = pose.y
		var extra := {"riding": engine_on and not fallen, "fallen": fallen, "plough": ploughing and kind == "tractor",
			"beacon": ploughing and kind == "tractor" and fmod(_clock, 0.8) < 0.4}
		if kind in Buildings3D.MODEL_VARIANTS or kind == "motorcycle":  # the model variant, and the rider's look, come from the id
			extra["id"] = vehicle_id
		if kind == "bicycle" and engine_on and not fallen:
			extra["phase"] = _crank_phase(vehicle_id, c)
		Buildings3D.current.vehicle(kind, c, heading, length, width, color, lamp_bits(engine_on, braking, reversing, turn_signal, signal_elapsed),
			pose.x, extra, Vector2(pose.y, pose.z))
		return
	var f := _forward(heading)
	var r := _right(heading)
	var hl := length * 0.5
	var hw := width * 0.5
	if kind == "bicycle":  # tyres, frame, bars; the rider (in `color`) only while riding (engine_on: not PARKED)
		var tyre := _lit(Color8(28, 28, 28))
		var thin := maxf(_px(1.0), hl * 0.12)
		var flat := fallen
		if flat:  # lying on its side, the rider gone (a pedestrian beside it)
			f = _forward(heading - PI / 2.0)
			r = _right(heading - PI / 2.0)
		for end: float in [0.62, -0.62]:
			_car_shapes.append(["line", c + f * hl * (end + 0.33), c + f * hl * (end - 0.33), tyre, maxf(_px(1.5), hw * 0.55)])
		_car_shapes.append(["line", c + f * hl * 0.62, c - f * hl * 0.62, _lit(color.darkened(0.25)), thin])  # frame
		_car_shapes.append(["line", c + f * hl * 0.5 + r * hw * 0.9, c + f * hl * 0.5 - r * hw * 0.9, tyre, thin])  # handlebar
		if engine_on and not flat:
			_poly(_rect(c - f * hl * 0.05, f, r, hl * 0.28, -hl * 0.32, hw * 0.95), color, RS.OUTLINE)  # back and shoulders
			_car_shapes.append(["circle", c + f * hl * 0.18, hw * 0.55, _lit(Color8(236, 196, 160))])  # head
		return
	if kind == "e_scooter":  # small wheels, a deck in the rental fleet's green, the stem and bars; the standing rider (in `color`) while ridden
		if fallen:  # lying on its side, the rider gone
			f = _forward(heading - PI / 2.0)
			r = _right(heading - PI / 2.0)
		var tyre := _lit(Color8(28, 28, 28))
		var thin := maxf(_px(1.0), hl * 0.1)
		for end: float in [0.78, -0.78]:
			_car_shapes.append(["line", c + f * hl * (end + 0.18), c + f * hl * (end - 0.18), tyre, maxf(_px(1.5), hw * 0.4)])
		_poly(_rect(c, f, r, hl * 0.62, -hl * 0.72, hw * 0.32), _lit(Color8(40, 160, 110)), RS.OUTLINE)  # the deck
		_car_shapes.append(["line", c + f * hl * 0.78 + r * hw, c + f * hl * 0.78 - r * hw, tyre, thin])  # handlebar
		if engine_on and not fallen:  # feet on the deck, arms forward to the bars
			_car_shapes.append(["line", c + f * hl * 0.15 + r * hw * 0.5, c + f * hl * 0.72 + r * hw * 0.85, _lit(color), thin])
			_car_shapes.append(["line", c + f * hl * 0.15 - r * hw * 0.5, c + f * hl * 0.72 - r * hw * 0.85, _lit(color), thin])
			_poly(_rect(c, f, r, hl * 0.28, -hl * 0.12, hw * 0.95), color, RS.OUTLINE)  # back and shoulders
			_car_shapes.append(["circle", c + f * hl * 0.1, hw * 0.55, _lit(Color8(236, 196, 160))])  # head
		return
	if kind in TWO_WHEELERS:  # a motorbike from above: tyres, tank in its paint, seat, bars; the rider while ridden
		if fallen:  # lying on its side, the rider gone
			f = _forward(heading - PI / 2.0)
			r = _right(heading - PI / 2.0)
		var tyre := _lit(Color8(26, 26, 26))
		var dark := _lit(Color8(40, 40, 42))
		var thin := maxf(_px(1.0), hw * 0.12)
		_car_shapes.append(["line", c - f * hl * 0.98, c - f * hl * 0.42, tyre, maxf(_px(2.0), hw * 0.55)])  # the fat rear tyre
		_car_shapes.append(["line", c + f * hl * 0.98, c + f * hl * 0.52, tyre, maxf(_px(1.5), hw * 0.42)])
		_poly(PackedVector2Array([c + f * hl * 0.52 + r * hw * 0.30, c + f * hl * 0.52 - r * hw * 0.30, c - f * hl * 0.10 - r * hw * 0.62,
			c - f * hl * 0.55 - r * hw * 0.45, c - f * hl * 0.55 + r * hw * 0.45, c - f * hl * 0.10 + r * hw * 0.62]), color, RS.OUTLINE)  # tank and tail
		_poly(_rect(c, f, r, -hl * 0.08, -hl * 0.50, hw * 0.34), dark)  # the seat
		_car_shapes.append(["line", c + f * hl * 0.48 + r * hw, c + f * hl * 0.48 - r * hw, dark, thin])  # handlebar
		_poly(_rect(c, f, r, hl * 0.99, hl * 0.86, hw * 0.22), _lit(Color8(250, 240, 200)) if engine_on else _lit(Color8(170, 170, 160)))  # headlight
		_poly(_rect(c, f, r, -hl * 0.86, -hl * 0.96, hw * 0.22), Color8(255, 60, 50) if braking else Color8(150, 35, 30))  # tail light
		if engine_on and not fallen:  # the rider: arms to the bars, back and shoulders, a helmet in the bike's paint
			var jacket := _lit(Color8(34, 34, 38))
			for side: float in [1.0, -1.0]:
				_car_shapes.append(["line", c + f * hl * 0.05 + r * hw * 0.62 * side, c + f * hl * 0.46 + r * hw * 0.85 * side, jacket, maxf(_px(1.0), hw * 0.2)])
			_poly(_rect(c, f, r, hl * 0.12, -hl * 0.30, hw * 0.78), jacket, RS.OUTLINE)
			_car_shapes.append(["circle", c + f * hl * 0.16, hw * 0.48, _lit(color.lightened(0.15))])
			_car_shapes.append(["line", c + f * hl * 0.30 + r * hw * 0.28, c + f * hl * 0.30 - r * hw * 0.28, _lit(Color8(20, 24, 30)), maxf(_px(1.0), hw * 0.14)])  # visor
		return
	match kind:
		"bus":
			var body := PackedVector2Array([c + f * hl + r * hw * 0.72, c + f * hl - r * hw * 0.72, c + f * hl * 0.9 - r * hw,
				c - f * hl - r * hw, c - f * hl + r * hw, c + f * hl * 0.9 + r * hw])
			_poly(body, color, RS.OUTLINE)
			var detail := color.darkened(28.0 / 255.0)
			for hatch: float in [hl * 0.55, -hl * 0.62]:
				_poly(_rect(c, f, r, hatch + hl * 0.07, hatch - hl * 0.07, hw * 0.30), detail, Color8(30, 30, 30))
			_poly(_rect(c, f, r, hl * 0.05, -hl * 0.26, hw * 0.28), detail, Color8(30, 30, 30))
		"tractor":  # big rear wheels, small front ones, a narrow bonnet, the cab over the rear axle
			var tyre := Color8(25, 25, 25)
			for side: float in [1.0, -1.0]:
				_poly(_rect(c + r * hw * 0.80 * side, f, r, -hl * 0.20, -hl * 0.90, hw * 0.20), tyre)
				_poly(_rect(c + r * hw * 0.62 * side, f, r, hl * 0.90, hl * 0.50, hw * 0.13), tyre)
			_poly(_rect(c, f, r, hl, -hl * 0.10, hw * 0.36), color, RS.OUTLINE)
			_poly(_rect(c, f, r, -hl * 0.05, -hl * 0.95, hw * 0.58), color, RS.OUTLINE)
			_poly(_rect(c, f, r, -hl * 0.15, -hl * 0.85, hw * 0.48), RS.WINDSHIELD)
			_poly(_rect(c, f, r, -hl * 0.30, -hl * 0.72, hw * 0.40), color.darkened(0.12))
			if ploughing:  # an angled blade ahead, wider than the tractor, and the amber beacon on the cab
				_poly(PackedVector2Array([c + f * hl * 1.30 + r * hw * 1.2, c + f * hl * 1.16 + r * hw * 1.2,
					c + f * hl * 1.02 - r * hw * 1.2, c + f * hl * 1.16 - r * hw * 1.2]), Color8(240, 150, 20), RS.OUTLINE)
				_car_shapes.append(["line", c + f * hl * 1.02, c + f * hl * 0.9, _lit(Color8(60, 60, 60)), maxf(_px(1.0), hw * 0.12)])
				var beacon := _rect(c - f * hl * 0.5, f, r, hl * 0.08, -hl * 0.08, hw * 0.12)
				if fmod(_clock, 0.8) < 0.4:
					_lamp_polys.append([beacon, RS.TURN_SIGNAL])  # unshaded: it shines at night
				else:
					_poly(beacon, RS.TURN_SIGNAL.darkened(0.5))
		"camper_van":  # a motorhome: a van cab in its own colour, the long white living box over it
			var box := Color8(238, 234, 220)
			_poly(_rect(c, f, r, hl, -hl, hw), box, RS.OUTLINE)
			_poly(_rect(c, f, r, hl, hl * 0.62, hw * 0.92), color, RS.OUTLINE)  # the cab's bonnet
			_poly(_trapezoid(c, f, r, hl * 0.62, hl * 0.46, hw * 0.84, hw * 0.88), RS.WINDSHIELD)
			_poly(_rect(c, f, r, hl * 0.4, -hl * 0.92, hw * 0.86), box.lightened(0.05))
			_poly(_rect(c, f, r, hl * 0.05, -hl * 0.25, hw * 0.34), Color8(120, 150, 160))  # the roof window
			_poly(_rect(c, f, r, -hl * 0.45, -hl * 0.6, hw * 0.3), Color8(186, 185, 170))  # a roof vent
			for side: float in [1.0, -1.0]:  # the stripe along its side
				_car_shapes.append(["line", c + f * hl * 0.42 + r * hw * 0.93 * side, c - f * hl * 0.95 + r * hw * 0.93 * side,
					_lit(color.darkened(0.1)), maxf(_px(1.0), hw * 0.08)])
		"truck":
			_poly(_rect(c, f, r, hl * 0.18, -hl, hw), color, RS.OUTLINE)
			_poly(_rect(c, f, r, hl * 0.08, -hl * 0.86, hw * 0.78), color.lightened(28.0 / 255.0))
			_poly(_rect(c, f, r, hl, hl * 0.24, hw * 0.92), color, RS.OUTLINE)
			_poly(_rect(c, f, r, hl * 0.72, hl * 0.52, hw * 0.72), RS.TRUCK_WINDSHIELD)
			_car_shapes.append(["line", c + f * hl * 0.20 - r * hw, c + f * hl * 0.20 + r * hw, _lit(Color8(35, 35, 35)), _px(2.0)])
		_:
			# A car from above: body, the roof in its own (darker) colour, the
			# windshield sloping down to the bonnet, the smaller rear window,
			# and on a taxi the roof light - lit while a fare is on.
			var shape: Array = VAN_SHAPE if kind == "van" else CAR_SHAPES[0 if is_taxi else body_style % CAR_SHAPES.size()]
			var cars_3d: Node2D = Buildings3D.current
			if cars_3d != null and not _under and not fallen:  # godot-cars-3d: the body in the 3D view
				if is_taxi and cars_3d.windshield_on and not cars_3d.chase_on and not first_person:
					return  # the camera is inside this body
				var lit := engine_on and taxi_sign_on
				var lamps := lamp_bits(engine_on, braking, reversing, turn_signal, signal_elapsed)
				var tilt := Vector2.ZERO
				var height := 0.0
				if Buildings3D.opaque:  # visual stance from the road under the wheels, eased so it doesn't jitter
					var in_air: bool = _driven and bool(_player_air[2])
					var pose := body_pose(c, heading, length, width, _layer, "taxi" if _driven else vehicle_id, Callable(), in_air)
					if log_poses:
						pose_log.append(["car", c, _layer, vehicle_id, false])
					height = pose.x
					tilt = Vector2(pose.y, pose.z)
					if _driven:  # the driven vehicle may leave the road over a crest or a bump: the hop is the server's (vertical.py)
						air_height = float(_player_air[0]) if in_air else 0.0
						height += air_height
						if in_air:
							var counters: Dictionary = preload("res://perf.gd").counters
							counters["airborne_frames"] = counters.get("airborne_frames", 0) + 1
						else:  # the landing bump: nose down, body squats
							var squat := landing_squat(float(_player_air[1]))
							height -= squat.x
							tilt.x -= squat.y
				cars_3d.car(c, heading, length, width, color, shape, (2 if lit else 1) if is_taxi else 0, lamps,
					height, tilt, null if is_taxi else vehicle_id)
				if Buildings3D.opaque:  # --outdoor-3d: its lamps are emissive parts of the body, the beams 3D lights
					return
				if is_taxi and lit:
					lamp_glow(c - f * hl * 0.14, TAXI_SIGN_GLOW, light_level, glow_points, glow_colors, glow_triangles)
			else:
				_car_body_2d(c, f, r, hl, hw, color, shape, is_taxi, engine_on)
	_vehicle_lamps(c, f, r, length, width, hl, hw, engine_on, braking, reversing, turn_signal, signal_elapsed)


const TILT_EASE_S := 0.058  # the stance eases toward the slope with this time constant (0.25 per frame at 60 Hz)
const POSE_RANGE_M := 120.0  # farther from the camera than this a body stays level: its wheels are not looked up


var _rolled := {}  # bicycle id -> [last position, metres rolled]: its crank phase


## The server's hop of the player's car between two snapshots (vertical.py): [air_height m, land_bump 0..1, airborne].
static func player_air(player: Dictionary, later: Dictionary, t: float) -> Array:
	return [lerpf(float(player.get("air_height", 0.0)), float(later.get("air_height", player.get("air_height", 0.0))), t),
		lerpf(float(player.get("land_bump", 0.0)), float(later.get("land_bump", 0.0)), t), bool(player.get("airborne", false)) or bool(later.get("airborne", false))]


## The landing jolt of the body: (how far it squats in m, how far its nose dips in rad), from the server's land_bump
## clamped to 0..1: at most 0.08 m and 0.1 rad, and nothing when land_bump has decayed.
static func landing_squat(land_bump: float) -> Vector2:
	var land := clampf(land_bump, 0.0, 1.0)
	return Vector2(0.08 * land, 0.1 * land)


## A bicycle's crank pose (0..CRANK_PHASES - 1) from the distance it has rolled, so the legs turn with the wheels.
func _crank_phase(id: Variant, at: Vector2) -> int:
	if _rolled.size() > 512:
		_rolled.clear()
	var row: Array = _rolled.get(id, [at, 0.0])
	if row[0].distance_to(at) < 5.0:  # a teleport or a respawn does not count as riding
		row[1] += row[0].distance_to(at)
	row[0] = at
	_rolled[id] = row
	return int(fmod(float(row[1]) * Buildings3D.CRANK_PER_M, 1.0) * Buildings3D.CRANK_PHASES)


## A drawn body's (height, pitch, roll) on the ground under it: the surface at its centre, and the stance its four
## wheel points give (Buildings3D.wheel_tilt), eased over TILT_EASE_S so it doesn't jitter (at once for a body seen first). `ground` (Callable(point) -> height)
## replaces the deck_height lookup by `layer` (rails, water). `hold`: keep the last stance (the car in the air). Beyond
## POSE_RANGE_M of the camera: level, and no wheel lookups (4 per body within it, counted as pose_lookups).
func body_pose(c: Vector2, heading: float, length: float, width: float, layer: int, id: Variant, ground := Callable(), hold := false, delta := 0.0) -> Vector3:
	var surface := ground if ground.is_valid() else func(p: Vector2) -> float: return float(deck_height.call(p, layer))
	var counters: Dictionary = preload("res://perf.gd").counters
	counters["bodies_posed"] = counters.get("bodies_posed", 0) + 1
	var tilt: Vector2 = _tilts.get(id, Vector2.ZERO)
	var b3: Node2D = Buildings3D.current
	if not hold:
		if id is String and id == "taxi" or b3 == null or c.distance_to(b3.windshield_at if b3.windshield_on else Buildings3D.view_centre) <= POSE_RANGE_M:
			if _tilts.size() > 512:  # ponytail: forget all, prune by seen-this-frame if it ever pops visibly
				_tilts.clear()
			counters["pose_lookups"] = counters.get("pose_lookups", 0) + 4
			var target := Buildings3D.wheel_tilt(c, heading, length, width, surface)
			# A body seen for the first time stands at its slope at once (it used to ease up from level); after that the stance
			# eases with a time constant, so how far a moving car lags its slope does not depend on the frame rate.
			var dt := delta if delta > 0.0 else get_process_delta_time()
			tilt = tilt.lerp(target, 1.0 - exp(-(dt if dt > 0.0 else 1.0 / 60.0) / TILT_EASE_S)) if _tilts.has(id) else target
			_tilts[id] = tilt
		else:
			tilt = Vector2.ZERO
			_tilts.erase(id)
	return Vector3(float(surface.call(c)), tilt.x, tilt.y)


## Step 6 (--outdoor-3d): the kinds buildings_3d.vehicle builds (cars, vans and taxis: car()).
const VEHICLES_3D := ["bus", "truck", "tractor", "camper_van", "motorcycle", "bicycle", "e_scooter"]


## A vehicle's lamps lit now, as buildings_3d's LAMPS_* bits.
static func lamp_bits(engine_on: bool, braking: bool, reversing: bool, turn_signal: String, signal_elapsed: float) -> int:
	var signal_on := turn_signal != "" and RS.signal_lit(signal_elapsed)
	return (Buildings3D.LAMPS_ON if engine_on else 0) | (Buildings3D.LAMPS_BRAKE if braking else 0) \
		| (Buildings3D.LAMPS_REVERSE if reversing else 0) \
		| (Buildings3D.LAMPS_LEFT if signal_on and turn_signal in ["left", "hazard"] else 0) \
		| (Buildings3D.LAMPS_RIGHT if signal_on and turn_signal in ["right", "hazard"] else 0)


func _car_body_2d(c: Vector2, f: Vector2, r: Vector2, hl: float, hw: float, color: Color, shape: Array, is_taxi: bool, engine_on: bool) -> void:
	_poly(_rect(c, f, r, hl, -hl, hw), color, RS.OUTLINE)
	var glass_front: float = shape[0]
	var roof_front: float = shape[1]
	var roof_rear: float = shape[2]
	var glass_rear: float = shape[3]
	var roof_half: float = shape[4]
	_poly(_trapezoid(c, f, r, hl * glass_front, hl * roof_front, hw * 0.86, hw * roof_half), RS.WINDSHIELD)
	_poly(_rect(c, f, r, hl * roof_front, hl * roof_rear, hw * roof_half), color.darkened(0.12))
	if glass_rear < roof_rear:
		_poly(_trapezoid(c, f, r, hl * roof_rear, hl * glass_rear, hw * roof_half, hw * minf(roof_half + 0.08, 0.86)), RS.WINDSHIELD)
	match shape[5]:
		"bed":  # a pickup's open load bed behind the cab
			_poly(_rect(c, f, r, hl * (glass_rear - 0.06), -hl * 0.92, hw * 0.8), color.darkened(0.35), color.darkened(0.55))
		"rails":  # roof rails: an estate or an SUV
			for side: float in [1.0, -1.0]:
				_car_shapes.append(["line", c + f * hl * roof_front + r * hw * roof_half * 0.82 * side,
					c + f * hl * roof_rear + r * hw * roof_half * 0.82 * side, _lit(color.darkened(0.5)), maxf(_px(1.0), hw * 0.08)])
		"stripes":  # a sports car's bonnet stripes
			for side: float in [1.0, -1.0]:
				_car_shapes.append(["line", c + f * hl * 0.98 + r * hw * 0.18 * side,
					c + f * hl * glass_front + r * hw * 0.18 * side, _lit(color.lightened(0.55)), maxf(_px(1.0), hw * 0.12)])
		"door":  # a van's sliding door seam
			_car_shapes.append(["line", c + f * hl * 0.1 + r * hw, c - f * hl * 0.35 + r * hw, _lit(color.darkened(0.45)), maxf(_px(1.0), hw * 0.06)])
	if is_taxi:
		var roof_light := _rect(c, f, r, -hl * 0.06, -hl * 0.22, hw * 0.42)
		_poly(_rect(c, f, r, -hl * 0.04, -hl * 0.24, hw * 0.48), Color8(30, 30, 30))  # its frame, readable on a yellow roof
		if engine_on and taxi_sign_on:
			_lamp_polys.append([roof_light, RS.TAXI_SIGN])  # unshaded: it shines at night
			lamp_glow(c - f * hl * 0.14, TAXI_SIGN_GLOW, light_level, glow_points, glow_colors, glow_triangles)
		else:
			_poly(roof_light, RS.TAXI_SIGN.darkened(0.45), Color8(30, 30, 30))


func _vehicle_lamps(c: Vector2, f: Vector2, r: Vector2, length: float, width: float, hl: float, hw: float,
		engine_on: bool, braking: bool, reversing: bool, turn_signal: String, signal_elapsed: float) -> void:
	# Lamps (inset, sizes and colours as _draw_vehicle_lights, in metres).
	var light_r := maxf(_px(1.2), width * 0.18)
	var light_len := minf(width * 0.25, maxf(_px(1.0), light_r * 2.4))
	var light_w := minf(length * 0.08, maxf(_px(1.0), light_r * 0.75))
	var inset := hw * 0.7
	var tip := hl - _px(0.5)
	for side: float in [1.0, -1.0]:
		var front: Vector2 = c + f * tip + r * inset * side
		_lamp_polys.append([_rect(front, f, r, light_w * 0.5, -light_w * 0.5, light_len * 0.5), RS.HEADLIGHT if engine_on else RS.HEADLIGHT_OFF])
		var rear: Vector2 = c - f * tip + r * inset * side
		var scale := 1.2 if braking else 1.0
		var tail := RS.BRAKE_LIGHT if braking else (RS.TAILLIGHT if engine_on else RS.TAILLIGHT_OFF)
		_lamp_polys.append([_rect(rear, f, r, light_w * 0.5 * scale, -light_w * 0.5 * scale, light_len * 0.5 * scale), tail])
		if braking or engine_on:
			lamp_glow(rear - f * 0.15, BRAKE_GLOW if braking else TAIL_GLOW, light_level, glow_points, glow_colors, glow_triangles)
	if reversing:
		var rear := c - f * tip
		_lamp_polys.append([_rect(rear, f, r, light_r * 0.325, -light_r * 0.325, light_len * 0.325), RS.REVERSE_LIGHT])
		lamp_glow(rear - f * REVERSE_GLOW[1] * 0.45, REVERSE_GLOW, light_level, glow_points, glow_colors, glow_triangles)
	if turn_signal != "" and RS.signal_lit(signal_elapsed):
		for signal_side: float in ([1.0, -1.0] if turn_signal == "hazard" else [1.0 if turn_signal == "right" else -1.0]):
			for end: float in [1.0, -1.0]:
				var lamp: Vector2 = c + f * tip * end + r * hw * 0.88 * signal_side
				_lamp_polys.append([_rect(lamp, f, r, light_w * 0.6, -light_w * 0.6, maxf(_px(1.0), light_len * 0.45) * 0.5), RS.TURN_SIGNAL])


## Four rising, fading puffs (crash smoke and exhaust; sizes in screen
## pixels). `behind` trails them out of the back; `strength` (exhaust: the
## throttle) makes them thicker, darker, bigger and faster - an idling
## engine only breathes faintly.
func _smoke(c: Vector2, heading: float, length: float, t: float, behind := false, strength := 1.0) -> void:
	if not smoke_enabled:
		return
	var f := _forward(heading)
	var r := _right(heading)
	var base := c + f * (length * 0.4) * (-1.0 if behind else 1.0)
	if Buildings3D.opaque and Buildings3D.current != null:  # step 6: puffs with depth, rising from the 3D car
		for i in 4:
			var age := fmod(t * lerpf(1.5, 3.5, strength) + i * 0.7, 2.0)
			var drift := -f * age * lerpf(0.8, 1.8, strength) if behind else r * sin(t * 3.0 + i) * 0.3 * age
			var color: Color = RS.SMOKE.darkened(0.35 * strength) if behind else RS.SMOKE
			var fade: float = RS.SMOKE_MAX_ALPHA * (lerpf(0.35, 1.3, strength) if behind else 1.0)
			color.a = clampf((1.0 - age / 2.0) * fade, 0.0, fade)
			Buildings3D.current.puff(base + drift, (0.4 + age * 0.4) if behind else (1.2 + age * 1.6),
				(0.25 + age * 0.35) * (lerpf(0.7, 1.4, strength) if behind else 1.0), color)
		return
	for i in 4:
		var offset_t := fmod(t * lerpf(1.5, 3.5, strength) + i * 0.7, 2.0)
		var puff := base
		if behind:
			puff += -f * _px(offset_t * lerpf(8.0, 18.0, strength)) + Vector2(0, -_px(offset_t * 3.0)) + r * _px(sin(t * 3.0 + i) * 2.0 * offset_t)
		else:
			puff += r * _px(sin(t * 3.0 + i) * 4.0 * offset_t) + Vector2(0, -_px(offset_t * 14.0))
		var smoke: Color = RS.SMOKE.darkened(0.35 * strength) if behind else RS.SMOKE
		var max_alpha: float = RS.SMOKE_MAX_ALPHA * (lerpf(0.35, 1.3, strength) if behind else 1.0)
		smoke.a = clampf((1.0 - offset_t / 2.0) * max_alpha, 0.0, max_alpha)
		# draw_circle, not the shared _disc mesh: on this node the mesh puffs stopped showing after a while, for good
		draw_circle(puff, _px((3.0 + offset_t * 5.0) * (lerpf(0.7, 1.4, strength) if behind else 1.0)), smoke)


## Someone lying flat along `h` (their heading, head first): spread out -
## legs splayed behind, arms flung to the sides; a hockey player's stick
## dropped beside them.
func _fallen(c: Vector2, h: Vector2, side: Vector2, radius: float, clothing: Color, hockey: bool) -> void:
	var hip := c - h * radius * 0.35
	var shoulders := c + h * radius * 0.45
	_rotated_ellipse(c + Vector2(0, radius * 0.25), h, radius * 1.5, radius * 0.75, RS.PED_SHADOW)
	if hockey:
		_canvas.draw_line(c + side * radius * 1.15 - h * radius * 0.9, c + side * radius * 1.15 + h * radius * 1.3,
			_person_lit(STICK_SHAFT), maxf(_px(1.0), radius * 0.12))
	for limb_side: float in [-1.0, 1.0]:
		_canvas.draw_line(hip, hip - h * radius * 0.95 + side * radius * 0.45 * limb_side, _person_lit(RS.PED_LEGS), maxf(_px(1.0), radius * 0.28))
		_canvas.draw_line(shoulders, shoulders + h * radius * 0.2 + side * radius * 0.9 * limb_side, _person_lit(clothing), maxf(_px(1.0), radius * 0.22))
	_rotated_ellipse(c, h, radius * 0.8, radius * 0.5, clothing)
	var head := shoulders + h * radius * 0.5
	_circle(_canvas, head, maxf(_px(2.0), radius * 0.42), _person_lit(RS.PED_HAIR))
	_circle(_canvas, head + h * radius * 0.08, maxf(_px(1.0), radius * 0.3), _person_lit(RS.PED_HEAD))


## An ellipse with its `rx` axis along `along`.
func _rotated_ellipse(c: Vector2, along: Vector2, rx: float, ry: float, color: Color) -> void:
	_canvas.draw_set_transform(c, along.angle(), Vector2(rx, ry))
	_circle(_canvas, Vector2.ZERO, 1.0, _person_lit(color))
	_canvas.draw_set_transform(Vector2.ZERO)


const VOMIT_EDGE := [Vector2(-1.15, -0.12), Vector2(-0.77, -0.34), Vector2(-0.89, -0.59),
	Vector2(-0.3, -0.5), Vector2(0.05, -0.72), Vector2(0.33, -0.48), Vector2(0.88, -0.55),
	Vector2(0.8, -0.24), Vector2(1.24, 0.02), Vector2(0.91, 0.19), Vector2(1.04, 0.43),
	Vector2(0.47, 0.4), Vector2(0.13, 0.67), Vector2(-0.18, 0.46), Vector2(-0.69, 0.57),
	Vector2(-0.6, 0.3), Vector2(-1.06, 0.28), Vector2(-0.93, 0.06)]
const VOMIT_SPLASHES := [Vector3(-1.46, -0.3, 0.11), Vector3(-1.24, -0.75, 0.07),
	Vector3(-0.44, -0.91, 0.12), Vector3(0.32, -1.02, 0.06), Vector3(1.09, -0.78, 0.09),
	Vector3(1.52, -0.2, 0.14), Vector3(1.73, 0.12, 0.05), Vector3(1.34, 0.58, 0.08),
	Vector3(0.56, 0.85, 0.13), Vector3(-0.16, 0.94, 0.06), Vector3(-0.99, 0.79, 0.09)]
const VOMIT_BITS := [Vector3(-0.66, -0.15, 0.12), Vector3(-0.3, 0.26, 0.09),
	Vector3(0.07, -0.32, 0.1), Vector3(0.39, 0.08, 0.15), Vector3(0.75, -0.23, 0.07),
	Vector3(0.14, 0.39, 0.06), Vector3(-0.38, -0.37, 0.05)]
var _vomit_edge := PackedVector2Array(VOMIT_EDGE)
var _vomit_triangles := Geometry2D.triangulate_polygon(_vomit_edge)


func _vomit_puddle(at: Vector2, world_position: Vector2) -> void:
	# Stable world-space variation, never animated or affected by the camera origin.
	var angle := fposmod(world_position.dot(Vector2(0.73, 0.37)), TAU)
	if _marks != null:  # flat on the ground in the shared world
		var ground := _g(at, 0.05)
		for i in range(0, _vomit_triangles.size(), 3):
			var corners: Array = []
			for k in 3:
				var local := _vomit_edge[_vomit_triangles[i + k]].rotated(angle)
				corners.append(ground + Vector3(local.x, 0.0, local.y))
			_marks.tri(corners[0], corners[1], corners[2], Color8(105, 115, 62))
		for splash in VOMIT_SPLASHES:
			var local := Vector2(splash.x, splash.y).rotated(angle)
			_marks.disc(ground + Vector3(local.x, 0.005, local.y), splash.z, Color8(112, 120, 64, 220), 8)
		for i in VOMIT_BITS.size():
			var bit: Vector3 = VOMIT_BITS[i]
			var local := Vector2(bit.x, bit.y).rotated(angle)
			_marks.disc(ground + Vector3(local.x, 0.01, local.y), bit.z, Color8(151, 143, 79) if i % 2 == 0 else Color8(78, 88, 43), 8)
		return
	draw_set_transform(at, angle)
	RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), _vomit_triangles, _vomit_edge, PackedColorArray([Color8(105, 115, 62)]))
	for splash in VOMIT_SPLASHES:
		_circle(self, Vector2(splash.x, splash.y), splash.z, Color8(112, 120, 64, 220))
	for i in VOMIT_BITS.size():
		var bit: Vector3 = VOMIT_BITS[i]
		_circle(self, Vector2(bit.x, bit.y), bit.z, Color8(151, 143, 79) if i % 2 == 0 else Color8(78, 88, 43))
	draw_set_transform(Vector2.ZERO)


## draw_circle's 64-segment disc as one shared mesh: draw_circle rebuilds the
## polygon and its vertex buffer every call (~8 us each in the Compatibility
## renderer, rrt-019.1); a mesh command is moved and tinted instead.
static var _disc: ArrayMesh = null


static func _circle(canvas: CanvasItem, at: Vector2, radius: float, color: Color) -> void:
	if _disc == null:
		var points := PackedVector2Array([Vector2.ZERO])
		var indices := PackedInt32Array()
		for i in 65:
			points.append(Vector2(cos(i * TAU / 64.0), sin(i * TAU / 64.0)))
		for i in 64:
			indices.append_array([0, i + 1, i + 2])
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = points
		arrays[Mesh.ARRAY_INDEX] = indices
		_disc = ArrayMesh.new()
		_disc.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	canvas.draw_mesh(_disc, null, Transform2D(0.0, Vector2(radius, radius), 0.0, at), color)


func _ellipse(c: Vector2, rx: float, ry: float, color: Color) -> void:
	_canvas.draw_set_transform(c, 0.0, Vector2(rx, ry))
	_circle(_canvas, Vector2.ZERO, 1.0, _person_lit(color))
	_canvas.draw_set_transform(Vector2.ZERO)


const SANTA_HAT := [Vector2(0, -0.4), Vector2(0, 0.4), Vector2(-0.65, 0.3)]
const ELF_HAT := [Vector2(0, -0.38), Vector2(0, 0.38), Vector2(-1.05, 0.42)]  # a tonttu's: longer, its tip drooping
const ELF_RADIUS_M := 0.32  # a child's size: the people are 0.45

## A pedestrian: shadow, legs
## stepping with animation_time, body, head facing the heading; fallen ones
## lie down, people going indoors are an outline; then any cursing bubble.
## A bottle in the right hand (server "bottle"); while drinking (hanging
## out) it goes up to the mouth for a sip now and then, on each person's
## own beat.
func _bottle(c: Vector2, h: Vector2, side: Vector2, radius: float, ped: Dictionary, head: Vector2) -> void:
	if not ped.get("bottle", false):
		return
	var hand := c + side * radius * 0.62 + h * radius * 0.25
	var sipping := false
	if ped.get("drinking", false):
		var beat := fmod(_clock + float(absi(hash(ped.get("id", 0))) % 97) * 0.37, 9.0)
		sipping = beat < 1.5
	var neck_dir := (h * 0.8 + side * 0.25).normalized()
	if sipping:  # at the mouth, tipped up
		hand = head + side * radius * 0.2 + h * radius * 0.15
		neck_dir = (h + side * 0.1).normalized()
	var glass := _person_lit(Color8(52, 104, 58))
	_canvas.draw_line(hand - neck_dir * radius * 0.25, hand + neck_dir * radius * 0.2, glass, maxf(_px(1.5), radius * 0.2))
	_canvas.draw_line(hand + neck_dir * radius * 0.2, hand + neck_dir * radius * 0.38, _person_lit(Color8(40, 80, 44)), maxf(_px(1.0), radius * 0.1))


func _pedestrian(c: Vector2, heading: float, ped: Dictionary, animation_time: float) -> void:
	if _canvas == self:  # drawn lit on _people (_draw_people)
		_people_rows.append([c, heading, ped, animation_time])
		return
	var radius := maxf(_px(4.0), ped.get("radius_m", 0.45))
	var clothing: Color = _rgb(ped.get("color", [200, 200, 200]))
	var santa: bool = ped.get("costume", "") == "santa"
	var elf: bool = ped.get("costume", "") == "elf"
	if santa or elf:
		clothing = Color8(190, 30, 35)
	if ped.get("state", "") in INDOORS:
		_canvas.draw_arc(c, radius, 0.0, TAU, 16, _person_lit(RS.PED_INDOORS), _px(1.0))
		return
	var h := Vector2(cos(heading), -sin(heading))
	var side := Vector2(-h.y, h.x)
	var down := Vector2(0, radius)
	if ped.get("animation_state", "") in ["sunbathing", "swimming"]:
		_beach_person(c, h, side, radius, clothing, ped["animation_state"] == "swimming", animation_time)
		return
	_ellipse(c + down * 0.675, radius * 0.66, radius * 0.325, RS.PED_SHADOW)  # inside the body's outline: wider read as unturning hands
	if ped.get("animation_state", "") == "riding":
		_canvas.draw_set_transform(c, -heading)
		_canvas.draw_rect(Rect2(Vector2(-radius * 1.7, -radius * 1.1), Vector2(radius * 3.4, radius * 2.2)), _person_lit(Color8(224, 93, 46)))
		_canvas.draw_set_transform(Vector2.ZERO)
		_ellipse(c, radius * 0.65, radius * 0.55, clothing)
		_ellipse(c - down * 0.4, radius * 0.4, radius * 0.4, RS.PED_HEAD)
		_canvas.draw_line(c - side * radius, c + side * radius, _person_lit(Color8(223, 223, 211)), radius * 0.22)
		return
	if ped.get("animation_state", "walking") == "sitting":
		for sign_side: float in [-1.0, 1.0]:
			var knee := c + h * radius * 0.8 + side * radius * sign_side * 0.7
			_canvas.draw_line(c, knee, _person_lit(RS.PED_LEGS), radius * 0.4)
			_canvas.draw_line(knee, knee - h * radius * 0.6, _person_lit(RS.PED_LEGS), radius * 0.3)
		_ellipse(c, radius * 0.7, radius * 0.55, clothing)
		_circle(_canvas, c - h * radius * 0.25, radius * 0.4, _person_lit(RS.PED_HEAD))
		_bottle(c, h, side, radius, ped, c - h * radius * 0.25)
	elif ped.get("animation_state", "walking") == "fallen":
		_fallen(c, h, side, radius, clothing, ped.get("activity", "") == "ice_hockey")
	else:
		var gait := sin(animation_time * 10.0) if ped.get("animation_state", "walking") == "walking" else 0.0
		var leg_start := c - h * radius * 0.15 + down * 0.45
		for leg_side: float in [-1.0, 1.0]:
			var leg_end: Vector2 = leg_start + side * radius * 0.42 * leg_side + h * radius * (0.12 + gait * 0.45 * leg_side) + down * 0.45
			_canvas.draw_line(leg_start, leg_end, _person_lit(RS.PED_LEGS), maxf(_px(1.0), radius * 0.28))
		_ellipse(c + down * 0.425, radius * 0.72, radius * 0.775, RS.PED_SHADOW)
		_ellipse(c + down * 0.405, radius * 0.58, radius * 0.625, clothing)
		if not ped.get("activity", "") in ["ice_hockey", "beach_volleyball", "brawl", "tennis"] and not ped.has("golf"):
			for arm_side: float in [-1.0, 1.0]:  # swinging against the legs; those activities draw their own arms
				var shoulder := c + side * radius * 0.5 * arm_side + down * 0.3
				var hand := shoulder + side * radius * 0.12 * arm_side + h * radius * (-0.05 - gait * 0.4 * arm_side)
				_canvas.draw_line(shoulder, hand, _person_lit(clothing.darkened(0.15)), maxf(_px(1.0), radius * 0.22))
				_circle(_canvas, hand, maxf(_px(0.8), radius * 0.13), _person_lit(RS.PED_HEAD))
		var head := c + h * radius * 0.6
		_circle(_canvas, head, maxf(_px(2.0), radius * 0.48), _person_lit(RS.PED_HAIR))
		_circle(_canvas, head, maxf(_px(1.0), radius * 0.35), _person_lit(RS.PED_HEAD))
		_bottle(c, h, side, radius, ped, head)
		if santa:
			_canvas.draw_line(c - side * radius * 0.5, c + side * radius * 0.5, _person_lit(Color.WHITE), radius * 0.20)
			_canvas.draw_line(head - side * radius * 0.38, head + side * radius * 0.38, _person_lit(Color.WHITE), radius * 0.22)
			_circle(_canvas, head + h * radius * 0.26, radius * 0.3, _person_lit(Color.WHITE))  # beard
			var tip := head - h * radius * 0.65 + side * radius * 0.3
			# Triangulate near zero: tiny world-coordinate hats lose precision far from the origin.
			_canvas.draw_set_transform(head, -heading, Vector2.ONE * radius)
			_canvas.draw_colored_polygon(PackedVector2Array(SANTA_HAT), _person_lit(clothing))
			_canvas.draw_set_transform(Vector2.ZERO)
			_circle(_canvas, tip, radius * 0.17, _person_lit(Color.WHITE))
		elif elf:  # red clothes and a long red tonttu hat with a white brim and bobble, no beard
			_canvas.draw_line(head - side * radius * 0.38, head + side * radius * 0.38, _person_lit(Color.WHITE), radius * 0.18)
			_canvas.draw_set_transform(head, -heading, Vector2.ONE * radius)
			_canvas.draw_colored_polygon(PackedVector2Array(ELF_HAT), _person_lit(clothing))
			_canvas.draw_set_transform(Vector2.ZERO)
			_circle(_canvas, head - h * radius * 1.05 + side * radius * 0.42, radius * 0.14, _person_lit(Color.WHITE))
		if ped.get("activity", "") == "ice_hockey":
			var goalie: bool = ped.get("hockey_goalie", false)
			if goalie:  # leg pads, either side
				for pad_side: float in [-1.0, 1.0]:
					_ellipse(c + side * radius * 0.55 * pad_side + down * 0.2, radius * 0.22, radius * 0.5, GOALIE_PADS)
			_hockey_stick(c, h, side, radius, float(ped.get("stick_swing", 0.0)), goalie)
		if ped.get("activity", "") == "beach_volleyball":
			var swing := float(ped.get("stick_swing", 0.0))
			for arm_side: float in [-1.0, 1.0]:
				var shoulder := c + side * radius * .55 * arm_side
				var hand := c + h * radius * (1.0 + swing) + side * radius * .25 * arm_side - Vector2(0, swing * radius)
				_canvas.draw_line(shoulder, hand, _person_lit(RS.PED_HEAD), radius * .28)
		if ped.get("activity", "") == "brawl":  # fists up; the striking one thrown forward
			var punch := float(ped.get("stick_swing", 0.0))
			for arm_side: float in [-1.0, 1.0]:
				var reach := 0.8 + (punch * 0.9 if arm_side > 0.0 else 0.0)
				_canvas.draw_line(c + side * radius * .55 * arm_side, c + h * radius * reach + side * radius * .3 * arm_side,
					_person_lit(RS.PED_HEAD), radius * .26)
		if ped.get("activity", "") == "tennis":
			var swing := float(ped.get("stick_swing", 0.0))
			var forward := h.rotated(sin(swing * PI) * 1.2)
			var hand := c + side * radius * .65
			var grip := hand + forward * radius * 1.3
			_canvas.draw_line(hand, grip, _person_lit(RS.PED_HEAD), radius * .3)
			var head_at := grip + forward * radius * .65
			_canvas.draw_line(grip, head_at, _person_lit(Color8(85, 85, 95)), radius * .15)
			_canvas.draw_arc(head_at, radius * .6, 0, TAU, 16, _person_lit(Color8(225, 225, 215)), radius * .14)
			_canvas.draw_line(head_at - side * radius * .45, head_at + side * radius * .45, _person_lit(Color8(170, 190, 180)), radius * .08)
		if ped.has("golf"):
			_golf_club(c, h, side, radius, ped["golf"])
	if ped.has("rage"):  # a brawler's face, after (over) the figure
		_rage_face(c, heading, float(ped["rage"]), ped.get("animation_state", "") == "fallen")
	if ped.get("curse_timer", 0.0) > 0.0:
		var timer: float = ped["curse_timer"]
		_bubble(c, 1.9, 6.0, str(ped.get("curse_text", "@#*!%")), RS.CURSE_TEXT, RS.CURSE_BORDER,
			1.0 if timer >= 0.5 else timer / 0.5)


## Live Digitraffic roadworks (the server's zones near the camera, 50 m
## pieces): cones and barriers where a lane or the road is closed, with
## barriers only at a run's open ends, and the speed-limit sign where a run
## begins - drawn from the state, nothing decided here.
var _open_rows = null  # the state's rows open_ends last ran on: once per snapshot, not per frame
var _open_cache := []
func _live_roadworks(rows: Array) -> void:
	if not is_same(rows, _open_rows):
		_open_rows = rows
		_open_cache = open_ends(rows)
	var open := _open_cache
	for index in rows.size():
		var row: Dictionary = rows[index]
		var start := MapMath.point(origin, row["start"][0], row["start"][1])
		var end := MapMath.point(origin, row["end"][0], row["end"][1])
		var open_start: bool = open[index][0]
		var open_end: bool = open[index][1]
		if not (view_rect.has_point(start) or view_rect.has_point(end)):
			continue
		if (row.get("closed", false) or row.get("lane_closed", false)) and Buildings3D.opaque and Buildings3D.current != null:
			_roadwork_3d(start, end, float(row.get("half_width_m", 4.0)), row.get("lane_closed", false), [open_start, open_end])
		elif row.get("closed", false) or row.get("lane_closed", false):
			MapChunk.draw_roadwork(_canvas, start, end, float(row.get("half_width_m", 4.0)),
				row.get("lane_closed", false), px_per_m, [open_start, open_end])
		var limit = row.get("speed_limit_kmh")
		if limit != null:
			for i in 2:
				if [open_start, open_end][i]:
					var side := (end - start).normalized().orthogonal() * float(row.get("half_width_m", 4.0))
					_speed_sign((start if i == 0 else end) - side * 1.3, int(limit), end - start)


## Step 6 (--outdoor-3d): a roadworks piece's barrier boards at its open
## ends and its cones every 25 m, as MapChunk.draw_roadwork lays them out.
func _roadwork_3d(start: Vector2, end: Vector2, half_width: float, lane_only: bool, barriers: Array) -> void:
	var length := maxf(start.distance_to(end), 0.001)
	var normal := (end - start).orthogonal() / length
	for i in 2:
		if barriers[i]:
			var point := start if i == 0 else end
			var middle := point + normal * half_width * 0.5 if lane_only else point
			Buildings3D.current.roadwork_barrier(middle, -normal.angle(), half_width if lane_only else half_width * 2.0)
	var steps := maxi(2, int(length / 25.0))
	for i in steps + 1:
		Buildings3D.current.roadwork_cone(start.lerp(end, float(i) / steps) + (normal * half_width * 0.5 if lane_only else Vector2.ZERO))


## [start open, end open] per piece: an end with no other piece's end within
## JOIN_M (pieces of consecutive ways meet a little apart) is where a run of
## pieces begins or ends (barriers and signs go there only). Linear: 1 m cells.
const JOIN_M := 1.0
static func open_ends(rows: Array) -> Array:
	var cells := {}
	for index in rows.size():
		for key in ["start", "end"]:
			var at := Vector2(rows[index][key][0], rows[index][key][1])
			var cell := Vector2i((at / JOIN_M).floor())
			if not cells.has(cell):
				cells[cell] = []
			cells[cell].append([at, index])
	var result := []
	for index in rows.size():
		var pair := []
		for key in ["start", "end"]:
			var at := Vector2(rows[index][key][0], rows[index][key][1])
			var cell := Vector2i((at / JOIN_M).floor())
			var joined := false
			for dx in [-1, 0, 1]:
				for dy in [-1, 0, 1]:
					for other in cells.get(cell + Vector2i(dx, dy), []):
						if other[1] != index and at.distance_to(other[0]) <= JOIN_M:
							joined = true
			pair.append(not joined)
		result.append(pair)
	return result


## A roadside speed-limit sign: white disc, red ring, the number.
func _speed_sign(at: Vector2, limit: int, facing := Vector2.RIGHT) -> void:
	if _marks != null:  # a pole and an upright plate facing along the road, in the shared world
		var across := facing.orthogonal().normalized()
		var side := Vector3(across.x, 0.0, across.y)
		var plate := _g(at, 2.1)
		_marks.line(_g(at), plate, 0.08, Color8(110, 110, 112))
		_marks.disc(plate, 0.45, Color8(250, 250, 250), 20, side, Vector3.UP)
		_marks.ring(plate, 0.38, 0.1, Color8(205, 30, 30), 20, side, Vector3.UP)
		var normal := facing.normalized()
		_world_text("sign_%d_%d" % [roundi(at.x * 10.0), roundi(at.y * 10.0)], str(limit), plate + Vector3(normal.x, 0.0, normal.y) * 0.02, atan2(normal.x, normal.y), 0.0065, Color8(20, 20, 20))
		return
	var r := maxf(_px(7.0), 0.45)
	_circle(_canvas, at, r, Color8(250, 250, 250))
	_canvas.draw_arc(at, r * 0.85, 0.0, TAU, 20, Color8(205, 30, 30), r * 0.3)
	var text := str(limit)
	var size := maxi(6, int(r * px_per_m * 0.9))
	_canvas.draw_set_transform(at, 0.0, Vector2.ONE / px_per_m)
	var width := ThemeDB.fallback_font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	_canvas.draw_string(ThemeDB.fallback_font, Vector2(-width / 2.0, size * 0.35), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, Color8(20, 20, 20))
	_canvas.draw_set_transform(Vector2.ZERO)


## The player is out of the taxi in a brawl: its figure stands in for theirs.
static func player_fighting(state: Dictionary) -> bool:
	for brawl in state.get("brawls", []):
		for f in brawl.get("fighters", []):
			if f.get("kind", "") == "player" and not f.get("in_car", false):
				return true
	return false


## Taxi drivers' quarrels (server "brawls": current state only). Each fighter
## is a pedestrian figure; a punch plays once per server action seq, so a
## duplicated or late update never swings twice and a fresh snapshot shows
## no more than the current blow.
func _brawls(a: Dictionary, b: Dictionary, t: float, view_rect: Rect2) -> int:
	var drawn := 0
	var later := _by_id(b.get("brawls", []))
	var now := Time.get_ticks_msec() / 1000.0
	var live := {}
	for brawl in a.get("brawls", []):
		live[brawl["id"]] = true
		var action = brawl.get("action")
		if typeof(action) == TYPE_DICTIONARY and action.get("kind", "") in ["strike", "dodge"]:
			var seen: Array = _brawl_punches.get(brawl["id"], [-1, 0.0])
			if int(action["seq"]) > int(seen[0]):
				_brawl_punches[brawl["id"]] = [int(action["seq"]), now]
		var punch: Array = _brawl_punches.get(brawl["id"], [-1, -10.0])
		var swing := clampf(1.0 - (now - float(punch[1])) / 0.35, 0.0, 1.0)
		var next_fighters: Array = later.get(brawl["id"], brawl).get("fighters", brawl["fighters"])
		for i in brawl["fighters"].size():
			var f: Dictionary = brawl["fighters"][i]
			if f.get("in_car", false):
				continue  # the player still at the wheel: the taxi is drawn, not a figure
			var p := StateBuffer.blend(f, next_fighters[i] if i < next_fighters.size() else f, t, origin)
			var c := Vector2(p.x, p.y)
			if not view_rect.has_point(c):
				continue
			var striking: bool = typeof(action) == TYPE_DICTIONARY and int(action.get("actor", -1)) == i
			_pedestrian(c, p.z, {
				"color": PLAYER_JACKET if f.get("kind", "") == "player" else BRAWL_JACKETS[i % BRAWL_JACKETS.size()],
				"animation_state": "fallen" if f.get("down", false) else "walking" if f.get("moving", false) else "standing",
				"activity": "" if f.get("down", false) else "brawl",
				"stick_swing": swing if striking else 0.0,
				"curse_timer": f.get("curse_timer", 0.0), "curse_text": f.get("curse_text", ""),
				"rage": f.get("rage", 0.0),  # drawn over the figure by _pedestrian (on the people layer)
			}, now)
			drawn += 1
	for id in _brawl_punches.keys():  # over: forget it
		if not live.has(id):
			_brawl_punches.erase(id)
	return drawn


## The server's rage on a fighter's face: a red flush that deepens with it,
## and anger marks once it is extreme (taxi_brawls.RAGE_EXTREME). Looks only.
func _rage_face(c: Vector2, heading: float, rage: float, down: bool) -> void:
	if rage < 0.1 or down:
		return
	var radius := maxf(_px(4.0), 0.45)
	var head := c + Vector2(cos(heading), -sin(heading)) * radius * 0.6
	_circle(_canvas, head, maxf(_px(1.0), radius * 0.35), _person_lit(Color(0.85, 0.1, 0.05, 0.6 * rage)))
	if rage >= 0.7:
		var mark := head + Vector2(radius * 0.55, -radius * 0.75)
		for i in 4:
			var d := Vector2.from_angle(PI * 0.25 + i * PI * 0.5) * radius * 0.22
			_canvas.draw_line(mark + d * 0.4, mark + d * 1.6, _person_lit(Color8(220, 20, 20)), maxf(_px(1.0), radius * 0.1))


## Relaxed beach poses and swimming strokes; the server decides land versus water.
func _beach_person(c: Vector2, h: Vector2, side: Vector2, radius: float, clothing: Color, swimming: bool, time: float) -> void:
	var skin := _person_lit(RS.PED_HEAD)
	if not swimming:
		_canvas.draw_set_transform(c, h.angle())
		_canvas.draw_rect(Rect2(Vector2(-1.9, -0.9) * radius, Vector2(3.8, 1.8) * radius), _person_lit(clothing.lightened(0.3)))
		_canvas.draw_rect(Rect2(Vector2(-1.9, -0.9) * radius, Vector2(3.8, 1.8) * radius), _person_lit(Color.WHITE), false, _px(1))
		_canvas.draw_set_transform(Vector2.ZERO)
		_canvas.draw_line(c - h * radius * 0.5, c + h * radius * 0.65, skin, radius * 0.7)
		for sign_side: float in [-1.0, 1.0]:
			_canvas.draw_line(c - h * radius * 0.45, c - h * radius * 1.5 + side * radius * 0.3 * sign_side, skin, radius * 0.22)
			_canvas.draw_line(c + h * radius * 0.4, c + side * radius * 0.85 * sign_side, skin, radius * 0.2)
		_rotated_ellipse(c - h * radius * 0.35, h, radius * 0.35, radius * 0.4, clothing)
	else:
		_swimmer(c, h, side, radius, clothing, time + _clock)
		return
	var head := c + h * radius * 0.95
	_circle(_canvas, head, radius * 0.43, _person_lit(RS.PED_HAIR))
	_circle(_canvas, head, radius * 0.32, skin)


func _swimmer(c: Vector2, h: Vector2, side: Vector2, radius: float, clothing: Color, time: float) -> void:
	var skin := _person_lit(RS.PED_HEAD)
	var submerged := Color(skin, 0.4)
	for sign_side: float in [-1.0, 1.0]:
		var wake := PackedVector2Array()
		for i in 7:
			var t := float(i) / 6.0
			wake.append(c - h * radius * (0.6 + t * 1.4) + side * radius * sign_side * (0.5 + t * 0.55))
		_canvas.draw_polyline(wake, _person_lit(Color(0.85, 0.95, 1.0, 0.35)), _px(0.8))
		var kick := sin(time * 7.0 + sign_side * PI * 0.5)
		_canvas.draw_line(c - h * radius * .65 + side * radius * .18 * sign_side,
			c - h * radius * (1.8 + kick * .15) + side * radius * .25 * sign_side, submerged, radius * .22)
	_rotated_ellipse(c - h * radius * .1, h, radius * .8, radius * .38, RS.PED_HEAD)
	_rotated_ellipse(c - h * radius * .65, h, radius * .35, radius * .4, clothing)
	for sign_side: float in [-1.0, 1.0]:
		var stroke := sin(time * 4.0 + sign_side * PI * 0.5)
		var shoulder := c + h * radius * .35 + side * radius * .3 * sign_side
		var elbow := shoulder + side * radius * .65 * sign_side + h * radius * stroke * .35
		var hand := elbow + h * radius * stroke * .9 - side * radius * .25 * sign_side
		_canvas.draw_polyline(PackedVector2Array([shoulder, elbow, hand]), skin, radius * .25)
	var head := c + h * radius * .9
	_circle(_canvas, head, radius * .4, _person_lit(RS.PED_HAIR))
	_circle(_canvas, head + h * radius * .06, radius * .3, skin)


## Golf clubs follow the server's club choice and swing progress.
func _golf_club(c: Vector2, h: Vector2, side: Vector2, radius: float, golf: Dictionary) -> void:
	var putting: bool = golf.get("club", "") == "putter"
	var swing: float = float(golf.get("swing", 0.0))
	var angle := (1.0 - swing) * (0.35 if putting else 1.5) if golf.get("phase", "") == "swing" else 0.0
	var hand := c + side * radius * 0.45
	var head := hand + h.rotated(angle) * (0.8 if putting else 1.05)
	if golf.get("phase", "") == "walk":
		hand = c + side * radius * 0.95
		head = hand + Vector2(0, 0.85)
	_canvas.draw_line(hand, head, _person_lit(Color8(195, 200, 205)), maxf(_px(1.2), 0.05))
	_circle(_canvas, hand, maxf(_px(1.4), radius * 0.18), _person_lit(RS.PED_HEAD))
	if putting:
		_canvas.draw_line(head - side * 0.16, head + side * 0.16, _person_lit(STICK_BLADE), maxf(_px(2.0), 0.09))
	else:
		_circle(_canvas, head, maxf(_px(2.0), 0.13 if golf.get("club", "") == "driver" else 0.08), _person_lit(STICK_BLADE))


## The ball and its ground shadow remain visible when the golfer is off screen.
func _golf_ball(row: Array) -> void:
	var ground: Vector2 = row[0]
	var pin: Vector2 = row[2]
	_lit_tint = vehicle_light(light_level * float(light_at.call(pin)), ambient)
	if view_rect.has_point(pin):
		_circle(_canvas, pin, maxf(_px(2.0), 0.11), _person_lit(STICK_BLADE))
		var top := pin - Vector2(0, 1.6)
		_canvas.draw_line(pin, top, _person_lit(Color.WHITE), maxf(_px(1.0), 0.04))
		_canvas.draw_set_transform(top)
		_canvas.draw_colored_polygon(PackedVector2Array([Vector2.ZERO, Vector2(0.65, 0.2), Vector2(0, 0.45)]), _person_lit(Color8(225, 45, 40)))
		_canvas.draw_set_transform(Vector2.ZERO)
	if row[3]:
		return
	var at := ground - Vector2(0, float(row[1]) * 0.35)
	if view_rect.has_point(ground) or view_rect.has_point(at):
		_lit_tint = vehicle_light(light_level * float(light_at.call(ground)), ambient)
		_circle(_canvas, ground, maxf(_px(1.8), 0.07), RS.PED_SHADOW)
		_circle(_canvas, at, maxf(_px(2.2), 0.045) + _px(0.6), _person_lit(STICK_BLADE))
		_circle(_canvas, at, maxf(_px(2.2), 0.045), _person_lit(SOCCER_BALL))


## A non-colliding owned dog and its leash, batched with its pedestrian.
func _dog(owner: Vector2, at: Vector2, heading: float, dog: Dictionary) -> void:
	var sizes := {"small": 0.28, "medium": 0.38, "large": 0.50}
	var radius: float = sizes.get(str(dog.get("size", "medium")), 0.38)
	var h := Vector2(cos(heading), -sin(heading))
	var side := Vector2(-h.y, h.x)
	var body := _rgb(dog.get("color", [120, 90, 60]))
	_canvas.draw_line(owner + side * 0.22, at - h * radius * 0.15, _person_lit(Color8(48, 38, 32)), maxf(_px(1.2), 0.06))
	_ellipse(at + Vector2(0, radius * 0.35), radius * 0.85, radius * 0.38, RS.PED_SHADOW)
	_ellipse(at, radius * 0.72, radius, body)
	var head := at + h * radius * (0.78 if dog.get("sniffing", false) else 1.02)
	_circle(_canvas, head, radius * 0.58, _person_lit(body.lightened(0.06)))
	var ear := PackedColorArray([_person_lit(body.darkened(0.25))])
	for s: float in [1.0, -1.0]:  # draw_primitive: a few-cm triangle needs no triangulation (which rejected it)
		_canvas.draw_primitive(PackedVector2Array([head + side * radius * 0.42 * s,
			head - h * radius * 0.48 + side * radius * 0.62 * s, head - h * radius * 0.22 + side * radius * 0.18 * s]), ear, PackedVector2Array())
	_canvas.draw_line(at - h * radius * 0.75, at - h * radius * 1.35 + side * radius * 0.35,
		_person_lit(body.darkened(0.12)), maxf(_px(1.5), radius * 0.24))


## An ice hockey player's stick: from the right hand forward to the blade on
## the ice; a hit (state stick_swing, seconds left) sweeps it through.
const STICK_SWING_S := 0.3  # ice_hockey.py STICK_SWING_S
const STICK_SHAFT := Color8(150, 110, 60)
const STICK_BLADE := Color8(25, 25, 28)
const GOALIE_PADS := Color8(236, 236, 230)
const SOCCER_BALL := Color8(250, 250, 250)


func _hockey_stick(c: Vector2, h: Vector2, side: Vector2, radius: float, swing: float, goalie := false) -> void:
	var hand := c + side * radius * 0.55 + h * radius * 0.2
	var reach := (h * 1.7 + side * 0.5).normalized() * radius * 2.4
	if swing > 0.0:  # the follow-through: swept across, back to rest as the swing ends
		reach = reach.rotated(-1.2 * swing / STICK_SWING_S)
	var blade_root := hand + reach
	_canvas.draw_line(hand, blade_root, _person_lit(STICK_SHAFT), maxf(_px(1.0), radius * 0.12))
	# A goalie's stick has the wide paddle and blade.
	_canvas.draw_line(blade_root, blade_root - side * radius * (0.8 if goalie else 0.55), _person_lit(STICK_BLADE), maxf(_px(1.5), radius * (0.3 if goalie else 0.18)))


## Pucks on the rinks (state "pucks"): small and black, where the
## simulation slid them (moved on toward the next state's spot).
func _pucks(a: Dictionary, b: Dictionary, t: float) -> void:
	if _canvas == self:
		_puck_frame = [a, b, t]
		return
	for key in ["pucks", "balls"]:  # hockey pucks black; soccer balls white, outlined
		var now: Array = a.get(key, [])
		var next: Array = b.get(key, [])
		for i in now.size():
			var p: Array = now[i]
			var q: Array = next[i] if next.size() == now.size() else p
			var at := MapMath.point(origin, lerpf(p[0], q[0], t), lerpf(p[1], q[1], t))
			_lit_tint = vehicle_light(light_level * float(light_at.call(at)), ambient)
			if key == "pucks":
				_circle(_canvas, at, maxf(_px(2.5), 0.12), _person_lit(STICK_BLADE))
			else:
				var radius := maxf(_px(3.0), 0.11)
				_circle(_canvas, at, radius + maxf(_px(0.7), 0.02), _person_lit(STICK_BLADE))
				_circle(_canvas, at, radius, _person_lit(SOCCER_BALL))


## Where a marker `lift_m` metres above the layer point `at` (and `lift_px` more, in screen
## pixels) shows on screen through the live camera; Vector2.INF behind it. Bubbles, tags and bus
## numbers are screen-space world markers: over the world by design, culled behind the camera.
func _screen_anchor(at: Vector2, lift_m: float, lift_px: float) -> Vector2:
	var b3: Node = Buildings3D.current
	if b3 == null or Buildings3D.view_height <= 0.0:  # no camera yet
		return Vector2.INF
	var screen: Vector2 = b3.world_to_screen(at, float(deck_height.call(at, 0, false)) + lift_m)
	return screen - Vector2(0.0, lift_px) if screen != Vector2.INF else screen


## A text bubble whose bottom centre is `lift_m` metres (plus `lift_px` pixels) above `at`,
## drawn in screen pixels (constant size whatever the zoom).
func _bubble(at: Vector2, lift_m: float, lift_px: float, text: String, text_color: Color, border: Color, alpha := 1.0, font_size := 14, tail := false) -> void:
	if _canvas == self:  # text never dims: on _overlay
		_overlays.append(_bubble.bind(at, lift_m, lift_px, text, text_color, border, alpha, font_size, tail))
		return
	var anchor := _screen_anchor(at, lift_m, lift_px)
	if anchor == Vector2.INF:
		return
	var size := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	var box := Rect2(Vector2(-size.x / 2.0 - 4.0, -size.y - 4.0 - (8.0 if tail else 0.0)), size + Vector2(8.0, 4.0))
	_canvas.draw_set_transform(anchor)
	_canvas.draw_rect(box, Color(1, 1, 1, minf(240.0 / 255.0, alpha)))
	_canvas.draw_rect(box, Color(border, alpha), false, 1.0)
	if tail:
		_canvas.draw_colored_polygon(PackedVector2Array([Vector2(-7, -8), Vector2(7, -8), Vector2(0, 0)]), Color(1, 1, 1, alpha))
	_canvas.draw_string(_font, box.position + Vector2(4.0, size.y - 2.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(text_color, alpha))
	_canvas.draw_set_transform(Vector2.ZERO)


## A line bus's number over its roof: a dark box, upright on the screen like the other markers.
func _bus_number(c: Vector2, _heading: float, text: String) -> void:
	if _canvas == self:  # text never dims: on _overlay
		_overlays.append(_bus_number.bind(c, _heading, text))
		return
	var anchor := _screen_anchor(c, 3.4, 0.0)  # a bus roof
	if anchor == Vector2.INF:
		return
	var font_size := 13
	var size := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	var box := Rect2(Vector2(-size.x / 2.0 - 3.0, -size.y / 2.0), size + Vector2(6.0, 0.0))
	_canvas.draw_set_transform(anchor)
	_canvas.draw_rect(box, Color8(20, 20, 20, 230))
	_canvas.draw_string(_font, Vector2(box.position.x + 3.0, _font.get_ascent(font_size) - size.y / 2.0), text,
		HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color8(255, 190, 60))
	_canvas.draw_set_transform(Vector2.ZERO)


## A label with a dark background (the target and customer tags).
func _tag(at: Vector2, lift_m: float, lift_px: float, text: String, text_color: Color, border = null, font_size := 14) -> void:
	if _canvas == self:  # text never dims: on _overlay
		_overlays.append(_tag.bind(at, lift_m, lift_px, text, text_color, border, font_size))
		return
	var anchor := _screen_anchor(at, lift_m, lift_px)
	if anchor == Vector2.INF:
		return
	var size := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	var box := Rect2(Vector2(-size.x / 2.0 - 4.0, -size.y / 2.0 - 2.0), size + Vector2(8.0, 4.0))
	_canvas.draw_set_transform(anchor)
	_canvas.draw_rect(box, Color8(20, 20, 20, 220))
	if border != null:
		_canvas.draw_rect(box, border, false, 1.0)
	_canvas.draw_string(_font, box.position + Vector2(4.0, size.y - 1.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, text_color)
	_canvas.draw_set_transform(Vector2.ZERO)


## A person's colour in the light they stand in (_lit_tint, set per person).
func _person_lit(color: Color) -> Color:
	return Color(color.r * _lit_tint.r, color.g * _lit_tint.g, color.b * _lit_tint.b, color.a)


func _draw_people() -> void:
	_canvas = _people
	for row in _dog_rows:
		_lit_tint = vehicle_light(light_level * float(light_at.call(row[1])), ambient)
		_dog(row[0], row[1], row[2], row[3])
	for row in _people_rows:
		_lit_tint = vehicle_light(light_level * float(light_at.call(row[0])), ambient)
		_pedestrian(row[0], row[1], row[2], row[3])
	for at in elves:  # standing, facing the camera (screen down)
		_lit_tint = vehicle_light(light_level * float(light_at.call(at)), ambient)
		_pedestrian(at, -PI / 2.0, {"costume": "elf", "radius_m": ELF_RADIUS_M, "animation_state": "standing", "color": [190, 30, 35]}, 0.0)
	elves = PackedVector2Array()  # used once: the holiday layer hands the peeking ones over every frame
	if not _puck_frame.is_empty():
		_pucks(_puck_frame[0], _puck_frame[1], _puck_frame[2])
	for row in _golf_rows:
		_golf_ball(row)
	for ball in _tennis_balls:
		var ground := Vector2(ball.x, ball.y)
		_lit_tint = vehicle_light(light_level * float(light_at.call(ground)), ambient)
		_circle(_canvas, ground, maxf(_px(1.5), .08), RS.PED_SHADOW)
		_circle(_canvas, ground - Vector2(0, ball.z * .7), maxf(_px(2), .09), _person_lit(Color8(220, 245, 65)))
	for ball in _beach_balls:
		var ground := Vector2(ball.x, ball.y)
		_lit_tint = vehicle_light(light_level * float(light_at.call(ground)), ambient)
		var at := ground - Vector2(0, ball.z * ball.w)
		_circle(_canvas, ground, maxf(_px(2), 0.12), RS.PED_SHADOW)
		_circle(_canvas, at, maxf(_px(3), 0.17), _person_lit(Color8(250, 215, 60)))
		_canvas.draw_arc(at, maxf(_px(2), 0.12), 0, PI, 8, _person_lit(Color8(230, 80, 55)), maxf(_px(1.2), 0.05))
	_lit_tint = Color.WHITE
	_canvas = self


func _rgb(values: Array) -> Color:
	return Color8(int(values[0]), int(values[1]), int(values[2]))


## The job target and the waiting customer; the off-screen arrow is screen UI (nav_overlay.gd).
## The navigation route: the server's route (state
## navigation.points) above the roads and pedestrians, under the target
## marker and the vehicles - dark edge, gold centre. Converted once per new route.
## Drawn on its own unshaded node, tinted half way from the night's
## ambient to daylight: dimmer at night, never lost in the dark.
func _route(state: Dictionary) -> void:
	_route_now = route_for(state)
	_route_node.queue_redraw()


func _draw_route() -> void:
	if _route_now.size() < 2 or Buildings3D.opaque:  # the route ribbon is 3D (route_3d.gd) in every camera
		return
	var tint := route_tint(ambient)
	_route_node.draw_polyline(_route_now, RS.ROUTE_EDGE * tint, maxf(_px(5.0), 0.8))
	_route_node.draw_polyline(_route_now, RS.ROUTE * tint, maxf(_px(2.0), 0.45))


static func route_tint(ambient_color: Color) -> Color:
	return Color(ambient_color.lerp(Color.WHITE, ROUTE_NIGHT_VISIBILITY), 1.0)


## The route to draw this frame: none while N is off. The server sends one
## only with a target: a fare's, or an accepted pre-booking's taxi stand.
func route_for(state: Dictionary) -> PackedVector2Array:
	if not show_route:
		return PackedVector2Array()
	var source = state.get("navigation", {}).get("points") if state.get("navigation") is Dictionary else null
	if source != _route_source:  # a new route (or the first): convert once
		_route_source = source
		_route_points = route_points(source, origin)
		route_layers = route_layer_values(source)
	return _route_points


## The server's active rage shout ([text, alpha]: full, fading over the last
## 0.5 s), or [] - nothing for absent, malformed or expired state.
static func shout_for(state: Dictionary) -> Array:
	var shout = state.get("road_rage")
	if not shout is Dictionary or typeof(shout.get("text")) != TYPE_STRING or shout["text"] == "" \
			or not typeof(shout.get("timer")) in [TYPE_INT, TYPE_FLOAT] or not is_finite(shout["timer"]) or shout["timer"] <= 0.0:
		return []
	return [shout["text"], minf(1.0, shout["timer"] / 0.5)]


## World [[x, y], ...] -> layer points; anything malformed (or < 2 points) -> none.
static func route_points(source, world_origin: Vector2) -> PackedVector2Array:
	var points := PackedVector2Array()
	if typeof(source) != TYPE_ARRAY or source.size() < 2:
		return points
	for p in source:
		if typeof(p) != TYPE_ARRAY or p.size() < 2 or not typeof(p[0]) in [TYPE_INT, TYPE_FLOAT] or not typeof(p[1]) in [TYPE_INT, TYPE_FLOAT] \
				or not is_finite(p[0]) or not is_finite(p[1]):
			return PackedVector2Array()
		points.append(MapMath.point(world_origin, p[0], p[1]))
	return points


## Each route point's road layer: navigation.points [x, y, layer]; a 2-element point is the ground.
static func route_layer_values(source) -> PackedInt32Array:
	var layers := PackedInt32Array()
	if typeof(source) == TYPE_ARRAY:
		for p in source:
			layers.append(int(p[2]) if typeof(p) == TYPE_ARRAY and p.size() > 2 and typeof(p[2]) in [TYPE_INT, TYPE_FLOAT] else 0)
	return layers


func _target(state: Dictionary) -> void:
	var target := current_target(state)
	if target.is_empty():
		return
	var main_color := RS.PICKUP if target["is_pickup"] else RS.DROPOFF
	var at := MapMath.point(origin, target["x"], target["y"])
	if view_rect.grow(-CULL_MARGIN_M).has_point(at):
		var radius := maxf(_px(8.0), target.get("radius_m", 10.0))
		if _marks != null:  # flat on the ground in the shared world: bridges and roofs hide it
			var ground := _g(at, 0.07)
			_marks.disc(ground, maxf(radius, 1.0), Color(main_color, 70.0 / 255.0), 32)
			_marks.ring(ground + Vector3.UP * 0.01, maxf(radius, 1.0), 0.3, main_color, 48)
			_marks.disc(ground + Vector3.UP * 0.02, 0.9, main_color, 16)
			_marks.ring(ground + Vector3.UP * 0.03, 0.9, 0.2, RS.OUTLINE, 16)
		else:
			_circle(self, at, radius, Color(main_color, 70.0 / 255.0))
			draw_arc(at, radius, 0.0, TAU, 48, main_color, _px(2.0))
			_circle(self, at, _px(7.0), main_color)
			draw_arc(at, _px(7.0), 0.0, TAU, 24, RS.OUTLINE, _px(2.0))
		_tag(at, 2.5, 14.0, "[%s] %s" % [T.text("pickup", language) if target["is_pickup"] else T.text("destination", language), target.get("address", "")],
			Color.WHITE, main_color)
	var passenger: Dictionary = state["taxi"]["current_passenger"]
	if target["is_pickup"] and not passenger.get("boarded", false) and passenger.has("ped"):
		for member in [passenger] + passenger.get("companions", []):
			if member.get("rail_booking", false):
				continue  # The booked lead has its own pedestrian; companions use the fare representation.
			var ped: Array = member["ped"]
			var c := MapMath.point(origin, ped[0], ped[1])
			var radius := maxf(_px(4.0), 0.5)
			if _marks != null:
				var ground := _g(c, 0.07)
				_marks.disc(ground, 0.9, RS.OUTLINE, 16)
				_marks.disc(ground + Vector3.UP * 0.01, 0.7, RS.CUSTOMER_COLOR, 16)
				var nose := _forward(ped[2]) * 0.55
				_marks.disc(ground + Vector3(nose.x, 0.02, nose.y), 0.22, Color.WHITE, 8)
			else:
				_circle(self, c, radius + _px(2.0), RS.OUTLINE)
				_circle(self, c, radius, RS.CUSTOMER_COLOR)
				_circle(self, c + _forward(ped[2]) * radius * 0.9, maxf(_px(1.0), radius * 0.45), Color.WHITE)
			_tag(c, 2.2, 12.0, passenger_tag(member, language),
				Color8(255, 230, 80))


static func passenger_tag(member: Dictionary, lang: String) -> String:
	return "[%s] %s" % [T.text("to_taxi", lang) if member.get("is_walking_to_car", false) else T.text("pickup", lang), member.get("name", "")]


func _draw() -> void:
	if _frame.is_empty():
		return
	var started := Time.get_ticks_usec()
	var a: Dictionary = _frame["a"]
	var b: Dictionary = _frame["b"]
	var t: float = _frame["t"]
	var count := 0
	var counters: Dictionary = preload("res://perf.gd").counters
	last_pitch.clear()
	pose_log.clear()
	counters["pose_lookups"] = 0  # this frame's body_pose wheel lookups, and the bodies posed
	counters["bodies_posed"] = 0
	_lamp_polys.clear()
	_people_rows.clear()
	_dog_rows.clear()
	_golf_rows.clear()
	_tennis_balls.clear()
	_beach_balls.clear()
	_puck_frame = []
	_overlays.clear()
	_marks = Buildings3D.current.fx("entity_marks") if Buildings3D.opaque and Buildings3D.current != null else null
	if _marks != null:
		_marks.clear()
	_car_shapes.clear()
	if Buildings3D.current != null:
		Buildings3D.current.begin_cars()
	_under_shapes.clear()
	_under_lamps.clear()
	glow_points.clear()
	glow_colors.clear()
	glow_triangles.clear()
	if not underground:
		_live_roadworks(a.get("live_roadworks", []))
		for point in a.get("vomit_puddles", []):
			if point.size() >= 2:
				var at := MapMath.point(origin, point[0], point[1])
				if view_rect.has_point(at):
					_vomit_puddle(at, Vector2(point[0], point[1]))
		for print_point in a.get("vomit_footprints", []):
			if print_point.size() >= 3:
				var at := MapMath.point(origin, print_point[0], print_point[1])
				if view_rect.has_point(at):
					if _marks != null:  # a shoe print: a short flat strip along the heading
						var along := Vector2.from_angle(-float(print_point[2])) * 0.14
						_marks.line(_g(at - along, 0.06), _g(at + along, 0.06), 0.12, Color8(95, 104, 55, 210))
						continue
					draw_set_transform(at, -float(print_point[2]), Vector2(maxf(_px(1.5), 0.14), maxf(_px(1.0), 0.06)))
					_circle(self, Vector2.ZERO, 1.0, Color8(95, 104, 55, 210))
					draw_set_transform(Vector2.ZERO)

	if not underground:
		var later_protests := _by_id(b.get("protests", []))
		for group in a.get("protests", []):
			var next_group: Dictionary = later_protests.get(group["id"], group)
			var seated: bool = group.get("state", "SITTING") in ["SITTING", "ALARMED"]
			for i in group.get("members", []).size():
				var at: Array = group["members"][i]
				var c := MapMath.point(origin, at[0], at[1])
				if next_group.get("members", []).size() == group["members"].size():
					var next_at: Array = next_group["members"][i]
					c = c.lerp(MapMath.point(origin, next_at[0], next_at[1]), t)
				if view_rect.has_point(c):
					_pedestrian(c, float(group["heading"]) + sin(i * 7.3) * 0.35, {
						"radius_m": 0.45, "color": [210, 100 + (i * 29) % 110, 50 + (i * 17) % 100],
						"animation_state": "sitting" if seated else "walking" if group["state"] in ["CLEARING", "RETURNING"] else "standing"
					}, float(a.get("sim_time", 0.0)))
					count += 1
			var banner_at: Array = group["members"][0]
			var banner := MapMath.point(origin, banner_at[0], banner_at[1])
			if view_rect.has_point(banner) and _marks != null:  # a board on two poles across the group's heading
				var across := _right(float(group["heading"])) * 3.5
				var board := _g(banner, 2.0)
				_marks.quad(board - Vector3(across.x, 0.0, across.y), board + Vector3(across.x, 0.0, across.y),
					board + Vector3(across.x, 1.3, across.y), board - Vector3(across.x, -1.3, across.y), Color8(245, 213, 70))
				var normal := _forward(float(group["heading"]))
				_world_text("banner_%s" % group["id"], "ILOKAPINA", board + Vector3(normal.x * 0.02, 0.65, normal.y * 0.02), atan2(normal.x, normal.y), 0.012, Color8(30, 30, 30))
			elif view_rect.has_point(banner):
				_canvas.draw_rect(Rect2(banner + Vector2(-3.5, -3.0), Vector2(7, 1.3)), Color8(245, 213, 70))
				_canvas.draw_set_transform(banner + Vector2(-3.3, -2.0), 0.0, Vector2.ONE * 0.08)
				_canvas.draw_string(ThemeDB.fallback_font, Vector2.ZERO, "ILOKAPINA", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color8(30, 30, 30))
				_canvas.draw_set_transform(Vector2.ZERO)
	var later_peds := _by_id(b.get("pedestrians", []))
	for ped in ([] if underground else a.get("pedestrians", [])):  # below ground: the surface world isn't shown
		var next: Dictionary = later_peds.get(ped["id"], ped)
		var p := StateBuffer.blend(ped, next, t, origin)
		var c := Vector2(p.x, p.y)
		if ped.has("tennis_ball"):
			var ball: Array = ped["tennis_ball"]
			var later: Array = next.get("tennis_ball", ball)
			var at := MapMath.point(origin, lerpf(ball[0], later[0], t), lerpf(ball[1], later[1], t))
			if view_rect.has_point(at):
				_tennis_balls.append(Vector3(at.x, at.y, lerpf(ball[2], later[2], t)))
		if ped.has("beach_ball"):
			var ball: Array = ped["beach_ball"]
			var later: Array = next.get("beach_ball", ball)
			var at := MapMath.point(origin, lerpf(ball[0], later[0], t), lerpf(ball[1], later[1], t))
			if view_rect.has_point(at):
				var height_scale := 0.7 if ped.get("activity", "") == "beach_volleyball" else 0.35
				_beach_balls.append(Vector4(at.x, at.y, lerpf(ball[2], later[2], t), height_scale))
		var golf: Dictionary = ped.get("golf", {})
		if not golf.is_empty():
			var later_golf: Dictionary = next.get("golf", golf)
			var ball: Array = golf["ball"]
			var later_ball: Array = later_golf.get("ball", ball)
			var pin: Array = golf["pin"]
			_golf_rows.append([MapMath.point(origin, lerpf(ball[0], later_ball[0], t), lerpf(ball[1], later_ball[1], t)),
				lerpf(ball[2], later_ball[2], t), MapMath.point(origin, pin[0], pin[1]), golf.get("holed", false)])
		if not view_rect.has_point(c):
			continue
		var dog: Dictionary = ped.get("dog", {})
		if not dog.is_empty():
			var next_dog: Dictionary = next.get("dog", dog)
			var dog_at := MapMath.point(origin, lerpf(float(dog["x"]), float(next_dog.get("x", dog["x"])), t), lerpf(float(dog["y"]), float(next_dog.get("y", dog["y"])), t))
			var dog_heading := lerp_angle(float(dog.get("heading", 0.0)), float(next_dog.get("heading", dog.get("heading", 0.0))), t)
			_dog_rows.append([c, dog_at, dog_heading, dog])
			count += 1
		_pedestrian(c, p.z, ped, lerpf(ped.get("animation_time", 0.0), next.get("animation_time", 0.0), t))
		count += 1
	if not underground:
		_pucks(a, b, t)
	var later_npc_rows := _by_id(b.get("npcs", []))
	for npc in a.get("npcs", []):  # NPC drivers out of their car are drawn as pedestrians
		if underground or not npc.get("is_on_foot", false):
			continue
		var p := StateBuffer.blend(npc, later_npc_rows.get(npc["id"], npc), t, origin)
		var c := Vector2(p.x, p.y)
		if view_rect.has_point(c):
			_pedestrian(c, p.z, {"color": npc.get("color", [200, 200, 200])}, 0.0)
			count += 1
	if not underground:
		count += _brawls(a, b, t, view_rect)
	if a.get("on_foot", false) and not player_fighting(a) and not first_person:  # in a brawl the fighter figure is the player
		var walker := StateBuffer.blend(a["player_pedestrian"], b.get("player_pedestrian", a["player_pedestrian"]), t, origin)
		var facing := float(a["player_pedestrian"].get("facing", walker.z))  # the way it moves (protocol.player_walker_dict)
		_pedestrian(Vector2(walker.x, walker.y), facing, player_walker(a["player_pedestrian"]), _clock)
		count += 1

	_route(a)
	_target(a)

	var player: Dictionary = a["player"]
	var taxi := StateBuffer.blend(player, b.get("player", player), t, origin)
	var taxi_at := Vector2(taxi.x, taxi.y)
	var taxi_length: float = player.get("length_m", 4.4)
	var road: Dictionary = a.get("road", {}) if typeof(a.get("road")) == TYPE_DICTIONARY else {}
	var taxi_under: bool = not road.get("bridge", false) and covered.call(taxi_at, int(road.get("layer", 0)))
	if player.get("engine_on", false) and not taxi_under:
		_exhaust = lerpf(_exhaust, float(player.get("throttle", 0.0)), 0.15)  # eased: no flicker per snapshot
		_smoke(taxi_at, taxi.z, taxi_length, _clock, true, _exhaust)
	taxi_sign_on = taxi_sign_lit(a.get("taxi", {}))
	_player_speed = absf(float(player.get("speed", 0.0)))
	var later: Dictionary = b.get("player", player)
	_player_air = player_air(player, later, t)
	_driven = true
	_vehicle(taxi_at, taxi.z, taxi_length, player.get("width_m", 1.8), RS.TAXI_BODY, "car", true,
		player.get("engine_on", false), player.get("braking", false), is_reversing(player.get("speed", 0.0)), "", 0.0, false, taxi_under,
		taxi_layer(a))
	_driven = false
	taxi_sign_on = false
	var smoke_timer: float = a.get("taxi", {}).get("taxi_smoke_timer", 0.0)
	if smoke_timer > 0.0:
		_smoke(taxi_at, taxi.z, taxi_length, 5.0 - smoke_timer)
	var shout := shout_for(a)
	if not shout.is_empty():  # the rage shout above the taxi, before the NPCs
		_bubble(taxi_at, 0.7 * taxi_length, 6.0, shout[0], RS.SHOUT, RS.SHOUT_BORDER, shout[1])
	count += 1

	var later_npcs := _by_id(b.get("npcs", []))
	ploughing = str(a.get("weather", {}).get("weather_type", "")) == "snow" or float(a.get("weather", {}).get("road_snow", 0.0)) > 0.1
	for npc in a.get("npcs", []):
		if underground or not drawn_as_vehicle(npc):
			continue
		var p := StateBuffer.blend(npc, later_npcs.get(npc["id"], npc), t, origin)
		var c := Vector2(p.x, p.y)
		if not view_rect.has_point(c):
			continue
		body_style = absi(hash(npc["id"]))  # its own body, every frame the same
		vehicle_id = npc["id"]
		taxi_sign_on = not npc.get("taxi_fare", false)  # a competitor taxi: lit when free, off with a passenger aboard
		_vehicle(c, p.z, npc["length_m"], npc["width_m"], _rgb(npc["color"]), npc.get("vehicle_type", "car"),
			npc.get("is_taxi", false), npc.get("state", "") != "PARKED", npc.get("braking", false), is_reversing(npc.get("speed", 0.0)),
			npc.get("turn_signal", ""), npc.get("turn_signal_elapsed", 0.0), npc.get("fallen", false),
			int(npc.get("layer", 0)) <= 0 and covered.call(c, int(npc.get("layer", 0))), int(npc.get("layer", 0)))
		if npc.has("trailer"):  # a towed trailer: its own body, swinging on the hitch (server trailers.py)
			_trailer(npc["trailer"], later_npcs.get(npc["id"], npc).get("trailer", npc["trailer"]), t)
		if npc.get("bus_line") != null:  # a line bus: its number, like the destination display
			_bus_number(c, p.z, str(npc["bus_line"]))
		var crashed: float = npc.get("crashed_timer", 0.0)
		if crashed > 0.0:
			_smoke(c, p.z, npc["length_m"], crashed if is_finite(crashed) else _clock)
		var cursing: float = npc.get("curse_timer", 0.0)
		if cursing > 0.0:  # bumped by the taxi: the driver's curse, like a pedestrian's
			_bubble(c, float(npc["length_m"]) * 0.5, 6.0, str(npc.get("curse_text", "@#*!%")),
				RS.CURSE_TEXT, RS.CURSE_BORDER, 1.0 if cursing >= 0.5 else cursing / 0.5)
		count += 1
	if Buildings3D.current != null:
		if Buildings3D.opaque and not underground:
			_trains_3d(a, b, t)
			_people_3d()
			_props_3d(a, b, t)
		Buildings3D.current.end_cars()

	if a.get("taxi", {}).get("current_passenger") is Dictionary:
		var passenger: Dictionary = a["taxi"]["current_passenger"]
		if a["taxi"].get("state") == "DROPOFF" and passenger.get("nausea_warning_timer", 0.0) > 0.0:
			_bubble(taxi_at, 2.5, 6.0, T.text("nausea", language), RS.NAUSEA_TEXT, RS.NAUSEA_TEXT, 1.0, 16, true)

	_booked_arrow(a, b, t, later_peds)
	if _marks != null:
		_marks.commit()
		_drop_unseen_texts()

	drawn_entities = count + _trains_drawn
	_people.queue_redraw()
	_overlay.queue_redraw()
	_cars.queue_redraw()
	_cars_under.queue_redraw()
	_lamps.queue_redraw()  # this frame's lamps and halos, collected above
	_glow.queue_redraw()
	interp_usec = Time.get_ticks_usec() - started
	preload("res://perf.gd").add("entities_draw", interp_usec)


## Trains, last (after the bridge rails),
## from the same sample as everything else.
func _draw_trains() -> void:
	_trains_drawn = 0
	_draw_train_cars(_trains, false)


## Ferries, under the vehicles they carry.
func _draw_ferries() -> void:
	_draw_train_cars(_ferries, true)


func _draw_train_cars(node: Node2D, ferries: bool) -> void:
	if _frame.is_empty() or underground or Buildings3D.opaque:  # --outdoor-3d: _trains_3d, in the body pool's frame
		return
	var a: Dictionary = _frame["a"]
	var b: Dictionary = _frame["b"]
	var t: float = _frame["t"]
	var later_trains := _by_id(b.get("trains", []))
	for train in a.get("trains", []):
		var next: Dictionary = later_trains.get(train["id"], train)
		var same_cars: bool = next["cars"].size() == train["cars"].size()
		for i in train["cars"].size():
			var car: Array = train["cars"][i]
			var to: Array = next["cars"][i] if same_cars else car
			var c := MapMath.point(origin, lerpf(car[0], to[0], t), lerpf(car[1], to[1], t))
			if (str(car[4]) == "ferry") != ferries or not view_rect.grow(float(car[3])).has_point(c):
				continue
			_train_car(c, lerp_angle(car[2], to[2], t), car[3], str(car[4]), node)
		_trains_drawn += 0 if ferries else 1


## Step 6 (--outdoor-3d): every train and tram car in view as a 3D car, up on a rail deck where it crosses one.
func _trains_3d(a: Dictionary, b: Dictionary, t: float) -> void:
	var later_trains := _by_id(b.get("trains", []))
	for train in a.get("trains", []):
		var next: Dictionary = later_trains.get(train["id"], train)
		var same_cars: bool = next["cars"].size() == train["cars"].size()
		for i in train["cars"].size():
			var car: Array = train["cars"][i]
			var to: Array = next["cars"][i] if same_cars else car
			var c := MapMath.point(origin, lerpf(car[0], to[0], t), lerpf(car[1], to[1], t))
			if not view_rect.has_point(c):
				continue
			var profile := str(car[4])
			var width: float = RS.train_width(profile)
			var heading := lerp_angle(car[2], to[2], t)
			var ferry := profile == "ferry"
			var pose := body_pose(c, heading, float(car[3]), width, 0, "rail_%s_%d" % [train["id"], i],
				func(p: Vector2) -> float: return float(rail_height.call(p, ferry)))
			var train_kind := "ferry" if ferry else "tram" if profile.begins_with("tram") else "train"
			if log_poses:
				pose_log.append([train_kind, c, 0, train["id"], true])
			if absf(pose.y) >= absf(float(last_pitch.get(train_kind, 0.0))):
				last_pitch[train_kind] = pose.y
			Buildings3D.current.vehicle("ferry" if ferry else "tram" if profile.begins_with("tram") else "train", c, heading, float(car[3]), width,
				Color.WHITE, 0, pose.x, {"profile": profile}, Vector2(pose.y, pose.z))
		_trains_drawn += 1


var rail_height := func(_at: Vector2, _ferry := false) -> float: return 0.0  # map_layer.rail_height (main.gd): the rails or water surface, up on a rail deck
var wildlife: Node = null  # main.gd's WildlifeLayer: its larger animals are 3D with --outdoor-3d


## Step 6 (--outdoor-3d): this frame's people (posed by their animation
## state), dogs, holiday elves and the larger wild animals as 3D bodies;
## their 2D drawing (_draw_people, wildlife) is left out.
## docs/specs/male-facial-hair-and-arm-fix.md: a man's facial hair 0-5 by id (/ 8: apart from the clothing variant); others 0.
static func beard_style(ped: Dictionary) -> int:
	var gender := str(ped.get("resident", {}).get("gender", "")) if ped.get("resident") is Dictionary else ""
	return (absi(hash(ped.get("id", ped.get("color", [])))) / 8) % 6 if gender in ["male", "man", "m"] and ped.get("costume", "") == "" else 0


## The game balls, pucks and the golf pin and ball as small solids in the shared world (their
## canvas drawing, _draw_people, is left out): a shadow on the ground, the ball above it.
func _props_3d(a: Dictionary, b: Dictionary, t: float) -> void:
	if _marks == null:
		return
	for ball in _tennis_balls:
		var ground := Vector2(ball.x, ball.y)
		_marks.disc(_g(ground, 0.05), 0.08, RS.PED_SHADOW, 8)
		_marks.blob(_g(ground, ball.z + 0.07), 0.07, 0.07, Color8(220, 245, 65))
	for ball in _beach_balls:
		var ground := Vector2(ball.x, ball.y)
		_marks.disc(_g(ground, 0.05), 0.2, RS.PED_SHADOW, 8)
		_marks.blob(_g(ground, ball.z * ball.w + 0.2), 0.2, 0.2, Color8(250, 215, 60), 8)
	for row in _golf_rows:
		var pin: Vector2 = row[2]
		if view_rect.has_point(pin):
			var base := _g(pin, 0.0)
			_marks.disc(base + Vector3.UP * 0.05, 0.11, STICK_BLADE, 8)
			_marks.line(base, base + Vector3.UP * 1.6, 0.04, Color.WHITE)
			_marks.tri(base + Vector3.UP * 1.6, base + Vector3.UP * 1.15 + Vector3.RIGHT * 0.45, base + Vector3.UP * 1.15, Color8(225, 45, 40))
		if not row[3] and view_rect.has_point(row[0]):
			_marks.disc(_g(row[0], 0.05), 0.07, RS.PED_SHADOW, 8)
			_marks.blob(_g(row[0], float(row[1]) + 0.05), 0.045, 0.045, SOCCER_BALL, 6)
	for key in ["pucks", "balls"]:  # hockey pucks black; soccer balls white
		var now: Array = a.get(key, [])
		var next: Array = b.get(key, [])
		for i in now.size():
			var p: Array = now[i]
			var q: Array = next[i] if next.size() == now.size() else p
			var at := MapMath.point(origin, lerpf(p[0], q[0], t), lerpf(p[1], q[1], t))
			if not view_rect.has_point(at):
				continue
			if key == "pucks":
				_marks.disc(_g(at, 0.05), 0.12, STICK_BLADE, 8)
			else:
				_marks.blob(_g(at, 0.11), 0.11, 0.11, SOCCER_BALL, 8)
	_tennis_balls.clear()
	_beach_balls.clear()
	_golf_rows.clear()
	_puck_frame = []


## What a figure holds or shows beyond its body, as strips in the shared world (the 3D person
## model has no hand props): bottle, hockey stick, tennis racket, golf club, brawl fists, the rage flush.
func _held_3d(c: Vector2, heading: float, ped: Dictionary, ground: float) -> void:
	var h := _forward(heading)
	var side := Vector2(-h.y, h.x)
	var skin := RS.PED_HEAD
	var activity := str(ped.get("activity", ""))
	var swing := float(ped.get("stick_swing", 0.0))
	var hand := Buildings3D.to_3d(c + side * 0.35, ground + 0.95)
	if ped.get("bottle", false):
		var sipping: bool = ped.get("drinking", false) and fmod(_clock + float(absi(hash(ped.get("id", 0))) % 97) * 0.37, 9.0) < 1.5
		var mouth := Buildings3D.to_3d(c + h * 0.12 + side * 0.1, ground + 1.55)
		var grip := mouth if sipping else Buildings3D.to_3d(c + side * 0.3 + h * 0.15, ground + 1.0)
		_marks.line(grip, grip + Vector3(h.x * 0.12, 0.2 if sipping else 0.1, h.y * 0.12), 0.07, Color8(52, 104, 58))
	match activity:
		"ice_hockey":
			var blade := Buildings3D.to_3d(c + h * 0.9 + side * 0.3, ground + 0.03)
			_marks.line(hand, blade, 0.04, Color8(120, 90, 50))
			_marks.line(blade, blade - Buildings3D.to_3d(side * 0.5) + Vector3.UP * 0.0, 0.08, Color8(40, 40, 40))
		"tennis", "golf":
			var head := Buildings3D.to_3d(c + side * 0.4 + h.rotated(sin(swing * PI) * 1.2) * 1.1, ground + 0.5 + 0.4 * (1.0 - swing))
			_marks.line(hand, head, 0.04, Color8(195, 200, 205))
			if activity == "tennis":
				_marks.ring(head, 0.2, 0.03, Color8(225, 225, 215), 12, Vector3(side.x, 0.0, side.y), Vector3.UP)
		"brawl":
			for arm in [-1.0, 1.0]:
				var shoulder := Buildings3D.to_3d(c + side * 0.25 * arm, ground + 1.35)
				var reach := 0.5 + (swing * 0.6 if arm > 0.0 else 0.0)
				_marks.line(shoulder, shoulder + Vector3(h.x, 0.0, h.y) * reach, 0.1, skin)
	if ped.has("golf"):
		var golf: Dictionary = ped["golf"]
		var club := Buildings3D.to_3d(c + side * 0.4 + h * (0.8 if golf.get("club", "") == "putter" else 1.0), ground + 0.05)
		_marks.line(hand, club, 0.04, Color8(195, 200, 205))
	var rage := float(ped.get("rage", 0.0))
	if rage >= 0.1 and ped.get("animation_state", "") != "fallen":  # a red flush on the face, anger marks when extreme
		_marks.blob(Buildings3D.to_3d(c + h * 0.12, ground + 1.62), 0.14, 0.14, Color(0.85, 0.1, 0.05, 0.6 * rage), 6)
		if rage >= 0.7:
			_marks.line(Buildings3D.to_3d(c + h * 0.1, ground + 1.95), Buildings3D.to_3d(c + h * 0.1, ground + 2.15), 0.06, Color8(220, 20, 20))


func _people_3d() -> void:
	var b3: Node2D = Buildings3D.current
	var season: Array = _frame["a"].get("calendar", {}).get("season", [])
	var winter := season.size() > 0 and float(season[0]) > 0.5
	for row in _people_rows:
		var ped: Dictionary = row[2]
		if ped.get("state", "") in INDOORS:
			continue
		if float(ped.get("curse_timer", 0.0)) > 0.0:  # a curse over a figure the taxi bumped
			var timer: float = ped["curse_timer"]
			_bubble(row[0], 1.9, 6.0, str(ped.get("curse_text", "@#*!%")), RS.CURSE_TEXT, RS.CURSE_BORDER, 1.0 if timer >= 0.5 else timer / 0.5)
		if _marks != null:
			_held_3d(row[0], row[1], ped, float(deck_height.call(row[0], int(ped.get("layer", 0)), false)))
		var clothing: Color = Color8(190, 30, 35) if ped.get("costume", "") in ["santa", "elf"] else _rgb(ped.get("color", [200, 200, 200]))
		b3.person(row[0], row[1], clothing, person_pose(ped, row[3]), clampf(float(ped.get("radius_m", 0.45)) / 0.45, 0.6, 1.2),
			str(ped.get("costume", "")), float(deck_height.call(row[0], int(ped.get("layer", 0)))),
			absi(hash(ped.get("id", ped.get("color", [])))) % 8, winter, beard_style(ped), bool(ped.get("cart", false)))
	for at in elves:
		b3.person(at, -PI / 2.0, Color8(190, 30, 35), "standing", ELF_RADIUS_M / 0.45, "elf", float(deck_height.call(at, 0, false)))
	for row in _dog_rows:
		var dog: Dictionary = row[3]
		b3.animal(row[1], row[2], "dog", _rgb(dog.get("color", [120, 90, 60])), "feed" if dog.get("sniffing", false) else "stand",
			{"small": 0.6, "medium": 0.8, "large": 1.0}.get(str(dog.get("size", "medium")), 0.8), float(deck_height.call(row[1], 0, false)))
	_people_rows.clear()
	_dog_rows.clear()
	elves = PackedVector2Array()
	if wildlife == null:
		return
	var stride := "walk_a" if fmod(_clock, 0.5) < 0.25 else "walk_b"
	for creature in wildlife.animals:
		if not view_rect.has_point(creature["position"]):
			continue
		var species: String = creature["species"]
		var flying: bool = creature["state"] == "FLY"
		var pose := "fly_%d" % (int(_clock * 8.0) % 2) if flying else "feed" if creature["state"] == "FEED" else stride if creature["state"] in ["FLEE", "WANDER"] else "stand"
		var members := 5 if species == "small_bird" else 3 if species in ["pigeon", "duck"] else 2 if species == "gull" else 1
		for member in members:
			var offset := Vector2.ZERO if member == 0 else Vector2.from_angle(float(int(creature["id"]) * 2 + member * 2)) * (1.5 + member * 0.8)
			b3.animal(creature["position"] + offset, -float(creature["heading"]), species, wildlife.coat(species), pose, 1.0,
				float(deck_height.call(creature["position"] + offset, 0, false)) + (2.5 + 0.4 * sin(_clock * 5.0 + member) if flying else 0.0))


## A person's 3D pose from their animation state: a walking stride by the
## gait (as the 2D legs swing), sitting, lying (fallen, sunbathing), swimming, riding, else standing.
## Walk poses per second (6 per stride, 1.75 strides/s): above 10 so every
## 0.1 s server step shows the next pose (docs/specs/person-legs-walk-swing.md).
const WALK_POSES_PER_S := 10.5


## The on-foot player's figure as a pedestrian row (fps-3d-view section 6): the
## shared person body, standing, walking, or running at sprint speed.
static func player_walker(walker: Dictionary) -> Dictionary:
	var speed := float(walker.get("speed", 0.0))
	return {"color": [255, 217, 64], "animation_state": "walking" if speed > 0.2 else "standing", "speed": speed, "id": "player", "layer": int(walker.get("layer", 0))}


static func person_pose(ped: Dictionary, animation_time: float) -> String:
	if ped.has("pose"):  # held pose (visual_test.gd walkers)
		return str(ped["pose"])
	match str(ped.get("animation_state", "walking")):
		"walking":
			var running := float(ped.get("speed", 0.0)) >= 2.0
			return "%s_%d" % ["run" if running else "walk", floori(animation_time * (14.0 / TAU * 6.0 if running else WALK_POSES_PER_S)) % 6]
		"sitting": return "sitting"
		"fallen", "sunbathing": return "lying"
		"swimming": return "swimming"
		"riding": return "riding"
	return "standing_%d" % (floori(animation_time / 2.0 + hash(str(ped.get("id", ""))) % 2) % 2)  # idle breathing, a 4 s cycle


## This frame's lightning flash alpha (main.gd shows it above the night
## tint).
func lightning_now() -> float:
	return 0.0 if _frame.is_empty() else lightning_alpha(_frame["a"], _frame["b"], _frame["t"])


## The flash's alpha for this frame: the simulation's fading
## lightning_intensity, blended like a position (0 without one).
static func lightning_alpha(a: Dictionary, b: Dictionary, t: float) -> float:
	var from: float = a.get("weather", {}).get("lightning_intensity", 0.0)
	var to: float = b.get("weather", {}).get("lightning_intensity", from)
	return clampf(lerpf(from, to, t), 0.0, 1.0) * RS.LIGHTNING_FLASH_MAX_ALPHA


## Where the meet's arrow points this frame: the booked passenger where
## they are drawn (by id among the pedestrians), else where the simulation
## last put them; INF when the meet has no arrow.
static func booked_arrow_at(a: Dictionary, b: Dictionary, t: float, later_peds: Dictionary, origin: Vector2) -> Vector2:
	var meet = a.get("meet")
	if typeof(meet) != TYPE_DICTIONARY or typeof(meet.get("arrow")) != TYPE_DICTIONARY:
		return Vector2.INF
	var arrow: Dictionary = meet["arrow"]
	for ped in a.get("pedestrians", []):
		if arrow.get("id") != null and ped["id"] == arrow["id"]:
			var p := StateBuffer.blend(ped, later_peds.get(ped["id"], ped), t, origin)
			return Vector2(p.x, p.y)
	return MapMath.point(origin, arrow["x"], arrow["y"])


## The booked passenger's arrow: a downward arrow over
## the booked passenger, sized in screen pixels.
func _booked_arrow(a: Dictionary, b: Dictionary, t: float, later_peds: Dictionary) -> void:
	var at := booked_arrow_at(a, b, t, later_peds, origin)
	if at == Vector2.INF or not view_rect.has_point(at):
		return
	var radius := maxf(_px(4.0), a["meet"]["arrow"].get("radius_m", 0.45))
	if _marks != null:  # a downward cone over the booked passenger's head
		var tip := _g(at, 2.1)
		for i in 8:
			var p := Vector3(cos(TAU * i / 8.0), 0.0, sin(TAU * i / 8.0)) * 0.45
			var q := Vector3(cos(TAU * (i + 1) / 8.0), 0.0, sin(TAU * (i + 1) / 8.0)) * 0.45
			_marks.tri(tip, tip + Vector3.UP * 0.9 + p, tip + Vector3.UP * 0.9 + q, RS.BOOKED_CUSTOMER)
		return
	var tip := at - Vector2(0, radius * 1.8)
	var size := maxf(_px(8.0), radius * 1.4)
	var arrow := PackedVector2Array([tip, tip + Vector2(-size, -size * 1.3), tip + Vector2(size, -size * 1.3)])
	_poly(arrow, RS.BOOKED_CUSTOMER, RS.OUTLINE, _px(2.0))


## One train vehicle: body in its profile
## colour, a white cab front on a locomotive, a white stripe along a
## restaurant car, a dark roof line.
func _train_car(c: Vector2, heading: float, length: float, profile: String, node: CanvasItem = self) -> void:
	var style: Array = RS.TRAIN_PROFILES.get(profile, RS.TRAIN_PROFILES["standard"])
	var f := _forward(heading)
	var r := _right(heading)
	var hl := length / 2.0
	var hw := RS.train_width(profile) / 2.0
	var body := _rect(c, f, r, hl, -hl, hw)
	if not drawable(body):  # a car of no length or a bad heading
		return
	node.draw_colored_polygon(body, style[0])
	if profile == "ferry":
		node.draw_colored_polygon(_rect(c, f, r, hl - 0.6, -hl + 0.6, hw - 1.0), style[1])
		for x: float in [-hl + 2.0, hl - 2.0]:
			for y: float in [-hw + 0.8, hw - 0.8]:
				node.draw_colored_polygon(_rect(c + f * x + r * y, f, r, 1.3, -1.3, 0.8), style[0])
		node.draw_colored_polygon(_rect(c + r * (hw - 1.2), f, r, 3.5, -3.5, 0.8), style[0])
		node.draw_colored_polygon(_rect(c + r * (hw - 1.2), f, r, 2.9, -2.9, 0.5), Color8(37, 62, 72))
		for x: float in [-hl * 0.55, 0.0, hl * 0.55]:
			node.draw_colored_polygon(_rect(c + f * x, f, r, 1.4, -1.4, 0.06), Color8(228, 226, 196))
		return
	if style[1] != null and profile == "locomotive":
		node.draw_colored_polygon(_rect(c, f, r, hl, hl - 3.0, hw), style[1])
	elif style[1] != null:
		node.draw_colored_polygon(_rect(c, f, r, hl - 1.0, -hl + 1.0, 0.5), style[1])
	var closed := body.duplicate()
	closed.append(body[0])
	node.draw_polyline(closed, RS.TRAIN_ROOF_LINE, _px(1.0))
