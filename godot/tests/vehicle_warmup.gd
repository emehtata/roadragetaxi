## Run: godot --headless --path godot --script res://tests/vehicle_warmup.gd
## docs/specs/driving-performance-stalls.md C5: the start-up warm-up has already merged every vehicle model and built each cozy car's contact mesh,
## so the first NPC of a kind in play builds neither (22-43 ms and 12-15 ms on the main thread, measured in play).
extends SceneTree

const B3 := preload("res://buildings_3d.gd")
const ShaderWarmup := preload("res://shader_warmup.gd")


func _initialize() -> void:
	call_deferred("run")


func run() -> void:
	var view: SubViewport = ShaderWarmup.warm_up(root)
	var missing := []
	for kind: String in B3.MODEL_SCENES:
		if not B3._merged_models.has(kind) or (B3.COZY_CARS.has(kind) and not B3._cozy_contact_meshes.has(kind)):
			missing.append(kind)
	if not missing.is_empty():
		printerr("FAIL: vehicle models not prepared by the warm-up: ", missing)
	print("VEHICLE_WARMUP missing=", missing.size())
	view.queue_free()
	quit(1 if not missing.is_empty() else 0)
