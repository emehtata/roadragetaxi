## On foot, the front doors of the houses nearby (state home_door.doors, the
## server's choice): a pulsing ring on the door and an arrow pointing in, the
## home's in gold; at the one in reach an E key cap. Screen-pixel sizes,
## unshaded so they show at night. Presentation only.
extends Control

const MapMath := preload("res://map_math.gd")
const HOME := Color("ffcd1a")
const HOUSE := Color("dfe9f2")
const REACH_M := 2.5  # home.py DOOR_REACH_M: the nearest door within this gets the E cap

var doors: Array = []  # [map position, outward direction (layer), is home]
var available := false  # E goes in at doors[0]
var project := Callable()  # layer point (+ metres up) -> screen through the live Camera3D (main.gd _projector)
var _time := 0.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = false


func show_doors(door_state: Dictionary, origin: Vector2, projector: Callable) -> void:
	doors.clear()
	for row in door_state.get("doors", []):
		doors.append([MapMath.point(origin, row[0], row[1]), Vector2(cos(row[2]), -sin(row[2])), bool(row[3])])
	available = bool(door_state.get("available", false)) and not doors.is_empty()
	project = projector
	visible = not doors.is_empty()
	queue_redraw()


func _process(delta: float) -> void:
	if visible:
		_time += delta
		queue_redraw()


## A world marker: placed by the camera's projection, over the world on purpose (it must be
## found through walls), skipped behind the camera.
func _draw() -> void:
	if not project.is_valid():
		return
	var pulse := 0.5 + 0.5 * sin(_time * 4.0)
	for i in doors.size():
		var at: Vector2 = doors[i][0]
		var door: Vector2 = project.call(at, 1.0)
		if door == Vector2.INF:
			continue
		var beyond: Vector2 = project.call(at + doors[i][1], 1.0)  # a metre out: the way "outward" points on screen
		var out := (beyond - door).normalized() if beyond != Vector2.INF and beyond.distance_to(door) > 0.5 else Vector2.DOWN
		var color: Color = HOME if doors[i][2] else HOUSE
		var near := i == 0 and available
		draw_arc(door, 7.0 + pulse * (4.0 if near else 2.0), 0.0, TAU, 24, Color(color, 0.9 if near else 0.6), 2.5, true)
		draw_circle(door, 2.5, color)
		# An arrow on the doorstep pointing in at the door.
		var tip := door + out * (12.0 + pulse * 3.0)
		var tail := tip + out * 12.0
		var side := out.orthogonal() * 5.0
		draw_line(tail, tip, color, 2.5, true)
		draw_colored_polygon(PackedVector2Array([tip - out * 2.0, tip + out * 6.0 + side, tip + out * 6.0 - side]), color)
		if near:
			_key_cap(door + out * 52.0, color)  # past the arrow


## "E" in a key cap, in screen pixels at `at`.
func _key_cap(at: Vector2, color: Color) -> void:
	draw_rect(Rect2(at + Vector2(-13, -13), Vector2(26, 26)), Color(0.08, 0.1, 0.13, 0.9))
	draw_rect(Rect2(at + Vector2(-13, -13), Vector2(26, 26)), color, false, 2.0)
	draw_string(ThemeDB.fallback_font, at + Vector2(-6, 7), "E", HORIZONTAL_ALIGNMENT_LEFT, -1, 18, color)
