## The map camera's state (docs/specs/remove-legacy-world-renderers.md, phase 2): the
## focus (layer metres) and zoom (px per metre) that the Camera3D (buildings_3d.gd),
## streaming interest, picking, labels, navigation and audio derive from. There is no
## Camera2D: the only flat canvas items left (door marks, christmas lights, ghosts, elves,
## fireworks, splashes and the lifted chunk overlays) are positioned by `apply()`, which
## sets the viewport's canvas transform from this state.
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


## Layer metres -> screen pixels for a window of `size`.
func screen_transform(size: Vector2) -> Transform2D:
	return Transform2D(Vector2(zoom.x, 0.0), Vector2(0.0, zoom.y), size / 2.0 - position * zoom)


## The layer rectangle a window of `size` shows.
func view_rect(size: Vector2) -> Rect2:
	return Rect2(position - size / zoom / 2.0, size / zoom)


func apply() -> void:
	if viewport != null:
		viewport.canvas_transform = screen_transform(viewport.get_visible_rect().size)
