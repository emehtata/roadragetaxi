## Lightweight frame-time and section accounting (godot-18). Scripts add
## the time a section took (Perf.add("labels_draw", usec)); main.gd feeds
## frame times. F3 shows a summary; --bench prints the whole report as JSON.
## Costs a couple of integer additions per section when nobody looks.
extends RefCounted

static var sections := {}  # name -> [count, total usec, max usec]
static var frames := PackedFloat32Array()  # frame times, ms (bench: all; else the last 600)
static var keep_all := false
static var counters := {}  # name -> value (gauges: chunks, buildings, windows...)


## Blocking main-thread wait on a worker task; prints WAIT when over 30 ms (diagnostic).
static func wait(name: String, task: int) -> void:
	var t := Time.get_ticks_usec()
	WorkerThreadPool.wait_for_task_completion(task)
	if Time.get_ticks_usec() - t > 30000: print("WAIT ", name, " ", (Time.get_ticks_usec() - t) / 1000.0)


static func add(name: String, usec: int) -> void:
	var s: Array = sections.get(name, [0, 0, 0])
	s[0] += 1
	s[1] += usec
	s[2] = maxi(s[2], usec)
	sections[name] = s


static func frame(ms: float) -> void:
	frames.append(ms)
	if not keep_all and frames.size() > 600:
		frames = frames.slice(frames.size() - 600)


static func reset() -> void:
	sections.clear()
	frames.clear()


## Frame-time distribution: average, percentiles, worst; lows as FPS.
static func summary(times: PackedFloat32Array = frames) -> Dictionary:
	if times.is_empty():
		return {}
	var sorted := times.duplicate()
	sorted.sort()
	var n := sorted.size()
	var total := 0.0
	for t in sorted:
		total += t
	var pct := func(p: float) -> float: return sorted[clampi(int(ceil(p * n)) - 1, 0, n - 1)]
	# "1% low": the average FPS of the slowest 1 % of frames.
	var low := func(fraction: float) -> float:
		var k := maxi(1, int(n * fraction))
		var worst := 0.0
		for i in k:
			worst += sorted[n - 1 - i]
		return 1000.0 / (worst / k)
	return {"frames": n, "avg_ms": total / n, "avg_fps": 1000.0 / (total / n), "p50_ms": pct.call(0.5), "p95_ms": pct.call(0.95), "p99_ms": pct.call(0.99),
		"worst_ms": sorted[n - 1], "low_1pct_fps": low.call(0.01), "low_01pct_fps": low.call(0.001),
		"over_16ms": times.size() - Array(times).filter(func(t): return t <= 16.7).size(),
		"over_33ms": times.size() - Array(times).filter(func(t): return t <= 33.3).size(),
		"over_66ms": times.size() - Array(times).filter(func(t): return t <= 66.7).size()}


static func report() -> Dictionary:
	var out := {"frames": summary(), "sections": {}, "counters": counters.duplicate()}
	for name in sections:
		var s: Array = sections[name]
		out["sections"][name] = {"count": s[0], "avg_ms": s[1] / 1000.0 / maxi(1, s[0]), "max_ms": s[2] / 1000.0, "total_ms": s[1] / 1000.0}
	return out


## --bench: time every draw callback of `parent`'s child canvas items, as
## "<prefix>_<child index>_<callback>" (lambdas show as their index only).
static func time_draws(parent: Node, prefix: String) -> void:
	for i in parent.get_child_count():
		var child := parent.get_child(i)
		if not child is CanvasItem:
			continue
		for connection in child.draw.get_connections():
			var callback: Callable = connection["callable"]
			var section := "%s_%d_%s" % [prefix, i, callback.get_method()]
			child.draw.disconnect(callback)
			child.draw.connect(func(): var t := Time.get_ticks_usec(); callback.call(); add(section, Time.get_ticks_usec() - t))
