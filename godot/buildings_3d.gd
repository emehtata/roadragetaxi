## The shared outdoor 3D world and camera, rendered directly by the gameplay
## viewport. Layer coordinates map onto the ground plane:
##
##   2D layer (x, y)  ->  3D (x, 0, y)      (y down on screen = +z)
##
## The camera looks straight down from (cx, D, cy) and D is chosen so the
## ground plane fills exactly the 2D camera's view (D = view height / 2 /
## tan(fov / 2)). The ground then lines up exactly; a point at height h is
## pushed out from the view centre by r * h / (D - h). Facades open toward the
## centre and change continuously, with no wall selection anywhere.
##
## Chunk meshes, lights, particles and pooled bodies share that world.
extends Node2D

const BS := preload("res://building_style.gd")
const Perf := preload("res://perf.gd")
const CameraModes := preload("res://camera_modes.gd")
const RS := preload("res://render_style.gd")  # the puddles' colour
const MOON_TEXTURE := preload("res://assets/moon/2k_moon.jpg")
# IAU lunar north-pole direction in the J2000 equatorial frame (JPL D-32296).
const MOON_NORTH_J2000 := Vector3(-0.0000354375, -0.39812155, 0.91733267)
static var FOV := 30.0  # degrees, vertical; higher = deeper facades. godot-22: 40 let tall buildings swallow streets, 25 flattens low ones
const LIGHT := Vector2(-0.6, -0.8)  # walls facing up-left are lit (2D screen direction)
const WINDOW_OUT := 0.05  # metres in front of the wall, so depth testing keeps windows on top
const LIT_OUT := 0.08
const LAYER_BUILDINGS := 1
# godot-final-09: the lit windows are their own mesh in the one building view,
# just in front of the windows; one shared material fades them from the
# ordinary window colour (day) to lit (night) - no second camera, viewport,
# occluders or composite. Bright, so they read through the night tint.
const WINDOW_LIT_NIGHT := Color8(255, 222, 142)
const SHADOW_VIEW_MARGIN := 1.3  # shadow reach includes camera movement between frames

var _view: Viewport  # the gameplay viewport
var _world: Node3D  # every outdoor 3D child lives in this shared world
var _camera: Camera3D
var _sun: DirectionalLight3D
var _sun_key := Vector3(INF, INF, INF)  # the (altitude, azimuth, cloud) applied last
var _surface_pixels_per_m := -1.0
var shadows_enabled := true
var map_level := 0  # authoritative visible map level; actors/effects manage their own membership
var sky_wind := Vector2.ZERO  # m/s, the clouds' drift (main.gd)
var precip_kind := ""  # main.gd: "" underground, clear or with precipitation off
var precip_intensity := 0.7
var _precip: Precipitation3D
var _sky_offset := Vector2.ZERO
const StarSky := preload("res://star_sky.gd")
const PlanetSky := preload("res://planet_sky.gd")
var star_state := {}
var star_pollution := 0.0
var star_limit := 0.0
var star_visibility := 0.0
var _star_key: Array = []
var planet_state := {}
var planet_limit := 0.0
var planet_levels: Array = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
var _planet_key: Array = []
var windshield_on := false
var route_3d := preload("res://route_3d.gd").new()  # the navigation route in 1/3 (main.gd)
var chase_on := false  # with windshield_on: the third-person camera (camera_modes.gd) instead of the eye
var chase_transform := Transform3D.IDENTITY  # main.gd, per frame: CameraModes.chase
var windshield_at := Vector2.ZERO
var windshield_heading := 0.0
var windshield_elevation := 0.0
var ground_elevation := 0.0  # the ground under the taxi (main.gd, map_layer.deck_height): the map camera keeps its height above it
var eye_height := 1.35  # m above the ground: the driver's eyes, or a walker's (main.gd)
var eye_ahead := 0.55  # m forward of windshield_at
var eye_pitch := 0.0  # rad, up(+)
var optical_fov := 0.0  # binoculars (docs/specs/binoculars-fps-moon.md): the narrowed vertical FOV (degrees) of the eye views, 0 = ordinary
const EYE_TRANSITION_S := 0.6  # getting out of the taxi or back in: the eye glides between seat and standing height
var _eye_from := Transform3D()
var _eye_blend := 1.0
var test_eye := {}  # visual tests only: "at" (layer point, else the windshield), "height" m above the ground there, "yaw" rad left of the heading
const GROUND := Color(0.27, 0.33, 0.25)  # map_layer._draw_ground's open ground
const UNDERGROUND_BACKGROUND := Color8(34, 34, 38)
const SUN_ENERGY := 1.0  # --outdoor-3d light: full clear-sky sun, plus the ambient fill below
const AMBIENT_ENERGY := 0.45
const DISC_RADIUS_DEG := 1.0  # the sky's Sun and Moon discs (0.27 true, enlarged for readability)


static func _make_level_road_material() -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	material.roughness = 1.0
	return material


static func _make_material(emissive := false) -> Material:
	if not emissive:
		var roof := ShaderMaterial.new()
		var shader := Shader.new()
		shader.code = preload("res://building_snow.gdshader").code.replace("render_mode unshaded, cull_back;", "render_mode cull_back;") \
			.replace("mix(COLOR.rgb,", "mix(pow(COLOR.rgb, vec3(2.2)),")
		roof.shader = shader
		roof.set_shader_parameter("ambient", Color.WHITE)
		return roof
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.cull_mode = BaseMaterial3D.CULL_BACK  # godot-22: _tri winds every triangle toward its outward side
	m.vertex_color_use_as_albedo = true
	m.albedo_color = lit_color(0.0)  # lit windows/arena surfaces retain their own emission colour
	return m


func _ready() -> void:
	# Ownership is structural: even a directly constructed renderer uses the gameplay viewport.
	_view = get_viewport()
	_world = Node3D.new()
	_world.name = "World3D"
	add_child(_world)
	_camera = _make_camera(LAYER_BUILDINGS)
	_world.add_child(_camera)
	_camera.make_current()
	_precip = Precipitation3D.new()
	_world.add_child(_precip)
	var sky := Environment.new()  # off the loaded chunks: the 2D map's open ground
	sky.background_mode = Environment.BG_COLOR
	sky.background_color = GROUND
	sky.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	sky.ambient_light_color = Color.WHITE
	sky.ambient_light_energy = AMBIENT_ENERGY
	sky.sky = Sky.new()  # what wet roads and water reflect (the camera never sees it: the ground fills the view)
	sky.sky.sky_material = ShaderMaterial.new()
	sky.sky.sky_material.shader = preload("res://sky_clouds.gdshader")
	sky.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	sky.glow_enabled = true  # step 4: lit lamps and windows (emission above 1) bloom a little
	sky.glow_hdr_threshold = 1.0
	sky.glow_intensity = 0.5
	_view.positional_shadow_atlas_size = 4096  # the taxi's headlights' shadows
	_camera.environment = sky
	if preload("res://rtx_trial.gd").requested():
		if not preload("res://rtx_trial.gd").configure(_view, sky, "outdoor"):
			get_tree().quit(2)
			return
	_sun = make_sun()
	_world.add_child(_sun)
	_cars_root = Node3D.new()
	_world.add_child(_cars_root)
	_cars_root.add_child(route_3d)
	_make_lights()


## The sun's light: one orthogonal shadow map (the top-down view needs no
## splits), off until set_sun() turns it on.
static func make_sun() -> DirectionalLight3D:
	var sun := DirectionalLight3D.new()
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_blend_splits = false
	sun.shadow_bias = 0.05
	sun.shadow_normal_bias = 0.5
	sun.layers = LAYER_BUILDINGS
	sun.light_cull_mask = LAYER_BUILDINGS
	sun.shadow_caster_mask = LAYER_BUILDINGS
	sun.visible = false
	return sun


func set_shadows_enabled(on: bool) -> void:
	if on == shadows_enabled:
		return
	shadows_enabled = on
	_sun.shadow_enabled = on
	var previous := _sun_key
	_sun_key = Vector3(INF, INF, INF)
	if is_finite(previous.x):
		set_celestial_light(previous.x, previous.y, previous.z)


## Sun direction/strength from the server, cached until the weather or option changes.
func set_sun(altitude_deg: float, azimuth_deg: float, cloud_cover: float) -> void:
	set_celestial_light(altitude_deg, azimuth_deg, Daylight.sunlight(altitude_deg, cloud_cover))


func set_celestial_light(altitude_deg: float, azimuth_deg: float, strength: float) -> void:
	var key := Vector3(altitude_deg, azimuth_deg, strength)
	if key.is_equal_approx(_sun_key):
		return
	_sun_key = key
	_camera.environment.ambient_light_energy = lerpf(1.0, AMBIENT_ENERGY, clampf(strength, 0.0, 1.0))
	_sun.visible = strength > 0.01
	_sun.shadow_enabled = shadows_enabled
	_sun.light_energy = strength * SUN_ENERGY
	_sun.basis = sun_basis(Daylight.sun_direction(altitude_deg, azimuth_deg))


## A light whose -z (where Godot's directional light shines) points away
## from `towards_sun`.
static func sun_basis(towards_sun: Vector3) -> Basis:
	var up := Vector3.UP if absf(towards_sun.y) < 0.999 else Vector3.FORWARD
	return Basis.looking_at(-towards_sun, up)


func _make_camera(mask: int) -> Camera3D:
	var camera := Camera3D.new()
	camera.fov = FOV
	camera.keep_aspect = Camera3D.KEEP_HEIGHT
	camera.cull_mask = mask
	camera.rotation_degrees = Vector3(-90.0, 0.0, 0.0)  # looking down -y; screen up = -z = 2D up
	return camera


## The camera height (metres) at which the ground plane fills a view
## `view_height_m` tall.
static func camera_height(view_height_m: float) -> float:
	return view_height_m / 2.0 / tan(deg_to_rad(FOV) / 2.0)


## The 3D camera this frame: what draws at a height in 2D (the canopies)
## projects the same way.
static var view_centre := Vector2.ZERO
static var view_height := 0.0


## A point at height h, where the 3D camera shows it (the 2D map position
## of its image); unchanged before the first frame.
static func lift_point(p: Vector2, h: float) -> Vector2:
	return project(to_3d(p, h), view_centre, view_height) if view_height > h else p


## Explicit view maths (no 2D camera or canvas transform): the map camera's centre and
## height (set each frame in _process) fix the layer -> screen affine in the top-down
## view; the eye and chase cameras project through the live Camera3D.
const FRUSTUM_RANGE_M := 250.0  # how far ahead the eye cameras' ground footprint counts for streaming interest


## Pixels per metre on the ground plane under the top-down camera.
func px_per_m() -> float:
	return get_viewport().get_visible_rect().size.y / (2.0 * view_height * tan(deg_to_rad(FOV) / 2.0)) if view_height > 0.0 else 1.0


## The top-down layer -> screen transform (what the canvas transform was).
func screen_transform() -> Transform2D:
	var scale := px_per_m()
	return Transform2D(Vector2(scale, 0.0), Vector2(0.0, scale), get_viewport().get_visible_rect().size / 2.0 - view_centre * scale)


## A layer point on screen through the live camera, Vector2.INF when it is behind it.
func world_to_screen(p: Vector2, elevation := 0.0) -> Vector2:
	var at := to_3d(p, elevation)
	return Vector2.INF if _camera.is_position_behind(at) else _camera.unproject_position(at)


## Where a marker `height` metres above the ground under the camera shows on screen
## (Vector2.INF behind the camera): what labels, door marks, the target arrow and picking
## project through, in every camera. They are screen-space overlays, drawn over the world
## by design (docs/architecture/world-markers.md): not depth tested, but culled behind the camera.
## Picking supplies the body's own deck/rail elevation instead of the camera's ground plane.
func project_marker(p: Vector2, height := 0.0, elevation := NAN) -> Vector2:
	var ground := elevation if is_finite(elevation) else windshield_elevation if windshield_on else ground_elevation
	return world_to_screen(p, ground + height)


## The layer point under a screen pixel on the ground plane `elevation`, Vector2.INF above the horizon.
func screen_to_world(screen: Vector2, elevation := 0.0) -> Vector2:
	var origin := _camera.project_ray_origin(screen)
	var ray := _camera.project_ray_normal(screen)
	if ray.y > -1e-4:
		return Vector2.INF
	var t := (elevation - origin.y) / ray.y
	return Vector2(origin.x + ray.x * t, origin.z + ray.z * t)


## The layer rectangle the view covers: the map camera's own, plus (eye and chase
## cameras) the ground footprint of the frustum up to FRUSTUM_RANGE_M.
func ground_rect() -> Rect2:
	var size := get_viewport().get_visible_rect().size
	var rect := Rect2(view_centre - size / px_per_m() / 2.0, size / px_per_m())
	if not windshield_on:
		return rect
	var eye := Vector2(_camera.global_position.x, _camera.global_position.z)
	for corner in [Vector2.ZERO, Vector2(size.x / 2.0, 0.0), Vector2(size.x, 0.0), size, Vector2(0.0, size.y)]:
		var hit := screen_to_world(corner, windshield_elevation)
		if hit != Vector2.INF:
			rect = rect.expand(eye + (hit - eye).limit_length(FRUSTUM_RANGE_M))
		else:  # sky: the ray's heading, as far as the range
			var ray := _camera.project_ray_normal(corner)
			rect = rect.expand(eye + Vector2(ray.x, ray.z).normalized() * FRUSTUM_RANGE_M)
	return rect


## The layer rectangle in view for any consumer: the camera ground/frustum coverage, or the map camera state
## before the first 3D frame and in the legacy 2D view.
static func view_rect(window: Vector2) -> Rect2:
	if current != null and view_height > 0.0:
		return current.ground_rect()
	return world_camera.view_rect(window) if world_camera != null else Rect2(Vector2.ZERO, window)


## Pixels per metre of the map camera (the zoom), 1 without one.
static func zoom_px() -> float:
	return world_camera.zoom.x if world_camera != null else 1.0


## Where a 3D point appears on the 2D map (layer coordinates), seen by the
## camera above `centre` at `height`: a pure function, for the alignment tests.
static func project(p: Vector3, centre: Vector2, height: float) -> Vector2:
	return centre + (Vector2(p.x, p.z) - centre) * height / (height - p.y)


## The top-down camera above the view centre, `height` over the ground under the taxi
## (absolute DEM heights; flat ground: 0, as before).
static func windshield_camera_position(at: Vector2, heading: float, eye: float, ground: float, ahead: float) -> Vector3:
	return Vector3(at.x, eye + ground, at.y) + Vector3(cos(heading), 0.0, -sin(heading)) * ahead


static func top_camera_position(centre: Vector2, height: float, ground: float) -> Vector3:
	return Vector3(centre.x, height + ground, centre.y)


static func to_3d(p: Vector2, height := 0.0) -> Vector3:
	return Vector3(p.x, height, p.y)


var _fx := {}


## The named effect batch in the shared world (world_fx_3d.gd), made on first use.
func fx(batch: String, additive := false) -> Node:
	if not _fx.has(batch):
		_fx[batch] = preload("res://world_fx_3d.gd").make(additive)
		_world.add_child(_fx[batch])
	return _fx[batch]


## Follow the 2D camera: same centre, same metres per screen pixel.
func _process(delta: float) -> void:
	fade_lamps(delta)
	var camera_2d = world_camera  # main.gd's focus and zoom
	var zoom: Vector2 = Vector2.ONE if camera_2d == null else camera_2d.zoom
	if camera_2d == null:
		return
	var size := Vector2i(get_viewport().get_visible_rect().size)
	var centre: Vector2 = camera_2d.position
	var height := camera_height(size.y / zoom.y)
	_precip.ground_elevation = windshield_elevation if windshield_on else ground_elevation
	_precip.set_weather(precip_kind, precip_intensity, sky_wind)
	set_surface_scale(zoom.x * _view.scaling_3d_scale)
	_sky_offset += (sky_wind + Vector2(1.5, 0.5)) * delta * 0.003  # the clouds drift with the wind, slowly even in a calm
	_camera.environment.sky.sky_material.set_shader_parameter("wind_offset", _sky_offset)
	view_centre = centre
	view_height = height
	_camera.position = top_camera_position(centre, height, ground_elevation)
	_camera.near = maxf(1.0, height * 0.02)
	_camera.far = height * 2.0 + 10.0
	if windshield_on:
		_camera.environment.background_mode = Environment.BG_SKY
		var forward := Vector3(cos(windshield_heading), 0.0, -sin(windshield_heading))
		_camera.position = windshield_camera_position(windshield_at, windshield_heading, eye_height, windshield_elevation, eye_ahead)
		forward = Vector3(forward.x * cos(eye_pitch), sin(eye_pitch), forward.z * cos(eye_pitch))
		if not test_eye.is_empty():
			var at: Vector2 = test_eye.get("at", windshield_at)
			forward = forward.rotated(Vector3.UP, float(test_eye.get("yaw", 0.0)))
			_camera.position = to_3d(at, float(test_eye.get("height", 1.35)) + float(test_eye.get("ground", windshield_elevation)))
		_camera.look_at(_camera.position + forward * 100.0, Vector3.UP)
		if chase_on:
			_camera.transform = chase_transform
		_camera.fov = CameraModes.FOV if chase_on else (optical_fov if optical_fov > 0.0 else FOV)
		if _eye_blend < 1.0:
			_eye_blend = minf(1.0, _eye_blend + delta / EYE_TRANSITION_S)
			_camera.transform = _eye_from.interpolate_with(_camera.transform, smoothstep(0.0, 1.0, _eye_blend))
		_camera.near = 0.3 if chase_on else 0.08
		_camera.far = 1200.0  # far enough to see a forest edge across an open field (the forest's far LOD starts at 400 m)
	else:
		_camera.environment.background_mode = Environment.BG_COLOR
		_camera.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
		_camera.fov = FOV
	_sun.directional_shadow_max_distance = Vector2(height, (Vector2(size) / zoom).length() * 0.5 * SHADOW_VIEW_MARGIN).length()


## Glide the eye from where it is now to its next place (main.gd: out of the taxi, back in).
func begin_eye_transition() -> void:
	_eye_from = _camera.transform
	_eye_blend = 0.0


## Night windows, as the 2D renderer: lit from darkness 0.25, fully by 0.5
## - one material colour, so no geometry is rebuilt.
## godot-lights-01: the buildings take the ambient light in their own
## material (the composite is unshaded, so they're darkened once); the lit
## windows fade from an ordinary window under that light to their own warm
## light as `level` (Daylight.artificial) rises - no geometry is rebuilt.
func set_sky_color(color: Color) -> void:
	var material: ShaderMaterial = _camera.environment.sky.sky_material
	material.set_shader_parameter("sky_top_color", color.darkened(0.1))
	material.set_shader_parameter("sky_horizon_color", color.lightened(0.2))


## docs/specs/sun-moon-in-sky.md: the sky's sun and moon discs at the server's alt/az (not the
## light's direction, which follows the moon at night).
func set_sky_bodies(sun_alt: float, sun_az: float, moon_alt: float, moon_az: float, moon_illum: float, eclipse := {}) -> void:
	var material: ShaderMaterial = _camera.environment.sky.sky_material
	var sun_dir := Daylight.sun_direction(sun_alt, sun_az, -90.0)
	var moon_dir := Daylight.sun_direction(moon_alt, moon_az, -90.0)
	var sun_radius := deg_to_rad(DISC_RADIUS_DEG)
	var moon_radius := sun_radius
	var obscuration := 0.0
	if eclipse.get("active", false):  # docs/specs/solar-eclipse-sky.md: PyEphem's Sun and Moon, the discs and their offset on one display scale
		var display_scale := DISC_RADIUS_DEG / float(eclipse.sun_radius)
		sun_dir = Daylight.sun_direction(eclipse.sun_alt, eclipse.sun_az, -90.0)
		moon_dir = Daylight.sun_direction(eclipse.moon_alt, eclipse.moon_az, -90.0)
		var axis := sun_dir.cross(moon_dir)
		moon_dir = sun_dir.rotated(axis.normalized(), deg_to_rad(float(eclipse.separation) * display_scale)) if axis.length() > 1e-9 else sun_dir
		moon_radius = sun_radius * float(eclipse.moon_radius) / float(eclipse.sun_radius)
		obscuration = float(eclipse.obscuration)
		moon_alt = 90.0  # the Moon is up whenever the Sun is
	material.set_shader_parameter("sun_dir", sun_dir)
	material.set_shader_parameter("moon_dir", moon_dir)
	material.set_shader_parameter("sun_radius", sun_radius)
	material.set_shader_parameter("moon_radius", moon_radius)
	material.set_shader_parameter("eclipse_obscuration", obscuration)
	material.set_shader_parameter("eclipse_energy", Daylight.ambient_color(-3.0).get_luminance())  # a civil twilight sky at totality
	material.set_shader_parameter("moon_illumination", moon_illum)
	material.set_shader_parameter("moon_texture", MOON_TEXTURE)
	material.set_shader_parameter("sun_visible", 1.0 if sun_alt > -0.833 else 0.0)
	var dark_sky := 1.0 if eclipse.get("active", false) else Daylight._smoother(-0.833, -6.0, sun_alt)  # docs/specs/moon-hidden-in-daylight.md
	material.set_shader_parameter("moon_visible", dark_sky if moon_alt > 0.0 else 0.0)


func set_catalog_stars(state: Dictionary, pollution: float, sun_alt: float, moon_alt: float, illumination: float) -> void:
	var key := [state,pollution,sun_alt,moon_alt,illumination]
	if key==_star_key: return
	_star_key = key.duplicate(true)
	star_state = state
	star_pollution = pollution
	star_limit = StarSky.limiting_magnitude(sun_alt,pollution,moon_alt,illumination)
	star_visibility = StarSky.night_visibility(sun_alt) if state.get("supported",false) else 0.0
	var material: ShaderMaterial = _camera.environment.sky.sky_material
	material.set_shader_parameter("star_map_0",StarSky.STARS_0)
	material.set_shader_parameter("star_map_1",StarSky.STARS_1)
	var celestial_basis := StarSky.basis(state)
	material.set_shader_parameter("map_to_stars",celestial_basis.transposed())
	material.set_shader_parameter("moon_north",celestial_basis * MOON_NORTH_J2000)
	material.set_shader_parameter("star_visibility",star_visibility)
	var weights := PackedFloat32Array()
	for i in 8: weights.append(StarSky.band_weight(i,star_limit) if i<7 else 0.0)
	material.set_shader_parameter("star_weights_0",Vector4(weights[0],weights[1],weights[2],weights[3]))
	material.set_shader_parameter("star_weights_1",Vector4(weights[4],weights[5],weights[6],weights[7]))


## docs/planet-sky.md: the six planets' directions and display levels, only when an input changed; a state
## from an older server (no "planet_sky") hides the layer.
func set_planets(state: Dictionary, pollution: float, sun_alt: float, moon_alt: float, illumination: float) -> void:
	var key := [state.get("utc"), state.get("observer"), state.get("supported"), pollution, sun_alt, moon_alt, illumination]
	if key == _planet_key: return
	_planet_key = key
	var material: ShaderMaterial = _camera.environment.sky.sky_material
	planet_state = state
	planet_limit = PlanetSky.limiting_magnitude(sun_alt, pollution, moon_alt, illumination)
	planet_levels = PlanetSky.levels(state, planet_limit)
	var directions: PackedVector4Array = PlanetSky.directions(state)
	var colors := PackedVector3Array()
	for i in 6:
		var v := directions[i]
		v.w = planet_levels[i]
		directions[i] = v
		colors.append(Vector3(PlanetSky.COLORS[i].r, PlanetSky.COLORS[i].g, PlanetSky.COLORS[i].b))
	material.set_shader_parameter("planet_dir", directions)
	material.set_shader_parameter("planet_color", colors)
	material.set_shader_parameter("planet_visible", 1.0 if planet_levels.max() > 0.0 else 0.0)


func set_cloud_cover(cover: float) -> void:
	_camera.environment.sky.sky_material.set_shader_parameter("coverage", Daylight.cloud_coverage(cover))


func set_light(level: float, ambient: Color) -> void:
	_camera.environment.ambient_light_color = ambient
	_camera.environment.background_color = (UNDERGROUND_BACKGROUND if map_level < 0 else GROUND) * ambient
	var daylight := clampf(ambient.get_luminance(), 0.0, 1.0)
	_camera.environment.sky.sky_material.set_shader_parameter("energy", daylight)
	_shared["material"].set_shader_parameter("lit_level", clampf(level, 0.0, 1.0))


func set_arena_lights(on: bool) -> void:
	_arena_on = on
	_shared["arena"].albedo_color = Color.WHITE
	for node in _world.get_children():
		if node is MeshInstance3D and node.material_override == _shared["arena"]:
			node.visible = _chunk_visible(node)


var _lit_on := false
var _arena_on := false


## Step 3: road wetness 0..1 (map_layer.set_wetness), the road shader's.
func set_wetness(value: float) -> void:
	for material in road_materials():
		material.set_shader_parameter("wetness", value)


## Step 3: each chunk's road carries its own copy of the road material (its
## snow cells texture); the weather's wetness and wind go to every live one.
static var _road_copies: Array = []  # WeakRef to each chunk's copy


static func road_material_copy() -> ShaderMaterial:
	var copy: ShaderMaterial = _shared["road"].duplicate()
	_road_copies.append(weakref(copy))
	return copy


static func road_materials() -> Array:
	if not _shared.has("road"):
		return []
	_road_copies = _road_copies.filter(func(ref): return ref.get_ref() != null)
	return [_shared["road"]] + _road_copies.map(func(ref): return ref.get_ref())


func set_surface_scale(pixels_per_m: float) -> void:
	if is_equal_approx(pixels_per_m, _surface_pixels_per_m):
		return
	_surface_pixels_per_m = pixels_per_m
	for material in road_materials():
		material.set_shader_parameter("surface_pixels_per_m", pixels_per_m)


func set_snow(cover: float) -> void:
	_shared["material"].set_shader_parameter("snow_cover", clampf(cover, 0.0, 1.0))
	if _shared["ground"] is ShaderMaterial:  # --outdoor-3d's ground (ground.gdshader)
		_shared["ground"].set_shader_parameter("snow_cover", clampf(cover, 0.0, 1.0))


## The lit windows' multiplier over their (warm, varied) vertex colours: at
## level 0 an ordinary window under the ambient light, at 1 their own light.
static func lit_color(level: float, ambient := Color.WHITE) -> Color:
	var dim := Color(BS.WINDOW.r / WINDOW_LIT_NIGHT.r * ambient.r, BS.WINDOW.g / WINDOW_LIT_NIGHT.g * ambient.g, BS.WINDOW.b / WINDOW_LIT_NIGHT.b * ambient.b)
	return dim.lerp(Color.WHITE, clampf(level, 0.0, 1.0))


## A chunk's mesh instances (meshes()) join the 3D world.
func add(instances: Array) -> void:
	for node in instances:
		if node.get_parent() == null:
			node.set_meta("chunk_geometry", true)
			node.visible = _chunk_visible(node)
			_world.add_child(node)


func _chunk_visible(node: Node3D) -> bool:
	if int(node.get_meta("map_level", 0)) != map_level:
		return false
	if node is MeshInstance3D:
		if node.material_override == _shared["lit"]:
			return _lit_on
		if node.material_override == _shared["arena"]:
			return _arena_on
	return true


func set_map_level(level: int) -> void:
	if level == map_level:
		return
	map_level = level
	_camera.environment.background_color = (UNDERGROUND_BACKGROUND if level < 0 else GROUND) * _camera.environment.ambient_light_color
	for node in _world.get_children():
		if node.has_meta("chunk_geometry"):
			node.visible = _chunk_visible(node)
	for node in _tracks.values():
		node.visible = level == 0
	if level != 0:
		_hide_surface_lights()


func _hide_surface_lights() -> void:
	for light in _street_lights + _shop_lights + _flood_lights:
		light.visible = false


func instance_count() -> int:
	return _world.get_children().filter(func(node): return node.has_meta("chunk_geometry")).size()


## godot-cars-3d: cars as 3D bodies in this view - the buildings' camera,
## light and sun shadows; the 2D entity layer keeps their lamps and glows on
## top. Each frame: begin_cars(), car() for each one drawn, end_cars().
static var world_camera = null  # main.gd: the map camera's state (world_camera.gd)
static var current = null  # the live 3D layer, for the entity layer
static var sync_person_builds := 0  # people meshes built on the calling thread (tests assert none while deferring)
static var defer_builds := false  # live play: new person looks build off the main thread (tests keep them synchronous)
var _closing := false
var _person_jobs := {}  # look key -> [arrays, done] of a person mesh being built (arrays are valid once done)
# Person meshes build on their own thread: the shared WorkerThreadPool is held for seconds by chunk builds.
var _person_thread: Thread = null
var _person_queue: Array = []  # [key, build] waiting; the newest is built first (the freshest view)
var _person_lock := Mutex.new()
var _person_wake := Semaphore.new()
var _person_exit := false
static var _person_retired: Array = []  # a stalled thread must outlive its freed renderer
var _person_meshes := {}  # appearance -> last completed pose, kept visible while the next gait builds
static var _car_meshes := {}  # [body, shadow caster] meshes by look
var _cars_root: Node3D
var _car_nodes: Array = []  # pooled [body, caster] instances
var _cars_used := 0
var _model_nodes := {}  # imported close-range cars, pooled by silhouette
var _model_used := {}
var _animal_rows := {}  # look -> [first model parameters, transforms this frame]
var _animal_batches := {}  # look -> one MultiMeshInstance3D
const CAR_GLASS := Color8(52, 74, 92)  # render_style.WINDSHIELD
const CAR_SIGN := Color8(240, 220, 20)  # render_style.TAXI_SIGN
enum { PAINT, RUBBER, GLASS_PART, LAMP, METAL_PAINT }  # car.gdshader's parts (UV2.x): METAL_PAINT the four-wheelers' bodywork
const LAMPS_ON := 1  # car()'s `lamps`: the engine runs (head and tail lights)
const LAMPS_BRAKE := 2
const LAMPS_REVERSE := 4
const LAMPS_LEFT := 8  # an indicator, blinking on now
const LAMPS_RIGHT := 16
const MODEL_SCENES := {
	"retro_1980s_sedan": preload("res://assets/vehicles/cozy_retro_cars/retro_1980s_sedan.glb"),
	"retro_1990s_compact_car": preload("res://assets/vehicles/cozy_retro_cars/retro_1990s_compact_car.glb"),
	"retro_1980s_hatchback": preload("res://assets/vehicles/cozy_retro_cars/retro_1980s_hatchback.glb"),
	"retro_1980s_station_wagon": preload("res://assets/vehicles/cozy_retro_cars/retro_1980s_station_wagon.glb"),
	"retro_1990s_sports_car": preload("res://assets/vehicles/cozy_retro_cars/retro_1990s_sports_car.glb"),
	"retro_1990s_suv": preload("res://assets/vehicles/cozy_retro_cars/retro_1990s_suv.glb"),
	"retro_1990s_pickup_truck": preload("res://assets/vehicles/cozy_retro_cars/retro_1990s_pickup_truck.glb"),
	"retro_1990s_delivery_van": preload("res://assets/vehicles/cozy_retro_cars/retro_1990s_delivery_van.glb"),
	"saloon": preload("res://assets/vehicles/cozy_cars/electric_car.glb"),
	"hatchback": preload("res://assets/vehicles/cozy_cars/rally_car.glb"),
	"estate": preload("res://assets/props/station_wagon.glb"),
	"suv": preload("res://assets/vehicles/cozy_cars/off_road_4x4.glb"),
	"pickup": preload("res://assets/vehicles/cozy_cars/vintage_truck.glb"),
	"sports": preload("res://assets/vehicles/cozy_cars/coupe.glb"),
	"city_car": preload("res://assets/vehicles/cozy_cars/compact_car.glb"),
	"panel_van": preload("res://assets/vehicles/panel_van.glb"),
	"box_truck": preload("res://assets/vehicles/box_truck.glb"),
	"motorcycle": preload("res://assets/vehicles/motorcycle.glb"),
	"city_bus": preload("res://assets/vehicles/city_bus.glb"),
	"camper_van": preload("res://assets/vehicles/camper_van.glb"),
	"tractor": preload("res://assets/vehicles/cozy_vehicles/tractor.glb"),
	"caravan": preload("res://assets/vehicles/caravan.glb"),
	"e_scooter": preload("res://assets/vehicles/e_scooter.glb"),
	"e_scooter_grab3d": preload("res://assets/vehicles/e_scooter_grab3d.glb"),
	"bicycle": preload("res://assets/vehicles/bicycle.glb"),
	"mountain_bike": preload("res://assets/vehicles/mountain_bike.glb"),
	"train_locomotive": preload("res://assets/vehicles/train_locomotive.glb"),
	"train_coach": preload("res://assets/vehicles/train_coach.glb"),
}
const MODEL_SIZE := {  # [width, length] in the source scenes, metres
	"retro_1980s_sedan": Vector2(1.78563583,4.59899998),
	"retro_1990s_compact_car": Vector2(1.77590358,3.72362709),
	"retro_1980s_hatchback": Vector2(1.72563589,3.97264266),
	"retro_1980s_station_wagon": Vector2(1.84563589,4.88264656),
	"retro_1990s_sports_car": Vector2(1.87545097,4.41822481),
	"retro_1990s_suv": Vector2(1.94654107,4.69043446),
	"retro_1990s_pickup_truck": Vector2(2.02654123,5.32045031),
	"retro_1990s_delivery_van": Vector2(2.07380581,4.86528206),
	"saloon": Vector2(1.915451, 4.532474), "hatchback": Vector2(1.895904, 4.393400),
	"estate": Vector2(1.895904, 4.663695), "suv": Vector2(2.145266, 4.959919),
	"pickup": Vector2(1.980000, 5.444000), "sports": Vector2(1.814998, 4.697256),
	"city_car": Vector2(1.755451, 3.724000), "panel_van": Vector2(2.154, 5.392),
	"box_truck": Vector2(2.652, 7.542), "motorcycle": Vector2(0.58, 2.106),
	"city_bus": Vector2(3.084, 12.198),
	"camper_van": Vector2(2.154, 5.042),
	"tractor": Vector2(2.3820883, 4.7249999), "caravan": Vector2(2.647, 5.365),
	"e_scooter": Vector2(0.482, 0.844), "e_scooter_grab3d": Vector2(0.52, 1.247),
	"bicycle": Vector2(0.617, 1.87), "mountain_bike": Vector2(0.78, 1.885),
	"train_locomotive": Vector2(3.03, 16.25), "train_coach": Vector2(2.89, 26.4),
}
## Height scaled with the length: stretched over 15 % in length alone, their wheels would turn oval.
const UNIFORM_SCALE_MODELS := ["e_scooter", "camper_van", "tractor"]
## Source and rendered height (m) overriding the length factor: the scooter's bar at a standing rider's hands.
const MODEL_HEIGHT := {"e_scooter": [0.970, 1.2]}
## Rendered width (m) replacing the sim width, only for models whose source width is over 15 % off the
## sim's: the mountain bike's 0.78 m riser bars (the sim's 0.6 m is the body, bars overhang as mirrors).
const MODEL_WIDTH := {"mountain_bike": 0.78}
## The 3D scooter rider's hips (the _rider body's bottom), between the deck and the bar.
const SCOOTER_RIDER_SEAT := 0.85
const SCOOTER_DECK_Y := 0.12
## A kind's close-range models; each vehicle keeps one, picked from its id (docs/specs/vehicle-model-variants.md).
## bmx_bike (1.45 m long: stretched 24 % to the sim's 1.8 m) and tram (22.6 x 3.3 m vs 9.2 m sections, 2.4 m wide) stay out.
const MODEL_VARIANTS := {
	"saloon": ["saloon", "retro_1980s_sedan"],
	"city_car": ["city_car", "retro_1990s_compact_car"],
	"hatchback": ["hatchback", "retro_1980s_hatchback"],
	"estate": ["estate", "retro_1980s_station_wagon"],
	"sports": ["sports", "retro_1990s_sports_car"],
	"suv": ["suv", "retro_1990s_suv"],
	"pickup": ["pickup", "retro_1990s_pickup_truck"],
	"panel_van": ["panel_van", "retro_1990s_delivery_van"],
	"bicycle": ["bicycle", "mountain_bike"], "e_scooter": ["e_scooter", "e_scooter_grab3d"]}


static func model_variant(kind: String, id) -> String:
	if not MODEL_VARIANTS.has(kind):
		return kind
	var variants: Array = MODEL_VARIANTS[kind]
	return variants[absi(hash(id)) % variants.size()]


func _enter_tree() -> void:
	current = self


## Queues a person mesh build on the person thread (started on first use).
func _person_submit(key: String, build: Callable) -> void:
	var job := [{}, false]
	_person_jobs[key] = job
	if _person_thread == null:
		_person_thread = Thread.new()
		_person_thread.start(_person_loop)
	_person_lock.lock()
	_person_queue.append([job, build])
	_person_lock.unlock()
	_person_wake.post()


func _person_loop() -> void:
	while true:
		_person_wake.wait()
		if _person_exit: return
		_person_lock.lock()
		var item: Array = _person_queue.pop_back() if not _person_queue.is_empty() else []
		_person_lock.unlock()
		if item.is_empty(): continue
		var job: Array = item[0]
		job[0] = item[1].call()
		job[1] = true


func _person_stop() -> void:
	_person_exit = true
	_person_wake.post()


func stop_workers(deadline_msec := -1) -> bool:
	if deadline_msec < 0: deadline_msec = Time.get_ticks_msec() + 3000
	_closing = true
	if _person_thread != null:
		_person_stop()
		while _person_thread.is_alive():
			if Time.get_ticks_msec() >= deadline_msec:
				return false
			await get_tree().process_frame
		_person_thread.wait_to_finish()
		_person_thread = null
	_person_jobs.clear()
	return true


func _exit_tree() -> void:
	if _person_thread != null:  # not blocking: a stalled build keeps its thread alive
		_person_stop()
		_person_retired.append(_person_thread)
		_person_thread = null
	if current == self:
		current = null


## rtx-scene-readiness step 4 (--outdoor-3d): the scene's own lights, from
## fixed pools reused every update - the nearest lamps get them, only the
## taxi's headlights cast shadows (lamp shadows read as boxes and jumped lamp to lamp). Street lamps (spots down), open shops'
## spill, floodlit fields, and every shining headlight pair as a spot.
const STREET_POOL := 48
const SHOP_POOL := 16
const FLOOD_POOL := 6
const HEAD_POOL := 32  # two spots a pair
const HEAD_SHADOWED := 2  # the taxi's (headlight_sources: the taxi first)
const LAMP_HEIGHT_M := 7.0
const LAMP_ENERGY := 8.0
const LAMP_COLOR := Color(1.0, 0.86, 0.62)  # high-pressure sodium to warm LED
const SHOP_COLOR := Color(1.0, 0.95, 0.85)
const FLOOD_COLOR := Color(0.95, 0.97, 1.0)
const HEAD_COLOR := Color(1.0, 0.96, 0.88)
var _street_lights: Array = []  # SpotLight3D, pointing down
var _shop_lights: Array = []
var _flood_lights: Array = []
var _head_lights: Array = []  # SpotLight3D


func _make_lights() -> void:
	for i in STREET_POOL:  # a lamp shines down onto the street, never up: a spot, its dark housing lamp_posts_node's
		var lamp := SpotLight3D.new()
		lamp.light_color = LAMP_COLOR
		lamp.layers = LAYER_BUILDINGS
		lamp.light_cull_mask = LAYER_BUILDINGS
		lamp.rotation_degrees.x = -90.0  # -Z, a spot's axis, straight down
		lamp.visible = false
		_world.add_child(lamp)
		_street_lights.append(lamp)
	for i in SHOP_POOL:
		_shop_lights.append(_omni(SHOP_COLOR, false))
	for i in FLOOD_POOL:
		_flood_lights.append(_omni(FLOOD_COLOR, false))
	for i in HEAD_POOL:
		var spot := SpotLight3D.new()
		spot.light_color = HEAD_COLOR
		spot.layers = LAYER_BUILDINGS
		spot.light_cull_mask = LAYER_BUILDINGS
		spot.shadow_caster_mask = LAYER_BUILDINGS
		spot.shadow_enabled = i < HEAD_SHADOWED
		spot.shadow_bias = 0.05
		spot.visible = false
		_world.add_child(spot)
		_head_lights.append(spot)


func _omni(color: Color, shadowed: bool) -> OmniLight3D:
	var light := OmniLight3D.new()
	light.light_color = color
	light.layers = LAYER_BUILDINGS
	light.light_cull_mask = LAYER_BUILDINGS
	light.shadow_caster_mask = LAYER_BUILDINGS
	light.shadow_enabled = shadowed
	light.shadow_bias = 0.08
	light.visible = false
	_world.add_child(light)
	return light


## Street lamps, nearest first: [layer position, reach m]; open shops
## [position, reach]; floodlit fields [centre, reach]. `level`
## (Daylight.artificial) fades them all in at dusk. A lamp keeps its light
## while it ranks among the nearest STREET_KEEP; a dropped one fades out
## (fade_lamps) before its light goes to another lamp, which fades in.
const STREET_KEEP := 60  # hysteresis over STREET_POOL: no light swaps back and forth at the cut
const LAMP_FADE_S := 0.5
var _lamp_keys: Array = []  # each light's lamp position, Vector2.INF while free
var _lamp_weights := PackedFloat32Array()
var _lamp_targets := PackedFloat32Array()
var _lamp_level := 0.0


func set_area_lights(level: float, lamps: Array, shops: Array, floods: Array) -> void:
	if _street_lights.is_empty():
		return
	if map_level != 0:
		_hide_surface_lights()
		return
	var on := level > 0.01
	_lamp_level = level
	set_street_light_emission(level)
	if _lamp_keys.is_empty():
		_lamp_keys.resize(STREET_POOL)
		_lamp_keys.fill(Vector2.INF)
		_lamp_weights.resize(STREET_POOL)
		_lamp_targets.resize(STREET_POOL)
	var positions := {}
	for row: Array in lamps:
		if row.size() > 3: positions[row[0]] = row[3]
	var before := _lamp_keys.duplicate()
	var reaches := assign_lamps(_lamp_keys, _lamp_weights, _lamp_targets, lamps if on else [], STREET_KEEP)
	var counters: Dictionary = preload("res://perf.gd").counters  # the driving bench's (--bench) light stability
	for i in _street_lights.size():
		if _lamp_keys[i] != before[i]:
			counters["lamp_reassigned"] = counters.get("lamp_reassigned", 0) + 1
			if _lamp_weights[i] > 0.0:
				counters["lamp_moved_lit"] = counters.get("lamp_moved_lit", 0) + 1
		if reaches[i] > 0.0:
			var lamp: SpotLight3D = _street_lights[i]
			var reach: float = reaches[i] * 1.6
			var ground: float = get_parent().deck_height(_lamp_keys[i], 0, false) if get_parent().has_method("deck_height") else 0.0
			lamp.position = positions.get(_lamp_keys[i], to_3d(_lamp_keys[i], ground + LAMP_HEIGHT_M - 0.2))  # measured source panel on the pole's DEM
			lamp.spot_range = Vector2(reach, LAMP_HEIGHT_M).length()
			lamp.spot_angle = rad_to_deg(atan2(reach, LAMP_HEIGHT_M))
	_place_omnis(_shop_lights, shops if on else [], 2.5, 1.2 * level, 1.0)
	_place_omnis(_flood_lights, floods, 18.0, 6.0, 1.3)  # floodlights keep their own schedule (map_layer)
	fade_lamps(0.0)
	counters["lamp_lights_max"] = maxi(counters.get("lamp_lights_max", 0), _lamp_targets.count(1.0))
	counters["lamps_offered_max"] = maxi(counters.get("lamps_offered_max", 0), lamps.size())


## Gives each light (keys: its lamp's position or Vector2.INF, weights: how
## lit it is now) a lamp: kept while the lamp ranks among the first `keep`
## of `lamps` (nearest first, [position, reach]), else targeted to fade out;
## the nearest lamps without one take free (dark) lights. Sets targets; the
## lamps' reaches by light, 0.0 where nothing new is placed.
static func assign_lamps(keys: Array, weights: PackedFloat32Array, targets: PackedFloat32Array, lamps: Array, keep: int) -> PackedFloat32Array:
	var reaches := PackedFloat32Array()
	reaches.resize(keys.size())
	var ranked := {}
	for i in mini(lamps.size(), keep):
		if not ranked.has(lamps[i][0]):  # a lamp twice (chunks overlap) gets one light
			ranked[lamps[i][0]] = i
	var lit := {}
	for i in keys.size():
		targets[i] = 1.0 if ranked.has(keys[i]) else 0.0
		if targets[i] > 0.0:
			lit[keys[i]] = true
			reaches[i] = float(lamps[ranked[keys[i]]][1])
	var free := 0
	for i in mini(lamps.size(), keep):
		var at: Vector2 = lamps[i][0]
		if lit.has(at):
			continue
		while free < keys.size() and not (targets[free] == 0.0 and weights[free] == 0.0):
			free += 1
		if free == keys.size():
			break  # the rest wait for a light to fade out (the next update)
		keys[free] = at
		targets[free] = 1.0
		reaches[free] = float(lamps[i][1])
		lit[at] = true
	return reaches


## Every frame: each lamp's light toward its target, LAMP_FADE_S from dark to full.
func fade_lamps(delta: float) -> void:
	for i in _lamp_keys.size():
		var w := move_toward(_lamp_weights[i], _lamp_targets[i], delta / LAMP_FADE_S)
		_lamp_weights[i] = w
		if w == 0.0 and _lamp_targets[i] == 0.0:
			_lamp_keys[i] = Vector2.INF
		var lamp: SpotLight3D = _street_lights[i]
		lamp.visible = map_level == 0 and w > 0.0 and _lamp_level > 0.01
		if lamp.visible:
			lamp.light_energy = LAMP_ENERGY * _lamp_level * w


static func _place_omnis(pool: Array, rows: Array, height: float, energy: float, reach_scale: float) -> void:
	for i in pool.size():
		var light: OmniLight3D = pool[i]
		light.visible = i < rows.size()
		if light.visible:
			light.position = to_3d(rows[i][0], height)
			light.omni_range = float(rows[i][1]) * reach_scale
			light.light_energy = energy


## Headlight pairs (entity_layer.headlight_sources), the taxi first: a spot
## from each front corner, dipped 15 m wide or high 150 m narrow.
func set_headlights(level: float, sources: Array) -> void:
	for i in _head_lights.size():
		var spot: SpotLight3D = _head_lights[i]
		spot.visible = level > 0.01 and i / 2 < sources.size()
		if not spot.visible:
			continue
		var source: Array = sources[i / 2]
		var single: bool = source.size() > 7 and source[7]  # a bike: one centred lamp
		spot.visible = not (single and i % 2 == 1)
		var forward := Vector2(cos(source[1]), -sin(source[1]))  # entity_layer._forward
		var side := Vector2(-forward.y, forward.x) * float(source[2]) * (0.0 if single else 0.35 if i % 2 == 0 else -0.35)
		var reach := float(source[4])
		var high := reach > 15.0
		spot.position = to_3d(source[0] + forward * float(source[3]) + side, 0.65 + (float(source[6]) if source.size() > 6 else 0.0))  # on its deck
		spot.basis = Basis.looking_at(Vector3(forward.x, -0.6 / maxf(reach, 1.0) - 0.02, forward.y).normalized(), Vector3.UP)
		spot.spot_range = reach * 1.3
		spot.spot_angle = 12.0 if single else 22.0 if high else 38.0
		spot.light_energy = (24.0 if high else 18.0) * level * (0.3 if single else 1.0)  # one of two; grazing a dark road: far dimmer than the street lamps straight down
		spot.spot_attenuation = 0.8


## Tyre tracks (entity_layer._refresh_trail): each trail segment's lines as
## flat strips 4 cm up - over the road markings, under the cars - owned by
## the segment's Node2D (gone with it), faded by its modulate (fresh snow).
const TRACK_M := 0.04
var _tracks := {}  # the owner's instance id -> MeshInstance3D
static var _track_material: StandardMaterial3D = null


## The tyre-mark material; shader_warmup.gd builds it in the menu so the first mark in play does not compile it.
static func track_material() -> StandardMaterial3D:
	if _track_material == null:
		_track_material = StandardMaterial3D.new()
		_track_material.vertex_color_use_as_albedo = true
		_track_material.vertex_color_is_srgb = true
		_track_material.roughness = 0.9
		_track_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	return _track_material


func track(owner: Node2D, lines: PackedVector2Array, colors: PackedColorArray, width: float, height := Callable()) -> void:
	var id := owner.get_instance_id()
	if not _tracks.has(id):
		var node := MeshInstance3D.new()
		node.material_override = track_material()
		node.layers = LAYER_BUILDINGS
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_world.add_child(node)
		_tracks[id] = node
		owner.tree_exiting.connect(func(): _tracks.erase(id); node.queue_free())
	var out := {"ground": PackedVector3Array(), "ground_colors": PackedColorArray()}
	for i in range(0, lines.size() - 1, 2):
		if lines[i].distance_squared_to(lines[i + 1]) > 1e-6:
			var along := (lines[i + 1] - lines[i]).normalized()
			var side := Vector2(-along.y, along.x) * width * 0.5
			if height.is_valid():  # on the road at its own height (DEM ground, bridge deck): a flat 4 cm strip sank under the terrain
				var corners := [lines[i] - side, lines[i + 1] - side, lines[i + 1] + side, lines[i] + side]
				var up := [float(height.call(lines[i])) + TRACK_M, float(height.call(lines[i + 1])) + TRACK_M]
				var raised := PackedVector3Array()
				for k in 4:
					raised.append(to_3d(corners[k], up[0] if k in [0, 3] else up[1]))
				for tri in [[0, 1, 2], [0, 2, 3]]:
					for k in tri:
						out["ground"].append(raised[k])
						out["ground_colors"].append(colors[i / 2])
			else:
				_ground_quad(out, lines[i] - side, lines[i + 1] - side, lines[i + 1] + side, lines[i] + side, TRACK_M, colors[i / 2])
	var mesh: MeshInstance3D = _tracks[id]
	mesh.mesh = _mesh(out["ground"], out["ground_colors"]) if not out["ground"].is_empty() else null
	mesh.transparency = 1.0 - owner.modulate.a
	mesh.visible = map_level == 0


## A vehicle kind drawn as a GLB in the opaque view at any distance (docs/specs/glb-only-vehicles.md).
static func has_model(kind: String) -> bool:
	return kind == "train" or MODEL_SCENES.has(vehicle_model_kind(kind, 0))


## The MODEL_SCENES key `vehicle()` draws for `kind` (variants picked by `id`).
static func vehicle_model_kind(kind: String, id) -> String:
	return {"bus": "city_bus", "truck": "box_truck", "trailer": "caravan"}.get(kind, model_variant(kind, id))


func begin_cars() -> void:
	_cars_used = 0
	# Publish every finished person mesh (newest-first building finishes out of order), a few ms at most.
	if not _closing and not _person_jobs.is_empty():
		var deadline := Time.get_ticks_usec() + 5000  # several uploads a frame, bounded
		for key: String in _person_jobs.keys():
			if _person_jobs[key][1]:
				_cache_body(key, _person_jobs[key][0], true)
				_person_jobs.erase(key)
				if Time.get_ticks_usec() >= deadline: break
	for kind in _model_used:
		_model_used[kind] = 0
	_puffs_used = 0
	_animal_rows.clear()


## Step 6: smoke puffs (crash smoke, exhaust) - pooled translucent spheres,
## placed each frame like the bodies, gone at end_cars.
var _puffs: Array = []
var _puffs_used := 0
static var _puff_mesh: SphereMesh = null


func puff(at: Vector2, height: float, radius: float, color: Color) -> void:
	if _puffs_used == _puffs.size():
		if _puff_mesh == null:
			_puff_mesh = SphereMesh.new()
			_puff_mesh.radial_segments = 8
			_puff_mesh.rings = 4
			var material := ShaderMaterial.new()
			material.shader = preload("res://smoke.gdshader")
			_puff_mesh.material = material
		var node := MeshInstance3D.new()
		node.mesh = _puff_mesh
		node.layers = LAYER_BUILDINGS
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_cars_root.add_child(node)
		_puffs.append(node)
	var node: MeshInstance3D = _puffs[_puffs_used]
	node.transform = Transform3D(Basis().scaled(Vector3.ONE * radius), to_3d(at, height))
	node.set_instance_shader_parameter("tint", color)
	node.visible = true
	_puffs_used += 1


## A car at `at` (layer position) facing `heading` (as the 2D layer's):
## `shape` is entity_layer's CAR_SHAPES row; `sign` 0 none, 1 a taxi sign off, 2 lit;
## `lamps` the LAMPS_* lit now.
func car(at: Vector2, heading: float, length: float, width: float, color: Color, shape: Array, sign: int, lamps := 0, elevation := 0.0, tilt := Vector2.ZERO, identity = null) -> void:
	var kind := car_model_kind(shape, length)
	if identity != null and sign == 0:  # Separate salt keeps model variety independent of body-style hash.
		kind = model_variant(kind, "retro|" + str(identity))
	place_model_car(kind, at, heading, length, width, color, elevation, lamps, tilt)
	var detail_key := "d|%s|%.2f|%.2f|%d|%d" % [kind, length, width, sign, lamps]
	place_body(detail_key, func() -> Dictionary: return cozy_car_details(kind,length,width,sign,lamps) if COZY_CARS.has(kind) else model_car_details(length, width, sign, lamps, 0.5, true,
		2.26 if kind == "panel_van" else 1.41), at, heading, elevation)
	for node:MeshInstance3D in _car_nodes[_cars_used-1]:
		node.basis = Basis(Vector3.UP,heading) * Basis(Vector3.BACK,tilt.x) * Basis(Vector3.RIGHT,tilt.y)


## [pitch, roll] in radians of a car `length` x `width` at `at` facing `heading` (layer heading: +x forward,
## entity_layer's forward/right), from `height` (a Callable(at) -> road top) at its four wheels. Nose up: pitch > 0; left up: roll > 0.
static func wheel_tilt(at: Vector2, heading: float, length: float, width: float, height: Callable) -> Vector2:
	var f := Vector2(cos(heading), -sin(heading)) * length * 0.35  # entity_layer _forward/_right
	var r := Vector2(sin(heading), cos(heading)) * width * 0.4
	var fl: float = height.call(at + f - r)
	var fr: float = height.call(at + f + r)
	var bl: float = height.call(at - f - r)
	var br: float = height.call(at - f + r)
	return Vector2(atan2((fl + fr - bl - br) * 0.5, length * 0.7), atan2((fl + bl - fr - br) * 0.5, width * 0.8))


static func car_model_kind(shape: Array, length: float) -> String:
	match str(shape[5]):
		"door": return "panel_van"
		"bed": return "pickup"
		"stripes": return "sports"
		"rails": return "estate" if shape[2] < -0.7 else "suv"
	if length < 4.0:
		return "city_car"
	return "hatchback" if shape[3] < -0.7 else "saloon"


func place_model_car(kind: String, at: Vector2, heading: float, length: float, width: float, color: Color, elevation: float, lamps := 0, tilt := Vector2.ZERO) -> void:
	if not _model_nodes.has(kind):
		_model_nodes[kind] = []
		_model_used[kind] = 0
	var used: int = _model_used[kind]
	var pool: Array = _model_nodes[kind]
	if used == pool.size():
		var model := Node3D.new()
		var merged := MeshInstance3D.new()
		merged.mesh = merged_model(kind)
		model.add_child(merged)
		var paint_materials := []
		var light_materials := []
		for mesh: MeshInstance3D in model.find_children("*", "MeshInstance3D", true, false):
			mesh.layers = LAYER_BUILDINGS
			mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			for surface in mesh.mesh.get_surface_count():
				var original: Material = mesh.mesh.surface_get_material(surface)
				if original == null:
					continue
				if COZY_CARS.has(kind) and original.resource_name.ends_with("_pbr"):
					mesh.set_surface_override_material(surface, cozy_car_material(original,kind))
				elif original.resource_name.begins_with("paint") or (COZY_CARS.has(kind) and (original.resource_name.ends_with("_paint_x") or original.resource_name.begins_with("tractor_paint_sage_x"))) or (kind == "tractor" and original.resource_name == "orange") or \
					(kind == "caravan" and original.resource_name == "shell") or (kind == "e_scooter" and original.resource_name == "teal") or \
					(kind == "train_locomotive" and original.resource_name == "Original teal enamel paint") or \
					(kind == "train_coach" and original.resource_name == "Original warm white outdoor paint"):
					var paint: StandardMaterial3D = original.duplicate()
					paint.resource_local_to_scene = true
					paint.albedo_texture = null
					mesh.set_surface_override_material(surface, paint)
					paint_materials.append(paint)
				elif original.resource_name == "glass" or (COZY_CARS.has(kind) and "window_glass" in original.resource_name):
					mesh.set_surface_override_material(surface, car_glazing(original))
				elif original.resource_name.begins_with("light"):
					var lens: StandardMaterial3D = original.duplicate()
					lens.emission_enabled = false  # per-side live lamps are the overlay mesh
					mesh.set_surface_override_material(surface, lens)
					light_materials.append([lens, original.resource_name])
		model.set_meta("paint_materials", paint_materials)
		model.set_meta("light_materials", light_materials)
		_cars_root.add_child(model)
		pool.append(model)
	var car_node: Node3D = pool[used]
	if car_node.get_meta("paint", Color.TRANSPARENT) != color:
		for material: StandardMaterial3D in car_node.get_meta("paint_materials"):
			material.albedo_color = color
		car_node.set_meta("paint", color)
		if COZY_CARS.has(kind): (car_node.get_child(0) as MeshInstance3D).set_instance_shader_parameter("body_paint",color)
	if car_node.get_meta("lamps", -1) != lamps:
		for pair: Array in car_node.get_meta("light_materials"):
			var material: StandardMaterial3D = pair[0]
			var name: String = pair[1]
			if name == "lightWhite":
				material.emission_enabled = lamps & LAMPS_ON != 0
			elif name == "lightRed":
				material.emission_enabled = lamps & (LAMPS_ON | LAMPS_BRAKE) != 0
				material.emission_energy_multiplier = 3.0 if lamps & LAMPS_BRAKE else 1.0
		car_node.set_meta("lamps", lamps)
		if COZY_CARS.has(kind): (car_node.get_child(0) as MeshInstance3D).set_instance_shader_parameter("lamp_bits",lamps)
	var along_x := kind in ["city_bus", "train_locomotive", "train_coach"]
	var turn := heading if along_x else heading + PI / 2.0
	if kind == "city_bus": turn += PI  # its destination display and windshield face source -X
	var stance := Basis(Vector3.UP, heading) * Basis(Vector3.BACK, tilt.x) * Basis(Vector3.RIGHT, tilt.y) * Basis(Vector3.UP, turn - heading)
	car_node.transform = Transform3D(stance.scaled_local(model_scale(kind, length, width)),
		to_3d(at, ROAD_M + 0.016 + elevation))
	car_node.visible = true
	_model_used[kind] = used + 1


const COZY_CARS := {
	"tractor": {"size":Vector2(2.3820883,4.7249999),"height":3.028301,"paint":Color8(170,194,153),"front":Vector2(1.25,1.50),"lamp_z":Vector2(2.0,-1.9),"rear":Vector2(1.35,1.55),"white_lamps":true},
	"retro_1990s_delivery_van": {"size":Vector2(2.07380581,4.86528206),"height":2.11000061,"paint":Color8(184,162,237),"front":Vector2(0.68,0.86),"lamp_z":Vector2(2.213,-2.033),"rear":Vector2(0.57,1.02),"white_lamps":true},
	"retro_1990s_pickup_truck": {"size":Vector2(2.02654123,5.32045031),"height":1.90000081,"paint":Color8(156,200,239),"front":Vector2(0.70,0.95),"lamp_z":Vector2(2.440,-2.260),"rear":Vector2(0.65,1.04),"white_lamps":true},
	"retro_1990s_suv": {"size":Vector2(1.94654107,4.69043446),"height":1.90840065,"paint":Color8(169,196,155),"front":Vector2(0.65,0.87),"lamp_z":Vector2(2.125,-1.945),"rear":Vector2(0.71,0.97),"white_lamps":true},
	"retro_1990s_sports_car": {"size":Vector2(1.87545097,4.41822481),"height":1.23000002,"paint":Color8(95,168,159),"front":Vector2(0.41,0.58),"lamp_z":Vector2(1.989,-1.809),"rear":Vector2(0.61,0.72),"white_lamps":true},
	"retro_1980s_station_wagon": {"size":Vector2(1.84563589,4.88264656),"height":1.52999997,"paint":Color8(243,229,200),"front":Vector2(0.57,0.76),"lamp_z":Vector2(2.221,-2.041),"rear":Vector2(0.53,0.84),"white_lamps":false},
	"retro_1980s_hatchback": {"size":Vector2(1.72563589,3.97264266),"height":1.44499993,"paint":Color8(184,162,237),"front":Vector2(0.54,0.70),"lamp_z":Vector2(1.766,-1.586),"rear":Vector2(0.56,0.77),"white_lamps":false},
	"retro_1990s_compact_car": {"size":Vector2(1.77590358,3.72362709),"height":1.52999997,"paint":Color8(184,162,237),"front":Vector2(0.49,0.67),"lamp_z":Vector2(1.642,-1.462),"rear":Vector2(0.51,0.76),"white_lamps":true},
	"retro_1980s_sedan": {"size":Vector2(1.78563583,4.59899998),"height":1.40999997,"paint":Color8(156,200,239),"front":Vector2(0.58,0.75),"lamp_z":Vector2(2.079,-1.899),"rear":Vector2(0.61,0.78),"white_lamps":false},
	"saloon": {"size":Vector2(1.915451,4.532474),"height":1.450000,"paint":Color8(153,196,230),"front":Vector2(0.60,0.77),"lamp_z":Vector2(2.1,-2.18),"rear":Vector2(0.77,0.90)},
	"city_car": {"size":Vector2(1.755451,3.724000),"height":1.482500,"paint":Color8(162,211,196),"front":Vector2(0.58,0.75),"lamp_z":Vector2(1.66,-1.74),"rear":Vector2(0.52,0.82)},
	"hatchback": {"size":Vector2(1.895904,4.393400),"height":1.690000,"paint":Color8(153,196,230),"front":Vector2(0.58,0.83),"lamp_z":Vector2(2.03,-2.05),"rear":Vector2(0.73,0.93)},
	"estate": {"size":Vector2(1.895904,4.663695),"height":1.647000,"paint":Color8(162,211,196),"front":Vector2(0.47,0.72),"lamp_z":Vector2(2.18,-2.26),"rear":Vector2(0.52,0.90)},
	"sports": {"size":Vector2(1.814998,4.697256),"height":1.370000,"paint":Color8(183,161,218),"front":Vector2(0.42,0.64),"lamp_z":Vector2(2.19,-2.14),"rear":Vector2(0.50,0.66)},
	"suv": {"size":Vector2(2.145266,4.959919),"height":2.530000,"paint":Color8(170,194,150),"front":Vector2(0.78,1.12),"lamp_z":Vector2(2.14,-2.01),"rear":Vector2(0.70,1.02)},
	"pickup": {"size":Vector2(1.980000,5.444000),"height":2.020000,"paint":Color8(231,160,141),"front":Vector2(0.98,1.22),"lamp_z":Vector2(2.19,-1.93),"rear":Vector2(0.76,0.85)},
}

const CAR_MODEL_KINDS := ["saloon", "city_car", "hatchback", "estate", "suv", "sports", "pickup", "panel_van"]  # car_model_kind()

## A GLB as one mesh, one surface per material, its node transforms baked in: a saloon's 23 mesh
## nodes draw (and cast) as 8 draw calls (docs/specs/glb-only-vehicles.md AC 7). Built once per kind.
static var _merged_models := {}


## A vehicle model ready for its first NPC: merged, and for a cozy car its contact mesh (cozy_car_details).
## Each costs 15-45 ms the first time (tyre-track-cost-01.md C1); the start-up warm-up calls this for every kind.
static func prepare_model(kind: String) -> void:
	var mesh := merged_model(kind)
	if COZY_CARS.has(kind) and not _cozy_contact_meshes.has(kind):
		_cozy_contact_meshes[kind] = mesh.generate_triangle_mesh()


const PREPARED_PROPS := ["bus_stop_shelter", "carousel", "swing_carousel", "ferris_wheel", "swing", "slide", "spring_rider", "climbing_frame", "seesaw", "caravan_with_car", "caravan", "tent", "camper_van", "picnic_table"]


## Every fixed non-vehicle model (animals, trees, street furniture, rides, camping, playground) built now, so no chunk or NPC pays 15-45 ms for it in play; the menu warm-up calls this.
static func prepare_fixed_models() -> void:
	for species: String in ANIMAL_MODELS:
		_animal_model(species)
	for kind: String in NATURE_SCENES:
		nature_mesh(kind)
	street_light_mesh()
	merged_model("bollard", BOLLARD_SCENE)
	for kind: String in PREPARED_PROPS:
		prop_model_surfaces(kind)


static func merged_model(kind: String, scene: PackedScene = null) -> ArrayMesh:
	if _merged_models.has(kind):
		return _merged_models[kind]
	var source: Node3D = (scene if scene != null else MODEL_SCENES[kind]).instantiate()
	var tools := {}  # Material -> SurfaceTool, in first-seen order
	var equivalent := {}
	for mi: MeshInstance3D in source.find_children("*", "MeshInstance3D", true, false):
		var xform := Transform3D()
		var node: Node = mi
		while node != source:
			xform = (node as Node3D).transform * xform
			node = node.get_parent()
		for surface in mi.mesh.get_surface_count():
			var material: Material = mi.mesh.surface_get_material(surface)
			if COZY_CARS.has(kind) and material != null:
				var key := material.resource_name.get_slice(".",0)
				if equivalent.has(key): material = equivalent[key]
				else: equivalent[key] = material
			if kind in CAR_MODEL_KINDS and material != null and material.resource_name == "interior":
				continue  # seats show as grey blocks through the roof glass (docs/specs/taxi-model-seats.md)
			if not tools.has(material):
				tools[material] = SurfaceTool.new()
			tools[material].append_from(mi.mesh, surface, xform)
	var importer := ImporterMesh.new()  # its LODs, as the GLB import made them: far cars draw few triangles
	for material: Material in tools:
		tools[material].index()  # generate_lods needs indices
		importer.add_surface(Mesh.PRIMITIVE_TRIANGLES, tools[material].commit_to_arrays(), [], {}, material)
	importer.generate_lods(25.0, 60.0, [])
	var mesh: ArrayMesh = importer.get_mesh()
	source.free()
	_merged_models[kind] = mesh
	return mesh


## A model's scale to the sim's length x width; UNIFORM_SCALE_MODELS take their height from the length
## factor (round wheels), the rest keep the source height.
static func model_scale(kind: String, length: float, width: float) -> Vector3:
	if COZY_CARS.has(kind):
		var size:Vector2 = COZY_CARS[kind].size
		return Vector3.ONE * minf(length / size.y, width / size.x)
	var source: Vector2 = MODEL_SIZE[kind]
	var up := length / source.y if kind in UNIFORM_SCALE_MODELS else 1.0
	if kind in MODEL_HEIGHT:
		up = MODEL_HEIGHT[kind][1] / MODEL_HEIGHT[kind][0]
	if kind in MODEL_WIDTH:
		width = MODEL_WIDTH[kind]
	if kind in ["city_bus", "train_locomotive", "train_coach"]:
		return Vector3(length / source.y, up, width / source.x)
	return Vector3(width / source.x, up, length / source.y)


## A car's glass from its model: the file's 28% tint reads as a pale sheet
## over the body, so it is a dark, opaque pane (a blended 0.97 still showed the seats).
static func car_glazing(original: Material) -> StandardMaterial3D:
	var glazing: StandardMaterial3D = original.duplicate()
	glazing.albedo_color = Color(0.01, 0.015, 0.02, 1.0)  # opaque: at 0.97 the blended pane still showed the seats
	glazing.metallic = 0.55  # as car.gdshader glass
	glazing.metallic_specular = 0.6
	glazing.roughness = 0.05
	return glazing


static var _cozy_materials := {}
static var _cozy_contact_meshes := {}

static func cozy_car_material(original:StandardMaterial3D, kind:String)->ShaderMaterial:
	if _cozy_materials.has(original): return _cozy_materials[original]
	var material := ShaderMaterial.new()
	material.shader = preload("res://cozy_car.gdshader")
	material.set_shader_parameter("base_color",original.albedo_texture)
	material.set_shader_parameter("metallic_roughness",original.metallic_texture)
	material.set_shader_parameter("normal_texture",original.normal_texture)
	material.set_shader_parameter("source_paint",COZY_CARS[kind].paint)
	material.set_shader_parameter("lamp_z",COZY_CARS[kind].lamp_z)
	material.set_shader_parameter("front_lamp_height",COZY_CARS[kind].front)
	material.set_shader_parameter("rear_lamp_height",COZY_CARS[kind].rear)
	material.set_shader_parameter("white_front_lenses",COZY_CARS[kind].get("white_lamps",false))
	_cozy_materials[original]=material
	return material


static func cozy_car_details(kind:String,length:float,width:float,sign:int,lamps:int)->Dictionary:
	var spec:Dictionary=COZY_CARS[kind]
	var source:Vector2=spec.size
	var scale:=model_scale(kind,length,width).x
	var out:=model_car_details(source.y,source.x,sign,lamps,0.5,true,spec.height)
	if not _cozy_contact_meshes.has(kind): _cozy_contact_meshes[kind]=merged_model(kind).generate_triangle_mesh()
	# Put each live overlay against the authored body surface, rather than guessing its bumper depth.
	for first in range(0,out.verts.size(),36):
		var centre:=Vector3.ZERO
		for i in range(first,first+36):centre+=out.verts[i]/36.0
		if centre.y>=1.0:continue
		var shifted:=centre
		shifted.y+=(spec.front.x if centre.x>0 else spec.rear.x)-0.5
		if absf(centre.z)<source.x*0.25:shifted.z=signf(centre.z)*source.x*0.34
		var ray_from:=Vector3(-shifted.z,shifted.y,signf(centre.x)*(source.y*0.5+0.5))
		var ray_to:=Vector3(ray_from.x,ray_from.y,0)
		var hit:Dictionary=_cozy_contact_meshes[kind].intersect_segment(ray_from,ray_to)
		if not hit.is_empty():shifted.x=hit.position.z+signf(centre.x)*0.012
		for i in range(first,first+36):out.verts[i]+=shifted-centre
	for i in out.verts.size():out.verts[i]*=scale
	for i in out.shadow.size():out.shadow[i]*=scale
	return out


static func model_car_details(length: float, width: float, sign: int, lamps: int, lamp_height := 0.5, native_lights := false,
		roof_height := 1.41, two_wheeler := false) -> Dictionary:
	var out := _empty_arrays()
	var hl := length * 0.5
	var hw := width * 0.5
	if sign > 0:
		_car_box(out, -hl * 0.24, -hl * 0.04, -hw * 0.48, hw * 0.48, roof_height, roof_height + 0.08, Color8(30, 30, 30))
		out["part_now"] = LAMP if sign == 2 else PAINT
		_car_box(out, -hl * 0.22, -hl * 0.06, -hw * 0.42, hw * 0.42, roof_height + 0.08, roof_height + 0.24,
			CAR_SIGN if sign == 2 else CAR_SIGN.darkened(0.45))
	var lens := func(x: float, side: float, across: float, half_width: float, lit: bool, on_color: Color, off_color: Color) -> void:
		out["part_now"] = LAMP if lit else PAINT
		_car_box(out, x - 0.014, x + 0.014, side * across - half_width, side * across + half_width,
			lamp_height, lamp_height + 0.085, on_color if lit else off_color)
	for side: float in [-1.0, 1.0]:
		if not native_lights:
			lens.call(hl, side, hw * 0.68, 0.10, lamps & LAMPS_ON != 0, Color(1.0, 0.95, 0.78), Color8(190, 190, 183))
			lens.call(-hl, side, hw * 0.68, 0.10, lamps & (LAMPS_ON | LAMPS_BRAKE) != 0,
				Color(1.0, 0.07, 0.04) if lamps & LAMPS_BRAKE else Color(0.55, 0.03, 0.02), Color8(120, 30, 25))
		if two_wheeler:
			continue
		lens.call(-hl + 0.08, side, hw * 0.20, 0.035, lamps & LAMPS_REVERSE != 0, Color.WHITE, Color8(170, 170, 165))
		var indicating := lamps & (LAMPS_RIGHT if side > 0.0 else LAMPS_LEFT) != 0
		for x: float in [-hl + 0.08, hl - 0.08]:
			lens.call(x, side, hw * 0.72, 0.025, indicating, Color(1.0, 0.6, 0.05), Color8(150, 105, 40))
	out["part_now"] = PAINT
	return out


## A GLB vehicle's live lamps and rider (vehicle()); bikes and e-scooters get one front and one rear lamp.
static func model_vehicle_details(kind: String, length: float, width: float, color: Color, lamps: int, extra: Dictionary, model_kind := "") -> Dictionary:
	if model_kind.is_empty(): model_kind = kind
	if kind == "tractor":
		var details := _empty_arrays()
		var scale := model_scale("tractor",length,width).x
		for side:float in [-1.0,1.0]:
			_model_lens(details,"tractor",length,width,AABB(Vector3(side*.85-.04,1.42,-2.05),Vector3(.08,.08,.03)),lamps & LAMPS_REVERSE != 0,Color.WHITE,Color8(170,170,165))
			for front:bool in [false,true]:
				_model_lens(details,"tractor",length,width,AABB(Vector3(side*(.95 if not front else .36)-.025,1.42,-2.045 if not front else 2.12),Vector3(.05,.08,.03)),lamps & (LAMPS_LEFT if side>0 else LAMPS_RIGHT) != 0,Color(1,.6,.05),Color8(150,105,40))
		if extra.get("plough",false):
			_plough_details(details,length,width,extra.get("beacon",false),2.86*scale)
		return details
	var bike := kind in ["bicycle", "e_scooter"]
	var out := _empty_arrays() if kind == "motorcycle" else model_car_details(length, width, 0, lamps, 0.8,
		bike or kind in ["truck", "motorcycle", "camper_van"], 1.41, bike)
	if bike:
		var mounts: Array = MODEL_BIKE_LAMPS[model_kind]
		_model_lens(out, model_kind, length, width, mounts[0], lamps & LAMPS_ON != 0,
			Color(1.0, 0.95, 0.78), Color8(190, 190, 183))
		_model_lens(out, model_kind, length, width, mounts[1], lamps & (LAMPS_ON | LAMPS_BRAKE) != 0,
			Color(1.0, 0.07, 0.04) if lamps & LAMPS_BRAKE else Color(0.55, 0.03, 0.02), Color8(120, 30, 25))
	elif kind == "motorcycle":
		# White/red native lenses already follow lamp/brake state in place_model_car().
		for rear: bool in [false, true]:
			for side: float in [-1.0, 1.0]:
				var centre := Vector3(side * (0.16 if rear else 0.24), 0.6295 if rear else 1.0495, -0.69 if rear else 0.43)
				_model_lens(out, model_kind, length, width, AABB(centre - Vector3.ONE * 0.026, Vector3.ONE * 0.052),
					lamps & (LAMPS_LEFT if side > 0.0 else LAMPS_RIGHT) != 0, Color(1.0, 0.6, 0.05), Color8(150, 105, 40))
	return out


## Existing model-local lenses or stem/deck mounts; the model scale and +Z-to-+X turn also place their overlays.
const MODEL_BIKE_LAMPS := {
	"bicycle": [AABB(Vector3(-0.035, 0.704, 0.786), Vector3(0.07, 0.07, 0.016)), AABB(Vector3(-0.037, 0.69, -0.85), Vector3(0.074, 0.036, 0.018))],
	"mountain_bike": [AABB(Vector3(-0.035, 1.015, 0.292), Vector3(0.07, 0.06, 0.04)), AABB(Vector3(-0.03, 0.982, -0.382), Vector3(0.06, 0.06, 0.04))],
	"e_scooter": [AABB(Vector3(-0.035, 0.84, 0.378), Vector3(0.07, 0.065, 0.05)), AABB(Vector3(-0.045, 0.093, -0.322), Vector3(0.09, 0.045, 0.03))],
	"e_scooter_grab3d": [AABB(Vector3(-0.03, 0.73, 0.276), Vector3(0.06, 0.055, 0.02)), AABB(Vector3(-0.035, 0.08, -0.32), Vector3(0.07, 0.04, 0.035))],
}


static func _model_lens(out: Dictionary, model: String, length: float, width: float, box: AABB, lit: bool, on: Color, off: Color) -> void:
	var scale := model_scale(model, length, width)
	var low := box.position * scale
	var high := box.end * scale
	_part(out, LAMP if lit else PAINT, low.z, high.z, -high.x, -low.x, low.y, high.y, on if lit else off)


## A bike's lamps (docs/specs/bicycle-rendering.md): white under the bars, red under the saddle, centred;
## 12 cm long so each reads as a dot from the top-down camera. `rear_y`: the rear lamp's bottom
## (an e-scooter's sits on the back of its deck).
static func _bike_lamps(out: Dictionary, hl: float, lamps: int, rear_y := 0.72) -> void:
	var front := lamps & LAMPS_ON != 0
	_part(out, LAMP if front else PAINT, hl * 0.80 - 0.06, hl * 0.80 + 0.06, -0.045, 0.045, 0.82, 0.94,
		Color(1.0, 0.95, 0.78) if front else Color8(190, 190, 183))
	var rear := lamps & (LAMPS_ON | LAMPS_BRAKE) != 0
	_part(out, LAMP if rear else PAINT, -hl * 0.80 - 0.06, -hl * 0.80 + 0.06, -0.045, 0.045, rear_y, rear_y + 0.12,
		(Color(1.0, 0.07, 0.04) if lamps & LAMPS_BRAKE else Color(0.55, 0.03, 0.02)) if rear else Color8(120, 30, 25))


## Any pooled body this frame (a car, a bus, a person, an animal): its mesh
## built once per look (`key`) by `build` (car_arrays-style arrays), placed
## on the road at `at` facing `heading`, `elevation` up (a deck), rolled
## `roll` about its length (fallen over).
func place_body(key: String, build: Callable, at: Vector2, heading: float, elevation := 0.0, roll := 0.0, organic := false, tilt := Vector2.ZERO, fallback: Mesh = null) -> void:
	if _closing: return
	if not _car_meshes.has(key):
		if defer_builds and organic:
			if not _person_jobs.has(key):
				_person_submit(key, build)
		else:
			if organic: sync_person_builds += 1
			_cache_body(key, build.call(), organic)
	var mesh: Mesh = _car_meshes[key][0] if _car_meshes.has(key) else fallback
	if mesh == null: return
	if _cars_used == _car_nodes.size():
		var body := _instance(mesh, _shared.get("car", _shared["material"]), LAYER_BUILDINGS)
		body.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		_cars_root.add_child(body)
		_car_nodes.append([body])
	var place := Transform3D(Basis(Vector3.UP, heading) * Basis(Vector3.BACK, tilt.x) * Basis(Vector3.RIGHT, tilt.y) * Basis(Vector3.RIGHT, roll), to_3d(at, ROAD_M + 0.016 + elevation))
	var node: MeshInstance3D = _car_nodes[_cars_used][0]
	node.mesh = mesh
	node.material_override = _shared.get("organic" if organic else "car", _shared.get("car", _shared["material"]))
	node.transform = place
	node.visible = true
	_cars_used += 1


static func _cache_body(key: String, arrays: Dictionary, organic: bool) -> void:
	_car_meshes[key] = [_mesh(arrays["verts"], arrays["colors"], arrays["roof_mask"], PackedVector2Array(), PackedFloat32Array(), arrays["part"], organic)]
	# Evict one old look at a time; clearing every gait makes a walking crowd disappear.
	while _car_meshes.size() > 1024:
		_car_meshes.erase(_car_meshes.keys()[0])


func end_cars() -> void:
	for kind in _model_nodes:
		var pool: Array = _model_nodes[kind]
		for i in range(_model_used[kind], pool.size()):
			pool[i].visible = false
	for i in range(_cars_used, _car_nodes.size()):
		for node in _car_nodes[i]:
			node.visible = false
	for i in range(_puffs_used, _puffs.size()):
		_puffs[i].visible = false
	_flush_animals()


## This frame's animals: one MultiMeshInstance3D per look, built once.
func _flush_animals() -> void:
	if _animal_batches.size() > 64:
		for old_key in _animal_batches.keys():
			if not _animal_rows.has(old_key):
				_animal_batches[old_key].queue_free()
				_animal_batches.erase(old_key)
	for key in _animal_batches:
		_animal_batches[key].multimesh.visible_instance_count = 0
	for key in _animal_rows:
		var rows: Array = _animal_rows[key]
		if not _animal_batches.has(key):
			var spec: Array = rows[0]
			var arrays := animal_arrays(spec[0], spec[1], spec[2], spec[3], spec[4])
			var multi := MultiMesh.new()
			multi.transform_format = MultiMesh.TRANSFORM_3D
			multi.mesh = _mesh(arrays["verts"], arrays["colors"], arrays["roof_mask"], PackedVector2Array(), PackedFloat32Array(), arrays["part"], true)
			var node := MultiMeshInstance3D.new()
			node.multimesh = multi
			node.material_override = _shared["organic"]
			node.layers = LAYER_BUILDINGS
			node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			_cars_root.add_child(node)
			_animal_batches[key] = node
		var multi: MultiMesh = _animal_batches[key].multimesh
		if multi.instance_count < rows.size():
			multi.instance_count = rows.size()
		for i in rows.size():
			multi.set_instance_transform(i, rows[i][5])
		multi.visible_instance_count = rows.size()


## Other vehicles: their GLB in the opaque view where one exists (any distance),
## else the procedural mesh. `extra`: "riding", "fallen",
## "plough", "beacon", "profile" (a train car's), "rider" (its colour).
func vehicle(kind: String, at: Vector2, heading: float, length: float, width: float, color: Color, lamps := 0, elevation := 0.0, extra := {}, tilt := Vector2.ZERO) -> void:
	var id: Variant = extra.get("id", 0)
	var phase: int = extra.get("phase", 0)  # a cyclist's crank pose
	if extra.has("id") or extra.has("phase"):  # out of the cache keys below: one shared mesh per look, not per vehicle
		extra = extra.duplicate()
		extra.erase("id")
		extra.erase("phase")
	if kind == "train":
		var profile: String = extra.get("profile", "standard")
		var model_kind := "train_locomotive" if profile == "locomotive" else "train_coach"
		place_model_car(model_kind, at, heading, length, width, RS.TRAIN_PROFILES.get(profile, RS.TRAIN_PROFILES["standard"])[0], elevation, 0, tilt)
		return
	var model_kind := vehicle_model_kind(kind, id)
	if has_model(kind):
		place_model_car(model_kind, at, heading, length, width, color, elevation, lamps, tilt)
		var detail_key := "vd|%s|%.2f|%.2f|%d|%s" % [model_kind, length, width, lamps, str(extra)]
		place_body(detail_key, model_vehicle_details.bind(kind, length, width, color, lamps, extra, model_kind), at, heading, elevation, 0.0, false, tilt)
		_place_rider(model_kind, id, phase, extra, at, heading, elevation, tilt)
		return
	var key := "v|%s|%.2f|%.2f|%s|%d|%s" % [kind, length, width, color.to_html(false), lamps, extra]
	var fallen: bool = extra.get("fallen", false)
	place_body(key, func() -> Dictionary: return vehicle_arrays(kind, length, width, color, lamps, extra), at, heading,
		elevation + (width * 0.5 if fallen else 0.0), PI / 2.0 if fallen else 0.0, false, tilt)
	_place_rider(model_kind, id, phase, extra, at, heading, elevation, tilt)


## The person riding a two-wheeler (extra "riding"): a posed person_arrays body on its saddle or deck, its look from the
## vehicle `id`, its feet on the pedals at crank `phase`.
func _place_rider(model_kind: String, id: Variant, phase: int, extra: Dictionary, at: Vector2, heading: float, elevation: float, tilt: Vector2) -> void:
	if not extra.get("riding", false) or not RIDER_RIGS.has(model_kind):
		return
	var hash_id := absi(hash(id))
	var clothing := Color.from_hsv(fmod(hash_id * 0.618034, 1.0), 0.55, 0.78)
	var detail := 0 if at.distance_to(windshield_at if windshield_on else view_centre) > 40.0 else 1
	var pose := "rider:%s:%d" % [model_kind, phase if RIDER_RIGS[model_kind].has("crank") else 0]
	var key := "rd|%s|%s|%d|%d" % [pose, clothing.to_html(false), hash_id % 8, detail]
	place_body(key, func() -> Dictionary:
		var arrays := person_arrays(clothing, pose, 1.0, "", hash_id % 8, false, detail)
		rider_verts = maxi(rider_verts, arrays["verts"].size())
		return arrays, at, heading, elevation, 0.0, true, tilt)


static func _empty_arrays() -> Dictionary:
	return {"verts": PackedVector3Array(), "colors": PackedColorArray(), "roof_mask": PackedVector2Array(), "shadow": PackedVector3Array(),
		"part": PackedVector2Array(), "part_now": PAINT}


static func _part(out: Dictionary, part: int, x0: float, x1: float, y0: float, y1: float, bottom: float, top: float, color: Color) -> void:
	var before: int = out["part_now"]
	out["part_now"] = part
	_car_box(out, x0, x1, y0, y1, bottom, top, color)
	out["part_now"] = before


## Shared working blade; the beacon sits on the selected body roof.
static func _plough_details(out:Dictionary,length:float,width:float,beacon:bool,roof:float)->void:
	var hl:=length*.5
	var hw:=width*.5
	for i in 6:
		var y0:=-hw*1.2+hw*2.4*i/6.0
		var x0:=hl*1.02+.28*(1.0-float(i)/6.0)
		_car_box(out,x0,x0+.12,y0,y0+hw*.4,.05,.9,Color8(240,150,20))
	_part(out,LAMP if beacon else PAINT,-hl*.58,-hl*.42,-.12,.12,roof,roof+.20,
		Color(1,.6,.05) if beacon else Color8(150,105,40))


static func vehicle_arrays(kind: String, length: float, width: float, color: Color, lamps: int, extra: Dictionary) -> Dictionary:
	var out := _empty_arrays()
	var hl := length * 0.5
	var hw := width * 0.5
	var tyre := Color8(28, 28, 28)
	if kind in ["bus", "truck", "tractor", "camper_van", "trailer"]:  # metallic-painted bodywork; riders' and bikes' paint stays plain
		out["part_now"] = METAL_PAINT
	match kind:
		"bus":
			for x: float in [hl * 0.62, -hl * 0.55]:
				for y: float in [hw * 0.8, -hw * 0.8]:
					_wheel(out, x, y, 0.5, 0.3, tyre)
			_car_box(out, -hl, hl, -hw, hw, 0.35, 1.15, color)
			_part(out, GLASS_PART, -hl + 0.05, hl - 0.02, -hw + 0.02, hw - 0.02, 1.15, 2.6, CAR_GLASS)
			_car_box(out, -hl, hl, -hw, hw, 2.6, 3.0, color)
			for hatch: float in [hl * 0.55, -hl * 0.62]:
				_car_box(out, hatch - hl * 0.07, hatch + hl * 0.07, -hw * 0.3, hw * 0.3, 3.0, 3.12, color.darkened(0.11))
			_car_lamps(out, hl, hw, lamps)
		"truck":
			for x: float in [hl * 0.65, -hl * 0.45, -hl * 0.75]:
				for y: float in [hw * 0.8, -hw * 0.8]:
					_wheel(out, x, y, 0.5, 0.36, tyre)
			_car_box(out, hl * 0.24, hl, -hw * 0.92, hw * 0.92, 0.5, 2.8, color)
			_part(out, GLASS_PART, hl - 0.05, hl + 0.01, -hw * 0.8, hw * 0.8, 1.6, 2.5, CAR_GLASS)
			_car_box(out, -hl, hl * 0.18, -hw, hw, 1.0, 3.4, color.lightened(0.11))
			_car_lamps(out, hl, hw, lamps)
		"tractor":
			for y: float in [hw * 0.8, -hw * 0.8]:
				_wheel(out, -hl * 0.55, y, 0.8, hw * 0.4, tyre)
				_wheel(out, hl * 0.7, y * 0.78, 0.45, hw * 0.26, tyre)
			_car_box(out, -hl * 0.1, hl, -hw * 0.36, hw * 0.36, 0.7, 1.5, color)
			_car_box(out, -hl * 0.95, -hl * 0.05, -hw * 0.58, hw * 0.58, 0.9, 1.5, color)
			_part(out, GLASS_PART, -hl * 0.9, -hl * 0.1, -hw * 0.54, hw * 0.54, 1.5, 2.6, CAR_GLASS)
			_car_box(out, -hl * 0.95, -hl * 0.05, -hw * 0.6, hw * 0.6, 2.6, 2.75, color)
			if extra.get("plough", false):
				_plough_details(out,length,width,extra.get("beacon",false),2.75)
			_car_lamps(out, hl, hw * 0.6, lamps)
		"camper_van":
			var box := Color8(238, 234, 220)
			for x: float in [hl * 0.6, -hl * 0.6]:
				for y: float in [hw * 0.85, -hw * 0.85]:
					_wheel(out, x, y, 0.35, 0.3, tyre)
			_car_box(out, hl * 0.62, hl, -hw * 0.92, hw * 0.92, 0.3, 1.1, color)
			_part(out, GLASS_PART, hl * 0.46, hl * 0.62, -hw * 0.86, hw * 0.86, 1.1, 1.9, CAR_GLASS)
			_car_box(out, -hl, hl * 0.48, -hw, hw, 0.3, 2.9, box)
			_car_box(out, -hl * 0.6, -hl * 0.45, -hw * 0.3, hw * 0.3, 2.9, 3.05, Color8(186, 185, 170))
			_car_lamps(out, hl, hw, lamps)
		"trailer":  # a caravan: its box, the drawbar to the hitch ahead, its wheels and tail lights
			for y: float in [-hw, hw]:
				_wheel(out, 0.0, y, 0.3, 0.2, tyre)
			_car_box(out, -hl, hl, -hw, hw, 0.35, 2.5, Color8(238, 234, 220))
			_car_box(out, hl, hl + 0.9, -0.05, 0.05, 0.4, 0.5, Color8(165, 168, 162))
			_part(out, GLASS_PART, hl * 0.2, hl * 0.55, -hw * 0.34, hw * 0.34, 2.5, 2.56, Color8(120, 150, 160))
			_car_lamps(out, hl, hw, lamps)
		"motorcycle":
			_wheel(out, -hl * 0.7, 0.0, 0.31, hw * 0.5, tyre)
			_wheel(out, hl * 0.75, 0.0, 0.3, hw * 0.4, tyre)
			_car_box(out, -hl * 0.55, hl * 0.52, -hw * 0.45, hw * 0.45, 0.45, 0.9, color)
			_car_box(out, -hl * 0.5, -hl * 0.08, -hw * 0.3, hw * 0.3, 0.9, 0.98, Color8(40, 40, 42))
			_part(out, LAMP if lamps & LAMPS_ON else PAINT, hl * 0.86, hl * 0.99, -0.08, 0.08, 0.8, 0.95,
				Color(1.0, 0.97, 0.85) if lamps & LAMPS_ON else Color8(170, 170, 160))
		"bicycle":
			var rear := Vector3(-hl * 0.62, 0.33, 0.0)
			var front := Vector3(hl * 0.62, 0.33, 0.0)
			var crank := Vector3(-hl * 0.04, 0.38, 0.0)
			var saddle := Vector3(-hl * 0.20, 0.86, 0.0)
			var fork := Vector3(hl * 0.39, 0.88, 0.0)
			_bike_wheel(out, rear, 0.33)
			_bike_wheel(out, front, 0.33)
			for tube in [[rear, saddle], [rear, crank], [saddle, crank], [saddle, fork], [fork, crank], [fork, front]]:
				_round_limb(out, tube[0], tube[1], 0.019, 0.019, color, PAINT, 0)
			_round_limb(out, saddle, saddle + Vector3(-0.03, 0.13, 0.0), 0.016, 0.014, Color8(95, 100, 104), PAINT, 0)
			_car_box(out, saddle.x - 0.13, saddle.x + 0.08, -0.06, 0.06, 0.99, 1.04, Color8(35, 36, 39))
			_round_limb(out, fork, fork + Vector3(0.04, 0.17, 0.0), 0.016, 0.016, Color8(95, 100, 104), PAINT, 0)
			_car_box(out, fork.x - 0.02, fork.x + 0.10, -hw * 0.9, hw * 0.9, 1.04, 1.07, tyre)
			_round_part(out, crank, Vector3(0.055, 0.055, 0.016), Color8(75, 79, 82), PAINT, 0)
			for side: float in [-1.0, 1.0]:
				_round_limb(out, crank + Vector3(0.0, 0.0, side * 0.03), crank + Vector3(0.08 * side, 0.0, side * 0.08),
					0.01, 0.01, Color8(82, 86, 88), PAINT, 0)
			_bike_lamps(out, hl, lamps)
		"e_scooter":
			for x: float in [hl * 0.78, -hl * 0.78]:
				_part(out, RUBBER, x - hl * 0.18, x + hl * 0.18, -0.03, 0.03, 0.0, 0.2, tyre)
			_car_box(out, -hl * 0.72, hl * 0.62, -hw * 0.32, hw * 0.32, 0.1, 0.18, Color8(40, 160, 110))
			_car_box(out, hl * 0.72, hl * 0.82, -0.03, 0.03, 0.18, 1.1, Color8(40, 40, 42))
			_car_box(out, hl * 0.72, hl * 0.82, -hw, hw, 1.05, 1.1, tyre)
		"ferry":  # open vehicle deck and side wheelhouse, like Finnish yellow road ferries
			var hull: Color = RS.TRAIN_PROFILES["ferry"][0]
			_car_box(out, -hl, hl, -hw, hw, -0.9, -0.05, hull.darkened(0.15))
			_car_box(out, -hl, hl, -hw, hw, -0.9, -0.68, Color8(35, 38, 40))
			_car_box(out, -hl, hl, -hw + 0.5, hw - 0.5, -0.05, 0.02, RS.TRAIN_PROFILES["ferry"][1])
			for x: float in [-hl * 0.55, 0.0, hl * 0.55]:
				_car_box(out, x - 1.4, x + 1.4, -0.06, 0.06, 0.021, 0.025, Color8(228, 226, 196))
			for y: float in [hw - 0.5, -hw]:
				_car_box(out, -hl * 0.9, hl * 0.9, y, y + 0.5, -0.05, 1.05, hull)
			for x: float in [-hl + 1.5, hl - 2.8]:
				_car_box(out, x, x + 1.3, -hw, -hw + 1.1, 0.02, 1.6, hull)
				_car_box(out, x, x + 1.3, hw - 1.1, hw, 0.02, 1.6, hull)
			_car_box(out, -3.3, 3.3, hw - 2.0, hw - 0.5, 1.05, 3.1, hull)
			_car_box(out, -3.3, 3.3, hw - 2.0, hw - 0.5, 3.1, 4.0, hull)
			for x: float in [-2.6, -1.3, 0.0, 1.3, 2.6]:
				_part(out, GLASS_PART, x - 0.52, x + 0.52, hw - 2.025, hw - 1.995, 3.2, 3.86, CAR_GLASS)
				_part(out, GLASS_PART, x - 0.52, x + 0.52, hw - 0.505, hw - 0.475, 3.2, 3.86, CAR_GLASS)
			for side: float in [hw - 1.8, hw - 0.7]:
				_part(out, GLASS_PART, -3.325, -3.295, side - 0.42, side + 0.42, 3.2, 3.86, CAR_GLASS)
				_part(out, GLASS_PART, 3.295, 3.325, side - 0.42, side + 0.42, 3.2, 3.86, CAR_GLASS)
			_car_box(out, -3.5, 3.5, hw - 2.2, hw - 0.3, 4.0, 4.2, hull)
		"train", "tram":
			var tram := kind == "tram"
			var style: Array = RS.TRAIN_PROFILES.get(extra.get("profile", "standard"), RS.TRAIN_PROFILES["standard"])
			var top := 3.4 if tram else 3.9
			for x: float in [hl * 0.7, -hl * 0.7]:
				_part(out, RUBBER, x - 1.2, x + 1.2, -hw * 0.75, hw * 0.75, 0.0, 0.6, Color8(40, 40, 40))
			_car_box(out, -hl, hl, -hw, hw, 0.6, 1.45, style[0])
			_car_box(out, -hl, hl, -hw, hw, 1.45, 2.55, style[0].darkened(0.16))
			_car_box(out, -hl, hl, -hw, hw, 2.55, top, style[0])
			var bay_count := maxi(2, int(length / 2.2))
			for bay in bay_count:
				var x0 := -hl + 0.45 + bay * (length - 0.9) / bay_count
				var x1 := -hl + 0.3 + (bay + 1) * (length - 0.9) / bay_count
				for side: float in [-1.0, 1.0]:
					var y := side * (hw + 0.012)
					_part(out, GLASS_PART, x0, x1, y - 0.013, y + 0.013, 1.63, 2.44, CAR_GLASS)
			for side: float in [-0.55, 0.55]:
				_part(out, GLASS_PART, hl - 0.018, hl + 0.018, side * hw - hw * 0.4, side * hw + hw * 0.4,
					1.65, 2.48, CAR_GLASS)
				_part(out, LAMP, hl + 0.02, hl + 0.05, side * hw - 0.11, side * hw + 0.11,
					0.95, 1.13, Color8(242, 236, 205))
				_part(out, LAMP, -hl - 0.05, -hl - 0.02, side * hw - 0.11, side * hw + 0.11,
					0.95, 1.13, Color8(203, 36, 28))
			if tram or extra.get("profile", "") != "locomotive":  # a coach's doors near its ends
				for door_x: float in ([-hl * 0.55, hl * 0.38] if tram else [-hl + 0.9, hl - 0.965]):
					for side: float in ([-1.0, 1.0] if tram else [1.0]):  # a tram's on both sides, a coach's on the right (+y)
						var leaf := 0.0 if tram else 0.6  # a coach door: a 1.3 m leaf, seen at lineup zoom
						_part(out, PAINT, door_x - leaf, door_x + 0.065 + leaf, side * hw - 0.015, side * hw + 0.015, 0.68, 2.53, Color8(42, 48, 51))
			if tram:  # the locomotive model is a diesel: no pantograph
				var pan := Color8(52, 54, 56)
				_car_box(out, -0.5, 0.5, -0.4, 0.4, top, top + 0.15, pan)  # base frame
				_car_box(out, -0.05, 0.05, -0.03, 0.03, top + 0.15, top + 0.75, pan)  # arm
				_car_box(out, -0.08, 0.08, -0.7, 0.7, top + 0.75, top + 0.8, pan)  # collector head
			if style[1] != null and extra.get("profile", "") == "locomotive":
				_car_box(out, hl - 3.0, hl, -hw, hw, top, top + 0.05, style[1])
			elif style[1] != null:
				_car_box(out, -hl + 1.0, hl - 1.0, -0.5, 0.5, top, top + 0.05, style[1])
	return out


## Step 6: a person, a dog, a larger wild animal as pooled boxes, posed by
## their animation state; +x the way they face. Lying poses are rolled by
## place_body (fallen, sunbathing).
func person(at: Vector2, heading: float, clothing: Color, pose: String, scale := 1.0, costume := "", elevation := 0.0,
		variant := 0, winter := false, beard := 0, cart := false) -> void:
	var detail := 0 if at.distance_to(windshield_at if windshield_on else view_centre) > 40.0 else 1
	var look := "p|%s|%.2f|%s|%d|%d|%d|%d|%d" % [clothing.to_html(false), scale, costume, variant, int(winter), detail, beard, int(cart)]
	var key := look + "|" + pose
	if _car_meshes.has(key):
		_person_meshes[look] = _car_meshes[key][0]
		if _person_meshes.size() > 1024:
			_person_meshes.erase(_person_meshes.keys()[0])
	var lying := pose == "lying"
	place_body(key, func() -> Dictionary: return person_arrays(clothing, pose, scale, costume, variant, winter, detail, beard, cart), at, heading,
		elevation + (0.2 * scale if lying else 0.0), PI / 2.0 if lying else 0.0, true, Vector2.ZERO, _person_meshes.get(look))


func animal(at: Vector2, heading: float, species: String, color: Color, pose: String, size := 1.0, elevation := 0.0) -> void:
	var detail := 0 if at.distance_to(windshield_at if windshield_on else view_centre) > 40.0 else 1
	var key := "a|%s|%s|%s|%.2f|%d" % [species, color.to_html(false), pose, size, detail]
	if not _animal_rows.has(key):
		_animal_rows[key] = []
	_animal_rows[key].append([species, color, pose, size, detail,
		Transform3D(Basis(Vector3.UP, heading), to_3d(at, ROAD_M + 0.016 + elevation))])


const SKIN_TONES := [Color8(232, 184, 150), Color8(191, 137, 103), Color8(145, 93, 66), Color8(222, 162, 119)]
const HAIR_TONES := [Color8(49, 35, 29), Color8(108, 67, 39), Color8(178, 147, 95), Color8(35, 32, 34)]


## Rider's hip height on the GLB horse: its back at x=0 (~1.2 m, measured from the horse GLB at size 1) plus saddle.
const HORSE_SADDLE_Y := 1.25


## A horse rider's [hip, knee, ankle] at k=1: legs astride, outside the GLB body (half-width ~0.22 m).
static func riding_leg_joints(side: float) -> Array:
	return [Vector3(0.0, HORSE_SADDLE_Y, side * 0.11), Vector3(0.15, HORSE_SADDLE_Y - 0.3, side * 0.3),
		Vector3(0.05, HORSE_SADDLE_Y - 0.65, side * 0.27)]


## Where a rider sits on each two-wheeler, in the vehicle frame (x forward, y up, z right), measured from the GLBs
## (tests/cyclist_rider.gd checks them against the meshes): `hip` the hip joint (x, y: on the saddle top or the standing
## spot), `grip` the handlebar grips (x, y, half the span), `crank` the pedal circle (x, y, radius) or `feet` the two fixed foot
## spots (back x, front x, sole y), `lean` the forward lean of the upper body in rad.
const RIDER_RIGS := {
	"bicycle": {"hip": Vector2(-0.237, 1.086), "grip": Vector3(0.102, 1.10, 0.285), "crank": Vector3(-0.06, 0.28, 0.17), "lean": 0.62},
	"mountain_bike": {"hip": Vector2(-0.226, 1.089), "grip": Vector3(0.278, 1.083, 0.225), "crank": Vector3(-0.087, 0.29, 0.17), "lean": 0.75},
	"motorcycle": {"hip": Vector2(-0.156, 1.004), "grip": Vector3(0.48, 1.082, 0.40), "feet": Vector3(-0.07, -0.07, 0.36), "lean": 0.5},
	"e_scooter": {"hip": Vector2(0.048, SCOOTER_RIDER_SEAT), "grip": Vector3(0.57, 1.20, 0.25), "feet": Vector3(-0.072, 0.168, SCOOTER_DECK_Y), "lean": 0.4},
	"e_scooter_grab3d": {"hip": Vector2(0.048, SCOOTER_RIDER_SEAT), "grip": Vector3(0.16, 1.084, 0.248), "feet": Vector3(-0.072, 0.168, SCOOTER_DECK_Y), "lean": 0.2},
}
static var rider_verts := 0  # the largest rider mesh built (a person's body, not two boxes): the cyclist scenario's readiness
const CRANK_PHASES := 8  # a pedal turn in this many drawn poses
const CRANK_PER_M := 0.2  # crank turns per metre rolled (5 m per turn)


## The sole of a rider's foot (`side` -1 left, +1 right) on its pedal at crank `phase`, or on its fixed spot; the vehicle frame.
static func rider_pedal(rig: Dictionary, phase: int, side: float) -> Vector3:
	if rig.has("crank"):
		var crank: Vector3 = rig["crank"]
		var angle := TAU * phase / CRANK_PHASES + (0.0 if side > 0.0 else PI)  # the feet half a turn apart; 0: pedal forward
		return Vector3(crank.x + cos(angle) * crank.z, crank.y + sin(angle) * crank.z, side * 0.12)
	var feet: Vector3 = rig["feet"]
	return Vector3(feet.y if side > 0.0 else feet.x, feet.z, side * 0.12)


## The middle joint of a two-segment limb from `top` to `end` (segments l1, l2), bent toward `bend`; the segments stretch
## when `end` is out of reach (a comic-scale person on a real bike).
static func _limb_joint(top: Vector3, end: Vector3, l1: float, l2: float, bend: Vector3) -> Vector3:
	var along := end - top
	var dist := along.length()
	var stretch := maxf(1.0, dist / ((l1 + l2) * 0.98))
	l1 *= stretch
	l2 *= stretch
	var axis := along / maxf(dist, 1e-6)
	var reach := (l1 * l1 - l2 * l2 + dist * dist) / (2.0 * maxf(dist, 1e-6))
	var sideways := (bend - axis * bend.dot(axis)).normalized()
	return top + axis * reach + sideways * sqrt(maxf(l1 * l1 - reach * reach, 0.0))


static func person_arrays(clothing: Color, pose: String, scale: float, costume: String, variant := 0, winter := false, detail := 1, beard := 0,
		cart := false) -> Dictionary:
	var out := _empty_arrays()
	var k := scale * (0.96 + 0.015 * (variant % 5))
	var skin: Color = SKIN_TONES[variant % SKIN_TONES.size()]
	var hair: Color = Color8(150, 150, 145) if variant == 7 else HAIR_TONES[(variant / 2) % HAIR_TONES.size()]
	var style := 3 if winter else variant % 8
	var jacket := style in [1, 3, 4, 7]
	var skirt := style == 5
	var shorts := style == 6
	var fabric := Color8(224, 170, 54) if style == 4 else clothing.lerp(Color8(88, 91, 92), 0.22)
	var trousers := Color8(48, 58, 74) if style % 3 == 0 else Color8(38, 43, 53) if style % 3 == 1 else Color8(79, 72, 66)
	var offset := -0.35 if pose == "sitting" else HORSE_SADDLE_Y - 0.87 if pose == "riding" else -1.34 if pose == "swimming" else 0.0
	var rig: Dictionary = RIDER_RIGS.get(pose.get_slice(":", 1), {}) if pose.begins_with("rider:") else {}  # "rider:<model>:<crank phase>"
	var rider_x := 0.0  # a rider is built about its hip, then moved onto the saddle
	if not rig.is_empty():
		offset = rig["hip"].y / k - 0.87
		rider_x = rig["hip"].x
	var moving := pose.begins_with("walk_") or pose.begins_with("run_")
	var running := pose.begins_with("run_")
	var phase := int(pose.split("_")[1]) if moving else 0
	var swing := sin(float(phase) * TAU / 6.0) * (0.31 if running else 0.21) if moving else 0.0
	# docs/specs/comic-animated-pedestrians.md: everything above the hips bobs (lowest mid-stride); standing_1 breathes in
	var up := offset + ((absf(cos(float(phase) * TAU / 6.0)) - 1.0) * (0.06 if running else 0.045) if moving else 0.0)  # 6 phases: 2.2 cm walk
	var breath := 0.012 if pose == "standing_1" else 0.0
	const H := Vector3(1.45, 1.7, 1.7)  # comic head scale; shallower front-to-back to keep the old depth
	if pose == "riding":
		var mount := animal_arrays("horse", Color8(139, 91, 57), "stand", scale, detail)
		for key in ["verts", "colors", "roof_mask", "shadow", "part"]:
			out[key].append_array(mount[key])
	if pose != "swimming":
		for side: float in [-1.0, 1.0]:
			var z := side * 0.11
			var lift := maxf(0.0, cos(float(phase) * TAU / 6.0) * side) * (0.15 if running else 0.1) if moving else 0.0
			var hip := Vector3(0.0, 0.87 + offset, z) * k
			if not rig.is_empty():  # feet on the pedals or the deck: the knee is where two segments reaching them bend
				var pedal := rider_pedal(rig, int(pose.get_slice(":", 2)), side)
				var foot := Vector3(pedal.x - rider_x - 0.07 * k, pedal.y + 0.08 * k, z * 1.1)  # the shoe's ball under the pedal, its sole on it
				var knee := _limb_joint(hip, foot, 0.42 * k, 0.36 * k, Vector3.RIGHT)
				_round_limb(out, hip, knee, 0.094 * k, 0.075 * k, trousers, 0, detail)
				_round_part(out, knee, Vector3(0.076, 0.074, 0.075) * 1.2 * k, trousers, 0, detail)
				_round_limb(out, knee, foot, 0.073 * k, 0.046 * k, skin if shorts else trousers, 1 if shorts else 0, detail)
				_round_part(out, foot + Vector3(0.07, -0.003, 0.0) * k, Vector3(0.14, 0.077, 0.1) * k, Color8(42, 42, 46), 4, detail)
				continue
			if pose == "riding":
				var j := riding_leg_joints(side)
				_round_limb(out, j[0] * k, j[1] * k, 0.094 * k, 0.075 * k, trousers, 0, detail)
				_round_part(out, j[1] * k, Vector3(0.076, 0.074, 0.075) * 1.2 * k, trousers, 0, detail)
				_round_limb(out, j[1] * k, j[2] * k, 0.073 * k, 0.046 * k, skin if shorts else trousers, 1 if shorts else 0, detail)
				_round_part(out, j[2] * k + Vector3(0.07, -0.003, 0.0) * k, Vector3(0.14, 0.077, 0.1) * k, Color8(42, 42, 46), 4, detail)
				continue
			var knee := Vector3((0.44 if pose == "sitting" else swing * side * 0.5), (0.85 if pose == "sitting" else 0.45 + lift * 0.3) + offset, z * 1.1) * k  # sitting: thighs level on the seat
			var ankle := Vector3((0.47 if pose == "sitting" else swing * side), (0.09 if pose != "riding" else 0.82) + (0.0 if pose == "sitting" else lift), z * 1.1) * k
			_round_limb(out, hip, knee, 0.094 * k, 0.075 * k, trousers, 0, detail)
			_round_part(out, knee, Vector3(0.076, 0.074, 0.075) * 1.2 * k, trousers, 0, detail)
			_round_limb(out, knee, ankle, 0.073 * k, 0.046 * k, skin if shorts else trousers, 1 if shorts else 0, detail)
			_round_part(out, ankle + Vector3(0.07, -0.003, 0.0) * k, Vector3(0.14, 0.077, 0.1) * k, Color8(42, 42, 46), 4, detail)  # chunky shoe, sole kept
	var torso_y := 1.0965 + up + breath  # short round torso: 0.85 tall, its hem kept at 0.85
	var upper_start: int = out["verts"].size()  # a rider leans everything from here on about the hip
	var upper_shadow_start: int = out["shadow"].size()
	var lean := Basis(Vector3.BACK, -float(rig.get("lean", 0.0)))
	var hip_pivot := Vector3(0.0, (0.87 + offset) * k, 0.0)
	var torso_start: int = out["verts"].size()
	_garment_torso(out, torso_y * k, k, fabric, jacket, (0.94 + 0.04 * (variant % 4)) * 1.15, detail, 0.85)
	if style == 4:
		_reflective_strips(out, torso_start, k, up + breath)
	if skirt:
		_garment_skirt(out, offset * k, k, fabric.darkened(0.08), detail)
	if jacket:
		_round_limb(out, Vector3(0.19, 0.93 + up, 0.0) * k, Vector3(0.19, 1.31 + up, 0.0) * k,
			0.008 * k, 0.008 * k, fabric.darkened(0.22), 0, detail)
	for side: float in [-1.0, 1.0]:
		var shoulder := Vector3(0.0, 1.3 + up + breath * 0.83, side * 0.215) * k
		var elbow := Vector3(0.06 if pose == "sitting" else -side * 0.045, 1.08 + up, side * 0.245) * k
		var wrist := Vector3(0.3, 1.0 + offset, side * 0.16) * k if pose == "sitting" \
			else Vector3(-swing * side * 0.75, 0.91 + up, side * 0.24) * k  # sitting: hands on the thighs
		if cart and pose != "sitting":  # hands on the cart handle
			elbow = Vector3(0.2, 1.06 + up, side * 0.25) * k
			wrist = Vector3(CART_HANDLE_X - 0.03, CART_TOP_Y, side * 0.22)
		if not rig.is_empty():  # hands on the grips: the wrist is where the leaned body's hand lands, undone to the upright build
			var grip: Vector3 = rig["grip"]
			wrist = hip_pivot + lean.inverse() * (Vector3(grip.x - rider_x, grip.y, side * grip.z) - hip_pivot)
			elbow = _limb_joint(shoulder, wrist, 0.24 * k, 0.22 * k, Vector3(0.0, -1.0, side * 0.8))
		_round_limb(out, shoulder, elbow, 0.072 * k, 0.057 * k, fabric, 0, detail)
		_round_part(out, elbow, Vector3(0.058, 0.06, 0.058) * 1.2 * k, fabric, 0, detail)
		_round_limb(out, elbow, wrist, 0.055 * k, 0.042 * k, fabric if jacket else skin, 0 if jacket else 1, detail)
		_round_part(out, wrist, Vector3(0.045, 0.055, 0.045) * 1.6 * k, skin, 1, detail)
	_round_limb(out, Vector3(0.0, 1.3 + up, 0.0) * k, Vector3(0.0, 1.36 + up, 0.0) * k,
		0.06 * k, 0.06 * k, skin, 1, detail)  # neck stub
	var head := Vector3(0.0, 1.5015 + up, 0.0) * k  # big head, hair top kept at 1.765 m
	var hk := k * H  # face parts scale with the head
	_round_part(out, head, Vector3(0.118, 0.145, 0.112) * hk, skin, 1, detail)
	_round_part(out, head + Vector3(-0.015, 0.085, 0.0) * hk, Vector3(0.122, 0.07, 0.115) * hk, hair, 2, detail)
	if style == 1:  # hood on the back of the head, its lowest point 3 cm above the neck stub
		_round_part(out, head + Vector3(-0.06, 0.01, 0.0) * hk, Vector3(0.07, 0.075, 0.085) * hk, fabric.darkened(0.12), 0, detail)
	if variant % 3 == 1:
		for side: float in [-1.0, 1.0]:
			_round_part(out, head + Vector3(-0.04, -0.01, side * 0.1) * hk, Vector3(0.05, 0.085, 0.028) * hk, hair, 2, detail)
	if detail > 0:
		for side: float in [-1.0, 1.0]:
			_round_part(out, head + Vector3(0.0, -0.01, side * 0.11) * hk, Vector3(0.032, 0.045, 0.026) * hk, skin, 1, detail)
			_round_part(out, head + Vector3(0.105, 0.016, side * 0.047) * hk, Vector3(0.014, 0.016, 0.015) * hk, Color8(49, 42, 38), 3, detail)
			_round_part(out, head + Vector3(0.112, 0.05, side * 0.048) * hk, Vector3(0.013, 0.009, 0.026) * hk, hair, 2, detail)
		_round_part(out, head + Vector3(0.12, -0.022, 0.0) * hk, Vector3(0.032, 0.038, 0.029) * hk, skin, 1, detail)
		_round_part(out, head + Vector3(0.113, -0.078, 0.0) * hk, Vector3(0.012, 0.008, 0.031) * hk, skin.darkened(0.3), 1, detail)
		# beard 1 short, 2 full, 3 moustache, 4 moustache + beard, 5 goatee (docs/specs/male-facial-hair-and-arm-fix.md)
		if beard in [1, 4]:
			_round_part(out, head + Vector3(0.09, -0.1, 0.0) * hk, Vector3(0.03, 0.03, 0.08) * hk, hair, 2, detail)
		if beard == 2:
			_round_part(out, head + Vector3(0.09, -0.12, 0.0) * hk, Vector3(0.035, 0.045, 0.085) * hk, hair, 2, detail)
			for side: float in [-1.0, 1.0]:
				_round_part(out, head + Vector3(0.08, -0.06, side * 0.07) * hk, Vector3(0.025, 0.04, 0.025) * hk, hair, 2, detail)
		if beard in [3, 4]:
			_round_part(out, head + Vector3(0.118, -0.055, 0.0) * hk, Vector3(0.014, 0.014, 0.04) * hk, hair, 2, detail)
		if beard == 5:
			_round_part(out, head + Vector3(0.1, -0.115, 0.0) * hk, Vector3(0.022, 0.03, 0.025) * hk, hair, 2, detail)
	if costume in ["santa", "elf"]:
		_round_part(out, head + Vector3(-0.025, 0.145, 0.0) * hk, Vector3(0.14, 0.08, 0.13) * hk, Color8(190, 30, 35), 0, detail)
		_round_limb(out, head + Vector3(0.0, 0.18, 0.0) * hk, head + Vector3(-0.04, 0.36, 0.0) * hk,
			0.10 * hk.y, 0.015 * hk.y, Color8(190, 30, 35), 0, detail)
	if cart:
		_cart(out, detail)
	if not rig.is_empty():
		for key in ["verts", "shadow"]:
			var verts: PackedVector3Array = out[key]
			for i in range(upper_start if key == "verts" else upper_shadow_start, verts.size()):
				verts[i] = hip_pivot + lean * (verts[i] - hip_pivot)
			for i in verts.size():
				verts[i].x += rider_x
			out[key] = verts
	return out


const CART_HANDLE_X := 0.45
const CART_TOP_Y := 0.95


## docs/specs/supermarket-shoppers.md: a grey wire-box cart ahead of the hands, wheels on y = 0; no text.
static func _cart(out: Dictionary, detail: int) -> void:
	var grey := Color8(170, 174, 178)
	var x0 := CART_HANDLE_X + 0.05
	var x1 := x0 + 0.9
	var corners := []
	for y: float in [0.45, CART_TOP_Y]:
		for c: Vector2 in [Vector2(x0, -0.275), Vector2(x1, -0.275), Vector2(x1, 0.275), Vector2(x0, 0.275)]:
			corners.append(Vector3(c.x, y, c.y))
	for i in 4:
		for edge: Array in [[i, (i + 1) % 4], [i + 4, (i + 1) % 4 + 4], [i, i + 4]]:
			_round_limb(out, corners[edge[0]], corners[edge[1]], 0.012, 0.012, grey, 0, detail)
		var axle: Vector3 = corners[i] * Vector3(1, 0, 1) + Vector3(0, 0.05, 0)
		_round_limb(out, corners[i], axle, 0.015, 0.015, grey, 0, detail)
		_round_part(out, axle, Vector3(0.05, 0.05, 0.02), Color8(40, 40, 42), 0, detail)
	_round_limb(out, Vector3(CART_HANDLE_X, CART_TOP_Y, -0.27), Vector3(CART_HANDLE_X, CART_TOP_Y, 0.27), 0.018, 0.018, grey, 0, detail)
	for z: float in [-0.27, 0.27]:
		_round_limb(out, Vector3(CART_HANDLE_X, CART_TOP_Y, z), Vector3(x0, CART_TOP_Y, z), 0.015, 0.015, grey, 0, detail)


static var ANIMAL_MODELS := {  # species -> [CC0 GLB preloaded so exports pack it (assets/animals/SOURCES.md), yaw turning its nose to +x, body length m, its coat (no tint)]
	"fox": [preload("res://assets/animals/fox.glb"), PI / 4.0, 0.9, Color8(194, 91, 38)],
	"small_bird": [preload("res://assets/animals/small_bird.glb"), PI / 2.0, 0.3, Color.WHITE],  # untinted; the old 0.3 m bird size (a real robin is 0.14 m), to read on screen
	"roe_deer": [preload("res://assets/animals/roe_deer.glb"), PI / 2.0, 1.2, Color8(151, 104, 62)],
	"horse": [preload("res://assets/animals/horse.glb"), PI / 2.0, 2.0, Color8(139, 91, 57)],
	"hare": [preload("res://assets/animals/hare.glb"), PI / 2.0, 0.5, Color8(142, 126, 101)],
}
static var _animal_models := {}  # species -> [verts at body length 1, feet at y=0, nose +x; face colours; face normals], [] if unusable


## A species' GLB flattened once into triangles; [] (with one warning) when missing.
static func _animal_model(species: String) -> Array:
	if _animal_models.has(species):
		return _animal_models[species]
	var spec: Array = ANIMAL_MODELS[species]
	var scene: PackedScene = spec[0]
	_animal_models[species] = []
	if scene == null:
		push_warning("animal model missing: %s stays procedural" % species)
		return []
	var root := scene.instantiate()
	var verts := PackedVector3Array()
	var colors := PackedColorArray()
	var normals := PackedVector3Array()
	for mesh_node: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		var xf := Transform3D(Basis(Vector3.UP, spec[1]))
		var chain := Transform3D.IDENTITY
		var up: Node = mesh_node
		while up != root:
			chain = (up as Node3D).transform * chain
			up = up.get_parent()
		xf = xf * chain
		for surface in mesh_node.mesh.get_surface_count():
			var arrays := mesh_node.mesh.surface_get_arrays(surface)
			var material := mesh_node.mesh.surface_get_material(surface) as BaseMaterial3D
			var tint := material.albedo_color if material else Color.WHITE
			var image: Image = material.albedo_texture.get_image() if material and material.albedo_texture else null
			if image and image.is_compressed():
				image.decompress()
			var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var uvs = arrays[Mesh.ARRAY_TEX_UV]
			var index = arrays[Mesh.ARRAY_INDEX]
			var order: PackedInt32Array = index if index != null else PackedInt32Array(range(points.size()))
			for t in range(0, order.size() - 2, 3):
				var tri := [xf * points[order[t]], xf * points[order[t + 1]], xf * points[order[t + 2]]]
				verts.append_array(PackedVector3Array(tri))
				normals.append((tri[1] - tri[0]).cross(tri[2] - tri[0]))
				var color := tint
				if image and uvs != null:
					var uv: Vector2 = (uvs[order[t]] + uvs[order[t + 1]] + uvs[order[t + 2]]) / 3.0
					color *= image.get_pixel(clampi(int(uv.x * image.get_width()), 0, image.get_width() - 1),
						clampi(int(uv.y * image.get_height()), 0, image.get_height() - 1))
				colors.append(color)
	root.free()
	if verts.is_empty():
		push_warning("animal model %s has no mesh: %s stays procedural" % [spec[0], species])
		return []
	var box := AABB(verts[0], Vector3.ZERO)
	for v in verts:
		box = box.expand(v)
	var shift := Vector3(box.get_center().x, box.position.y, box.get_center().z)
	for i in verts.size():
		verts[i] = (verts[i] - shift) / box.size.x
	# The palette's sRGB colours, as the procedural shapes' vertex colours are.
	_animal_models[species] = [verts, colors, normals]
	return _animal_models[species]


## A modelled species' arrays (as animal_arrays builds them), {} without a model. No rig: pose is ignored.
static func _model_arrays(species: String, color: Color, _pose: String, size: float) -> Dictionary:
	if not ANIMAL_MODELS.has(species):
		return {}
	var model := _animal_model(species)
	if model.is_empty():
		return {}
	var spec: Array = ANIMAL_MODELS[species]
	var coat: Color = spec[3]
	var tint := Color(color.r / maxf(coat.r, 0.01), color.g / maxf(coat.g, 0.01), color.b / maxf(coat.b, 0.01)) if coat != Color.WHITE else Color.WHITE
	var k: float = spec[2] * size
	var out := _empty_arrays()
	out["part_now"] = 5
	var verts: PackedVector3Array = model[0]
	for key in ["verts", "shadow"]:
		for f in model[1].size():
			var c: Color = model[1][f] * tint
			_tri(out, verts[f * 3] * k, verts[f * 3 + 1] * k, verts[f * 3 + 2] * k, Color(minf(c.r, 1.0), minf(c.g, 1.0), minf(c.b, 1.0)),
				-model[2][f], key)
	return out


## One mesh per species, coat, pose and detail level; all animals share the
## same smooth organic material and the existing pooled body instances.
## A species with a GLB draws it at every detail, ridden horses too; the procedural shape only without one (or its file missing).
static func animal_arrays(species: String, color: Color, pose: String, size: float, detail := 1) -> Dictionary:
	if ANIMAL_MODELS.has(species):
		var model := _model_arrays(species, color, pose, size)
		if not model.is_empty():
			return model
	var out := _empty_arrays()
	if species in ["small_bird", "pigeon", "crow", "duck", "gull"]:
		var bird_size: float = {"small_bird": 0.3, "pigeon": 0.48, "crow": 0.52, "duck": 0.58, "gull": 0.65}.get(species, 0.4) * size
		var flying := pose.begins_with("fly")
		var body_y := 0.28 if flying else 0.22
		_round_part(out, Vector3(0.0, body_y, 0.0), Vector3(bird_size * 0.48, bird_size * 0.28, bird_size * 0.27), color, 5, detail)
		_round_part(out, Vector3(bird_size * 0.38, body_y + bird_size * 0.18, 0.0), Vector3(bird_size * 0.2, bird_size * 0.2, bird_size * 0.18),
			color.lightened(0.08), 5, detail)
		_round_limb(out, Vector3(bird_size * 0.48, body_y + bird_size * 0.12, 0.0),
			Vector3(bird_size * 0.78, body_y + bird_size * 0.08, 0.0), bird_size * 0.09, 0.005,
			Color8(229, 190, 64) if species in ["duck", "gull"] else Color8(55, 48, 43), 4, detail)
		for side: float in [-1.0, 1.0]:
			var wing_y: float = body_y + (bird_size * 0.38 if pose == "fly_1" else -bird_size * 0.12 if flying else 0.06)
			_round_limb(out, Vector3(0.0, body_y + 0.02, side * bird_size * 0.18),
				Vector3(-bird_size * 0.12, wing_y, side * bird_size * (1.35 if flying else 0.48)),
				bird_size * 0.17, bird_size * 0.025, color.darkened(0.08), 5, detail)
			_round_part(out, Vector3(bird_size * 0.52, body_y + bird_size * 0.2, side * bird_size * 0.105),
				Vector3(0.012, 0.012, 0.012), Color8(32, 30, 28), 3, detail)
			if not flying:
				_round_limb(out, Vector3(-bird_size * 0.1, body_y - bird_size * 0.12, side * bird_size * 0.13),
					Vector3(-bird_size * 0.04, 0.02, side * bird_size * 0.13), 0.017, 0.012, Color8(96, 73, 53), 4, detail)
		_round_part(out, Vector3(-bird_size * 0.5, body_y, 0.0), Vector3(bird_size * 0.22, 0.035, bird_size * 0.18),
			color.darkened(0.12), 5, detail)
		return out
	var dims: Array = {"moose": [3.0, 0.7, 1.9], "roe_deer": [1.25, 0.3, 0.9], "fox": [0.8, 0.18, 0.42],
		"dog": [0.9, 0.23, 0.53], "horse": [2.0, 0.32, 1.45], "hare": [0.5, 0.18, 0.34], "squirrel": [0.32, 0.11, 0.23]}.get(species, [0.9, 0.2, 0.5])
	var hl: float = dims[0] * 0.5 * size
	var hw: float = dims[1] * size
	var shoulder: float = dims[2] * size
	var body_y := shoulder * (0.79 if species in ["moose", "roe_deer", "horse"] else 0.72)
	var leg_top := shoulder * 0.72
	var stride := hl * (0.13 if pose == "walk_a" else -0.13 if pose == "walk_b" else 0.0)
	_round_part(out, Vector3(-hl * 0.12, body_y, 0.0), Vector3(hl * 0.84, shoulder * 0.22, hw), color, 5, detail)
	_round_part(out, Vector3(hl * 0.46, body_y + shoulder * 0.05, 0.0), Vector3(hl * 0.36, shoulder * 0.27, hw * 0.85),
		color.lightened(0.04), 5, detail)
	for x: float in [-hl * 0.64, hl * 0.58]:
		for side: float in [-1.0, 1.0]:
			var z := side * hw * 0.66
			var swing := stride * signf(x) * side
			var hip := Vector3(x, leg_top, z)
			var knee := Vector3(x + swing * 0.45, shoulder * 0.36, z)
			var foot := Vector3(x + swing, 0.06 * size, z)
			var radius := minf(hw * 0.36, shoulder * 0.085)
			_round_limb(out, hip, knee, radius, radius * 0.72, color.darkened(0.08), 5, detail)
			_round_part(out, knee, Vector3(radius * 0.8, radius * 0.8, radius * 0.8), color.darkened(0.08), 5, detail)
			_round_limb(out, knee, foot, radius * 0.7, radius * 0.46, color.darkened(0.12), 5, detail)
			_round_part(out, foot + Vector3(0.035 * size, 0.0, 0.0), Vector3(radius * 1.3, 0.045 * size, radius * 0.7),
				Color8(61, 54, 46) if species in ["moose", "roe_deer", "horse"] else color.darkened(0.23), 4, detail)
	var feeding := pose == "feed"
	var head := Vector3(hl * 0.9, shoulder * (0.5 if feeding else 1.03), 0.0)
	var neck_base := Vector3(hl * 0.55, body_y + shoulder * 0.12, 0.0)
	_round_limb(out, neck_base, head, hw * 0.72, hw * 0.43, color, 5, detail)
	_round_part(out, head, Vector3(hl * 0.25, shoulder * 0.18, hw * 0.55), color.lightened(0.05), 5, detail)
	var muzzle := head + Vector3(hl * (0.22 if species in ["moose", "fox", "dog", "horse"] else 0.14), -shoulder * 0.07, 0.0)
	_round_part(out, muzzle, Vector3(hl * 0.24, shoulder * 0.095, hw * 0.36),
		Color8(225, 215, 197) if species == "fox" else color.lightened(0.08), 5, detail)
	for side: float in [-1.0, 1.0]:
		var ear := head + Vector3(-hl * 0.08, shoulder * 0.17, side * hw * 0.37)
		_round_limb(out, ear, ear + Vector3(-hl * 0.04, shoulder * (0.22 if species in ["hare", "fox", "roe_deer"] else 0.12),
			side * hw * 0.35), hw * 0.15, hw * 0.025, color.darkened(0.1), 5, detail)
		if detail > 0:
			_round_part(out, head + Vector3(hl * 0.1, shoulder * 0.04, side * hw * 0.51),
				Vector3(0.016 * size, 0.018 * size, 0.012 * size), Color8(33, 30, 27), 3, detail)
	if species == "fox":
		_round_limb(out, Vector3(-hl * 0.84, body_y, 0.0), Vector3(-hl * 1.65, body_y - shoulder * 0.08, 0.0),
			hw * 0.38, hw * 0.18, color, 5, detail)
		_round_part(out, Vector3(-hl * 1.66, body_y - shoulder * 0.08, 0.0), Vector3(hl * 0.2, hw * 0.22, hw * 0.19),
			Color8(235, 231, 219), 5, detail)
	elif species in ["dog", "horse", "squirrel"]:
		_round_limb(out, Vector3(-hl * 0.88, body_y, 0.0), Vector3(-hl * 1.4, body_y + shoulder * 0.12, 0.0),
			hw * 0.24, hw * 0.08, color, 5, detail)
	elif species in ["hare", "roe_deer"]:
		_round_part(out, Vector3(-hl * 0.9, body_y, 0.0), Vector3(hl * 0.16, shoulder * 0.13, hw * 0.35),
			Color8(235, 231, 219), 5, detail)
	if species == "moose" and not feeding:
		for side: float in [-1.0, 1.0]:
			var antler := head + Vector3(-hl * 0.05, shoulder * 0.18, side * hw * 0.38)
			var palm := antler + Vector3(-hl * 0.11, shoulder * 0.3, side * hw * 0.7)
			_round_limb(out, antler, palm, 0.05 * size, 0.04 * size, Color8(189, 164, 128), 5, detail)
			for tine in 3:
				_round_limb(out, palm + Vector3(-hl * 0.055 * tine, 0.0, side * hw * 0.1 * tine),
					palm + Vector3(-hl * 0.06 * tine, shoulder * (0.22 + 0.04 * tine), side * hw * (0.14 + 0.18 * tine)),
					0.035 * size, 0.008 * size, Color8(189, 164, 128), 5, detail)
	return out


## One car's mesh arrays, centred at the origin, +x forward: the body,
## wheels, the glasshouse sloping up to the roof, and its extras.
static func car_arrays(length: float, width: float, color: Color, shape: Array, sign: int, lamps := 0, detail := 1) -> Dictionary:
	var out := {"verts": PackedVector3Array(), "colors": PackedColorArray(), "roof_mask": PackedVector2Array(), "shadow": PackedVector3Array(),
		"part": PackedVector2Array(), "part_now": PAINT}
	var hl := length * 0.5
	var hw := width * 0.5
	var van := str(shape[5]) == "door"
	var sill := 1.0 if van else 0.8
	var roof := 1.95 if van else 1.42
	if not van and str(shape[5]) == "rails" and shape[2] > -0.7:
		roof = 1.68  # SUV; estates keep the lower roofline
	elif not van and str(shape[5]) == "stripes":
		roof = 1.29
	elif not van and length < 4.0:
		roof = 1.5
	var tyre := Color8(28, 28, 28)
	out["part_now"] = RUBBER
	for x: float in [hl * 0.64, -hl * 0.64]:
		for y: float in [hw * 0.86, -hw * 0.86]:
			_wheel(out, x, y + signf(y) * 0.05, 0.31, 0.28, tyre, detail)  # 5 cm out past the body
	out["part_now"] = METAL_PAINT
	_car_shell(out, hl, hw, sill, color)
	var top := color.darkened(0.12)
	var glass_front: float = shape[0]
	var roof_front: float = shape[1]
	var roof_rear: float = shape[2]
	var glass_rear: float = minf(shape[3], roof_rear)
	var roof_half: float = shape[4]
	var low := [Vector3(hl * glass_front, sill, -hw * 0.86), Vector3(hl * glass_front, sill, hw * 0.86),
		Vector3(hl * glass_rear, sill, hw * 0.86), Vector3(hl * glass_rear, sill, -hw * 0.86)]
	var high := [Vector3(hl * roof_front, roof - 0.1, -hw * roof_half), Vector3(hl * roof_front, roof - 0.1, hw * roof_half),
		Vector3(hl * roof_rear, roof - 0.1, hw * roof_half), Vector3(hl * roof_rear, roof - 0.1, -hw * roof_half)]
	var roof_edge := [Vector3(high[0].x - 0.1, roof, high[0].z + 0.1), Vector3(high[1].x - 0.1, roof, high[1].z - 0.1),
		Vector3(high[2].x + 0.1, roof, high[2].z - 0.1), Vector3(high[3].x + 0.1, roof, high[3].z + 0.1)]
	var middle := Vector3((glass_front + glass_rear) * hl * 0.5, (sill + roof) * 0.5, 0.0)
	for key in ["verts", "shadow"]:
		for i in 4:  # windshield, right windows, rear window, left windows
			var j := (i + 1) % 4
			var facing: Vector3 = (low[i] + low[j] + high[i] + high[j]) / 4.0 - middle
			out["part_now"] = GLASS_PART
			_quad(out, low[i], low[j], high[j], high[i], CAR_GLASS, facing, key)
		out["part_now"] = METAL_PAINT
		for i in 4:
			var j := (i + 1) % 4
			_quad(out, high[i], high[j], roof_edge[j], roof_edge[i], color, (high[i] + high[j]) * 0.5 - middle, key)
		_quad(out, roof_edge[0], roof_edge[1], roof_edge[2], roof_edge[3], top, Vector3.UP, key)
	# The pillars and window belt are separate narrow metal strips, following
	# each actual glass edge rather than floating rectangular window decals.
	if detail > 0:
		for i in 4:
			var j := (i + 1) % 4
			_round_limb(out, low[i], high[i], 0.023, 0.023, color.darkened(0.3), METAL_PAINT, 0)
			_round_limb(out, low[i], low[j], 0.016, 0.016, color.darkened(0.25), METAL_PAINT, 0)
	# Door seams, handles, mirrors and a fuel cap give a readable scale.
	for side: float in [-1.0, 1.0] if detail > 0 else []:
		var edge := side * hw * 0.97
		for door_x: float in [hl * (glass_front + glass_rear) * 0.5, hl * glass_rear - 0.03]:
			_round_limb(out, Vector3(door_x, 0.35, edge), Vector3(door_x, sill - 0.06, edge), 0.007, 0.007, color.darkened(0.42), PAINT, 0)
		for handle_x: float in [hl * 0.03, hl * glass_rear + 0.13]:
			_car_box(out, handle_x - 0.055, handle_x + 0.055, edge - 0.012, edge + 0.012, sill - 0.16, sill - 0.13, Color8(80, 84, 86))
		_round_part(out, Vector3(hl * glass_front + 0.06, sill + 0.03, side * hw * 0.99), Vector3(0.11, 0.045, 0.10), color.darkened(0.2), METAL_PAINT, 0)
		_round_part(out, Vector3(-hl * 0.72, sill - 0.18, edge), Vector3(0.055, 0.055, 0.008), color.darkened(0.22), PAINT, 0)
		_car_box(out, -hl * 0.88, hl * 0.88, edge - 0.016, edge + 0.016, 0.29, 0.33, Color8(37, 39, 40))
	var flat := func(x0: float, x1: float, y0: float, y1: float, h: float, c: Color) -> void:
		_quad(out, Vector3(x0, h, y0), Vector3(x1, h, y0), Vector3(x1, h, y1), Vector3(x0, h, y1), c, Vector3.UP)
	match str(shape[5]):
		"bed":  # a pickup's open load bed behind the cab
			flat.call(-hl * 0.92, hl * (glass_rear - 0.06), -hw * 0.8, hw * 0.8, sill + 0.01, color.darkened(0.35))
		"rails":
			for y: float in [hw * roof_half * 0.82, -hw * roof_half * 0.82]:
				_car_box(out, hl * roof_rear, hl * roof_front, y - 0.03, y + 0.03, roof, roof + 0.08, color.darkened(0.5))
		"stripes":
			for y: float in [hw * 0.18, -hw * 0.18]:
				flat.call(hl * glass_front, hl * 0.98, y - hw * 0.06, y + hw * 0.06, sill + 0.01, color.lightened(0.55))
	if sign > 0:  # a taxi's roof light, lit while free for a fare
		_car_box(out, -hl * 0.24, -hl * 0.04, -hw * 0.48, hw * 0.48, roof, roof + 0.08, Color8(30, 30, 30))
		out["part_now"] = LAMP if sign == 2 else PAINT
		_car_box(out, -hl * 0.22, -hl * 0.06, -hw * 0.42, hw * 0.42, roof + 0.08, roof + 0.24, CAR_SIGN if sign == 2 else CAR_SIGN.darkened(0.45))
	_car_lamps(out, hl, hw, lamps)
	# Bumpers and grille sit below the lamp assemblies; their depth helps the
	# silhouette read correctly from the front and in the rear-view mirror.
	out["part_now"] = RUBBER
	_car_box(out, hl - 0.04, hl + 0.035, -hw * 0.83, hw * 0.83, 0.28, 0.36, Color8(37, 39, 41))
	_car_box(out, -hl - 0.035, -hl + 0.04, -hw * 0.83, hw * 0.83, 0.28, 0.36, Color8(37, 39, 41))
	if detail > 0:
		_car_box(out, hl + 0.022, hl + 0.032, -hw * 0.42, hw * 0.42, 0.43, 0.54, Color8(27, 30, 32))
		for height: float in [0.46, 0.51]:
			_car_box(out, hl + 0.033, hl + 0.038, -hw * 0.39, hw * 0.39, height, height + 0.008, Color8(115, 123, 125))
	out["part_now"] = PAINT
	return out


## Step 4: the lamps, emissive while lit (car.gdshader's LAMP part): head
## and tail lights by the engine, brighter brake lights, reversing lights,
## the indicators on their side (left -z, right +z) while they blink on.
static func _car_lamps(out: Dictionary, hl: float, hw: float, lamps: int, height := 0.5) -> void:
	var lamp := func(x0: float, x1: float, y_mid: float, half: float, lit: bool, on_color: Color, off_color: Color) -> void:
		out["part_now"] = LAMP if lit else PAINT
		_car_box(out, x0, x1, y_mid - half, y_mid + half, height, height + 0.18, on_color if lit else off_color)
	var on := lamps & LAMPS_ON != 0
	for side: float in [1.0, -1.0]:
		lamp.call(hl - 0.04, hl + 0.02, side * hw * 0.62, 0.16, on, Color(1.0, 0.97, 0.85), Color8(200, 200, 190))
		var brake := lamps & LAMPS_BRAKE != 0
		lamp.call(-hl - 0.02, -hl + 0.04, side * hw * 0.62, 0.16, on or brake,
			Color(1.0, 0.08, 0.04) if brake else Color(0.55, 0.04, 0.02), Color8(120, 30, 25))
		lamp.call(-hl - 0.02, -hl + 0.04, side * 0.15, 0.08, lamps & LAMPS_REVERSE != 0, Color(1.0, 1.0, 0.95), Color8(170, 170, 165))
		var blinking := lamps & (LAMPS_RIGHT if side > 0.0 else LAMPS_LEFT) != 0
		for x0: float in [hl - 0.04, -hl - 0.02]:
			lamp.call(x0, x0 + 0.06, side * (hw - 0.07), 0.06, blinking, Color(1.0, 0.6, 0.05), Color8(150, 105, 40))
	out["part_now"] = PAINT


## An axis-aligned box in the car's own frame: four shaded sides and the
## top, drawn and casting a shadow (the sides' shading turns with the car).
static func _car_box(out: Dictionary, x0: float, x1: float, y0: float, y1: float, bottom: float, top: float, color: Color) -> void:
	var corners := [Vector2(x0, y0), Vector2(x1, y0), Vector2(x1, y1), Vector2(x0, y1)]
	var shades := [baked(0.86), baked(0.80), baked(0.94), baked(0.80)]  # left, front, right, rear
	for key in ["verts", "shadow"]:
		for i in 4:
			var p: Vector2 = corners[i]
			var q: Vector2 = corners[(i + 1) % 4]
			var outward := (p + q) / 2.0 - Vector2(x0 + x1, y0 + y1) / 2.0
			var c := Color(color.r * shades[i], color.g * shades[i], color.b * shades[i])
			_quad(out, to_3d(p, bottom), to_3d(q, bottom), to_3d(q, top), to_3d(p, top), c, to_3d(outward), key)
		_quad(out, to_3d(corners[0], top), to_3d(corners[1], top), to_3d(corners[2], top), to_3d(corners[3], top), color, Vector3.UP, key)
		_quad(out, to_3d(corners[0], bottom), to_3d(corners[1], bottom), to_3d(corners[2], bottom), to_3d(corners[3], bottom),
			color.darkened(0.3), Vector3.DOWN, key)  # the underside: seen in reflections and by secondary rays


static func _car_shell(out: Dictionary, hl: float, hw: float, sill: float, color: Color) -> void:
	var rings := []
	for profile in [[0.24, 0.88, 0.72], [0.29, 0.95, 0.87], [0.42, 0.99, 0.96],
		[sill - 0.16, 1.0, 1.0], [sill - 0.035, 0.96, 0.97], [sill, 0.90, 0.88]]:
		var x: float = hl * profile[1]
		var z: float = hw * profile[2]
		var c := minf(0.24, z * 0.35)
		rings.append([Vector3(x - c, profile[0], -z), Vector3(x, profile[0], -z + c),
			Vector3(x, profile[0], z - c), Vector3(x - c, profile[0], z),
			Vector3(-x + c, profile[0], z), Vector3(-x, profile[0], z - c),
			Vector3(-x, profile[0], -z + c), Vector3(-x + c, profile[0], -z)])
	for key in ["verts", "shadow"]:
		for r in rings.size() - 1:
			for i in 8:
				var j := (i + 1) % 8
				var facing: Vector3 = (rings[r][i] + rings[r][j]) * 0.5
				_quad(out, rings[r][i], rings[r][j], rings[r + 1][j], rings[r + 1][i], color, Vector3(facing.x, 0.0, facing.z), key)
		for i in 8:
			var j := (i + 1) % 8
			_tri(out, Vector3(0.0, sill, 0.0), rings[-1][i], rings[-1][j], color, Vector3.UP, key)
			_tri(out, Vector3(0.0, 0.28, 0.0), rings[0][j], rings[0][i], color.darkened(0.3), Vector3.DOWN, key)


static func _bike_wheel(out: Dictionary, hub: Vector3, radius: float) -> void:
	for i in 16:
		var angle := TAU * i / 16.0
		var next := TAU * (i + 1) / 16.0
		var rim := hub + Vector3(cos(angle) * radius, sin(angle) * radius, 0.0)
		var rim_next := hub + Vector3(cos(next) * radius, sin(next) * radius, 0.0)
		_round_limb(out, rim, rim_next, 0.027, 0.027, Color8(27, 28, 30), RUBBER, 0)
		if i % 2 == 0:
			_round_limb(out, hub, rim, 0.005, 0.005, Color8(150, 155, 158), PAINT, 0)
	_round_part(out, hub, Vector3(0.045, 0.045, 0.045), Color8(107, 111, 114), PAINT, 0)


static func _wheel(out: Dictionary, x: float, y: float, radius: float, width: float, color: Color, detail := 1) -> void:
	var previous: int = out["part_now"]
	out["part_now"] = RUBBER
	var sides := 16 if detail > 0 else 8
	for i in sides:
		var a := float(i) * TAU / sides
		var b := float(i + 1) * TAU / sides
		var p := Vector2(x + cos(a) * radius, sin(a) * radius + radius)
		var q := Vector2(x + cos(b) * radius, sin(b) * radius + radius)
		for key in ["verts", "shadow"]:
			_quad(out, Vector3(p.x, p.y, y - width * 0.5), Vector3(q.x, q.y, y - width * 0.5),
				Vector3(q.x, q.y, y + width * 0.5), Vector3(p.x, p.y, y + width * 0.5), color, Vector3(cos((a + b) * 0.5), sin((a + b) * 0.5), 0.0), key)
			for side: float in [-1.0, 1.0]:
				var face := y + side * width * 0.5
				var rim := radius * 0.57
				var inner_p := Vector3(x + cos(a) * rim, radius + sin(a) * rim, face + side * 0.004)
				var inner_q := Vector3(x + cos(b) * rim, radius + sin(b) * rim, face + side * 0.004)
				_quad(out, Vector3(p.x, p.y, face), Vector3(q.x, q.y, face), inner_q, inner_p,
					color.darkened(0.12), Vector3(0.0, 0.0, side), key)
				if key == "verts" and detail > 0:
					out["part_now"] = PAINT
					_tri(out, Vector3(x, radius, face + side * 0.006), inner_p, inner_q,
						Color8(127, 137, 143) if i % 4 != 0 else Color8(52, 56, 58), Vector3(0.0, 0.0, side), key)
					out["part_now"] = RUBBER
	if detail > 0:
		for side: float in [-1.0, 1.0]:
			_round_part(out, Vector3(x, radius, y + side * (width * 0.5 + 0.009)), Vector3(radius * 0.13, radius * 0.13, 0.009), Color8(58, 62, 64), PAINT, 0)
	out["part_now"] = previous


static func _round_part(out: Dictionary, centre: Vector3, radii: Vector3, color: Color, part := 0, detail := 1) -> void:
	var previous: int = out["part_now"]
	out["part_now"] = part
	var sides := 12 if detail > 0 else 6
	var bands := 6 if detail > 0 else 3
	for key in ["verts", "shadow"]:
		for band in bands:
			var low := -PI * 0.5 + PI * float(band) / bands
			var high := -PI * 0.5 + PI * float(band + 1) / bands
			for i in sides:
				var a := TAU * float(i) / sides
				var b := TAU * float(i + 1) / sides
				var p := centre + Vector3(cos(low) * cos(a) * radii.x, sin(low) * radii.y, cos(low) * sin(a) * radii.z)
				var q := centre + Vector3(cos(low) * cos(b) * radii.x, sin(low) * radii.y, cos(low) * sin(b) * radii.z)
				var r := centre + Vector3(cos(high) * cos(b) * radii.x, sin(high) * radii.y, cos(high) * sin(b) * radii.z)
				var s := centre + Vector3(cos(high) * cos(a) * radii.x, sin(high) * radii.y, cos(high) * sin(a) * radii.z)
				var outward := (p + q + r + s) * 0.25 - centre
				if band == 0:
					_tri(out, centre - Vector3.UP * radii.y, r, s, color, outward, key)
				elif band == bands - 1:
					_tri(out, p, q, centre + Vector3.UP * radii.y, color, outward, key)
				else:
					_quad(out, p, q, r, s, color, outward, key)
	out["part_now"] = previous


static func _round_limb(out: Dictionary, start: Vector3, finish: Vector3, start_radius: float, end_radius: float,
		color: Color, part := 0, detail := 1) -> void:
	var direction := (finish - start).normalized()
	if direction.length_squared() < 0.5:
		return
	var tangent := direction.cross(Vector3.FORWARD if absf(direction.z) < 0.9 else Vector3.RIGHT).normalized()
	var other := direction.cross(tangent)
	var previous: int = out["part_now"]
	out["part_now"] = part
	var sides := 12 if detail > 0 else 6
	for key in ["verts", "shadow"]:
		for i in sides:
			var a := (tangent * cos(TAU * float(i) / sides) + other * sin(TAU * float(i) / sides))
			var b := (tangent * cos(TAU * float(i + 1) / sides) + other * sin(TAU * float(i + 1) / sides))
			_quad(out, start + a * start_radius, start + b * start_radius, finish + b * end_radius, finish + a * end_radius,
				color, (a + b).normalized(), key)
			_tri(out, start, start + b * start_radius, start + a * start_radius, color, -direction, key)
			_tri(out, finish, finish + a * end_radius, finish + b * end_radius, color, direction, key)
	out["part_now"] = previous


## Clip bands from the built jacket triangles so their ends follow both detail levels and breathing.
static func _reflective_strips(out: Dictionary, torso_start: int, scale: float, offset: float) -> void:
	var torso_end: int = out["verts"].size()
	for h: float in [1.03, 1.26]:
		for i in range(torso_start, torso_end, 3):
			var triangle: PackedVector3Array = out["verts"].slice(i, i + 3)
			if minf(triangle[0].x, minf(triangle[1].x, triangle[2].x)) < -0.00001: continue
			for plane: Plane in [Plane(Vector3.UP, (h + offset + 0.015) * scale), Plane(Vector3.DOWN, -(h + offset - 0.015) * scale),
					Plane(Vector3.BACK, 0.19 * scale), Plane(Vector3.FORWARD, 0.19 * scale)]:
				triangle = Geometry3D.clip_polygon(triangle, plane)
				if triangle.size() < 3: break
			for j in range(1, triangle.size() - 1):
				for key in ["verts", "shadow"]:
					_tri(out, triangle[0] + Vector3.RIGHT * 0.001 * scale, triangle[j] + Vector3.RIGHT * 0.001 * scale,
						triangle[j + 1] + Vector3.RIGHT * 0.001 * scale, Color8(225, 230, 218), Vector3.RIGHT, key)


static func _garment_torso(out: Dictionary, centre_y: float, scale: float, color: Color, jacket: bool, build: float, detail: int, tall := 1.0) -> void:
	var sides := 12 if detail > 0 else 6
	var rings := []
	for profile in [[-0.29, 0.12, 0.17], [-0.2, 0.14, 0.19], [0.0, 0.17, 0.22], [0.18, 0.16, 0.24], [0.29, 0.10, 0.13]]:
		var ring := []
		for i in sides:
			var angle := TAU * float(i) / sides
			ring.append(Vector3(cos(angle) * float(profile[1]) * scale * build * (1.12 if jacket else 1.0),
				centre_y + float(profile[0]) * scale * tall, sin(angle) * float(profile[2]) * scale * build * (1.09 if jacket else 1.0)))
		rings.append(ring)
	for key in ["verts", "shadow"]:
		for r in rings.size() - 1:
			for i in sides:
				var j := (i + 1) % sides
				var facing: Vector3 = (rings[r][i] + rings[r][j]) * 0.5
				_quad(out, rings[r][i], rings[r][j], rings[r + 1][j], rings[r + 1][i], color,
					Vector3(facing.x, 0.0, facing.z), key)
		for i in sides:
			var j := (i + 1) % sides
			_tri(out, Vector3(0.0, centre_y + 0.29 * scale, 0.0), rings[-1][i], rings[-1][j], color, Vector3.UP, key)
			_tri(out, Vector3(0.0, centre_y - 0.29 * scale, 0.0), rings[0][j], rings[0][i], color, Vector3.DOWN, key)


static func _garment_skirt(out: Dictionary, offset: float, scale: float, color: Color, detail: int) -> void:
	var sides := 12 if detail > 0 else 6
	for key in ["verts", "shadow"]:
		for i in sides:
			var a := TAU * float(i) / sides
			var b := TAU * float(i + 1) / sides
			var top_a := Vector3(cos(a) * 0.15, 0.96, sin(a) * 0.17) * scale + Vector3.UP * offset
			var top_b := Vector3(cos(b) * 0.15, 0.96, sin(b) * 0.17) * scale + Vector3.UP * offset
			var hem_a := Vector3(cos(a) * 0.25, 0.61, sin(a) * 0.28) * scale + Vector3.UP * offset
			var hem_b := Vector3(cos(b) * 0.25, 0.61, sin(b) * 0.28) * scale + Vector3.UP * offset
			_quad(out, hem_a, hem_b, top_b, top_a, color, (hem_a + hem_b) * 0.5, key)
			_tri(out, Vector3(0.0, 0.61 * scale + offset, 0.0), hem_b, hem_a, color.darkened(0.1), Vector3.DOWN, key)


## One chunk's mesh arrays (any thread): {"verts", "colors", "lit" (the
## lit windows' verts), "stats"}.
const DEM_GAP_SCALE := 3.0  # DEM drape: flat-layer heights below 0.05 m scaled by this
const DEM_GAP_LIFT := 0.10  # and those above lifted by this (continuous at 0.05)


## The DEM drape's lift of a road-mesh height `y` (build() and road_surface_height share it).
static func road_lift(y: float) -> float:
	return y * DEM_GAP_SCALE if y < 0.05 else y + DEM_GAP_LIFT

static func build(buildings: Array, styles: Array, origin: Vector2, sites: Array = [], landmarks: Array = [], ground := {}) -> Dictionary:
	var out := {"verts": PackedVector3Array(), "colors": PackedColorArray(), "roof_mask": PackedVector2Array(), "lit": PackedVector3Array(),
		"wall_uv": PackedVector2Array(), "window": PackedFloat32Array(),  # the shader's windows (building_snow.gdshader)
		"arena": PackedVector3Array(), "shadow": PackedVector3Array(), "glass": PackedVector3Array(), "glass_colors": PackedColorArray(),
		"ground": PackedVector3Array(), "ground_colors": PackedColorArray(),
		"deck": PackedVector3Array(), "deck_colors": PackedColorArray(),  # step 5: solid structures that cast (bridges, fences, shelters)
		"canopy": PackedVector3Array(), "canopy_colors": PackedColorArray(),  # step 5: see-through open roofs
		"road": PackedVector3Array(), "road_colors": PackedColorArray(), "road_uv": PackedVector2Array(), "road_uv2": PackedVector2Array(),
		"stats": {"buildings": 0, "walls": 0, "windows": 0, "lit": 0, "triangles": 0}}
	if not ground.is_empty():
		_ground(out, ground)
	for i in buildings.size():
		var footprint: PackedVector2Array = buildings[i]
		if footprint.size() >= 3 and not Geometry2D.triangulate_polygon(footprint).is_empty():
			_building(out, footprint, styles[i] if i < styles.size() else [], origin)
	for site in sites:
		_crane(out, site, origin)
	for landmark in landmarks:  # [layer position, angle, spec]
		_landmark(out, landmark[0], landmark[1], landmark[2])
	var grid: Dictionary = ground.get("ground_heights", {})
	var smooth := {}  # key -> per-triangle flag: 1 = flat layer, terrain normals
	if not grid.is_empty():  # DEM terrain: every vertex onto the ground under it (decks keep their DECK_M above it)
		# ponytail: per vertex - a tall building's roof follows the slope and big flat areas stay planar between
		# their corners; per-building base height and a gridded ground mesh if hills show it
		# the flat layers span whole chunks and long road segments: split them to the DEM grid first, or
		# the plane between far corners cuts over the roads in a dip
		split_to_terrain(out, "ground", ["ground_colors"], grid)
		split_to_terrain(out, "road", ["road_colors", "road_uv", "road_uv2"], grid)
		_terrain_grid(out, ground["rect"])  # after the split: its cells are already grid-sized
		for key in ["verts", "shadow", "lit", "glass", "arena", "ground", "deck", "canopy", "road"]:
			var verts: PackedVector3Array = out[key]
			var spread: bool = key in ["ground", "road"]
			if spread:  # flat-layer triangles (level, < 0.05 m up) take the terrain's smooth normals; kerb walls stay sharp
				var flat := PackedByteArray()
				flat.resize(verts.size() / 3)
				for t in flat.size():
					var y := verts[t * 3].y
					flat[t] = 1 if y < 0.05 and verts[t * 3 + 1].y == y and verts[t * 3 + 2].y == y else 0
				smooth[key] = flat
			for i in verts.size():
				if spread:  # ponytail: the mm layer gaps x3 (roads 4-8 cm up) over the cm a 20 m facet misses the ground by; x4 if z-fighting
					verts[i].y = road_lift(verts[i].y)
				var at := Vector2(verts[i].x, verts[i].z)
				verts[i].y += terrain_mesh_height(grid, at) if spread else ground_height(grid, at)
			out[key] = verts
	# The per-vertex loops run here, on the worker, not in meshes() on the main thread.
	var normals := {}
	var gradients := PackedVector2Array() if smooth.is_empty() else terrain_gradients(grid)
	for key in ["verts", "shadow", "lit", "glass", "arena", "ground", "deck", "canopy", "road"]:
		normals[key] = flat_normals(out[key])
		if smooth.has(key):
			var verts: PackedVector3Array = out[key]
			var flat: PackedByteArray = smooth[key]
			var n: PackedVector3Array = normals[key]
			for i in verts.size():
				if flat[i / 3]:
					n[i] = terrain_normal(grid, Vector2(verts[i].x, verts[i].z), gradients)
			normals[key] = n
	for part: Dictionary in out.get("prop_surfaces", {}).values():
		for i in part.verts.size():
			var point := Vector2(part.verts[i].x, part.verts[i].z)
			part.verts[i].y += ground_height(grid, point)
			if not grid.is_empty():
				var up := terrain_normal(grid, point, gradients)
				var gradient := Vector2(-up.x / up.y, -up.z / up.y)
				var normal: Vector3 = part.normals[i]
				part.normals[i] = Vector3(normal.x-gradient.x*normal.y, normal.y, normal.z-gradient.y*normal.y).normalized()
				var tangent := Vector3(part.tangents[i*4],part.tangents[i*4+1],part.tangents[i*4+2])
				tangent.y += gradient.dot(Vector2(tangent.x,tangent.z))
				tangent = tangent.normalized()
				for k in 3: part.tangents[i*4+k] = tangent[k]
	out["normals"] = normals
	out["lit_colors"] = lit_colors(out["lit"])
	out["stats"]["triangles"] = (out["verts"].size() + out["lit"].size() + out["glass"].size() + out["ground"].size() + out["road"].size()) / 3
	out["level_roads"] = _level_roads(ground.get("level_roads", []), grid)
	for part: Dictionary in out["level_roads"].values():
		out["stats"]["triangles"] += part["ground"].size() / 3
	return out


## Server-supplied covered roads, separated by map level. Geometry preparation
## stays on the chunk worker; meshes use the same bounded upload steps as roads.
static func _level_roads(rows: Array, grid: Dictionary) -> Dictionary:
	var levels := {}
	for row: Array in rows:
		var points: PackedVector2Array = row[1]
		var half := maxf(0.3, float(row[2]))
		var sampled := PackedVector2Array()
		for i in points.size() - 1:
			var length := points[i].distance_to(points[i + 1])
			var count := maxi(1, ceili(length / DECK_STEP_M))
			for step in count:
				sampled.append(points[i].lerp(points[i + 1], float(step) / count))
		if not points.is_empty():
			sampled.append(points[-1])
		var seen := {}
		for value in row[0]:
			var level := int(value)
			if seen.has(level):
				continue
			seen[level] = true
			if not levels.has(level):
				levels[level] = {"road": PackedVector3Array(), "road_colors": PackedColorArray(),
					"road_uv": PackedVector2Array(), "road_uv2": PackedVector2Array()}
			var part: Dictionary = levels[level]
			_road_strip(part, sampled, half, level * DECK_M + ROAD_M, row[3])
	for part: Dictionary in levels.values():
		part["ground"] = part["road"]
		part["ground_colors"] = part["road_colors"]
		for key in ["road", "road_colors", "road_uv", "road_uv2"]:
			part.erase(key)
		for i in part["ground"].size():
			var vertex: Vector3 = part["ground"][i]
			vertex.y += ground_height(grid, Vector2(vertex.x, vertex.z))
			part["ground"][i] = vertex
		part["normals"] = flat_normals(part["ground"])
	return levels


## The chunk's mesh instances (main thread): the buildings and their lit
## windows, both in the one building view.
static func meshes(arrays: Dictionary) -> Array:
	var instances: Array = []
	for step: Callable in mesh_steps(arrays):
		instances.append_array(step.call())
	return instances


## meshes() one surface at a time: each Callable makes one ArrayMesh and
## returns its instances, so the main thread can spread a chunk over frames.
static func mesh_steps(arrays: Dictionary) -> Array:
	var steps: Array = []
	for level in arrays.get("level_roads", {}):
		var part: Dictionary = arrays["level_roads"][level]
		for r: Vector2i in _pieces(part["ground"].size()):
			steps.append(func():
				var node := _instance(_mesh(_cut(part["ground"], r), _cut(part["ground_colors"], r), PackedVector2Array(),
					PackedVector2Array(), PackedFloat32Array(), PackedVector2Array(), false, _cut(part["normals"], r)), _shared["level_road"], LAYER_BUILDINGS)
				node.set_meta("map_level", int(level))
				node.visible = int(level) == 0
				return [node])
	for part: Dictionary in arrays.get("prop_surfaces", {}).values():
		for r: Vector2i in _pieces(part.verts.size()):
			steps.append(func():
				var data := []
				data.resize(Mesh.ARRAY_MAX)
				data[Mesh.ARRAY_VERTEX] = _cut(part.verts, r)
				data[Mesh.ARRAY_NORMAL] = _cut(part.normals, r)
				data[Mesh.ARRAY_TEX_UV] = _cut(part.uv, r)
				data[Mesh.ARRAY_TANGENT] = _cut(part.tangents, r, 4)
				var mesh := ArrayMesh.new()
				mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, data)
				var node := _instance(mesh, part.material, LAYER_BUILDINGS)
				node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
				node.set_meta("prop_material", part.material.resource_name)
				if arrays.has("shelter_placements"): node.set_meta("shelter_placements", arrays.shelter_placements)
				return [node])
	for r in _pieces(arrays.get("ground", PackedVector3Array()).size()):
		steps.append(func(): return [_instance(_mesh(_cut(arrays["ground"], r), _cut(arrays["ground_colors"], r), PackedVector2Array(), PackedVector2Array(), PackedFloat32Array(), PackedVector2Array(), false, _cut(_n(arrays, "ground"), r)), _shared["ground"], LAYER_BUILDINGS)])
	if not arrays.get("deck", PackedVector3Array()).is_empty():
		steps.append(func():
			var deck := _instance(_mesh(arrays["deck"], arrays["deck_colors"], PackedVector2Array(), PackedVector2Array(), PackedFloat32Array(), PackedVector2Array(), false, _n(arrays, "deck")), _shared["ground"], LAYER_BUILDINGS)
			deck.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			return [deck])
	if not arrays.get("canopy", PackedVector3Array()).is_empty():
		steps.append(func():
			var roof_mesh := _mesh(arrays["canopy"], arrays["canopy_colors"], PackedVector2Array(), PackedVector2Array(), PackedFloat32Array(), PackedVector2Array(), false, _n(arrays, "canopy"))
			var roof_shadow := _instance(roof_mesh, _shared["caster"], LAYER_BUILDINGS)  # its shade is solid
			roof_shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
			return [_instance(roof_mesh, _shared["glass"], LAYER_BUILDINGS), roof_shadow])  # see-through: the taxi and the pumps show under it
	for r in _pieces(arrays.get("road", PackedVector3Array()).size()):
		steps.append(func(): return [_instance(_mesh(_cut(arrays["road"], r), _cut(arrays["road_colors"], r), _cut(arrays["road_uv"], r), PackedVector2Array(), PackedFloat32Array(),
			_cut(arrays["road_uv2"], r), false, _cut(_n(arrays, "road"), r)), _shared.get("road", _shared["ground"]), LAYER_BUILDINGS)])
	if not arrays.get("glass", PackedVector3Array()).is_empty():
		steps.append(func(): return [_instance(_mesh(arrays["glass"], arrays["glass_colors"], PackedVector2Array(), PackedVector2Array(), PackedFloat32Array(), PackedVector2Array(), false, _n(arrays, "glass")), _shared["glass"], LAYER_BUILDINGS)])
	if arrays["verts"].is_empty():
		return steps
	for r in _pieces(arrays["verts"].size()):
		steps.append(func():
			var drawn := _instance(_mesh(_cut(arrays["verts"], r), _cut(arrays["colors"], r), _cut(arrays["roof_mask"], r), _cut(arrays.get("wall_uv", PackedVector2Array()), r),
				_cut(arrays.get("window", PackedFloat32Array()), r, 4), PackedVector2Array(), false, _cut(_n(arrays, "verts"), r)), _shared["material"], LAYER_BUILDINGS)
			drawn.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			return [drawn])
	for r in _pieces(arrays["lit"].size()):
		steps.append(func():
			var colors: PackedColorArray = arrays["lit_colors"] if arrays.has("lit_colors") else lit_colors(arrays["lit"])
			return [_instance(_mesh(_cut(arrays["lit"], r), _cut(colors, r), PackedVector2Array(), PackedVector2Array(), PackedFloat32Array(), PackedVector2Array(), false, _cut(_n(arrays, "lit"), r)), _shared["lit"], LAYER_BUILDINGS)])
	if not arrays["arena"].is_empty():
		steps.append(func():
			var colors := PackedColorArray()
			colors.resize(arrays["arena"].size())
			colors.fill(WINDOW_LIT_NIGHT)
			return [_instance(_mesh(arrays["arena"], colors, PackedVector2Array(), PackedVector2Array(), PackedFloat32Array(), PackedVector2Array(), false, _n(arrays, "arena")), _shared["arena"], LAYER_BUILDINGS)])
	return steps


## A surface's vertex ranges for mesh_steps: one ArrayMesh per range, so no
## single main-thread step uploads a whole dense chunk (5-6 ms measured).
## ponytail: fixed size; more pieces = more draw calls on dense chunks.
const MESH_STEP_VERTS := 24000  # a multiple of 3: whole triangles


static func _pieces(count: int) -> Array:
	var ranges: Array = []
	for start in range(0, count, MESH_STEP_VERTS):
		ranges.append(Vector2i(start, mini(count, start + MESH_STEP_VERTS)))
	return ranges


## One vertex range of a per-vertex array (`per` values a vertex); an array
## that isn't per-vertex (empty, or absent) is passed through as it is.
static func _cut(values, r: Vector2i, per := 1):
	var count: int = values.size()
	if count == 0 or count % per != 0 or count / per < r.y:
		return values
	if r.x == 0 and r.y * per == count:
		return values
	return values.slice(r.x * per, r.y * per)


static func _n(arrays: Dictionary, key: String) -> PackedVector3Array:
	return arrays.get("normals", {}).get(key, PackedVector3Array())


## Lit windows: warm, each a little brighter or dimmer (deterministic).
static func lit_colors(lit: PackedVector3Array) -> PackedColorArray:
	var colors := PackedColorArray()
	colors.resize(lit.size())
	for i in colors.size():
		var shade := 0.82 + 0.18 * BS.unit(float(i / 6) * 0.61803 + lit[i - i % 6].x * 0.013)
		colors[i] = Color(WINDOW_LIT_NIGHT.r * shade, WINDOW_LIT_NIGHT.g * shade, WINDOW_LIT_NIGHT.b * shade)
	return colors


static var _shared := {"material": _make_material(), "lit": _make_material(true), "arena": _make_material(true), "level_road": _make_level_road_material(),
	"caster": _caster_material(),  # the shadows-only prisms: any opaque material casts (the unshaded shader didn't)
	"glass": _glass_material(), "ground": _surface_shader(preload("res://ground.gdshader")),
	"road": _surface_shader(preload("res://road.gdshader")), "car": _surface_shader(preload("res://car.gdshader")),
	"organic": _surface_shader(preload("res://character.gdshader"))}


static func _surface_shader(shader: Shader) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = shader
	return material


## Greenhouse glass: alpha-blended vertex colours, both faces (the far
## panes show through the near ones), times the ambient light (set_light).
static func _glass_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.vertex_color_use_as_albedo = true
	return m


static func _caster_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.cull_mode = BaseMaterial3D.CULL_DISABLED  # the prisms' winding doesn't matter
	return m


static func _mesh(verts: PackedVector3Array, colors: PackedColorArray, roof_mask := PackedVector2Array(),
		wall_uv := PackedVector2Array(), window := PackedFloat32Array(), part := PackedVector2Array(), smooth := false,
		normals := PackedVector3Array()) -> ArrayMesh:
	var surface := []
	surface.resize(Mesh.ARRAY_MAX)
	surface[Mesh.ARRAY_VERTEX] = verts
	surface[Mesh.ARRAY_NORMAL] = normals if normals.size() == verts.size() and not verts.is_empty() \
		else smooth_normals(verts, colors) if smooth else flat_normals(verts)
	if part.size() == verts.size():
		surface[Mesh.ARRAY_TEX_UV2] = part
	if not colors.is_empty():
		surface[Mesh.ARRAY_COLOR] = colors
	if not roof_mask.is_empty():
		surface[Mesh.ARRAY_TEX_UV] = roof_mask
	var flags := 0
	if wall_uv.size() == verts.size() and window.size() == verts.size() * 4:
		surface[Mesh.ARRAY_TEX_UV2] = wall_uv
		surface[Mesh.ARRAY_CUSTOM0] = window
		flags = Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, surface, [], {}, flags)
	return mesh


static func smooth_normals(verts: PackedVector3Array, colors: PackedColorArray) -> PackedVector3Array:
	var normals := flat_normals(verts)
	var sums := {}
	for i in verts.size():
		var p := verts[i]
		var key := Vector4i(roundi(p.x * 10000.0), roundi(p.y * 10000.0), roundi(p.z * 10000.0), colors[i].to_rgba32())
		sums[key] = sums.get(key, Vector3.ZERO) + normals[i]
	for i in verts.size():
		var p := verts[i]
		var key := Vector4i(roundi(p.x * 10000.0), roundi(p.y * 10000.0), roundi(p.z * 10000.0), colors[i].to_rgba32())
		normals[i] = sums[key].normalized()
	return normals


## Each triangle's outward normal: _tri winds (b - a) x (c - a) inward
## (Godot's clockwise front faces), so the outward side is its negative.
static func flat_normals(verts: PackedVector3Array) -> PackedVector3Array:
	var normals := PackedVector3Array()
	normals.resize(verts.size())
	for i in range(0, verts.size() - 2, 3):
		var n := -(verts[i + 1] - verts[i]).cross(verts[i + 2] - verts[i]).normalized()
		normals[i] = n
		normals[i + 1] = n
		normals[i + 2] = n
	return normals


static func _instance(mesh: ArrayMesh, material: Material, layer: int) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.material_override = material
	node.layers = layer
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return node


## One triangle, wound so its front faces `facing` (the outward normal):
## Godot's front faces are clockwise, i.e. (b - a) x (c - a) points away.
## Footprints come either way round, so the winding is decided here, once.
static func _tri(out: Dictionary, a: Vector3, b: Vector3, c: Vector3, color: Color, facing: Vector3, key := "verts",
		uvs := PackedVector2Array(), window := Vector4.ZERO) -> void:
	var normal := (b - a).cross(c - a)
	if uvs.size() != 3:
		uvs = PackedVector2Array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
	if normal.dot(facing) > 0.0:
		var t := b
		b = c
		c = t
		uvs = PackedVector2Array([uvs[0], uvs[2], uvs[1]])
		normal = -normal
	out[key].append_array(PackedVector3Array([a, b, c]))
	if key != "verts":
		return
	if out.has("wall_uv"):  # the building meshes (not glass): every vertex, windows or not
		out["wall_uv"].append_array(uvs)
		for i in 3:
			out["window"].append_array(PackedFloat32Array([window.x, window.y, window.z, window.w]))
	out["colors"].append_array(PackedColorArray([color, color, color]))
	if out.has("part"):  # a car: the part's material (car.gdshader)
		var part := Vector2(out["part_now"], 0.0)
		out["part"].append_array(PackedVector2Array([part, part, part]))
	var shade := baked(0.90 if facing.y > 0.5 and Vector2(-normal.x, -normal.z).dot(LIGHT) < -0.001 else 1.0)
	var mask := Vector2(1.0 if facing.y > 0.5 else 0.0, shade)
	out["roof_mask"].append_array(PackedVector2Array([mask, mask, mask]))


static func _quad(out: Dictionary, a: Vector3, b: Vector3, c: Vector3, d: Vector3, color: Color, facing: Vector3, key := "verts",
		uvs := PackedVector2Array(), window := Vector4.ZERO) -> void:
	if uvs.size() == 4:
		_tri(out, a, b, c, color, facing, key, PackedVector2Array([uvs[0], uvs[1], uvs[2]]), window)
		_tri(out, a, c, d, color, facing, key, PackedVector2Array([uvs[0], uvs[2], uvs[3]]), window)
		return
	_tri(out, a, b, c, color, facing, key)
	_tri(out, a, c, d, color, facing, key)


static func _polygon(out: Dictionary, polygon: PackedVector2Array, heights: PackedFloat32Array, color: Color) -> void:
	var triangles := Geometry2D.triangulate_polygon(polygon)
	for t in range(0, triangles.size(), 3):
		_tri(out, to_3d(polygon[triangles[t]], heights[triangles[t]]), to_3d(polygon[triangles[t + 1]], heights[triangles[t + 1]]),
			to_3d(polygon[triangles[t + 2]], heights[triangles[t + 2]]), color, Vector3.UP)


static func _building(out: Dictionary, footprint: PackedVector2Array, style: Array, origin: Vector2) -> void:
	var roof_color := Color8(int(style[0][0]), int(style[0][1]), int(style[0][2])) if style.size() > 0 else Color8(83, 86, 87)
	var height: float = style[2] if style.size() > 2 else 8.0
	var wall_color := Color8(int(style[4][0]), int(style[4][1]), int(style[4][2])) if style.size() > 4 else Color8(139, 139, 137)
	var floors: int = maxi(1, int(style[5]) if style.size() > 5 else roundi(height / 3.0))
	var category: int = int(style[6]) if style.size() > 6 else 0
	var wood := category == CATEGORY_WOOD_HOUSE  # a cabin: a house's windows on plank walls (the shader's grain)
	if wood:
		category = 1
	var shop_state: int = int(style[8]) if style.size() > 8 else -1
	var arena := style.size() > 7 and int(style[7]) == 1
	var gabled := style.size() > 1 and int(style[1]) >= 1
	var steep := style.size() > 1 and int(style[1]) == 2  # a church
	var outward_sign := -1.0 if BS.signed_area(footprint) > 0.0 else 1.0
	if style.size() > 7 and int(style[7]) == 2:
		_glasshouse(out, footprint, height, gabled, outward_sign)
		return
	var centre := Vector2.ZERO
	for p in footprint:
		centre += p
	centre /= footprint.size()
	var seed_base := roundf(centre.x + origin.x) * 0.0001 + roundf(-centre.y + origin.y) * 0.00013
	out["stats"]["buildings"] += 1
	# Every wall: the camera decides which ones show.
	for i in footprint.size():
		var a := footprint[i]
		var b := footprint[(i + 1) % footprint.size()]
		var edge := b - a
		if edge.length_squared() < 1e-6:
			continue
		var normal := Vector2(-edge.y, edge.x).normalized() * outward_sign
		var shade := baked(0.72 + 0.28 * clampf(normal.dot(LIGHT.normalized()) * 0.5 + 0.5, 0.0, 1.0))
		var wall_shade := Color(wall_color.r * shade, wall_color.g * shade, wall_color.b * shade)
		out["stats"]["walls"] += 1
		if arena:  # their windows light up with a match (set_arena_lights): geometry, as before
			_quad(out, to_3d(a), to_3d(b), to_3d(b, height), to_3d(a, height), wall_shade, to_3d(normal))
			_windows(out, a, b, normal, height, floors, category, seed_base + i * 7.13, arena)
			continue
		# The windows are the wall shader's (building_snow.gdshader): metres on the wall, and its window grid.
		var length := a.distance_to(b)
		var count := window_count(length, category)
		out["stats"]["windows"] += count * (1 if category == CATEGORY_RETAIL_HALL else ceili(floors / 2.0) if category == 1 else floors)
		_quad(out, to_3d(a), to_3d(b), to_3d(b, height), to_3d(a, height), wall_shade, to_3d(normal), "verts",
			PackedVector2Array([Vector2(0.0, 0.0), Vector2(length, 0.0), Vector2(length, height), Vector2(0.0, height)]),
			Vector4(length, minf(3.2, height / floors) if category == CATEGORY_RETAIL_HALL else height / floors,
				count + 1000 * (CATEGORY_WOOD_HOUSE if wood else category) + 10000 * (shop_state + 1), seed_base + i * 7.13))
	_doors(out, footprint, style[3] if style.size() > 3 else [], outward_sign, height, floors, origin)
	_shadow_prism(out["shadow"], footprint, height)
	if gabled:
		_gabled(out, footprint, height, roof_color, wall_color, steep)
	else:
		var heights := PackedFloat32Array()
		heights.resize(footprint.size())
		heights.fill(height)
		_polygon(out, footprint, heights, roof_color)
		if category != CATEGORY_WALL:
			_roof_details(out, footprint, height, floors, roof_color, wall_color, seed_base)


## A greenhouse (static_world.is_glasshouse): walls and roof of see-through
## glass in their own mesh (_shared["glass"]), the ground and cars showing
## through. No windows or doors, and no shadow prism: glass casts none.
const GLASS := Color(0.86, 0.95, 0.90, 0.3)

static func _glasshouse(out: Dictionary, footprint: PackedVector2Array, height: float, gabled: bool, outward_sign: float) -> void:
	var glass := {"verts": PackedVector3Array(), "colors": PackedColorArray(), "roof_mask": PackedVector2Array()}
	for i in footprint.size():
		var a := footprint[i]
		var b := footprint[(i + 1) % footprint.size()]
		var edge := b - a
		if edge.length_squared() < 1e-6:
			continue
		var normal := Vector2(-edge.y, edge.x).normalized() * outward_sign
		var shade := baked(0.85 + 0.15 * clampf(normal.dot(LIGHT.normalized()) * 0.5 + 0.5, 0.0, 1.0))
		_quad(glass, to_3d(a), to_3d(b), to_3d(b, height), to_3d(a, height), Color(GLASS.r * shade, GLASS.g * shade, GLASS.b * shade), to_3d(normal))
	if gabled:
		_gabled(glass, footprint, height, GLASS, GLASS)
	else:
		var heights := PackedFloat32Array()
		heights.resize(footprint.size())
		heights.fill(height)
		_polygon(glass, footprint, heights, GLASS)
	for i in glass["colors"].size():  # the shading above drops alpha: every pane the same glass
		var color: Color = glass["colors"][i]
		color.a = GLASS.a
		glass["colors"][i] = color
	out["glass"].append_array(glass["verts"])
	out["glass_colors"].append_array(glass["colors"])
	out["stats"]["buildings"] += 1


## A tower crane on a construction site (its fence ring) big enough for
## one: a yellow mast, the jib swung to a position-seeded angle and sized
## to the site, the counter-jib with its concrete weights and the cab.
## Casts its shadow like a building.
const CRANE_YELLOW := Color8(235, 185, 30)
const MIN_CRANE_SITE_M2 := 600.0

static func _crane(out: Dictionary, site: PackedVector2Array, origin: Vector2) -> void:
	if site.size() < 3 or absf(BS.signed_area(site)) < MIN_CRANE_SITE_M2:
		return
	var centre := Vector2.ZERO
	for p in site:
		centre += p
	centre /= site.size()
	var reach := 0.0
	for p in site:
		reach = maxf(reach, centre.distance_to(p))
	var seed := BS.unit(roundf(centre.x + origin.x) * 0.0007 + roundf(origin.y - centre.y) * 0.0011)
	var height := 28.0 + 16.0 * seed
	var jib := clampf(reach * 0.9, 18.0, 50.0)
	var d := Vector2.from_angle(TAU * BS.unit(seed * 7.31 + 0.17))
	_box(out, centre - d * 1.0, centre + d * 1.0, 1.0, 0.0, height + 3.0, CRANE_YELLOW)  # the mast
	_box(out, centre, centre + d * jib, 0.7, height, height + 1.4, CRANE_YELLOW)  # the jib
	_box(out, centre, centre - d * jib * 0.3, 0.8, height, height + 1.0, CRANE_YELLOW)  # the counter-jib
	_box(out, centre - d * jib * 0.3, centre - d * (jib * 0.3 - 3.0), 1.3, height - 1.5, height + 1.2, Color8(150, 150, 145))  # its weights
	_box(out, centre + d * 1.0, centre + d * 3.0, 1.0, height - 2.5, height, Color8(60, 70, 80))  # the cab
	out["stats"]["cranes"] = out["stats"].get("cranes", 0) + 1


## A named landmark's 3D shapes (assets/landmarks.json): boxes and cylinders
## (cones, frustums) in metres from its point, times its scale, drawn and
## casting the sun's shadow like a building. Its 2D shapes are map_chunk's.
const LANDMARK_SEGMENTS := 12

static func _landmark(out: Dictionary, at: Vector2, angle: float, spec: Dictionary) -> void:
	var scale := float(spec.get("scale", 1.0))
	var turn := Transform2D(deg_to_rad(float(spec.get("heading_deg", 0.0))) - angle, at) * Transform2D.IDENTITY.scaled(Vector2(scale, scale))
	for shape: Array in spec.get("shapes", []):
		var colour := Color.html(str(shape[-1]))
		match str(shape[0]):
			"box":  # [x, y, width, depth, bottom, top]
				var along := turn.basis_xform(Vector2(float(shape[3]) / 2.0, 0.0))
				var centre := turn * Vector2(shape[1], shape[2])
				_box(out, centre - along, centre + along, float(shape[4]) * scale / 2.0, float(shape[5]) * scale, float(shape[6]) * scale, colour)
			"cylinder":  # [x, y, bottom radius, top radius, bottom, top]
				_frustum(out, turn * Vector2(shape[1], shape[2]), float(shape[3]) * scale, float(shape[4]) * scale,
					float(shape[5]) * scale, float(shape[6]) * scale, colour)


static func _frustum(out: Dictionary, centre: Vector2, r_bottom: float, r_top: float, bottom: float, top: float, color: Color) -> void:
	for key in ["verts", "shadow"]:
		for i in LANDMARK_SEGMENTS:
			var u := Vector2.from_angle(TAU * i / LANDMARK_SEGMENTS)
			var v := Vector2.from_angle(TAU * (i + 1) / LANDMARK_SEGMENTS)
			var outward := (u + v).normalized()
			var shade := baked(0.72 + 0.28 * clampf(outward.dot(LIGHT.normalized()) * 0.5 + 0.5, 0.0, 1.0))
			var lit := Color(color.r * shade, color.g * shade, color.b * shade)
			_tri(out, to_3d(centre + u * r_bottom, bottom), to_3d(centre + v * r_bottom, bottom), to_3d(centre + v * r_top, top), lit, to_3d(outward), key)
			if r_top > 0.0:
				_tri(out, to_3d(centre + u * r_bottom, bottom), to_3d(centre + v * r_top, top), to_3d(centre + u * r_top, top), lit, to_3d(outward), key)
				_tri(out, to_3d(centre, top), to_3d(centre + u * r_top, top), to_3d(centre + v * r_top, top), color, Vector3.UP, key)


## A face's baked directional shading: none where real lights shade it.
static func baked(_shade: float) -> float:
	return 1.0


## rtx-scene-readiness step 1: a chunk's ground plane and its roads as flat
## ribbons just above it (square caps close the bends), the more important
## roads a little higher so crossings don't flicker. Flat colours for now:
## materials, markings and wetness are step 3.
## Step 3: landuse, parking and water under the roads, in the 2D layers'
## order (a little higher each: no flicker where they overlap); roads, their
## centre lines, crossings, bumps, puddles and open water in the road mesh
## (road.gdshader: patterns, wetness, puddles, snow); raised islands and
## curbs. Everything flat stays within 4 cm of the ground, under the tyres.
const DASH_M := 3.0  # a dashed centre line: 3 m paint, 3 m gap
const MARKING_HALF_M := 0.1  # a 0.2 m line: thinner vanishes under a pixel at the default zoom
const AREAS_TOP_M := 0.010  # the landuse, parking and water layers between 0.002 m and this
const ROAD_M := 0.012  # a road's surface (+ 1 mm per rank 0..19, the more important on top; stays under PUDDLE_M)
const PUDDLE_M := 0.032
const MARKING_M := 0.036
const CURB_M := 0.12  # kerbs and traffic islands stand this high
const CURB_HALF_M := 0.08
const RAIL_M := 0.03  # ground railways' ballast, over the roads they cross (a level crossing)
const RAIL_BALLAST_HALF_M := 1.65
enum { ROAD_SURFACE, ROAD_WATER, ROAD_PUDDLE, ROAD_FOAM }  # road.gdshader's UV.x


## A road's surface height by its draw rank (map_style.road_draw_rank: 2 x class + paved, 0..19): one level each, so two classes never share one.
static func road_height(rank: int) -> float:
	return ROAD_M + 0.001 * clampi(rank, 0, 19)


static func _ground(out: Dictionary, ground: Dictionary) -> void:
	var rect: Rect2 = ground["rect"]
	if ground.get("ground_heights", {}).is_empty():  # DEM terrain: build() adds the grid (_terrain_grid)
		_ground_quad(out, rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y), 0.0, GROUND)
	var areas: Array = ground.get("areas", [])
	for i in areas.size():
		var h := 0.002 + (AREAS_TOP_M - 0.002) * i / maxf(1.0, areas.size())
		_flat_polygon(out, areas[i][0], h, areas[i][1], "road" if areas[i][2] else "ground", Vector2(ROAD_WATER, 0))
	for road: Array in ground.get("roads", []):
		var points: PackedVector2Array = road[0]
		var half: float = road[1]
		var h := road_height(road[3])
		var surface := Vector2(ROAD_SURFACE, float(road[6]) if road.size() > 6 else 0.0)
		var drivable := Vector2(0.0, 1.0 if road.size() > 7 and road[7] else 0.0)
		var carry := 0.0  # metres along the road, for the dashes
		_road_strip(out, points, half, h, road[2], surface, drivable)
		for i in points.size() - 1:
			var length := points[i].distance_to(points[i + 1])
			if length < 1e-3:
				continue
			if road[4] != null and half >= 2.0:  # a centre line on a two-lane road
				var u := (points[i + 1] - points[i]) / length
				var s := 0.0
				while s < length:
					var phase := 0.0 if road[5] else fmod(carry + s, DASH_M * 2.0)
					if phase < DASH_M:  # painted (a solid line: all the way)
						var paint := length - s if road[5] else minf(DASH_M - phase, length - s)
						_ribbon(out, points[i] + u * s, points[i] + u * (s + paint), MARKING_HALF_M, 0.0, MARKING_M, road[4])
						s += paint
					else:
						s += DASH_M * 2.0 - phase
				carry += length
	for line: PackedVector2Array in ground.get("rail_lines", []):  # ground railways: ballast, ties every 0.6 m, the rails (chunk_detail.draw_tracks' sizes)
		var carry := 0.0
		for i in line.size() - 1:
			var length := line[i].distance_to(line[i + 1])
			if length < 1e-3:
				continue
			_ribbon(out, line[i], line[i + 1], RAIL_BALLAST_HALF_M, 0.0, RAIL_M, Color8(108, 100, 92))
			var u := (line[i + 1] - line[i]) / length
			var s := fmod(0.6 - fmod(carry, 0.6), 0.6)
			while s < length:
				var at := line[i] + u * s
				_ribbon(out, at - u * 0.09, at + u * 0.09, 1.3, 0.0, RAIL_M + 0.002, Color8(90, 65, 45))
				s += 0.6
			for offset: float in [-0.72, 0.72]:
				var side := u.orthogonal() * offset
				_ribbon(out, line[i] + side, line[i + 1] + side, 0.04, 0.0, RAIL_M + 0.004, Color8(150, 145, 135))
			carry += length
	for bay: Array in ground.get("bus_bays", []):  # [polygon, colour]: its paved bay and its kerb
		var polygon: PackedVector2Array = bay[0]
		_flat_polygon(out, polygon, ROAD_M + 0.003, bay[1], "road", Vector2(ROAD_SURFACE, 0))
		if polygon.size() >= 4:
			for k in [[1, 2], [2, 3], [3, 0]]:
				_raised_strip(out, polygon[k[0]], polygon[k[1]], CURB_HALF_M, 0.0, CURB_M, Color8(175, 175, 168), "ground")
	for stripe: Array in ground.get("stripes", []):  # zebra stripes, 0.5 m wide
		_ribbon(out, stripe[0], stripe[1], 0.25, 0.0, MARKING_M, Color8(245, 245, 245))
	for bump: Array in ground.get("bumps", []):
		_bump(out, bump, not ground.get("ground_heights", {}).is_empty())
	for puddle: Array in ground.get("puddles", []):
		_puddle(out, puddle[0], puddle[1], puddle[2], puddle[3])
	for island: Array in ground.get("islands", []):
		_raised_polygon(out, island[0], CURB_M, island[1])
	for curb: PackedVector2Array in ground.get("curbs", []):
		for i in curb.size() - 1:
			if curb[i].distance_to(curb[i + 1]) > 1e-3:
				_raised_strip(out, curb[i], curb[i + 1], CURB_HALF_M, 0.0, CURB_M, Color8(145, 145, 140), "ground")
	_structures(out, ground)


## rtx-scene-readiness step 5: bridge decks at their height (DECK_M per OSM
## layer: a game policy, the layer is not metres), ramping down to where they
## meet a lower road; their slab and piers cast shadows; guardrails on them.
## Rail decks, open canopies on their posts, construction fences, bus
## shelters and benches, fuel pumps.
const DECK_M := 6.0  # a bridge's deck above the road it crosses, per layer (4.6 m clearance + structure)
const RAMP_M := 45.0  # a deck climbs to its height over this from where it meets a lower road
const SLAB_M := 0.8
const PIER_EVERY_M := 24.0
const DECK_STEP_M := 5.0  # the deck follows its ramp in pieces this long
const GUARDRAIL_M := 0.9
const DECK_COLOR := Color8(150, 150, 146)
const BALLAST := Color8(120, 112, 100)


## Speed-bump shapes (src/theroadragetrip/vertical.py BUMP_PROFILES, the same numbers): kind -> [height, length along the road,
## ramp length (0: a raised cosine, else linear ramps up to a flat top), width cap (0: the road's width)].
const BUMP_PROFILES := {"bump": [0.07, 0.6, 0.0, 0.0], "hump": [0.10, 3.7, 0.0, 0.0], "cushion": [0.08, 2.5, 0.0, 1.8], "table": [0.10, 4.6, 1.2, 0.0]}


## Height of a `kind` bump `s` m from its start along the road (0 outside it).
static func bump_profile(kind: String, s: float) -> float:
	var shape: Array = BUMP_PROFILES.get(kind, BUMP_PROFILES["bump"])
	var length: float = shape[1]
	if s <= 0.0 or s >= length:
		return 0.0
	if float(shape[2]) > 0.0:
		return float(shape[0]) * minf(minf(s, length - s), float(shape[2])) / float(shape[2])
	return 0.5 * float(shape[0]) * (1.0 - cos(TAU * s / length))


## A chunk's speed_bumps rows as the rows bump_height and the bump mesh read: [start, end (along the road), half width, kind].
static func bumps_of(rows: Array, origin: Vector2) -> Array:
	var out := []
	for row in rows:
		var shape: Array = BUMP_PROFILES.get(str(row[4]), BUMP_PROFILES["bump"])
		var along := Vector2(cos(row[2]), -sin(row[2])) * float(shape[1]) / 2.0
		var at := MapMath.point(origin, row[0], row[1])
		var width := float(row[3]) if float(shape[3]) == 0.0 else minf(float(row[3]), float(shape[3]))
		out.append([at - along, at + along, width / 2.0, str(row[4])])
	return out


## The drawn bumps' extra road height at `at`, from the chunk's own `bumps` (bumps_of): the profile of the one it is on.
static func bump_height(at: Vector2, bumps: Array) -> float:
	var top := 0.0
	for bump: Array in bumps:
		var a: Vector2 = bump[0]
		var along: Vector2 = bump[1] - a
		var length := along.length()
		var p := at - a
		var s := p.dot(along) / length
		if s > 0.0 and s < length and absf(p.cross(along) / length) <= float(bump[2]):
			top = maxf(top, bump_profile(str(bump[3]), s))
	return top


## A deck's height at `at` on a layer-`layer` bridge: full height, eased down
## to the ground over RAMP_M toward the nearest end (`ends`: where bridge ways
## meet a lower road, map_chunk.prepare). Negative layers: tunnels, below ground.
## `grid`: the chunk's ground_heights (map_chunk.prepare) - the deck rides on the DEM ground.
static func deck_height(at: Vector2, layer: int, ends: PackedVector2Array, grid := {}, bumps := [], ramps := PackedFloat32Array()) -> float:
	return road_surface_height(at, layer, ends, grid, bumps, ramps)


## The drawn road (or bridge deck road strip) top at `at`, as build() lifts and drapes it:
## where vehicles and pedestrians on roads stand. Tunnels (layer < 0) keep deck_base.
## ponytail: layer 0 uses a mid-rank road height (ranks differ by <= 0.016 m), the deck skips its rank lift too.
static func road_surface_height(at: Vector2, layer: int, ends: PackedVector2Array, grid := {}, bumps := [], ramps := PackedFloat32Array()) -> float:
	if layer < 0:
		return deck_base(at, layer, ends, grid)
	var base := ROAD_M + 0.008 if layer == 0 else deck_base(at, layer, ends, {}, PackedVector2Array(), ramps)
	var bump := bump_height(at, bumps) if layer == 0 and not bumps.is_empty() else 0.0  # speed bumps: surface roads only
	return base + bump if grid.is_empty() else road_lift(base) + terrain_mesh_height(grid, at) + bump  # flat: build() skips the drape


## A flat layer of the road mesh (water, rails, roads) drawn `y` above flat ground, as build() drapes it over `grid`.
static func surface_height(y: float, grid: Dictionary, at: Vector2) -> float:
	return y if grid.is_empty() else road_lift(y) + terrain_mesh_height(grid, at)


## The raw deck/ramp height plus the bilinear ground (no road lift): the bridge mesh and things on terrain.
## `own` is the bridge way's own points: with no end within its length, the deck ramps from its first/last point.
## `ramps[i]`: end i's ramp length when shorter than RAMP_M (a short bridge: its deck is full height over the road below).
## ponytail: an inner way of a chain whose ends sit in no list dips at its joins; chains are whole in bridge_ends_of.
static func deck_base(at: Vector2, layer: int, ends: PackedVector2Array, grid := {}, own := PackedVector2Array(), ramps := PackedFloat32Array()) -> float:
	var ground := ground_height(grid, at)
	if layer <= 0:
		return float(layer) * DECK_M + ground
	var nearest := INF
	var along := INF  # the nearest end's distance in its own ramp lengths
	for i in ends.size():
		var d := at.distance_to(ends[i])
		nearest = minf(nearest, d)
		along = minf(along, d / (ramps[i] if i < ramps.size() else RAMP_M))
	if own.size() >= 2 and nearest > own[0].distance_to(own[-1]):
		along = minf(at.distance_to(own[0]), at.distance_to(own[-1])) / RAMP_M
	return float(layer) * DECK_M * smoothstep(0.0, 1.0, along) + ground


## The bridge deck's height used by trains and rail geometry. Track-specific
## joins at the same XY can include both an elevated span and its ground approach.
## `tops[i]`: the deck top above the ground for end i (the posted clearance under its span + structure), else DECK_M.
static func rail_deck_height(at: Vector2, ends: PackedVector2Array, grid := {}, tops := PackedFloat32Array()) -> float:
	var ground := surface_height(RAIL_M, grid, at) - RAIL_M
	var nearest := INF
	var top := DECK_M
	for i in ends.size():
		var d := at.distance_to(ends[i])
		if d < nearest:
			nearest = d
			top = tops[i] if i < tops.size() else DECK_M
	# The buffered ballast polygon can extend beyond its track endpoint.
	# Keep that end flat so entering the polygon cannot introduce a height step.
	return ground + top * smoothstep(0.0, RAMP_M, maxf(0.0, nearest - 4.0))


## Split long rail slabs before lifting them: triangulating just the polygon's
## corners leaves one straight plane through the curved approach.
static func _rail_deck(out: Dictionary, polygon: PackedVector2Array, ends: PackedVector2Array, grid := {}, tops := PackedFloat32Array()) -> void:
	var indices := Geometry2D.triangulate_polygon(polygon)
	var pending := []
	for i in range(0, indices.size(), 3):
		pending.append([polygon[indices[i]], polygon[indices[i + 1]], polygon[indices[i + 2]]])
	while not pending.is_empty():
		var tri: Array = pending.pop_back()
		var longest := 0
		for i in range(1, 3):
			if tri[i].distance_squared_to(tri[(i + 1) % 3]) > tri[longest].distance_squared_to(tri[(longest + 1) % 3]):
				longest = i
		var a: Vector2 = tri[longest]
		var b: Vector2 = tri[(longest + 1) % 3]
		var c: Vector2 = tri[(longest + 2) % 3]
		if a.distance_squared_to(b) > DECK_STEP_M * DECK_STEP_M:
			var mid := (a + b) * 0.5
			pending.append([a, mid, c])
			pending.append([mid, b, c])
			continue
		var p := to_3d(a, rail_deck_height(a, ends, grid, tops) - ground_height(grid, a))
		var q := to_3d(b, rail_deck_height(b, ends, grid, tops) - ground_height(grid, b))
		var r := to_3d(c, rail_deck_height(c, ends, grid, tops) - ground_height(grid, c))
		if (q - p).cross(r - p).y > 0.0:
			var swap := q
			q = r
			r = swap
		_ground_push(out, "deck", p, q, r, BALLAST, Vector2.ZERO, Vector2.ZERO)
	var winding := signf(_signed_area(polygon))
	var edges := []  # [from, to, height at from, height at to] in pieces; the highest is the deck's full height
	var top_full := 0.0
	for i in polygon.size():
		var a := polygon[i]
		var b := polygon[(i + 1) % polygon.size()]
		var pieces := maxi(1, ceili(a.distance_to(b) / DECK_STEP_M))
		for k in pieces:
			var p := a.lerp(b, float(k) / pieces)
			var q := a.lerp(b, float(k + 1) / pieces)
			var h0 := rail_deck_height(p, ends, grid, tops) - ground_height(grid, p)
			var h1 := rail_deck_height(q, ends, grid, tops) - ground_height(grid, q)
			top_full = maxf(top_full, maxf(h0, h1))
			edges.append([p, q, h0, h1, Vector2((b - a).y, -(b - a).x) * winding])
	for e: Array in edges:
		_sloped_wall(out, e[0], e[1], 0.0, e[2] - SLAB_M, e[3] - SLAB_M, SLAB_M, DECK_COLOR, e[4])  # the concrete slab's edge
		var low := minf(e[2], e[3])
		if low < top_full - 0.05 and low > SLAB_M:  # still ramping: a retaining wall down to the ground along the approach
			_sloped_wall(out, e[0], e[1], 0.0, 0.0, 0.0, low - SLAB_M, DECK_COLOR.darkened(0.1), e[4])


## Clip the triangles of out[key] along the terrain mesh's creases (grid lines and NE-SW cell diagonals of
## `grid`), so each piece lies inside one terrain triangle; the per-vertex arrays in `extras` are interpolated.
static func split_to_terrain(out: Dictionary, key: String, extras: Array, grid: Dictionary) -> void:
	var src: PackedVector3Array = out[key]
	var o: Vector2 = grid["origin"]
	var step := float(grid["step"])
	var lines := [func(p: Vector3) -> float: return (p.x - o.x) / step,
		func(p: Vector3) -> float: return (-p.z - o.y) / step,
		func(p: Vector3) -> float: return (p.x - o.x + p.z + o.y) / step]  # grid fx - fy: the diagonals
	var verts := PackedVector3Array()
	var attrs: Array = extras.map(func(e): return out[e].duplicate().slice(0, 0))
	for t in range(0, src.size() - 2, 3):
		var pieces := [[0, 1, 2].map(func(j): return [src[t + j]] + extras.map(func(e): return out[e][t + j]))]
		for f: Callable in lines:
			var cut := []
			for poly: Array in pieces:
				var values: Array = poly.map(func(v): return f.call(v[0]))
				var rest := poly
				for k in range(floori(values.min()) + 1, ceili(values.max())):
					var halves := _clip(rest, f, float(k))
					if halves[0].size() >= 3:
						cut.append(halves[0])
					rest = halves[1]
				if rest.size() >= 3:
					cut.append(rest)
			pieces = cut
		for poly: Array in pieces:  # convex: a fan
			for i in range(1, poly.size() - 1):
				for v in [poly[0], poly[i], poly[i + 1]]:
					verts.append(v[0])
					for e in extras.size():
						attrs[e].append(v[e + 1])
	out[key] = verts
	for e in extras.size():
		out[extras[e]] = attrs[e]


## Polygon `poly` (vertex records [position, attributes...]) split at f(position) == k: [below, above].
static func _clip(poly: Array, f: Callable, k: float) -> Array:
	var below := []
	var above := []
	for i in poly.size():
		var a: Array = poly[i]
		var b: Array = poly[(i + 1) % poly.size()]
		var fa: float = f.call(a[0]) - k
		var fb: float = f.call(b[0]) - k
		if fa <= 0.0:
			below.append(a)
		if fa >= 0.0:
			above.append(a)
		if fa * fb < 0.0:
			var w := fa / (fa - fb)
			var m := []
			for j in a.size():
				m.append(a[j].lerp(b[j], w))
			below.append(m)
			above.append(m)
	return [below, above]


const TERRAIN_STEP_M := 20.0  # the terrain mesh's cell; 10 m and 5 m only resample the bilinear cells


## The DEM base ground as a regular grid on the ground_heights nodes (the chunk rect sits on them),
## each cell split along its NE-SW diagonal.
static func _terrain_grid(out: Dictionary, rect: Rect2) -> void:
	var nx := maxi(1, roundi(rect.size.x / TERRAIN_STEP_M))
	var ny := maxi(1, roundi(rect.size.y / TERRAIN_STEP_M))
	for j in ny:
		for i in nx:
			var nw := rect.position + rect.size * Vector2(float(i) / nx, float(j) / ny)
			var se := rect.position + rect.size * Vector2(float(i + 1) / nx, float(j + 1) / ny)
			var ne := Vector2(se.x, nw.y)
			var sw := Vector2(nw.x, se.y)
			_ground_tri(out, nw, ne, sw, 0.0, GROUND)
			_ground_tri(out, ne, se, sw, 0.0, GROUND)


## The DEM ground's slope (dh/dx, dh/dy in map axes) at each grid node: central differences (the
## server's apron gives border nodes both neighbours, so chunk edges match).
static func terrain_gradients(grid: Dictionary) -> PackedVector2Array:
	var heights: PackedFloat32Array = grid["heights"]
	var cols: int = grid["cols"]
	var rows := heights.size() / cols
	var step := float(grid["step"])
	var g := PackedVector2Array()
	g.resize(heights.size())
	for r in rows:
		for c in cols:
			var c0 := maxi(c - 1, 0)
			var c1 := mini(c + 1, cols - 1)
			var r0 := maxi(r - 1, 0)
			var r1 := mini(r + 1, rows - 1)
			g[r * cols + c] = Vector2((heights[r * cols + c1] - heights[r * cols + c0]) / (maxi(c1 - c0, 1) * step),
				(heights[r1 * cols + c] - heights[r0 * cols + c]) / (maxi(r1 - r0, 1) * step))
	return g


## The DEM ground's normal at layer point `at`: the node slopes (terrain_gradients) bilinear between nodes.
static func terrain_normal(grid: Dictionary, at: Vector2, gradients := PackedVector2Array()) -> Vector3:
	if gradients.is_empty():
		gradients = terrain_gradients(grid)
	var cols: int = grid["cols"]
	var rows := gradients.size() / cols
	var o: Vector2 = grid["origin"]
	var step := float(grid["step"])
	var fx := clampf((at.x - o.x) / step, 0.0, cols - 1)
	var fy := clampf((-at.y - o.y) / step, 0.0, rows - 1)
	var ix := mini(int(fx), maxi(cols - 2, 0))
	var iy := mini(int(fy), maxi(rows - 2, 0))
	var ix1 := mini(ix + 1, cols - 1)
	var iy1 := mini(iy + 1, rows - 1)
	var low := gradients[iy * cols + ix].lerp(gradients[iy * cols + ix1], fx - ix)
	var high := gradients[iy1 * cols + ix].lerp(gradients[iy1 * cols + ix1], fx - ix)
	var g := low.lerp(high, fy - iy)
	return Vector3(-g.x, 1.0, g.y).normalized()  # layer z = -map y


## The DEM ground's height at layer point `at`: bilinear on the chunk's grid
## (origin: its first sample, map metres from the layer origin, rows along map
## +y = layer -y), clamped at its edges. Empty grid: flat ground, 0.
static func ground_height(grid: Dictionary, at: Vector2) -> float:
	if grid.is_empty():
		return 0.0
	var heights: PackedFloat32Array = grid["heights"]
	var cols: int = grid["cols"]
	var rows := heights.size() / cols
	var o: Vector2 = grid["origin"]
	var fx := clampf((at.x - o.x) / float(grid["step"]), 0.0, cols - 1)
	var fy := clampf((-at.y - o.y) / float(grid["step"]), 0.0, rows - 1)
	var ix := mini(int(fx), maxi(cols - 2, 0))
	var iy := mini(int(fy), maxi(rows - 2, 0))
	var ix1 := mini(ix + 1, cols - 1)
	var iy1 := mini(iy + 1, rows - 1)
	var tx := fx - ix
	var ty := fy - iy
	var low := lerpf(heights[iy * cols + ix], heights[iy * cols + ix1], tx)
	var high := lerpf(heights[iy1 * cols + ix], heights[iy1 * cols + ix1], tx)
	return lerpf(low, high, ty)


## The terrain mesh's height at layer point `at`: planar on the _terrain_grid triangle under it
## (the same nodes and NE-SW diagonal), so it differs from the bilinear ground_height inside a cell.
static func terrain_mesh_height(grid: Dictionary, at: Vector2) -> float:
	if grid.is_empty():
		return 0.0
	var heights: PackedFloat32Array = grid["heights"]
	var cols: int = grid["cols"]
	var rows := heights.size() / cols
	var o: Vector2 = grid["origin"]
	var fx := clampf((at.x - o.x) / float(grid["step"]), 0.0, cols - 1)
	var fy := clampf((-at.y - o.y) / float(grid["step"]), 0.0, rows - 1)
	var ix := mini(int(fx), maxi(cols - 2, 0))
	var iy := mini(int(fy), maxi(rows - 2, 0))
	var ix1 := mini(ix + 1, cols - 1)
	var iy1 := mini(iy + 1, rows - 1)
	var tx := fx - ix
	var ty := fy - iy
	var h00 := heights[iy * cols + ix]
	var h10 := heights[iy * cols + ix1]
	var h01 := heights[iy1 * cols + ix]
	var h11 := heights[iy1 * cols + ix1]
	if ty >= tx:  # layer NW triangle (grid rows run along -layer y)
		return h00 + tx * (h11 - h01) + ty * (h01 - h00)
	return h00 + tx * (h10 - h00) + ty * (h11 - h10)


static func _structures(out: Dictionary, ground: Dictionary) -> void:
	var ends: PackedVector2Array = ground.get("bridge_ends", PackedVector2Array())
	var ramps: PackedFloat32Array = ground.get("bridge_ramps", PackedFloat32Array())
	for bridge: Array in ground.get("bridges", []):  # [points, half width, colour, layer, rank, centre colour, solid]
		var points: PackedVector2Array = bridge[0]
		var half: float = bridge[1]
		var since_pier := PIER_EVERY_M * 0.5
		for i in points.size() - 1:
			var length := points[i].distance_to(points[i + 1])
			var pieces := maxi(1, ceili(length / DECK_STEP_M))
			for k in pieces:
				var a := points[i].lerp(points[i + 1], float(k) / pieces)
				var b := points[i].lerp(points[i + 1], float(k + 1) / pieces)
				var ha := deck_base(a, bridge[3], ends, {}, points, ramps)
				var hb := deck_base(b, bridge[3], ends, {}, points, ramps)
				_deck_piece(out, a, b, half, ha, hb, bridge[2], 0.002 * clampi(bridge[4], 0, 8))
				if bridge[5] != null and half >= 2.0 and (k % 2 == 0 or bridge[6]):  # its centre line, dashed by pieces
					_sloped_strip(out, "road", a, b, MARKING_HALF_M, ha + 0.05, hb + 0.05, bridge[5], Vector2.ZERO, Vector2.ZERO)
				since_pier += a.distance_to(b)
				if since_pier >= PIER_EVERY_M and minf(ha, hb) > SLAB_M + 1.0:
					since_pier = 0.0
					_box3d(out, "deck", b, 0.5, 0.0, minf(ha, hb) - SLAB_M, DECK_COLOR.darkened(0.15))
	for rail: Array in ground.get("guardrails", []):  # [from, to, layer]
		var ha := deck_base(rail[0], rail[2], ends, {}, PackedVector2Array(), ramps)
		var hb := deck_base(rail[1], rail[2], ends, {}, PackedVector2Array(), ramps)
		_sloped_wall(out, rail[0], rail[1], 0.06, ha, hb, GUARDRAIL_M, Color8(170, 172, 168))
	var rail_ends: PackedVector2Array = ground.get("rail_bridge_ends", PackedVector2Array())
	var rail_grid: Dictionary = ground.get("ground_heights", {})
	var rail_tops: PackedFloat32Array = ground.get("rail_bridge_tops", PackedFloat32Array())
	for deck: PackedVector2Array in ground.get("rail_decks", []):
		_rail_deck(out, deck, rail_ends, rail_grid, rail_tops)
	for column: Vector2 in ground.get("rail_columns", PackedVector2Array()):  # under a span: at the kerbs and in the median
		var top := rail_deck_height(column, rail_ends, rail_grid, rail_tops) - ground_height(rail_grid, column)
		if top > SLAB_M + 1.0:
			_box3d(out, "deck", column, 0.6, 0.0, top - SLAB_M, DECK_COLOR.darkened(0.1))
	for pier: PackedVector2Array in ground.get("piers", []):  # man_made=pier: a wood deck on posts (render only)
		_pier(out, pier, Vector2.ZERO)
	for line: PackedVector2Array in ground.get("rail_tracks", []):  # its rails, on the ballast
		for i in line.size() - 1:
			var pieces := maxi(1, ceili(line[i].distance_to(line[i + 1]) / DECK_STEP_M))
			for k in pieces:
				var a := line[i].lerp(line[i + 1], float(k) / pieces)
				var b := line[i].lerp(line[i + 1], float(k + 1) / pieces)
				var h0 := rail_deck_height(a, rail_ends, rail_grid, rail_tops) - ground_height(rail_grid, a) + RAIL_M
				var h1 := rail_deck_height(b, rail_ends, rail_grid, rail_tops) - ground_height(rail_grid, b) + RAIL_M
				_sloped_strip(out, "deck", a, b, 0.9, h0, h1, Color8(70, 66, 60), Vector2.ZERO, Vector2.ZERO)
	for canopy: Array in ground.get("canopies", []):  # [polygon, height]: a thin see-through roof on posts at its corners
		var polygon: PackedVector2Array = canopy[0]
		var height: float = canopy[1]
		_flat_polygon(out, polygon, height, Color(0.78, 0.80, 0.82, 0.55), "canopy")
		for p in polygon:
			_box3d(out, "deck", p, 0.12, 0.0, height, Color8(150, 150, 150))
	for ring: PackedVector2Array in ground.get("site_fences", []):  # construction sites: an orange 2 m mesh fence
		for i in ring.size():
			_sloped_wall(out, ring[i], ring[(i + 1) % ring.size()], 0.05, 0.0, 0.0, 2.0, Color8(235, 140, 30))
	for box: Array in ground.get("shelters", []):  # [footprint, kind]: a bus shelter's glass box roof, a bench
		var footprint: PackedVector2Array = box[0]
		if box[1] == "shelter":
			var placement := shelter_placement(footprint)
			if not placement.is_empty():
				placement["ground"] = shelter_ground_surfaces(out,footprint)
				placement["draped"] = not ground.get("ground_heights", {}).is_empty()
				if not out.has("shelter_placements"): out["shelter_placements"] = []
				out.shelter_placements.append(placement)
				_model_prop(out, placement.at, placement.angle, "bus_stop_shelter", placement.scale, placement)
		else:
			_raised_polygon_at(out, "deck", footprint, 0.0, 0.45, Color8(120, 82, 50))
	props(out, ground.get("props", []))
	power_lines(out, ground.get("power_lines", []))
	attractions(out, ground.get("attractions", []))
	site_details(out, ground.get("site_details", []), float(ground.get("snow", 0.0)))
	for band: Array in ground.get("shore_foam", []):  # [line, its distance from the shore 0..1]: foam on the water (road.gdshader)
		var line: PackedVector2Array = band[0]
		for i in line.size() - 1:
			if line[i].distance_to(line[i + 1]) > 1e-3:
				_ribbon(out, line[i], line[i + 1], 0.33, 0.0, AREAS_TOP_M + 0.0005, Color(0.20, 0.26, 0.29), Vector2(ROAD_FOAM, 0), Vector2(band[1], 0))
	for net: Array in ground.get("nets", []):  # a volleyball net: its posts, the 1 m net below the 2.43 m top
		for end: Vector2 in net:
			_box3d(out, "deck", end, 0.07, 0.0, 2.43, Color8(65, 85, 115))
		_sloped_wall(out, net[0], net[1], 0.03, 1.43, 1.43, 1.0, Color8(55, 60, 65))
	for pump: Array in ground.get("pumps", []):  # [position, along]
		var along: Vector2 = pump[1]
		_raised_polygon_at(out, "deck", PackedVector2Array([pump[0] - along * 0.4 - along.orthogonal() * 0.25, pump[0] + along * 0.4 - along.orthogonal() * 0.25,
			pump[0] + along * 0.4 + along.orthogonal() * 0.25, pump[0] - along * 0.4 + along.orthogonal() * 0.25]), 0.0, 1.6, Color8(205, 62, 48))


## Step 5: a chunk's trees and bollards as instances of shared meshes (one
## MultiMesh each: trunks, round crowns, conifer cones, bollards), rebuilt
## when the chunk redraws them (one felled, the season); rows
## [position, kind, crown radius, crown colour, trunk colour, felled angle or NAN, optional leafless].
static var _tree_meshes := {}
const FOREST_NEAR_M := 400.0  # forest_node: detailed crowns nearer (the chunk's centre), simple ones beyond
const FOREST_KIT_RADIUS_M := 72.0  # source GLBs only in this ground circle, fewer than 1,000 grid candidates


## A crown built from primitives into one mesh: [mesh, transform] parts,
## base at y 0, top at y 1, radius about 1.
static func _merged(parts: Array, material: Material) -> Mesh:
	var tool := SurfaceTool.new()
	for part: Array in parts:
		tool.append_from(part[0], 0, part[1])
	var mesh := tool.commit()
	mesh.surface_set_material(0, material)
	return mesh


static func _tree_mesh(name: String) -> Mesh:
	if _tree_meshes.is_empty():
		var material := StandardMaterial3D.new()
		material.vertex_color_use_as_albedo = true
		material.vertex_color_is_srgb = true
		material.roughness = 0.9
		var trunk := CylinderMesh.new()
		trunk.top_radius = 0.5
		trunk.bottom_radius = 0.5
		trunk.height = 1.0
		trunk.radial_segments = 6
		trunk.rings = 1
		var crown := SphereMesh.new()
		crown.radius = 1.0
		crown.height = 1.6
		crown.radial_segments = 8
		crown.rings = 4
		var cone := CylinderMesh.new()
		cone.top_radius = 0.0
		cone.bottom_radius = 1.0
		cone.height = 1.0
		cone.radial_segments = 8
		cone.rings = 1
		for mesh in [trunk, crown, cone]:
			mesh.material = material
		var tiers := []  # spruce: four drooping branch whorls narrowing to the top
		for i in 4:
			tiers.append([cone, Transform3D(Basis().scaled(Vector3(1.0 - 0.2 * i, 0.34, 1.0 - 0.2 * i)), Vector3(0, 0.22 * i + 0.17, 0))])
		var pine := [  # pine: a flat, lumpy umbrella of clumps
			[crown, Transform3D(Basis().scaled(Vector3(0.7, 0.45, 0.7)), Vector3(0, 0.6, 0))],
			[crown, Transform3D(Basis().scaled(Vector3(0.45, 0.35, 0.45)), Vector3(0.45, 0.45, 0.15))],
			[crown, Transform3D(Basis().scaled(Vector3(0.45, 0.3, 0.45)), Vector3(-0.35, 0.5, -0.3))],
			[crown, Transform3D(Basis().scaled(Vector3(0.35, 0.3, 0.35)), Vector3(0.05, 0.4, 0.5))]]
		var birch := [  # birch: a tall, loose oval with offset lobes
			[crown, Transform3D(Basis().scaled(Vector3(0.75, 0.5, 0.75)), Vector3(0, 0.42, 0))],
			[crown, Transform3D(Basis().scaled(Vector3(0.5, 0.4, 0.5)), Vector3(0.2, 0.68, 0.1))],
			[crown, Transform3D(Basis().scaled(Vector3(0.45, 0.35, 0.45)), Vector3(-0.25, 0.3, -0.2))]]
		_tree_meshes = {"trunk": trunk, "crown": crown, "cone": cone,
			"spruce": _merged(tiers, material), "pine": _merged(pine, material), "birch": _merged(birch, material)}
	return _tree_meshes[name]


const NATURE_SCENES := {
	"pine": preload("res://assets/nature/pine_tree.glb"),
	"spruce": preload("res://assets/nature/spruce_tree.glb"),
	"birch": preload("res://assets/nature/birch_tree.glb"),
	"shrub": preload("res://assets/nature/bush.glb"),
}
static var _nature_meshes := {}


static func nature_mesh(kind: String) -> ArrayMesh:
	if _nature_meshes.has(kind): return _nature_meshes[kind]
	var mesh := merged_model("nature_" + kind, NATURE_SCENES[kind]).duplicate() as ArrayMesh
	for surface in mesh.get_surface_count():
		var source: StandardMaterial3D = mesh.surface_get_material(surface)
		if not source.resource_name.ends_with("_pbr"): continue
		var material := ShaderMaterial.new()
		material.shader = preload("res://nature.gdshader")
		material.set_shader_parameter("base_color", source.albedo_texture)
		material.set_shader_parameter("metallic_roughness", source.metallic_texture)
		material.set_shader_parameter("normal_texture", source.normal_texture)
		mesh.surface_set_material(surface, material)
	_nature_meshes[kind] = mesh
	return mesh


static func nature_transform(row: Array, grid := {}) -> Transform3D:
	var box := nature_mesh(row[1]).get_aabb()
	var radius: float = row[2]
	var conifer: bool = row[1] in ["pine", "spruce"]
	var height := radius * (1.24 if row[1] == "shrub" else (2.6 if row[1] == "pine" else 1.0 if row[1] == "spruce" else 1.6) + (3.2 if conifer else 1.6))
	var scale := minf(2.0 * radius / maxf(box.size.x, box.size.z), height / box.size.y)
	var at: Vector2 = row[0]
	var turn := Basis(Vector3.UP, fposmod(at.x * 12.9898 + at.y * 78.233, TAU)).scaled(Vector3.ONE * scale)
	return Transform3D(turn, to_3d(at, ground_height(grid, at)) - turn * Vector3(box.get_center().x, box.position.y, box.get_center().z))


## `grid`: the chunk's DEM ground (trunks stand on it); `far`: the simple
## shapes (one cone or blob per crown) instead of the species' crowns.
static func trees_node(rows: Array, bollards: PackedVector2Array, grid := {}, far := false, kit := true) -> Node3D:
	var primitive := []
	var models := {}
	for row: Array in rows:
		# Bare birch and felled trees keep their verified geometry: source foliage is inseparable.
		if kit and not far and is_nan(row[5]) and not (row.size() > 6 and row[6]) and NATURE_SCENES.has(row[1]):
			if not models.has(row[1]): models[row[1]] = []
			models[row[1]].append(row)
		else: primitive.append(row)
	var parts := tree_parts(primitive, PackedVector2Array(), grid, far)
	var node := Node3D.new()
	for kind: String in models:
		var multi := MultiMesh.new()
		multi.transform_format = MultiMesh.TRANSFORM_3D
		multi.use_colors = true
		multi.mesh = nature_mesh(kind)
		multi.instance_count = models[kind].size()
		for i in models[kind].size():
			multi.set_instance_transform(i, nature_transform(models[kind][i], grid))
			multi.set_instance_color(i, models[kind][i][3])
		var instance := MultiMeshInstance3D.new()
		instance.multimesh = multi
		instance.layers = LAYER_BUILDINGS
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		instance.set_meta("nature_kind", kind)
		node.add_child(instance)
	if not bollards.is_empty():
		var mesh := merged_model("bollard", BOLLARD_SCENE)
		var multi := MultiMesh.new()
		multi.transform_format = MultiMesh.TRANSFORM_3D
		multi.mesh = mesh
		multi.instance_count = bollards.size()
		for i in bollards.size():
			multi.set_instance_transform(i, bollard_transform(bollards[i], grid))
		var instance := MultiMeshInstance3D.new()
		instance.multimesh = multi
		instance.layers = LAYER_BUILDINGS
		instance.set_meta("urban_kind", "bollard")
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		node.add_child(instance)
	for name in parts:
		if parts[name].is_empty():
			continue
		var multi := MultiMesh.new()
		multi.transform_format = MultiMesh.TRANSFORM_3D
		multi.use_colors = true
		multi.mesh = _tree_mesh(name)
		multi.instance_count = parts[name].size()
		for i in parts[name].size():
			multi.set_instance_transform(i, parts[name][i][0])
			multi.set_instance_color(i, parts[name][i][1])
		var instance := MultiMeshInstance3D.new()
		instance.multimesh = multi
		instance.layers = LAYER_BUILDINGS
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		node.add_child(instance)
	return node


## trees_node's instances: mesh name -> [[Transform3D, Color]].
static func tree_parts(rows: Array, bollards: PackedVector2Array, grid := {}, far := false) -> Dictionary:
	var parts := {"trunk": [], "crown": [], "cone": [], "spruce": [], "pine": [], "birch": []}  # [Transform3D, Color]
	for row: Array in rows:
		var at: Vector2 = row[0]
		var radius: float = row[2]
		var conifer: bool = row[1] == "pine" or row[1] == "spruce"
		var felled: float = row[5]
		var ground := ground_height(grid, at)
		if row[1] == "shrub":  # a low round bush, no trunk
			parts["crown"].append([Transform3D(Basis().scaled(Vector3(radius, radius * 0.8, radius)), to_3d(at, ground + radius * 0.6)), row[3]])
			continue
		var trunk_top := radius * (2.6 if row[1] == "pine" else 1.0 if row[1] == "spruce" else 1.6)
		var crown_top := trunk_top + radius * (3.2 if conifer else 1.6)
		if not is_nan(felled):  # lying along where it fell: trunk and crown on the ground
			var along := Vector2(cos(felled), -sin(felled))
			var lying := Basis.looking_at(to_3d(along), Vector3.UP) * Basis(Vector3.RIGHT, -PI / 2.0)
			parts["trunk"].append([Transform3D(lying.scaled_local(Vector3(radius * 0.18, trunk_top, radius * 0.18)), to_3d(at + along * trunk_top * 0.5, ground + radius * 0.09)), row[4]])
			parts["crown"].append([Transform3D(Basis().scaled(Vector3(radius, radius * 0.5, radius)), to_3d(at + along * (trunk_top + radius * 0.7), ground + radius * 0.4)), row[3]])
			continue
		parts["trunk"].append([Transform3D(Basis().scaled(Vector3(radius * 0.16, trunk_top + radius, radius * 0.16)), to_3d(at, ground + (trunk_top + radius) * 0.5)), row[4]])
		if far:
			if conifer:
				parts["cone"].append([Transform3D(Basis().scaled(Vector3(radius, crown_top - trunk_top, radius)), to_3d(at, ground + (trunk_top + crown_top) * 0.5)), row[3]])
			else:
				parts["crown"].append([Transform3D(Basis().scaled(Vector3(radius, radius, radius)), to_3d(at, ground + trunk_top + radius * 0.8)), row[3]])
			continue
		var turn := Basis(Vector3.UP, fposmod(at.x * 12.9898 + at.y * 78.233, TAU))  # each crown its own way round
		var top := ground + trunk_top - (radius * 0.4 if row[1] == "birch" else 0.0)
		var tall := crown_top - trunk_top + (radius * 0.4 if row[1] == "birch" else 0.0)
		parts[row[1]].append([Transform3D(turn.scaled(Vector3(radius, tall, radius)), to_3d(at, top)), row[3]])
	for post in bollards:
		parts["trunk"].append([Transform3D(Basis().scaled(Vector3(0.24, 0.9, 0.24)), to_3d(post, ground_height(grid, post) + 0.45)), Color8(48, 48, 46)])
	return parts


## GLBs in a bounded circle around the stable camera cell; other rows retain
## their crowns. Identical batch bounds make the 400 m near/far switch agree.
static func forest_node(rows: Array, grid: Dictionary, detail_at := Vector2.ZERO) -> Node3D:
	var detailed := []
	var other := []
	var bounds := AABB()
	for row: Array in rows:
		if detail_at.is_finite() and row[0].distance_squared_to(detail_at) <= FOREST_KIT_RADIUS_M * FOREST_KIT_RADIUS_M:
			detailed.append(row)
		else:
			other.append(row)
		var radius: float = row[2]
		var box := AABB(to_3d(row[0],ground_height(grid,row[0]))-Vector3(radius,0,radius),Vector3(radius*2,radius*6,radius*2))
		bounds = box if bounds.size == Vector3.ZERO else bounds.merge(box)
	var node := trees_node(detailed, PackedVector2Array(), grid, false, true)
	for child: GeometryInstance3D in node.get_children(): child.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Keep the original forest shadow cost and silhouettes for the authored GLB visuals.
	var shadows := trees_node(detailed, PackedVector2Array(), grid, false, false)
	for child: GeometryInstance3D in shadows.get_children():
		child.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		shadows.remove_child(child); node.add_child(child)
	shadows.free()
	node.set_meta("forest_detail_at",detail_at)
	node.set_meta("forest_detail_points",PackedVector2Array(detailed.map(func(row): return row[0])))
	var middle := trees_node(other, PackedVector2Array(), grid, false, false)
	for child in middle.get_children():
		middle.remove_child(child); node.add_child(child)
	middle.free()
	for child: GeometryInstance3D in node.get_children():
		child.visibility_range_end = FOREST_NEAR_M
		child.custom_aabb = bounds
	var far := trees_node(rows, PackedVector2Array(), grid, true, false)
	for child: GeometryInstance3D in far.get_children():
		child.visibility_range_begin = FOREST_NEAR_M
		child.custom_aabb = bounds
		child.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		far.remove_child(child)
		node.add_child(child)
	far.free()
	return node


## Step 5: hedges, walls, fences and rink boards standing along their lines,
## casting shadows; rows [kind, PackedVector2Array]. Rebuilt with the chunk's
## railings (a hedge or wooden fence broken through).
const RAILINGS := {"hedge": [0.8, 1.3, Color8(34, 62, 34)], "wall": [0.3, 1.5, Color8(175, 164, 144)],
	"fence": [0.08, 1.2, Color8(205, 193, 157)], "boards": [0.12, 1.1, Color8(240, 242, 244)]}

const RAILING_SAMPLE_M := 4.0  # a railing span follows the ground at least this often (at most 64 pieces a span)


static func railings_node(rows: Array, grid := {}) -> MeshInstance3D:
	var out := {"deck": PackedVector3Array(), "deck_colors": PackedColorArray()}
	for row: Array in rows:
		var style: Array = RAILINGS.get(row[0], RAILINGS["fence"])
		var line: PackedVector2Array = row[1]
		for i in line.size() - 1:
			var pieces := 1 if grid.is_empty() else clampi(ceili(line[i].distance_to(line[i + 1]) / RAILING_SAMPLE_M), 1, 64)  # ground sampled along the span
			var from := line[i]
			var from_h := ground_height(grid, from)
			for k in range(1, pieces + 1):
				var to := line[i].lerp(line[i + 1], float(k) / pieces)
				var to_h := ground_height(grid, to)
				_sloped_wall(out, from, to, style[0], from_h, to_h, style[1], style[2])
				from = to
				from_h = to_h
	if out["deck"].is_empty():
		return null
	var node := _instance(_mesh(out["deck"], out["deck_colors"]), _shared["ground"], LAYER_BUILDINGS)
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	return node


## Step 6: roadside fixtures as one node per chunk part, built in layer
## coordinates (an identity transform: _car_box's x and y are the map's):
## street lamp posts reaching to their lamp; traffic signals, their housing's
## three lamps on top lit by the phase (readable from above, as the 2D ones).
static func _world_node(out: Dictionary) -> MeshInstance3D:
	if out["verts"].is_empty():
		return null
	var node := _instance(_mesh(out["verts"], out["colors"], out["roof_mask"], PackedVector2Array(), PackedFloat32Array(), out["part"],
		false, out.get("normals", PackedVector3Array())),
		_shared.get("car", _shared["material"]), LAYER_BUILDINGS)
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	return node


## The complete source pole is anchored by its LED panel at the streamed lamp position.
const STREET_LIGHT_SCENE := preload("res://assets/props/street_light.glb")
const BOLLARD_SCENE := preload("res://assets/props/bollard.glb")
const STREET_LIGHT_SCALE := LAMP_HEIGHT_M / 8.158134460449219
const STREET_LIGHT_PANEL := Vector3(0.0, 8.03471565246582, 0.7742050290107727)
const STREET_LIGHT_BASE := Vector3(0.0, 0.0, -0.9071458578109741)
static var _street_light_mesh: ArrayMesh


static func bollard_transform(at: Vector2, grid := {}) -> Transform3D:
	return Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * (0.9 / 1.0019999742507935)), to_3d(at, ground_height(grid, at)))


static func street_light_mesh() -> ArrayMesh:
	if _street_light_mesh != null: return _street_light_mesh
	_street_light_mesh = merged_model("street_light", STREET_LIGHT_SCENE).duplicate() as ArrayMesh
	var panel: StandardMaterial3D = _street_light_mesh.surface_get_material(1).duplicate()
	panel.emission_enabled = false
	_street_light_mesh.surface_set_material(1, panel)
	return _street_light_mesh


static func set_street_light_emission(level: float) -> void:
	var panel: StandardMaterial3D = street_light_mesh().surface_get_material(1)
	panel.emission_enabled = level > 0.01
	panel.emission_energy_multiplier = 3.0 * level


static func street_light_transform(lamp: Vector2, toward: Vector2, grid := {}) -> Transform3D:
	var basis := Basis(Vector3.UP, atan2(toward.x, toward.y)).scaled(Vector3.ONE * STREET_LIGHT_SCALE)
	var offset := basis * STREET_LIGHT_PANEL
	var origin := to_3d(lamp) - Vector3(offset.x, 0.0, offset.z)
	var base := origin + basis * STREET_LIGHT_BASE
	origin.y = ground_height(grid, Vector2(base.x, base.z))
	return Transform3D(basis, origin)


static func street_light_position(lamp: Vector2, toward: Vector2, grid := {}) -> Vector3:
	return street_light_transform(lamp, toward, grid) * STREET_LIGHT_PANEL


static func lamp_posts_node(rows: Array, grid := {}) -> Node3D:
	street_light_mesh()  # immutable source prepared on the main thread
	return lamp_posts_from_arrays(lamp_posts_arrays(rows, grid))


static func lamp_posts_from_arrays(arrays: Dictionary) -> Node3D:
	if arrays.transforms.is_empty(): return null
	var node := Node3D.new()
	var multi := MultiMesh.new()
	multi.transform_format = MultiMesh.TRANSFORM_3D
	multi.mesh = street_light_mesh()
	multi.instance_count = arrays.transforms.size()
	for i in arrays.transforms.size(): multi.set_instance_transform(i, arrays.transforms[i])
	var instance := MultiMeshInstance3D.new()
	instance.multimesh = multi
	instance.layers = LAYER_BUILDINGS
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	node.add_child(instance)
	return node


## Worker-safe placements only; the shared source mesh is prepared and instanced on the main thread.
static func lamp_posts_arrays(rows: Array, grid := {}) -> Dictionary:
	var transforms: Array[Transform3D] = []
	for row: Array in rows:
		transforms.append(street_light_transform(row[0], row[1], grid))
	return {"transforms": transforms}


const SIGNAL_COLORS := [[Color(1.0, 0.12, 0.12), Color8(60, 10, 10)], [Color(1.0, 0.82, 0.0), Color8(60, 50, 0)], [Color(0.16, 0.94, 0.24), Color8(10, 50, 15)]]


## rows [post position, direction toward approaching traffic, lit [red, yellow, green]].
static func signals_node(rows: Array, grid := {}) -> MeshInstance3D:
	var out := _empty_arrays()
	for row: Array in rows:
		var at: Vector2 = row[0]
		var facing: Vector2 = row[1]
		var side := Vector2(-facing.y, facing.x) * 0.16
		var g := ground_height(grid, at)
		_part(out, PAINT, at.x - 0.06, at.x + 0.06, at.y - 0.06, at.y + 0.06, g, g + 2.6, Color8(70, 70, 70))
		_part(out, PAINT, at.x - 0.19, at.x + 0.19, at.y - 0.19, at.y + 0.19, g + 2.18, g + 3.02, Color8(15, 15, 15))
		for k in 3:
			var p: Vector2 = at + facing * 0.2
			var h := g + 2.84 - k * 0.26
			var lit: bool = row[2][k]
			out["part_now"] = LAMP if lit else PAINT
			_quad(out, to_3d(p - side * 0.65, h - 0.095), to_3d(p + side * 0.65, h - 0.095),
				to_3d(p + side * 0.65, h + 0.095), to_3d(p - side * 0.65, h + 0.095),
				SIGNAL_COLORS[k][0] if lit else SIGNAL_COLORS[k][1], to_3d(facing))
	return _world_node(out)


## A flat double-sided plate: `shape` in metres (right, up) around `centre`, `layer` lifts it off the plate behind.
static func _plate(out: Dictionary, centre: Vector3, side: Vector3, normal: Vector3, shape: PackedVector2Array, color: Color, layer := 0) -> void:
	for face in [1.0, -1.0]:
		var c: Vector3 = centre + normal * 0.004 * layer * face
		for i in shape.size():
			var a: Vector2 = shape[i]
			var b: Vector2 = shape[(i + 1) % shape.size()]
			_tri(out, c, c + side * a.x + Vector3.UP * a.y, c + side * b.x + Vector3.UP * b.y, color, normal * face)


static func _ngon(n: int, r: float, turn := 0.0) -> PackedVector2Array:
	var shape := PackedVector2Array()
	for i in n:
		shape.append(Vector2.from_angle(turn + TAU * i / n) * r)
	return shape


static func _rect(w: float, h: float) -> PackedVector2Array:
	return PackedVector2Array([Vector2(-w, -h) / 2.0, Vector2(w, -h) / 2.0, Vector2(w, h) / 2.0, Vector2(-w, h) / 2.0])


## Readable text on a plate, on both faces.
static func _plate_text(root: Node3D, text: String, centre: Vector3, normal: Vector3, size: float, color: Color) -> void:
	for face in [1.0, -1.0]:
		var label := Label3D.new()
		label.text = text
		label.font_size = 64
		label.pixel_size = size / 64.0
		label.modulate = color
		label.outline_size = 0
		label.double_sided = false
		var n: Vector3 = normal * face
		label.transform = Transform3D(Basis(Vector3.UP.cross(n), Vector3.UP, n), centre + n * 0.02)
		root.add_child(label)


## Static signs and site furniture, rows [kind, position, direction, extra]: stop, yield, bus and taxi plates on poles,
## speed cameras (extra: flashing), roadwork cones and barrier boards (extra: its length), fuel price pylons (extra: text).
static func plates_node(rows: Array, grid := {}) -> Node3D:
	var out := _empty_arrays()
	var root := Node3D.new()
	for row: Array in rows:
		var kind: String = row[0]
		var at: Vector2 = row[1]
		var g := 0.0 if grid.is_empty() else ground_height(grid, at)  # on the terrain, as the trees and railings are
		var f: Vector2 = row[2]
		var normal := Vector3(f.x, 0.0, f.y)
		var side := Vector3.UP.cross(normal)
		var pole := Color8(70, 70, 70)
		match kind:
			"cone":
				_car_box(out, at.x - 0.2, at.x + 0.2, at.y - 0.2, at.y + 0.2, g, g + 0.05, Color8(30, 30, 30))
				_frustum(out, at, 0.14, 0.03, g + 0.05, g + 0.72, Color8(245, 105, 25))
			"barrier":
				var length: float = row[3]
				var along := Vector3(f.x, 0.0, f.y)
				for x: float in [-length * 0.45, length * 0.45]:
					_car_box(out, at.x + f.x * x - 0.05, at.x + f.x * x + 0.05, at.y + f.y * x - 0.05, at.y + f.y * x + 0.05, g, g + 1.0, Color8(200, 200, 200))
				var face := Vector3.UP.cross(along)
				for k in 4:
					var middle := to_3d(at + f * (-length * 0.5 + length * (k + 0.5) / 4.0), g + 0.85)
					_plate(out, middle, along, face, _rect(length / 4.0, 0.3), Color8(235, 190, 35) if k % 2 == 0 else Color8(245, 245, 240))
			"camera":
				var housing := to_3d(at, g + 4.4)
				_car_box(out, at.x - 0.05, at.x + 0.05, at.y - 0.05, at.y + 0.05, g, g + 4.6, Color8(48, 52, 56))
				_car_box(out, at.x - 0.35, at.x + 0.35, at.y - 0.25, at.y + 0.25, g + 4.3, g + 4.9, Color8(35, 40, 44))
				_plate(out, housing + normal * 0.36 + Vector3.UP * 0.3, side, normal, _ngon(8, 0.09), Color8(220, 45, 35))
				if row[3]:
					out["part_now"] = LAMP
					_plate(out, housing + normal * 0.4 + Vector3.UP * 0.3, side, normal, _ngon(12, 0.45), Color8(255, 255, 235))
					out["part_now"] = PAINT
			"fuel":
				_car_box(out, at.x - 0.08, at.x + 0.08, at.y - 0.08, at.y + 0.08, g, g + 5.4, pole)
				var board := to_3d(at, g + 6.0)
				var width := maxf(1.6, 0.17 * (row[3] as String).length())
				_plate(out, board, side, normal, _rect(width + 0.2, 0.7), Color8(255, 205, 35))
				_plate(out, board, side, normal, _rect(width, 0.5), Color8(15, 22, 25), 1)
				_plate_text(root, row[3], board, normal, 0.3, Color8(255, 235, 120))
			_:  # a plate on a 2.2 m pole
				_car_box(out, at.x - 0.04, at.x + 0.04, at.y - 0.04, at.y + 0.04, g, g + 2.2, pole)
				var plate := to_3d(at, g + 2.0)
				match kind:
					"stop":
						_plate(out, plate, side, normal, _ngon(8, 0.32, TAU / 16.0), Color8(220, 30, 30))
						_plate(out, plate, side, normal, _ngon(8, 0.29, TAU / 16.0), Color8(245, 245, 240), 1)
						_plate(out, plate, side, normal, _ngon(8, 0.27, TAU / 16.0), Color8(220, 30, 30), 2)
						_plate_text(root, "STOP", plate, normal, 0.2, Color8(250, 250, 248))
					"yield":
						var tip := PackedVector2Array([Vector2(-0.4, 0.3), Vector2(0.4, 0.3), Vector2(0.0, -0.4)])
						_plate(out, plate, side, normal, tip, Color8(220, 30, 30))
						_plate(out, plate, side, normal, PackedVector2Array([tip[0] * 0.62 + Vector2(0, 0.04), tip[1] * 0.62 + Vector2(0, 0.04), tip[2] * 0.62 + Vector2(0, 0.04)]), Color8(245, 245, 240), 1)
					"bus":
						_plate(out, plate, side, normal, _rect(0.7, 0.7), Color8(20, 80, 170))
						_plate(out, plate, side, normal, _rect(0.66, 0.66), Color.WHITE, 1)
						_plate(out, plate, side, normal, _rect(0.58, 0.58), Color8(20, 80, 170), 2)
						_plate(out, plate, side, normal, _rect(0.42, 0.24), Color.WHITE, 3)
						for x: float in [-0.14, 0.0, 0.14]:
							_plate(out, plate + side * x + Vector3.UP * 0.04, side, normal, _rect(0.09, 0.08), Color8(20, 80, 170), 4)
					"taxi":
						_plate(out, plate, side, normal, _rect(0.9, 0.4), Color8(20, 20, 20))
						_plate(out, plate, side, normal, _rect(0.84, 0.34), Color8(255, 205, 25), 1)
						_plate_text(root, "TAXI", plate, normal, 0.26, Color8(20, 20, 20))
	var node := _world_node(out)
	if node != null:
		root.add_child(node)
	return root


## Live roadworks (entity_layer): a cone, a barrier board `length` long across the road.
func roadwork_cone(at: Vector2) -> void:
	place_body("cone", func() -> Dictionary:
		var out := _empty_arrays()
		_car_box(out, -0.2, 0.2, -0.2, 0.2, 0.0, 0.05, Color8(30, 30, 30))
		_car_box(out, -0.12, 0.12, -0.12, 0.12, 0.05, 0.45, Color8(245, 105, 25))
		_car_box(out, -0.09, 0.09, -0.09, 0.09, 0.45, 0.55, Color8(255, 240, 220))
		_car_box(out, -0.06, 0.06, -0.06, 0.06, 0.55, 0.72, Color8(245, 105, 25))
		return out, at, 0.0)


func roadwork_barrier(at: Vector2, heading: float, length: float) -> void:
	place_body("barrier|%.1f" % length, func() -> Dictionary:
		var out := _empty_arrays()
		for x: float in [-length * 0.45, length * 0.45]:
			_car_box(out, x - 0.05, x + 0.05, -0.05, 0.05, 0.0, 1.0, Color8(200, 200, 200))
		for k in 4:  # yellow and white panels along the board
			var x0 := -length * 0.5 + length * k / 4.0
			_car_box(out, x0, x0 + length / 4.0, -0.04, 0.04, 0.7, 1.0, Color8(235, 190, 35) if k % 2 == 0 else Color8(245, 245, 240))
		return out, at, heading)


## Step 6: scenery objects as simple shapes at their size and height:
## [length along its angle, width, height, colour]; the rest (shrubs, landmarks) elsewhere.
const PROPS := {"caravan": [6.0, 2.3, 2.5, Color8(238, 234, 220)], "caravan_with_car": [9.4, 2.5, 2.5, Color8(238, 234, 220)],
	"tent": [2.4, 2.0, 1.3, Color8(70, 120, 90)], "camper_van": [0.0, 2.3, 2.9, Color8(238, 234, 220)],  # camper_van: no default length, the row carries vehicles/base.py's (props errors without)
	"bench": [1.4, 0.45, 0.85, Color8(120, 82, 50)], "waste_basket": [0.4, 0.4, 0.9, Color8(60, 90, 60)],
	"bicycle_parking": [3.0, 0.6, 0.8, Color8(150, 150, 150)], "charging_station": [0.5, 0.3, 1.5, Color8(40, 120, 70)],
	"statue": [1.2, 1.2, 2.6, Color8(120, 110, 95)], "picnic_table": [1.8, 1.5, 0.75, Color8(130, 92, 58)],
	"firepit": [1.2, 1.2, 0.3, Color8(90, 85, 80)], "fountain": [4.0, 4.0, 0.6, Color8(170, 175, 180)],
	"gate": [3.0, 0.1, 1.2, Color8(90, 90, 92)], "sandpit": [2.6, 2.6, 0.3, Color8(200, 180, 130)],
	"swing": [3.4, 1.8, 2.2, Color8(170, 60, 50)], "slide": [3.2, 0.9, 1.8, Color8(220, 170, 40)],
	"spring_rider": [0.7, 0.3, 0.8, Color8(60, 150, 210)], "climbing_frame": [2.4, 2.4, 1.6, Color8(200, 80, 60)],
	"seesaw": [3.0, 0.3, 0.6, Color8(70, 140, 70)],
	# osm-render-gaps.md (gap_prop): row[3] is a skyline structure's height or a boulder's size from the server
	"power_pole": [0.0, 0.0, POLE_TOP_M, Color8(92, 72, 52)], "power_tower": [0.0, 0.0, 22.0, Color8(140, 145, 150)],
	"chimney": [0.0, 0.0, 25.0, Color8(150, 72, 58)], "mast": [0.0, 0.0, 30.0, Color8(200, 200, 205)],
	"tower": [0.0, 0.0, 30.0, Color8(170, 168, 160)], "communications_tower": [0.0, 0.0, 30.0, Color8(190, 190, 195)],
	"water_tower": [0.0, 0.0, 20.0, Color8(180, 182, 178)], "boulder": [0.0, 0.0, 1.0, Color8(118, 116, 110)],
	"level_crossing": [0.0, 0.0, 2.6, Color8(235, 235, 235)], "level_crossing_barrier": [0.0, 0.0, 1.0, Color8(235, 235, 235)]}
const GAP_KINDS := ["power_pole", "power_tower", "chimney", "mast", "tower", "communications_tower", "water_tower", "boulder",
	"level_crossing", "level_crossing_barrier"]
const POLE_TOP_M := 9.0
const WIRE_M := 8.6  # the crossarm's height: where the wires hang
const WIRE_SPAN_MAX_M := 150.0


const BUS_STOP_SHELTER_SCENE := preload("res://assets/props/bus_stop_shelter.glb")

const PICNIC_TABLE_SCENE := preload("res://assets/props/picnic_table.glb")

const TRAVEL_TRAILER_SCENE := preload("res://assets/props/travel_trailer.glb")
const STATION_WAGON_SCENE := preload("res://assets/props/station_wagon.glb")
const TENT_SCENE := preload("res://assets/props/a_frame_tent.glb")
const STATIC_CAMPER_SCENE := preload("res://assets/vehicles/camper_van.glb")

const SWING_SCENE := preload("res://assets/props/swing_set.glb")
const SLIDE_SCENE := preload("res://assets/props/playground_slide.glb")
const SPRING_RIDER_SCENE := preload("res://assets/props/spring_rider.glb")
const CLIMBING_FRAME_SCENE := preload("res://assets/props/climbing_frame.glb")
const SWING_RIDE_SCENE := preload("res://assets/props/swing_ride.glb")
const FERRIS_WHEEL_SCENE := preload("res://assets/props/ferris_wheel.glb")
const CAROUSEL_SCENE := preload("res://assets/props/carousel.glb")
const SEESAW_SCENE := preload("res://assets/props/seesaw.glb")
static var _prop_model_surfaces := {}  # immutable source arrays, prepared on the main thread before chunk workers


static func swing_surfaces() -> Dictionary:
	return prop_model_surfaces("swing")


static func prop_model_surfaces(kind: String) -> Dictionary:
	if _prop_model_surfaces.has(kind):
		return _prop_model_surfaces[kind]
	if kind in ["caravan_with_car", "caravan", "tent", "camper_van"]:
		_prop_model_surfaces[kind] = _camping_model_surfaces(kind)
		return _prop_model_surfaces[kind]
	var slide := kind == "slide"
	var spring_rider := kind == "spring_rider"
	var climbing_frame := kind == "climbing_frame"
	var mesh := merged_model(kind, BUS_STOP_SHELTER_SCENE) if kind == "bus_stop_shelter" else merged_model(kind, PICNIC_TABLE_SCENE) if kind == "picnic_table" else merged_model(kind, SWING_RIDE_SCENE if kind == "swing_carousel" else FERRIS_WHEEL_SCENE) if kind in ["swing_carousel", "ferris_wheel"] else merged_model("carousel", CAROUSEL_SCENE) if kind == "carousel" else merged_model("seesaw", SEESAW_SCENE) if kind == "seesaw" else merged_model("climbing_frame", CLIMBING_FRAME_SCENE) if climbing_frame else merged_model("spring_rider" if spring_rider else ("playground_slide" if slide else "swing_set"), SPRING_RIDER_SCENE if spring_rider else (SLIDE_SCENE if slide else SWING_SCENE))
	var bounds := mesh.get_aabb()
	if kind == "bus_stop_shelter":
		# Godot does not import glTF transmission; retain the authored tint as alpha glass.
		for surface in mesh.get_surface_count():
			var material: StandardMaterial3D = mesh.surface_get_material(surface)
			if "glass_" in material.resource_name:
				material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				material.albedo_color.a = 0.15 if material.resource_name.ends_with("clear") else 0.65
	var scale := minf(3.2 / bounds.size.z, minf(1.8 / bounds.size.y, 0.9 / bounds.size.x)) if slide else minf(3.4 / bounds.size.x, minf(2.2 / bounds.size.y, 1.8 / bounds.size.z))
	if spring_rider: scale = 0.8 / bounds.size.y
	if climbing_frame: scale = minf(2.4 / bounds.size.x, minf(1.6 / bounds.size.y, 2.4 / bounds.size.z))
	if kind in ["carousel", "swing_carousel", "ferris_wheel"]: scale = 1.0
	if kind == "picnic_table": scale = minf(1.8 / bounds.size.x, minf(0.75 / bounds.size.y, 1.5 / bounds.size.z))
	if kind == "bus_stop_shelter": scale = 1.0
	if kind == "seesaw": scale = minf(3.0 / bounds.size.x, minf(0.6 / bounds.size.y, 0.3 / bounds.size.z))
	var centre := Vector3(bounds.get_center().x, bounds.position.y, bounds.get_center().z)
	var basis := Basis(Vector3.UP, PI/2.0) if slide or spring_rider else Basis.IDENTITY
	var surfaces := {}
	for surface in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(surface)
		var part := {"verts": PackedVector3Array(), "normals": PackedVector3Array(), "uv": PackedVector2Array(), "tangents": PackedFloat32Array(), "material": mesh.surface_get_material(surface)}
		for index: int in arrays[Mesh.ARRAY_INDEX]:
			part.verts.append(basis * (arrays[Mesh.ARRAY_VERTEX][index] - centre) * scale)
			part.normals.append(basis * arrays[Mesh.ARRAY_NORMAL][index])
			part.uv.append(arrays[Mesh.ARRAY_TEX_UV][index] if arrays[Mesh.ARRAY_TEX_UV] != null else Vector2.ZERO)
			var source_tangents = arrays[Mesh.ARRAY_TANGENT]
			var tangent: Vector3 = basis * Vector3(source_tangents[index*4], source_tangents[index*4+1], source_tangents[index*4+2]) if source_tangents != null else part.normals[-1].cross(Vector3.FORWARD).normalized()
			if tangent.length_squared() < 0.1: tangent = Vector3.RIGHT
			part.tangents.append_array(PackedFloat32Array([tangent.x,tangent.y,tangent.z,source_tangents[index*4+3] if source_tangents != null else 1.0]))
		surfaces[kind+":"+str(surface)] = part
	_prop_model_surfaces[kind] = surfaces
	return surfaces


static func shelter_ground_surfaces(out: Dictionary, footprint: PackedVector2Array) -> Dictionary:
	var bounds := Rect2(footprint[0],Vector2.ZERO)
	for point in footprint: bounds = bounds.expand(point)
	var surfaces := {}
	for key in ["ground","road"]:
		var source: PackedVector3Array = out.get(key,PackedVector3Array())
		var nearby := PackedVector3Array()
		for i in range(0,source.size(),3):
			var triangle := Rect2(Vector2(source[i].x,source[i].z),Vector2.ZERO)
			for k in [1,2]: triangle = triangle.expand(Vector2(source[i+k].x,source[i+k].z))
			if bounds.intersects(triangle,true):
				nearby.append_array(PackedVector3Array([source[i],source[i+1],source[i+2]]))
		surfaces[key] = nearby
	return surfaces


static func shelter_surface_lift(out: Dictionary, at: Vector2, draped: bool) -> float:
	var lift := 0.0
	# These are the actual flat ground/road triangles, before the shared DEM drape.
	for key in ["ground", "road"]:
		var vertices: PackedVector3Array = out.get(key,PackedVector3Array())
		for i in range(0,vertices.size(),3):
			var a := Vector2(vertices[i].x,vertices[i].z)
			var b := Vector2(vertices[i+1].x,vertices[i+1].z)
			var c := Vector2(vertices[i+2].x,vertices[i+2].z)
			if absf((b-a).cross(c-a)) < 0.000001: continue
			var winding := (b-a).cross(c-a)
			if (b-a).cross(at-a)*winding >= 0.0 and (c-b).cross(at-b)*winding >= 0.0 and (a-c).cross(at-c)*winding >= 0.0:
				lift = maxf(lift,road_lift(vertices[i].y) if draped else vertices[i].y)
	return lift


static func shelter_placement(footprint: PackedVector2Array) -> Dictionary:
	if footprint.size() != 4: return {}
	for point in footprint:
		if not point.is_finite(): return {}
	var along := footprint[1] - footprint[0]
	var back := footprint[3] - footprint[0]
	if along.length() < 0.01 or back.length() < 0.01 or absf(along.normalized().dot(back.normalized())) > 0.02: return {}
	if (footprint[0]+along+back).distance_to(footprint[2]) > 0.03: return {}
	# The first ordered edge faces the road; the authored opening faces +Z.
	var front := -back.normalized()
	var half := Vector2(1.565000057220459,0.8542499840259552)  # complete source horizontal bounds
	var centre := (footprint[0]+footprint[2])*0.5
	var angle := atan2(front.x,front.y)
	var scale := 1.0
	# Rounded streamed coordinates can skew edges slightly: contain every source corner.
	for i in 4:
		var edge := footprint[(i+1)%4]-footprint[i]
		if edge.length() < 0.01: return {}
		var normal := edge.normalized().orthogonal()
		var extent := 0.0
		for corner in [half,Vector2(-half.x,half.y),-half,Vector2(half.x,-half.y)]:
			extent = maxf(extent,absf(normal.dot(corner.rotated(-angle))))
		scale = minf(scale,absf(normal.dot(centre-footprint[i]))/extent)
	return {"at": centre, "angle": angle, "scale": scale}


static func camping_scale(kind: String, length: float) -> float:
	if kind != "camper_van": return 1.0
	var bounds := merged_model("static_camper_van", STATIC_CAMPER_SCENE).get_aabb()
	return minf(length / bounds.size.z, minf(2.5 / bounds.size.x, 2.9 / bounds.size.y))


static func _camping_model_surfaces(kind: String) -> Dictionary:
	var files := ["travel_trailer", "station_wagon"] if kind == "caravan_with_car" else ["travel_trailer" if kind == "caravan" else "a_frame_tent" if kind == "tent" else "camper_van"]
	var scenes := {"travel_trailer":TRAVEL_TRAILER_SCENE, "station_wagon":STATION_WAGON_SCENE, "a_frame_tent":TENT_SCENE, "camper_van":STATIC_CAMPER_SCENE}
	var meshes := []
	var bounds := AABB()
	var car_offset := 0.0
	for file: String in files:
		var mesh := merged_model("static_"+file, scenes[file])
		meshes.append(mesh)
		var box := mesh.get_aabb()
		var oriented := AABB(Vector3(-box.size.z/2,0,-box.size.x/2), Vector3(box.size.z,box.size.y,box.size.x))
		if file == "station_wagon":
			# The authored coupler overlaps the rear bumper by 2 cm at towing height.
			car_offset = meshes[0].get_aabb().size.z/2 + box.size.z/2 - 0.02
			oriented.position.x += car_offset
		bounds = oriented if meshes.size()==1 else bounds.merge(oriented)
	var envelope := Vector3(9.4,2.5,2.5) if kind=="caravan_with_car" else Vector3(6.2,2.5,2.5) if kind=="caravan" else Vector3(3.2,1.3,2.4)
	var scale := 1.0 if kind=="camper_van" else minf(envelope.x/bounds.size.x,minf(envelope.y/bounds.size.y,envelope.z/bounds.size.z))
	var centre := Vector3(bounds.get_center().x,0,bounds.get_center().z)
	var basis := Basis(Vector3.UP, PI/2)
	var result := {}
	for n in meshes.size():
		var mesh: ArrayMesh = meshes[n]
		var source_box := mesh.get_aabb()
		var source_centre := Vector3(source_box.get_center().x,source_box.position.y,source_box.get_center().z)
		for surface in mesh.get_surface_count():
			var arrays := mesh.surface_get_arrays(surface)
			var part := {"verts":PackedVector3Array(),"normals":PackedVector3Array(),"uv":PackedVector2Array(),"tangents":PackedFloat32Array(),"material":mesh.surface_get_material(surface)}
			for index: int in arrays[Mesh.ARRAY_INDEX]:
				var point: Vector3 = basis*(arrays[Mesh.ARRAY_VERTEX][index]-source_centre)
				if n==1:point.x+=car_offset
				part.verts.append((point-centre)*scale)
				part.normals.append(basis*arrays[Mesh.ARRAY_NORMAL][index])
				part.uv.append(arrays[Mesh.ARRAY_TEX_UV][index] if arrays[Mesh.ARRAY_TEX_UV]!=null else Vector2.ZERO)
				var source_tangents = arrays[Mesh.ARRAY_TANGENT]
				var tangent: Vector3 = basis*Vector3(source_tangents[index*4],source_tangents[index*4+1],source_tangents[index*4+2]) if source_tangents!=null else part.normals[-1].cross(Vector3.FORWARD).normalized()
				if tangent.length_squared()<0.1:tangent=Vector3.RIGHT
				part.tangents.append_array(PackedFloat32Array([tangent.x,tangent.y,tangent.z,source_tangents[index*4+3] if source_tangents!=null else 1.0]))
			result[kind+":"+str(n)+":"+str(surface)]=part
	return result


static func _model_prop(out: Dictionary, at: Vector2, angle: float, kind: String, scale := 1.0, grounding := {}) -> void:
	var placement := Transform3D(Basis(Vector3.UP, angle), to_3d(at))
	var lifts := {}
	if not out.has("prop_surfaces"): out["prop_surfaces"] = {}
	var surfaces := prop_model_surfaces(kind)
	for key in surfaces:
		var source: Dictionary = surfaces[key]
		if not out.prop_surfaces.has(key):
			out.prop_surfaces[key] = {"verts": PackedVector3Array(), "normals": PackedVector3Array(), "uv": PackedVector2Array(), "tangents": PackedFloat32Array(), "material": source.material}
		var target: Dictionary = out.prop_surfaces[key]
		for i in source.verts.size():
			var vertex: Vector3 = placement * (source.verts[i] * scale)
			if not grounding.is_empty():
				var point := Vector2(vertex.x,vertex.z)
				if not lifts.has(point): lifts[point] = shelter_surface_lift(grounding.ground,point,grounding.draped)
				vertex.y += lifts[point]
			target.verts.append(vertex)
			target.normals.append(placement.basis * source.normals[i])
			var tangent: Vector3 = placement.basis * Vector3(source.tangents[i*4], source.tangents[i*4+1], source.tangents[i*4+2])
			target.tangents.append_array(PackedFloat32Array([tangent.x, tangent.y, tangent.z, source.tangents[i*4+3]]))
		target.uv.append_array(source.uv)


static func props(out: Dictionary, rows: Array) -> void:  # rows [position, angle, kind, length (camper_van: the server's), bench: backrest 0/1]
	for row: Array in rows:
		var look: Array = PROPS.get(row[2], [])
		if look.is_empty():
			continue
		if row[2] in ["swing", "slide", "spring_rider", "climbing_frame", "seesaw", "picnic_table"]:
			if not (row[0] as Vector2).is_finite() or not is_finite(float(row[1])): continue
			_model_prop(out, row[0], float(row[1]), row[2])
			continue
		if GAP_KINDS.has(row[2]):
			_gap_prop(out, row[0], float(row[1]), str(row[2]), float(row[3] if row.size() > 3 else look[2]), look[3])
			continue
		var length := float(row[3] if row.size() > 3 else look[0])
		if length <= 0.0:  # a camper van without the server's length (map_chunks): an error, not a flat deck
			push_error("prop %s without its length" % row[2])
			continue
		var along: Vector2 = Vector2(cos(row[1]), -sin(row[1])) * length * 0.5
		var across: Vector2 = along.orthogonal().normalized() * float(look[1]) * 0.5
		var at: Vector2 = row[0]
		if row[2] in ["caravan_with_car", "caravan", "tent", "camper_van"]:
			_model_prop(out, at, float(row[1]), row[2], camping_scale(row[2], length))
			continue
		if row[2] == "bicycle_parking":
			var u := along.normalized() * 0.03
			var v := across.normalized()
			for offset: float in [-1.2, -0.4, 0.4, 1.2]:
				var centre := at + along.normalized() * offset
				for member: Array in [[-0.3, -0.24, 0.0, 0.8], [0.24, 0.3, 0.0, 0.8], [-0.3, 0.3, 0.74, 0.8]]:
					_raised_polygon_at(out, "deck", PackedVector2Array([centre - u + v * member[0], centre + u + v * member[0],
						centre + u + v * member[1], centre - u + v * member[1]]), member[2], member[3], look[3])
			continue
		if row[2] == "bench":
			_bench(out, at, along, across, look[3], row.size() < 5 or bool(row[4]))
			continue
		_raised_polygon_at(out, "deck", PackedVector2Array([at - along - across, at + along - across, at + along + across, at - along + across]),
			0.0, look[2], look[3])


## A park bench (PROPS "bench"): three seat slats at 0.46 m, two backrest
## slats on the +across side up to 0.85 m (without them for OSM backrest=no),
## and a metal side frame at each end.
## The sitter faces -across (bench_sitting.py), hips on the seat's middle.
static func _bench(out: Dictionary, at: Vector2, along: Vector2, across: Vector2, wood: Color, backrest := true) -> void:
	var u := along.normalized()
	var v := across.normalized()
	var half := along.length()
	var depth := across.length()  # half the seat's depth
	var piece := func(u0: float, u1: float, v0: float, v1: float, z0: float, z1: float, color: Color) -> void:
		_raised_polygon_at(out, "deck", PackedVector2Array([at + u * u0 + v * v0, at + u * u1 + v * v0, at + u * u1 + v * v1, at + u * u0 + v * v1]), z0, z1, color)
	for slat in 3:  # the seat
		var v0 := -depth + slat * depth * 2.0 / 3.0
		piece.call(-half, half, v0 + 0.01, v0 + depth * 2.0 / 3.0 - 0.01, 0.42, 0.46, wood)
	for z in ([0.56, 0.72] if backrest else []):  # the backrest
		piece.call(-half, half, depth - 0.04, depth, z, z + 0.11, wood)
	var metal := Color8(55, 58, 62)
	for end in [-1.0, 1.0]:
		var u0: float = end * (half - 0.12)
		piece.call(u0 - 0.03, u0 + 0.03, -depth + 0.03, -depth + 0.08, 0.0, 0.42, metal)  # front leg
		piece.call(u0 - 0.03, u0 + 0.03, depth - 0.08, depth - 0.03, 0.0, 0.85 if backrest else 0.42, metal)  # back leg and backrest upright
		piece.call(u0 - 0.03, u0 + 0.03, -depth + 0.03, depth - 0.03, 0.36, 0.42, metal)  # the seat's bearer


## osm-render-gaps.md: visual only, nothing collides with these. `size`: the
## height (skyline structures, poles) or a boulder's size; `angle` the road's
## direction at a level crossing.
static func _gap_prop(out: Dictionary, at: Vector2, angle: float, kind: String, size: float, color: Color) -> void:
	var ring := func(radius: float, sides: int, wobble: float) -> PackedVector2Array:
		var points := PackedVector2Array()
		for i in sides:
			var a := TAU * i / sides
			points.append(at + Vector2(cos(a), sin(a)) * radius * (1.0 + wobble * sin(a * 3.0 + at.x)))
		return points
	var along := Vector2(cos(angle), -sin(angle))
	var across := along.orthogonal()
	match kind:
		"power_pole":  # a wooden pole and its crossarm
			_box3d(out, "deck", at, 0.13, 0.0, size, color)
			_sloped_wall(out, at - across * 0.9, at + across * 0.9, 0.12, WIRE_M, WIRE_M, 0.12, color)
		"power_tower":  # a lattice-style tower: four legs narrowing upwards, two crossarms
			for corner in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
				var first: int = out["deck"].size()
				_box3d(out, "deck", at + corner * 2.0, 0.12, 0.0, size, color)
				for i in range(first, out["deck"].size()):
					out["deck"][i] -= to_3d(corner * (1.2 * out["deck"][i].y / size))
			for z in [size * 0.75, size - 0.3]:
				_sloped_wall(out, at - across * 5.0, at + across * 5.0, 0.3, z, z, 0.3, color)
		"chimney":
			_raised_polygon_at(out, "deck", ring.call(1.2, 10, 0.0), 0.0, size, color)
		"mast":
			_box3d(out, "deck", at, 0.35, 0.0, size, color)
		"tower", "communications_tower":
			_raised_polygon_at(out, "deck", ring.call(2.0, 8, 0.0), 0.0, size - 3.0, color)
			_raised_polygon_at(out, "deck", ring.call(3.2, 8, 0.0), size - 3.0, size, color)
		"water_tower":  # a shaft and its tank
			_raised_polygon_at(out, "deck", ring.call(1.6, 10, 0.0), 0.0, size * 0.7, color)
			_raised_polygon_at(out, "deck", ring.call(5.0, 12, 0.0), size * 0.7, size, color)
		"boulder":  # a lumpy rock, wider than tall
			_raised_polygon_at(out, "deck", ring.call(size * 0.7, 7, 0.15), 0.0, size * 0.6, color)
			_raised_polygon_at(out, "deck", ring.call(size * 0.45, 7, 0.2), size * 0.6, size, color)
		"level_crossing":  # a crossbuck (St Andrew's cross) on a post either side of the road
			for side in [-1.0, 1.0]:
				var post: Vector2 = at + across * side * 4.0
				_box3d(out, "deck", post, 0.05, 0.0, 2.6, Color8(70, 70, 70))
				_sloped_wall(out, post - across * 0.6, post + across * 0.6, 0.03, 1.8, 2.5, 0.15, color)
				_sloped_wall(out, post - across * 0.6, post + across * 0.6, 0.03, 2.5, 1.8, 0.15, color)
		_:  # level_crossing_barrier: a lowered boom across each half of the road
			for side in [-1.0, 1.0]:
				var post: Vector2 = at + across * side * 4.0
				_box3d(out, "deck", post, 0.15, 0.0, 1.0, Color8(70, 70, 70))
				_sloped_wall(out, post, post - across * side * 3.8, 0.08, 0.85, 0.85, 0.1, Color8(215, 40, 40))


## osm-render-gaps.md: a sagging wire between consecutive poles of a power
## line (lines [pole positions]); spans over WIRE_SPAN_MAX_M stay unwired.
static func power_lines(out: Dictionary, lines: Array) -> void:
	for line: PackedVector2Array in lines:
		for i in line.size() - 1:
			var a := line[i]
			var b := line[i + 1]
			var span := a.distance_to(b)
			if span < 1.0 or span > WIRE_SPAN_MAX_M:
				continue
			var sag := span * 0.02
			for k in 4:  # a parabola in four pieces
				var t0 := k / 4.0
				var t1 := (k + 1) / 4.0
				_sloped_wall(out, a.lerp(b, t0), a.lerp(b, t1), 0.0, WIRE_M - 4.0 * sag * t0 * (1.0 - t0),
					WIRE_M - 4.0 * sag * t1 * (1.0 - t1), 0.04, Color8(40, 40, 42))


## Step 6: amusement rides from their footprint loop (attraction_draw's
## kinds): a roller coaster's track rising and falling on supports, a drop
## tower, a carousel's or swing carousel's canopy on its pole, a Ferris
## wheel's cabins standing in a ring over its A-frame. rows [kind, loop].
const RIDE_COLORS := [Color8(232, 76, 65), Color8(248, 194, 62), Color8(65, 160, 198), Color8(160, 94, 185)]


## Fit the authored ride inside a circle contained by the mapped footprint, without enlarging it.
static func carousel_scale(loop: PackedVector2Array, centre: Vector2, kind := "carousel") -> float:
	if loop.size() < 4 or not loop[0].is_equal_approx(loop[-1]) or absf(_signed_area(loop)) < 0.00001 or not Geometry2D.is_point_in_polygon(centre, loop): return 0.0
	var radius := INF
	for i in loop.size()-1:
		radius = minf(radius, centre.distance_to(Geometry2D.get_closest_point_to_segment(centre,loop[i],loop[i+1])))
	var bounds := merged_model(kind, SWING_RIDE_SCENE if kind == "swing_carousel" else FERRIS_WHEEL_SCENE if kind == "ferris_wheel" else CAROUSEL_SCENE).get_aabb()
	return minf(1.0, radius / Vector2(bounds.size.x,bounds.size.z).length() * 2.0)


static func ride_angle(kind: String, loop: PackedVector2Array, centre: Vector2) -> float:
	if kind != "ferris_wheel": return 0.0
	var far := loop[0]
	for point in loop:
		if point.distance_squared_to(centre) > far.distance_squared_to(centre) + 0.001: far = point
	return -(far - centre).angle()


static func attractions(out: Dictionary, rows: Array) -> void:
	for row: Array in rows:
		var loop: PackedVector2Array = row[1]
		if loop.size() < 4:
			continue
		var centre := Vector2.ZERO
		for i in loop.size() - 1:
			centre += loop[i] / (loop.size() - 1)
		match str(row[0]):
			"roller_coaster":
				var height := func(i: int) -> float: return 3.0 + 3.0 * (0.5 + 0.5 * sin(i * 0.4))
				for i in loop.size() - 1:
					_sloped_strip(out, "deck", loop[i], loop[i + 1], 0.6, height.call(i), height.call((i + 1) % (loop.size() - 1)), Color8(211, 70, 55))
					if i % 3 == 0:
						_box3d(out, "deck", loop[i], 0.12, 0.0, height.call(i), Color8(104, 79, 65))
			"drop_tower":
				_box3d(out, "deck", centre, 1.2, 0.0, 30.0, Color8(91, 108, 126))
				_box3d(out, "deck", centre, 2.0, 8.0, 9.0, RIDE_COLORS[0])
			"carousel", "swing_carousel", "ferris_wheel":
				var kind := str(row[0])
				var scale := carousel_scale(loop, centre, kind)
				if scale > 0.0: _model_prop(out, centre, ride_angle(kind, loop, centre), kind, scale)



## Step 6: a biergarten's tables (benches either side, now and then an
## umbrella) and a cemetery's graves (a plot, its headstone), snowed over as the 2D ones.
static func site_details(out: Dictionary, rows: Array, snow: float) -> void:
	var snowy := Color8(215, 224, 232)
	for row: Array in rows:
		var at: Vector2 = row[0]
		if row[1] == "biergarten":
			var wood := Color8(140, 94, 52).lerp(snowy, snow * 0.7)
			_raised_polygon_at(out, "deck", _rect_at(at, 1.1, 0.45), 0.0, 0.75, wood)
			for side: float in [-1.0, 1.0]:
				_raised_polygon_at(out, "deck", _rect_at(at + Vector2(0, side * 0.95), 1.1, 0.16), 0.0, 0.45, wood)
			if fposmod(sin(at.dot(Vector2(0.73, 0.37))) * 43758.0, 1.0) < 0.4:
				_box3d(out, "deck", at, 0.04, 0.75, 2.2, Color8(236, 209, 161))
				_raised_polygon_at(out, "deck", _rect_at(at, 1.25, 1.25), 2.2, 2.3, Color8(185, 67, 45).lerp(snowy, snow * 0.8))
		else:
			_raised_polygon_at(out, "deck", _rect_at(at, 0.65, 0.9), 0.0, 0.08, Color8(68, 80, 57).lerp(snowy, snow * 0.85))
			_raised_polygon_at(out, "deck", _rect_at(at - Vector2(0, 0.8), 0.6, 0.1), 0.0, 0.85, Color8(155, 157, 150).lerp(snowy, snow * 0.5))


static func _rect_at(at: Vector2, half_x: float, half_y: float) -> PackedVector2Array:
	return PackedVector2Array([at + Vector2(-half_x, -half_y), at + Vector2(half_x, -half_y), at + Vector2(half_x, half_y), at + Vector2(-half_x, half_y)])


## One piece of a deck from a to b: its road surface (the road mesh: wet,
## snowy, patterned), the slab under it with a casting top just below the
## surface, its sides and underside.
static func _deck_piece(out: Dictionary, a: Vector2, b: Vector2, half: float, ha: float, hb: float, color: Color, lift: float) -> void:
	_sloped_strip(out, "road", a, b, half, ha + lift, hb + lift, color, Vector2(ROAD_SURFACE, 0), Vector2(0, 1))
	_sloped_strip(out, "deck", a, b, half, ha - 0.02, hb - 0.02, DECK_COLOR)
	_sloped_strip(out, "deck", a, b, half, ha - SLAB_M, hb - SLAB_M, DECK_COLOR, Vector2.ZERO, Vector2.ZERO, true)
	var side := (b - a).normalized().orthogonal() * half
	for s: float in [1.0, -1.0]:
		_sloped_wall(out, a + side * s, b + side * s, 0.0, ha - SLAB_M, hb - SLAB_M, SLAB_M, DECK_COLOR, side * s)


## A strip from a to b, `half` either side, at heights ha..hb; `down`: facing down (an underside).
static func _sloped_strip(out: Dictionary, key: String, a: Vector2, b: Vector2, half: float, ha: float, hb: float, color: Color,
		uv := Vector2.ZERO, uv2 := Vector2.ZERO, down := false) -> void:
	var side := (b - a).normalized().orthogonal() * half
	var corners := [to_3d(a - side, ha), to_3d(b - side, hb), to_3d(b + side, hb), to_3d(a + side, ha)]
	for tri in [[0, 1, 2], [0, 2, 3]]:
		var p: Vector3 = corners[tri[0]]
		var q: Vector3 = corners[tri[1]]
		var r: Vector3 = corners[tri[2]]
		if ((q - p).cross(r - p).y > 0.0) != down:  # Godot's clockwise front faces: the cross points away from the viewer
			var t := q
			q = r
			r = t
		_ground_push(out, key, p, q, r, color, uv, uv2)


## A wall `thick` thick along a..b, standing `tall` on heights ha..hb (both sides and its top), facing `outward` if given.
static func _sloped_wall(out: Dictionary, a: Vector2, b: Vector2, thick: float, ha: float, hb: float, tall: float, color: Color,
		outward := Vector2.ZERO) -> void:
	if a.distance_squared_to(b) < 1e-6:
		return
	var side := (b - a).normalized().orthogonal()
	var faces := [outward] if outward != Vector2.ZERO else [side, -side]
	for facing: Vector2 in faces:
		var off := facing.normalized() * thick * 0.5
		var quad := [to_3d(a + off, ha), to_3d(b + off, hb), to_3d(b + off, hb + tall), to_3d(a + off, ha + tall)]
		for tri in [[0, 1, 2], [0, 2, 3]]:
			var p: Vector3 = quad[tri[0]]
			var q: Vector3 = quad[tri[1]]
			var r: Vector3 = quad[tri[2]]
			if (q - p).cross(r - p).dot(to_3d(facing)) > 0.0:
				var t := q
				q = r
				r = t
			_ground_push(out, "deck", p, q, r, color, Vector2.ZERO, Vector2.ZERO)
	if thick > 0.0:
		_sloped_strip(out, "deck", a, b, thick * 0.5, ha + tall, hb + tall, color)


## A square post (half width `half`) from `bottom` to `top`.
static func _box3d(out: Dictionary, key: String, at: Vector2, half: float, bottom: float, top: float, color: Color) -> void:
	var square := PackedVector2Array([at + Vector2(-half, -half), at + Vector2(half, -half), at + Vector2(half, half), at + Vector2(-half, half)])
	_raised_polygon_at(out, key, square, bottom, top, color)


## A prism over `polygon` from `bottom` to `top`: its top and walls.
static func _raised_polygon_at(out: Dictionary, key: String, polygon: PackedVector2Array, bottom: float, top: float, color: Color) -> void:
	if polygon.size() < 3:
		return
	_flat_polygon(out, polygon, top, color, key)
	var winding := signf(_signed_area(polygon))
	for i in polygon.size():
		var p := polygon[i]
		var q := polygon[(i + 1) % polygon.size()]
		var edge := q - p
		if edge.length_squared() > 1e-6:
			_ground_wall(out, p, q, bottom, top, color, Vector2(edge.y, -edge.x) * winding, key)


static func _flat_polygon(out: Dictionary, polygon: PackedVector2Array, h: float, color: Color, key: String, uv := Vector2.ZERO) -> void:
	var triangles := Geometry2D.triangulate_polygon(polygon) if polygon.size() >= 3 else PackedInt32Array()
	for t in range(0, triangles.size(), 3):
		_ground_tri(out, polygon[triangles[t]], polygon[triangles[t + 1]], polygon[triangles[t + 2]], h, color, key, uv)


## A traffic island: its top at `top` and its kerb walls down to the ground.
static func _raised_polygon(out: Dictionary, polygon: PackedVector2Array, top: float, color: Color) -> void:
	if polygon.size() < 3:
		return
	_flat_polygon(out, polygon, top, color, "ground")
	var winding := signf(_signed_area(polygon))
	for i in polygon.size():
		var p := polygon[i]
		var q := polygon[(i + 1) % polygon.size()]
		var edge := q - p
		if edge.length_squared() > 1e-6:
			_ground_wall(out, p, q, 0.0, top, Color8(150, 150, 145), Vector2(edge.y, -edge.x) * winding, "ground")


static func _signed_area(polygon: PackedVector2Array) -> float:
	var area := 0.0
	for i in polygon.size():
		area += polygon[i].cross(polygon[(i + 1) % polygon.size()])
	return area * 0.5


## A speed bump (bumps_of row) as its profile: cross-sections along the road, each a strip of two triangles between its heights,
## walls down both sides. Its top is where road_surface_height puts the car: the road's mid-rank top plus bump_profile (on a DEM
## drape the mesh height is the one road_lift turns into road_lift(top) + the profile).
static func _bump(out: Dictionary, bump: Array, draped: bool) -> void:
	var a: Vector2 = bump[0]
	var along: Vector2 = bump[1] - a
	var length := along.length()
	var u := along / length
	var side := Vector2(-u.y, u.x) * float(bump[2])
	var shape: Array = BUMP_PROFILES.get(str(bump[3]), BUMP_PROFILES["bump"])
	var cuts := []  # a ramped table: 12 pieces up, one flat top, 12 down (the drape's lift kinks at 5 cm: a long piece misses it by mm)
	var ramp: float = shape[2]
	var n := clampi(ceili(length / 0.25), 8, 16) if ramp == 0.0 else 12
	for i in n + 1:
		cuts.append(length * i / n if ramp == 0.0 else ramp * i / n)
	if ramp > 0.0:
		for i in n + 1:
			cuts.append(length - ramp + ramp * i / n)
	var color := Color8(45, 42, 40)
	var base := ROAD_M + 0.008
	var lifted := road_lift(base)
	var prev_top := -1.0
	for i in cuts.size():
		var h := bump_profile(str(bump[3]), cuts[i])
		var top := (lifted + h) / DEM_GAP_SCALE if draped and lifted + h < DEM_GAP_SCALE * 0.05 else lifted + h - DEM_GAP_LIFT if draped else base + h
		var at: Vector2 = a + u * cuts[i]
		if i > 0:
			var p: Vector2 = a + u * cuts[i - 1]
			var corners := [to_3d(p - side, prev_top), to_3d(at - side, top), to_3d(at + side, top), to_3d(p + side, prev_top)]
			_ground_tri3(out, corners[0], corners[1], corners[2], color)
			_ground_tri3(out, corners[0], corners[2], corners[3], color)
			for k: float in [-1.0, 1.0]:
				_ground_wall(out, p + side * k, at + side * k, ROAD_M, prev_top, color, side * k, "road", top)
		prev_top = top


## One triangle of 3D points, wound clockwise as seen from +y like _ground_tri.
static func _ground_tri3(out: Dictionary, a: Vector3, b: Vector3, c: Vector3, color: Color) -> void:
	if (b - a).cross(c - a).y > 0.0:
		var t := b
		b = c
		c = t
	_ground_push(out, "road", a, b, c, color, Vector2.ZERO, Vector2.ZERO)


## A low box from `a` to `b`, `half` either side: a kerb.
static func _raised_strip(out: Dictionary, a: Vector2, b: Vector2, half: float, bottom: float, top: float, color: Color, key: String) -> void:
	var along := (b - a).normalized()
	var side := Vector2(-along.y, along.x) * half
	var corners := [a - side, b - side, b + side, a + side]
	_ground_quad(out, corners[0], corners[1], corners[2], corners[3], top, color, key)
	for i in 4:
		var p: Vector2 = corners[i]
		var q: Vector2 = corners[(i + 1) % 4]
		_ground_wall(out, p, q, bottom, top, color, (p + q) / 2.0 - (a + b) / 2.0, key)


## A vertical face from p to q, facing `outward` (on the ground plan).
static func _ground_wall(out: Dictionary, p: Vector2, q: Vector2, bottom: float, top: float, color: Color, outward: Vector2, key: String, top_q := NAN) -> void:
	var q_top := top if is_nan(top_q) else top_q  # a sloped top: `top` over p, `top_q` over q
	for tri in [[to_3d(p, bottom), to_3d(q, bottom), to_3d(q, q_top)], [to_3d(p, bottom), to_3d(q, q_top), to_3d(p, top)]]:
		var a: Vector3 = tri[0]
		var b: Vector3 = tri[1]
		var c: Vector3 = tri[2]
		if (b - a).cross(c - a).dot(to_3d(outward)) > 0.0:  # Godot's clockwise front faces: the cross points inward
			var t := b
			b = c
			c = t
		_ground_push(out, key, a, b, c, color, Vector2.ZERO, Vector2.ZERO)


## A puddle as a fan from its centre: UV2.x its distance out (1 at the rim),
## COLOR.a the wetness it shows from - the road shader grows it.
static func _puddle(out: Dictionary, at: Vector2, radius: float, shape: Array, reveal: float) -> void:
	var color := Color(RS.PUDDLE_COLOR, reveal)
	var rim := PackedVector2Array()
	for i in shape.size():
		var angle := TAU * i / shape.size()
		rim.append(at + Vector2(cos(angle), sin(angle)) * radius * float(shape[i]))
	for i in rim.size():
		var b := rim[i]
		var c := rim[(i + 1) % rim.size()]
		var verts := [to_3d(at, PUDDLE_M), to_3d(b, PUDDLE_M), to_3d(c, PUDDLE_M)]
		var reach := [0.0, 1.0, 1.0]
		if (verts[1] - verts[0]).cross(verts[2] - verts[0]).y > 0.0:
			verts = [verts[0], verts[2], verts[1]]
		out["road"].append_array(PackedVector3Array(verts))
		out["road_colors"].append_array(PackedColorArray([color, color, color]))
		out["road_uv"].append_array(PackedVector2Array([Vector2(ROAD_PUDDLE, 0), Vector2(ROAD_PUDDLE, 0), Vector2(ROAD_PUDDLE, 0)]))
		out["road_uv2"].append_array(PackedVector2Array([Vector2(reach[0], 0), Vector2(reach[1], 0), Vector2(reach[2], 0)]))


## A strip from `a` to `b`, `half` either side, `cap` beyond each end (closing the bends).
static func _ribbon(out: Dictionary, a: Vector2, b: Vector2, half: float, cap: float, h: float, color: Color,
		uv := Vector2.ZERO, uv2 := Vector2.ZERO) -> void:
	var along := (b - a).normalized()
	var side := Vector2(-along.y, along.x) * half
	a -= along * cap
	b += along * cap
	_ground_quad(out, a - side, b - side, b + side, a + side, h, color, "road", uv, uv2)


## A road's asphalt as one strip along `points`, `half` either side, capped by `half` past both ends
## (as _ribbon): joints mitre up to 2 x half out, sharper ones get a bevel triangle in each wedge.
static func _road_strip(out: Dictionary, points: PackedVector2Array, half: float, h: float, color: Color,
		uv := Vector2.ZERO, uv2 := Vector2.ZERO) -> void:
	var p := PackedVector2Array()
	for point in points:  # drop repeated points: they have no direction
		if p.is_empty() or point.distance_to(p[-1]) >= 1e-3:
			p.append(point)
	if p.size() < 2:
		return
	var dirs := PackedVector2Array()
	for i in p.size() - 1:
		dirs.append((p[i + 1] - p[i]).normalized())
	p[0] -= dirs[0] * half
	p[-1] += dirs[-1] * half
	var start := dirs[0].orthogonal() * half  # the current segment's start offset (one side; the other is -)
	for i in dirs.size():
		var end := dirs[i].orthogonal() * half
		var next_start := end
		if i + 1 < dirs.size():
			var normal := dirs[i].orthogonal() + dirs[i + 1].orthogonal()
			var cos_half := normal.length() / 2.0  # cos of half the turn
			if cos_half > 0.5:  # the mitre stays within 2 x half
				end = normal.normalized() * (half / cos_half)
				next_start = end
			else:  # bevel: fill both wedges at the joint
				next_start = dirs[i + 1].orthogonal() * half
				_ground_tri(out, p[i + 1], p[i + 1] + end, p[i + 1] + next_start, h, color, "road", uv, uv2)
				_ground_tri(out, p[i + 1], p[i + 1] - end, p[i + 1] - next_start, h, color, "road", uv, uv2)
		_ground_quad(out, p[i] - start, p[i + 1] - end, p[i + 1] + end, p[i] + start, h, color, "road", uv, uv2)
		start = next_start


static func _ground_quad(out: Dictionary, a: Vector2, b: Vector2, c: Vector2, d: Vector2, h: float, color: Color, key := "ground",
		uv := Vector2.ZERO, uv2 := Vector2.ZERO) -> void:
	_ground_tri(out, a, b, c, h, color, key, uv, uv2)
	_ground_tri(out, a, c, d, h, color, key, uv, uv2)


## One flat triangle seen from above: wound clockwise as seen from +y (Godot's front faces).
static func _ground_tri(out: Dictionary, a: Vector2, b: Vector2, c: Vector2, h: float, color: Color, key := "ground",
		uv := Vector2.ZERO, uv2 := Vector2.ZERO) -> void:
	if (to_3d(b) - to_3d(a)).cross(to_3d(c) - to_3d(a)).y > 0.0:
		var t := b
		b = c
		c = t
	_ground_push(out, key, to_3d(a, h), to_3d(b, h), to_3d(c, h), color, uv, uv2)


## The road mesh carries the road shader's UV (kind, pattern) and UV2 (puddle reach, drivable).
static func _ground_push(out: Dictionary, key: String, a: Vector3, b: Vector3, c: Vector3, color: Color, uv: Vector2, uv2: Vector2) -> void:
	out[key].append_array(PackedVector3Array([a, b, c]))
	out[key + "_colors"].append_array(PackedColorArray([color, color, color]))
	if key == "road":
		out["road_uv"].append_array(PackedVector2Array([uv, uv, uv]))
		out["road_uv2"].append_array(PackedVector2Array([uv2, uv2, uv2]))


## A box from `a` to `b` on the ground plan, `half_width` either side,
## between heights `bottom` and `top`: four sides and the top (never seen
## from below), drawn and casting a shadow.
static func _box(out: Dictionary, a: Vector2, b: Vector2, half_width: float, bottom: float, top: float, color: Color) -> void:
	var along := (b - a).normalized()
	var side := Vector2(-along.y, along.x) * half_width
	var corners := [a - side, b - side, b + side, a + side]
	for key in ["verts", "shadow"]:
		for i in 4:
			var p: Vector2 = corners[i]
			var q: Vector2 = corners[(i + 1) % 4]
			var outward := ((p + q) / 2.0 - (a + b) / 2.0).normalized()
			var shade := baked(0.72 + 0.28 * clampf(outward.dot(LIGHT.normalized()) * 0.5 + 0.5, 0.0, 1.0))
			_quad(out, to_3d(p, bottom), to_3d(q, bottom), to_3d(q, top), to_3d(p, top), Color(color.r * shade, color.g * shade, color.b * shade),
				to_3d(outward), key)
		_quad(out, to_3d(corners[0], top), to_3d(corners[1], top), to_3d(corners[2], top), to_3d(corners[3], top), color, Vector3.UP, key)


## The building's shadow caster: its walls and a flat roof at the eaves
## (a gable's ridge is left out: a little shorter shadow, far fewer cases).
## A flat roof as seen from above in a Finnish town (Oulu's Valkea talo):
## a parapet round the edge, the lift and stair machine rooms on a block of
## three floors or more, a few vent units - placed by the building's own seed,
## so the same every time, and casting the sun's shadow.
const PARAPET_M := 0.7
const PARAPET_INSET_M := 0.35
const MACHINE_ROOM_MIN_AREA := 250.0


static func _roof_details(out: Dictionary, footprint: PackedVector2Array, height: float, floors: int,
		roof_color: Color, wall_color: Color, seed: float) -> void:
	var area := absf(BS.signed_area(footprint))
	if area < 40.0:
		return
	var rim := roof_color.lerp(Color.WHITE, 0.18)
	var inner_rings := Geometry2D.offset_polygon(footprint, -PARAPET_INSET_M)
	if inner_rings.size() == 1 and inner_rings[0].size() == footprint.size():
		var inner: PackedVector2Array = inner_rings[0]
		var outward := -1.0 if BS.signed_area(footprint) > 0.0 else 1.0
		var top := height + PARAPET_M
		for i in footprint.size():
			var a := footprint[i]
			var b := footprint[(i + 1) % footprint.size()]
			var ia := inner[i]
			var ib := inner[(i + 1) % inner.size()]
			if (b - a).length_squared() < 1e-4 or ia.distance_to(a) > 1.2 or ib.distance_to(b) > 1.2:
				continue  # the inset ring's corners in another order (a concave footprint): no parapet there
			var normal := Vector2(-(b - a).y, (b - a).x).normalized() * outward
			_quad(out, to_3d(a, height), to_3d(b, height), to_3d(b, top), to_3d(a, top), wall_color, to_3d(normal))  # outside
			_quad(out, to_3d(ia, height), to_3d(ib, height), to_3d(ib, top), to_3d(ia, top), wall_color, to_3d(-normal))  # inside
			_quad(out, to_3d(a, top), to_3d(b, top), to_3d(ib, top), to_3d(ia, top), rim, Vector3.UP)  # its top
		_shadow_ring(out["shadow"], footprint, height, top)
	# Machine rooms (lift, stairs) along the roof's longest edge, a few vents.
	var longest := 0
	for i in footprint.size():
		if footprint[i].distance_squared_to(footprint[(i + 1) % footprint.size()]) > footprint[longest].distance_squared_to(footprint[(longest + 1) % footprint.size()]):
			longest = i
	var along := (footprint[(longest + 1) % footprint.size()] - footprint[longest]).normalized()
	var across := Vector2(-along.y, along.x)
	var centre := Vector2.ZERO
	for p in footprint:
		centre += p
	centre /= footprint.size()
	var extent := 0.0
	for p in footprint:
		extent = maxf(extent, absf((p - centre).dot(along)))
	var box_color := roof_color.lerp(Color.WHITE, 0.1)
	if floors >= 3 and area >= MACHINE_ROOM_MIN_AREA:
		var rooms := clampi(1 + int(area / 1500.0), 1, 3)
		for k in rooms:
			var offset := (float(k) - (rooms - 1) / 2.0) * extent * 0.9 / rooms + (BS.unit(seed + k * 2.3) - 0.5) * 3.0
			var size := Vector2(4.0 + 2.0 * BS.unit(seed + k * 5.1), 3.0 + 1.5 * BS.unit(seed + k * 7.7))
			_roof_box(out, footprint, centre + along * offset, along, across, size, height, height + 2.8, box_color, wall_color)
	var vents := clampi(int(area / 200.0), 0, 6)
	for k in vents:
		var at := centre + along * (BS.unit(seed + k * 3.3) - 0.5) * extent * 1.6 \
			+ across * (BS.unit(seed + k * 4.9) - 0.5) * 6.0
		_roof_box(out, footprint, at, along, across, Vector2(1.1, 1.1), height, height + 1.0, box_color, wall_color)


## A box standing on the roof (a machine room, a vent), if it fits inside the footprint.
static func _roof_box(out: Dictionary, footprint: PackedVector2Array, at: Vector2, along: Vector2, across: Vector2,
		size: Vector2, base: float, top: float, top_color: Color, side_color: Color) -> void:
	var corners := PackedVector2Array([
		at - along * size.x / 2 - across * size.y / 2, at + along * size.x / 2 - across * size.y / 2,
		at + along * size.x / 2 + across * size.y / 2, at - along * size.x / 2 + across * size.y / 2])
	for c in corners:
		if not Geometry2D.is_point_in_polygon(c, footprint):
			return
	var centre := at
	for i in 4:
		var a := corners[i]
		var b := corners[(i + 1) % 4]
		var mid := (a + b) / 2.0
		var shade := baked(0.72 + 0.28 * clampf((mid - centre).normalized().dot(LIGHT.normalized()) * 0.5 + 0.5, 0.0, 1.0))
		_quad(out, to_3d(a, base), to_3d(b, base), to_3d(b, top), to_3d(a, top),
			Color(side_color.r * shade, side_color.g * shade, side_color.b * shade), to_3d(mid - centre))
	_quad(out, to_3d(corners[0], top), to_3d(corners[1], top), to_3d(corners[2], top), to_3d(corners[3], top), top_color, Vector3.UP)
	_shadow_prism(out["shadow"], corners, top)


## The parapet's own shadow: its walls, from the roof up.
static func _shadow_ring(verts: PackedVector3Array, footprint: PackedVector2Array, base: float, top: float) -> void:
	for i in footprint.size():
		var a := footprint[i]
		var b := footprint[(i + 1) % footprint.size()]
		verts.append_array(PackedVector3Array([to_3d(a, base), to_3d(b, base), to_3d(b, top), to_3d(a, base), to_3d(b, top), to_3d(a, top)]))


static func _shadow_prism(verts: PackedVector3Array, footprint: PackedVector2Array, height: float) -> void:
	for i in footprint.size():
		var a := footprint[i]
		var b := footprint[(i + 1) % footprint.size()]
		verts.append_array(PackedVector3Array([to_3d(a), to_3d(b), to_3d(b, height), to_3d(a), to_3d(b, height), to_3d(a, height)]))
	var triangles := Geometry2D.triangulate_polygon(footprint)
	for t in triangles:
		verts.append(to_3d(footprint[t], height))


## Window slots on a real wall: up to 3 a floor (2 on a
## house, every other floor), a storefront row on a commercial ground floor,
## lit deterministically (LIT_PROBABILITY).
const CATEGORY_WALL := 3  # a plain wall (a stadium's stands, map_chunks.stadium_stands): no window rows
const CATEGORY_RETAIL_HALL := 4  # ground-level shop glazing, plain walls above
const PIER_DECK_M := 1.0  # a pier's deck top above the water / ground
const PIER_POST_EVERY_M := 3.0
const PIER_POSTS_MAX := 400  # per chunk: bounded work on a long shoreline
const PIER_WOOD := Color8(120, 95, 65)
const CATEGORY_WOOD_HOUSE := 5  # a cabin or hut: house windows, plank walls (building_snow.gdshader)


static func _windows(out: Dictionary, a: Vector2, b: Vector2, normal: Vector2, height: float, floors: int, category: int, seed: float, arena: bool) -> void:
	var length := a.distance_to(b)
	if length < 12.0 / 9.0 or category == CATEGORY_WALL:
		return
	var house := category == 1
	var along := (b - a) / length
	var count := clampi(int(length / ((44.0 if house else 32.0) / 9.0)), 1, 2 if house else 3)
	var storey := minf(3.2, height / floors) if category == CATEGORY_RETAIL_HALL else height / floors
	for f in (1 if category == CATEGORY_RETAIL_HALL else floors):
		if house and floors > 1 and f % 2 == 1:
			continue
		var storefront := (category == 2 or category == CATEGORY_RETAIL_HALL) and f == 0
		var tall := storey * 0.55 * (1.45 if storefront else 0.75 if house else 1.0)
		var half := length / (count + 2) * 0.45 / 2.0 * (1.35 if storefront else 0.75 if house else 1.0)
		var bottom := storey * (f + 0.5) - tall / 2.0
		for w in count:
			var at := a + (b - a) * ((w + 1.0) / (count + 1.0))
			var p0 := at - along * half
			var p1 := at + along * half
			var color: Color = BS.STOREFRONT if storefront else BS.WINDOW
			var o := normal * WINDOW_OUT
			_quad(out, to_3d(p0 + o, bottom), to_3d(p1 + o, bottom), to_3d(p1 + o, bottom + tall), to_3d(p0 + o, bottom + tall), color, to_3d(normal))
			out["stats"]["windows"] += 1
			if unit_lit(seed + f * 3.71 + w * 1.37, storefront, category):
				o = normal * LIT_OUT
				_quad(out, to_3d(p0 + o, bottom), to_3d(p1 + o, bottom), to_3d(p1 + o, bottom + tall), to_3d(p0 + o, bottom + tall), color, to_3d(normal), "lit")
				out["stats"]["lit"] += 1
			if arena:
				o = normal * (LIT_OUT + 0.01)
				_quad(out, to_3d(p0 + o, bottom), to_3d(p1 + o, bottom), to_3d(p1 + o, bottom + tall), to_3d(p0 + o, bottom + tall), color, to_3d(normal), "arena")


## Windows per floor on a wall `length` long (the shader's bays): a ~3 m bay in
## town (Oulu's Valkea talo), 4.5 m on a house; none on a short or plain wall.
const WINDOW_BAY_M := 3.0
const HOUSE_WINDOW_BAY_M := 4.5


# A 0.25 m plank deck PIER_DECK_M up, 0.2 m posts every 3 m along its outline into the water.
static func _pier(out: Dictionary, poly: PackedVector2Array, _origin: Vector2) -> void:
	_raised_polygon_at(out, "deck", poly, PIER_DECK_M - 0.25, PIER_DECK_M, PIER_WOOD)
	var since := PIER_POST_EVERY_M
	for i in poly.size():
		var a := poly[i]
		var b := poly[(i + 1) % poly.size()]
		var steps := floori(a.distance_to(b) / 0.5)
		for k in steps:
			since += 0.5
			if since < PIER_POST_EVERY_M or int(out.get("pier_posts", 0)) >= PIER_POSTS_MAX:
				continue
			since = 0.0
			out["pier_posts"] = int(out.get("pier_posts", 0)) + 1
			_box3d(out, "deck", a.lerp(b, (k + 0.5) / steps), 0.1, -1.0, PIER_DECK_M - 0.25, PIER_WOOD.darkened(0.3))


static func window_count(length: float, category: int) -> int:
	if length < 1.5 or category == CATEGORY_WALL:
		return 0
	return maxi(1, roundi(length / (HOUSE_WINDOW_BAY_M if category == 1 else WINDOW_BAY_M)))


static func unit_lit(seed: float, storefront: bool, category: int) -> bool:
	return BS.unit(seed) < BS.LIT_PROBABILITY[2 if storefront else category if category == 1 else 0]


## A door at each OSM entrance, on its nearest wall, one storey high.
static func _doors(out: Dictionary, footprint: PackedVector2Array, entrances: Array, outward_sign: float, height: float, floors: int, origin: Vector2) -> void:
	for entrance in entrances:
		var at := MapMath.point(origin, entrance[0], entrance[1])
		var best := -1
		var best_distance := INF
		for i in footprint.size():
			var d := Geometry2D.get_closest_point_to_segment(at, footprint[i], footprint[(i + 1) % footprint.size()]).distance_to(at)
			if d < best_distance:
				best_distance = d
				best = i
		var a := footprint[best]
		var b := footprint[(best + 1) % footprint.size()]
		var along := (b - a).normalized()
		var o := Vector2(-along.y, along.x) * outward_sign * WINDOW_OUT
		var foot := Geometry2D.get_closest_point_to_segment(at, a, b) + o
		var half := clampf(a.distance_to(b) * 0.22, 0.33, 1.22) / 2.0
		var top := minf(2.2, height / floors * 0.8)
		_quad(out, to_3d(foot - along * half), to_3d(foot + along * half), to_3d(foot + along * half, top), to_3d(foot - along * half, top), BS.DOOR, to_3d(o))


## A simple pitched roof: the ridge along the longest edge's direction,
## through the centre, rising 0.3 x the half width (at most 4 m). Each side
## is one plane (height grows linearly toward the ridge), so the footprint is
## cut at the ridge line and each half triangulated with its vertex heights.
## Every wall under a sloping edge gets its gable: the wall continued up to
## the roof (godot-23). Returns the ridge's rise.
static func _gabled(out: Dictionary, footprint: PackedVector2Array, height: float, color: Color, wall_color: Color, steep := false) -> float:
	var longest := 0
	for i in footprint.size():
		if footprint[i].distance_squared_to(footprint[(i + 1) % footprint.size()]) > footprint[longest].distance_squared_to(footprint[(longest + 1) % footprint.size()]):
			longest = i
	var axis := (footprint[(longest + 1) % footprint.size()] - footprint[longest]).normalized()
	var normal := Vector2(-axis.y, axis.x)
	var centre := Vector2.ZERO
	for p in footprint:
		centre += p
	centre /= footprint.size()
	var reach := 0.0
	for p in footprint:
		reach = maxf(reach, absf((p - centre).dot(normal)))
	var rise := minf(12.0, reach) if steep else minf(4.0, reach * 0.3)  # steep: about 45 degrees (a church)
	var far := 10000.0
	for side: float in [1.0, -1.0]:
		var half := PackedVector2Array([centre - axis * far, centre + axis * far, centre + axis * far + normal * side * far, centre - axis * far + normal * side * far])
		var shade := color
		for facet in Geometry2D.intersect_polygons(footprint, half):
			var heights := PackedFloat32Array()
			for p in facet:
				heights.append(height + rise * (1.0 - absf((p - centre).dot(normal)) / reach) if reach > 0.0 else height)
			_polygon(out, facet, heights, shade)
	var outward_sign := -1.0 if BS.signed_area(footprint) > 0.0 else 1.0
	var roof_at := func(p: Vector2) -> float: return height + rise * (1.0 - absf((p - centre).dot(normal)) / reach) if reach > 0.0 else height
	for i in footprint.size():
		var a := footprint[i]
		var b := footprint[(i + 1) % footprint.size()]
		var top := [to_3d(b, roof_at.call(b)), to_3d(a, roof_at.call(a))]
		var da := (a - centre).dot(normal)
		var db := (b - centre).dot(normal)
		if signf(da) != signf(db) and da != db:  # the ridge crosses this wall: the gable's peak
			top.insert(1, to_3d(a.lerp(b, da / (da - db)), height + rise))
		if top.all(func(v): return v.y - height < 1e-3) or a.distance_squared_to(b) < 1e-6:
			continue  # an eave: the roof meets this wall at its top
		var edge := b - a
		var facing := to_3d(Vector2(-edge.y, edge.x).normalized() * outward_sign)
		var shade := baked(0.72 + 0.28 * clampf(Vector2(facing.x, facing.z).dot(LIGHT.normalized()) * 0.5 + 0.5, 0.0, 1.0))
		var wall := Color(wall_color.r * shade, wall_color.g * shade, wall_color.b * shade)
		var fan := [to_3d(b, height)] + top
		for t in fan.size() - 1:
			_tri(out, to_3d(a, height), fan[t], fan[t + 1], wall, facing)
	return rise
