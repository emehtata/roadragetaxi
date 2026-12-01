## The map camera's state (docs/specs/remove-legacy-world-renderers.md, phase 2): the
## focus (layer metres) and zoom (px per metre) that the Camera3D (buildings_3d.gd),
## streaming interest and audio derive from. There is no Camera2D. Picking, labels, door marks
## and the target arrow project through the live Camera3D (Buildings3D.project_marker); `apply()`
## sets the viewport's canvas transform only for what still needs it: the 2D audio listener
## (docs/architecture/world-markers.md) and the legacy canvas view.
extends RefCounted

var viewport: Viewport
var position := Vector2.ZERO:
	set(value):
		position = value
		apply()
var zoom := Vector2(9.0, 9.0):
	set(value):
		zoom = value
		apply()


## A projector (layer point, metres up) -> screen for a flat affine: what the markers use before the
## first 3D frame (the live Camera3D otherwise: Buildings3D.project_marker).
static func affine(transform: Transform2D) -> Callable:
	return func(p: Vector2, _height := 0.0, _elevation := NAN) -> Vector2: return transform * p


## Layer metres -> screen pixels for a window of `size`.
func screen_transform(size: Vector2) -> Transform2D:
	return Transform2D(Vector2(zoom.x, 0.0), Vector2(0.0, zoom.y), size / 2.0 - position * zoom)


## The layer rectangle a window of `size` shows.
func view_rect(size: Vector2) -> Rect2:
	return Rect2(position - size / zoom / 2.0, size / zoom)


func apply() -> void:
	if viewport != null:
		viewport.canvas_transform = screen_transform(viewport.get_visible_rect().size)
