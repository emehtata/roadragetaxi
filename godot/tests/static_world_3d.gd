extends SceneTree
const B3 := preload("res://buildings_3d.gd")
var failures := 0
func _initialize() -> void: call_deferred("run")
func check(ok: bool, message: String) -> void:
	if not ok: failures += 1; printerr("FAIL: ", message)
## Signs, roadworks, taxi stands and fuel boards are 3D meshes and text, not canvas drawing.
func run() -> void:
	for kind in ["stop", "yield", "bus", "taxi", "camera", "cone", "fuel", "barrier"]:
		var rows := [[kind, Vector2(5, 7), Vector2.RIGHT, 4.0 if kind == "barrier" else "1,70 EUR" if kind == "fuel" else true]]
		var node := B3.plates_node(rows)
		var mesh: MeshInstance3D = null
		for child in node.get_children():
			if child is MeshInstance3D: mesh = child
		check(mesh != null and mesh.mesh.get_faces().size() > 0, kind + " has depth-correct geometry")
		var labels := node.get_children().filter(func(c): return c is Label3D)
		check(labels.size() == (2 if kind in ["stop", "taxi", "fuel"] else 0), kind + " text labels")
		node.free()
	quit(1 if failures > 0 else 0)
