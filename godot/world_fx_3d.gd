## One effect batch in the shared 3D world (docs/specs/remove-legacy-world-renderers.md,
## phase 4): ground rings, discs, upright strips and quads in unshaded vertex colours,
## depth tested and rebuilt each time the owner draws. Replaces the canvas `draw_*` of the
## ripples, splashes, holiday decorations, flags, bonfires, fireworks and target markers,
## so bridges, roofs and terrain occlude them from every camera. Layer metres in, 3D out:
## to_3d(p, h) is (x, h, y); `additive` batches glow instead of blending.
extends MeshInstance3D

var _v := PackedVector3Array()
var _c := PackedColorArray()


static func make(additive := false) -> Node:
	var fx: MeshInstance3D = preload("res://world_fx_3d.gd").new()
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.vertex_color_use_as_albedo = true
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	if additive:
		material.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	fx.material_override = material
	fx.layers = 1  # Buildings3D.LAYER_BUILDINGS: the gameplay camera's mask
	fx.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	fx.extra_cull_margin = 16384.0  # rebuilt around the view, never culled by a stale AABB
	return fx


func clear() -> void:
	_v.clear()
	_c.clear()


func tri(a: Vector3, b: Vector3, c: Vector3, color: Color) -> void:
	_v.append_array([a, b, c])
	_c.append_array([color, color, color])


func quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, color: Color) -> void:
	tri(a, b, c, color)
	tri(a, c, d, color)


## A strip of width `w` from a to b, flat on the ground when both are at one height.
func line(a: Vector3, b: Vector3, w: float, color: Color) -> void:
	var along := b - a
	if along.length_squared() < 1e-8:
		return
	var side := along.cross(Vector3.UP)
	if side.length_squared() < 1e-8:  # straight up: any horizontal side
		side = Vector3.RIGHT
	side = side.normalized() * w * 0.5
	quad(a - side, a + side, b + side, b - side, color)
	if absf(along.normalized().y) > 0.3:  # upright: a second strip across, so no angle is edge-on
		var cross := along.cross(side).normalized() * w * 0.5
		quad(a - cross, a + cross, b + cross, b - cross, color)


## `u` and `v` span the plane: flat on the ground by default, upright for a sign.
func ring(at: Vector3, radius: float, w: float, color: Color, segments := 24, u := Vector3.RIGHT, v := Vector3.BACK) -> void:
	for i in segments:
		var p := u * cos(TAU * i / segments) + v * sin(TAU * i / segments)
		var q := u * cos(TAU * (i + 1) / segments) + v * sin(TAU * (i + 1) / segments)
		quad(at + p * (radius - w * 0.5), at + p * (radius + w * 0.5), at + q * (radius + w * 0.5), at + q * (radius - w * 0.5), color)


func disc(at: Vector3, radius: float, color: Color, segments := 16, u := Vector3.RIGHT, v := Vector3.BACK) -> void:
	for i in segments:
		tri(at, at + (u * cos(TAU * i / segments) + v * sin(TAU * i / segments)) * radius,
			at + (u * cos(TAU * (i + 1) / segments) + v * sin(TAU * (i + 1) / segments)) * radius, color)


## A rounded lump: a double pyramid `rx` wide and `ry` above and below `at`.
func blob(at: Vector3, rx: float, ry: float, color: Color, segments := 8) -> void:
	for i in segments:
		var p := at + Vector3(cos(TAU * i / segments), 0.0, sin(TAU * i / segments)) * rx
		var q := at + Vector3(cos(TAU * (i + 1) / segments), 0.0, sin(TAU * (i + 1) / segments)) * rx
		tri(at + Vector3.UP * ry, p, q, color)
		tri(at - Vector3.UP * ry, q, p, color)


## Upload what was drawn since clear(); nothing drawn hides the node.
func commit() -> void:
	visible = not _v.is_empty()
	if not visible:
		mesh = null
		return
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _v
	arrays[Mesh.ARRAY_COLOR] = _c
	var built := ArrayMesh.new()
	built.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh = built
