extends SceneTree

const Graphics := preload("res://graphics_settings.gd")
const Furniture := preload("res://home_furniture_3d.gd")

class Client extends SimClient:
	func _process(_delta: float) -> void:
		pass
	func send_home_interior() -> bool:
		return true
var failures := 0

func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL: ", message)

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var config := ConfigFile.new()
	config.set_value("graphics", "buildings_3d", false)
	config.set_value("experimental", "interior_3d", false)
	config.set_value("game", "language", "de")
	config.set_value("game", "interior_mouse_sensitivity", 0.003)
	config.set_value("unrelated", "sentinel", [1, "keep"])
	check(Graphics.migrate(config), "legacy options migrate once")
	check(not config.has_section_key("graphics", "buildings_3d") and not config.has_section_key("experimental", "interior_3d"), "unsupported selectors removed")
	check(not Graphics.DEFAULTS.has("buildings_3d") and not Graphics.read(config).has("buildings_3d"), "active schema has one supported world")
	check(not Graphics.migrate(config), "migration is idempotent")
	check(config.save("user://interior-migration-test.cfg") == OK, "migration persists")
	var reloaded := ConfigFile.new()
	check(reloaded.load("user://interior-migration-test.cfg") == OK, "migration reloads")
	check(reloaded.get_value("unrelated", "sentinel") == [1, "keep"] and reloaded.get_value("game", "language") == "de" and reloaded.get_value("game", "interior_mouse_sensitivity") == 0.003, "unrelated settings and sensitivity survive")
	DirAccess.remove_absolute("user://interior-migration-test.cfg")
	for args in [["--outdoor-2d"], ["--buildings", "2d"], ["--buildings=2d"], ["--outdoor-3d"]]:
		check(Graphics.unsupported_option(PackedStringArray(args)).contains("make run"), "removed selector rejects with guidance")
	check(Graphics.unsupported_option(PackedStringArray(["--skip-menu", "--zoom", "2"])) == "", "normal launch retains supported args")
	var game: Node = load("res://main.tscn").instantiate()
	game.get_node("SimClient").set_script(Client)
	root.add_child(game)
	game.set_process(false)
	check(not Furniture._requested and Furniture._loading.is_empty() and Furniture._scenes.is_empty(), "outdoor startup never requests or retains the interior kit")
	for slug: String in Furniture.SOURCES.values():
		check(not ResourceLoader.has_cached("res://assets/interiors/cozy_home/%s/%s.glb" % [slug, slug]), "outdoor startup has no cached interior model: " + slug)
	game._home_view({"on_foot": true, "home_door": {"indoors": false, "doors": [[1.0, 2.0, 0.0, false]]}})
	check(Furniture._requested, "nearby outdoor house doors start background model loading before entry")
	var deadline := Time.get_ticks_msec() + 10000
	while not Furniture.sources_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	check(Furniture.sources_ready(), "the fixed background cache completes without blocking entry handling")
	game._home_view({"home_door": {"indoors": true}})
	check(game._home_plan_asked, "first authoritative house entry requests its server plan")
	game.free()
	Furniture._scenes.clear()
	await process_frame
	print("INTERIOR_SETTINGS: %d failures" % failures)
	quit(1 if failures else 0)
