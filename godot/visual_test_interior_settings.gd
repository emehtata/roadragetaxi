## Named settings/credits fixture uses real menus and disposable ConfigFile data.
extends SceneTree

class MenuShell extends 'res://startup.gd':
	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		_build_shell()

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var path := args[args.find("--startup-scenario") + 1]
	var scenario: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	ProjectSettings.set_setting("application/config/name", "rrt-phase5-ui-verification")
	root.mode = Window.MODE_WINDOWED
	root.size = Vector2i(scenario.resolution[0], scenario.resolution[1])
	var shell := MenuShell.new()
	root.add_child(shell)
	shell._language = scenario.get("language", "fi")
	shell._settings.set_value("graphics", "buildings_3d", false)
	shell._settings.set_value("experimental", "interior_3d", false)
	preload("res://graphics_settings.gd").migrate(shell._settings)
	var credits: bool = scenario.get("menu", "gameplay") == "credits"
	if credits:
		shell._credits_menu()
	else:
		shell._gameplay_menu()
	for frame in 20:
		await process_frame
	var target: Control
	if credits:
		var text: RichTextLabel = shell._body.get_children().filter(func(node): return node is RichTextLabel)[0]
		var paragraph := text.text.substr(0, text.text.find(shell._t("credits_cozy_home"))).count("\n")
		text.scroll_to_paragraph(paragraph)
		target = text
	else:
		var sliders := shell._focusables.filter(func(node): return node is HSlider)
		target = sliders[0]
		shell._menu_scroll.ensure_control_visible(target.get_parent())
	for frame in 60:
		await process_frame
	var missing := []
	var screen := Rect2(Vector2.ZERO, Vector2(root.size))
	if not screen.encloses(target.get_global_rect()):
		missing.append("requested menu control outside screen")
	if not credits:
		if shell._focusables.any(func(node): return node is CheckButton and node.text in ["interior_3d", "graphics_buildings_3d"]):
			missing.append("obsolete selector still present")
		if shell._focusables.filter(func(node): return node is HSlider).size() != 2:
			missing.append("gameplay sensitivity sliders missing")
	var renderer := RenderingServer.get_current_rendering_method()
	if renderer != "forward_plus" or RenderingServer.get_current_rendering_driver_name() != "vulkan":
		missing.append("not native Forward+/Vulkan")
	var result := {"scenario": scenario.id, "commit": scenario.commit, "status": "passed" if missing.is_empty() else "failed", "errors": missing,
		"readiness_frames": 60, "language": shell._language, "menu": scenario.get("menu", "gameplay"),
		"renderer": "%s on %s" % [renderer, RenderingServer.get_video_adapter_name()], "driver": RenderingServer.get_current_rendering_driver_name(), "platform": OS.get_name(), "resolution": [root.size.x, root.size.y]}
	if missing.is_empty():
		await RenderingServer.frame_post_draw
		var shot := path.get_base_dir().path_join("screenshot.png")
		root.get_texture().get_image().save_png(shot)
		result.screenshot = shot
	var file := FileAccess.open(path.get_base_dir().path_join("result.json"), FileAccess.WRITE)
	file.store_string(JSON.stringify(result, "  "))
	file.close()
	shell.queue_free()
	await process_frame
	print("VISUAL_TEST ", JSON.stringify(result))
	quit(0 if missing.is_empty() else 1)
