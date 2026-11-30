## Palette, window rules, seeded variation and footprint area shared by the 3D buildings.
extends RefCounted

const WINDOW := Color8(58, 80, 94)
const STOREFRONT := Color8(84, 106, 122)
const DOOR := Color8(58, 48, 42)
const WINDOW_LIT := Color8(232, 189, 108)
const LIT_PROBABILITY := [0.12, 0.08, 0.03]  # other / house / storefront
const ROOF_SNOW := Color8(215, 224, 232)  # cooler than ground snow, so roof edges stay visible


static func signed_area(polygon: PackedVector2Array) -> float:
	var area := 0.0
	for i in polygon.size():
		area += polygon[i].cross(polygon[(i + 1) % polygon.size()])
	return area / 2.0


## A deterministic unit value per window, seeded by the building's
## position - the same after every reload.
static func unit(seed: float) -> float:
	var f := sin(seed * 12.9898) * 43758.5453
	return f - floor(f)
