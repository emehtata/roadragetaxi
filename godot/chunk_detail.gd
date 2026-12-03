## Shared static-world placement/math, explicit 3D sign refreshes and the
## sports-line texture producers retained by MapChunk's bounded marking viewport.
extends RefCounted

const B3 := preload("res://buildings_3d.gd")
const FIELDS_FROZEN_WINTER_WEIGHT := 0.5  # shared fallback when older server state omits fields_frozen


static func _rgb(values: Array) -> Color:
	return Color8(int(values[0]), int(values[1]), int(values[2]))


static func _valid(polygon: PackedVector2Array) -> bool:
	return polygon.size() >= 3 and not Geometry2D.triangulate_polygon(polygon).is_empty()


## World-aligned decorative rows, bounded per clipped chunk and kept inside its polygon.
static func site_detail_positions(polygon: PackedVector2Array, kind: String, origin: Vector2) -> PackedVector2Array:
	var positions := PackedVector2Array()
	if kind not in ["biergarten", "grave_yard", "cemetery"] or not _valid(polygon):
		return positions
	var bounds := Rect2(polygon[0], Vector2.ZERO)
	for point in polygon:
		bounds = bounds.expand(point)
	var spacing := 6.0 if kind == "biergarten" else 4.0
	spacing *= maxf(1.0, ceilf(sqrt(bounds.get_area() / (spacing * spacing * 192.0))))
	var half := 1.8 if kind == "biergarten" else 1.1
	var x0 := ceili((bounds.position.x + origin.x) / spacing)
	var x1 := floori((bounds.end.x + origin.x) / spacing)
	var y0 := ceili((origin.y - bounds.end.y) / spacing)
	var y1 := floori((origin.y - bounds.position.y) / spacing)
	for row in range(y0, y1 + 1):
		for column in range(x0, x1 + 1):
			var at := MapMath.point(origin, column * spacing, row * spacing)
			var inside := Geometry2D.is_point_in_polygon(at, polygon)
			for offset in [Vector2(-half, -half), Vector2(half, -half), Vector2(half, half), Vector2(-half, half)]:
				inside = inside and Geometry2D.is_point_in_polygon(at + offset, polygon)
			if inside:
				positions.append(at)
				if positions.size() >= 256:
					return positions
	return positions


## Ice hockey markings (IIHF, laid out on a 60 x 30 m rink and scaled to
## each rink's own rectangle, state chunk "rinks"): centre and blue lines,
## goal lines, the centre circle and faceoff circles and spots, goal
## creases and goals. Only on frozen ice, like the ice itself.
const RINK_RED := Color8(200, 32, 44)
const RINK_BLUE := Color8(32, 84, 190)
const RINK_CREASE := Color8(126, 184, 236)
const RINK_NET := Color8(236, 238, 240)
const IIHF_LENGTH := 60.0
const IIHF_WIDTH := 30.0
const GOAL_LINE_U := 26.0  # 4 m from the end boards
const BLUE_LINE_U := 8.75
const GOAL_LINE_HALF_V := 12.5  # inside the corner rounding (OSM rinks often have sharper corners than 8.5 m)
const FACEOFF_V := 7.0
const FACEOFF_RADIUS := 4.5


static func draw_rink_markings(chunk, node: Node2D) -> void:
	if not chunk.fields_frozen():
		return  # gravel in summer: no markings
	for rink in chunk._data.get("rinks", []):
		var frame := RinkFrame.new(chunk, rink, float(rink[3]) / IIHF_LENGTH, float(rink[4]) / IIHF_WIDTH)
		var r := frame.radius_scale
		var half_width := IIHF_WIDTH / 2.0
		frame.line(node, 0.0, -half_width, 0.0, half_width, RINK_RED, 0.3)
		for side: float in [-1.0, 1.0]:
			var blue: float = side * BLUE_LINE_U
			var goal: float = side * GOAL_LINE_U
			frame.line(node, blue, -half_width, blue, half_width, RINK_BLUE, 0.3)
			frame.line(node, goal, -GOAL_LINE_HALF_V, goal, GOAL_LINE_HALF_V, RINK_RED, 0.1)
			# The goal crease: a light blue half circle in front of the goal, toward centre ice.
			frame.fill_arc(node, goal, 0.0, 1.8 * r, PI if side > 0.0 else 0.0, RINK_CREASE)
			# The goal: 1.83 m wide, 1.12 m deep behind the goal line.
			var back: float = goal + side * 1.12 / frame.scale_u
			frame.fill_quad(node, goal, -0.915, back, 0.915, RINK_NET)
			frame.polyline(node, [[goal, -0.915], [back, -0.915], [back, 0.915], [goal, 0.915]], RINK_RED, 0.12)
			for v: float in [-FACEOFF_V, FACEOFF_V]:
				frame.circle(node, side * (GOAL_LINE_U - 6.0), v, FACEOFF_RADIUS * r, RINK_RED, 0.1)
				frame.spot(node, side * (GOAL_LINE_U - 6.0), v, 0.3 * r, RINK_RED)
				frame.spot(node, side * (BLUE_LINE_U - 1.5), v, 0.3 * r, RINK_RED)
		frame.circle(node, 0.0, 0.0, FACEOFF_RADIUS * r, RINK_BLUE, 0.1)
		frame.spot(node, 0.0, 0.0, 0.15 * r, RINK_BLUE)


## Soccer pitch markings (FIFA, laid out on 105 x 68 m and scaled to each
## pitch's rectangle, state chunk "soccer_pitches"): the boundary, halfway
## line, centre circle and spot, penalty and goal areas, penalty spots and
## arcs, corner arcs and the goals. Only while there is no snow on the
## pitch (server SOCCER_SNOW_WEIGHT, the same weight soccer is played by).
const PITCH_LINE := Color8(244, 246, 240)
const PITCH_NET := Color8(205, 210, 205)
const FIFA_LENGTH := 105.0
const FIFA_WIDTH := 68.0
const PITCH_SNOW_WEIGHT := 0.05
const PITCH_LINE_WIDTH := 0.12


static func draw_soccer_markings(chunk, node: Node2D) -> void:
	if chunk.fields_frozen() or chunk._season[0] >= PITCH_SNOW_WEIGHT:
		return  # under ice or snow
	for pitch in chunk._data.get("soccer_pitches", []):
		var frame := RinkFrame.new(chunk, pitch, float(pitch[3]) / FIFA_LENGTH, float(pitch[4]) / FIFA_WIDTH)
		var r := frame.radius_scale
		var half_u := FIFA_LENGTH / 2.0
		var half_v := FIFA_WIDTH / 2.0
		var w := PITCH_LINE_WIDTH
		frame.polyline(node, [[-half_u, -half_v], [half_u, -half_v], [half_u, half_v], [-half_u, half_v], [-half_u, -half_v]], PITCH_LINE, w)
		frame.line(node, 0.0, -half_v, 0.0, half_v, PITCH_LINE, w)
		frame.circle(node, 0.0, 0.0, 9.15 * r, PITCH_LINE, w)
		frame.spot(node, 0.0, 0.0, 0.2 * r, PITCH_LINE)
		for side: float in [-1.0, 1.0]:
			var goal: float = side * half_u
			var box: float = goal - side * 16.5
			var small: float = goal - side * 5.5
			frame.polyline(node, [[goal, -20.16], [box, -20.16], [box, 20.16], [goal, 20.16]], PITCH_LINE, w)
			frame.polyline(node, [[goal, -9.16], [small, -9.16], [small, 9.16], [goal, 9.16]], PITCH_LINE, w)
			var spot: float = goal - side * 11.0
			frame.spot(node, spot, 0.0, 0.2 * r, PITCH_LINE)
			# The penalty arc: the 9.15 m circle round the spot, outside the area.
			var half_arc := acos(5.5 / 9.15)
			var facing := PI if side > 0.0 else 0.0
			frame.arc(node, spot, 0.0, 9.15 * r, facing - half_arc, facing + half_arc, PITCH_LINE, w)
			for v: float in [-half_v, half_v]:  # corner arcs, into the pitch
				var start := atan2(-signf(v), -side)
				frame.arc(node, goal, v, 1.0 * r, start - PI / 4.0, start + PI / 4.0, PITCH_LINE, w)
			# The goal: 7.32 m between the posts, a net 2 m deep behind the line.
			var back: float = goal + side * 2.0 / frame.scale_u
			frame.fill_quad(node, goal, -3.66, back, 3.66, PITCH_NET)
			frame.polyline(node, [[goal, -3.66], [back, -3.66], [back, 3.66], [goal, 3.66]], PITCH_LINE, 0.2)


## A rink's markings space: (u, v) metres on a 60 x 30 m IIHF rink, u along
## its length, mapped onto this rink's rectangle and into chunk points.
class RinkFrame:
	var chunk
	var centre: Vector2
	var axis_u: Vector2
	var axis_v: Vector2
	var scale_u: float
	var scale_v: float
	var radius_scale: float

	func _init(owner, rink: Array, u_scale: float, v_scale: float) -> void:
		chunk = owner
		centre = Vector2(rink[0], rink[1])
		axis_u = Vector2(cos(rink[2]), sin(rink[2]))
		axis_v = Vector2(-axis_u.y, axis_u.x)
		scale_u = u_scale
		scale_v = v_scale
		radius_scale = minf(scale_u, scale_v)

	func at(u: float, v: float) -> Vector2:
		var world := centre + axis_u * u * scale_u + axis_v * v * scale_v
		return MapMath.point(chunk._origin, world.x, world.y)

	## A point `radius` world metres from (u, v), in direction `angle` of the rink's axes.
	func around(u: float, v: float, radius: float, angle: float) -> Vector2:
		var world := centre + axis_u * u * scale_u + axis_v * v * scale_v + (axis_u * cos(angle) + axis_v * sin(angle)) * radius
		return MapMath.point(chunk._origin, world.x, world.y)

	func line(node: Node2D, u0: float, v0: float, u1: float, v1: float, color: Color, width: float) -> void:
		node.draw_line(at(u0, v0), at(u1, v1), color, width)

	func polyline(node: Node2D, uvs: Array, color: Color, width: float) -> void:
		var points := PackedVector2Array()
		for uv in uvs:
			points.append(at(uv[0], uv[1]))
		node.draw_polyline(points, color, width)

	func fill_quad(node: Node2D, u0: float, v0: float, u1: float, v1: float, color: Color) -> void:
		# A net is a rectangle; draw it locally to avoid distant-coordinate triangulation.
		node.draw_set_transform(at(0.0, 0.0), -axis_u.angle())
		node.draw_rect(Rect2(Vector2(u0 * scale_u, -v0 * scale_v),
			Vector2((u1 - u0) * scale_u, -(v1 - v0) * scale_v)).abs(), color)
		node.draw_set_transform(Vector2.ZERO)

	func circle(node: Node2D, u: float, v: float, radius: float, color: Color, width: float) -> void:
		var points := PackedVector2Array()
		for i in 33:
			points.append(around(u, v, radius, TAU * i / 32.0))
		node.draw_polyline(points, color, width)

	## An arc round (u, v) from angle `from` to `to` (rink angles: 0 is +u).
	func arc(node: Node2D, u: float, v: float, radius: float, from: float, to: float, color: Color, width: float) -> void:
		var points := PackedVector2Array()
		for i in 17:
			points.append(around(u, v, radius, lerpf(from, to, i / 16.0)))
		node.draw_polyline(points, color, width)

	func spot(node: Node2D, u: float, v: float, radius: float, color: Color) -> void:
		var points := PackedVector2Array()
		for i in 12:
			var angle := TAU * i / 12.0
			points.append(Vector2(cos(angle), -sin(angle)) * radius)
		node.draw_set_transform(at(u, v))
		node.draw_colored_polygon(points, color)
		node.draw_set_transform(Vector2.ZERO)

	## A filled half circle centred on (u, v), bulging toward `facing` (rink angle: 0 is +u).
	func fill_arc(node: Node2D, u: float, v: float, radius: float, facing: float, color: Color) -> void:
		var points := PackedVector2Array([Vector2.ZERO])
		for i in 17:
			var angle := facing - PI / 2.0 + PI * i / 16.0
			points.append(Vector2(cos(angle), -sin(angle)) * radius)
		node.draw_set_transform(at(u, v), -axis_u.angle())
		node.draw_colored_polygon(points, color)
		node.draw_set_transform(Vector2.ZERO)


## The height of canopy `index` (chunk canopy_heights, in step with canopies; 6 m without).
static func canopy_height(chunk, index: int) -> float:
	var heights: Array = chunk._data.get("canopy_heights", [])
	return float(heights[index]) if index < heights.size() else 6.0


## Server-directed signs/cameras refresh their shared-world geometry explicitly.
static func refresh_signs(chunk, flash_index) -> void:
	var rows: Array = []
	for sign in chunk._data.get("signs", []):
		rows.append(["stop" if sign[2] == "stop" else "yield", MapMath.point(chunk._origin, sign[0], sign[1]), Vector2(cos(sign[3]), -sin(sign[3]))])
	for camera in chunk._data.get("speed_cameras", []):
		rows.append(["camera", MapMath.point(chunk._origin, camera[1], camera[2]), Vector2(-cos(camera[3]), sin(camera[3])),
			flash_index != null and int(flash_index) == int(camera[0])])
	chunk._set_dynamic_3d("signs", B3.plates_node(rows, chunk.ground_heights))
## Bus stops: the bay, a shelter, "BUS" along the road.
static func refresh_bus_stops(chunk) -> void:
	var rows: Array = []
	for stop in chunk._data.get("bus_stops", []):
		if stop.has("sign"):
			rows.append(["bus", MapMath.point(chunk._origin, stop["sign"][0], stop["sign"][1]), Vector2(cos(stop["angle"]), -sin(stop["angle"]))])
	chunk._set_dynamic_3d("bus_signs", B3.plates_node(rows, chunk.ground_heights))
## Road markings over one road: the centre line on a
## road at least 6 px wide (dashed 8 m / 6 m, or solid), one-way chevrons
## every 40 m when zoomed in. Collected into `lines` [colour -> points]
## and `chevrons` for one batched call per road layer.
static func road_markings(chunk, road: Dictionary, points: PackedVector2Array, lines: Dictionary, chevrons: PackedVector2Array) -> void:
	var center = road.get("center")
	if center != null and 2.0 * float(road.get("half_width_m", 1.5)) * chunk._px_per_m >= 6.0:
		var color := _rgb(center)
		if not lines.has(color):
			lines[color] = PackedVector2Array()
		if int(center[3]) == 2:
			for i in points.size() - 1:
				lines[color].append_array(PackedVector2Array([points[i], points[i + 1]]))
		else:
			for dash in chunk.dashes(points, maxf(chunk._px(6.0), 8.0), maxf(chunk._px(4.0), 6.0)):
				lines[color].append_array(PackedVector2Array([dash[0], dash[1]]))
	var oneway := int(road.get("oneway", 0))
	if oneway == 0 or chunk._px_per_m <= 1.5:
		return
	var path := points if oneway > 0 else points.duplicate()
	if oneway < 0:
		path.reverse()
	var carry := 0.0
	for i in path.size() - 1:
		var a := path[i]
		var b := path[i + 1]
		var length := a.distance_to(b)
		if length < 1.0:
			continue
		var u := (b - a) / length
		while carry < length:
			if carry > 5.0:
				var at := a + u * carry
				var arm := maxf(chunk._px(3.0), 4.0)
				chevrons.append_array(PackedVector2Array([at - u.rotated(-0.6) * arm, at, at, at - u.rotated(0.6) * arm]))
			carry += 40.0
		carry -= length


static func draw_volleyball_courts(chunk, node: Node2D) -> void:
	if chunk._season[0] >= PITCH_SNOW_WEIGHT:
		return
	for court in chunk._data.get("volleyball_courts", []):
		var frame := RinkFrame.new(chunk, court, float(court[3]), float(court[4]))
		frame.fill_quad(node, -.48, -.48, .48, .48, Color8(220, 203, 156))
		frame.polyline(node, [[-.45,-.43],[.45,-.43],[.45,.43],[-.45,.43],[-.45,-.43]], Color8(55, 105, 195), .08)


static func draw_tennis_courts(chunk, node: Node2D) -> void:
	if chunk.fields_frozen() or chunk._season[0] >= PITCH_SNOW_WEIGHT:
		return
	for court in chunk._data.get("tennis_courts", []):
		var frame := RinkFrame.new(chunk, court, float(court[3]), float(court[4]))
		frame.fill_quad(node, -.49, -.49, .49, .49, Color8(65, 117, 88))
		frame.fill_quad(node, -.42, -.4, .42, .4, Color8(65, 125, 166))
		frame.polyline(node, [[-.42,-.4],[.42,-.4],[.42,.4],[-.42,.4],[-.42,-.4]], PITCH_LINE, .07)
		for v: float in [-.3, .3]:
			frame.line(node, -.42, v, .42, v, PITCH_LINE, .07)
		for u: float in [-.226, .226]:
			frame.line(node, u, -.3, u, .3, PITCH_LINE, .07)
		frame.line(node, -.226, 0, .226, 0, PITCH_LINE, .07)
		for u: float in [-.42, .42]:
			frame.line(node, u, -.015, u - signf(u)*.015, -.015, PITCH_LINE, .07)
		# A dark mesh net with a bright top tape and posts.
		frame.line(node, 0, -.44, 0, .44, Color8(35, 45, 42), .30)
		frame.line(node, 0, -.44, 0, .44, PITCH_LINE, .08)
		for v: float in [-.44, .44]:
			frame.spot(node, 0, v, .18, Color8(45, 55, 48))
