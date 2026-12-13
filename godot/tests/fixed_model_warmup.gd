## Run: godot --headless --path godot --script res://tests/fixed_model_warmup.gd
## The start-up warm-up has also prepared every fixed non-vehicle model (animals, trees, street furniture, rides, camping, playground), so no chunk or NPC pays for it in play.
extends SceneTree

const B3 := preload("res://buildings_3d.gd")
const ShaderWarmup := preload("res://shader_warmup.gd")


func _initialize() -> void:
	call_deferred("run")


func run() -> void:
	var start := Time.get_ticks_usec()
	var view: SubViewport = ShaderWarmup.warm_up(root)
	var missing := []
	for species: String in B3.ANIMAL_MODELS:
		if not B3._animal_models.has(species): missing.append(species)
	for kind: String in B3.NATURE_SCENES:
		if not B3._nature_meshes.has(kind): missing.append(kind)
	if B3._street_light_mesh == null or not B3._merged_models.has("bollard"): missing.append("street furniture")
	for kind: String in B3.PREPARED_PROPS:
		if not B3._prop_model_surfaces.has(kind): missing.append(kind)
	if not missing.is_empty():
		printerr("FAIL: fixed models not prepared by the warm-up: ", missing)
	print("FIXED_MODEL_WARMUP missing=", missing.size(), " warm_up_ms=", (Time.get_ticks_usec() - start) / 1000)
	view.queue_free()
	quit(1 if not missing.is_empty() else 0)
