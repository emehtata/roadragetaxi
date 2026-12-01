## Map labels, one screen-space overlay over
## the world and under the HUD. The server sends each chunk's candidates
## ([x, y, text, category]); this declutters per view: by
## priority (districts, waters, areas, buildings, roads), each name once,
## no overlaps, at most 35, buildings from 0.45 px/m and roads from
## 0.35 px/m. Redrawn when the view moves 16 px, the zoom or the loaded
## chunks change - not per frame.
extends Control

const MAX_LABELS := 35
const STYLES := [  # [text colour, background, border or null, font size] per category
	[Color8(255, 230, 120), Color8(30, 25, 10, 220), Color8(200, 170, 70), 15],  # district
	[Color8(160, 225, 255), Color8(10, 30, 50, 210), null, 15],  # water
	[Color8(190, 255, 190), Color8(15, 45, 15, 210), null, 15],  # named area
	[Color8(255, 225, 135), Color8(45, 30, 12, 220), Color8(205, 150, 55), 16],  # building
	[Color8(255, 255, 255), Color8(25, 25, 25, 210), null, 15],  # road
]
const MIN_PX_PER_M := [0.0, 0.0, 0.0, 0.45, 0.35]

var mode := 0  # L cycles: 0 none (the start), 1 street names, 2 everything
var map_layer: Node2D  # MapLayer: the loaded chunks and their labels
var _font: Font
var _key := []  # what the last drawing was for: [view, chunks, hidden, mode]
var _project := Callable()  # layer point -> screen pixels through the live Camera3D (Vector2.INF when behind it)


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_font = ThemeDB.fallback_font


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and (event.keycode == KEY_L or event.physical_keycode == KEY_L):
		mode = (mode + 1) % 3
		_key = []  # redraw now


## main.gd, each frame: redraw when the camera view (`view_key`: its snapped pose and
## field of view) or the chunks changed. Labels are world markers: placed by the
## camera's projection, so they work from the top-down, chase and eye cameras.
func update_view(project: Callable, chunk_count: int, hidden: bool, view_key = null) -> void:
	var key := [view_key, chunk_count, hidden, mode]
	if key == _key:
		return
	_key = key
	_project = project
	visible = not hidden and mode > 0
	queue_redraw()


static var _sizes := {}  # [text, font size] -> pixel size (godot-18: measured once, not every redraw)


static func text_size(font: Font, text: String, font_size: int) -> Vector2:
	var key := "%d|%s" % [font_size, text]
	if not _sizes.has(key):
		_sizes[key] = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	return _sizes[key]


## Occlusion policy (docs/architecture/world-markers.md): in the eye and chase cameras a label is
## dropped when a building standing on the line from the camera to it is taller than that line there
## (labels sit on the ground; the building holding the label does not hide it). The top-down camera
## looks straight down: nothing stands in front of a label. Footprints are cached per chunk.
static func building_hides(eye: Vector2, eye_height: float, at: Vector2, footprints: Array) -> bool:
	for building in footprints:  # [points, rect, height]
		var rect: Rect2 = building[1]
		if not rect.expand(eye).intersects(rect.expand(at)) or Geometry2D.is_point_in_polygon(at, building[0]):
			continue
		var points: PackedVector2Array = building[0]
		for i in points.size():
			var hit = Geometry2D.segment_intersects_segment(eye, at, points[i], points[(i + 1) % points.size()])
			if hit != null:
				var along: float = eye.distance_to(hit) / maxf(eye.distance_to(at), 0.001)
				if eye_height * (1.0 - along) < float(building[2]):
					return true
	return false


func _footprints(view: Rect2) -> Array:
	var result: Array = []
	for chunk in map_layer._chunks.values():
		if chunk._bounds_rect.size != Vector2.ZERO and not chunk._bounds_rect.intersects(view):
			continue
		if not chunk.has_meta("label_footprints"):
			var list: Array = []
			var styles: Array = chunk._data.get("building_styles", [])
			var buildings: Array = chunk._data.get("buildings", [])
			for i in buildings.size():
				if buildings[i].size() >= 3:
					var points: PackedVector2Array = chunk._points(buildings[i])
					list.append([points, preload("res://map_chunk.gd")._rect(points), float(styles[i][2]) if i < styles.size() and styles[i].size() > 2 else 6.0])
			chunk.set_meta("label_footprints", list)
		result.append_array(chunk.get_meta("label_footprints"))
	return result


## The labels to show for a view: [[screen position, text, category], ...]
## by priority. `candidates` are [x, y, text, category] in layer coordinates;
## `project` maps a layer point to the screen (Vector2.INF: behind the camera). The zoom
## gates are pixels per metre at the label itself, so distance thins them out in 3D views.
static func declutter(candidates: Array, project: Callable, screen: Vector2, font: Font, label_mode := 2, hidden := Callable()) -> Array:
	var by_category := [[], [], [], [], []]
	for label in candidates:
		by_category[clampi(int(label[3]), 0, 4)].append(label)
	var placed: Array = []
	var rects: Array = []
	var seen := {}
	for category in 5:
		if label_mode <= 0 or label_mode == 1 and category != 4:  # mode 1 draws only road names
			continue
		for label in by_category[category]:
			if placed.size() >= MAX_LABELS:
				return placed
			var text: String = label[2]
			if seen.has(text):
				continue
			var here := Vector2(label[0], label[1])
			if hidden.is_valid() and hidden.call(here):  # behind a building, seen from the eye or chase camera
				continue
			var at: Vector2 = project.call(here)
			if at == Vector2.INF or at.x < 10.0 or at.x > screen.x - 10.0 or at.y < 80.0 or at.y > screen.y - 20.0:
				continue
			var px_per_m := at.distance_to(project.call(here + Vector2.RIGHT))
			if px_per_m < MIN_PX_PER_M[category]:
				continue
			var size := text_size(font, text, STYLES[category][3]) + Vector2(10, 6)
			var box := Rect2(at - size / 2.0, size)
			if rects.any(func(r): return r.intersects(box)):
				continue
			rects.append(box)
			seen[text] = true
			placed.append([box, text, category])
	return placed


func _draw() -> void:
	if map_layer == null or not _project.is_valid():
		return
	var started := Time.get_ticks_usec()
	# godot-18: only the chunks under the view, their label positions converted once per chunk.
	var view: Rect2 = preload("res://buildings_3d.gd").view_rect(size)
	var candidates: Array = []
	for chunk in map_layer._chunks.values():
		if chunk._bounds_rect.size == Vector2.ZERO or chunk._bounds_rect.intersects(view):
			candidates.append_array(chunk.label_candidates())
	var hidden := Callable()
	var b3 = preload("res://buildings_3d.gd").current
	if b3 != null and b3.windshield_on:
		var footprints := _footprints(view)
		var eye3: Vector3 = b3._camera.global_position
		hidden = func(at: Vector2) -> bool: return building_hides(Vector2(eye3.x, eye3.z), eye3.y - b3.windshield_elevation, at, footprints)
	for label in declutter(candidates, _project, size, _font, mode, hidden):
		var style: Array = STYLES[label[2]]
		var box: Rect2 = label[0]
		draw_rect(box, style[1])
		if style[2] != null:
			draw_rect(box, style[2], false, 1.0)
		draw_string(_font, box.position + Vector2(5, 3 + _font.get_ascent(style[3])), label[1], HORIZONTAL_ALIGNMENT_LEFT, -1, style[3], style[0])
	preload("res://perf.gd").add("labels_draw", Time.get_ticks_usec() - started)
