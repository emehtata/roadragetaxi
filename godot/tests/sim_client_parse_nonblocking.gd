## Run: godot --headless --path godot --script res://tests/sim_client_parse_nonblocking.gd
## A parse result is never waited on while its task runs; it is delivered once the task completes.
extends SceneTree

var failures := 0
var received := []
func _initialize() -> void: call_deferred("run")
func check(ok: bool, message: String) -> void:
	if not ok: failures += 1; printerr("FAIL: ", message)

func run() -> void:
	var client := SimClient.new()
	root.add_child(client)
	client.chunk_received.connect(func(m): received.append(m))
	client._parsing[1] = WorkerThreadPool.add_task(func(): OS.delay_msec(400))
	client._chunk_generations["c"] = 1
	var started := Time.get_ticks_usec()
	client._chunk_parsed("c", 1, {"version": SimClient.PROTOCOL_VERSION}, 0)
	check(Time.get_ticks_usec() - started < 100000, "running task is not waited on")
	check(received.is_empty(), "nothing delivered while the task runs")
	for i in 80: await process_frame
	OS.delay_msec(450)
	for i in 5: await process_frame
	check(received.size() == 1, "delivered once the task completed")
	check(client._parsing.is_empty(), "task reaped")
	client.free()
	quit(1 if failures else 0)
