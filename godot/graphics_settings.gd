extends RefCounted
## Client-only options for the supported 3D world.
const DEFAULTS := {
	"shadows": true,
	"forest_canopy": true,
	"water_ripples": true,
	"precipitation": true,
	"splashes": true,
	"vehicle_smoke": true,
	"lightning_flashes": true,
}
const LEVELS := {"brightness": 1.0, "contrast": 1.0}  # sliders, 0.5..1.5 (picture.gdshader)


static func read(config: ConfigFile) -> Dictionary:
	var options := DEFAULTS.duplicate()
	for key in DEFAULTS:
		var value = config.get_value("graphics", key, DEFAULTS[key])
		if value is bool:
			options[key] = value
	for key in LEVELS:
		var value = config.get_value("graphics", key, LEVELS[key])
		options[key] = clampf(float(value), 0.5, 1.5) if (value is float or value is int) else LEVELS[key]
	return options


## Retire selectors only; all unrelated config sections and files retain their values.
static func migrate(config: ConfigFile) -> bool:
	var changed := false
	for pair in [["graphics", "buildings_3d"], ["experimental", "interior_3d"]]:
		if config.has_section_key(pair[0], pair[1]):
			config.erase_section_key(pair[0], pair[1])
			changed = true
	return changed


static func unsupported_option(args: PackedStringArray) -> String:
	for argument in args:
		if argument in ["--outdoor-2d", "--buildings", "--outdoor-3d"] or argument.begins_with("--buildings="):
			return "Unsupported option %s: the game now uses 3D worlds and interiors. Remove this option and use make run." % argument
	return ""
