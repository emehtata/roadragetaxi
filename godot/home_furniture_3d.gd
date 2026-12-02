## The plan owns footprint/circulation; authored source scenes share resources between visits.
extends RefCounted

const SOURCES := {
	"bed": "bed", "sofa": "sofa", "wardrobe": "wardrobe", "shelf": "bookshelf", "toilet": "toilet",
}
const HEIGHTS := {"bed": 0.5, "sofa": 0.85, "wardrobe": 1.8, "shelf": 1.8, "toilet": 0.8,
	"sink": 0.85, "counter": 0.9, "table": 0.75, "chair": 0.85, "shower": 2.0}
static var _scenes := {}
static var _bounds := {}
static var _materials := {}
static var _loading := {}
static var _requested := false
static var _requested_at_msec := -1


## Requested near a mapped house door to hide first visit load latency; never on outdoor startup.
static func request_sources() -> void:
	if _requested:
		return
	_requested = true
	_requested_at_msec = Time.get_ticks_msec()
	for slug: String in SOURCES.values():
		if _scenes.has(slug):
			continue
		var path := "res://assets/interiors/cozy_home/%s/%s.glb" % [slug, slug]
		if ResourceLoader.load_threaded_request(path, "PackedScene") == OK:
			_loading[slug] = path
		else:
			_scenes[slug] = null


static func sources_ready() -> bool:
	for slug in _loading.keys():
		var path: String = _loading[slug]
		var status := ResourceLoader.load_threaded_get_status(path)
		if status == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			continue
		_scenes[slug] = ResourceLoader.load_threaded_get(path) if status == ResourceLoader.THREAD_LOAD_LOADED else null
		_loading.erase(slug)
	return _loading.is_empty()


static func load_elapsed_msec() -> int:
	return maxi(0, Time.get_ticks_msec() - _requested_at_msec) if _requested_at_msec >= 0 else 0


static func make(item: Dictionary, room_centre := Vector2.ZERO) -> StaticBody3D:
	var points := PackedVector2Array()
	for point in item["points"]:
		points.append(Vector2(float(point[0]), float(point[1])))
	var centre := Vector2.ZERO
	for point in points:
		centre += point
	centre /= points.size()
	var along := points[1] - points[0]
	var depth := points[2] - points[1]
	if along.length() < depth.length():
		var swap := along
		along = depth
		depth = swap
	var width := along.length()
	var length := depth.length()
	var body := StaticBody3D.new()
	var kind := str(item.get("kind", "furniture"))
	body.name = kind
	body.set_meta("kind", kind)
	body.set_meta("footprint", points)
	body.position = Vector3(centre.x, 0, -centre.y)
	body.rotation.y = along.angle()
	var height: float = HEIGHTS.get(kind, 0.8)
	if SOURCES.has(kind):
		var slug: String = SOURCES[kind]
		if _loading.has(slug):
			body.free()
			return null
		if not _scenes.has(slug):
			_scenes[slug] = load("res://assets/interiors/cozy_home/%s/%s.glb" % [slug, slug])
		if not _scenes[slug] is PackedScene:
			body.free()
			return null
		var model: Node3D = _scenes[slug].instantiate()
		var source_rotation := Basis(Vector3.UP, PI / 2.0 if kind in ["bed", "toilet"] else 0.0)
		var front := along.normalized() if kind in ["bed", "toilet"] else Vector2(along.y, -along.x).normalized()
		if front.dot(room_centre - centre) < 0.0:
			body.rotation.y += PI
		model.basis = source_rotation
		if not _bounds.has(slug):
			_bounds[slug] = bounds(model)
		var box: AABB = _bounds[slug]
		var fit := minf(width / box.size.x, length / box.size.z)
		model.basis = source_rotation.scaled(Vector3.ONE * fit)
		model.position = -Vector3(box.get_center().x, box.position.y, box.get_center().z) * fit
		body.add_child(model)
		height = box.size.y * fit
		body.set_meta("source", slug)
		body.set_meta("uniform_scale", fit)
	else:
		_procedural(body, kind, width, length, height)
	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(width, height, length)
	collision.shape = shape
	collision.position.y = height / 2.0
	body.add_child(collision)
	return body


static func bounds(node: Node3D, parent := Transform3D.IDENTITY) -> AABB:
	var transform := parent * node.transform
	var box := AABB()
	if node is MeshInstance3D and node.mesh != null:
		box = transform * node.get_aabb()
	for child in node.get_children():
		if child is Node3D:
			var next := bounds(child, transform)
			if next.size != Vector3.ZERO:
				box = box.merge(next) if box.size != Vector3.ZERO else next
	return box


static func _box(body: Node3D, size: Vector3, at: Vector3, color: Color) -> void:
	var visual := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = size
	if not _materials.has(color):
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		material.roughness = 0.85
		_materials[color] = material
	mesh.material = _materials[color]
	visual.mesh = mesh
	visual.position = at
	body.add_child(visual)


static func _procedural(body: Node3D, kind: String, width: float, depth: float, height: float) -> void:
	var wood := Color("ae8660")
	var pale := Color("ede5d7")
	match kind:
		"table", "chair":
			var top := 0.45 if kind == "chair" else height
			_box(body, Vector3(width, 0.08, depth), Vector3(0, top - 0.04, 0), wood)
			for x in [-1, 1]:
				for z in [-1, 1]:
					_box(body, Vector3(0.06, top - 0.08, 0.06), Vector3(x * (width / 2.0 - 0.04), (top - 0.08) / 2.0, z * (depth / 2.0 - 0.04)), wood)
			if kind == "chair":
				_box(body, Vector3(width, height - top, 0.06), Vector3(0, (height + top) / 2.0, depth / 2.0 - 0.03), wood)
		"shower":
			_box(body, Vector3(width, 0.08, depth), Vector3(0, 0.04, 0), pale)
			_box(body, Vector3(width, height, 0.04), Vector3(0, height / 2.0, depth / 2.0 - 0.02), Color("a0c4ca"))
			_box(body, Vector3(0.04, height, depth), Vector3(-width / 2.0 + 0.02, height / 2.0, 0), Color("a0c4ca"))
		"sink":
			_box(body, Vector3(width, height - 0.12, depth), Vector3(0, (height - 0.12) / 2.0, 0), wood)
			_box(body, Vector3(width, 0.12, depth), Vector3(0, height - 0.06, 0), pale)
			_box(body, Vector3(width * 0.65, 0.01, depth * 0.55), Vector3(0, height + 0.005, 0), Color("7eaaaf"))
			_box(body, Vector3(0.04, 0.18, 0.04), Vector3(0, height + 0.09, depth * 0.4), Color("adb5ba"))
		_:
			_box(body, Vector3(width, height - 0.06, depth), Vector3(0, (height - 0.06) / 2.0, 0), wood)
			_box(body, Vector3(width, 0.06, depth), Vector3(0, height - 0.03, 0), pale)
