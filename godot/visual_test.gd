## Developer visual tests (docs/visual-testing.md): main.gd adds this node
## only for `--visual-test SCENARIO.json`, which tools/visual_test.py writes
## from tools/visual_scenarios.json. It waits until every condition the
## scenario needs holds (pose, clock, weather, loaded and built chunks,
## required lamps and buildings in view, the camera), holds them for
## STABLE_FRAMES, measures `measure_s` of frames, saves the screenshot and
## writes result.json next to it - or, at the timeout, a failed result with
## the conditions still missing and no screenshot.
extends Node

const TIMEOUT_S := 240.0
const PROGRESS_S := 10.0  # a readiness line in godot.log this often
const STALL_S := 60.0  # the same missing list this long: stalled, fail with it
var _progress_at := 0.0
const STABLE_FRAMES := 60
const POSE_M := 1.0
const HEADING_RAD := 0.02
const CLOCK_S := 120.0  # game seconds: the start minute, plus the server's first ticks

var main: Node
var scenario: Dictionary
var out_dir: String
var _elapsed := 0.0
var _stable := 0
var _missing: Array = []
var _measuring := false
var _measure_left := 0.0
var _air_peak := 0.0  # the highest the player's taxi has been above the road this run (capture_apex)
var _frames := PackedFloat32Array()
var _chunks_seen := -1  # chunks loaded + queued at the last check
var _chunks_changed_msec := 0
var _long_frames: Array = []  # frames over 33 ms with what ran in them and in the frame before (attribution)
var _frame_work := [0, 0, 0]  # previous frame's [main_process usec total, chunk usec total, pipeline compilations]
var _measure_failures: Array = []
var _npc_max := 0
var _npc_min_moving := 1 << 30  # fewest moving NPC cars in view during the drive
var _speed_max := 0.0
var driving := false  # measuring with `drive_s`: main.gd leaves the controls to this node
var _windshield_pressed := false
var _lane_assist_pressed := false
const CAMERA := {"third": KEY_1, "top": KEY_2, "eye": KEY_3}  # scenario "camera" and "switch": the key that selects it
var _switch_i := 0
var _switch_at := 0.0
var _chase_on_frames := 0
var _chase_last := []  # [camera position, taxi position, camera yaw] last frame in third-person
var _chase := {"max_excess_step_m": 0.0, "max_yaw_step_rad": 0.0, "frames": 0}  # acceptance 10: no camera jumps beyond the taxi's own
var _walk_phase := 0  # "walk" scenarios: 0 in the taxi, 1 getting out, 2 walking, 3 walked, 4 back to the door, 5 getting in, 6 done
var _walk_left := 0.0
var _hud_configured := false
var _hud_expected := ""
var _hud_snapshot := {}
var _home_entry_phase := 0
var _home_entry_frames := 0
var _home_entry_camera := -1
var _home_entry_evidence := {}
var _home_entry_cycles := []
var _indoor_furniture_views := []
var _indoor_target: StaticBody3D
var _indoor_hint: CanvasLayer
var _indoor_draws := 0
var _snow_snapshots := []
var _indoor_snapshot := {}
var _coaster_mesh_vertices := {}  # audit-only actual mapped path matching
var _camp_pair_mesh_vertices := {}  # audit-only actual mapped camping combination match
var _crossbuck_mesh_vertices := {}  # audit-only matching of the mapped crossing mesh
var _tower_mesh_vertices := {}  # audit-only cached 1 mm membership checks against the actual mapped tower mesh
var _roof_shelter_evidence := {}
var _moon_phase_evidence := {}
var _binoc_phase := 0  # "binoculars" scenarios: 0 raise (O), 1 settle at 2x, 2 wheel steps, 3 settle, 4 lower (O) and settle, 9 done
var _binoc_wait := 0.0
var _binoc_pending := 0
var _binoc_gap := 0.0
var _binoc_2x := {}  # what the 2x view looked like: the image and measurements the later magnification must reproduce
var _binoc_evidence := {}
var _felled_occluders := {}  # audit-only cached triangle BVHs for actual drawn buildings


## A "walk" scenario (fps-3d-view phase 1): out of the parked taxi, first
## person (I), then walk `walk.s` seconds with `walk.forward`/`walk.strafe`
## (sprint optional) towards `walk.yaw` rad left of the pose heading; the
## server moves the player, this only presses the keys. `walk.back`: then
## walk back to the driver's door until the server offers it ("door"), and
## press E there ("in").
func _walk(delta: float) -> void:
	var state: Dictionary = main.entities.shown_state()
	if state.is_empty():
		return
	var walk: Dictionary = scenario["walk"]
	var pose: Array = scenario["pose"]
	var player: Dictionary = state.get("player", {})
	if _walk_phase == 0 and not state.get("on_foot", true) and (_windshield_pressed or not scenario.get("windshield", false)) \
			and Vector2(float(player.get("x", INF)), float(player.get("y", INF))).distance_to(Vector2(pose[0], pose[1])) <= POSE_M:
		if walk.get("wait_for_map", false) and not _check_map(main.entities.player_position()).is_empty(): return
		main._interact_pending = true  # F: out of the taxi
		_walk_phase = 1
	elif _walk_phase == 1 and state.get("on_foot", false):
		if not main.walk_eye and not main.walk_chase and not walk.get("top_down", false):  # from the windshield view main.gd has switched by itself
			var walk_key := InputEventKey.new()  # 3 on foot, as the player: first person
			walk_key.keycode = KEY_3
			walk_key.pressed = true
			main._unhandled_input(walk_key)
		main.look_yaw = wrapf(float(pose[2]) + float(walk.get("yaw", 0.0)), -PI, PI)
		main.look_pitch = float(walk.get("pitch", 0.0))
		main.map_layer.buildings_3d.eye_pitch = main.look_pitch
		_walk_left = float(walk.get("s", 3.0))
		driving = true  # main.gd leaves the commands to this node
		_walk_phase = 2
	elif _walk_phase == 2 or (_walk_phase == 6 and walk.get("keep", false)):
		if _walk_phase == 2 and walk.get("wait_for_map", false) and not _check_map(main.entities.player_position()).is_empty():
			main.send({"forward": 0.0, "turn": 0.0, "sprint": false})
			return
		_walk_left -= delta
		var keep: bool = walk.get("keep", false)  # still walking in the screenshot: the figure mid-stride
		var on := _walk_left > 0.0 or keep
		var controls := {"throttle": 0.0, "brake": 0.0, "steer_left": 0.0, "steer_right": 0.0,
			"forward": float(walk.get("forward", 1.0)) if on else 0.0, "turn": -float(walk.get("strafe", 0.0)) if on else 0.0,
			"sprint": on and bool(walk.get("sprint", false))}
		main.send(main.walk_controls(controls, main.look_yaw) if walk.get("top_down", false) else controls)  # top_down: the figure seen from above
		if _walk_phase == 6:
			pass
		elif keep and _walk_left <= 0.0:
			_walk_phase = 6
		elif _walk_left <= -1.0:  # a second to stop
			_walk_phase = 4 if walk.has("back") else 6
			driving = _walk_phase == 4
	elif _walk_phase == 4:
		var c := cos(float(player["heading"]))
		var sn := sin(float(player["heading"]))
		var door := Vector2(float(player["x"]) + c * float(player.get("length_m", 4.0)) * 0.2 - sn * float(player.get("width_m", 1.8)) * 0.85,
			float(player["y"]) + sn * float(player.get("length_m", 4.0)) * 0.2 + c * float(player.get("width_m", 1.8)) * 0.85)
		var walker: Dictionary = state["player_pedestrian"]
		if walk["back"] in ["vehicle", "point"]:  # to the parked car (or the map point) at walk.target instead
			door = Vector2(walk["target"][0], walk["target"][1])
		var to_door := door - Vector2(float(walker["x"]), float(walker["y"]))
		main.look_yaw = to_door.angle()  # server axes: the angle is the heading
		var arrived: bool = to_door.length() < APPROACH_M if walk["back"] in ["vehicle", "point"] \
			else state.get("taxi_door", false) and to_door.length() < 1.2  # a step back: the taxi in view
		if arrived:
			main.look_pitch = 0.0 if walk["back"] == "vehicle" else float(walk.get("pitch", -0.35))  # looking down at the door (or the point); level at a car
			main.map_layer.buildings_3d.eye_pitch = main.look_pitch
		main.send({"throttle": 0.0, "brake": 0.0, "steer_left": 0.0, "steer_right": 0.0, "forward": 0.0 if arrived else 1.0, "turn": 0.0, "sprint": false})
		if arrived:
			driving = false
			if walk["back"] == "in":
				var key := InputEventKey.new()  # E at the door, as the player
				key.keycode = KEY_E
				key.physical_keycode = KEY_E
				key.pressed = true
				Input.parse_input_event(key)
				_walk_phase = 5
			else:
				_walk_phase = 6
	elif _walk_phase == 5 and not state.get("on_foot", true):
		_walk_phase = 6


## "binoculars" scenarios (docs/specs/binoculars-fps-moon.md): the player's own controls, pressed
## as events once the walker stands and looks at the fixed aim: O raises (2x), `steps` wheel notches
## up (to 8x at 3), `lower` O again. The FOV is never set here; the 2x view is kept to predict the later one.
func _press(code: Key) -> void:
	var press := InputEventKey.new()
	press.keycode = code
	press.physical_keycode = code
	press.pressed = true
	Input.parse_input_event(press)
	var release := press.duplicate()
	release.pressed = false
	Input.parse_input_event(release)


func _binoculars(delta: float) -> void:
	var spec: Dictionary = scenario["binoculars"]
	var bino = main.binoculars
	if _binoc_phase == 9 and bino.active == bool(spec.get("lower", false)):  # a ride offer opened the phone: the binoculars went down; start over
		_binoc_phase = 0
		_binoc_2x = {}
	if _walk_phase < 6 or not main.walk_eye or Buildings3D.current == null:
		return
	# The manual aim is the scenario's, as _walk set it. If anything (the first-person switch after a late
	# state) reset it, put it back and start over: no reference may be taken from another view.
	var walk: Dictionary = scenario["walk"]
	var want_yaw := wrapf(float(scenario["pose"][2]) + float(walk.get("yaw", 0.0)), -PI, PI)
	var want_pitch := float(walk.get("pitch", 0.0))
	if absf(angle_difference(main.look_yaw, want_yaw)) > 1e-4 or absf(main.look_pitch - want_pitch) > 1e-4:
		main.look_yaw = want_yaw
		main.look_pitch = want_pitch
		Buildings3D.current.eye_pitch = want_pitch
		main._lower_binoculars()
		_binoc_phase = 0
		_binoc_2x = {}
		_binoc_wait = 0.0
		return
	if _binoc_phase in [1, 2, 3] and not bino.active:  # lowered by something else (the phone, a view change)
		_binoc_phase = 0
		_binoc_2x = {}
		_binoc_wait = 0.0
		return
	if _binoc_phase == 9:
		return
	var wanted := 2.0 if _binoc_phase < 3 else float(bino.STEPS[clampi(int(spec.get("steps", 0)), 0, 3)])
	var settled: bool = bino.active and absf(bino.shown_magnification() - wanted) < 1e-4
	if _binoc_phase in [1, 3]:
		_binoc_wait = _binoc_wait + delta if settled else 0.0
	_binoc_gap -= delta
	match _binoc_phase:
		0:
			if _binoc_map_ready() and not _binoc_view_blocked():  # the 2x view is the reference for the later one: raise only on the finished scene
				_press(KEY_O)
				_binoc_phase = 1
		1:
			if _binoc_wait > 0.5 and _binoc_map_ready() and not _binoc_view_blocked():
				_binoc_2x = _binoc_view()
				_binoc_2x["chunks"] = _binoc_chunks_in_view().keys()
				_binoc_pending = int(spec.get("steps", 0))
				_binoc_phase = 2 if _binoc_pending > 0 else 3
				_binoc_wait = 0.0
		2:
			if _binoc_gap <= 0.0:
				var wheel := InputEventMouseButton.new()  # the real wheel: up
				wheel.button_index = MOUSE_BUTTON_WHEEL_UP
				wheel.pressed = true
				Input.parse_input_event(wheel)
				_binoc_pending -= 1
				_binoc_gap = 0.2
				_binoc_phase = 2 if _binoc_pending > 0 else 3
		3:
			if _binoc_wait > 0.5:
				if spec.get("lower", false):
					_press(KEY_O)
					_binoc_phase = 4
					_binoc_wait = 0.0
				else:
					_binoc_phase = 9
		4:
			_binoc_wait += delta
			if _binoc_wait > 0.8:
				_binoc_phase = 9


## The chunks the 3D camera can see: those meeting a triangle from the eye along the aim, as wide as the
## unmagnified view (so it holds the 2x and the 8x picture) and 600 m deep. The 2D canvas rect is no guide.
func _binoc_chunks_in_view() -> Dictionary:
	var found := {}
	var camera: Camera3D = Buildings3D.current._camera
	var eye := Vector2(camera.global_position.x, camera.global_position.z)
	var aim := Vector2(-camera.global_basis.z.x, -camera.global_basis.z.z).normalized()
	var size: Vector2 = main.get_viewport().get_visible_rect().size
	var half := atan(tan(deg_to_rad(Buildings3D.FOV) / 2.0) * size.x / size.y) + deg_to_rad(3.0)
	var cone := PackedVector2Array([eye, eye + aim.rotated(-half) * 600.0, eye + aim.rotated(half) * 600.0])
	for key in main.map_layer._chunks:
		var rect: Rect2 = main.map_layer._chunks[key]._bounds_rect
		var box := PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)])
		if rect.has_point(eye) or not Geometry2D.intersect_polygons(cone, box).is_empty():
			found[key] = main.map_layer._chunks[key]
	return found


## Every chunk in the camera's view has its meshes, lamps and forest built, and no chunk arrived for a while.
func _binoc_map_ready() -> bool:
	if not main._chunk_queue.is_empty() or main.map_layer.chunk_count() == 0:
		return false
	if Time.get_ticks_msec() - _chunks_changed_msec < 3000 or _elapsed < 20.0:
		return false
	var visible := _binoc_chunks_in_view()
	for chunk in visible.values():
		if chunk._building_task >= 0 or chunk._forest_task >= 0 or chunk._lamp_task >= 0 or not chunk._initial_dynamic_updates.is_empty():
			return false
	return not visible.is_empty()


## A walker or a moving car on the line of sight to the middle of the target hides the aimed street target: it
## stands within the target's width of the ray, which passes less than 1.5 m above the ground there.
func _binoc_view_blocked() -> bool:
	return _binoc_blocker() != ""


## What blocks the sight line: "" or a description. A walker is 1.9 m tall, a car 2 m, a bus or truck 4.2 m.
func _binoc_blocker() -> String:
	var target: Dictionary = scenario["binoculars"].get("target", {})
	if target.get("kind", "") != "points" or Buildings3D.current == null:
		return ""
	var camera: Camera3D = Buildings3D.current._camera
	var eye := Vector2(camera.global_position.x, camera.global_position.z)
	var middle := 0.0
	var aim := Vector2.ZERO
	for row: Array in target["points"]:
		var local := MapMath.point(main.entities.origin, row[0], row[1])
		middle += (main.map_layer.deck_height(local, 0) + float(row[2])) / target["points"].size()
		aim += local / target["points"].size()
	var distance := eye.distance_to(aim)
	var along := (aim - eye) / distance
	var slope := (middle - camera.global_position.y) / distance
	var rows: Array = []
	for at: Vector2 in main.entities.pedestrian_positions(256):
		rows.append([at, 1.9, "walker"])
	for car in main.entities.npc_cars():
		rows.append([car[1], 4.2 if str(car[2].get("vehicle_type", "car")) in ["bus", "truck", "tram", "tractor"] else 2.0, "car"])
	for row: Array in rows:
		var at: Vector2 = row[0]
		var t := (at - eye).dot(along)
		var lateral := absf((at - eye).cross(along))
		if t > 1.5 and t < distance and lateral < 0.6 + 0.04 * t \
				and camera.global_position.y + slope * t - main.map_layer.deck_height(at, 0) < float(row[1]):
			return "a %s %.1f m ahead" % [row[2], t]
	return ""


## The camera, the aim and the image now, and the target's projected bounds.
func _binoc_view() -> Dictionary:
	var camera: Camera3D = Buildings3D.current._camera
	var image: Image = Buildings3D.current._view.get_texture().get_image()
	var forward := -camera.global_basis.z
	var view := {"base_fov": Buildings3D.FOV, "fov": camera.fov, "magnification": main.binoculars.shown_magnification(), "active": main.binoculars.active,
		"eye": [camera.global_position.x, camera.global_position.y, camera.global_position.z], "aim": [forward.x, forward.y, forward.z], "image": image}
	var target: Dictionary = scenario["binoculars"].get("target", {})
	if target.get("kind", "") == "points":
		var box := Rect2()
		var behind := false
		for i in target["points"].size():
			var row: Array = target["points"][i]
			var local := MapMath.point(main.entities.origin, row[0], row[1])
			var at := Buildings3D.to_3d(local, main.map_layer.deck_height(local, 0) + float(row[2]))
			behind = behind or camera.is_position_behind(at)
			var px := camera.unproject_position(at)
			box = Rect2(px, Vector2.ZERO) if i == 0 else box.expand(px)
		view["target_bounds_px"] = [box.position.x, box.position.y, box.end.x, box.end.y]
		view["target_behind"] = behind
		var first: Array = target["points"][0]
		var first_local := MapMath.point(main.entities.origin, first[0], first[1])
		view["target_distance_m"] = Vector2(camera.global_position.x, camera.global_position.z).distance_to(first_local)
	elif target.get("kind", "") == "moon":
		var moon: Dictionary = preload("res://visual_test_moon_roofs.gd").moon(main, scenario["binoculars"].get("moon", {"illumination": [0, 1]}))
		view["moon"] = moon
	return view


## Pearson correlation of the luminance of two same-size images (both shrunk to a 160x90 grid).
static func _correlation(a: Image, b: Image) -> float:
	var small := [a.duplicate(), b.duplicate()]
	for image: Image in small:
		image.resize(160, 90, Image.INTERPOLATE_BILINEAR)
	var xs := PackedFloat32Array()
	var ys := PackedFloat32Array()
	for y in 90:
		for x in 160:
			xs.append(small[0].get_pixel(x, y).get_luminance())
			ys.append(small[1].get_pixel(x, y).get_luminance())
	var mx := 0.0
	var my := 0.0
	for i in xs.size():
		mx += xs[i]
		my += ys[i]
	mx /= xs.size()
	my /= xs.size()
	var sxy := 0.0
	var sxx := 0.0
	var syy := 0.0
	for i in xs.size():
		sxy += (xs[i] - mx) * (ys[i] - my)
		sxx += (xs[i] - mx) * (xs[i] - mx)
		syy += (ys[i] - my) * (ys[i] - my)
	return sxy / maxf(sqrt(sxx * syy), 1e-9)


func _binoculars_readiness() -> Array:
	var spec: Dictionary = scenario["binoculars"]
	var bino = main.binoculars
	var missing := []
	_binoc_evidence = {"phase": _binoc_phase}
	if _binoc_phase != 9:
		var blocker := _binoc_blocker()
		return ["binoculars sequence waiting (phase %d, map ready %s, sight line %s, shown %.2fx)" % [_binoc_phase, _binoc_map_ready(), "blocked by " + blocker if blocker != "" else "clear", bino.shown_magnification()]]
	var view := _binoc_view()
	var blocker := _binoc_blocker()
	if blocker != "": missing.append("the sight line to the aimed target is blocked by " + blocker)
	if not _binoc_map_ready(): missing.append("the chunks in the camera's view are not all built")
	if not _binoc_2x.is_empty():  # the reference and this picture come from the same geometry
		var now := _binoc_chunks_in_view().keys()
		var then: Array = _binoc_2x["chunks"]
		now.sort()
		then.sort()
		if now != then: missing.append("the chunks in the view changed since the 2x capture (%d then, %d now)" % [then.size(), now.size()])
	var steps := clampi(int(spec.get("steps", 0)), 0, 3)
	var lowered: bool = spec.get("lower", false)
	var want_mag: float = 1.0 if lowered else float(bino.STEPS[steps])
	var want_fov: float = Buildings3D.FOV if lowered else bino.fov_for(Buildings3D.FOV, want_mag)
	if not main.walk_eye: missing.append("not in on-foot first person")
	if bino.active == lowered: missing.append("binoculars %s, the scenario needs them %s" % ["raised" if bino.active else "lowered", "lowered" if lowered else "raised"])
	if absf(float(view["fov"]) - want_fov) > 1e-4 or (lowered and float(view["fov"]) != Buildings3D.FOV):
		missing.append("camera FOV %.4f, the %sx view needs %.4f" % [view["fov"], want_mag, want_fov])
	var origin: Vector2 = main.entities.origin
	var record := {"base_fov": view["base_fov"], "fov": view["fov"], "magnification": want_mag, "eye": view["eye"], "aim": view["aim"], "lowered": lowered,
		"eye_map_xy": [view["eye"][0] + origin.x, origin.y - view["eye"][2]]}
	if not _binoc_2x.is_empty():
		var same_aim: float = Vector3(_binoc_2x["aim"][0], _binoc_2x["aim"][1], _binoc_2x["aim"][2]).dot(Vector3(view["aim"][0], view["aim"][1], view["aim"][2]))
		var eye_move: float = Vector3(_binoc_2x["eye"][0], _binoc_2x["eye"][1], _binoc_2x["eye"][2]).distance_to(Vector3(view["eye"][0], view["eye"][1], view["eye"][2]))
		record["aim_dot_2x"] = same_aim
		record["eye_move_m"] = eye_move
		if same_aim < 1.0 - 1e-6 or eye_move > 0.02: missing.append("the aim or the eye moved between 2x and %sx (dot %.8f, %.3f m)" % [want_mag, same_aim, eye_move])
		var ratio: float = tan(deg_to_rad(float(_binoc_2x["fov"])) / 2.0) / tan(deg_to_rad(float(view["fov"])) / 2.0)
		record["projection_ratio"] = ratio
		if want_mag > 2.0 and not lowered and not spec.get("target", {}).get("hidden", false):  # (a flat overcast image has nothing to correlate: checked directly below)
			var matched := _correlation(_crop_scaled(_binoc_2x["image"], ratio), view["image"])
			var unmatched := _correlation(_binoc_2x["image"], view["image"])
			if not FileAccess.file_exists(out_dir.path_join("binoculars_2x.png")):  # kept for the inspection of a failed correlation
				_binoc_2x["image"].save_png(out_dir.path_join("binoculars_2x.png"))
				view["image"].save_png(out_dir.path_join("binoculars_now.png"))
				_crop_scaled(_binoc_2x["image"], ratio).save_png(out_dir.path_join("binoculars_2x_enlarged.png"))
			record["whole_view_correlation"] = matched
			record["unmagnified_correlation"] = unmatched
			if matched < float(spec.get("min_correlation", 0.8)) or matched < unmatched + float(spec.get("min_margin", 0.02)):
				missing.append("the %sx image is not the 2x image magnified %.1fx (correlation %.3f vs %.3f unmagnified)" % [want_mag, ratio, matched, unmatched])
	var size := Vector2(main.get_viewport().get_visible_rect().size)
	var target: Dictionary = spec.get("target", {})
	if view.has("target_bounds_px"):
		var b: Array = view["target_bounds_px"]
		record["target_bounds_px"] = b
		record["target_distance_m"] = view["target_distance_m"]
		if view["target_behind"] or b[0] < 0.0 or b[1] < 0.0 or b[2] > size.x or b[3] > size.y:
			missing.append("the aimed target %s is not fully inside the %s view" % [b, size])
		if not _binoc_2x.is_empty() and want_mag > 2.0 and not lowered:
			var b2: Array = _binoc_2x["target_bounds_px"]
			var expected := float(b2[2] - b2[0]) * float(record["projection_ratio"])
			record["target_width_px"] = float(b[2] - b[0])
			record["target_width_predicted_px"] = expected
			if absf(float(b[2] - b[0]) - expected) > 0.02 * expected + 3.0:
				missing.append("target width %.1f px, the 2x capture predicts %.1f px" % [float(b[2] - b[0]), expected])
		missing.append_array(_target_building_missing(target))
	if view.has("moon"):
		var moon: Dictionary = view["moon"]
		record["moon"] = moon
		if not target.get("hidden", false):
			if not moon.get("inside_view", false): missing.append("the Moon disc is not fully inside the view")
			missing.append_array(moon.get("missing", []))
			var extent := float(moon.get("lit_extent_px", 0))
			record["moon_lit_extent_px"] = extent
			if not _binoc_2x.is_empty() and want_mag > 2.0 and not lowered:
				var extent2 := float(_binoc_2x["moon"].get("lit_extent_px", 0))
				var predicted := extent2 * float(record["projection_ratio"])
				record["moon_lit_extent_predicted_px"] = predicted
				if absf(extent - predicted) > 0.03 * predicted + 3.0:
					missing.append("Moon lit extent %.0f px, the 2x capture predicts %.0f px" % [extent, predicted])
			if lowered:
				var predicted := 2.0 * float(moon.get("radius_px", 0.0))
				record["moon_lit_extent_predicted_px"] = predicted
				if absf(extent - predicted) > 0.1 * predicted + 3.0:
					missing.append("lowered: Moon lit extent %.0f px, the ordinary FOV predicts about %.0f px" % [extent, predicted])
		else:  # full overcast: the clouds occlude the Moon however it is magnified
			if not moon.get("inside_view", false): missing.append("the occluded Moon is not inside the view")
			if float(moon.get("surface_contrast", 1.0)) > float(target.get("max_surface_contrast", 0.02)) or float(moon.get("lit_fraction", 1.0)) > float(target.get("max_lit_fraction", 0.0)):
				missing.append("Moon surface contrast %.3f, lit fraction %.3f: not occluded by the overcast" % [moon.get("surface_contrast", 0.0), moon.get("lit_fraction", 0.0)])
	_binoc_evidence = record
	return missing


## The middle 1/ratio of an image, enlarged ratio times: where that part of the view lands at ratio times the magnification.
static func _crop_scaled(image: Image, ratio: float) -> Image:
	var w := int(round(image.get_width() / ratio))
	var h := int(round(image.get_height() / ratio))
	var crop := image.get_region(Rect2i((image.get_width() - w) / 2, (image.get_height() - h) / 2, w, h))
	crop.resize(image.get_width(), image.get_height(), Image.INTERPOLATE_BILINEAR)
	return crop


## A "points" target with `building_at` needs a loaded building footprint holding that point (the mapped building, not an empty gap).
func _target_building_missing(target: Dictionary) -> Array:
	if not target.has("building_at"):
		return []
	var row: Array = target["building_at"]  # a point inside the mapped footprint, beside the target corner
	var local := MapMath.point(main.entities.origin, row[0], row[1])
	for chunk in main.map_layer._chunks.values():
		for footprint in chunk._data.get("buildings", []):
			if Geometry2D.is_point_in_polygon(local, chunk._points(footprint)):
				return []
	var nearest := INF
	var count := 0
	for chunk in main.map_layer._chunks.values():
		for footprint in chunk._data.get("buildings", []):
			count += 1
			for q in chunk._points(footprint):
				nearest = minf(nearest, q.distance_to(local))
	return ["no loaded building footprint holds the target point %s (local %s; %d footprints, nearest vertex %.1f m)" % [row, local, count, nearest]]


## "lineup": every kind the 2D view draws, in rows east of the pose, heading east, at the sizes
## tools/visual_test.py takes from the simulation (lineup_rows, lineup_trailer, lineup_tram); the tram west of the taxi.
func _lineup() -> Array:
	var pose: Array = scenario["pose"]
	var out := []
	var rows: Array = scenario["lineup_rows"]
	var along: bool = scenario.get("lineup_along_road", false)  # 3D: end to end in a lane left of the taxi, clear of buildings
	var heading: float = (pose[2] if along else 0.0) + deg_to_rad(float(scenario.get("lineup_turn_deg", 0.0)))  # turned: a side view of the bodies
	var trailer: Array = scenario["lineup_trailer"]
	var total := 0.0
	for row: Array in rows:
		total += float(row[1]) + LINEUP_GAP_M + (float(trailer[0]) + float(trailer[2]) if row[0] == "car_caravan" else 0.0)
	var s := -total * 0.5 + float(scenario.get("lineup_shift", LINEUP_SHIFT_M))  # forward a little: the back end clear of the dashboard
	var lane := float(scenario.get("lineup_lane", LINEUP_LANE_M))  # metres left of the taxi's line
	for i in rows.size():
		var row: Array = rows[i]
		var x: float = pose[0] + 6.0 + row[1] * 0.5
		var y: float = pose[1] + 13.5 - i * 3.0
		if along:
			if row[0] == "car_caravan":
				s += float(trailer[0]) + float(trailer[2])
			var at := _on_road(s + row[1] * 0.5, lane)
			x = at.x
			y = at.y
			s += float(row[1]) + LINEUP_GAP_M
		var npc := {"id": "lineup_%d" % i, "x": x, "y": y, "heading": heading, "length_m": row[1], "width_m": row[2],
			"color": [60 + i * 18, 110, 200 - i * 12], "vehicle_type": row[0], "state": "DRIVING", "speed": 0.0,
			"is_taxi": i == 0}
		if row[0] == "car_caravan":
			npc["vehicle_type"] = "car"
			var back: Vector2 = Vector2(cos(heading), sin(heading)) * -(float(row[1]) * 0.5 + float(trailer[2]) + float(trailer[0]) * 0.5)
			npc["trailer"] = [x + back.x, y + back.y, heading, trailer[0], trailer[1], "caravan"]
		out.append(npc)
		if along and Buildings3D.MODEL_VARIANTS.has(row[0]):  # 3D: more ids beside it until each model shows
			var shown := {Buildings3D.model_variant(row[0], npc["id"]): true}
			var k := 0
			while shown.size() < Buildings3D.MODEL_VARIANTS[row[0]].size() and k < 32:
				k += 1
				var id := "lineup_%d_%d" % [i, k]
				if not shown.has(Buildings3D.model_variant(row[0], id)):
					shown[Buildings3D.model_variant(row[0], id)] = true
					var side := _on_road(s - row[1] * 0.5 - LINEUP_GAP_M, lane + 1.2 * shown.size() - 1.2)
					var more := npc.duplicate()
					more.merge({"id": id, "x": side.x, "y": side.y}, true)
					out.append(more)
	return out


const LINEUP_GAP_M := 1.5
const LINEUP_LANE_M := 3.5
const LINEUP_SHIFT_M := 6.0
const Buildings3D := preload("res://buildings_3d.gd")


## A point `s` metres along the pose's heading, `lane` metres to its left, in the server's metres.
func _on_road(s: float, lane: float) -> Vector2:
	var pose: Array = scenario["pose"]
	var d := Vector2(cos(pose[2]), sin(pose[2]))
	return Vector2(pose[0], pose[1]) + d * s + Vector2(-d.y, d.x) * lane


func _lineup_train(name: String, look: String, lengths: Array, width: float, y: float, lane := -LINEUP_LANE_M - 0.5) -> Dictionary:
	var pose: Array = scenario["pose"]
	var cars := []
	var front: float = pose[0] - 2.5  # west of the taxi: clear of the HUD
	for length: float in lengths:  # front first, heading east
		cars.append([front - length * 0.5, pose[1] + y, 0.0, length, look])
		front -= length
	if scenario.get("lineup_along_road", false):  # 3D: end to end in the lane right of the taxi (y: the start along it)
		cars = []
		front = y
		for length: float in lengths:
			var at := _on_road(front - length * 0.5, lane)
			cars.append([at.x, at.y, float(pose[2]), length, look])
			front -= length
	return {"id": "lineup_" + name, "name": name, "width_m": width, "state": "STOPPED", "speed": 0.0, "line": "", "cars": cars}


func _street_broken_state(message:Dictionary)->void:
	if not message.has("state"):return
	var point:Array=scenario.street_broken
	message.state["knocked_posts"]=[[point[0],point[1],0.0,"street_lamp"]]


func _nature_profile_state(message: Dictionary) -> void:
	# A render-only benchmark: variable traffic must not change the compared actor population.
	var state: Dictionary = message.get("state", {})
	if scenario.get("id","")=="cozy_vehicles_profile" or scenario.get("street_profile",false):state.get("weather",{})["wind_vector_mps"]=[0.0,0.0]
	for collection: String in ["npcs", "pedestrians", "trains", "protests", "brawls"]:
		state[collection] = []


func _ready() -> void:
	if scenario.has("rail_bridge_train"):
		main.entities.extra_trains = [{"id": "bridge_regression", "name": "bridge coach", "width_m": 2.89, "state": "STOPPED", "speed": 0.0, "line": "", "cars": [scenario.rail_bridge_train.positions[0]]}]
	if scenario.has("test_speed_camera"):  # cameras only spawn at runtime; this adds one row client-side, no game rule changes
		main.map_layer.get_script().test_speed_cameras = [[9999] + scenario["test_speed_camera"]]
	if scenario.get("nature_profile",false): main.sim.state_received.connect(_nature_profile_state)
	if scenario.has("street_broken"):main.sim.state_received.connect(_street_broken_state)
	if scenario.has("indoor_hint") or scenario.get("snow_visibility", false) or scenario.get("nature_profile",false) or (scenario.has("binoculars") and scenario.has("resolution")):
		main.get_window().mode = Window.MODE_WINDOWED
		main.get_window().size = Vector2i(scenario["resolution"][0], scenario["resolution"][1])
	# The driving camera: "camera" (or the last of "switch"); without either the map view as before (3 for "windshield").
	var walk_in: bool = scenario.get("walk", {}).get("back", "") == "in"
	main.camera_modes.select(main.camera_modes.KEYS[CAMERA[scenario.get("camera", "eye" if walk_in else "top")]])
	if scenario.has("orbit_deg"):  # docs/specs/3rd-person-mouse.md: the chase orbit as if the mouse had turned it
		main.camera_modes.look(Vector2(-deg_to_rad(float(scenario["orbit_deg"])), 0.0), 1.0)
	if scenario.has("chase_zoom"):  # "min" / "max": the taxi chase distance limit
		main.camera_modes.zoom_step(100.0 if scenario["chase_zoom"] == "min" else -100.0, 1.0)
	if scenario.get("lineup", "") is String and scenario.get("lineup", "") == "coach":  # one coach left of the taxi: its right side faces the camera
		var coach: Array = scenario["lineup_coach"]
		main.entities.extra_trains = [_lineup_train("train coach", coach[0], [coach[1]], coach[2], coach[1] * 0.5, LINEUP_LANE_M + 0.5)]
	elif scenario.get("lineup", false):
		main.entities.extra_npcs = _lineup()
	if scenario.has("cozy_tractor"):
		main.entities.extra_npcs=[]
		for i in 2:
			var at:=_on_road(-3.0+i*7.0,3.5)
			main.entities.extra_npcs.append({"id":"cozy_tractor_"+str(i),"x":at.x,"y":at.y,"heading":scenario.pose[2],"length_m":4.0,"width_m":2.2,"color":[180,130+i*40,65],"vehicle_type":"tractor","state":"DRIVING" if scenario.get("tractor_lamps",false) else "PARKED","speed":0.0,"is_taxi":false,"braking":scenario.get("tractor_lamps",false),"turn_signal":"hazard" if scenario.get("tractor_lamps",false) else "","turn_signal_elapsed":0.0})
	if scenario.get("cozy_fleet",false) or scenario.get("retro_profile",false):
		main.entities.extra_npcs=[]
		var kinds:Array=scenario.get("retro_families",["saloon","city_car","hatchback","estate","suv","pickup","sports"])
		var lengths:=[]
		for family:String in kinds:lengths.append({"saloon":4.6,"city_car":3.8,"hatchback":4.5,"estate":4.8,"suv":4.8,"pickup":5.0,"sports":4.7,"panel_van":5.2}[family])
		for i in kinds.size():
			var id:=0
			for candidate in 2000:
				if scenario.has("retro_ids"):id=int(scenario.retro_ids[i]);break
				id=1000000+i*1000+candidate
				var family:String=Buildings3D.car_model_kind(main.entities.VAN_SHAPE if kinds[i]=="panel_van" else main.entities.CAR_SHAPES[absi(hash(id))%main.entities.CAR_SHAPES.size()],lengths[i])
				if family!=kinds[i]:continue
				var selected:String=Buildings3D.model_variant(family,"retro|"+str(id))
				if selected.begins_with("retro_")==scenario.has("retro_families"):break
			var at:=_on_road(-(kinds.size()-1)*2.75+i*5.5,3.5)
			main.entities.extra_npcs.append({"id":id,"x":at.x,"y":at.y,"heading":scenario.pose[2],"length_m":lengths[i],"width_m":2.0 if kinds[i]=="panel_van" else 1.7 if kinds[i]=="city_car" else 1.9 if kinds[i] in ["suv","pickup"] else 1.8,"color":[75+i*20,125,185-i*13],"vehicle_type":"van" if kinds[i]=="panel_van" else "car","state":"DRIVING" if scenario.get("cozy_lamps",false) else "PARKED","speed":0.0,"is_taxi":false,"braking":scenario.get("cozy_lamps",false),"turn_signal":"hazard" if scenario.get("cozy_lamps",false) else "","turn_signal_elapsed":0.0})
	if scenario.has("windscreen_model"):
		var kind: String = scenario["windscreen_model"]
		var id := ""
		for i in 100:
			id = "windscreen_%d" % i
			var shape: Array = main.entities.VAN_SHAPE if kind == "panel_van" else main.entities.CAR_SHAPES[absi(hash(id)) % main.entities.CAR_SHAPES.size()]
			if Buildings3D.car_model_kind(shape, 4.6) == kind: break
		var at := _on_road(6.0, 3.5)
		main.entities.extra_npcs = [{"id":id,"x":at.x,"y":at.y,"heading":float(scenario["pose"][2])+PI,"length_m":4.6,"width_m":1.8,
			"color":[175,85,48],"vehicle_type":"van" if kind == "panel_van" else "car","state":"PARKED","speed":0.0,"is_taxi":false}]
	if scenario.get("fox_orientation", false):
		var at := _on_road(9.0, 0.9)
		scenario["animals"] = [["fox", at.x, at.y, float(scenario["pose"][2]) + PI - 0.3]]
	if scenario.get("reflective_strips", false):
		var at := _on_road(9.0, 0.9)
		var id := ""
		for i in 100:
			id = "vqa_reflective_%d" % i
			if absi(hash(id)) % 8 == 4: break
		main.entities.extra_pedestrians = [{"id":id,"x":at.x,"y":at.y,"heading":float(scenario["pose"][2])+PI-0.25,
			"color":[65,125,190],"radius_m":0.45,"gender":"female","animation_state":"standing","pose":"standing_1"}]
	if scenario.get("held_props", false):  # phase 4: a row of figures across the street ahead, each with a held prop or rage
		var kinds := [{"bottle": true, "drinking": true}, {"activity": "ice_hockey", "stick_swing": 0.5}, {"activity": "tennis", "stick_swing": 0.5},
			{"golf": {"club": "driver", "phase": "swing", "swing": 0.4, "holed": false, "ball": [0.0, 0.0, 0.0], "pin": [0.0, 0.0]}}, {"activity": "brawl", "stick_swing": 1.0, "rage": 0.9}, {"activity": "brawl", "rage": 0.45}]
		var props: Array = []
		for i in kinds.size():
			var spot := _on_road(7.0 + (i % 2) * 2.0, -4.0 + i * 1.6)
			var ped := {"id": "held_%d" % i, "x": spot.x, "y": spot.y, "heading": float(scenario["pose"][2]) + PI - 0.25, "color": [65 + i * 25, 125, 190 - i * 20],
				"radius_m": 0.45, "animation_state": "standing", "pose": "standing_1"}
			ped.merge(kinds[i].duplicate(true))
			if ped.has("golf"):  # ball at the figure's feet, the pin 12 m on
				var pin := _on_road(19.0, -4.0 + i * 1.6)
				ped["golf"]["ball"] = [spot.x + 0.6, spot.y, 0.0]
				ped["golf"]["pin"] = [pin.x, pin.y]
			props.append(ped)
		main.entities.extra_pedestrians = props
	if scenario.get("coach_roof_vent", false):
		var at := _on_road(18.0, 0.9)
		main.entities.extra_trains = [{"id":"vqa_coach_vent","name":"train coach","width_m":2.89,"state":"STOPPED","speed":0.0,"line":"",
			"cars":[[at.x,at.y,float(scenario["pose"][2]),26.4,"standard"]]}]
	if scenario.get("city_bus_orientation", false):
		var at := _on_road(28.0, 0.9)
		main.entities.extra_npcs = [{"id":"vqa_city_bus","x":at.x,"y":at.y,"heading":float(scenario["pose"][2])+PI*0.95,
			"length_m":12.0,"width_m":2.55,"color":[175,85,48],"vehicle_type":"bus","state":"DRIVING","speed":0.0,"is_taxi":false}]
	if scenario.has("two_wheeler_model"):
		var model: String = scenario["two_wheeler_model"]
		var kind := "bicycle" if model == "mountain_bike" else "e_scooter" if model == "e_scooter_grab3d" else model
		var id := ""
		for i in 100:
			id = "lamp_attachment_%d" % i
			if Buildings3D.model_variant(kind, id) == model: break
		var at := _on_road(9.0, 0.9)
		main.entities.extra_npcs = [{"id":id,"x":at.x,"y":at.y,"heading":float(scenario["pose"][2])+PI*0.75,
			"length_m":2.2 if kind == "motorcycle" else 1.8 if kind == "bicycle" else 1.2,
			"width_m":0.8 if kind == "motorcycle" else 0.6 if kind == "bicycle" else 0.5,
			"color":[175,85,48],"vehicle_type":kind,"state":"DRIVING" if scenario.get("riding",true) else "PARKED","speed":0.0,"is_taxi":false}]
	if scenario.get("lineup", false) is bool and scenario.get("lineup", false) and (not scenario.has("lineup_kinds") or scenario.get("with_tram", false)):  # a close lineup: its rows only (and the tram with "with_tram")
		var tram: Array = scenario["lineup_tram"]  # [look, section lengths, width]
		main.entities.extra_trains = [_lineup_train("tram section", tram[0], tram[1], tram[2], float(scenario.get("lineup_tram_s", 27.0)) if scenario.get("lineup_along_road", false) else 13.5)]
		if scenario.has("lineup_coach"):  # [look, length, width]: a train coach under the tram
			var coach: Array = scenario["lineup_coach"]
			main.entities.extra_trains.append(_lineup_train("train coach", coach[0], [coach[1]], coach[2], -2.0 if scenario.get("lineup_along_road", false) else 8.5))
	if scenario.has("graphics"):  # graphics settings under test (brightness, contrast...), over the player's saved ones
		var options: Dictionary = main.graphics.duplicate()
		options.merge(scenario["graphics"], true)
		main.set_graphics.call_deferred(options)


func _process(delta: float) -> void:
	if scenario.get("nature_profile",false): main.wildlife.animals.clear()
	_elapsed += delta
	if scenario.get("async_people", false):
		for ped in main.entities.extra_pedestrians:
			if str(ped["id"]).begins_with("walker_"):
				ped["animation_time"] = _elapsed
	if scenario.has("bench_sitter") and not main.entities.extra_pedestrians.any(func(p): return p["id"] == "bench_sitter"):
		_seat_bench_sitter()
	if scenario.has("animals") and not _animals_placed:
		_place_animals()
	if scenario.has("walk"):
		_walk(delta)
	if scenario.get("binoculars", {}).get("clear_street", false):
		main.entities.drop_traffic = true  # no random walker or car can stand in the sight line
	if scenario.has("binoculars"):
		_binoculars(delta)
	if scenario.get("windshield", false) and not _windshield_pressed and not main.entities.player_body().is_empty():
		var key := InputEventKey.new()
		key.keycode = KEY_3  # the driver's eyes
		key.physical_keycode = KEY_3
		key.pressed = true
		Input.parse_input_event(key)
		_windshield_pressed = true
	if _switch_i < scenario.get("switch", []).size() and _elapsed >= _switch_at and not main.entities.player_body().is_empty():
		var press := InputEventKey.new()  # 1/2/3 as the player, one a second
		press.keycode = CAMERA[scenario["switch"][_switch_i]]
		press.physical_keycode = press.keycode
		press.pressed = true
		Input.parse_input_event(press)
		print("visual-test: camera key %s" % scenario["switch"][_switch_i])
		_switch_i += 1
		_switch_at = _elapsed + 1.0
	_track_chase()
	if scenario.has("felled_tree"):
		main.map_layer.set_knocked_trees([scenario["felled_tree"]])  # fixed server-state fixture at the sourced mapped tree
	if scenario.has("eye") and Buildings3D.current != null:  # a camera on foot or turned to a side window
		var eye: Dictionary = scenario["eye"]
		var test_eye := {"height": float(eye.get("height", 1.35)), "yaw": float(eye.get("yaw", 0.0))}
		if eye.has("at"):
			test_eye["at"] = MapMath.point(main.entities.origin, eye["at"][0], eye["at"][1])
			test_eye["ground"] = main.map_layer.deck_height(test_eye["at"], 0)
		Buildings3D.current.test_eye = test_eye
		if eye.has("pitch"):
			Buildings3D.current.eye_pitch = float(eye["pitch"])
		RenderingServer.viewport_set_measure_render_time(Buildings3D.current._view.get_viewport_rid(), true)
	if scenario.get("hide_notice", false):  # a start/refuel hint would cover the world object under test
		main.hud._notice.visible = false
	main.speed_limiter = scenario.get("speed_limiter", true)  # false: the drive may exceed the street's limit
	if scenario.get("lane_assist", false) and not _lane_assist_pressed and not main.entities.player_body().is_empty():
		var lane_key := InputEventKey.new()  # K: "keep car on lane"
		lane_key.keycode = KEY_K
		lane_key.physical_keycode = KEY_K
		lane_key.pressed = true
		Input.parse_input_event(lane_key)
		_lane_assist_pressed = true
	if scenario.get("accept_offer", false) and not main.phone.busy and not main.phone.items.is_empty() and main.phone.pending.is_empty():
		main.phone.select(0)  # the first ride offer, as key 1 on the phone: a real fare and its route
		main.phone.accept_selected()
	if main.phone.is_open and not scenario.get("phone", false) and not scenario.get("accept_offer", false):  # ride offers open it: it would cover the scene
		main.phone.close()
	if scenario.has("hud_fixture"):
		_show_hud_fixture()
	if scenario.has("home_entry") and _walk_phase == 6:
		_home_entry(delta)
	if scenario.has("indoor_hint"):
		preload("res://home_furniture_3d.gd").request_sources()
		var furniture_ready := preload("res://home_furniture_3d.gd").sources_ready()
		if not is_instance_valid(_indoor_hint) and furniture_ready and check().is_empty():
			_show_indoor_hint()
		_indoor_draws += 1
		if scenario["indoor_hint"].get("resize_cycle", false) and is_instance_valid(_indoor_hint):
			if _indoor_draws == 1:
				main.get_window().size = Vector2i(1280, 720)
			elif _indoor_draws == 10:
				main.get_window().size = Vector2i(640, 480)
			elif _indoor_draws == 20:
				_indoor_hint.set_paused(true)
			elif _indoor_draws == 30:
				_indoor_hint.set_paused(false)
				_indoor_hint.release_mouse()
			elif _indoor_draws == 40:
				main.get_window().size = Vector2i(scenario["resolution"][0], scenario["resolution"][1])
	var missing := check()
	if scenario.has("home_entry") and _home_entry_phase != 4:
		missing.append("authoritative house entry/exit not completed (phase %d)" % _home_entry_phase)
	elif scenario.get("home_entry", {}).get("reject", false):
		var notice: Label = main._home_entry_notice
		if not notice.is_visible_in_tree() or notice.text != main.T.text("home_entry_failed", main.language) or not main.get_viewport().get_visible_rect().encloses(notice.get_global_rect()):
			missing.append("localized rejection notice not wholly visible outside")
	if scenario.has("indoor_hint"):
		missing.append_array(_indoor_hint_readiness())
	if _measuring:
		if driving and not scenario.has("walk"):  # full throttle down the street, straight on (as --screenshot-drive); a walk sends its own
			main.send({"throttle": 1.0, "brake": 0.0, "steer_left": 0.0, "steer_right": 0.0, "forward": 0.0, "turn": 0.0, "sprint": false})
		_frames.append(delta * 1000.0)
		var work := _work_totals()
		if delta * 1000.0 > 33.3 and _long_frames.size() < 40:
			_long_frames.append({"frame": _frames.size(), "ms": delta * 1000.0, "main_ms": (work[0] - _frame_work[0]) / 1000.0,
				"chunk_ms": (work[1] - _frame_work[1]) / 1000.0, "pipelines_compiled": work[2] - _frame_work[2]})
		_frame_work = work
		var shown: Dictionary = main.entities.shown_state()
		_npc_max = maxi(_npc_max, shown.get("npcs", []).size())
		_npc_min_moving = mini(_npc_min_moving, _moving(shown))
		_speed_max = maxf(_speed_max, absf(float(shown.get("player", {}).get("speed", 0.0))))
		for reason in missing:
			if not reason in _measure_failures:
				_measure_failures.append(reason)
		_measure_left -= delta
		var wanted_air: float = float(scenario.get("capture_airborne_m", 0.0))
		var air: float = main.entities.air_height
		_air_peak = maxf(_air_peak, air)
		var at_apex: bool = _air_peak >= wanted_air and air < _air_peak - 0.0005  # the first frame past the top of the arc
		if _measure_left <= 0.0 or (wanted_air > 0.0 and (at_apex if scenario.get("capture_apex", false) else air >= wanted_air)):  # airborne: shot while in the arc
			_finish()
		return
	if str(missing) != str(_missing):
		_progress_at = _elapsed  # something changed: still getting ready
	_missing = missing
	_stable = _stable + 1 if missing.is_empty() else 0
	if int(_elapsed / PROGRESS_S) != int((_elapsed - delta) / PROGRESS_S):
		print("visual_test: %.0f s, waiting for %s" % [_elapsed, missing])
	if _elapsed - _progress_at > STALL_S:
		_write({"status": "failed", "errors": ["stalled: no readiness change for %d s" % STALL_S] + _missing})
		main.request_quit(1)
		return
	if _stable >= STABLE_FRAMES:
		_measuring = true
		_measure_left = float(scenario.get("measure_s", 5.0))
		driving = float(scenario.get("drive_s", 0.0)) > 0.0
		if driving:
			_measure_left = float(scenario["drive_s"])
		var perf := preload("res://perf.gd")
		if scenario.get("street_profile",false):
			for name:String in ["chunk_lamps_3d","chunk_lamps_main"]:
				if perf.sections.has(name):
					var section:Array=perf.sections[name]
					_street_build_sections[name]={"count":section[0],"avg_ms":section[1]/1000.0/maxi(1,section[0]),"max_ms":section[2]/1000.0}
		perf.reset()
		main.entities.buffer.reset_diagnostics()
		main.entities.buffer.timeline.clear()
		main.entities.buffer.record_timeline = true  # M7: every state's arrival, server time and tile status
		for key in ["lamp_reassigned", "lamp_moved_lit", "lamp_lights_max", "lamps_offered_max", "airborne_frames"]:
			perf.counters.erase(key)
	elif _elapsed > TIMEOUT_S:
		_write({"status": "failed", "errors": ["not ready after %d s" % TIMEOUT_S] + _missing})
		main.request_quit(1)


## Walk to an authoritative mapped door, enter via E, then exit via E (or reject a bad response).
func _home_entry(_delta: float) -> void:
	var state: Dictionary = main.entities.shown_state()
	var indoors: bool = state.get("home_door", {}).get("indoors", false)
	var reject: bool = scenario["home_entry"].get("reject", false)
	if reject and _home_entry_phase >= 3:
		main._home_notice_until = Time.get_ticks_msec() + 1000  # keep the localized failure visible through readiness
		main._home_entry_notice.visible = true
	if _home_entry_phase == 0:
		_home_entry_camera = main.camera_modes.mode
		var doors: Array = state.get("home_door", {}).get("doors", [])
		if doors.is_empty():
			var walker: Dictionary = state.get("player_pedestrian", {})
			var approach: Array = scenario["home_entry"].get("approach", [427394.17, 7210750.54])
			var direction := Vector2(approach[0] - float(walker.get("x", 0.0)), approach[1] - float(walker.get("y", 0.0)))
			main.look_yaw = direction.angle()
			main.send({"forward": 1.0, "turn": 0.0, "look_heading": direction.angle(), "strafe": 0.0})
			return
		var walker: Dictionary = state.get("player_pedestrian", {})
		var at := Vector2(walker.get("x", 0.0), walker.get("y", 0.0))
		var door: Array = doors[0]
		var outward := Vector2.from_angle(door[2])
		var taxi: Dictionary = state["player"]
		var taxi_at := Vector2(taxi["x"], taxi["y"])
		var target := Vector2(door[0], door[1]) + outward * 0.8
		var left := target + outward.orthogonal() * 1.8
		var right := target - outward.orthogonal() * 1.8
		target = left if left.distance_squared_to(taxi_at) > right.distance_squared_to(taxi_at) else right
		var direction := target - at
		main.look_yaw = direction.angle()
		if state.get("interaction", {}).get("kind", "") == "house_door":
			main.send({})
			_home_entry_frames += 1
			if _home_entry_frames >= 20:
				main._home_door_pending = true
				main.send({})
				_home_entry_phase = 1
				_home_entry_frames = 0
		else:
			_home_entry_frames = 0
			main.send({"forward": 1.0, "turn": 0.0, "look_heading": direction.angle(), "strafe": 0.0})
	elif _home_entry_phase == 1:
		if reject and indoors and main._home_plan_asked and not main.home_first_person.visible:
			main.sim.home_plan = {"error": "home_unavailable"}  # malformed response fixture, server entry/exit remains real
		if reject and main._home_entry_rejected:
			_home_entry_evidence = {"authoritative_indoors": indoors, "rejected": true, "notice": main._home_entry_notice.text}
			_home_entry_phase = 3
		elif not reject and indoors and main.home_first_person.visible:
			RenderingServer.viewport_set_measure_render_time(main.home_first_person._viewport.get_viewport_rid(), true)
			_home_entry_phase = 2
	elif _home_entry_phase == 2:
		var view = main.home_first_person
		view.release_mouse()
		_home_entry_frames += 1
		if view.player.is_on_floor() and view.at_exit() and _home_entry_frames >= 60 and check().is_empty():
			var modes: Array = scenario["home_entry"].get("cameras", [])
			var name := "interior.png" if modes.is_empty() else "interior_%s.png" % modes[_home_entry_cycles.size()]
			main.get_viewport().get_texture().get_image().save_png(out_dir.path_join(name))
			_home_entry_evidence = {"authoritative_indoors": true, "on_floor": true, "at_exit": true,
				"ordinary_readiness": check(), "build_ms": view.build_ms,
				"interior_gpu_ms": RenderingServer.viewport_get_measured_render_time_gpu(view._viewport.get_viewport_rid()),
				"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
				"video_memory_mb": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
				"furniture": view._viewport.find_children("Furniture", "Node3D", true, false)[0].get_child_count()}
			main._home_door_pending = true
			main.send({})
			_home_entry_phase = 3
	elif _home_entry_phase == 3 and not indoors and not main.home_first_person.visible and not main._home_plan_asked:
		_home_entry_evidence["authoritative_outdoors"] = true
		_home_entry_evidence["camera_restored"] = int(main.camera_modes.mode) == _home_entry_camera
		_home_entry_evidence["world_freed"] = main.home_first_person.get_child_count() == 0
		if _home_entry_evidence.camera_restored and _home_entry_evidence.world_freed and check().is_empty():
			_home_entry_phase = 5
			await RenderingServer.frame_post_draw
			if not check().is_empty():
				_home_entry_phase = 3
				return
			_home_entry_evidence["exterior_readiness"] = []
			var modes: Array = scenario["home_entry"].get("cameras", [])
			if not modes.is_empty():
				main.get_viewport().get_texture().get_image().save_png(out_dir.path_join("exterior_%s.png" % modes[_home_entry_cycles.size()]))
				_home_entry_cycles.append(_home_entry_evidence.duplicate(true))
			if _home_entry_cycles.size() < modes.size():
				var mode: String = modes[_home_entry_cycles.size()]
				scenario["camera"] = mode
				scenario["walk"]["top_down"] = mode == "top"
				_press(CAMERA[mode])
				_home_entry_frames = 0
				_home_entry_phase = 0
			else:
				_home_entry_phase = 4


## A recorded plan displayed by the existing indoor controller; server entry stays untouched.
func _show_indoor_hint() -> void:
	var fixture: Dictionary = scenario["indoor_hint"]
	var plans: Array = JSON.parse_string(FileAccess.get_file_as_string("res://tests/data/home_plans.json"))
	_indoor_hint = preload("res://home_first_person.gd").new()
	_indoor_hint.language = fixture["language"]
	_indoor_hint._recenter_mouse = false
	main.add_child(_indoor_hint)
	if not _indoor_hint.enter(plans[int(fixture["plan_index"])]):
		return
	_indoor_hint.release_mouse()
	RenderingServer.viewport_set_measure_render_time(_indoor_hint._viewport.get_viewport_rid(), true)
	main.map_layer.buildings_3d._world.visible = false  # the fixture covers the exterior, like normal entry
	_indoor_hint.is_home = false
	if fixture.has("furniture_kind"):
		_aim_indoor_furniture(str(fixture["furniture_kind"]))
	_indoor_draws = 0


func _aim_indoor_furniture(kind: String) -> void:
	_indoor_target = null
	var plans: Array = JSON.parse_string(FileAccess.get_file_as_string("res://tests/data/home_plans.json"))
	var fixture: Dictionary = scenario["indoor_hint"]
	fixture["furniture_kind"] = kind
	var furnishings: Array = _indoor_hint._viewport.find_children("*", "StaticBody3D", true, false).filter(func(node): return node.get_meta("kind", "") == kind)
	if furnishings.is_empty():
		return
	_indoor_target = furnishings[0]
	var row: Dictionary = plans[int(fixture["plan_index"])]["furniture"].filter(func(item): return item["kind"] == kind)[0]
	var room: Dictionary = plans[int(fixture["plan_index"])]["rooms"][int(row["room"])]
	_indoor_hint.player.position = Vector3(room["label_at"][0], 0.01, -room["label_at"][1])
	_indoor_hint.player.velocity = Vector3.ZERO
	var collision: BoxShape3D = _indoor_target.get_child(_indoor_target.get_child_count() - 1).shape
	_indoor_hint.player.camera.look_at(_indoor_target.global_position + Vector3.UP * collision.size.y * 0.5)
	# Compact bathrooms need a useful eye position farther from a full-height shower.
	var camera: Camera3D = _indoor_hint.player.camera
	var polygon := preload("res://home_interior_3d.gd")._points(room["points"])
	var area := Rect2(polygon[0], Vector2.ZERO)
	for point in polygon:
		area = area.expand(point)
	var positions := [Vector2(room["label_at"][0], room["label_at"][1])]
	for x in [0.2, 0.5, 0.8]:
		for y in [0.2, 0.5, 0.8]:
			positions.append(area.position + area.size * Vector2(x, y))
	for candidate: Vector2 in positions:
		if not Geometry2D.is_point_in_polygon(candidate, polygon):
			continue
		var query := PhysicsShapeQueryParameters3D.new()
		query.shape = _indoor_hint.player.get_child(0).shape
		query.transform = Transform3D(Basis.IDENTITY, Vector3(candidate.x, _indoor_hint.player.player_height / 2.0 + 0.04, -candidate.y))
		query.exclude = [_indoor_hint.player.get_rid()]
		if not _indoor_hint.player.get_world_3d().direct_space_state.intersect_shape(query).is_empty():
			continue
		_indoor_hint.player.position = Vector3(candidate.x, 0.01, -candidate.y)
		camera.look_at(_indoor_target.global_position + Vector3.UP * collision.size.y * 0.5)
		var fits := true
		var screen := Rect2(Vector2(8, 8), main.get_viewport().get_visible_rect().size - Vector2(16, 16))
		for x in [-0.5, 0.5]:
			for y in [0.0, 1.0]:
				for z in [-0.5, 0.5]:
					var point: Vector3 = _indoor_target.global_transform * Vector3(x * collision.size.x, y * collision.size.y, z * collision.size.z)
					if camera.is_position_behind(point) or not screen.has_point(camera.unproject_position(point)):
						fits = false
		if fits:
			break


func _capture_furniture_views() -> void:
	for kind in scenario["indoor_hint"].get("furniture_kinds", []):
		_aim_indoor_furniture(str(kind))
		for frame in 20:
			await get_tree().physics_frame
			await RenderingServer.frame_post_draw
		var missing := _indoor_hint_readiness()
		missing.append_array(check())
		_measure_failures.append_array(missing)
		var record := _indoor_hint_result()
		if missing.is_empty():
			var shot := out_dir.path_join("furniture_%s.png" % kind)
			main.get_viewport().get_texture().get_image().save_png(shot)
			record["screenshot"] = shot
		_indoor_furniture_views.append(record)


func _indoor_hint_readiness() -> Array:
	var missing := []
	var requested := Vector2(scenario["resolution"][0], scenario["resolution"][1])
	if OS.get_user_data_dir().get_file() != str(scenario.get("verification_user_dir", "")):
		missing.append("indoor verification is not using isolated player settings")
	if main.get_viewport().get_visible_rect().size != requested:
		missing.append("indoor viewport size does not match scenario")
	if not is_instance_valid(_indoor_hint) or not _indoor_hint.visible or not is_instance_valid(_indoor_hint.player):
		return missing + ["indoor fixture not entered"]
	var view = _indoor_hint
	if not view.player.camera.current or view._viewport.get_camera_3d() != view.player.camera:
		missing.append("existing indoor camera not current")
	var surfaces: Array = view._viewport.find_children("Surfaces", "MeshInstance3D", true, false)
	if surfaces.is_empty() or surfaces[0].mesh == null or surfaces[0].mesh.get_surface_count() == 0 or surfaces[0].mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX].is_empty():
		missing.append("no loaded nonempty interior geometry")
	if not view.player.is_on_floor() or absf(view.player.position.y) > 0.03:
		missing.append("indoor player not settled on its floor")
	if not scenario["indoor_hint"].has("furniture_kind") and (not view.at_exit() or view.is_home or view.player.controls_enabled):
		missing.append("indoor longest hint state not active")
	var expected: String = view.T.text("home_first_person_hint", view.language)
	if view.at_exit():
		expected += " · " + view.T.text("house_leave_prompt", view.language)
	for key in ["home_choose_hint", "home_mouse_resume"]:
		expected += " · " + view.T.text(key, view.language)
	var hint: Label = view._hint
	if hint.text != expected or not hint.is_visible_in_tree():
		missing.append("complete localized indoor hint not shown")
	var rect := hint.get_global_rect()
	if rect.position.x < 12.0 or rect.end.x > requested.x - 12.0 + 0.1 or rect.position.y < 0.0 or rect.end.y > requested.y - 12.0 + 0.1:
		missing.append("indoor hint exceeds viewport margins")
	if hint.get_visible_line_count() != hint.get_line_count() or hint.size.y + 0.1 < hint.get_minimum_size().y:
		missing.append("indoor hint lines clipped")
	if scenario["indoor_hint"].has("furniture_kind"):
		if not is_instance_valid(_indoor_target):
			missing.append("requested furniture kind absent")
		else:
			var box: BoxShape3D = _indoor_target.get_child(_indoor_target.get_child_count() - 1).shape
			var camera: Camera3D = view.player.camera
			var screen := Rect2(Vector2(8, 8), requested - Vector2(16, 16))
			var pixels := Rect2()
			for x in [-0.5, 0.5]:
				for y in [0.0, 1.0]:
					for z in [-0.5, 0.5]:
						var point: Vector3 = _indoor_target.global_transform * Vector3(x * box.size.x, y * box.size.y, z * box.size.z)
						if camera.is_position_behind(point) or not screen.has_point(camera.unproject_position(point)):
							missing.append("furniture outside useful eye view")
						var pixel: Vector2 = camera.unproject_position(point)
						pixels = pixels.expand(pixel) if pixels.size != Vector2.ZERO else Rect2(pixel, Vector2(0.001, 0.001))
			if pixels.size.x < 30 or pixels.size.y < 30:
				missing.append("furniture projects below useful size")
	if _indoor_draws < (50 if scenario["indoor_hint"].get("resize_cycle", false) else 3):
		missing.append("indoor draws/resize/pause cycle not completed")
	return missing


func _indoor_hint_result() -> Dictionary:
	var view = _indoor_hint
	var rect: Rect2 = view._hint.get_global_rect()
	return {"fixture": scenario["indoor_hint"], "language": view.language,
		"text": view._hint.text, "line_count": view._hint.get_line_count(),
		"visible_lines": view._hint.get_visible_line_count(),
		"hint_rect": [rect.position.x, rect.position.y, rect.size.x, rect.size.y],
		"on_floor": view.player.is_on_floor(), "camera": "HomeFirstPerson/HomePlayer3D",
		"build_ms": view.build_ms,
		"render_gpu_ms": RenderingServer.viewport_get_measured_render_time_gpu(view._viewport.get_viewport_rid()),
		"render_cpu_ms": RenderingServer.viewport_get_measured_render_time_cpu(view._viewport.get_viewport_rid()),
		"camera_position": [view.player.camera.global_position.x, view.player.camera.global_position.y, view.player.camera.global_position.z],
		"furniture_kind": scenario["indoor_hint"].get("furniture_kind", ""), "source": _indoor_target.get_meta("source", "procedural") if is_instance_valid(_indoor_target) else "",
		"completed_draw_frames": _indoor_draws, "verification_user_data_dir": OS.get_user_data_dir(), "readiness": _indoor_hint_readiness()}


## Display-only HUD fixtures leave the authoritative simulation state and commands untouched.
func _show_hud_fixture() -> void:
	if not _hud_configured:
		main.get_window().mode = Window.MODE_WINDOWED
		main.get_window().size = Vector2i(scenario["resolution"][0], scenario["resolution"][1])
		main.hud.layout = preload("res://hud_layout.gd").new(false)
		_hud_configured = true
	var state: Dictionary = main.entities.shown_state().duplicate(true)
	if state.is_empty():
		return
	var taxi: Dictionary = state.get("taxi", {})
	taxi.erase("live_fare_cents")
	taxi.erase("fuel_station_price_cents")
	taxi.erase("refueling")
	taxi["notification_timer"] = 0.0
	state["taxi"] = taxi
	state["on_foot"] = false
	state["home_door"] = {}
	state["interaction"] = {}
	state["data_source_notice"] = ""
	state["player"]["engine_on"] = true
	match scenario["hud_fixture"]:
		"fare":
			taxi.merge({"live_fare_cents":12345,"fare_distance_m":8200}, true)
		"fuel_stop":
			taxi["fuel_station_price_cents"] = 189
			state["player"]["speed"] = 2.0
		"house_hint":
			state["on_foot"] = true
			state["home_door"] = {"available":true,"is_home":false}
	main.hud.show_state(state)
	var text: Dictionary = main.hud.values(state, {}, main.hud.language)
	_hud_expected = text["start_hint"] if scenario["hud_fixture"] == "fuel_stop" else text["hint"]


func _hud_readiness() -> Array:
	var missing := []
	var screen := main.get_viewport().get_visible_rect()
	if screen.size != Vector2(scenario["resolution"][0], scenario["resolution"][1]):
		missing.append("HUD viewport does not match requested resolution")
	if not _hud_configured:
		missing.append("HUD fixture not configured")
		return missing
	var hud: Control = main.hud
	if scenario["hud_fixture"] == "fare":
		var meter: Rect2 = hud._meter.get_global_rect()
		if not hud._meter.visible or hud._meter.cents != 12345 or hud._meter.info != hud.meter_info({"fare_distance_m":8200}):
			missing.append("live fare meter fixture not visible")
		if not screen.encloses(meter):
			missing.append("fare meter clipped")
		for label: Label in [hud._money, hud._clock, hud._weather]:
			if meter.intersects(label.get_global_rect()):
				missing.append("fare meter intersects " + label.name)
	else:
		var label: Label = hud._notice if scenario["hud_fixture"] == "fuel_stop" else hud._hint
		if _hud_expected == "" or label.text != _hud_expected or not label.visible:
			missing.append("exact HUD fixture text not visible")
		if not Rect2(Vector2(20,0),screen.size-Vector2(40,0)).encloses(label.get_global_rect()):
			missing.append("HUD fixture text clipped")
		if scenario["hud_fixture"] == "house_hint" and label.get_global_rect().end.y + 4 > hud.osm_credit.get_global_rect().position.y:
			missing.append("HUD hint overlaps attribution")
	if not hud.osm_credit.visible or not screen.encloses(hud.osm_credit.get_global_rect()):
		missing.append("OSM attribution clipped or hidden")
	return missing


func _hud_result() -> Dictionary:
	var rectangles := {}
	for name in ["_meter", "_money", "_clock", "_weather", "_notice", "_hint", "osm_credit"]:
		var node: Control = main.hud.get(name)
		var rect := node.get_global_rect()
		rectangles[name] = [rect.position.x, rect.position.y, rect.size.x, rect.size.y]
	return {"fixture":scenario["hud_fixture"], "expected_text":_hud_expected, "rectangles":rectangles, "readiness":_hud_readiness()}


var _animals_placed := false


## "animals": [[species, x, y, heading], ...] (server axes; "rider" a person on a horse, "walker" one walking in place):
## held still in view as wildlife records (no vehicle reactions), once the server state is in.
func _place_animals() -> void:
	if main.entities.shown_state().is_empty():
		return
	main.wildlife.vehicle_reactions = false
	var riders := []
	for row: Array in scenario["animals"]:
		var at := MapMath.point(main.entities.origin, row[1], row[2])
		if row[0] in ["rider", "walker"]:
			riders.append({"id": "%s_%d" % [row[0], riders.size()], "x": float(row[1]), "y": float(row[2]), "heading": float(row[3]),
				"animation_state": "riding" if row[0] == "rider" else "walking", "color": [40, 70, 140], "radius_m": 0.45})
			if row[0] == "walker" and not scenario.get("async_people", false):
				riders[-1]["pose"] = "walk_2"  # held mid-stride (a high-swing phase)
			if row.size() > 4:
				riders[-1]["costume"] = row[4]  # optional 5th field: "santa" / "elf"
		else:
			main.wildlife.animals.append({"id": -1 - main.wildlife.animals.size(), "species": row[0], "position": at,
				"bounds": Rect2(at - Vector2(5, 5), Vector2(10, 10)), "heading": -float(row[3]), "state": "IDLE", "timer": 1e9, "cycle": 0})
	main.entities.extra_pedestrians.append_array(riders)
	_animals_placed = true


## "bench_sitter": [x, y] of a mapped bench (server axes): once its chunk is
## loaded, a figure sits on it as bench_sitting.py seats one (facing across it).
func _seat_bench_sitter() -> void:
	var at := Vector2(scenario["bench_sitter"][0], scenario["bench_sitter"][1])
	var best: Array = []
	for chunk in main.map_layer._chunks.values():
		for o in chunk._data.get("scenery_objects", []):
			var d := Vector2(float(o[0]), float(o[1])).distance_to(at)
			if str(o[2]) == "bench" and d < 3.0 and (best.is_empty() or d < best[0]):  # the build aligns benches to their path
				best = [d, o]
	if not best.is_empty():
		var o: Array = best[1]
		print("visual_test: bench_sitter on the bench at %s, %.1f m from the given point" % [o, best[0]])
		main.entities.extra_pedestrians.append({"id": "bench_sitter", "x": float(o[0]), "y": float(o[1]), "heading": float(o[3]) - PI / 2.0,
			"animation_state": "sitting", "color": [200, 110, 20], "radius_m": 0.45})


var _nature_counts := {}
var _nature_seen := {}


var _urban_seen:={}
var _street_build_sections:={}
func _urban_readiness(camera:Camera3D,hud:Array)->Array:
	_urban_seen={}
	if _elapsed<20.0:return ["street source outer streaming settling"]
	if camera==null:return ["street source needs 3D camera"]
	var target:Array=scenario.get("street_target",scenario.get("bollard_target",[]))
	var bollard:=scenario.has("bollard_target")
	for chunk in main.map_layer._chunks.values():
		var rows:Array=chunk._data.get("bollards",[]) if bollard else chunk._data.get("street_lights",[])
		for i in rows.size():
			var row:Array=rows[i]
			if Vector2(row[0],row[1]).distance_to(Vector2(target[0],target[1]))>.15:continue
			var local:=MapMath.point(chunk._origin,row[0],row[1])
			if not bollard and chunk._broken.has(i):continue
			var group:Node3D=chunk._dynamic_3d.get("trees" if bollard else "lamps")
			if group==null:continue
			var expected:Transform3D=Buildings3D.bollard_transform(local,chunk.ground_heights) if bollard else Buildings3D.street_light_transform(local,Vector2(cos(float(row[2])),-sin(float(row[2]))),chunk.ground_heights)
			var source:Mesh=Buildings3D.merged_model("bollard",Buildings3D.BOLLARD_SCENE) if bollard else Buildings3D.street_light_mesh()
			for batch in group.get_children():
				if not batch is MultiMeshInstance3D or not batch.is_visible_in_tree() or batch.multimesh.mesh!=source:continue
				for n in batch.multimesh.instance_count:
					var transform:Transform3D=batch.global_transform*batch.multimesh.get_instance_transform(n)
					if not transform.is_equal_approx(expected):continue
					var rect:=Rect2();var visible:=true
					for corner in 8:
						var point:=transform*source.get_aabb().get_endpoint(corner)
						visible=visible and camera.is_position_in_frustum(point)
						var pixel:=camera.unproject_position(point);rect=Rect2(pixel,Vector2.ZERO) if corner==0 else rect.expand(pixel)
					if not visible or rect.size.y<(35.0 if bollard else 100.0) or rect.size.x<8:continue
					if not Rect2(Vector2.ZERO,main.get_viewport_rect().size).encloses(rect):continue
					var blocked:=false
					for panel:Rect2 in hud:
						if panel.intersects(rect):blocked=true
					var centre:=transform*source.get_aabb().get_center()
					for other in main.map_layer._chunks.values():
						for solid:MeshInstance3D in other.meshes_3d:
							if not solid.is_visible_in_tree() or solid.material_override!=Buildings3D._shared["material"]:continue
							if not _felled_occluders.has(solid.mesh):_felled_occluders[solid.mesh]=solid.mesh.generate_triangle_mesh()
							var inverse:=solid.global_transform.affine_inverse()
							if not _felled_occluders[solid.mesh].intersect_segment(inverse*camera.global_position,inverse*centre).is_empty():blocked=true
					if blocked:continue
					var errors:=[]
					var triangles:=0
					for surface in source.get_surface_count():triangles+=source.surface_get_array_index_len(surface)/3
					if triangles!=(1180 if bollard else 5280):errors.append("street source triangles lost")
					var base:Vector3=transform*(Vector3.ZERO if bollard else Buildings3D.STREET_LIGHT_BASE)
					var ground_error:=absf(base.y-Buildings3D.ground_height(chunk.ground_heights,Vector2(base.x,base.z)))
					if ground_error>.01:errors.append("street source base floats")
					_urban_seen={"triangles":triangles,"surfaces":source.get_surface_count(),"ground_error_m":ground_error,"rect":[rect.position.x,rect.position.y,rect.size.x,rect.size.y],"row":row,"kind":"bollard" if bollard else "street_light"}
					if not bollard:
						var panel:Vector3=transform*Buildings3D.STREET_LIGHT_PANEL
						var light_error:=INF
						var layer=layer_3d_view()
						for k in layer._lamp_keys.size():
							if layer._lamp_keys[k].distance_to(local)<.1:light_error=panel.distance_to(layer._street_lights[k].position)
						var material:StandardMaterial3D=source.surface_get_material(1)
						if material.emission_enabled!=(layer._lamp_level>.01):errors.append("street LED schedule differs")
						if layer._lamp_level>.01 and light_error>.01:errors.append("street light detached from LED")
						_urban_seen["light_error_m"]=light_error if is_finite(light_error) else -1.0
						_urban_seen["artificial_level"]=layer._lamp_level
						_urban_seen["panel_emission"]=material.emission_enabled
					if scenario.has("street_broken"):
						var broken_found:=false
						for broken_chunk in main.map_layer._chunks.values():
							for k in broken_chunk._data.get("street_lights",[]).size():
								var broken_row:Array=broken_chunk._data.street_lights[k]
								if Vector2(broken_row[0],broken_row[1]).distance_to(Vector2(scenario.street_broken[0],scenario.street_broken[1]))>.15:continue
								broken_found=broken_chunk._broken.has(k)
								var broken_local:=MapMath.point(broken_chunk._origin,broken_row[0],broken_row[1])
								var lamp_group:Node3D=broken_chunk._dynamic_3d.get("lamps")
								if lamp_group!=null:
									var broken_transform:=Buildings3D.street_light_transform(broken_local,Vector2(cos(broken_row[2]),-sin(broken_row[2])),broken_chunk.ground_heights)
									for child in lamp_group.get_children():
										for instance in child.multimesh.instance_count:
											if child.multimesh.get_instance_transform(instance).is_equal_approx(broken_transform):errors.append("broken lamp model remains")
								var layer=layer_3d_view()
								for k2 in layer._lamp_keys.size():
									if layer._lamp_keys[k2].distance_to(broken_local)<.1 and layer._lamp_weights[k2]>.01:errors.append("broken lamp light remains")
						if not broken_found:errors.append("broken lamp state missing")
						_urban_seen["broken_removed"]=broken_found
					return errors
	return ["mapped street source not fully visible/ready"]


func _nature_readiness(camera_3d: Camera3D, hud: Array) -> Array:
	_nature_seen = {}
	var errors := []
	if camera_3d == null: return ["nature needs active 3D camera"]
	if _elapsed<20.0: return ["nature source and outer map streaming settling"]
	var target: Array = scenario.get("nature_target", [])
	for chunk in main.map_layer._chunks.values():
		if not chunk._dynamic_3d.has("trees"): continue
		var rows := []
		for tree: Array in chunk._data.get("trees", []):
			if not target.is_empty() and Vector2(tree[0],tree[1]).distance_to(Vector2(target[0],target[1]))>0.15: continue
			var row: Array = chunk._tree_row(str(tree[2]),float(tree[3]))
			row[0] = MapMath.point(chunk._origin,tree[0],tree[1])
			row[5] = chunk._fallen.get(MapChunkScript.obstacle_key(tree[0],tree[1]),NAN)
			rows.append(row)
		for shrub: Array in chunk._data.get("scenery_objects", []):
			if shrub[2]!="shrub": continue
			if not target.is_empty() and Vector2(shrub[0],shrub[1]).distance_to(Vector2(target[0],target[1]))>0.15: continue
			rows.append([MapMath.point(chunk._origin,shrub[0],shrub[1]),"shrub",0.6,MapChunkScript.seasonal_color(Color8(52,96,44),chunk._season),Color.BLACK,NAN])
		for row: Array in rows:
			if scenario.has("nature_kind") and row[1]!=scenario["nature_kind"]: continue
			if scenario.get("nature_winter",false) and (not chunk._trees_leafless or chunk._season[0]<0.8): continue
			if not is_nan(row[5]) or (row.size()>6 and row[6]): continue
			var point := Buildings3D.to_3d(row[0],Buildings3D.ground_height(chunk.ground_heights,row[0]))
			if camera_3d.global_position.distance_to(point)>100: continue
			var expected := Buildings3D.nature_transform(row,chunk.ground_heights)
			for batch: MultiMeshInstance3D in chunk._dynamic_3d.trees.get_children():
				if batch.get_meta("nature_kind","")!=row[1] or not batch.is_visible_in_tree() or batch.layers & camera_3d.cull_mask==0: continue
				var mesh := Buildings3D.nature_mesh(row[1])
				if batch.multimesh.mesh!=mesh: continue
				for i in batch.multimesh.instance_count:
					var xf := batch.global_transform*batch.multimesh.get_instance_transform(i)
					if not xf.is_equal_approx(expected): continue
					var rect := Rect2()
					var visible := true
					for corner in 8:
						var vertex := xf*mesh.get_aabb().get_endpoint(corner)
						visible = visible and camera_3d.is_position_in_frustum(vertex)
						var pixel := camera_3d.unproject_position(vertex)
						rect = Rect2(pixel,Vector2.ZERO) if corner==0 else rect.expand(pixel)
					if not visible or rect.size.x<25 or rect.size.y<45: continue
					if not Rect2(Vector2.ZERO,main.get_viewport_rect().size).encloses(rect): continue
					var blocked := false
					for panel: Rect2 in hud:
						if panel.intersects(rect): blocked=true
					if blocked: continue
					var centre := xf*mesh.get_aabb().get_center()
					for other in main.map_layer._chunks.values():
						for solid: MeshInstance3D in other.meshes_3d:
							if not solid.is_visible_in_tree() or solid.material_override!=Buildings3D._shared["material"]: continue
							if not _felled_occluders.has(solid.mesh): _felled_occluders[solid.mesh]=solid.mesh.generate_triangle_mesh()
							var inverse := solid.global_transform.affine_inverse()
							if not _felled_occluders[solid.mesh].intersect_segment(inverse*camera_3d.global_position,inverse*centre).is_empty():blocked=true
					if blocked: continue
					if not _nature_counts.has(mesh): _nature_counts[mesh]=mesh.get_faces().size()/3
					_nature_seen={"kind":row[1],"source_triangles":_nature_counts[mesh],"surfaces":mesh.get_surface_count(),"rect":[rect.position.x,rect.position.y,rect.size.x,rect.size.y],"position":[chunk._origin.x+row[0].x,chunk._origin.y-row[0].y],"ground_m":point.y,"instance_color":str(batch.multimesh.get_instance_color(i)),"leafless":chunk._trees_leafless}
					return errors
	return ["no complete unobscured mapped Cozy Nature model at useful screen size"]


## Inspect only the requested normally streamed forest, including full source GLB instances.
func _forest_target_readiness() -> Array:
	var requested: Dictionary = scenario.get("requires", {}).get("forest_target", {})
	if requested.is_empty(): return []
	var bounds: Array = requested["bounds"]
	var origin: Vector2 = main.map_layer.origin
	var first := MapMath.point(origin, bounds[0], bounds[3])
	var target := Rect2(first, Vector2(bounds[2] - bounds[0], bounds[3] - bounds[1]))
	var stats := {"expected_rows": 0, "near_crowns": 0, "far_crowns": 0, "glb_instances": 0, "bad_glb_transforms": 0, "active_crowns": 0, "useful_crowns": 0, "pending_chunks": 0, "forest_nodes": 0, "source_triangles": {}}
	var layer = main.map_layer.buildings_3d
	if not is_instance_valid(layer): return ["forest target has no 3D layer"]
	var camera: Camera3D = layer._camera
	var screen := main.get_viewport().get_visible_rect()
	for chunk in main.map_layer._chunks.values():
		if not chunk._bounds_rect.intersects(target): continue
		var expected := {}
		for tree: Array in chunk._forest_rows:
			if not target.has_point(tree[0]): continue
			stats.expected_rows += 1
			var row: Array = chunk._tree_row(tree[1],tree[2])
			row[0] = tree[0]; row[2] *= 1.15 + .35 * tree[2]
			expected[Vector2i(roundi(tree[0].x*10),roundi(tree[0].y*10))] = row
		if chunk._forest_task >= 0: stats.pending_chunks += 1
		var forest = chunk._dynamic_3d.get("forest")
		if not is_instance_valid(forest): continue
		stats.forest_nodes += 1
		for batch: MultiMeshInstance3D in forest.get_children():
			if batch.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY: continue
			var mesh := batch.multimesh.mesh
			if mesh == Buildings3D._tree_mesh("trunk"): continue
			var kind: String = batch.get_meta("nature_kind", "")
			var glb := not kind.is_empty() and mesh == Buildings3D.nature_mesh(kind)
			var far: bool = batch.visibility_range_begin > 0.0
			var range_bounds: AABB = batch.custom_aabb if batch.custom_aabb.size != Vector3.ZERO else batch.get_aabb()
			var distance := camera.global_position.distance_to(batch.global_transform * range_bounds.get_center())
			var active := batch.is_visible_in_tree() and batch.layers & camera.cull_mask != 0 and distance >= batch.visibility_range_begin and (batch.visibility_range_end <= 0.0 or distance < batch.visibility_range_end)
			var aabb: AABB = mesh.get_aabb()
			var source_base := Vector3(aabb.get_center().x,aabb.position.y,aabb.get_center().z)
			for i in batch.multimesh.instance_count:
				var transform := batch.global_transform * batch.multimesh.get_instance_transform(i)
				var anchor: Vector3 = transform * source_base if glb else transform.origin
				if not target.has_point(Vector2(anchor.x,anchor.z)): continue
				stats["far_crowns" if far else "near_crowns"] += 1
				if glb and not far:
					stats.glb_instances += 1
					var key := Vector2i(roundi(anchor.x*10),roundi(anchor.z*10))
					if not expected.has(key) or expected[key][1]!=kind or not transform.is_equal_approx(batch.global_transform * Buildings3D.nature_transform(expected[key],chunk.ground_heights)):
						stats.bad_glb_transforms += 1
					if not stats.source_triangles.has(kind):
						stats.source_triangles[kind] = 0
						for surface in mesh.get_surface_count(): stats.source_triangles[kind] += mesh.surface_get_array_index_len(surface)/3
				if not active or (requested.get("require_glb",false) and not glb): continue
				stats.active_crowns += 1
				var centre: Vector3 = transform * aabb.get_center()
				if not camera.is_position_in_frustum(centre): continue
				var top: Vector3 = transform * Vector3(aabb.get_center().x, aabb.end.y, aabb.get_center().z)
				var bottom: Vector3 = transform * Vector3(aabb.get_center().x, aabb.position.y, aabb.get_center().z)
				if screen.has_point(camera.unproject_position(centre)) and camera.unproject_position(top).distance_to(camera.unproject_position(bottom)) >= float(requested["min_height_px"]): stats.useful_crowns += 1
	_counts["forest_target"] = stats
	var missing := []
	if stats.expected_rows < int(requested["min_crowns"]): missing.append("forest target has only %d expected mapped rows" % stats.expected_rows)
	if stats.near_crowns != stats.expected_rows or stats.far_crowns != stats.expected_rows: missing.append("forest target population mismatch: %s" % stats)
	if requested.get("require_glb",false) and (stats.glb_instances != stats.expected_rows or stats.bad_glb_transforms > 0): missing.append("forest target lacks complete correctly placed Cozy Nature sources: %s" % stats)
	if stats.pending_chunks > 0: missing.append("forest target batches still pending")
	if stats.useful_crowns < int(requested["min_crowns"]): missing.append("forest target has only %d useful visible crowns: %s" % [stats.useful_crowns, stats])
	return missing


var _star_last_check_ms := -1000
var _star_missing: Array = []
var _star_seen := {}
var _star_assets_ok := false
var _star_sampling := false
var _star_sample_key: Array = []

## Catalogue-direction pixel contrasts in the actual 3D viewport, sampled only before measurement.
func _star_readiness() -> Array:
	var request: Dictionary = scenario.get("requires",{}).get("catalog_stars",{})
	if request.is_empty(): return []
	var layer=main.map_layer.buildings_3d
	if layer==null or _elapsed<10.0: return ["waiting for the star sky camera and streamed context"]
	var key: Array=[layer.star_state,roundi(layer.star_pollution*100),layer._camera.global_transform]
	if _measuring or (key==_star_sample_key and not _star_seen.is_empty() and _star_missing.is_empty()):
		_counts["catalog_stars"]=_star_seen
		return _star_missing
	if _star_sampling: return ["sampling catalogue star contribution against the same sky with stars disabled"]
	if Time.get_ticks_msec()-_star_last_check_ms<500: return ["waiting for settled star-sky inputs"]
	_star_sample_key=key.duplicate(true)
	_star_sampling=true
	_sample_star_readiness(request)
	return ["sampling catalogue star contribution against the same sky with stars disabled"]


func _sample_star_readiness(request: Dictionary) -> void:
	_star_missing=await _measure_star_readiness(request)
	_star_sampling=false


func _measure_star_readiness(request: Dictionary) -> Array:
	_star_last_check_ms=Time.get_ticks_msec()
	_star_missing=[]
	var layer=main.map_layer.buildings_3d
	if layer==null or layer._camera.environment.background_mode!=Environment.BG_SKY:
		return ["catalog stars need the actual outdoor sky camera"]
	var source: Dictionary=JSON.parse_string(FileAccess.get_file_as_string("res://assets/sky/source.json"))
	if not _star_assets_ok:
		for path: String in source.asset_sha256:
			if FileAccess.get_sha256("res://assets/sky/"+path)!=source.asset_sha256[path]: return ["star catalogue/atlas source hash mismatch"]
		_star_assets_ok=true
	var state: Dictionary=main.entities.shown_state().get("calendar",{}).get("star_sky",{})
	if state.is_empty() or layer.star_state!=state: return ["star basis is not the authoritative observer/date state"]
	var pollution_range: Array=request.get("pollution",[0.0,1.0])
	if layer.star_pollution<pollution_range[0] or layer.star_pollution>pollution_range[1]: _star_missing.append("star pollution %.3f outside %s"%[layer.star_pollution,pollution_range])
	var calendar: Dictionary=main.entities.shown_state().get("calendar",{})
	if request.get("moonless",false) and float(calendar.get("moon_altitude_deg",90))>0 and float(calendar.get("moon_illumination",1))>.1: _star_missing.append("star rural scenario is not moonless")
	# A paired render isolates actual star flux from windows, cloud noise and sky gradients.
	await RenderingServer.frame_post_draw
	var image: Image=layer._view.get_texture().get_image()
	var material: ShaderMaterial=layer._camera.environment.sky.sky_material
	var visibility: float=layer.star_visibility
	material.set_shader_parameter("star_visibility",0.0)
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var without: Image=layer._view.get_texture().get_image()
	material.set_shader_parameter("star_visibility",visibility)
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var camera: Camera3D=layer._camera
	var basis: Basis=Buildings3D.StarSky.basis(state)
	var rows: Array=Buildings3D.StarSky.stars().duplicate()
	rows.sort_custom(func(a,b): return a[3]<b[3])
	var projected:=[]
	var visible:=0
	var faint:=0
	for row: Array in rows:
		var direction: Vector3=basis*Buildings3D.StarSky.direction(row)
		if direction.y<sin(deg_to_rad(15.0)): continue
		var point:=camera.global_position+direction*1000.0
		if not camera.is_position_in_frustum(point): continue
		var pixel:=Vector2i(camera.unproject_position(point))
		if pixel.x<12 or pixel.y<12 or pixel.x>=image.get_width()-12 or pixel.y>=int(image.get_height()*.70): continue
		var peak:=0.0
		for x in range(-2,3):
			for y in range(-2,3):
				var c:=image.get_pixel(pixel.x+x,pixel.y+y)
				var back:=without.get_pixel(pixel.x+x,pixel.y+y)
				peak=maxf(peak,(c.r+c.g+c.b-back.r-back.g-back.b)/3.0)
		var contrast:=peak
		var seen:=contrast>float(request.get("min_contrast",.003))
		if seen:
			visible+=1
			if float(row[3])>=5.0: faint+=1
		projected.append({"sao":row[0],"magnitude":row[3],"direction":[direction.x,direction.y,direction.z],"pixel":[pixel.x,pixel.y],"contrast":contrast,"visible":seen})
		if projected.size()>=120: break
	_star_seen={"source_sha256":source.source_sha256,"selected_count":source.selected_count,"atlas_sha256":source.asset_sha256,"observer":state.get("observer"),"utc":state.get("utc"),"basis":state.get("basis"),"pollution":layer.star_pollution,"limiting_magnitude":layer.star_limit,"night_visibility":layer.star_visibility,"projected":projected,"visible":visible,"faint_visible":faint,"texture_bytes":Buildings3D.StarSky.STARS_0.get_width()*Buildings3D.StarSky.STARS_0.get_height()*8}
	if projected.size()<int(request["min_projected"]): _star_missing.append("too few known catalogue stars project into the sky camera")
	if visible<int(request.get("min_visible",0)): _star_missing.append("only %d known catalogue stars show rendered contrast"%visible)
	if faint<int(request.get("min_faint",0)): _star_missing.append("no magnitude-five/six source star has rendered contrast")
	if request.get("hidden",false):
		var shader_hidden: bool=layer.star_visibility==0.0 or float(scenario.cloud)>=.99
		if not shader_hidden: _star_missing.append("star control does not suppress the actual shader path")
		if visible>0: _star_missing.append("catalogue stars still contribute visible pixels in hidden control")
	_counts["catalog_stars"]=_star_seen
	return _star_missing


var _planet_last_check_ms := -1000
var _planet_missing: Array = []
var _planet_seen := {}
var _planet_sampling := false
var _planet_sample_key: Array = []

## docs/planet-sky.md: each requested planet's real pixel contribution in the actual 3D sky, sampled before measurement.
func _planet_readiness() -> Array:
	var request: Dictionary = scenario.get("requires",{}).get("planets",{})
	if request.is_empty(): return []
	var layer=main.map_layer.buildings_3d
	if layer==null or _elapsed<10.0: return ["waiting for the planet sky camera and streamed context"]
	var key: Array=[layer.planet_state.get("utc"),layer.planet_state.get("observer"),roundi(layer.star_pollution*100),layer._camera.global_transform,layer.planet_levels]
	if _measuring or (key==_planet_sample_key and not _planet_seen.is_empty() and _planet_missing.is_empty()):
		_counts["planets"]=_planet_seen
		return _planet_missing
	if _planet_sampling: return ["sampling planet contribution against the same sky with planets disabled"]
	if Time.get_ticks_msec()-_planet_last_check_ms<500: return ["waiting for settled planet-sky inputs"]+_planet_missing
	_planet_sample_key=key.duplicate(true)
	_planet_sampling=true
	_sample_planet_readiness(request)
	return ["sampling planet contribution against the same sky with planets disabled"]


func _sample_planet_readiness(request: Dictionary) -> void:
	_planet_missing=await _measure_planet_readiness(request)
	_planet_sampling=false


## Linear RGB difference of the pixel with the largest contrast in a 5x5 patch.
func _planet_patch(image: Image, without: Image, pixel: Vector2i) -> Dictionary:
	var best := Vector3.ZERO
	var peak := 0.0
	for x in range(-2,3):
		for y in range(-2,3):
			var c:=image.get_pixel(pixel.x+x,pixel.y+y).srgb_to_linear()
			var b:=without.get_pixel(pixel.x+x,pixel.y+y).srgb_to_linear()
			var d:=Vector3(c.r-b.r,c.g-b.g,c.b-b.b)
			if (d.x+d.y+d.z)/3.0>peak:
				peak=(d.x+d.y+d.z)/3.0
				best=d
	return {"contrast":peak,"rgb":best}


## [the 3D view image, the window image the screenshot shows]: HUD panels hide planets only in the second.
func _planet_frame() -> Array:
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return [main.map_layer.buildings_3d._view.get_texture().get_image(), get_viewport().get_texture().get_image()]


func _measure_planet_readiness(request: Dictionary) -> Array:
	_planet_last_check_ms=Time.get_ticks_msec()
	var missing:=[]
	var layer=main.map_layer.buildings_3d
	if layer==null or layer._camera.environment.background_mode!=Environment.BG_SKY:
		return ["planets need the actual outdoor sky camera"]
	var calendar: Dictionary=main.entities.shown_state().get("calendar",{})
	var state: Dictionary=calendar.get("planet_sky",{})
	var stars: Dictionary=calendar.get("star_sky",{})
	if state.is_empty() or layer.planet_state!=state or not state.get("supported",false): return ["planet state is not the authoritative supported observer/date state"]
	if state.get("utc")!=stars.get("utc") or state.get("observer",[0,0]).slice(0,2)!=stars.get("observer") or not str(state.get("source","")).begins_with("PyEphem"):
		missing.append("planet UTC/observer/source does not match the star-sky state")
	var pollution_range: Array=request.get("pollution",[0.0,1.0])
	if layer.star_pollution<pollution_range[0] or layer.star_pollution>pollution_range[1]: missing.append("planet pollution %.3f outside %s"%[layer.star_pollution,pollution_range])
	var ids:Array=request.get("visible",[])+request.get("hidden",[])
	var material: ShaderMaterial=layer._camera.environment.sky.sky_material
	var directions: PackedVector4Array=material.get_shader_parameter("planet_dir")
	var coverage=material.get_shader_parameter("coverage")
	var on_flag=material.get_shader_parameter("planet_visible")
	var camera: Camera3D=layer._camera
	var frames: Array=await _planet_frame()
	var image: Image=frames[0]
	var screen: Image=frames[1]
	material.set_shader_parameter("planet_visible",0.0)
	frames=await _planet_frame()
	var without: Image=frames[0]
	var screen_without: Image=frames[1]
	# Forced: every requested body at its own brightness in a cloudless sky, to prove the predicted pixel is not hidden by terrain/buildings
	var forced:=directions.duplicate()
	for id: String in ids:
		var i: int=Buildings3D.PlanetSky.IDS.find(id)
		var mag:=999.0
		for body: Dictionary in state.bodies:
			if body.id==id and body.has("mag"): mag=float(body.mag)
		var v:=forced[i]
		v.w=Buildings3D.PlanetSky.brightness(mag)
		forced[i]=v
	material.set_shader_parameter("planet_dir",forced)
	material.set_shader_parameter("planet_visible",1.0)
	var old_cloud: float=main.override_cloud
	main.override_cloud=0.0  # main re-applies the cloud cover every present: a cloudless sky for the forced render only
	for i in 6: await get_tree().process_frame
	frames=await _planet_frame()
	var forced_image: Image=frames[0]
	var forced_screen: Image=frames[1]
	main.override_cloud=old_cloud
	material.set_shader_parameter("planet_dir",directions)
	material.set_shader_parameter("coverage",coverage)
	material.set_shader_parameter("planet_visible",on_flag)
	var rows:=[]
	var min_contrast:=float(request.get("min_contrast",.015))
	var hidden_reason: String=request.get("hidden_reason","")
	var shown:=0
	for id: String in ids:
		var i: int=Buildings3D.PlanetSky.IDS.find(id)
		var body:={}
		for b: Dictionary in state.bodies:
			if b.id==id: body=b
		if not body.has("dir"):
			missing.append("%s has no server position"%id)
			continue
		var direction:=Vector3(body.dir[0],body.dir[1],body.dir[2])
		var point:=camera.global_position+direction*1000.0
		var wanted_visible: bool=id in request.get("visible",[])
		if not camera.is_position_in_frustum(point):
			missing.append("%s is outside the sky camera"%id)
			continue
		var pixel:=Vector2i(camera.unproject_position(point))
		if pixel.x<12 or pixel.y<12 or pixel.x>=image.get_width()-12 or pixel.y>=image.get_height()-12:
			missing.append("%s projects to the screen edge %s"%[id,pixel])
			continue
		var measured:=_planet_patch(image,without,pixel)
		var forced_measured:=_planet_patch(forced_image,without,pixel)
		# The window shows the 3D view scaled and under the HUD: the planet must be visible in the screenshot itself.
		var at_screen:=Vector2i(pixel)  # the world is drawn by the window itself: its pixels are the screen's
		var on_screen:=at_screen.x>=4 and at_screen.y>=4 and at_screen.x<screen.get_width()-4 and at_screen.y<screen.get_height()-4
		var screen_measured:=_planet_patch(screen,screen_without,at_screen) if on_screen else {"contrast":0.0}
		var screen_forced:=_planet_patch(forced_screen,screen_without,at_screen) if on_screen else {"contrast":0.0}
		var screen_min:=min_contrast*0.3
		var seen: bool=measured.contrast>min_contrast
		var colour: Vector3=measured.rgb/maxf(0.00001,maxf(measured.rgb.x,maxf(measured.rgb.y,measured.rgb.z)))
		var expected:Color=Buildings3D.PlanetSky.COLORS[i]
		var row:={"id":id,"direction":[direction.x,direction.y,direction.z],"magnitude":body.mag,"altitude":body.alt,"level":layer.planet_levels[i],"pixel":[pixel.x,pixel.y],
			"contrast":measured.contrast,"forced_contrast":forced_measured.contrast,"screen":[at_screen.x,at_screen.y],"screen_contrast":screen_measured.contrast,"screen_forced_contrast":screen_forced.contrast,"visible":seen,"colour":[colour.x,colour.y,colour.z],"expected_colour":[expected.r,expected.g,expected.b]}
		rows.append(row)
		if wanted_visible:
			if not seen: missing.append("%s predicted pixel %s shows no rendered contribution"%[id,pixel])
			elif screen_measured.contrast<=screen_min: missing.append("%s is hidden in the screenshot at %s (HUD or edge)"%[id,at_screen])
			else:
				shown+=1
				var off:=maxf(absf(colour.x-expected.r),maxf(absf(colour.y-expected.g),absf(colour.z-expected.b)))
				if off>float(request.get("colour_tolerance",.2)): missing.append("%s rendered colour %s is not its naked-eye colour %s"%[id,colour,expected])
		else:
			if seen: missing.append("%s contributes pixels in the hidden control"%id)
			if hidden_reason=="below_horizon":
				if float(body.alt)>=0.0: missing.append("%s is above the horizon in the below-horizon control"%id)
				if forced_measured.contrast>min_contrast: missing.append("%s still draws below the horizon when forced"%id)
			elif forced_measured.contrast<=min_contrast or screen_forced.contrast<=screen_min: missing.append("%s's hidden pixel %s is obscured in view or screenshot (forced contrast %.4f, screen %.4f at %s), so the control proves nothing"%[id,pixel,forced_measured.contrast,screen_forced.contrast,at_screen])
	if shown<request.get("visible",[]).size() or (request.get("visible",[]).is_empty() and not request.get("hidden_all",false)): missing.append("expected planets are not all rendered")
	var layer_ok: bool=layer.planet_levels.max()>0.0
	if request.get("visible",[]).size()>0 and not layer_ok: missing.append("planet layer is hidden in a scenario that needs it")
	_planet_seen={"source":state.get("source"),"utc":state.get("utc"),"observer":state.get("observer"),"pollution":layer.star_pollution,"limiting_magnitude":layer.planet_limit,
		"levels":layer.planet_levels,"rows":rows,"shown":shown,"min_contrast":min_contrast,"hidden_reason":hidden_reason,"camera_fov":camera.fov,"viewport":[image.get_width(),image.get_height()]}
	_counts["planets"]=_planet_seen
	return missing


var _eclipse_key: Array = []
var _eclipse_missing: Array = []
var _eclipse_seen := {}
var _eclipse_sampling := false
var _eclipse_last_ms := -1000


## docs/specs/solar-eclipse-sky.md: the server's eclipse state, the Sun light ratio and the Sun disc's real pixels,
## measured against the same sky rendered without the eclipse.
func _eclipse_readiness() -> Array:
	var request: Dictionary = scenario.get("requires",{}).get("solar_eclipse",{})
	if request.is_empty(): return []
	var layer=main.map_layer.buildings_3d
	if layer==null or _elapsed<10.0: return ["waiting for the eclipse sky camera and streamed context"]
	var material: ShaderMaterial=layer._camera.environment.sky.sky_material
	var origin: Vector3=layer._camera.global_position
	var key: Array=[snappedf(origin.x,0.5),snappedf(origin.y,0.5),snappedf(origin.z,0.5),material.get_shader_parameter("sun_dir"),snappedf(float(material.get_shader_parameter("eclipse_obscuration")),0.01)]
	if _measuring or (key==_eclipse_key and _eclipse_missing.is_empty() and not _eclipse_seen.is_empty()):
		_counts["solar_eclipse"]=_eclipse_seen
		return _eclipse_missing
	if _eclipse_sampling: return ["sampling the eclipsed Sun against the same sky without the eclipse"]
	if Time.get_ticks_msec()-_eclipse_last_ms<500: return ["waiting for settled eclipse inputs"]+_eclipse_missing
	_eclipse_key=key.duplicate(true)
	_eclipse_sampling=true
	_sample_eclipse_readiness(request)
	return ["sampling the eclipsed Sun against the same sky without the eclipse"]


func _sample_eclipse_readiness(request: Dictionary) -> void:
	_eclipse_missing=await _measure_eclipse_readiness(request)
	_eclipse_sampling=false


## Mean linear luminance of the pixels whose distance from `centre` is in [from, to] (pixels).
func _eclipse_ring(image: Image, centre: Vector2, from: float, to: float) -> Dictionary:
	var sum := 0.0
	var count := 0
	var lowest := 1.0
	for x in range(int(centre.x-to)-1,int(centre.x+to)+2):
		for y in range(int(centre.y-to)-1,int(centre.y+to)+2):
			var d:=Vector2(x,y).distance_to(centre)
			if d<from or d>to or x<0 or y<0 or x>=image.get_width() or y>=image.get_height(): continue
			sum+=image.get_pixel(x,y).srgb_to_linear().get_luminance()
			count+=1
	return {"mean":sum/maxf(1.0,count),"count":count}


## The share of the Sun disc's pixels that are under half their eclipse-free luminance, with the disc's mean clean luminance and the eclipse peak.
func _eclipse_dark(image: Image, clean: Image, centre: Vector2, radius: float) -> Dictionary:
	var disc:=0
	var dark:=0
	var bright:=0.0
	var peak:=0.0
	for x in range(int(centre.x-radius)-1,int(centre.x+radius)+2):
		for y in range(int(centre.y-radius)-1,int(centre.y+radius)+2):
			if Vector2(x,y).distance_to(centre)>radius or x<0 or y<0 or x>=image.get_width() or y>=image.get_height(): continue
			var l0:=clean.get_pixel(x,y).srgb_to_linear().get_luminance()
			var l1:=image.get_pixel(x,y).srgb_to_linear().get_luminance()
			disc+=1
			bright+=l0
			dark+=1 if l1<0.5*l0 else 0
			peak=maxf(peak,l1)
	return {"fraction":float(dark)/maxf(1.0,disc),"disc":disc,"bright":bright/maxf(1.0,disc),"peak":peak}


## Brightest limb pixel (outside the Sun disc) over the sky just outside the limb, both in linear luminance.
func _eclipse_limb(image: Image, moon: Vector2, moon_radius: float, sun: Vector2, sun_radius: float) -> float:
	var rim := 0.0
	var sky := 0.0
	var count := 0
	for deg in range(0,360,2):
		var d:=Vector2(cos(deg_to_rad(deg)),sin(deg_to_rad(deg)))
		if (moon+d*moon_radius).distance_to(sun)<sun_radius+3.0: continue
		for r: float in [-1.5,-0.5,0.5]:
			var q: Vector2=moon+d*(moon_radius+r)
			rim=maxf(rim,image.get_pixel(int(q.x),int(q.y)).srgb_to_linear().get_luminance())
		var o:=moon+d*moon_radius*1.4
		sky+=image.get_pixel(int(o.x),int(o.y)).srgb_to_linear().get_luminance()
		count+=1
	return rim/maxf(0.0001,sky/maxf(1.0,count))


func _measure_eclipse_readiness(request: Dictionary) -> Array:
	_eclipse_last_ms=Time.get_ticks_msec()
	var layer=main.map_layer.buildings_3d
	if layer==null or layer._camera.environment.background_mode!=Environment.BG_SKY:
		return ["the eclipse needs the actual outdoor sky camera"]
	var shown: Dictionary=main.entities.shown_state()
	var state: Dictionary=shown.get("calendar",{}).get("solar_eclipse",{})
	var obscuration:=float(state.get("obscuration",0.0))
	if not state.get("active",false) or state.get("phase")!=request.phase or obscuration<float(request.get("min_obscuration",0.0)):
		return ["server eclipse state %s is not an active %s eclipse with obscuration >= %s"%[state,request.phase,request.get("min_obscuration",0.0)]]
	var missing:=[]
	var material: ShaderMaterial=layer._camera.environment.sky.sky_material
	var camera: Camera3D=layer._camera
	var sun_dir: Vector3=material.get_shader_parameter("sun_dir")
	var point:=camera.global_position+sun_dir*1000.0
	if not camera.is_position_in_frustum(point): return ["the Sun is outside the sky camera"]
	var centre:=camera.unproject_position(point)
	var side:=sun_dir.cross(Vector3.UP).normalized()
	var radius:=centre.distance_to(camera.unproject_position(camera.global_position+sun_dir.rotated(side,float(material.get_shader_parameter("sun_radius")))*1000.0))
	var moon_radius:=centre.distance_to(camera.unproject_position(camera.global_position+sun_dir.rotated(side,float(material.get_shader_parameter("moon_radius")))*1000.0))
	var at_screen: Vector2=centre
	if at_screen.x<radius*4.0 or at_screen.y<radius*4.0 or at_screen.x>get_viewport().get_visible_rect().size.x-radius*4.0 or at_screen.y>get_viewport().get_visible_rect().size.y-radius*4.0:
		missing.append("the Sun at %s is too near the screen edge to measure"%at_screen)
	var image: Image=(await _planet_frame())[0]
	var old_obscuration=material.get_shader_parameter("eclipse_obscuration")
	var old_moon=material.get_shader_parameter("moon_visible")
	material.set_shader_parameter("eclipse_obscuration",0.0)  # the same sky with the Sun alone
	material.set_shader_parameter("moon_visible",0.0)
	var clean: Image=(await _planet_frame())[0]
	material.set_shader_parameter("eclipse_obscuration",old_obscuration)
	material.set_shader_parameter("moon_visible",old_moon)
	var measured: Dictionary=_eclipse_dark(image,clean,centre,radius)
	var fraction: float=measured.fraction
	var disc: int=measured.disc
	var bright: float=measured.bright
	var peak_eclipse: float=measured.peak
	var spread:=0.0  # the Moon stays on top frame after frame: the dark share of the Sun disc is the same in the next six frames
	var low:=fraction
	var high:=fraction
	for i in 6:
		var again: float=_eclipse_dark((await _planet_frame())[0],clean,centre,radius).fraction
		low=minf(low,again)
		high=maxf(high,again)
	spread=high-low
	if spread>0.01: missing.append("the Moon flickers over the Sun: dark share varies %.3f-%.3f over 7 frames"%[low,high])
	var range_: Array=request.get("sun_dark_fraction",[0.0,1.0])
	if disc<100: missing.append("the Sun disc is only %d pixels wide area"%disc)
	if bright<0.5: missing.append("the Sun disc is not bright in the eclipse-free render (mean %.3f): clouds or terrain hide it"%bright)
	if fraction<float(range_[0]) or fraction>float(range_[1]): missing.append("dark fraction %.3f of the Sun disc is outside %s (server obscuration %.3f)"%[fraction,range_,obscuration])
	if absf(fraction-obscuration)>0.05 and request.get("phase")!="total": missing.append("dark fraction %.3f differs from the server obscuration %.3f by more than 0.05"%[fraction,obscuration])
	var cloud:=float(main.override_cloud) if not is_nan(main.override_cloud) else Daylight.cloud_cover(shown)
	var altitude:=float(shown.get("calendar",{}).get("sun_altitude_deg",0.0))
	var ratio: float=layer._sun.light_energy/maxf(0.0001,Daylight.sunlight(altitude,cloud)*Buildings3D.SUN_ENERGY)
	if absf(ratio-(1.0-obscuration))>0.02: missing.append("Sun light ratio %.3f, expected %.3f"%[ratio,1.0-obscuration])
	if request.has("max_light_energy") and layer._sun.light_energy>=float(request.max_light_energy): missing.append("Sun light_energy %.4f is not below %s"%[layer._sun.light_energy,request.max_light_energy])
	var rim_gain:=0.0
	if request.has("max_limb_rim"):  # the Moon's limb is no brighter than the sky beside it (a new Moon has no lit rim)
		var moon_dir: Vector3=material.get_shader_parameter("moon_dir")
		rim_gain=_eclipse_limb(image,camera.unproject_position(camera.global_position+moon_dir*1000.0),moon_radius,centre,radius)
		if rim_gain>float(request.max_limb_rim): missing.append("the Moon's limb is %.3f times the sky beside it, the scenario allows %s"%[rim_gain,request.max_limb_rim])
	var corona_gain:=0.0
	if request.get("corona",false):  # the ring 1.15..1.6 Moon radii out is brighter than the sky 3..4 radii out, and below the unclipped Sun
		corona_gain=_eclipse_ring(image,centre,moon_radius*1.15,moon_radius*1.6).mean-_eclipse_ring(image,centre,moon_radius*3.0,moon_radius*4.0).mean
		if corona_gain<0.03: missing.append("no corona ring: gain %.3f over the sky"%corona_gain)
		if peak_eclipse>=bright: missing.append("the totality disc (%.3f) is as bright as the Sun (%.3f)"%[peak_eclipse,bright])
	_eclipse_seen={"phase":state.phase,"obscuration":obscuration,"magnitude":state.magnitude,"dark_fraction":fraction,"light_ratio":ratio,"light_energy":layer._sun.light_energy,
		"corona_gain":corona_gain,"limb_rim":rim_gain,"dark_spread":spread,"sun_px":[centre.x,centre.y,radius],"moon_radius_px":moon_radius,"clean_sun_luminance":bright,"disc_pixels":disc}
	_counts["solar_eclipse"]=_eclipse_seen
	return missing


## What the scenario needs and the scene does not show yet ([] when ready).
func check() -> Array:
	var state: Dictionary = main.entities.shown_state()
	if state.is_empty():
		return ["no state from the server yet"]
	var missing := _hud_readiness() if scenario.has("hud_fixture") else []
	if scenario.has("star_profile") and _elapsed<30.0: missing.append("catalogue sky profile warmup")
	if scenario.has("star_profile"):
		if not MapChunkScript.ready_meshes.is_empty() or not MapChunkScript.ready_refreshes.is_empty(): missing.append("catalogue profile waits for all queued mesh uploads")
		for chunk in main.map_layer._chunks.values():
			if chunk._building_task>=0 or chunk._forest_task>=0 or chunk._lamp_task>=0 or not chunk._initial_dynamic_updates.is_empty():
				missing.append("catalogue profile waits for all streamed chunk builds")
				break
	if scenario.get("nature_profile",false) and _elapsed<30.0: missing.append("mapped-tree profile warmup")
	if (scenario.get("id","")=="cozy_vehicles_profile" or scenario.get("street_profile",false)) and _elapsed>=30.0:
		var expected_forest:=0
		for chunk in main.map_layer._chunks.values():
			expected_forest+=chunk._forest_rows.size()
			if not chunk._forest_rows.is_empty() and not chunk.has_meta("tractor_profile_prepared"):
				chunk.set_meta("tractor_profile_prepared",true)
				chunk._forest_look=[]
				chunk._trees_3d()
			if chunk._forest_task>=0 or chunk._lamp_task>=0:missing.append("tractor profile nature/lamp batches pending")
		var actual_forest:=int(_forest_stats().trees_loaded)
		if actual_forest!=expected_forest:missing.append("tractor profile forest population %d != %d"%[actual_forest,expected_forest])

	if scenario.get("snow_visibility", false):
		missing.append_array(_snow_readiness())
	var pose: Array = scenario["pose"]
	var player: Dictionary = state.get("player", {})
	var at := Vector2(float(player.get("x", INF)), float(player.get("y", INF)))
	var walking := scenario.has("walk")
	if scenario.has("bench_sitter") and not main.entities.extra_pedestrians.any(func(p): return p["id"] == "bench_sitter"):
		missing.append("no mapped bench at bench_sitter yet")
	var back: String = scenario.get("walk", {}).get("back", "")
	if walking and _walk_phase < 6:
		missing.append("still getting out and walking")
	if driving:  # moving on purpose: the clock and weather must hold, the pose and view change
		pass
	elif at.distance_to(Vector2(pose[0], pose[1])) > POSE_M or absf(angle_difference(float(player.get("heading", 0.0)), pose[2])) > HEADING_RAD:
		missing.append("vehicle at %s heading %.3f, not the scenario's %s" % [at, float(player.get("heading", 0.0)), pose])
	if back == "in":  # back at the wheel, the driver's eyes, the taxi where it was left
		if state.get("on_foot", true) or main.walk_eye or not main._windshield.visible:
			missing.append("not back in the taxi's windshield view")
	elif walking:  # the taxi stays where it was parked (checked above); the walker moved away from it
		var walker: Dictionary = state.get("player_pedestrian", {})
		var walked := Vector2(float(walker.get("x", INF)), float(walker.get("y", INF))).distance_to(Vector2(pose[0], pose[1]))
		if not state.get("on_foot", false) or (main.walk_eye or main.walk_chase) == bool(scenario["walk"].get("top_down", false)):
			missing.append("the player is not walking in the scenario's view")
		elif scenario["walk"].has("expect") and state.get("interaction", {}).get("kind", "") != scenario["walk"]["expect"]:
			missing.append("the server offers %s here, not %s" % [state.get("interaction", {}), scenario["walk"]["expect"]])
		elif scenario["walk"].get("cross_chunk", false) and floori(float(walker.get("x", 0.0)) / main.CHUNK_SIZE_M) == floori(pose[0] / main.CHUNK_SIZE_M) \
				and floori(float(walker.get("y", 0.0)) / main.CHUNK_SIZE_M) == floori(pose[1] / main.CHUNK_SIZE_M):
			missing.append("the walker at %s is still in the taxi's map chunk" % [Vector2(float(walker.get("x", 0.0)), float(walker.get("y", 0.0)))])
		elif back == "vehicle" and not _npc_at(state, Vector2(scenario["walk"]["target"][0], scenario["walk"]["target"][1])):
			missing.append("no vehicle parked at walk.target %s" % [scenario["walk"]["target"]])
		elif back == "vehicle" and Vector2(float(walker.get("x", INF)), float(walker.get("y", INF))).distance_to(Vector2(scenario["walk"]["target"][0], scenario["walk"]["target"][1])) >= APPROACH_M:
			missing.append("the walker is not beside the parked car yet")
		elif back == "point" and Vector2(float(walker.get("x", INF)), float(walker.get("y", INF))).distance_to(Vector2(scenario["walk"]["target"][0], scenario["walk"]["target"][1])) >= APPROACH_M:
			missing.append("the walker is not at walk.target yet")
		elif back == "door" and not state.get("taxi_door", false):
			missing.append("the server offers no taxi door here")
		elif back == "" and walked < float(scenario["walk"].get("min_m", 0.0)):
			missing.append("the walker is %.1f m from the taxi, the scenario needs %s" % [walked, scenario["walk"]["min_m"]])
	elif state.get("on_foot", true):
		missing.append("the player is on foot, not in the vehicle")
	var calendar: Dictionary = state.get("calendar", {}) if typeof(state.get("calendar")) == TYPE_DICTIONARY else {}
	var start: String = scenario["start_time"]
	var wanted_s := int(start.substr(11, 2)) * 3600 + int(start.substr(14, 2)) * 60
	if calendar.get("date", "") != start.substr(0, 10) or absf(float(state.get("game_time_seconds", -1e9)) - wanted_s) > CLOCK_S:
		missing.append("game time %s %.0f s, not %s" % [calendar.get("date", "?"), float(state.get("game_time_seconds", -1.0)), start])
	var altitude := float(calendar.get("sun_altitude_deg", NAN))
	var sun: Array = scenario.get("sun_altitude_deg", [-90.0, 90.0])
	if not (altitude >= sun[0] and altitude <= sun[1]):
		missing.append("sun at %.1f deg, the scenario needs %s" % [altitude, sun])
	var weather: Dictionary = state.get("weather", {})
	if weather.get("weather_type", "") != scenario["weather"]:
		missing.append("weather %s, not %s" % [weather.get("weather_type", "?"), scenario["weather"]])
	if absf(float(weather.get("cloud_cover", -1.0)) - float(scenario["cloud"])) > 0.02:
		missing.append("cloud cover %.2f, not %.2f" % [float(weather.get("cloud_cover", -1.0)), float(scenario["cloud"])])
	var wet: Array = scenario.get("wetness", [0.0, 1.0])
	if not (float(weather.get("wetness", -1.0)) >= wet[0] and float(weather.get("wetness", -1.0)) <= wet[1]):
		missing.append("road wetness %.2f, the scenario needs %s" % [float(weather.get("wetness", -1.0)), wet])
	if driving and not scenario.get("async_people", false):
		return missing
	var fare_target: Dictionary = main.entities.current_target(main.entities.shown_state()) if scenario.get("camera_target", false) else {}
	if scenario.get("camera_target", false) and fare_target.is_empty():
		missing.append("no fare target yet")
	elif scenario.get("camera_ghost", false) and main.holidays.ghosts.is_empty():
		missing.append("no Halloween ghost yet")
	elif scenario.get("camera_train", false) and main.entities.shown_state().get("trains", []).is_empty():
		missing.append("no train yet")
	elif scenario.has("camera_at") or not fare_target.is_empty() or scenario.get("camera_ghost", false) or scenario.get("camera_train", false):  # the camera held on a map point (server x, y), the vehicle elsewhere; camera_target: on the fare's target; camera_ghost: on the first ghost
		var look: Vector2 = MapMath.point(main.entities.origin, main.entities.shown_state()["trains"][0]["cars"][0][0], main.entities.shown_state()["trains"][0]["cars"][0][1]) if scenario.get("camera_train", false) \
			else main.holidays.ghosts[0] if scenario.get("camera_ghost", false) \
			else MapMath.point(main.entities.origin, fare_target["x"], fare_target["y"]) if not fare_target.is_empty() \
			else MapMath.point(main.entities.origin, scenario["camera_at"][0], scenario["camera_at"][1])
		main._focus = {"kind": "pan", "position": look}
		if scenario.get("camera_train", false):
			main.camera.zoom = Vector2.ONE * 12.0  # a coach is ~25 m: about 300 px
		if scenario.get("camera_ghost", false):  # the sky was wide enough to spawn one; now close on it
			main.camera.zoom = Vector2.ONE * 30.0
		missing.append_array(_check_map(look))
		if main.camera.position.distance_to(look) > 0.5:
			missing.append("camera not on camera_at yet")
	else:
		missing.append_array(_check_map(at - main.entities.origin))
		if main.camera.position.distance_to(main.entities.player_position()) > 2.0:
			missing.append("camera not on the vehicle yet")
	if scenario.get("windshield", false) and not main._windshield.visible:
		missing.append("windshield view not active yet")
	if scenario.get("requires", {}).get("route_3d", false) and (main.map_layer.buildings_3d == null or not main.map_layer.buildings_3d.route_3d.visible):
		missing.append("no navigation route in the 3D view yet")
	if scenario.get("tracks_fixture", false):  # phase 4: two laid trails on the real street ahead (the server lays them only while skidding or on soft ground)
		var layer = main.entities
		if layer._trails.is_empty() and not main.entities.shown_state().is_empty():
			for lane in [[-1.2, "snow"], [1.2, "dirt"]]:
				var points: Array = []
				for k in 40:
					var world := _on_road(4.0 + k * 0.8, float(lane[0]))
					points.append([MapMath.point(layer.origin, world.x, world.y), float(scenario["pose"][2]), 1.0, false, 0.0])
				layer._new_trail(lane[1], points)
				layer._trails[-1][2].queue_redraw()
		var shown := false
		var b3t = main.map_layer.buildings_3d
		var screen := Rect2(Vector2.ZERO, main.get_viewport().get_visible_rect().size).grow(-20.0)
		for strip in (b3t._tracks.values() if b3t != null else []):
			if strip.mesh != null and strip.visible and strip.transparency < 0.5:
				var corners: PackedVector3Array = strip.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
				var inside := 0
				for corner in corners:
					if not b3t._camera.is_position_behind(corner) and screen.has_point(b3t._camera.unproject_position(corner)):
						inside += 1
				shown = shown or inside >= 6  # track strips (two triangles per segment) really on the screen
		if not shown:
			missing.append("no tyre tracks on the screen yet")
	for batch in scenario.get("requires", {}).get("world_fx", []):  # phase 4: this effect is standing in the shared 3D world
		var b3 = main.map_layer.buildings_3d
		if b3 == null or not b3.fx(str(batch)).visible:
			missing.append("no %s effect in the 3D world yet (yards %d, houses %d, poles %d, bonfires %d, sites %d)" % [batch, main.holidays.yards.size(), main.holidays.houses.size(), main.holidays.poles.size(), main.holidays.bonfires.size(), main.holidays.sites.size()])
		else:  # and some of it in front of the camera, on the screen
			var rect := Rect2(Vector2.ZERO, main.get_viewport().get_visible_rect().size).grow(-40.0)
			var points: PackedVector3Array = b3.fx(str(batch))._v
			var stride := maxi(1, points.size() / 4000)
			var shown := false
			for i in range(0, points.size(), stride):
				if not b3._camera.is_position_behind(points[i]) and rect.has_point(b3._camera.unproject_position(points[i])):
					shown = true
					break
			if not shown:
				missing.append("%s effect not on the screen yet (first object %s m from the camera)" % [batch, "none" if points.is_empty() else str((points[0] - b3._camera.global_position).snapped(Vector3.ONE * 0.1))])
	if scenario.get("requires", {}).get("labels_drawn", false) and not (main.labels.visible and main.labels.mode > 0 and main.labels._project.is_valid()):
		missing.append("no map labels shown yet")
	if scenario.get("requires", {}).get("door_marks", false):
		var door_rect := Rect2(Vector2.ZERO, main.get_viewport().get_visible_rect().size).grow(-60.0)
		var seen_doors := 0
		for door in main.door_marks.doors:
			var door_at: Vector2 = main._projector().call(door[0], 1.0)
			if door_at != Vector2.INF and door_rect.has_point(door_at):
				seen_doors += 1
		if seen_doors == 0:
			var nearest := "none" if main.door_marks.doors.is_empty() else str(main.door_marks.doors[0][0] - main.camera.position)
			missing.append("no house door mark on the screen yet (nearest door %s m from the camera)" % nearest)
	if scenario.get("requires", {}).get("phone_offers", false) and (not main.phone.is_open or main.phone.items.is_empty()):
		missing.append("no ride offers on the open phone yet")
	if _switch_i < scenario.get("switch", []).size():
		missing.append("still switching cameras")
	var wanted: String = scenario["switch"][-1] if scenario.has("switch") else scenario.get("camera", "")
	if wanted != "" and (main.camera_modes.mode != main.camera_modes.KEYS[CAMERA[wanted]] or main._windshield.visible != (wanted != "top")
			or (main.map_layer.buildings_3d != null and main.map_layer.buildings_3d.chase_on != (wanted == "third"))):
		missing.append("camera %s not shown yet" % wanted)
	if scenario.get("requires", {}).has("lake_ice_holds") and calendar.get("lake_ice_holds", null) != scenario["requires"]["lake_ice_holds"]:
		missing.append("lake_ice_holds %s (%s cm), the scenario needs %s" % [calendar.get("lake_ice_holds", "?"), calendar.get("lake_ice_cm", "?"), scenario["requires"]["lake_ice_holds"]])
	if scenario.get("requires", {}).has("animals_in_view"):
		var view: Rect2 = main.camera.view_rect(main.get_viewport().get_visible_rect().size)
		var seen: int = main.wildlife.animals.filter(func(a): return view.has_point(a["position"])).size()
		_counts["animals_in_view"] = seen
		if seen < int(scenario["requires"]["animals_in_view"]):
			missing.append("%d animals in view, the scenario needs %d" % [seen, scenario["requires"]["animals_in_view"]])
	if scenario.get("requires", {}).has("carts_in_view"):  # shoppers pushing a cart within 25 m (supermarket-shoppers.md)
		var shop_at := Vector2(float(scenario["pose"][0]), float(scenario["pose"][1]))
		var seen: int = main.entities.shown_state().get("pedestrians", []).filter(
			func(p): return p.get("cart", false) and shop_at.distance_to(Vector2(float(p["x"]), float(p["y"]))) < 25.0).size()
		_counts["carts_in_view"] = seen
		if seen < int(scenario["requires"]["carts_in_view"]):
			missing.append("%d carts in view, the scenario needs %d" % [seen, scenario["requires"]["carts_in_view"]])
	missing.append_array(_forest_target_readiness())
	missing.append_array(_star_readiness())
	missing.append_array(_planet_readiness())
	missing.append_array(_eclipse_readiness())
	if scenario.get("requires",{}).has("moon_phase"):
		_moon_phase_evidence = preload("res://visual_test_moon_roofs.gd").moon(main,scenario.requires.moon_phase)
		_counts["moon_phase"] = _moon_phase_evidence
		missing.append_array(_moon_phase_evidence.missing)
	if scenario.get("requires",{}).has("roof_shelters"):
		if _roof_shelter_evidence.is_empty() or not _roof_shelter_evidence.missing.is_empty():
			_roof_shelter_evidence = preload("res://visual_test_moon_roofs.gd").roofs(main,scenario.requires.roof_shelters)
		_counts["roof_shelters"] = _roof_shelter_evidence
		missing.append_array(_roof_shelter_evidence.missing)
	if scenario.has("binoculars"):
		var bino_missing := _binoculars_readiness()
		_counts["binoculars"] = _binoc_evidence
		missing.append_array(bino_missing)
	var requires: Dictionary = scenario.get("requires", {})
	if requires.get("rider_parts", false):  # docs/specs/terrain-following-bodies.md part 4: a posed person rides, not two boxes
		var person: int = Buildings3D.person_arrays(Color.RED, "walk_0", 1.0, "", 0)["verts"].size()
		_counts["rider_verts"] = Buildings3D.rider_verts
		if Buildings3D.rider_verts < person:
			missing.append("the cyclist's body has %d vertices, a person's %d: no posed rider is drawn" % [Buildings3D.rider_verts, person])
	for kind: String in requires.get("body_pitch", {}):  # a drawn body of this kind tilts at least this much (rad) with the ground
		var pitch := absf(float(main.entities.last_pitch.get(kind, 0.0)))
		_counts["pitch_" + kind] = pitch
		if pitch < float(requires["body_pitch"][kind]):
			missing.append("the %s's pitch is %.3f rad, the scenario needs %.3f (no body tilts with the ground)" % [kind, pitch, requires["body_pitch"][kind]])
	if requires.has("bodies_on_ground"):  # every drawn model's wheel points are within 0.05 m of the road (rails: the rail) surface
		var worst := _body_ground_error()
		_counts["body_ground_error_lineup_m"] = worst[0]
		_counts["body_ground_error_traffic_m"] = worst[1]
		if worst[0] > float(requires["bodies_on_ground"][0]) or worst[1] > float(requires["bodies_on_ground"][1]):
			missing.append("a drawn %s's wheels are %.3f m (lineup) / %.3f m (traffic) from its own layer's ground, the scenario allows %s m" % [worst[2], worst[0], worst[1], requires["bodies_on_ground"]])
	if requires.has("riders_near"):  # the riding bicycles are on screen, close and large: [max metres from the camera, min height in pixels, kind]
		var near: Array = _riders_near(str(requires["riders_near"][2]))
		_counts["riders_near"] = near
		if near[0] < 1 or near[1] > float(requires["riders_near"][0]) or near[2] < float(requires["riders_near"][1]):
			missing.append("%d riders on screen, the nearest %.1f m away, the nearest %.0f px high; the scenario needs them within %s m and %s px" % [near[0], near[1], near[2], requires["riders_near"][0], requires["riders_near"][1]])
	var rise: Array = scenario.get("requires", {}).get("ground_rise", [])  # [x, y, min m]: the ground there is this far above the pose's (the synthetic hill is loaded)
	if rise.size() == 3:
		var there: float = main.map_layer.deck_height(MapMath.point(main.entities.origin, rise[0], rise[1]), 0)
		var here: float = main.map_layer.deck_height(main.entities.player_position(), 0)
		if there - here < float(rise[2]):
			missing.append("ground at the hill %.2f m above the pose's %.2f m, the scenario needs %.1f m (hill not loaded)" % [there, here, rise[2]])
	if scenario.get("requires", {}).get("dem_ground", false):  # DEM terrain loaded under the taxi; the camera rides on it
		var ground: float = main.map_layer.deck_height(main.entities.player_position(), 0)
		_counts["dem_ground_m"] = ground
		if ground == 0.0:
			missing.append("no DEM ground under the vehicle (terrain switch off or no dem80/)")
		elif not is_equal_approx(main.map_layer.buildings_3d.ground_elevation, ground):
			missing.append("camera ground offset %.2f m, the ground is %.2f m" % [main.map_layer.buildings_3d.ground_elevation, ground])
	if scenario.get("requires", {}).has("notice_contains"):  # a HUD notice showing this text, wholly on screen
		var notice: Label = main.hud._notice
		# Held like the game clock (--test-time-scale 0): its ~15 s run in wall time, while 60 ready
		# frames at a loaded llvmpipe's ~2 fps take 30 s. Its timing is tested in tests/run_tests.gd.
		if main.hud._source_notice_until > 0:
			main.hud._source_notice_until = Time.get_ticks_msec() + 15000
		if not (notice.visible and str(scenario["requires"]["notice_contains"]) in notice.text):
			missing.append("HUD notice with \"%s\" not shown" % scenario["requires"]["notice_contains"])
		elif not main.get_viewport().get_visible_rect().encloses(notice.get_global_rect()):
			missing.append("HUD notice clipped by the screen edge")
	if scenario.get("async_people", false):
		missing.append_array(_people_readiness())
	return missing


## The distance from the ground to each drawn model's wheel points (the four at 0.35 of its length and 0.4 of its width), against
## the surface of that body's own layer (entities.pose_log; the rails for trains): [worst of the lineup's bodies, worst of the
## other bodies, the kind of the worst]. The lineup stands still, so it must be exact; real traffic moves and its stance eases.
func _body_ground_error() -> Array:
	var layer = main.map_layer.buildings_3d
	main.entities.log_poses = true
	var worst := [0.0, 0.0, ""]
	for kind: String in layer._model_nodes:
		var box := Buildings3D.merged_model(kind).get_aabb()
		var long_z := box.size.z >= box.size.x
		for i in int(layer._model_used.get(kind, 0)):
			var node: Node3D = layer._model_nodes[kind][i]
			var at := Vector2(node.global_position.x, node.global_position.z)
			var body: Array = []
			for entry: Array in main.entities.pose_log:
				if entry[1].distance_to(at) < 0.05:
					body = entry
					break
			if body.is_empty():
				continue
			var lineup := str(body[3]).begins_with("lineup")
			for fwd: float in [-0.35, 0.35]:
				for side: float in [-0.4, 0.4]:
					var spot := box.get_center() + (Vector3(side * box.size.x, 0, fwd * box.size.z) if long_z else Vector3(fwd * box.size.x, 0, side * box.size.z))
					spot.y = box.position.y
					var world := node.global_transform * spot
					var point := Vector2(world.x, world.z)
					var ground: float = main.map_layer.rail_height(point) if body[4] else main.map_layer.deck_height(point, int(body[2]))
					var error := absf(world.y - ground - Buildings3D.ROAD_M - 0.016)
					if error > worst[0 if lineup else 1]:
						worst[0 if lineup else 1] = error
						worst[2] = kind
	return worst


## The riding two-wheelers (or a bus, tram) of `kind` this frame on screen: [how many, the nearest one's distance from the camera, the nearest one's height in pixels].
func _riders_near(kind: String) -> Array:
	var camera: Camera3D = layer_3d_view()._camera
	var screen := Rect2(Vector2.ZERO, main.get_viewport().get_visible_rect().size)
	main.entities.log_poses = true
	var count := 0
	var nearest := INF
	var smallest := INF
	for entry: Array in main.entities.pose_log:
		if entry[0] != kind:
			continue
		var ground := Vector3(entry[1].x, main.map_layer.deck_height(entry[1], int(entry[2])), entry[1].y)
		var top: Vector3 = ground + Vector3.UP * float({"bus": 3.2, "tram": 3.4}.get(kind, 1.8))  # the body's top, or a rider's head
		if camera.is_position_behind(ground) or not screen.has_point(camera.unproject_position(ground)) or not screen.has_point(camera.unproject_position(top)):
			continue
		count += 1
		var distance: float = camera.global_position.distance_to(ground)
		if distance < nearest:  # the closest rider is the one the shot is about; farther traffic may be small
			nearest = distance
			smallest = absf(camera.unproject_position(top).y - camera.unproject_position(ground).y)
	return [count, nearest, smallest]


## Chunks under the view loaded and built, the required lamps and buildings in view.
func _check_map(centre: Vector2) -> Array:
	var missing := []
	if not main._chunk_queue.is_empty():
		missing.append("%d chunks still queued" % main._chunk_queue.size())
	# Before measuring only (a drive crosses tiles while measuring): the server still streams
	# the outer chunks a while after the view is covered; wait until none came for a moment.
	var arrived: int = main.map_layer.chunk_count() + main._chunk_queue.size()
	if arrived != _chunks_seen:
		_chunks_seen = arrived
		_chunks_changed_msec = Time.get_ticks_msec()
	if not _measuring and Time.get_ticks_msec() - _chunks_changed_msec < 1500:
		missing.append("chunks still arriving")
	var view: Rect2 = main.camera.view_rect(main.get_viewport().get_visible_rect().size)
	var corners := [view.position, view.end, Vector2(view.position.x, view.end.y), Vector2(view.end.x, view.position.y), centre]
	var lamps := 0
	var buildings := 0
	var wanted: Dictionary = scenario.get("requires", {}).get("scenery_in_view", {})  # {scenery_objects kind, "trees" or "power_lines": minimum}
	var seen := {}
	var footprints := []
	for corner in corners:
		var covered := false
		for chunk in main.map_layer._chunks.values():
			if chunk._bounds_rect.has_point(corner):
				covered = true
				if chunk._building_task >= 0 or chunk._forest_task >= 0 or chunk._lamp_task >= 0 or not chunk._initial_dynamic_updates.is_empty():
					missing.append("a chunk under the view is still building its meshes")
		if not covered:
			missing.append("no chunk loaded at %s" % corner)
	for chunk in main.map_layer._chunks.values():
		if not chunk._bounds_rect.intersects(view):
			continue
		for i in chunk.street_lights.size():
			if view.has_point(chunk.street_lights[i]) and not chunk._broken.has(i):
				lamps += 1
		for footprint in chunk._data.get("buildings", []):
			var points: PackedVector2Array = chunk._points(footprint)
			footprints.append(points)
			var box := Rect2(points[0], Vector2.ZERO)
			for p in points:
				box = box.expand(p)
			if box.intersects(view):  # a city block's corners are often all outside a close view
				buildings += 1
		for o in chunk._data.get("scenery_objects", []):
			if wanted.has(str(o[2])) and view.has_point(MapMath.point(chunk._origin, o[0], o[1])):
				seen[str(o[2])] = int(seen.get(str(o[2]), 0)) + 1
		for t in (chunk._data.get("trees", []) if wanted.has("trees") else []):
			if view.has_point(MapMath.point(chunk._origin, t[0], t[1])):
				seen["trees"] = int(seen.get("trees", 0)) + 1
		for line in (chunk._data.get("power_lines", []) if wanted.has("power_lines") else []):
			if chunk._points(line).size() > 0 and chunk._points(line)[0].distance_to(view.get_center()) < view.size.length():
				seen["power_lines"] = int(seen.get("power_lines", 0)) + 1
	for kind: String in wanted:
		if int(seen.get(kind, 0)) < int(wanted[kind]):
			missing.append("%d %s in view, the scenario needs %d" % [int(seen.get(kind, 0)), kind, wanted[kind]])
	var boxes := []  # [name, corners]: every lineup body, in view, clear of the HUD (and in 3D of the buildings)
	for npc in main.entities.extra_npcs:
		if scenario.has("windscreen_model") or scenario.has("two_wheeler_model") or scenario.get("city_bus_orientation", false): continue  # checked below against its actual pooled mesh, not a 3.5 m truck envelope
		boxes.append([npc["vehicle_type"], _corners(npc["x"], npc["y"], npc["heading"], npc["length_m"], npc["width_m"])])
		if npc.has("trailer"):
			var t: Array = npc["trailer"]
			boxes.append(["caravan", _corners(t[0], t[1], t[2], t[3], t[4])])
	for train in main.entities.extra_trains:
		if scenario.get("coach_roof_vent", false): continue  # exact pooled roof bounds checked below
		for car: Array in train["cars"]:
			boxes.append([train["name"], _corners(car[0], car[1], car[2], car[3], train["width_m"])])
	var to_screen: Transform2D = main._view_transform()
	var screen_size: Vector2 = main.get_viewport().get_visible_rect().size
	var hud := []
	for control: Control in main.get_node("Ui").find_children("*", "Control", true, false):  # every HUD panel and label
		if control.is_visible_in_tree() and not control is Container and control.size.x < screen_size.x * 0.8 \
				and control.size.y < screen_size.y * 0.8 and not (control is Label and control.text == ""):  # labels, panels, the instruments
			hud.append(control.get_global_rect())
	if main.instruments.visible:  # a full-screen control: the dashboard it draws
		hud.append(main.instruments.get_global_transform() * main.instruments.cluster_rect)
	var camera_3d: Camera3D = null if layer_3d_view() == null else layer_3d_view()._camera
	_lineup_seen = {}
	for i in boxes.size():
		var row: Array = boxes[i]
		var body: PackedVector2Array = row[1]
		var on_screen := Rect2()
		var in_view := true
		var first := true
		for corner: Vector2 in body:
			if camera_3d != null:  # each corner, on the ground and 3.5 m up, through the 3D camera
				for height: float in [0.0, float(scenario.get("lineup_top_m", 3.5))]:
					var at := Vector3(corner.x, height, corner.y)
					if camera_3d.is_position_behind(at):
						in_view = false
						continue
					var p := camera_3d.unproject_position(at)
					on_screen = Rect2(p, Vector2.ZERO) if first else on_screen.expand(p)
					first = false
			else:
				in_view = in_view and view.has_point(corner)
				var p: Vector2 = to_screen * corner
				on_screen = Rect2(p, Vector2.ZERO) if first else on_screen.expand(p)
				first = false
		in_view = in_view and Rect2(Vector2.ZERO, screen_size).encloses(on_screen)
		var hidden := false
		for footprint: PackedVector2Array in footprints:
			for corner: Vector2 in body:
				if Geometry2D.is_point_in_polygon(corner, footprint):
					hidden = true
		var key := "%d %s" % [i, row[0]]
		if not scenario.get("lineup_check", true):  # a lineup the scenario checks by other means (the rider mesh, the body pitch)
			_lineup_seen[key] = "not checked"
			continue
		if not in_view:
			missing.append("lineup %s not in view (on screen %s of %s)" % [row[0], on_screen, screen_size])
			_lineup_seen[key] = "not in view"
			continue
		if hidden:
			missing.append("lineup %s under a building" % row[0])
			_lineup_seen[key] = "under a building"
			continue
		_lineup_seen[key] = "visible"
		for rect: Rect2 in hud:
			if rect.intersects(on_screen):
				missing.append("lineup %s under the HUD at %s" % [row[0], rect])
				_lineup_seen[key] = "under the HUD"
				break
	var coaster := {}
	if scenario.has("coaster_seam") or scenario.has("carousel_supports") or scenario.has("swing_supports") or scenario.has("ferris_supports"):
		var ferris := scenario.has("ferris_supports")
		var swing := scenario.has("swing_supports")
		var carousel := scenario.has("carousel_supports") or swing
		var kind := "ferris_wheel" if ferris else "swing_carousel" if swing else "carousel" if carousel else "roller_coaster"
		var target: Array = scenario["ferris_supports" if ferris else "swing_supports" if swing else "carousel_supports" if carousel else "coaster_seam"]
		if target.size()!=3: return missing+["mapped attraction target needs coordinates and path count"]
		var layer = layer_3d_view()
		var found := false
		for chunk in main.map_layer._chunks.values():
			if layer==null or camera_3d==null: break
			for row: Array in chunk._data.get("attractions", []):
				if row[0] != kind or row[1].is_empty(): continue
				if Vector2(row[1][0][0],row[1][0][1]).distance_to(Vector2(target[0],target[1])) > 0.1: continue
				var loop := PackedVector2Array()
				for point: Array in row[1]: loop.append(MapMath.point(chunk._origin,point[0],point[1]))
				if loop.size() != int(target[2]) or not loop[0].is_equal_approx(loop[-1]):
					missing.append(("carousel " if carousel else "coaster ")+"path differs from expected closed loop")
					continue
				var wanted_path: Array = scenario.get("ferris_path" if ferris else "swing_path" if swing else "carousel_path" if carousel else "coaster_path",[])
				if wanted_path.size() != row[1].size():
					missing.append(("carousel " if carousel else "coaster ")+"path has wrong samples")
					continue
				elif not wanted_path.all(func(point):return point is Array and point.size()==2 and (point[0] is float or point[0] is int) and (point[1] is float or point[1] is int)):
					missing.append("mapped attraction path has malformed samples")
					continue
				else:
					for i in wanted_path.size():
						if Vector2(float(wanted_path[i][0])-float(row[1][i][0]),float(wanted_path[i][1])-float(row[1][i][1])).length()>0.001: missing.append(("carousel " if carousel else "coaster ")+"path sample differs from mapped source")
				var expected := {"deck":PackedVector3Array(),"deck_colors":PackedColorArray()}
				Buildings3D.attractions(expected,[[kind,loop]])
				for i in expected.deck.size(): expected.deck[i].y += Buildings3D.ground_height(chunk.ground_heights,Vector2(expected.deck[i].x,expected.deck[i].z))
				for mesh: MeshInstance3D in chunk.meshes_3d:
					if mesh.material_override != Buildings3D._shared["ground"] or mesh.mesh == null: continue
					if not _coaster_mesh_vertices.has(mesh.mesh):
						var faces := Array(mesh.mesh.get_faces())
						_coaster_mesh_vertices[mesh.mesh] = Array(expected.deck).all(func(w): return faces.any(func(v): return v.distance_squared_to(w)<0.000001))
					if not _coaster_mesh_vertices[mesh.mesh]: continue
					found = true
					if layer==null or layer._view.get_camera_3d()!=camera_3d or not layer._world.is_visible_in_tree() or not mesh.is_visible_in_tree() or mesh.layers & camera_3d.cull_mask==0: missing.append(("carousel " if carousel else "coaster ")+"3D view not actively displayed")
					var track := PackedVector3Array()
					for i in expected.deck.size():
						if expected.deck_colors[i]==Color8(211,70,55): track.append(expected.deck[i])
					var seam := []
					if carousel:
						var ride_centre := Vector2.ZERO
						for i in loop.size()-1: ride_centre += loop[i]/(loop.size()-1)
						var inward := (ride_centre-loop[0]).normalized()
						for at:Vector2 in [loop[0]-Vector2(0.6,0.6),loop[0]+Vector2(0.6,0.6),loop[0]+inward*1.0]:
							for height:float in [0.75,0.9,1.6]:
								seam.append(mesh.global_transform*Buildings3D.to_3d(at,height+Buildings3D.ground_height(chunk.ground_heights,at)))
					elif not ferris:
						for point: Vector3 in track.slice(0,6)+track.slice(track.size()-6): seam.append(mesh.global_transform*point)
					if ferris:
						var ride_centre:=Vector2.ZERO
						for i in loop.size()-1:ride_centre+=loop[i]/(loop.size()-1)
						var far:=loop[0]
						for point:Vector2 in loop:
							if point.distance_to(ride_centre)>far.distance_to(ride_centre):far=point
						var radius:=maxf(far.distance_to(ride_centre),3.0)
						var axis:=(far-ride_centre).normalized();var normal:=Buildings3D.to_3d(axis.orthogonal())
						var hub:=Buildings3D.to_3d(ride_centre,radius+2.0)
						var tip:=Buildings3D.to_3d(ride_centre+axis*radius*(1.0+cos(TAU/16.0))*0.5,radius+2.0+radius*sin(TAU/16.0)*0.5+0.1)
						for point:Vector3 in [tip+normal*0.06,hub.lerp(tip,0.5)+normal*0.06,hub+normal*0.5+Buildings3D.to_3d(axis)*0.15+Vector3.UP*0.15]:
							point.y+=Buildings3D.ground_height(chunk.ground_heights,Vector2(point.x,point.z))
							seam.append(mesh.global_transform*point)
						if absf(normal.dot((camera_3d.global_position-seam[1]).normalized()))<0.35:missing.append("Ferris wheel viewed edge-on")
						for side:float in [-1.0,1.0]:
							var foot:=ride_centre+axis.orthogonal()*2.0*side-axis*3.0
							if absf((mesh.global_transform*Buildings3D.to_3d(foot,Buildings3D.ground_height(chunk.ground_heights,foot))).y-main.map_layer.deck_height(foot,0,false))>0.005:missing.append("Ferris wheel foot buried or floating")
						if not _felled_occluders.has(mesh.mesh):_felled_occluders[mesh.mesh]=mesh.mesh.generate_triangle_mesh()
						var inverse:=mesh.global_transform.affine_inverse()
						for point:Vector3 in seam:
							var end:=point+(camera_3d.global_position-point).normalized()*0.08
							if not _felled_occluders[mesh.mesh].intersect_segment(inverse*camera_3d.global_position,inverse*end).is_empty():missing.append("Ferris spoke/rim/axle contact hidden by ride geometry")
					if swing:
						var ride_centre := Vector2.ZERO
						for i in loop.size()-1: ride_centre += loop[i]/(loop.size()-1)
						seam.clear()
						var upper := ride_centre+(loop[0]-ride_centre)*0.4
						for t:float in [0.0,0.5,1.0]:
							var at:Vector2=loop[0].lerp(upper,t)
							seam.append(mesh.global_transform*Buildings3D.to_3d(at,lerpf(3.6,7.0,t)+Buildings3D.ground_height(chunk.ground_heights,at)))
						if not _felled_occluders.has(mesh.mesh): _felled_occluders[mesh.mesh]=mesh.mesh.generate_triangle_mesh()
						var inverse:=mesh.global_transform.affine_inverse()
						for point:Vector3 in seam:
							var end:=point+(camera_3d.global_position-point).normalized()*0.08
							if not _felled_occluders[mesh.mesh].intersect_segment(inverse*camera_3d.global_position,inverse*end).is_empty():missing.append("swing seat/hanger/canopy contact hidden by ride geometry")
						for side:float in [-1.0,1.0]:
							seam.append(seam[0]+Vector3(0,0,0.6*side))
							seam.append(seam[2]+Vector3(0,0,0.03*side))
					if carousel and not swing:
						# Reject a platform hidden under the ride's own canopy or another ground prop.
						if not _felled_occluders.has(mesh.mesh): _felled_occluders[mesh.mesh]=mesh.mesh.generate_triangle_mesh()
						var inverse := mesh.global_transform.affine_inverse()
						for point:Vector3 in [seam[2],seam[-2]]:
							var ray_hit:Dictionary=_felled_occluders[mesh.mesh].intersect_segment(inverse*camera_3d.global_position,inverse*(point+Vector3.UP*0.002))
							if not ray_hit.is_empty():
								missing.append("carousel seat/support hidden behind ride geometry")
					var rect := Rect2(); var first := true
					for point: Vector3 in seam:
						if not camera_3d.is_position_in_frustum(point): missing.append(("carousel " if carousel else "coaster ")+"seam outside frustum")
						var pixel := camera_3d.unproject_position(point)
						rect = Rect2(pixel,Vector2.ZERO) if first else rect.expand(pixel); first=false
						if point.y-main.map_layer.deck_height(Vector2(point.x,point.z),0,false)<(0.7 if carousel else 3.0): missing.append(("carousel " if carousel else "coaster ")+"seam buried")
						for occluder in main.map_layer._chunks.values():
							for solid: MeshInstance3D in occluder.meshes_3d:
								if not solid.is_visible_in_tree() or solid.material_override!=Buildings3D._shared["material"] or solid.layers & camera_3d.cull_mask==0: continue
								if not _felled_occluders.has(solid.mesh): _felled_occluders[solid.mesh]=solid.mesh.generate_triangle_mesh()
								var inverse := solid.global_transform.affine_inverse()
								if not _felled_occluders[solid.mesh].intersect_segment(inverse*camera_3d.global_position,inverse*point).is_empty(): missing.append(("carousel " if carousel else "coaster ")+"seam behind drawn building")
					if not Rect2(Vector2.ZERO,screen_size).encloses(rect) or rect.size.x<12 or rect.size.y<4: missing.append(("carousel " if carousel else "coaster ")+"seam too small or offscreen: %s" % rect)
					for panel: Rect2 in hud:
						if panel.intersects(rect): missing.append(("carousel " if carousel else "coaster ")+"seam under HUD")
					var seam_centre: Vector3 = (seam[0]+seam[1])*0.5
					if not swing and not ferris and camera_3d.global_position.y<=seam_centre.y+1.0: missing.append(("carousel " if carousel else "coaster ")+"top face not visible")
					for other: MeshInstance3D in layer._cars_root.find_children("*","MeshInstance3D",true,false):
						if not other.is_visible_in_tree() or camera_3d.is_position_behind(other.global_position) or camera_3d.global_position.distance_to(other.global_position)>=camera_3d.global_position.distance_to(seam_centre): continue
						var occupied := Rect2()
						for corner in 8:
							var pixel:=camera_3d.unproject_position(other.global_transform*other.get_aabb().get_endpoint(corner))
							occupied=Rect2(pixel,Vector2.ZERO) if corner==0 else occupied.expand(pixel)
						if occupied.intersects(rect): missing.append(("carousel " if carousel else "coaster ")+"seam obscured by nearer dynamic body")
					coaster={("support" if ferris else "seat" if carousel else "seam"):[row[1][0][0],row[1][0][1]],"path_points":loop.size(),"active_3d":true,("support_rect" if carousel or ferris else "seam_rect"):[rect.position.x,rect.position.y,rect.size.x,rect.size.y],"height_m":seam[2].y if ferris else 7.0 if swing else 0.9 if carousel else 4.5,"ground_m":Buildings3D.ground_height(chunk.ground_heights,loop[0]),"matched_vertices":expected.deck.size()}
		if not found: missing.append("expected mapped attraction path not drawn")
	var swing_glb := _check_prop_glb("swing", camera_3d, screen_size, hud, missing) if scenario.has("swing_target") else {}
	var slide_glb := _check_prop_glb("slide", camera_3d, screen_size, hud, missing) if scenario.has("slide_target") else {}
	var spring_rider_glb := _check_prop_glb("spring_rider", camera_3d, screen_size, hud, missing) if scenario.has("spring_rider_target") else {}
	var climbing_frame_glb := _check_prop_glb("climbing_frame", camera_3d, screen_size, hud, missing) if scenario.has("climbing_frame_target") else {}
	var seesaw_glb := _check_prop_glb("seesaw", camera_3d, screen_size, hud, missing) if scenario.has("seesaw_target") else {}
	var carousel_glb := _check_prop_glb("carousel", camera_3d, screen_size, hud, missing) if scenario.has("carousel_target") else {}
	var swing_ride_glb := _check_prop_glb("swing_carousel", camera_3d, screen_size, hud, missing) if scenario.has("swing_carousel_target") else {}
	var ferris_wheel_glb := _check_prop_glb("ferris_wheel", camera_3d, screen_size, hud, missing) if scenario.has("ferris_wheel_target") else {}
	var shelter_control := _check_bus_stop_control(camera_3d, screen_size, hud, missing) if scenario.has("bus_stop_bench_path") else {}
	var shelter_glb := _check_prop_glb("bus_stop_shelter", camera_3d, screen_size, hud, missing) if scenario.has("bus_stop_shelter_target") else {}
	var camping_glb := {}
	if scenario.get("camping_glb",false):
		for kind in ["caravan_with_car","caravan","tent","camper_van"]:
			if scenario.has(kind+"_target"):camping_glb[kind]=_check_prop_glb(kind,camera_3d,screen_size,hud,missing)
	var outdoor_glb := {}
	if scenario.get("outdoor_glb",false):
		for kind in ["picnic_table"]:
			if scenario.has(kind+"_target"):outdoor_glb[kind]=_check_prop_glb(kind,camera_3d,screen_size,hud,missing)
	var camp_pair := {}
	if not scenario.get("outdoor_glb",false) and not scenario.get("camping_glb",false) and (scenario.has("caravan_with_car_target") or scenario.has("tent_target") or scenario.has("bicycle_parking_target") or scenario.has("picnic_table_target")):
		var picnic:=scenario.has("picnic_table_target")
		var tent:=scenario.has("tent_target")
		var rack:=scenario.has("bicycle_parking_target")
		var kind:="picnic_table" if picnic else "bicycle_parking" if rack else "tent" if tent else "caravan_with_car"
		var target:Array=scenario[kind+"_target"]
		var layer=layer_3d_view()
		var found:=false
		for chunk in main.map_layer._chunks.values():
			if layer==null or camera_3d==null:break
			for row:Array in chunk._data.get("scenery_objects",[]):
				if row[2]!=kind or Vector2(row[0],row[1]).distance_to(Vector2(target[0],target[1]))>0.1:continue
				if absf(angle_difference(float(row[3]),float(target[2])))>0.001:missing.append("camping combination has wrong heading")
				var at:=MapMath.point(chunk._origin,row[0],row[1])
				var expected:={"deck":PackedVector3Array(),"deck_colors":PackedColorArray()}
				Buildings3D.props(expected,[[at,float(row[3]),kind]])
				for i in expected.deck.size():expected.deck[i].y+=Buildings3D.ground_height(chunk.ground_heights,Vector2(expected.deck[i].x,expected.deck[i].z))
				for mesh:MeshInstance3D in chunk.meshes_3d:
					if mesh.material_override!=Buildings3D._shared["ground"] or mesh.mesh==null:continue
					if not _camp_pair_mesh_vertices.has(mesh.mesh):
						_camp_pair_mesh_vertices[mesh.mesh]=_camp_pair_matches(mesh.mesh.get_faces(),expected.deck)
					if not _camp_pair_mesh_vertices[mesh.mesh]:continue
					found=true
					if layer._view.get_camera_3d()!=camera_3d or not layer._world.is_visible_in_tree() or not mesh.is_visible_in_tree() or mesh.layers & camera_3d.cull_mask==0:missing.append("camping combination 3D view not actively displayed")
					var placement:=Transform3D(Basis(Vector3.UP,float(row[3])),Buildings3D.to_3d(at))
					var bounds:=Rect2();var first:=true
					for v:Vector3 in expected.deck:
						var point:Vector3=mesh.global_transform*v
						if not camera_3d.is_position_in_frustum(point):missing.append("camping combination outside frustum");break
						var pixel:=camera_3d.unproject_position(point)
						bounds=Rect2(pixel,Vector2.ZERO) if first else bounds.expand(pixel);first=false
					for panel:Rect2 in hud:
						if panel.intersects(bounds):missing.append("camping combination under HUD")
					var feet:=[Vector3(-1.2,0,-1),Vector3(-1.2,0,1),Vector3(1.2,0,-1),Vector3(1.2,0,1)] if tent else []
					if picnic:
						for x:float in [-0.648,0.648]:
							for z:float in [-0.625,-0.275,0.275,0.625]:feet.append(Vector3(x,0,z))
					elif rack:
						for x:float in [-1.2,-0.4,0.4,1.2]:
							for side:float in [-1.0,1.0]:feet.append(Vector3(x,0,side*0.27))
					elif not tent:
						for axle:float in [-2.6,1.78,4.02]:
							for side:float in [-1.0,1.0]:feet.append(Vector3(axle,0,side*(1.14 if axle<0 else 0.781)))
					for local:Vector3 in feet:
						var foot:Vector3=placement*local
						foot.y+=Buildings3D.ground_height(chunk.ground_heights,Vector2(foot.x,foot.z))
						if absf((mesh.global_transform*foot).y-main.map_layer.deck_height(Vector2(foot.x,foot.z),0,false))>0.005:missing.append("camping base buried or floating")
					var regions:=[]
					var camp_regions:=[AABB(Vector3(1.2,0.03,-0.55),Vector3(0,0.92,1.1)),AABB(Vector3(-1.2,0.65,0),Vector3(2.4,0.65,0.5))] if tent else [AABB(Vector3(-4.6,2.4,-1.15),Vector3(4.8,0,2.3)),AABB(Vector3(2.2,1.5,-0.5),Vector3(0.8,0,1.0)),AABB(Vector3(0.3,0.5,-0.05),Vector3(0.7,0,0.1))]
					if picnic:
						var local_eye:Vector3=placement.affine_inverse()*(mesh.global_transform.affine_inverse()*camera_3d.global_position)
						var front:=1.0 if local_eye.x>0 else -1.0
						var side:=1.0 if local_eye.z>0 else -1.0
						camp_regions=[AABB(Vector3(front*0.91,0.06,-0.2),Vector3(0,0.27,0.4)),AABB(Vector3(front*0.648-0.035,0.25,minf(side*0.666,side*0.751)),Vector3(0.07,0.17,0.085)),AABB(Vector3(-0.8,0.751,-0.3),Vector3(1.6,0,0.6))]
					elif rack:
						var local_eye:Vector3=placement.affine_inverse()*(mesh.global_transform.affine_inverse()*camera_3d.global_position)
						var front:=1.231 if local_eye.x>0 else -1.231
						camp_regions=[AABB(Vector3(front,0.05,-0.175),Vector3(0,0.65,0.35)),AABB(Vector3(front,0.74,-0.3),Vector3(0,0.06,0.6))]
					for box:AABB in camp_regions:
						var rect:=Rect2();var points:=[]
						for corner in 8:
							var point:Vector3=placement*box.get_endpoint(corner)
							point.y+=Buildings3D.ground_height(chunk.ground_heights,Vector2(point.x,point.z))
							point=mesh.global_transform*point
							points.append(point)
							var pixel:=camera_3d.unproject_position(point)
							rect=Rect2(pixel,Vector2.ZERO) if corner==0 else rect.expand(pixel)
						if maxf(rect.size.x,rect.size.y)<8 or not Rect2(Vector2.ZERO,screen_size).encloses(rect):missing.append("camping car/caravan/hitch region too small or offscreen")
						var probe:Vector3=(points[0]+points[-1])*0.5
						for occluder in main.map_layer._chunks.values():
							for solid:MeshInstance3D in occluder.meshes_3d:
								if not solid.is_visible_in_tree() or solid.material_override not in [Buildings3D._shared["material"],Buildings3D._shared["ground"]] or solid.layers & camera_3d.cull_mask==0:continue
								if not _felled_occluders.has(solid.mesh):_felled_occluders[solid.mesh]=solid.mesh.generate_triangle_mesh()
								var inverse:=solid.global_transform.affine_inverse()
								var end:=probe+(camera_3d.global_position-probe).normalized()*0.02
								if not _felled_occluders[solid.mesh].intersect_segment(inverse*camera_3d.global_position,inverse*end).is_empty():missing.append("camping region %d hidden by drawn geometry"%regions.size())
						for other:MeshInstance3D in layer._cars_root.find_children("*","MeshInstance3D",true,false):
							if not other.is_visible_in_tree() or camera_3d.is_position_behind(other.global_position) or camera_3d.global_position.distance_to(other.global_position)>=camera_3d.global_position.distance_to(probe):continue
							var occupied:=Rect2()
							for corner in 8:
								var pixel:=camera_3d.unproject_position(other.global_transform*other.get_aabb().get_endpoint(corner))
								occupied=Rect2(pixel,Vector2.ZERO) if corner==0 else occupied.expand(pixel)
							if occupied.intersects(rect):missing.append("camping combination obscured by dynamic body")
						if picnic and regions.is_empty() and (rect.size.x<12 or rect.size.y<12):missing.append("picnic table opening too small or edge-on")
						if picnic and regions.size()==1 and minf(rect.size.x,rect.size.y)<2:missing.append("picnic seat/support contact too small")
						if rack and regions.is_empty() and (rect.size.x<12 or rect.size.y<12):missing.append("bicycle rack opening too small or edge-on")
						if rack and regions.size()==1 and minf(rect.size.x,rect.size.y)<1.0:missing.append("bicycle rack member thinner than one pixel")
						regions.append([rect.position.x,rect.position.y,rect.size.x,rect.size.y])
					camp_pair={"position":[row[0],row[1]],"angle":row[3],"active_3d":true,"region_rects":regions,"rect":[bounds.position.x,bounds.position.y,bounds.size.x,bounds.size.y],"matched_vertices":expected.deck.size(),"ground_m":Buildings3D.ground_height(chunk.ground_heights,at),"envelope_m":[1.8,1.5] if picnic else [3.0,0.6] if rack else [3.2,2.4] if tent else [9.4,2.5]}
		if not found:missing.append("expected mapped camping geometry not drawn")
	var crossbuck := {}
	if scenario.has("crossbuck_target") and not scenario.get("outdoor_glb",false):
		var target: Array=scenario["crossbuck_target"]
		var layer=layer_3d_view()
		var found:=false
		for chunk in main.map_layer._chunks.values():
			for row: Array in chunk._data.get("scenery_objects",[]):
				if row[2]!="level_crossing" or Vector2(row[0],row[1]).distance_to(Vector2(target[0],target[1]))>0.1:continue
				if absf(angle_difference(float(row[3]),float(target[2])))>0.001:missing.append("mapped crossbuck has wrong road angle")
				var at:=MapMath.point(chunk._origin,row[0],row[1])
				var expected:={"deck":PackedVector3Array(),"deck_colors":PackedColorArray()}
				Buildings3D.props(expected,[[at,float(row[3]),"level_crossing"]])
				for i in expected.deck.size():expected.deck[i].y+=Buildings3D.ground_height(chunk.ground_heights,Vector2(expected.deck[i].x,expected.deck[i].z))
				for mesh: MeshInstance3D in chunk.meshes_3d:
					if mesh.material_override!=Buildings3D._shared["ground"] or mesh.mesh==null:continue
					if not _crossbuck_mesh_vertices.has(mesh.mesh):
						var faces:=Array(mesh.mesh.get_faces())
						_crossbuck_mesh_vertices[mesh.mesh]=Array(expected.deck).all(func(w):return faces.any(func(v):return v.distance_squared_to(w)<0.000001))
					if not _crossbuck_mesh_vertices[mesh.mesh]:continue
					found=true
					if layer==null or layer._view.get_camera_3d()!=camera_3d or not layer._world.is_visible_in_tree() or not mesh.is_visible_in_tree() or mesh.layers & camera_3d.cull_mask==0:missing.append("crossbuck 3D view not actively displayed")
					var rects:=[]
					var along:=Vector3(cos(float(row[3])),0,-sin(float(row[3])))
					var across:=Vector2(cos(float(row[3])),-sin(float(row[3]))).orthogonal()
					for side: float in [-1.0,1.0]:
						var post:=at+across*side*4.0
						var ground: float=Buildings3D.ground_height(chunk.ground_heights,post)
						var board_centre:=mesh.global_transform*Buildings3D.to_3d(post,ground+2.225)
						if absf((camera_3d.global_position-board_centre).normalized().dot(along))<0.35:missing.append("crossbuck broad face viewed edge-on")
						if absf((mesh.global_transform*Buildings3D.to_3d(post,ground)).y-main.map_layer.deck_height(post,0,false))>0.005:missing.append("crossbuck post buried or floating")
						var rect:=Rect2();var first:=true
						for i in expected.deck.size():
							if expected.deck_colors[i]!=Color(235.0/255,235.0/255,235.0/255) or Vector2(expected.deck[i].x,expected.deck[i].z).distance_to(post)>1.0:continue
							var point: Vector3=mesh.global_transform*expected.deck[i]
							if not camera_3d.is_position_in_frustum(point):missing.append("crossbuck board outside frustum")
							var pixel:=camera_3d.unproject_position(point)
							rect=Rect2(pixel,Vector2.ZERO) if first else rect.expand(pixel);first=false
						if first or not Rect2(Vector2.ZERO,screen_size).encloses(rect) or minf(rect.size.x,rect.size.y)<18:missing.append("crossbuck boards too small or offscreen")
						for panel: Rect2 in hud:
							if panel.intersects(rect):missing.append("crossbuck under HUD")
						for occluder in main.map_layer._chunks.values():
							for solid: MeshInstance3D in occluder.meshes_3d:
								if not solid.is_visible_in_tree() or solid.material_override!=Buildings3D._shared["material"] or solid.layers & camera_3d.cull_mask==0:continue
								if not _felled_occluders.has(solid.mesh):_felled_occluders[solid.mesh]=solid.mesh.generate_triangle_mesh()
								var inverse:=solid.global_transform.affine_inverse()
								if not _felled_occluders[solid.mesh].intersect_segment(inverse*camera_3d.global_position,inverse*board_centre).is_empty():missing.append("crossbuck behind drawn building")
						for other: MeshInstance3D in layer._cars_root.find_children("*","MeshInstance3D",true,false):
							if not other.is_visible_in_tree() or camera_3d.is_position_behind(other.global_position) or camera_3d.global_position.distance_to(other.global_position)>=camera_3d.global_position.distance_to(board_centre):continue
							var occupied:=Rect2()
							for corner in 8:
								var pixel:=camera_3d.unproject_position(other.global_transform*other.get_aabb().get_endpoint(corner))
								occupied=Rect2(pixel,Vector2.ZERO) if corner==0 else occupied.expand(pixel)
							if occupied.intersects(rect):missing.append("crossbuck obscured by nearer dynamic body")
						rects.append([rect.position.x,rect.position.y,rect.size.x,rect.size.y])
					crossbuck={"position":[row[0],row[1]],"angle":row[3],"active_3d":true,"board_rects":rects,"ground_m":Buildings3D.ground_height(chunk.ground_heights,at),"matched_vertices":expected.deck.size()}
		if not found:missing.append("expected mapped crossbuck not drawn")
	var tower := {}
	if scenario.has("power_tower_target"):
		var target: Array = scenario["power_tower_target"]
		var layer = layer_3d_view()
		var found := false
		for chunk in main.map_layer._chunks.values():
			for row: Array in chunk._data.get("scenery_objects", []):
				if row[2] != "power_tower" or Vector2(row[0],row[1]).distance_to(Vector2(target[0],target[1])) > 0.1: continue
				var height: float = row[4] if row.size() > 4 else Buildings3D.PROPS.power_tower[2]
				if absf(height-float(target[2]))>0.001: missing.append("mapped power tower has wrong height")
				var at := MapMath.point(chunk._origin,row[0],row[1])
				var expected := {"deck":PackedVector3Array(),"deck_colors":PackedColorArray()}
				Buildings3D.props(expected,[[at,float(row[3]),"power_tower",height]])
				for i in expected.deck.size(): expected.deck[i].y += Buildings3D.ground_height(chunk.ground_heights,Vector2(expected.deck[i].x,expected.deck[i].z))
				for mesh: MeshInstance3D in chunk.meshes_3d:
					if mesh.material_override != Buildings3D._shared["ground"] or mesh.mesh == null: continue
					if not _tower_mesh_vertices.has(mesh.mesh):
						var faces := Array(mesh.mesh.get_faces())
						_tower_mesh_vertices[mesh.mesh]=Array(expected.deck).all(func(w): return faces.any(func(v): return v.distance_squared_to(w)<0.000001))
					if not _tower_mesh_vertices[mesh.mesh]: continue
					found=true
					if layer==null or layer._view.get_camera_3d()!=camera_3d or not layer._world.is_visible_in_tree() or not mesh.is_visible_in_tree() or mesh.layers & camera_3d.cull_mask==0:
						missing.append("power tower 3D view is not actively displayed")
					var rect := Rect2()
					for i in expected.deck.size():
						var point: Vector3 = mesh.global_transform*expected.deck[i]
						if not camera_3d.is_position_in_frustum(point): missing.append("power tower outside frustum")
						var pixel := camera_3d.unproject_position(point)
						rect=Rect2(pixel,Vector2.ZERO) if i==0 else rect.expand(pixel)
					if not Rect2(Vector2.ZERO,screen_size).encloses(rect) or rect.size.x<75 or rect.size.y<75: missing.append("power tower too small or offscreen")
					for panel: Rect2 in hud:
						if panel.intersects(rect): missing.append("power tower under HUD")
					var joint_pixels := INF
					for corner: Vector2 in [Vector2(-1,-1),Vector2(1,-1),Vector2(1,1),Vector2(-1,1)]:
						var foot := at+corner*2.0
						var ground: float=Buildings3D.ground_height(chunk.ground_heights,foot)
						var rendered_foot := mesh.global_transform*Buildings3D.to_3d(foot,ground)
						if absf(rendered_foot.y-main.map_layer.deck_height(foot,0,false))>0.005: missing.append("power tower foot buried or floating")
						for fraction: float in [1.0/3.0,2.0/3.0]:
							var joint := mesh.global_transform*Buildings3D.to_3d(at+corner*(2.0-1.2*fraction),ground+height*fraction)
							joint_pixels=minf(joint_pixels,camera_3d.unproject_position(joint).distance_to(camera_3d.unproject_position(joint+Vector3(0.24,0,0.24))))
							for occluder in main.map_layer._chunks.values():
								for solid: MeshInstance3D in occluder.meshes_3d:
									if not solid.is_visible_in_tree() or solid.material_override!=Buildings3D._shared["material"] or solid.layers & camera_3d.cull_mask==0: continue
									if not _felled_occluders.has(solid.mesh): _felled_occluders[solid.mesh]=solid.mesh.generate_triangle_mesh()
									var inverse := solid.global_transform.affine_inverse()
									if not _felled_occluders[solid.mesh].intersect_segment(inverse*camera_3d.global_position,inverse*joint).is_empty(): missing.append("power tower joint behind drawn building")
					if joint_pixels<2.0: missing.append("power tower leg joints too small")
					for other: MeshInstance3D in layer._cars_root.find_children("*","MeshInstance3D",true,false):
						if not other.is_visible_in_tree() or camera_3d.is_position_behind(other.global_position) or camera_3d.global_position.distance_to(other.global_position)>=camera_3d.global_position.distance_to(mesh.global_transform*Buildings3D.to_3d(at,height*0.5)): continue
						var occupied := Rect2()
						for corner in 8:
							var pixel := camera_3d.unproject_position(other.global_transform*other.get_aabb().get_endpoint(corner))
							occupied=Rect2(pixel,Vector2.ZERO) if corner==0 else occupied.expand(pixel)
						if occupied.intersects(rect): missing.append("power tower obscured by nearer dynamic body")
					tower={"position":[row[0],row[1]],"height_m":height,"active_3d":true,"rect":[rect.position.x,rect.position.y,rect.size.x,rect.size.y],"joint_width_px":joint_pixels,"ground_m":Buildings3D.ground_height(chunk.ground_heights,at),"matched_vertices":expected.deck.size()}
		if not found: missing.append("expected mapped power tower not drawn")
	var felled := {}
	if scenario.has("felled_tree"):
		var target: Array = scenario["felled_tree"]
		var key := MapChunkScript.obstacle_key(target[0],target[1])
		var layer = layer_3d_view()
		var found := false
		for chunk in main.map_layer._chunks.values():
			if not chunk._fallen.has(key) or not chunk._dynamic_3d.has("trees"): continue
			if absf(float(chunk._fallen[key])-float(target[2]))>0.001: missing.append("felled tree has wrong angle")
			var at := MapMath.point(chunk._origin,target[0],target[1])
			var rows := []
			for tree: Array in chunk._data.get("trees",[]):
				if MapChunkScript.obstacle_key(tree[0],tree[1])!=key: continue
				var row: Array=chunk._tree_row(str(tree[2]),float(tree[3]))
				row[0]=at; row[5]=float(target[2]); rows.append(row)
			if rows.is_empty(): continue
			var expected := Buildings3D.tree_parts(rows,PackedVector2Array(),chunk.ground_heights)
			var rects := []
			for name: String in ["trunk","crown"]:
				var matched := false
				for batch: MultiMeshInstance3D in chunk._dynamic_3d.trees.get_children():
					if batch.multimesh.mesh!=Buildings3D._tree_mesh(name): continue
					for i in batch.multimesh.instance_count:
						var xf := batch.global_transform*batch.multimesh.get_instance_transform(i)
						var want: Transform3D=expected[name][0][0]
						if not xf.is_equal_approx(want): continue
						matched=true
						if layer==null or layer._view.get_camera_3d()!=camera_3d or not layer._world.is_visible_in_tree() or not batch.is_visible_in_tree() or batch.layers & camera_3d.cull_mask==0:
							missing.append("felled tree 3D view is not actively displayed")
						var rect:=Rect2()
						var lowest:=INF
						for vertex: Vector3 in batch.multimesh.mesh.get_faces(): lowest=minf(lowest,(xf*vertex).y)
						var ground: float=Buildings3D.ground_height(chunk.ground_heights,at)
						if lowest<ground-0.005 or lowest>ground+0.005: missing.append("felled tree buried or floating")
						for corner in 8:
							var point:=xf*batch.multimesh.mesh.get_aabb().get_endpoint(corner)
							if not camera_3d.is_position_in_frustum(point): missing.append("felled tree outside frustum")
							var pixel:=camera_3d.unproject_position(point)
							rect=Rect2(pixel,Vector2.ZERO) if corner==0 else rect.expand(pixel)
						if rect.size.length()<(45 if name=="trunk" else 55): missing.append("felled tree %s too small" % name)
						for panel: Rect2 in hud:
							if panel.intersects(rect): missing.append("felled tree under HUD")
						for occluder in main.map_layer._chunks.values():
							for solid: MeshInstance3D in occluder.meshes_3d:
								if not solid.is_visible_in_tree() or solid.material_override!=Buildings3D._shared["material"] or solid.layers & camera_3d.cull_mask==0: continue
								if not _felled_occluders.has(solid.mesh): _felled_occluders[solid.mesh]=solid.mesh.generate_triangle_mesh()
								var inverse:=solid.global_transform.affine_inverse()
								var hit: Dictionary=_felled_occluders[solid.mesh].intersect_segment(inverse*camera_3d.global_position,inverse*xf.origin)
								if not hit.is_empty(): missing.append("felled tree sightline crosses drawn building")
						for other: MeshInstance3D in layer._cars_root.find_children("*","MeshInstance3D",true,false):
							if not other.visible or camera_3d.is_position_behind(other.global_position) or camera_3d.global_position.distance_to(other.global_position)>=camera_3d.global_position.distance_to(xf.origin): continue
							var occupied:=Rect2()
							for corner in 8:
								var pixel:=camera_3d.unproject_position(other.global_transform*other.get_aabb().get_endpoint(corner))
								occupied=Rect2(pixel,Vector2.ZERO) if corner==0 else occupied.expand(pixel)
							if occupied.intersects(rect): missing.append("felled tree obscured by nearer dynamic body")
						rects.append([rect.position.x,rect.position.y,rect.size.x,rect.size.y])
				if not matched: missing.append("expected felled %s instance not drawn" % name)
			found=rects.size()==2
			if found: felled={"key":key,"angle":target[2],"active_3d":true,"kind":rows[0][1],"radius_m":rows[0][2],"ground_m":Buildings3D.ground_height(chunk.ground_heights,at),"trunk_rect":rects[0],"crown_rect":rects[1]}
		if not found: missing.append("expected mapped felled tree not drawn")
	var fox := {}
	if scenario.get("fox_orientation", false):
		var target: Array = scenario["animals"][0]
		var local := MapMath.point(main.entities.origin, float(target[1]), float(target[2]))
		var layer = layer_3d_view()
		var found := false
		for key: String in ([] if layer == null else layer._animal_rows.keys()):
			if not key.begins_with("a|fox|"): continue
			if not key.ends_with("|stand|1.00|1"): missing.append("fox target has wrong pose/size/detail")
			var node: MultiMeshInstance3D = layer._animal_batches[key]
			for i in node.multimesh.visible_instance_count:
				var xf := node.global_transform * node.multimesh.get_instance_transform(i)
				if Vector2(xf.origin.x,xf.origin.z).distance_to(local)>0.1: continue
				found = true
				if layer._view.get_camera_3d()!=camera_3d or not layer._world.is_visible_in_tree() or not node.is_visible_in_tree() or node.layers & camera_3d.cull_mask==0:
					missing.append("fox target 3D view is not actively displayed")
				var forward := Vector3(cos(float(target[3])),0,-sin(float(target[3])))
				if xf.basis.x.dot(forward)<0.999: missing.append("fox instance has wrong heading")
				var box := node.multimesh.mesh.get_aabb()
				var ground: float = main.map_layer.deck_height(local,0,false)
				if absf(xf.origin.y+box.position.y-ground)>0.05: missing.append("fox target not standing on visible ground")
				var rects := []
				for bounds: AABB in [box, AABB(Vector3(0.20,0.35,-0.12),Vector3(0.23,0.25,0.24))]:
					var rect := Rect2()
					for corner in 8:
						var point := xf*bounds.get_endpoint(corner)
						if not camera_3d.is_position_in_frustum(point): missing.append("fox target outside frustum")
						var pixel := camera_3d.unproject_position(point)
						rect=Rect2(pixel,Vector2.ZERO) if corner==0 else rect.expand(pixel)
					rects.append(rect)
				if rects[0].size.y<60 or minf(rects[1].size.x,rects[1].size.y)<15: missing.append("fox target/head too small")
				for panel: Rect2 in hud:
					if panel.intersects(rects[0]): missing.append("fox target under HUD")
				for footprint: PackedVector2Array in footprints:
					for step in 17:
						var sight := Vector2(camera_3d.global_position.x,camera_3d.global_position.z).lerp(local,step/16.0)
						if Geometry2D.is_point_in_polygon(sight,footprint): missing.append("fox target sightline crosses building")
				for other: MeshInstance3D in layer._cars_root.find_children("*","MeshInstance3D",true,false):
					if not other.visible or camera_3d.is_position_behind(other.global_position): continue
					if camera_3d.global_position.distance_to(other.global_position)>=camera_3d.global_position.distance_to(xf.origin): continue
					var occupied:=Rect2()
					for corner in 8:
						var pixel:=camera_3d.unproject_position(other.global_transform*other.get_aabb().get_endpoint(corner))
						occupied=Rect2(pixel,Vector2.ZERO) if corner==0 else occupied.expand(pixel)
					if occupied.intersects(rects[1]): missing.append("fox head obscured by nearer dynamic body")
				fox={"species":"fox","heading":target[3],"pose":"stand","active_3d":true,"ground_m":ground,"model_y_m":xf.origin.y,
					"rect":[rects[0].position.x,rects[0].position.y,rects[0].size.x,rects[0].size.y],"head_rect":[rects[1].position.x,rects[1].position.y,rects[1].size.x,rects[1].size.y]}
		if not found: missing.append("expected fox instance not drawn")
	var reflective := {}
	if scenario.get("reflective_strips", false):
		var target: Dictionary = main.entities.extra_pedestrians[0]
		var local := MapMath.point(main.entities.origin, float(target.x), float(target.y))
		var layer = layer_3d_view()
		var key := "p|%s|standing_1|1.00||4|0|1|0|0" % Color8(65,125,190).to_html(false)
		if absi(hash(target.id)) % 8 != 4: missing.append("reflective target is not clothing variant 4")
		var found := false
		for pair: Array in ([] if layer == null else layer._car_nodes):
			var node: MeshInstance3D = pair[0]
			if not node.visible or Vector2(node.position.x,node.position.z).distance_to(local)>0.2: continue
			found = true
			if not layer._car_meshes.has(key) or node.mesh != layer._car_meshes[key][0]: missing.append("reflective target mesh has wrong variant/pose/detail/winter state")
			if layer._view.get_camera_3d()!=camera_3d or not layer._world.is_visible_in_tree() or not node.is_visible_in_tree() or node.layers & camera_3d.cull_mask==0:
				missing.append("reflective target 3D view is not actively displayed")
			if node.global_position.y + node.get_aabb().position.y < main.map_layer.deck_height(local,0,false)-0.02: missing.append("reflective target buried below terrain")
			var forward := Vector3(cos(float(target.heading)),0,-sin(float(target.heading)))
			if node.basis.x.dot(forward)<0.999 or forward.dot((camera_3d.global_position-node.global_position).normalized())<0.5: missing.append("reflective target chest does not face camera")
			var rects := []
			for box: AABB in [node.get_aabb(), AABB(Vector3(0.0,1.02,-0.20)*1.02,Vector3(0.21,0.28,0.40)*1.02)]:
				var rect := Rect2()
				for corner in 8:
					var point := node.global_transform*box.get_endpoint(corner)
					if not camera_3d.is_position_in_frustum(point): missing.append("reflective target outside frustum")
					var pixel := camera_3d.unproject_position(point)
					rect=Rect2(pixel,Vector2.ZERO) if corner==0 else rect.expand(pixel)
				rects.append(rect)
			if rects[0].size.y<100 or minf(rects[1].size.x,rects[1].size.y)<15: missing.append("reflective target/chest too small")
			for panel: Rect2 in hud:
				if panel.intersects(rects[0]): missing.append("reflective target under HUD %s / person %s" % [panel,rects[0]])
			for footprint: PackedVector2Array in footprints:
				if Geometry2D.is_point_in_polygon(local,footprint): missing.append("reflective target under building")
			for other_pair: Array in layer._car_nodes:
				var other: MeshInstance3D=other_pair[0]
				if other==node or not other.visible or camera_3d.is_position_behind(other.global_position): continue
				if camera_3d.global_position.distance_to(other.global_position)>=camera_3d.global_position.distance_to(node.global_position): continue
				var occupied:=Rect2()
				for corner in 8:
					var pixel:=camera_3d.unproject_position(other.global_transform*other.get_aabb().get_endpoint(corner))
					occupied=Rect2(pixel,Vector2.ZERO) if corner==0 else occupied.expand(pixel)
				if occupied.intersects(rects[1]): missing.append("reflective chest obscured by nearer dynamic body")
			reflective={"id":target.id,"variant":4,"pose":"standing_1","active_3d":true,"ground_m":main.map_layer.deck_height(local,0,false),"model_y_m":node.global_position.y,
				"person_rect":[rects[0].position.x,rects[0].position.y,rects[0].size.x,rects[0].size.y],"chest_rect":[rects[1].position.x,rects[1].position.y,rects[1].size.x,rects[1].size.y]}
		if not found: missing.append("expected reflective pedestrian not drawn")
	var windscreen := {}
	if scenario.has("windscreen_model") or scenario.has("two_wheeler_model") or scenario.get("city_bus_orientation", false) or scenario.get("coach_roof_vent", false):
		var kind: String = "train_coach" if scenario.get("coach_roof_vent", false) else "city_bus" if scenario.get("city_bus_orientation", false) else scenario.get("windscreen_model", scenario.get("two_wheeler_model", ""))
		var pool: Array = [] if layer_3d_view() == null else layer_3d_view()._model_nodes.get(kind, [])
		var target: Dictionary
		if scenario.get("coach_roof_vent", false):
			var car: Array = main.entities.extra_trains[0]["cars"][0]
			target = {"id":"vqa_coach_vent","x":car[0],"y":car[1],"heading":car[2],"length_m":car[3],"width_m":2.89,"state":"PARKED"}
		else:
			target = main.entities.extra_npcs[0]
		var local := MapMath.point(main.entities.origin, float(target.x), float(target.y))
		var found := false
		for node: Node3D in pool:
			if not node.visible or Vector2(node.position.x,node.position.z).distance_to(local)>0.2: continue
			found = true
			var mesh: MeshInstance3D = node.get_child(0)
			var rect := Rect2()
			for corner in 8:
				var point := mesh.global_transform * mesh.get_aabb().get_endpoint(corner)
				if not camera_3d.is_position_in_frustum(point): missing.append("windscreen target outside camera frustum")
				var pixel := camera_3d.unproject_position(point)
				rect = Rect2(pixel,Vector2.ZERO) if corner==0 else rect.expand(pixel)
			if minf(rect.size.x,rect.size.y)<80: missing.append("windscreen target too small: %s" % rect.size)
			for panel: Rect2 in hud:
				if panel.intersects(rect): missing.append("windscreen target under HUD")
			for footprint: PackedVector2Array in footprints:
				for corner: Vector2 in _corners(float(target.x),float(target.y),float(target.heading),float(target.length_m),float(target.width_m)):
					if Geometry2D.is_point_in_polygon(corner,footprint): missing.append("windscreen target under building")
			var focus_rect := rect
			if scenario.get("coach_roof_vent", false):
				var layer = layer_3d_view()
				if layer._view.get_camera_3d() != camera_3d or not layer._world.is_visible_in_tree() or not mesh.is_visible_in_tree() or mesh.layers & camera_3d.cull_mask == 0:
					missing.append("coach 3D view is not actively displayed")
				if node.global_position.y + mesh.get_aabb().position.y * node.scale.y < main.map_layer.deck_height(local,0,false) - 0.02:
					missing.append("coach buried below terrain")
				var forward := Vector3(cos(float(target.heading)),0,-sin(float(target.heading)))
				if node.basis.x.normalized().dot(forward)<0.999: missing.append("coach heading differs from fixture")
				var vent := AABB(Vector3(-1.275,3.57,-0.637),Vector3(2.55,0.345,1.274))
				var vent_rect := Rect2()
				for corner in 8:
					var point := node.global_transform * vent.get_endpoint(corner)
					if not camera_3d.is_position_in_frustum(point): missing.append("coach vent outside frustum")
					var pixel := camera_3d.unproject_position(point)
					vent_rect = Rect2(pixel,Vector2.ZERO) if corner==0 else vent_rect.expand(pixel)
				if minf(vent_rect.size.x,vent_rect.size.y)<10: missing.append("coach vent too small")
				if camera_3d.global_position.y < (node.global_transform * vent.end).y + 0.5: missing.append("coach roof not visible from above")
				focus_rect = vent_rect
			if scenario.has("two_wheeler_model") or scenario.get("city_bus_orientation", false) or scenario.get("coach_roof_vent", false):
				for pair: Array in layer_3d_view()._car_nodes:
					var other: MeshInstance3D = pair[0]
					if not other.visible or other.global_position.distance_to(node.global_position) < 0.2 or camera_3d.is_position_behind(other.global_position): continue
					if camera_3d.global_position.distance_to(other.global_position) >= camera_3d.global_position.distance_to(node.global_position): continue
					var occupied := Rect2()
					for corner in 8:
						var pixel := camera_3d.unproject_position(other.global_transform * other.get_aabb().get_endpoint(corner))
						occupied = Rect2(pixel, Vector2.ZERO) if corner == 0 else occupied.expand(pixel)
					if occupied.intersects(focus_rect): missing.append("target obscured by a nearer dynamic body")
			if scenario.get("city_bus_orientation", false):
				var forward := Vector3(cos(float(target.heading)), 0, -sin(float(target.heading)))
				if (-node.basis.x.normalized()).dot(forward) < 0.999: missing.append("city bus nose does not match requested heading")
				if int(node.get_meta("lamps",0)) != Buildings3D.LAMPS_ON: missing.append("city bus lamps are not lit")
			if scenario.has("two_wheeler_model") and int(node.get_meta("lamps", 0)) != (Buildings3D.LAMPS_ON if scenario.get("riding", true) else 0):
				missing.append("two-wheeler live lamp state does not match parked/ridden fixture")
			windscreen = {"kind":kind,"id":target.id,"rect":[rect.position.x,rect.position.y,rect.size.x,rect.size.y],"visible":true,"lamps":node.get_meta("lamps",0),"riding":target.state != "PARKED"}
			if scenario.get("coach_roof_vent", false):
				windscreen["vent_rect"] = [focus_rect.position.x,focus_rect.position.y,focus_rect.size.x,focus_rect.size.y]
				windscreen["ground_m"] = main.map_layer.deck_height(local,0,false)
				windscreen["model_origin_m"] = [node.global_position.x,node.global_position.y,node.global_position.z]
				windscreen["camera_3d_m"] = [camera_3d.global_position.x,camera_3d.global_position.y,camera_3d.global_position.z]
				windscreen["active_3d"] = layer_3d_view()._view.get_camera_3d() == camera_3d
		if not found: missing.append("expected windscreen model %s not placed at target" % kind)

	var cozy_fleet_result:={}
	if scenario.get("cozy_fleet",false):
		var fleet:={};var layer=layer_3d_view()
		for target:Dictionary in main.entities.extra_npcs:
			var shape:Array=main.entities.VAN_SHAPE if target.vehicle_type=="van" else main.entities.CAR_SHAPES[absi(hash(target.id))%main.entities.CAR_SHAPES.size()]
			var family:=Buildings3D.car_model_kind(shape,float(target.length_m))
			var kind:=Buildings3D.model_variant(family,"retro|"+str(target.id))
			var local:=MapMath.point(main.entities.origin,float(target.x),float(target.y));var found:=false
			for node:Node3D in ([] if layer==null else layer._model_nodes.get(kind,[])):
				if not node.visible or Vector2(node.position.x,node.position.z).distance_to(local)>0.1:continue
				found=true;var mesh:MeshInstance3D=node.get_child(0);var rect:=Rect2()
				if mesh.mesh!=Buildings3D.merged_model(kind) or not mesh.is_visible_in_tree() or mesh.layers & camera_3d.cull_mask==0:missing.append("Cozy fleet selected source absent/hidden "+kind)
				for corner in 8:
					var point:Vector3=mesh.global_transform*mesh.get_aabb().get_endpoint(corner)
					if not camera_3d.is_position_in_frustum(point):missing.append("Cozy fleet outside frustum "+kind)
					var pixel:=camera_3d.unproject_position(point);rect=Rect2(pixel,Vector2.ZERO) if corner==0 else rect.expand(pixel)
				if minf(rect.size.x,rect.size.y)<25 or maxf(rect.size.x,rect.size.y)<65:missing.append("Cozy fleet too small "+kind+" "+str(rect))
				for panel:Rect2 in hud:
					if panel.intersects(rect):missing.append("Cozy fleet under HUD "+kind)
				var ground_error:=absf(node.position.y-main.map_layer.deck_height(local,0)-Buildings3D.ROAD_M-0.016)
				if ground_error>0.03:missing.append("Cozy fleet wheels not on road "+kind)
				var fleet_lamps:int=Buildings3D.LAMPS_ON|Buildings3D.LAMPS_BRAKE|Buildings3D.LAMPS_LEFT|Buildings3D.LAMPS_RIGHT if scenario.get("cozy_lamps",false) else 0
				if mesh.get_instance_shader_parameter("lamp_bits")!=fleet_lamps:missing.append("Cozy fleet incorrect lamp state "+kind)
				if node.basis.z.normalized().dot(Vector3(cos(float(target.heading)),0,-sin(float(target.heading))))<0.99:missing.append("Cozy fleet heading differs "+kind)
				var triangles:=0
				for surface in mesh.mesh.get_surface_count():triangles+=mesh.mesh.surface_get_array_index_len(surface)/3
				var expected:int=JSON.parse_string(FileAccess.get_file_as_string("res://assets/vehicles/cozy_retro_cars/"+kind+".json")).triangles if kind.begins_with("retro_") else {"saloon":17770,"city_car":17338,"hatchback":19726,"estate":19308,"suv":19882,"pickup":19709,"sports":16856}[kind]
				if triangles!=expected:missing.append("Cozy fleet source triangles missing "+kind)
				fleet[kind]={"triangles":triangles,"materials":mesh.mesh.get_surface_count(),"rect":[rect.position.x,rect.position.y,rect.size.x,rect.size.y],"source":Buildings3D.MODEL_SCENES[kind].resource_path,"ground_error_m":ground_error,"lamp_bits":fleet_lamps}
			if not found:missing.append("Cozy fleet production model absent "+kind)
		if fleet.size()!=scenario.get("retro_families",[0,1,2,3,4,5,6]).size():missing.append("Cozy fleet needs all requested source models")
		cozy_fleet_result=fleet
	var tractor_result:=[]
	if scenario.has("cozy_tractor"):
		var layer=layer_3d_view()
		for target:Dictionary in main.entities.extra_npcs:
			var local:=MapMath.point(main.entities.origin,float(target.x),float(target.y));var found:=false
			for node:Node3D in ([] if layer==null else layer._model_nodes.get("tractor",[])):
				if not node.visible or Vector2(node.position.x,node.position.z).distance_to(local)>.1:continue
				found=true;var mesh:MeshInstance3D=node.get_child(0);var triangles:=0
				for surface in mesh.mesh.get_surface_count():triangles+=mesh.mesh.surface_get_array_index_len(surface)/3
				if triangles!=32784:missing.append("tractor source geometry missing")
				if node.basis.z.normalized().dot(Vector3(cos(float(target.heading)),0,-sin(float(target.heading))))<.99:missing.append("tractor heading differs")
				var rect:=Rect2()
				for corner in 8:
					var point:Vector3=mesh.global_transform*mesh.get_aabb().get_endpoint(corner)
					if not camera_3d.is_position_in_frustum(point):missing.append("tractor outside frustum")
					var pixel:=camera_3d.unproject_position(point);rect=Rect2(pixel,Vector2.ZERO) if corner==0 else rect.expand(pixel)
				if minf(rect.size.x,rect.size.y)<35:missing.append("tractor too small")
				for panel:Rect2 in hud:
					if panel.intersects(rect):missing.append("tractor under HUD")
				var ground_error:=absf(node.position.y-main.map_layer.deck_height(local,0)-Buildings3D.ROAD_M-.016)
				if ground_error>.03:missing.append("tractor not grounded")
				var bits:int=27 if scenario.get("tractor_lamps",false) else 0
				if mesh.get_instance_shader_parameter("lamp_bits")!=bits:missing.append("tractor lamp state differs")
				var attachments:=false;var blade_vertices:=0
				for detail:MeshInstance3D in layer._car_nodes.slice(0,layer._cars_used).reduce(func(a,row): a.append_array(row);return a,[]):
					if detail.visible and Vector2(detail.position.x,detail.position.z).distance_to(local)<.1:
						attachments=true
						for surface in detail.mesh.get_surface_count():
							for vertex:Vector3 in detail.mesh.surface_get_arrays(surface)[Mesh.ARRAY_VERTEX]:
								if vertex.x>2.04:blade_vertices+=1
				if not attachments:missing.append("tractor details absent")
				if bool(scenario.cozy_tractor)!=(blade_vertices>=6*36):missing.append("tractor working blade differs")
				tractor_result.append({"id":target.id,"triangles":triangles,"surfaces":mesh.mesh.get_surface_count(),"ground_error_m":ground_error,"lamps":bits,"plough":scenario.cozy_tractor,"rect":[rect.position.x,rect.position.y,rect.size.x,rect.size.y]})
			if not found:missing.append("tractor source not visible")
		if tractor_result.size()!=2:missing.append("tractor fixture count differs")
	var retro_profile_result:=[]
	if scenario.get("retro_profile",false):
		var models:=[];var layer=layer_3d_view()
		for target:Dictionary in main.entities.extra_npcs:
			var shape:Array=main.entities.VAN_SHAPE if target.vehicle_type=="van" else main.entities.CAR_SHAPES[absi(hash(target.id))%main.entities.CAR_SHAPES.size()]
			var family:=Buildings3D.car_model_kind(shape,float(target.length_m));var kind:=Buildings3D.model_variant(family,"retro|"+str(target.id))
			var local:=MapMath.point(main.entities.origin,float(target.x),float(target.y));var found:=false
			for node:Node3D in ([] if layer==null else layer._model_nodes.get(kind,[])):
				if not node.visible or Vector2(node.position.x,node.position.z).distance_to(local)>.1:continue
				found=true;var mesh:MeshInstance3D=node.get_child(0);var triangles:=0
				for surface in mesh.mesh.get_surface_count():triangles+=mesh.mesh.surface_get_array_index_len(surface)/3
				models.append({"id":target.id,"kind":kind,"triangles":triangles,"source":Buildings3D.MODEL_SCENES[kind].resource_path})
			if not found:missing.append("controlled car workload missing source "+kind)
		if models.size()!=scenario.retro_ids.size():missing.append("controlled car workload population differs")
		retro_profile_result=models
	var needs: Dictionary = scenario.get("requires", {})
	if lamps < int(needs.get("lamps_in_view", 0)):
		missing.append("%d street lamps in view, the scenario needs %d" % [lamps, needs["lamps_in_view"]])
	if _moving(main.entities.shown_state()) < int(needs.get("moving_npcs", 0)):  # traffic running around the walker
		missing.append("%d moving NPC vehicles, the scenario needs %d" % [_moving(main.entities.shown_state()), needs["moving_npcs"]])
	if needs.has("far_npcs"):  # glb-only-vehicles: traffic 66-200 m from the player (the old procedural range)
		var shown: Dictionary = main.entities.shown_state()
		var me := Vector2(float(shown.get("player", {}).get("x", 0.0)), float(shown.get("player", {}).get("y", 0.0)))
		var far := 0
		for n in shown.get("npcs", []):
			var d := Vector2(float(n["x"]), float(n["y"])).distance_to(me)
			far += 1 if d > 66.0 and d < 200.0 else 0
		if far < int(needs["far_npcs"]):
			missing.append("%d NPC vehicles 66-200 m away, the scenario needs %d" % [far, needs["far_npcs"]])
	if buildings < int(needs.get("buildings_in_view", 0)):
		missing.append("%d buildings in view, the scenario needs %d" % [buildings, needs["buildings_in_view"]])
	var layer_3d = main.map_layer.buildings_3d
	if needs.has("map_level"):
		var level := int(needs["map_level"])
		if int(main.entities.shown_state().get("player", {}).get("map_level", 0)) != level or main.map_layer.map_level != level or layer_3d == null or layer_3d.map_level != level:
			missing.append("map level needs %d; player=%d map=%d renderer=%d" % [level,
				int(main.entities.shown_state().get("player", {}).get("map_level", 0)), main.map_layer.map_level,
				layer_3d.map_level if layer_3d != null else 999])
		elif not layer_3d._world.get_children().any(func(node): return (node is MeshInstance3D
			and node.has_meta("chunk_geometry") and int(node.get_meta("map_level", 0)) == level
			and node.is_visible_in_tree() and node.layers & layer_3d._camera.cull_mask != 0)):
			missing.append("no active 3D road geometry for map level %d" % level)
		elif layer_3d._world.get_children().any(func(node): return (node.has_meta("chunk_geometry")
			and int(node.get_meta("map_level", 0)) != level and node.visible)):
			missing.append("another map level's geometry is visible")
		if layer_3d != null:
			var player_at: Vector2 = main.entities.player_position()
			var road_height: float = main.map_layer.deck_height(player_at, level)
			if absf(layer_3d.ground_elevation - road_height) > 0.05:
				missing.append("top camera reference plane differs from authoritative road level")
			if needs.get("player_model_at_level", false):
				var aligned := false
				for pool: Array in layer_3d._model_nodes.values():
					for model: Node3D in pool:
						if model.is_visible_in_tree() and Vector2(model.position.x, model.position.z).distance_to(player_at) < 0.5 and absf(model.position.y - road_height - Buildings3D.ROAD_M - 0.016) < 0.1:
							aligned = true
				if not aligned:
					missing.append("player model is not aligned with its authoritative map-level road")
	for body: String in ["sun", "moon"]:  # sun-moon-in-sky: the disc above the horizon and inside the camera's view
		if needs.get(body + "_in_view", false):
			var alt := Daylight.moon_value(main.entities.shown_state(), body + "_altitude_deg", -90.0)
			var az := Daylight.moon_value(main.entities.shown_state(), body + "_azimuth_deg", 0.0)
			var cam: Camera3D = layer_3d._camera if layer_3d != null else null
			if alt <= 0.0 or cam == null or not cam.is_position_in_frustum(cam.global_position + Daylight.sun_direction(alt, az, -90.0) * minf(1000.0, cam.far * 0.5)):
				missing.append("the %s (alt %.1f, az %.1f) is not in view" % [body, alt, az])
	if needs.get("moon_hidden", false):  # docs/specs/moon-hidden-in-daylight.md: the Moon is up, in view, and not drawn
		var moon_alt := Daylight.moon_value(main.entities.shown_state(), "moon_altitude_deg", -90.0)
		var sky: ShaderMaterial = layer_3d._camera.environment.sky.sky_material if layer_3d != null else null
		if moon_alt <= 0.0 or sky == null or float(sky.get_shader_parameter("moon_visible")) != 0.0:
			missing.append("the Moon (alt %.1f) is not above the horizon and hidden" % moon_alt)
	if layer_3d == null or layer_3d._street_lights.is_empty():
		missing.append("the 3D view's lights are not made yet")
	if layer_3d == null or layer_3d._view != main.get_viewport() or not layer_3d._camera.current:
		missing.append("the client is not in the 3D outdoor view")
	if needs.has("car_models_in_view"):  # GLB vehicles shown by the 3D layer (the player's taxi counts)
		var cars := 0
		if layer_3d != null:
			for kind in layer_3d._model_used:
				cars += int(layer_3d._model_used[kind])
		if cars < int(needs["car_models_in_view"]):
			missing.append("%d 3D car models in view, the scenario needs %d" % [cars, needs["car_models_in_view"]])
	if needs.has("train_models_in_view"):
		var trains: int = 0 if layer_3d == null else int(layer_3d._model_used.get("train_locomotive", 0)) + int(layer_3d._model_used.get("train_coach", 0))
		if trains < int(needs["train_models_in_view"]):
			missing.append("%d train models in view, the scenario needs %d" % [trains, needs["train_models_in_view"]])
	if needs.has("far_car_models_ahead"):  # glb-only-vehicles AC 4: GLB vehicles over 66 m ahead of the windshield, within 30 deg of its heading
		var ahead := 0
		if layer_3d != null:
			var eye: Vector2 = layer_3d.windshield_at
			var forward := Vector2(cos(layer_3d.windshield_heading), -sin(layer_3d.windshield_heading))
			for kind in layer_3d._model_nodes:
				for i in int(layer_3d._model_used.get(kind, 0)):
					var p: Vector3 = layer_3d._model_nodes[kind][i].position
					var off := Vector2(p.x, p.z) - eye
					ahead += 1 if off.length() > 66.0 and absf(forward.angle_to(off)) < deg_to_rad(30.0) else 0
		_counts["far_car_models_ahead"] = ahead
		if ahead < int(needs["far_car_models_ahead"]):
			var models := []
			if layer_3d != null:
				for kind in layer_3d._model_nodes:
					for i in int(layer_3d._model_used.get(kind, 0)):
						var p: Vector3 = layer_3d._model_nodes[kind][i].position
						models.append("%s %s" % [kind, (Vector2(p.x, p.z) - layer_3d.windshield_at).round()])
			missing.append("%d GLB vehicles over 66 m ahead, the scenario needs %d (heading %.2f, models %s)" % [ahead, needs["far_car_models_ahead"],
				0.0 if layer_3d == null else layer_3d.windshield_heading, models])
	if needs.has("roadworks_outside_start_box"):
		var outside := _roadworks_outside_start_box()
		if outside < int(needs["roadworks_outside_start_box"]):
			missing.append("%d roadworks loaded outside the start box, the scenario needs %d" % [outside, needs["roadworks_outside_start_box"]])
	var campers := []
	if needs.has("camper_pitch_in_view"):
		campers = _campers_in_view()
		if campers.size() < int(needs["camper_pitch_in_view"]):
			missing.append("%d camper pitches in view, the scenario needs %d" % [campers.size(), needs["camper_pitch_in_view"]])
		for c: Array in campers:
			if absf(c[1] / c[0] - 1.0) > 0.1:
				missing.append("camper drawn %.2f m, its row %.2f m (over 10 %%)" % [c[1], c[0]])
	if scenario.has("street_target") or scenario.has("bollard_target"):missing.append_array(_urban_readiness(camera_3d,hud))
	if scenario.get("nature_glb", false): missing.append_array(_nature_readiness(camera_3d,hud))
	_counts = {"lamps_in_view": lamps, "buildings_in_view": buildings, "chunks": main.map_layer.chunk_count(), "scenery_in_view": seen}
	if scenario.has("rail_bridge_train"):
		missing.append_array(_rail_bridge_readiness())
	if scenario.get("street_profile",false):
		_counts["street_lamp_build_ms"]=_street_build_sections
		_counts["street_lamps_loaded"]=main.map_layer._chunks.values().reduce(func(total,chunk):return total+chunk.street_lights.size()-chunk._broken.size(),0)
	if not _urban_seen.is_empty():_counts["urban_street"]=_urban_seen
	if not _nature_seen.is_empty(): _counts["cozy_nature"] = _nature_seen
	if not reflective.is_empty(): _counts["reflective_strips"] = reflective
	if not fox.is_empty(): _counts["fox"] = fox
	if not felled.is_empty(): _counts["felled_tree"] = felled
	if not tower.is_empty(): _counts["power_tower"] = tower
	if not coaster.is_empty(): _counts["ferris_wheel" if scenario.has("ferris_supports") else "swing_carousel" if scenario.has("swing_supports") else "carousel" if scenario.has("carousel_supports") else "coaster"] = coaster
	if not swing_glb.is_empty(): _counts["swing_glb"] = swing_glb
	if not slide_glb.is_empty(): _counts["slide_glb"] = slide_glb
	if not spring_rider_glb.is_empty(): _counts["spring_rider_glb"] = spring_rider_glb
	if not climbing_frame_glb.is_empty(): _counts["climbing_frame_glb"] = climbing_frame_glb
	if not seesaw_glb.is_empty(): _counts["seesaw_glb"] = seesaw_glb
	if not carousel_glb.is_empty(): _counts["carousel_glb"] = carousel_glb
	if not swing_ride_glb.is_empty(): _counts["swing_ride_glb"] = swing_ride_glb
	if not ferris_wheel_glb.is_empty(): _counts["ferris_wheel_glb"] = ferris_wheel_glb
	if not outdoor_glb.is_empty(): _counts["outdoor_glb"] = outdoor_glb
	if not shelter_control.is_empty(): _counts["bus_stop_bench_control"] = shelter_control
	if not shelter_glb.is_empty(): _counts["bus_stop_shelter_glb"] = shelter_glb
	if not camping_glb.is_empty(): _counts["camping_glb"] = camping_glb
	if not crossbuck.is_empty(): _counts["crossbuck"] = crossbuck
	if not camp_pair.is_empty(): _counts["picnic_table" if scenario.has("picnic_table_target") else "bicycle_parking" if scenario.has("bicycle_parking_target") else "tent" if scenario.has("tent_target") else "caravan_with_car"] = camp_pair
	if not cozy_fleet_result.is_empty(): _counts["cozy_cars_fleet"]=cozy_fleet_result
	if not tractor_result.is_empty(): _counts["cozy_tractor"]=tractor_result
	if not retro_profile_result.is_empty(): _counts["retro_profile_models"]=retro_profile_result
	if not windscreen.is_empty():
		_counts["coach_vent" if scenario.get("coach_roof_vent", false) else "city_bus" if scenario.get("city_bus_orientation", false) else "two_wheeler" if scenario.has("two_wheeler_model") else "windscreen"] = windscreen
	if not campers.is_empty():
		_counts["campers"] = campers  # each: [row length m, drawn body m]
	if scenario.has("pitches"):
		_counts["pitches"] = _pitch_fits()
		for fit: Array in _counts["pitches"]:
			if fit[1] == "" or fit[2] > fit[3]:
				missing.append("pitch %s: %s reaches %.2f m, outline %.1f m" % [fit[0], fit[1] if fit[1] != "" else "nothing", fit[2], fit[3]])
	if not boxes.is_empty():
		_counts["lineup"] = _lineup_seen  # each row: visible, not in view or under the HUD
	return missing


const MapChunkScript := preload("res://map_chunk.gd")
var _lineup_seen := {}


## A body's four ground corners in the view's coordinates (server x, y; heading counter-clockwise from east).
func _corners(x: float, y: float, heading: float, length: float, width: float) -> PackedVector2Array:
	var c := Vector2(x - main.entities.origin.x, -(y - main.entities.origin.y))
	var f := Vector2(cos(heading), -sin(heading)) * length * 0.5
	var r := Vector2(-f.y, f.x).normalized() * width * 0.5
	return PackedVector2Array([c + f + r, c + f - r, c - f - r, c - f + r])


## Audit-only spatial buckets keep large camping chunks from blocking readiness on every vertex pair.
func _camp_pair_matches(faces:PackedVector3Array,wanted:PackedVector3Array)->bool:
	var cells:={}
	for v:Vector3 in faces:
		var cell:=Vector3i((v*1000.0).floor())
		if not cells.has(cell):cells[cell]=[]
		cells[cell].append(v)
	for v:Vector3 in wanted:
		var cell:=Vector3i((v*1000.0).floor());var found:=false
		for x in range(-1,2):
			for y in range(-1,2):
				for z in range(-1,2):
					for other:Vector3 in cells.get(cell+Vector3i(x,y,z),[]):
						if other.distance_squared_to(v)<0.000001:found=true
		if not found:return false
	return not wanted.is_empty()


func layer_3d_view():
	return main.map_layer.buildings_3d


## The coach fixture follows the production train renderer at two positions on
## the real Oulu bridge; map and train visibility remain readiness requirements.
func _rail_bridge_readiness() -> Array:
	var missing := []
	var fixture: Dictionary = scenario.rail_bridge_train
	var join := MapMath.point(main.entities.origin, fixture.join[0], fixture.join[1])
	var along := Vector2(cos(fixture.positions[0][2]), -sin(fixture.positions[0][2]))
	var before: float = main.map_layer.rail_height(join - along * 0.1)
	var after: float = main.map_layer.rail_height(join + along * 0.1)
	if absf(before - after) > 0.05:
		missing.append("bridge/ground support has a height step %.3f -> %.3f at %s" % [before, after, join])
	var train: Array = main.entities.extra_trains[0].cars[0]
	var at := MapMath.point(main.entities.origin, train[0], train[1])
	var camera: Camera3D = layer_3d_view()._view.get_camera_3d()
	var centre := Buildings3D.to_3d(at, main.map_layer.rail_height(at) + 1.6)
	if not camera.is_position_in_frustum(centre):
		missing.append("bridge coach is outside the camera")
	var pixel := camera.unproject_position(centre)
	var end := camera.unproject_position(centre + Vector3(cos(train[2]), 0, -sin(train[2])) * float(train[3]) * 0.5)
	if pixel.distance_to(end) * 2.0 < 60.0:
		missing.append("bridge coach is too small to inspect")
	var support: float = main.map_layer.rail_height(join + along * 30.0)
	if support < 1.0:
		missing.append("real elevated rail deck is not loaded")
	if absf(float(main.entities.last_pitch.get("train", 0.0))) > 0.25:
		missing.append("bridge coach has excessive pitch")
	_counts["rail_bridge"] = {"coach": train.duplicate(), "height": main.map_layer.rail_height(at), "pitch": main.entities.last_pitch.get("train", 0.0), "projected_length_px": pixel.distance_to(end) * 2.0}
	return missing
var _counts := {}
var _rail_bridge_snapshots := []


const PeopleStateBuffer := preload("res://state_buffer.gd")
var _people_meshes := {}
var _people_snapshots := []
var _player_gait_geometry := {}
var _player_gait_trace := []


## Read back actual local shoe vertices, independent of allocated mesh identity.
func _foot_configuration(mesh: Mesh) -> Array:
	var arrays := mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var parts: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
	var out := []
	for side: float in [-1.0, 1.0]:
		var bounds := AABB()
		var first := true
		for i in verts.size():
			if int(parts[i].x) != 4 or verts[i].z * side <= 0.0: continue
			bounds = AABB(verts[i], Vector3.ZERO) if first else bounds.expand(verts[i])
			first = false
		out.append([snappedf(bounds.get_center().x, 0.001), snappedf(bounds.position.y, 0.001)])
	return out


func _people_readiness() -> Array:
	var missing := []
	var layer = layer_3d_view()
	if layer == null or main.entities._frame.is_empty(): return ["person renderer not ready"]
	var camera: Camera3D = layer._view.get_camera_3d()
	var frame: Dictionary = main.entities._frame
	var targets := []
	if scenario.get("requires", {}).get("player_body", false):
		if not frame["a"].get("on_foot", false): return ["player has not left the taxi"]
		var walker: Dictionary = frame["a"].get("player_pedestrian", {})
		var point := PeopleStateBuffer.blend(walker, frame["b"].get("player_pedestrian", walker), frame["t"], main.entities.origin)
		targets.append(["player", Vector2(point.x, point.y), int(walker.get("layer", 0))])
	for row in scenario.get("animals", []):
		if row[0] == "walker": targets.append(["walker", MapMath.point(main.entities.origin, row[1], row[2]), 0])
	var records := []
	for target in targets:
		var found := false
		var rejected := "no submitted body"
		for row in layer._car_nodes.slice(0, layer._cars_used):
			var node: MeshInstance3D = row[0]
			if Vector2(node.position.x, node.position.z).distance_to(target[1]) > 0.1: continue
			if node.material_override != Buildings3D._shared["organic"] or node.mesh == null or node.mesh.get_surface_count() == 0: continue
			rejected = "body hidden by visibility or camera layer"
			if not node.is_visible_in_tree() or node.layers & camera.cull_mask == 0: continue
			var expected_y: float = main.map_layer.deck_height(target[1], target[2]) + Buildings3D.ROAD_M + 0.016
			rejected = "body height %.3f, expected road surface %.3f" % [node.position.y, expected_y]
			if absf(node.position.y - expected_y) > 0.1: continue
			var centre: Vector3 = node.global_transform * node.mesh.get_aabb().get_center()
			rejected = "body outside camera frustum"
			if not camera.is_position_in_frustum(centre): continue
			var mesh_id := node.mesh.get_instance_id()
			_people_meshes[mesh_id] = true
			var feet := _foot_configuration(node.mesh)
			if target[0] == "player" and scenario.get("requires", {}).get("player_gait", false):
				var walker: Dictionary = frame["a"].player_pedestrian
				var pose: String = main.entities.person_pose(main.entities.player_walker(walker), main.entities._clock)
				var trace := {"speed": walker.get("speed", 0.0), "pose": pose, "feet": feet, "position": [node.position.x, node.position.z]}
				_player_gait_geometry[str(feet)] = true
				if _player_gait_trace.is_empty() or _player_gait_trace[-1].pose != pose:
					_player_gait_trace.append(trace)
					if _player_gait_trace.size() > 24: _player_gait_trace.pop_front()
				if float(walker.get("speed", 0.0)) < 0.2: missing.append("player gait requires moving authoritative speed")
				if _player_gait_geometry.size() < 4: missing.append("player feet have not advanced through four configurations")
			records.append({"feet": feet, "kind": target[0], "mesh": mesh_id, "position": [node.position.x, node.position.y, node.position.z], "pixel": [camera.unproject_position(centre).x, camera.unproject_position(centre).y]})
			found = true
			break
		if not found: missing.append("%s has no nonempty visible person mesh at its current position and layer: %s" % [target[0], rejected])
	_counts["people"] = {"deferred_builds": Buildings3D.defer_builds, "drawn": records, "distinct_gait_meshes": _people_meshes.size(), "captures": _people_snapshots, "player_gait_trace": _player_gait_trace, "foot_configurations": _player_gait_geometry.size()}
	if not Buildings3D.defer_builds: missing.append("person regression must use asynchronous builds")
	return missing


func _finish() -> void:
	set_process(false)
	if scenario.get("indoor_hint", {}).has("furniture_kinds"):
		await _capture_furniture_views()
	if scenario.get("snow_visibility", false): _snow_snapshots.append(_snow_result())
	if scenario.has("indoor_hint"):
		_indoor_snapshot = _indoor_hint_result()
	if scenario.has("hud_fixture"):
		_hud_snapshot = _hud_result()  # keep capture-time state while the server debug request awaits
	var air_at_shot: float = main.entities.air_height
	set_process(false)  # awaits below: finish once
	var path := out_dir.path_join("screenshot.png")
	main.get_viewport().get_texture().get_image().save_png(path)
	if scenario.has("rail_bridge_train"):
		_rail_bridge_snapshots.append(_counts.get("rail_bridge", {}).duplicate(true))
	if scenario.get("async_people", false):
		_people_snapshots.append(_counts.get("people", {}).get("drawn", []).duplicate(true))
		for ped in main.entities.extra_pedestrians:
			if str(ped["id"]).begins_with("walker_"): ped["animation_time"] = _elapsed + float(scenario.get("second_shot_s", 0.17))
	if scenario.has("second_shot_s"):  # motion check: the view a moment later, orbited by "second_shot_orbit_deg" (z-fighting is stable in a fixed view)
		if scenario.has("rail_bridge_train"):
			main.entities.extra_trains[0].cars = [scenario.rail_bridge_train.positions[1]]
		if scenario.has("second_shot_orbit_deg"):
			main.camera_modes.look(Vector2(-deg_to_rad(float(scenario["second_shot_orbit_deg"])), 0.0), 1.0)
		await main.get_tree().create_timer(float(scenario["second_shot_s"])).timeout
		var second_missing := check()
		_measure_failures.append_array(second_missing)
		if scenario.has("rail_bridge_train"):
			_rail_bridge_snapshots.append(_counts.get("rail_bridge", {}).duplicate(true))
			_counts["rail_bridge"]["captures"] = _rail_bridge_snapshots
		if scenario.get("snow_visibility", false): _snow_snapshots.append(_snow_result())
		if scenario.get("async_people", false):
			_people_snapshots.append(_counts.get("people", {}).get("drawn", []).duplicate(true))
			if _people_snapshots[0].map(func(p): return p.mesh) == _people_snapshots[1].map(func(p): return p.mesh):
				_measure_failures.append("person meshes did not change between gait captures")
			if scenario.get("requires", {}).get("player_gait", false) and not (_people_snapshots[0].is_empty() or _people_snapshots[1].is_empty()):
				var first: Dictionary = _people_snapshots[0][0]
				var second: Dictionary = _people_snapshots[1][0]
				if first.feet == second.feet: _measure_failures.append("player foot geometry did not change between captures")
				if Vector3(first.position[0], 0, first.position[2]).distance_to(Vector3(second.position[0], 0, second.position[2])) < 0.1:
					_measure_failures.append("player moved less than 0.1 m between gait captures")
		if second_missing.is_empty():
			main.get_viewport().get_texture().get_image().save_png(out_dir.path_join("screenshot_2.png"))
	var rejections := await _spawn_rejections()
	var perf := preload("res://perf.gd")
	var sections := {}
	for name in ["render_3d_gpu", "render_3d_cpu", "render_gpu", "render_cpu",
			"precipitation_3d", "chunk_add", "chunk_prepare_main", "chunk_layers", "chunk_ground_dict", "chunk_lamps_3d", "chunk_lamps_main", "chunk_wildlife", "chunk_meshes_main", "chunk_mesh_surface", "chunk_mesh_steps", "chunk_road_snow", "chunk_build_worker", "chunk_buildings_build", "chunk_unload"]:
		if perf.sections.has(name):
			var s: Array = perf.sections[name]
			sections[name] = {"avg_ms": s[1] / 1000.0 / maxi(1, s[0]), "max_ms": s[2] / 1000.0}
	sections["long_frames"] = _long_frames
	sections["state_timeline"] = _state_timeline_summary(main.entities.buffer)
	var air_frames: int = perf.counters.get("airborne_frames", 0)
	if air_frames < int(scenario.get("requires", {}).get("airborne_frames", 0)):
		_measure_failures.append("airborne_frames %d, the scenario needs %d" % [air_frames, scenario["requires"]["airborne_frames"]])
	if scenario.get("capture_apex", false) and air_at_shot < 0.9 * _air_peak:
		_measure_failures.append("the shot is not at the apex: the car was %.3f m above the road, the arc peaked at %.3f m" % [air_at_shot, _air_peak])
	if float(scenario.get("capture_airborne_m", 0.0)) > air_at_shot and not scenario.get("capture_apex", false):
		_measure_failures.append("no shot taken in the air: the car was %.2f m above the road, the scenario needs %.2f m" % [air_at_shot, scenario["capture_airborne_m"]])
	var ok := _measure_failures.is_empty()
	var traffic := {"npcs_max": _npc_max, "moving_min": _npc_min_moving if _npc_min_moving < (1 << 30) else 0, "speed_max": _speed_max, "spawn_rejections": rejections}
	var lamps := {}
	for key in ["lamp_reassigned", "lamp_moved_lit", "lamp_lights_max", "lamps_offered_max"]:
		lamps[key] = perf.counters.get(key, 0)
	_write({"status": "passed" if ok else "failed", "screenshot": path, "frames": perf.summary(_frames), "render": sections, "lamps": lamps, "airborne_frames": perf.counters.get("airborne_frames", 0), "traffic": traffic,
		"snow_visibility": _snow_snapshots, "errors": [] if ok else ["conditions lost while measuring"] + _measure_failures})
	main.request_quit(0 if ok else 1)


## Planned transit cars dropped per reason this drive, from the server's debug JSON;
## prints one `spawn_rejections:` line.
func _spawn_rejections() -> Dictionary:
	var path := ProjectSettings.globalize_path(out_dir.path_join("server_debug.json"))
	DirAccess.remove_absolute(path)
	if not main.sim.send_debug_snapshot(path):
		return {}
	for i in 300:  # bounded: about 5 s at 60 fps
		await main.get_tree().process_frame
		if FileAccess.file_exists(path):
			var data = JSON.parse_string(FileAccess.get_file_as_string(path))
			if typeof(data) != TYPE_DICTIONARY:
				continue  # still being written
			var reasons: Dictionary = data.get("npc_population", {}).get("diagnostics", {}).get("spawn", {}).get("discard_reasons", {})
			var parts := []
			for reason in reasons:
				if reason != "total" and reason != "share":
					parts.append("%s=%d (%.0f%%)" % [reason, reasons[reason], 100.0 * float(reasons.get("share", {}).get(reason, 0.0))])
			print("spawn_rejections: ", " ".join(parts))
			return reasons
	return {}


## Moving NPC cars in the shown state (the drive's traffic check).
const APPROACH_M := 3.5  # walk.back "vehicle": arrived this near the parked car's centre


## An NPC vehicle stands within 1 m of `at` (server axes).
static func _npc_at(state: Dictionary, at: Vector2) -> bool:
	return state.get("npcs", []).any(func(npc): return Vector2(float(npc.get("x", INF)), float(npc.get("y", INF))).distance_to(at) < 1.0)


func _moving(shown: Dictionary) -> int:
	var count := 0
	for npc in shown.get("npcs", []):
		if absf(float(npc.get("speed", 0.0))) > 0.5:
			count += 1
	return count


## The 3D forest's cost (docs/specs/forests-fps-3d.md section 7): tree instances
## loaded (near detail and far LOD batches), the frame's draw calls and objects,
## memory, the 3D pass's render times and the chunks' forest CPU times.
func _forest_stats() -> Dictionary:
	var near := 0
	var far := 0
	var kit := 0
	var kit_max := 0
	var place := []
	var build := []
	for chunk in main.map_layer._chunks.values():
		var forest = chunk._dynamic_3d.get("forest")
		if forest == null or not is_instance_valid(forest):
			continue
		place.append(chunk.forest_ms[0])
		build.append(chunk.forest_ms[1])
		var chunk_kit := 0
		for batch: MultiMeshInstance3D in forest.get_children():
			if batch.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY: continue
			if batch.has_meta("nature_kind"): chunk_kit += batch.multimesh.instance_count
			if batch.visibility_range_begin > 0.0:
				far += batch.multimesh.instance_count
			elif batch.multimesh.mesh != Buildings3D._tree_mesh("trunk"):
				near += batch.multimesh.instance_count
		kit += chunk_kit
		kit_max = maxi(kit_max,chunk_kit)
	var view_3d: RID = Buildings3D.current._view.get_viewport_rid() if Buildings3D.current != null else RID()
	return {"glb_trees_loaded":kit,"max_glb_trees_per_chunk":kit_max,"trees_loaded": near, "far_lod_crowns_loaded": far, "forest_chunks": place.size(),
		"place_ms_max": place.max() if place else 0.0, "build_ms_max": build.max() if build else 0.0,
		"build_ms_total": build.reduce(func(a, b): return a + b, 0.0),
		"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		"objects": Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
		"primitives": Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME),
		"static_memory_mb": Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0,
		"video_memory_mb": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
		"render_3d_cpu_ms": RenderingServer.viewport_get_measured_render_time_cpu(view_3d) if view_3d.is_valid() else null,
		"render_3d_gpu_ms": RenderingServer.viewport_get_measured_render_time_gpu(view_3d) if view_3d.is_valid() else null}


## Third-person: the camera's step per frame against the taxi's, and its yaw step.
func _track_chase() -> void:
	var layer = main.map_layer.buildings_3d
	var body: Dictionary = main.entities.player_body()
	if layer == null or not layer.chase_on or body.is_empty() or layer._eye_blend < 1.0:  # not during a 1/3 glide
		_chase_on_frames = 0
		return
	_chase_on_frames += 1  # the switching frame still reads the previous camera: compared from the third on
	var cam: Transform3D = layer._camera.global_transform
	var yaw := atan2(-cam.basis.z.x, -cam.basis.z.z)
	var at: Vector2 = body["position"]
	var taxi := Vector3(at.x, main.map_layer.deck_height(at, int(body["layer"])), at.y)  # with its ground: DEM chunks arriving lift both
	if _chase_on_frames >= 3:
		var excess: float = cam.origin.distance_to(_chase_last[0]) - taxi.distance_to(_chase_last[1])
		if excess > _chase["max_excess_step_m"]:
			_chase["max_excess_step_m"] = excess
			_chase["worst_at_s"] = _elapsed
		_chase["max_yaw_step_rad"] = maxf(_chase["max_yaw_step_rad"], absf(angle_difference(_chase_last[2], yaw)))
		_chase["frames"] += 1
	_chase_last = [cam.origin, taxi, yaw]


func _write(result: Dictionary) -> void:
	var state: Dictionary = main.entities.shown_state()
	var player: Dictionary = state.get("player", {})
	result.merge({"scenario": scenario.get("id", ""), "commit": scenario.get("commit", ""),
		"timestamp": Time.get_datetime_string_from_system(true) + "Z",
		"renderer": "%s on %s" % [RenderingServer.get_current_rendering_method(), RenderingServer.get_video_adapter_name()],
		"driver": RenderingServer.get_current_rendering_driver_name(), "platform": OS.get_name(),
		"resolution": [main.get_viewport().get_visible_rect().size.x, main.get_viewport().get_visible_rect().size.y],
		"game_time": [state.get("calendar", {}).get("date", "") if typeof(state.get("calendar")) == TYPE_DICTIONARY else "", state.get("game_time_seconds", null)],
		"weather": state.get("weather", {}).duplicate(), "vehicle": {"x": player.get("x"), "y": player.get("y"), "heading": player.get("heading")},
		"walker": state.get("player_pedestrian", {}).duplicate() if state.get("on_foot", false) else {},
		"camera": {"zoom": main.camera.zoom.x, "position": [main.camera.position.x, main.camera.position.y]},
		"scene": _counts, "elapsed_s": _elapsed, "chase": _chase, "route_3d_visible": main.map_layer.buildings_3d != null and main.map_layer.buildings_3d.route_3d.visible, "forest": _forest_stats(),
		"lake_ice": {"cm": state.get("calendar", {}).get("lake_ice_cm") if typeof(state.get("calendar")) == TYPE_DICTIONARY else null,
			"holds": state.get("calendar", {}).get("lake_ice_holds") if typeof(state.get("calendar")) == TYPE_DICTIONARY else null}})
	if scenario.get("isolated_settings", false):
		result["verification_user_data_dir"] = OS.get_user_data_dir()
	if scenario.has("home_entry"):
		result["home_entry"] = _home_entry_evidence
		result["home_entry_cycles"] = _home_entry_cycles
	if scenario.has("indoor_hint"):
		result["indoor_hint"] = _indoor_snapshot
		result["indoor_furniture_views"] = _indoor_furniture_views
	if scenario.has("hud_fixture"):
		result["hud"] = _hud_snapshot
	result["weather"].erase("plowed_paths")
	if scenario.get("lineup", false) is bool and scenario.get("lineup", false):  # each lineup vehicle's close-range model
		result["lineup_models"] = main.entities.extra_npcs.map(func(n: Dictionary) -> Array:
			return [n["id"], n["vehicle_type"], Buildings3D.model_variant(n["vehicle_type"], n["id"])])
	var file := FileAccess.open(out_dir.path_join("result.json"), FileAccess.WRITE)
	file.store_string(JSON.stringify(result, "  "))
	file.close()
	print("VISUAL_TEST ", JSON.stringify({"scenario": result["scenario"], "status": result["status"], "errors": result.get("errors", [])}))


## Roadworks in the view whose midpoint is outside the start --bbox
## (start_box_center, default the pose, +- box_km/2): works the map
## extension added, not the opening load.
func _roadworks_outside_start_box() -> int:
	var centre: Array = scenario.get("start_box_center", scenario["pose"])
	var half := float(scenario.get("box_km", 2.0)) * 500.0
	var view: Rect2 = main.camera.view_rect(main.get_viewport().get_visible_rect().size)
	var count := 0
	for chunk in main.map_layer._chunks.values():
		for work in chunk._data.get("roadworks", []):
			var mx := (float(work["start"][0]) + float(work["end"][0])) / 2.0
			var my := (float(work["start"][1]) + float(work["end"][1])) / 2.0
			var outside := absf(mx - float(centre[0])) > half or absf(my - float(centre[1])) > half
			if outside and view.has_point(Vector2(mx - main.entities.origin.x, -(my - main.entities.origin.y))):
				count += 1
	return count


## Camper rows in the view: [row length, body length the draw path recorded (map_chunk drawn_campers)].
func _campers_in_view() -> Array:
	var view: Rect2 = main.camera.view_rect(main.get_viewport().get_visible_rect().size)
	var found := []
	for chunk in main.map_layer._chunks.values():
		for o in chunk._data.get("scenery_objects", []):
			if o[2] == "camper_van" and view.has_point(Vector2(float(o[0]) - main.entities.origin.x, -(float(o[1]) - main.entities.origin.y))):
				var length := float(o[4]) if o.size() > 4 else 0.0
				found.append([length, chunk.drawn_campers.get(MapMath.point(chunk._origin, o[0], o[1]), 0.0)])  # 0: not drawn
	return found


## Each scenario pitch [x, y, r] (a point pitch: campsites.py's 5 m envelope) and the camping
## row on it: [pitch, kind or "", farthest footprint corner from the pitch centre m, r].
func _pitch_fits() -> Array:
	const SIZES := {"tent": [3.2, 2.4], "camper_van": [6.2, 2.5], "caravan": [6.2, 2.5], "caravan_with_car": [9.4, 2.5]}  # campsites.py CAMPING_SIZES
	var fits := []
	for pitch: Array in scenario["pitches"]:
		var fit := [pitch, "", 0.0, float(pitch[2])]
		for chunk in main.map_layer._chunks.values():
			for o in chunk._data.get("scenery_objects", []):
				if SIZES.has(o[2]) and Vector2(float(o[0]), float(o[1])).distance_to(Vector2(pitch[0], pitch[1])) < 0.5:
					var length: float = float(o[4]) if o.size() > 4 else SIZES[o[2]][0]
					var centre := MapMath.point(main.entities.origin, pitch[0], pitch[1])
					fit[1] = o[2]
					for corner in _corners(float(o[0]), float(o[1]), float(o[3]), length, SIZES[o[2]][1]):
						fit[2] = maxf(fit[2], corner.distance_to(centre))
		fits.append(fit)
	return fits


## Totals for long-frame attribution: main_process and chunk Perf usec, and
## render pipelines compiled (a first-time shader variant stalls the frame).
func _work_totals() -> Array:
	var perf := preload("res://perf.gd")
	var chunk := 0
	for name in ["chunk_add", "chunk_unload", "chunk_mesh_surface", "chunk_meshes_main", "chunk_lamps_main"]:  # top level only: no nesting
		chunk += perf.sections.get(name, [0, 0, 0])[1]
	var pipelines := 0
	for monitor in [Performance.PIPELINE_COMPILATIONS_CANVAS, Performance.PIPELINE_COMPILATIONS_MESH, Performance.PIPELINE_COMPILATIONS_SURFACE,
			Performance.PIPELINE_COMPILATIONS_DRAW, Performance.PIPELINE_COMPILATIONS_SPECIALIZATION]:
		pipelines += int(Performance.get_monitor(monitor))
	return [perf.sections.get("main_process", [0, 0, 0])[1], chunk, pipelines]


## M7: the states' arrival gaps beside their server-time gaps (a long arrival gap with a
## normal server gap is transport or a client stall; both long is the server's tick), and
## whether each long gap fell within 1 s of a tile event (the server's map_loading changing).
func _state_timeline_summary(buffer) -> Dictionary:
	var rows: Array = buffer.timeline
	buffer.record_timeline = false
	if rows.size() < 2:
		return {}
	var arrival := PackedFloat32Array()
	var server := PackedFloat32Array()
	var events := PackedFloat32Array()  # local times the map_loading status changed
	for i in range(1, rows.size()):
		arrival.append((rows[i][0] - rows[i - 1][0]) * 1000.0)
		server.append((rows[i][1] - rows[i - 1][1]) * 1000.0)
		if rows[i][3] != rows[i - 1][3]:
			events.append(rows[i][0])
	var long_gaps: Array = []
	for i in arrival.size():
		if arrival[i] > 66.7:
			var at: float = rows[i + 1][0]
			var near := false
			for t in events:
				if absf(t - at) <= 1.0:
					near = true
			long_gaps.append({"t_s": at - rows[0][0], "arrival_ms": arrival[i], "server_ms": server[i], "near_tile_event": near,
				"map_loading": rows[i + 1][3]})
	var sorted_arrival := arrival.duplicate()
	sorted_arrival.sort()
	var pct := func(p: float) -> float: return sorted_arrival[clampi(int(ceil(p * sorted_arrival.size())) - 1, 0, sorted_arrival.size() - 1)]
	var server_max := 0.0
	for g in server:
		server_max = maxf(server_max, g)
	return {"states": rows.size(), "arrival_p50_ms": pct.call(0.5), "arrival_p95_ms": pct.call(0.95), "arrival_p99_ms": pct.call(0.99),
		"arrival_max_ms": sorted_arrival[-1], "arrival_over_66ms": long_gaps.size(), "server_gap_max_ms": server_max,
		"tile_events": events.size(), "long_gaps_near_tile_events": long_gaps.filter(func(g): return g["near_tile_event"]).size(),
		"long_gaps": long_gaps.slice(0, 40), "underruns": buffer.underruns, "underrun_episodes": buffer.underrun_episodes,
		"render_backsteps": buffer.render_backsteps, "clock_snaps": buffer.clock_snaps}


func _check_bus_stop_control(camera: Camera3D, screen: Vector2, hud: Array, missing: Array) -> Dictionary:
	if camera == null: return {}
	for chunk in main.map_layer._chunks.values():
		for stop: Dictionary in chunk._data.get("bus_stops", []):
			if stop.get("bench") != scenario.bus_stop_bench_path: continue
			if stop.get("shelter") != null: missing.append("bench-only stop unexpectedly has shelter")
			if chunk._building_task >= 0: missing.append("bench control chunk building"); return {}
			var footprint := PackedVector2Array()
			for point: Array in stop.bench: footprint.append(MapMath.point(chunk._origin,point[0],point[1]))
			var expected := Buildings3D.build([],[],Vector2.ZERO,[],[],{"rect":chunk._bounds_rect,"ground_heights":chunk.ground_heights,"shelters":[[footprint,"bench"]]})
			for mesh: MeshInstance3D in chunk.meshes_3d:
				if mesh.mesh == null or not _swing_faces_present(mesh.mesh.get_faces(),expected.deck): continue
				if not mesh.is_visible_in_tree() or mesh.layers & camera.cull_mask == 0: missing.append("bench batch not visible")
				var rect := Rect2()
				for i in expected.deck.size():
					var point: Vector3 = mesh.global_transform*expected.deck[i]
					if not camera.is_position_in_frustum(point): missing.append("bench outside view"); break
					var pixel: Vector2 = camera.unproject_position(point)
					rect = Rect2(pixel,Vector2.ZERO) if i == 0 else rect.expand(pixel)
				if rect.size.x < 50 or rect.size.y < 15 or not Rect2(Vector2.ZERO,screen).encloses(rect): missing.append("bench control too small or offscreen")
				for panel: Rect2 in hud:
					if panel.intersects(rect): missing.append("bench control under HUD")
				return {"mapped_bench_only":true,"matched_vertices":expected.deck.size(),"rect":[rect.position.x,rect.position.y,rect.size.x,rect.size.y]}
			missing.append("existing bench control geometry absent"); return {}
	missing.append("mapped bench-only stop not loaded")
	return {}


var _prop_glb_geometry_cache := {}


func _check_prop_glb(kind: String, camera: Camera3D, screen: Vector2, hud: Array, missing: Array) -> Dictionary:
	if camera == null: return {}
	var target: Array = scenario[kind+"_target"]
	var ride := kind in ["carousel","swing_carousel","ferris_wheel"]
	var shelter := kind == "bus_stop_shelter"
	var outdoor := kind == "picnic_table" or shelter
	var camping := kind in ["caravan_with_car","caravan","tent","camper_van"]
	var layer = layer_3d_view()
	var triangles := 17858 if kind == "spring_rider" else (15988 if kind == "slide" else 19740)
	var material_count := 2 if kind == "spring_rider" else (1 if kind == "slide" else 3)
	if kind == "climbing_frame": triangles = 13734; material_count = 1
	if kind == "seesaw": triangles = 10940; material_count = 2
	if kind == "carousel": triangles = 21956; material_count = 3
	if kind == "swing_carousel": triangles = 18532; material_count = 3
	if kind == "ferris_wheel": triangles = 39652; material_count = 3
	if outdoor:
		triangles=5544
		material_count=1
	if shelter: triangles = 10972; material_count = 5
	if camping:
		triangles={"caravan_with_car":38695,"caravan":19387,"tent":14428,"camper_van":45436}[kind]
		material_count={"caravan_with_car":36,"caravan":18,"tent":3,"camper_van":9}[kind]
	for chunk in main.map_layer._chunks.values():
		for row in chunk._data.get("bus_stops" if shelter else "attractions" if ride else "scenery_objects", []):
			var at := Vector2.ZERO
			var angle := 0.0
			var scale := 1.0
			var shelter_grounding := {}
			var loop := PackedVector2Array()
			if shelter:
				if row.get("shelter") == null or Vector2(row.shelter[0][0],row.shelter[0][1]).distance_to(Vector2(target[0],target[1])) > 0.01: continue
				if row.shelter != scenario.get("bus_stop_shelter_path",[]): missing.append("shelter footprint differs from mapped row")
				for point: Array in row.shelter: loop.append(MapMath.point(chunk._origin,point[0],point[1]))
				var fit := Buildings3D.shelter_placement(loop)
				if fit.is_empty(): missing.append("invalid mapped shelter footprint"); continue
				at = fit.at; angle = fit.angle; scale = fit.scale
				if row.get("bench") != null: missing.append("unexpected duplicate mapped stop bench")
			elif ride:
				if row[0]!=kind or row[1].is_empty() or Vector2(row[1][0][0],row[1][0][1]).distance_to(Vector2(target[0],target[1]))>0.01:continue
				if row[1]!=scenario.get(kind+"_path",[]):missing.append(kind+" path differs from authoritative mapped row")
				for point:Array in row[1]:loop.append(MapMath.point(chunk._origin,point[0],point[1]))
				if loop.size()!=int(target[2]) or loop.size()<4 or not loop[0].is_equal_approx(loop[-1]):missing.append(kind+" mapped loop malformed");continue
				for i in loop.size()-1:at+=loop[i]/(loop.size()-1)
				scale=Buildings3D.carousel_scale(loop,at,kind)
				angle=Buildings3D.ride_angle(kind,loop,at)
			else:
				if row[2] != kind or Vector2(row[0],row[1]).distance_to(Vector2(target[0],target[1])) > 0.01: continue
				if absf(angle_difference(row[3],target[2])) > 0.001: missing.append(kind+" heading differs from target")
				at = MapMath.point(chunk._origin,row[0],row[1]);angle=float(row[3])
				if kind=="camper_van":
					if row.size()<5 or target.size()<4 or absf(float(row[4])-float(target[3]))>0.001:missing.append("camper streamed length differs from target");continue
					scale=Buildings3D.camping_scale(kind,float(row[4]))
			if chunk._building_task >= 0 or chunk.meshes_3d.is_empty():
				missing.append(kind+" chunk meshes still building")
				return {}
			var id := "%s/%s/%s/%s"%[chunk.get_instance_id(),kind,chunk._mesh_build,chunk.meshes_3d[0].get_instance_id()]
			if shelter:
				var found_placement := false
				for mesh: MeshInstance3D in chunk.meshes_3d:
					for fit: Dictionary in mesh.get_meta("shelter_placements",[]):
						if (fit.at as Vector2).distance_to(at) > 0.001: continue
						if absf(angle_difference(fit.angle,angle)) > 0.001 or absf(fit.scale-scale) > 0.00001: missing.append("shelter placement differs from ordered footprint")
						shelter_grounding = fit; found_placement = true
				if not found_placement: missing.append("shelter final ground placement absent"); return {}
			if not _prop_glb_geometry_cache.has(id):
				var expected := Buildings3D.build([],[],Vector2.ZERO,[],[],{"shelters":[[loop,"shelter"]] if shelter else [],"attractions":[[kind,loop]] if ride else [],"props":[] if ride or shelter else [[at,angle,kind,float(row[4]) if kind=="camper_van" else Buildings3D.PROPS[kind][0]]],"ground_heights":chunk.ground_heights,"rect":chunk._bounds_rect})
				if shelter:
					for part: Dictionary in expected.prop_surfaces.values():
						for i in part.verts.size():
							var point := Vector2(part.verts[i].x,part.verts[i].z)
							part.verts[i].y += Buildings3D.shelter_surface_lift(shelter_grounding.ground,point,shelter_grounding.draped)
				var nodes := []
				var faces := PackedVector3Array()
				var matched := true
				var own_geometry := {}
				for part: Dictionary in expected.prop_surfaces.values():
					var actual := PackedVector3Array()
					for mesh: MeshInstance3D in chunk.meshes_3d:
						if mesh.mesh != null and mesh.has_meta("prop_material") and mesh.material_override == part.material:
							actual.append_array(mesh.mesh.get_faces());nodes.append(mesh)
					matched = matched and _swing_faces_present(actual,part.verts)
					faces.append_array(part.verts)
					if ride or camping or outdoor:
						var triangles_mesh := TriangleMesh.new();triangles_mesh.create_from_faces(part.verts);own_geometry[part.material]=triangles_mesh
				var bounds := AABB(faces[0],Vector3.ZERO)
				for v: Vector3 in faces: bounds=bounds.expand(v)
				var feet := {}
				for part: Dictionary in Buildings3D.prop_model_surfaces(kind).values():
					for v: Vector3 in part.verts:
						if v.y <= 0.005: feet[Vector2(roundf(v.x*10),roundf(v.z*10)) if kind!="swing" else Vector2(signf(v.x),signf(v.z))] = v
				_prop_glb_geometry_cache[id] = {"matched":matched,"nodes":nodes,"vertex_count":faces.size(),"bounds":bounds,"feet":feet.values(),"own_geometry":own_geometry}
			var cached: Dictionary = _prop_glb_geometry_cache[id]
			if not cached.matched or cached.vertex_count != triangles*3:
				missing.append("exact "+kind+" GLB triangles/materials absent from final chunk")
				return {}
			if layer==null or layer._view.get_camera_3d()!=camera or not layer._world.is_visible_in_tree(): missing.append(kind+" 3D view not active")
			for mesh: MeshInstance3D in cached.nodes:
				if not mesh.is_visible_in_tree() or mesh.layers & camera.cull_mask == 0: missing.append(kind+" batch not visible")
			var frame: MeshInstance3D = cached.nodes[0]
			var rect := Rect2()
			var first := true
			for corner in 8:
				var point: Vector3 = frame.global_transform*cached.bounds.get_endpoint(corner)
				if not camera.is_position_in_frustum(point): missing.append(kind+" outside frustum");break
				var pixel: Vector2 = camera.unproject_position(point)
				rect = Rect2(pixel,Vector2.ZERO) if first else rect.expand(pixel);first=false
			if rect.size.x < 100 or rect.size.y < 80 or not Rect2(Vector2.ZERO,screen).encloses(rect): missing.append(kind+" too small or offscreen")
			for panel: Rect2 in hud:
				if panel.intersects(rect): missing.append(kind+" under HUD")
			var placement := Transform3D(Basis(Vector3.UP,angle).scaled(Vector3.ONE*scale),Buildings3D.to_3d(at))
			var foot_error := 0.0
			var probes := [Vector3(-0.65,1.2,0),Vector3(-1.2,0.5,0),Vector3(0.5,0.55,0),Vector3(1.3,0.2,0)] if kind=="slide" else ([Vector3(0.20,0.57,0),Vector3(-0.10,0.67,0),Vector3(0,0.23,0),Vector3(0,0.02,0)] if kind=="spring_rider" else [Vector3(-0.589,0.34,0),Vector3(0.589,0.34,0),Vector3(0,2.10,0)])
			if kind == "climbing_frame": probes = [Vector3(0,0.8,0.61),Vector3(0.5,1.0,0),Vector3(0,1.45,0),Vector3(0,0.4,-0.6)]
			if kind == "carousel": probes = [Vector3(0,6.0,0),Vector3(-2.2,1.3,0),Vector3(2.2,1.3,0),Vector3(0,0.3,-2.0)]
			if kind == "swing_carousel": probes = [Vector3(0,7.4,0),Vector3(-2.8,2.5,0),Vector3(2.8,2.5,0),Vector3(0,0.1,0)]
			if kind == "ferris_wheel": probes = [Vector3(0,10,0),Vector3(-4.5,6,0),Vector3(4.5,6,0),Vector3(0,7,0),Vector3(1,0.1,1)]
			if kind=="tent":probes=[Vector3(0.6,0.4,0),Vector3(0,0.8,0),Vector3(0,0.2,0.7)]
			if kind=="caravan_with_car":probes=[Vector3(-2.0,1.6,0),Vector3(3.0,0.9,0),Vector3(0.63,0.4,0)]
			if kind=="caravan":probes=[Vector3(0,1.8,0),Vector3(2.5,0.5,0),Vector3(-0.4,0.2,0.8)]
			if kind=="camper_van":probes=[Vector3(1.4,1.0,0),Vector3(-1.0,1.8,0),Vector3(1.3,0.1,0.8)]
			if kind == "seesaw": probes = [Vector3(-0.60,0.18,0),Vector3(0.60,0.45,0),Vector3(0,0.15,0),Vector3(0,0.29,0)]
			if shelter: probes=[Vector3(0,2.4,0),Vector3(0,.43,-.4),Vector3(0,1.1,-.66),Vector3(-1.4,1,.1)]
			if kind=="picnic_table":probes=[Vector3(0,0.73,0),Vector3(0,0.42,0.6),Vector3(0,0.42,-0.6),Vector3(0,0.25,0)]
			var foot_probes := {}
			for local: Vector3 in cached.feet:
				if ride or camping or outdoor:foot_probes[Vector2(signf(local.x),signf(local.z))]=local+Vector3.UP*0.03
				else:probes.append(local+Vector3.UP*0.03)
				var foot: Vector3 = placement*local
				var surface_lift := Buildings3D.shelter_surface_lift(shelter_grounding.ground,Vector2(foot.x,foot.z),shelter_grounding.draped) if shelter else 0.0
				foot.y += Buildings3D.ground_height(chunk.ground_heights,Vector2(foot.x,foot.z))+surface_lift
				foot_error = maxf(foot_error,absf((frame.global_transform*foot).y-main.map_layer.deck_height(Vector2(foot.x,foot.z),0,false)-surface_lift))
			probes.append_array(foot_probes.values())
			if foot_error > 0.01: missing.append(kind+" feet floating or buried")
			# Recognizable features and ground supports must be clear of surrounding drawn geometry.
			for local: Vector3 in probes:
				var point: Vector3 = placement*local
				point.y += Buildings3D.ground_height(chunk.ground_heights,Vector2(point.x,point.z))
				if shelter: point.y += Buildings3D.shelter_surface_lift(shelter_grounding.ground,Vector2(point.x,point.z),shelter_grounding.draped)
				point = frame.global_transform*point
				for other in main.map_layer._chunks.values():
					for solid: MeshInstance3D in other.meshes_3d:
						if not solid.is_visible_in_tree() or solid.mesh==null or solid.layers & camera.cull_mask==0 or (not ride and not camping and not outdoor and solid in cached.nodes): continue
						var inverse := solid.global_transform.affine_inverse()
						if solid.get_aabb().intersects_segment(inverse*camera.global_position,inverse*point) == null: continue
						if not _felled_occluders.has(solid.mesh): _felled_occluders[solid.mesh]=solid.mesh.generate_triangle_mesh()
						var hit:Dictionary=_felled_occluders[solid.mesh].intersect_segment(inverse*camera.global_position,inverse*point)
						if hit.is_empty():continue
						# Ignore only the target's exact surfaces, including copies in adjacent chunks.
						if (ride or camping or outdoor) and cached.own_geometry.has(solid.material_override):
							var own_inverse:=frame.global_transform.affine_inverse()
							var world_hit:Vector3=solid.global_transform*hit.position
							var ray:Vector3=(point-camera.global_position).normalized()*0.02
							var own_hit:Dictionary=cached.own_geometry[solid.material_override].intersect_segment(own_inverse*(world_hit-ray),own_inverse*(world_hit+ray))
							# Layered model faces can pick different hits within the 2 cm verification segment.
							if not own_hit.is_empty() and (frame.global_transform*own_hit.position).distance_to(world_hit)<(0.025 if camping or outdoor else 0.01):continue
						missing.append(kind+" feature "+str(local)+" hidden by "+str(solid.get_meta("prop_material",solid.material_override.shader.resource_path if solid.material_override is ShaderMaterial else solid.material_override)))
			return {"position":[target[0],target[1]],"angle":angle,"triangles":cached.vertex_count/3,"materials":material_count,"matched_final_geometry":true,"rect":[rect.position.x,rect.position.y,rect.size.x,rect.size.y],"foot_error_m":foot_error,"osm_playground_way":893436783 if not ride and not camping and not outdoor else 0,"osm_node":scenario.get("osm_node",0),"osm_camp_pitch":scenario.get("osm_camp_pitch",0),"streamed_length_m":float(target[3]) if kind=="camper_van" else 0,"osm_theme_park_relation":1300537 if ride else 0}
	missing.append("expected generated "+kind+" in mapped playground not loaded")
	return {}


func _swing_faces_present(actual: PackedVector3Array, wanted: PackedVector3Array) -> bool:
	# Chunk batches retain triangle order, even across the bounded upload pieces.
	if wanted.is_empty(): return false
	for start in range(0,actual.size()-wanted.size()+1,3):
		if actual[start].distance_squared_to(wanted[0]) > 0.000001: continue
		var matched := true
		for i in wanted.size():
			if actual[start+i].distance_squared_to(wanted[i]) > 0.000001:
				matched=false;break
		if matched: return true
	return false


func _snow_result() -> Dictionary:
	var layer = layer_3d_view()
	if layer == null or not is_instance_valid(layer._precip): return {}
	var p: Precipitation3D = layer._precip
	if p._kind != "snow": return {}  # parameters are unset until the first weather update
	var camera: Camera3D = layer._camera
	var at := Vector2(camera.global_position.x, camera.global_position.z)
	var ground: float = main.map_layer.deck_height(at, 0)
	var position: Vector3 = p.particles.global_position
	var collision_at: Vector3 = p.collision.global_position
	var extent = p._process_material.get_shader_parameter("extent")
	var material: ShaderMaterial = p.particles.draw_pass_1.material
	var wind: Vector2 = p._process_material.get_shader_parameter("wind")
	return {"camera_m": [at.x, camera.global_position.y, at.y], "ground_m": ground,
		"emitter_m": [position.x, position.y, position.z], "spawn_m": position.y + p.EMIT_HEIGHT_M,
		"extent_m": [extent.x, extent.y] if extent is Vector2 else [],
		"collision_center_m": [collision_at.x, collision_at.y, collision_at.z],
		"collision_size_m": [p.collision.size.x, p.collision.size.y, p.collision.size.z],
		"floor_m": p._process_material.get_shader_parameter("ground_height"), "drift_mps": [wind.x, wind.y],
		"base_speed_mps": p._process_material.get_shader_parameter("base_speed"),
		"flake_size_m": p._process_material.get_shader_parameter("size_m"),
		"material": material.shader.resource_path if material != null else "", "count": p.particles.amount,
		"emitting": p.particles.emitting, "visible": p.is_visible_in_tree(), "speed_scale": p.particles.speed_scale,
		"kind": p._kind, "map_loading": main.entities.shown_state().get("map_loading", "")}


func _snow_readiness() -> Array:
	var data := _snow_result()
	if data.is_empty(): return ["no production snow node"]
	var missing := []
	if main.get_viewport().get_visible_rect().size != Vector2(1280, 720): missing.append("snow viewport is not 1280x720")
	if not data.visible or not data.emitting or data.kind != "snow" or data.count != 5600 or data.speed_scale != 1.0:
		missing.append("production snow is not emitting at normal intensity/speed")
	if data.material != "res://precip_snow.gdshader": missing.append("snow material is not active")
	if data.extent_m.is_empty(): missing.append("snow extent not initialized")
	if data.map_loading != "" or main.hud._map_sign.visible or main._start_sign != null:
		missing.append("snow map/startup overlay still loading")
	if absf(float(data.emitter_m[1]) - float(data.ground_m)) > 0.1 or float(data.spawn_m) < float(data.camera_m[1]) + 20.0 and scenario.get("windshield", false):
		missing.append("snow volume is not above the sampled terrain/camera")
	var half_height: float = float(data.collision_size_m[1]) * 0.5
	if maxf(absf(float(data.collision_center_m[1]) - float(data.ground_m)), absf(float(data.collision_center_m[1]) - float(data.spawn_m))) + 5.0 >= half_height:
		missing.append("snow collision volume does not cover sampled terrain")
	return missing
