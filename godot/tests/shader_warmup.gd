## Every shader is drawn by the start-up warm-up, which then frees itself (needs a rendering run for the timing).
extends SceneTree

const ShaderWarmup := preload("res://shader_warmup.gd")


func _initialize() -> void:
	call_deferred("run")


func run() -> void:
	var failures := 0
	var t := Time.get_ticks_usec()
	var view: SubViewport = ShaderWarmup.warm_up(root)
	var seen := {}
	var nodes: Array = view.find_children("*", "", true, false)
	for node in nodes:
		if node is MeshInstance3D and node.material_override is ShaderMaterial:
			seen[node.material_override.shader.resource_path] = true
		elif node is ColorRect:
			seen[node.material.shader.resource_path] = true
		elif node is Camera3D:
			seen[node.environment.sky.sky_material.shader.resource_path] = true
	var roof := false
	for node in nodes:
		roof = roof or (node is MeshInstance3D and node.material_override == preload("res://buildings_3d.gd")._shared["material"])
	var d := DirAccess.open("res://")
	for file in d.get_files():
		if file.ends_with(".gdshader") and not seen.has("res://" + file):
			failures += 1
			push_error("not warmed: " + file)
	if not roof:
		failures += 1
		push_error("roof material not warmed")
	var frames := []
	for i in 3:
		var f := Time.get_ticks_usec()
		await process_frame
		frames.append((Time.get_ticks_usec() - f) / 1000.0)
	if is_instance_valid(view) and not view.is_queued_for_deletion():
		failures += 1
		push_error("warm-up viewport not freed")
	print("SHADER_WARMUP first_draw_ms=", (Time.get_ticks_usec() - t) / 1000.0, " frame_ms=", frames, " shaders=", seen.size(), " failures=", failures)
	quit(1 if failures else 0)
