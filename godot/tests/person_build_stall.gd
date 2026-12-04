## A new person look must not build its mesh on the main thread while driving.
## godot --headless --path godot --script res://tests/person_build_stall.gd
extends SceneTree

const B3 := preload("res://buildings_3d.gd")
var failed := false


func check(ok: bool, message: String) -> void:
	if not ok:
		failed = true
		printerr("FAIL: ", message)


func run() -> void:
	var renderer := B3.new()
	root.add_child(renderer)
	await process_frame
	B3.defer_builds = true
	var worst := 0
	for i in 12:  # twelve unseen clothing colours at once, as a crowd crossing a tile edge
		renderer.begin_cars()
		var started := Time.get_ticks_usec()
		for k in 12:
			renderer.person(Vector2(k, 0), 0.0, Color8(10 + i * 9, 40 + k * 15, 90), "walk_1", 1.0, "", 0.0, k % 8)
		worst = maxi(worst, Time.get_ticks_usec() - started)
		renderer.end_cars()
		await process_frame
	check(worst < 16000, "a frame of unseen people took %.1f ms on the main thread" % (worst / 1000.0))
	var shown := 0
	for tries in 600:  # the workers finish: every look ends up drawn
		renderer.begin_cars()
		for k in 12:
			renderer.person(Vector2(k, 0), 0.0, Color8(10 + 11 * 9, 40 + k * 15, 90), "walk_1", 1.0, "", 0.0, k % 8)
		shown = renderer._cars_used
		renderer.end_cars()
		if shown == 12:
			break
		await create_timer(0.01).timeout
	check(shown == 12, "after the workers finish %d of 12 people are drawn" % shown)
	B3.defer_builds = false
	for job in renderer._person_jobs.values():  # no worker left running on the freed renderer
		WorkerThreadPool.wait_for_task_completion(job[1])
	renderer.free()
	print("Person build stall: ", "FAIL" if failed else "ok")
	quit(1 if failed else 0)


func _initialize() -> void:
	run.call_deferred()
