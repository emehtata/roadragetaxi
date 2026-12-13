## Draws every .gdshader once in a 16x16 viewport while the menu is up, so none compiles during play.
const SHADERS := ["building_snow", "car", "character", "cozy_car", "ground", "nature", "road", "smoke", "precip_rain", "precip_snow"]
const SKY := "sky_clouds"
const CANVAS := "picture"


static func warm_up(parent: Node) -> SubViewport:
	var view := SubViewport.new()
	view.size = Vector2i(16, 16)
	view.render_target_update_mode = SubViewport.UPDATE_ONCE
	var camera := Camera3D.new()
	var sky := Environment.new()
	sky.background_mode = Environment.BG_SKY
	sky.sky = Sky.new()
	sky.sky.sky_material = ShaderMaterial.new()
	sky.sky.sky_material.shader = load("res://%s.gdshader" % SKY)
	camera.environment = sky
	view.add_child(camera)
	var light := DirectionalLight3D.new()
	light.shadow_enabled = true
	view.add_child(light)
	var materials: Array = preload("res://buildings_3d.gd")._shared.values()  # includes the roof copy, "material"
	materials.append(preload("res://buildings_3d.gd").track_material())
	for kind: String in preload("res://buildings_3d.gd").MODEL_SCENES:  # preparing a model costs 15-45 ms: not on the first NPC of a kind in play
		preload("res://buildings_3d.gd").prepare_model(kind)
	preload("res://buildings_3d.gd").prepare_fixed_models()
	for name in SHADERS:
		var material := ShaderMaterial.new()
		material.shader = load("res://%s.gdshader" % name)
		materials.append(material)
	for material in materials:
		var quad := MeshInstance3D.new()
		quad.mesh = QuadMesh.new()
		quad.material_override = material
		quad.position = Vector3(0, 0, -1)
		view.add_child(quad)
	var rect := ColorRect.new()
	rect.material = ShaderMaterial.new()
	rect.material.shader = load("res://%s.gdshader" % CANVAS)
	view.add_child(rect)
	parent.add_child(view)
	_free_after(view, 2)
	return view


static func _free_after(view: SubViewport, frames: int) -> void:
	var tree := view.get_tree()
	for i in frames:
		await tree.process_frame
	if is_instance_valid(view):
		view.queue_free()
