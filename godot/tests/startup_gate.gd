## Run with isolated settings: XDG_DATA_HOME=$(mktemp -d) godot --headless --path godot --script res://tests/startup_gate.gd
## Driving cannot start until the chunks around the taxi are built: no command goes out before that.
extends SceneTree

const Main := preload("res://main.gd")
const MapLayer := preload("res://map_layer.gd")
const MapChunk := preload("res://map_chunk.gd")

class FakeSim extends SimClient:
	var sent := 0
	func send_command(_command: Dictionary) -> void:
		sent += 1
	func chunks_parsing() -> int:
		return 0

var failed := false
var checks := 0


func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		printerr("FAIL: ", message)
		failed = true


func _initialize() -> void:
	call_deferred("run")


func test_no_drive_before_start_prepared() -> void:
	var main = Main.new()
	var map := MapLayer.new()
	root.add_child(map)
	main.map_layer = map
	main.sim = FakeSim.new()
	var at := Vector2(250, 250)  # the taxi in chunk 0_0
	var ids: Array[String] = []
	for ix in [0, -1, 1]:
		for iy in [0, -1, 1]:
			ids.append("%d_%d" % [ix, iy])
	for i in ids.size():
		var ix := int(ids[i].split("_")[0])
		var iy := int(ids[i].split("_")[1])
		var message := {"chunk_id": ids[i], "bounds": [500 * ix, 500 * iy, 500 * (ix + 1), 500 * (iy + 1)]}
		MapChunk.prepare(message, Vector2.ZERO)
		main._queue_chunk(message)
		main._process_chunk_queues(Time.get_ticks_usec(), 100000)
		main._update_start_ready(at)
		if i < ids.size() - 1:
			main.send({"throttle": 1.0})
			check(not main.start_prepared(), "not prepared with %d of 9 chunks" % (i + 1))
			check(main.sim.sent == 0, "no command with %d of 9 chunks" % (i + 1))
	check(main.start_prepared(), "prepared once all 9 chunks are built")
	map.free()
	main.sim.free()
	main.free()


func run() -> void:
	test_no_drive_before_start_prepared()
	failed = failed or checks == 0  # a script error stops the test before any check
	print("startup_gate: ", "FAIL" if failed else "ok", " (%d checks)" % checks)
	quit(1 if failed else 0)
