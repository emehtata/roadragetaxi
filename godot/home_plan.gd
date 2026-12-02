## Shared geometry for a server-authored interior plan; no gameplay renderer/controller.
extends RefCounted

const EXIT_REACH_M := 0.9
const SPAWN_IN_M := 0.45

static func front_door(value: Dictionary) -> Dictionary:
	if not valid(value):
		return {}
	for door in value.get("doors", []):
		if int(door["rooms"][0]) == -1:
			var a := Vector2(door["points"][0][0], door["points"][0][1])
			var b := Vector2(door["points"][1][0], door["points"][1][1])
			var leaf := Vector2(door["leaf"][0], door["leaf"][1])
			if a.distance_to(b) < 0.65 or leaf.is_equal_approx(a):
				return {}
			return {"middle": (a + b) / 2.0, "inward": (leaf - a).normalized()}
	return {}

static func points_valid(points, minimum: int) -> bool:
	if not points is Array or points.size() < minimum:
		return false
	for point in points:
		if not point is Array or point.size() < 2:
			return false
		for coordinate in point.slice(0, 2):
			if not (coordinate is float or coordinate is int) or not is_finite(float(coordinate)):
				return false
	return true

static func polygon_valid(values) -> bool:
	if not points_valid(values, 3):
		return false
	var polygon := PackedVector2Array()
	for point in values:
		polygon.append(Vector2(float(point[0]), float(point[1])))
	return not Geometry2D.triangulate_polygon(polygon).is_empty()

static func index_valid(value, minimum: int, maximum: int) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == roundf(float(value)) and value >= minimum and value < maximum

static func valid(plan: Dictionary) -> bool:
	if plan.has("error") or not polygon_valid(plan.get("footprint")) or not plan.get("rooms") is Array or plan["rooms"].is_empty():
		return false
	for room in plan["rooms"]:
		if not room is Dictionary or not polygon_valid(room.get("points")) or not points_valid([room.get("label_at")], 1):
			return false
	for key in ["walls", "doors", "furniture"]:
		if not plan.get(key, []) is Array:
			return false
	if not plan.get("walls") is Array or plan["walls"].is_empty():
		return false
	for wall in plan["walls"]:
		if not points_valid(wall, 2):
			return false
	for door in plan.get("doors", []):
		if not door is Dictionary or not points_valid(door.get("points"), 2) or not door.get("rooms") is Array or door["rooms"].size() != 2 or not points_valid([door.get("leaf")], 1):
			return false
		for room in door["rooms"]:
			if not index_valid(room, -1, plan["rooms"].size()):
				return false
	for item in plan.get("furniture", []):
		if not item is Dictionary or not polygon_valid(item.get("points")) or not index_valid(item.get("room", 0), 0, plan["rooms"].size()):
			return false
	return true
