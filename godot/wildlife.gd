## Client-side wildlife ambience. Animals are chunk-owned drawing records and
## never enter server state, physics, routing, collision, or the entity protocol.
class_name Wildlife
extends Node2D

const SPECIES := [&"squirrel", &"small_bird", &"pigeon", &"hare", &"fox", &"moose", &"roe_deer", &"crow", &"duck", &"gull"]
const VALID_STATES := [&"IDLE", &"WANDER", &"FEED", &"FLEE", &"FLY", &"CROSSING"]
const STEP_S := 0.1
const REACTION_M := 18.0
const BUILDING_CELL_M := 10.0  # the per-chunk building lookup grid
const SPAWN_TRIES := 6
const DUCK_WATER_M2 := 15000.0  # one flock of ducks per this much open water, up to three a pond
const GULL_SHORE_M := 120.0  # one gull per this much shoreline, up to four a shore
const LEAVING_GONE_M := 120.0  # a bird flown off over the water is removed this far from the view centre: off screen
const BIRDS := ["small_bird", "pigeon", "crow", "duck", "gull"]
const URBAN_COVERAGE := 0.2  # buildings cover this much of the ground: a city centre (Oulu's: 0.3-0.4), whatever its street trees

# Public layer properties follow the existing client-side configuration style.
var density := 48.0
var max_active := 128
var activity_distance_m := 900.0
var vehicle_reactions := true
var species_weights := {"squirrel": 1.0, "small_bird": 1.0, "pigeon": 1.0, "hare": 1.0,
	"fox": 1.0, "moose": 1.0, "roe_deer": 1.0, "crow": 1.0, "duck": 1.0, "gull": 1.0}

var animals: Array = []
var winter := 0.0  # the season's winter weight (main.gd, from the calendar): hares turn white, squirrels grey
var _chunks: Dictionary = {}
var _buildings: Dictionary = {}  # chunk id -> {Vector2i cell: [building outline]}: where ground animals cannot go
var _waters: Dictionary = {}  # chunk id -> the same grid of its water: only ducks, gulls and birds in flight go there
var _next_id := 1
var _accumulator := 0.0


func _ready() -> void:
	z_index = 11


static func habitat(building_count: int, tree_count: int, forested: bool = false, coverage := 0.0) -> String:
	if coverage >= URBAN_COVERAGE:  # foxes, hares and deer live in the suburbs and beyond, not among city blocks
		return "urban"
	# Canopy forests no longer need individual server trees to be rural habitat.
	if forested and building_count < 5:
		return "rural"
	if building_count >= 18 and tree_count < 24:
		return "urban"
	if building_count >= 5 or tree_count < 18:
		return "suburban"
	return "rural"


static func habitat_weights(kind: String) -> Dictionary:
	match kind:
		"urban": return {"squirrel": 3.0, "small_bird": 4.0, "pigeon": 4.0, "crow": 1.5}
		"suburban": return {"squirrel": 3.0, "small_bird": 4.0, "pigeon": 1.0, "crow": 1.5, "hare": 1.5, "fox": 0.35}
		_: return {"squirrel": 0.7, "small_bird": 3.0, "crow": 1.0, "hare": 2.0, "fox": 0.8, "moose": 0.6, "roe_deer": 1.0}


static func activity(species: String, game_time_seconds: float) -> float:
	var hour := fmod(game_time_seconds / 3600.0, 24.0)
	var dawn_dusk := maxf(exp(-pow((hour - 6.0) / 1.8, 2.0)), exp(-pow((hour - 19.0) / 1.8, 2.0)))
	var daylight := clampf(sin((hour - 6.0) * PI / 12.0), 0.0, 1.0)
	match species:
		"small_bird", "pigeon", "crow", "squirrel", "duck", "gull": return 0.15 + 0.75 * daylight + 0.1 * dawn_dusk
		"fox": return 0.25 + 0.55 * (1.0 - daylight) + 0.2 * dawn_dusk
		"moose", "roe_deer": return 0.45 + 0.55 * dawn_dusk
		_: return 0.45 + 0.35 * dawn_dusk


static func config_valid(weights: Dictionary) -> bool:
	return weights.size() == SPECIES.size() and SPECIES.all(func(species): return weights.get(species, -1.0) >= 0.0)


func clear() -> void:
	animals.clear()
	_chunks.clear()
	_buildings.clear()
	_waters.clear()


func remove_chunk(chunk_id: String) -> void:
	if not _chunks.has(chunk_id):
		return
	var ids: Array = _chunks[chunk_id]
	animals = animals.filter(func(animal): return not ids.has(animal["id"]))
	_chunks.erase(chunk_id)
	_buildings.erase(chunk_id)
	_waters.erase(chunk_id)


func replace_chunk(message: Dictionary, origin: Vector2) -> void:
	var chunk_id := str(message.get("chunk_id", ""))
	if _chunks.has(chunk_id):
		return  # a streamed refresh keeps the same animals and their movement
	if density <= 0.0 or animals.size() >= max_active:
		_chunks[chunk_id] = []
		return
	var bounds: Array = message.get("bounds", [])
	if bounds.size() != 4:
		return
	var a := MapMath.point(origin, float(bounds[0]), float(bounds[1]))
	var b := MapMath.point(origin, float(bounds[2]), float(bounds[3]))
	var rect := Rect2(Vector2(minf(a.x, b.x), minf(a.y, b.y)), (b - a).abs())
	var forested: bool = message.get("landuse", []).any(func(area): return area.size() > 3 and str(area[3]) in ["forest", "wood"])
	var kind := habitat(message.get("buildings", []).size(), message.get("trees", []).size(), forested,
		building_coverage(message.get("buildings", []), rect.get_area()))
	var weights := habitat_weights(kind)
	for species in weights.keys():
		weights[species] *= float(species_weights.get(species, 1.0))
	var wanted := mini(max_active - animals.size(), maxi(0, roundi(density * rect.get_area() / 250000.0)))
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(chunk_id)
	var trees: Array = message.get("trees", [])
	var grid := building_grid(message.get("buildings", []))
	_buildings[chunk_id] = grid
	var wet := building_grid(message.get("waters", []))
	_waters[chunk_id] = wet
	var ids: Array = []
	for index in wanted:
		var species := _weighted_species(weights, rng.randf())
		var animal := _animal(_next_id, species, rect, rng)
		animal["chunk"] = chunk_id
		for attempt in SPAWN_TRIES:  # on the ground: never inside a building or in the water
			if species != "pigeon" and not trees.is_empty():
				var tree: Array = trees[(index + attempt) % trees.size()]
				var tree_at := MapMath.point(origin, float(tree[0]), float(tree[1]))
				var near_tree := tree_at + Vector2.from_angle(rng.randf_range(-PI, PI)) * rng.randf_range(2.0, 14.0)
				animal["position"] = Vector2(clampf(near_tree.x, rect.position.x, rect.end.x), clampf(near_tree.y, rect.position.y, rect.end.y))
			elif attempt > 0:
				animal["position"] = Vector2(rng.randf_range(rect.position.x, rect.end.x), rng.randf_range(rect.position.y, rect.end.y))
			if not in_building(grid, animal["position"]) and not in_building(wet, animal["position"]):
				break
		if in_building(grid, animal["position"]) or in_building(wet, animal["position"]):
			continue
		animals.append(animal)
		ids.append(_next_id)
		_next_id += 1
	_spawn_ducks(chunk_id, message.get("waters", []), rect, rng, ids)
	_chunks[chunk_id] = ids


## Ducks float on the chunk's open water, gulls on its shores (none once it
## freezes: most migrate south).
func _spawn_ducks(chunk_id: String, waters: Array, rect: Rect2, rng: RandomNumberGenerator, ids: Array) -> void:
	var weight := float(species_weights.get("duck", 1.0)) * clampf(1.0 - winter, 0.0, 1.0)
	for water in waters:
		if typeof(water) != TYPE_PACKED_VECTOR2_ARRAY or water.size() < 3:
			continue
		var box := Rect2(water[0], Vector2.ZERO)
		for point in water:
			box = box.expand(point)
		var flocks := mini(3, floori(building_coverage([water], 1.0) * weight / DUCK_WATER_M2))
		for unused in flocks:
			if animals.size() >= max_active:
				return
			for attempt in SPAWN_TRIES:
				var at := Vector2(rng.randf_range(box.position.x, box.end.x), rng.randf_range(box.position.y, box.end.y))
				if Geometry2D.is_point_in_polygon(at, water):
					var duck := _animal(_next_id, "duck", rect.merge(box), rng)
					duck.merge({"position": at, "chunk": chunk_id, "water": water, "home": at}, true)
					animals.append(duck)
					ids.append(_next_id)
					_next_id += 1
					break
		var shore := 0.0
		for i in water.size():
			shore += water[i - 1].distance_to(water[i])
		var gulls := mini(4, floori(shore * float(species_weights.get("gull", 1.0)) * clampf(1.0 - winter, 0.0, 1.0) / GULL_SHORE_M))
		var centre := box.get_center()
		for unused in gulls:
			if animals.size() >= max_active:
				return
			var corner: Vector2 = water[rng.randi() % water.size()]
			for attempt in SPAWN_TRIES:  # just off a shore point, on the water's side
				var at := corner.lerp(centre, rng.randf_range(0.01, 0.08) * (attempt + 1))
				if Geometry2D.is_point_in_polygon(at, water):
					var gull := _animal(_next_id, "gull", rect.merge(box), rng)
					gull.merge({"position": at, "chunk": chunk_id, "water": water, "home": at}, true)
					animals.append(gull)
					ids.append(_next_id)
					_next_id += 1
					break


## Building outlines by the BUILDING_CELL_M cells their boxes touch: a point
## then tests only the few outlines around it. Built once per chunk load.
static func building_grid(buildings: Array) -> Dictionary:
	var grid := {}
	for outline in buildings:
		if typeof(outline) != TYPE_PACKED_VECTOR2_ARRAY or outline.size() < 3:
			continue
		var box := Rect2(outline[0], Vector2.ZERO)
		for point in outline:
			box = box.expand(point)
		for cx in range(floori(box.position.x / BUILDING_CELL_M), floori(box.end.x / BUILDING_CELL_M) + 1):
			for cy in range(floori(box.position.y / BUILDING_CELL_M), floori(box.end.y / BUILDING_CELL_M) + 1):
				var cell := Vector2i(cx, cy)
				if not grid.has(cell):
					grid[cell] = []
				grid[cell].append(outline)
	return grid


static func building_coverage(buildings: Array, area: float) -> float:
	var covered := 0.0
	for outline in buildings:
		if typeof(outline) == TYPE_PACKED_VECTOR2_ARRAY and outline.size() >= 3:
			var twice := 0.0  # the shoelace formula
			for i in outline.size():
				twice += outline[i - 1].cross(outline[i])
			covered += absf(twice) * 0.5
	return covered / area if area > 0.0 else 0.0


static func in_building(grid: Dictionary, at: Vector2) -> bool:
	for outline in grid.get(Vector2i(floori(at.x / BUILDING_CELL_M), floori(at.y / BUILDING_CELL_M)), []):
		if Geometry2D.is_point_in_polygon(at, outline):
			return true
	return false


static func _weighted_species(weights: Dictionary, roll: float) -> String:
	var total := 0.0
	for weight in weights.values(): total += float(weight)
	var at := roll * total
	for species in weights:
		at -= float(weights[species])
		if at <= 0.0: return species
	return weights.keys()[-1]


static func _animal(id: int, species: String, bounds: Rect2, rng: RandomNumberGenerator) -> Dictionary:
	var at := Vector2(rng.randf_range(bounds.position.x, bounds.end.x), rng.randf_range(bounds.position.y, bounds.end.y))
	return {"id": id, "species": species, "position": at, "bounds": bounds,
		"heading": rng.randf_range(-PI, PI), "state": "IDLE", "timer": rng.randf_range(0.4, 2.5), "cycle": 0}


func update(delta: float, game_time_seconds: float, view_centre: Vector2, vehicles: Array = []) -> void:
	_accumulator += minf(delta, 0.5)
	while _accumulator >= STEP_S:
		_step(STEP_S, game_time_seconds, view_centre, vehicles)
		_accumulator -= STEP_S


func _step(dt: float, game_time_seconds: float, view_centre: Vector2, vehicles: Array) -> void:
	var gone: Array = []
	for animal in animals:
		if animal["position"].distance_squared_to(view_centre) > activity_distance_m * activity_distance_m: continue
		animal["timer"] -= dt
		var threat := _nearest_vehicle(animal["position"], vehicles) if vehicle_reactions else Vector2.INF
		if threat != Vector2.INF and threat.distance_to(animal["position"]) < REACTION_M:
			animal["state"] = "FLY" if animal["species"] in BIRDS else "FLEE"
			animal["heading"] = (animal["position"] - threat).angle()
			animal["timer"] = 1.5
		elif animal["timer"] <= 0.0 and animal["state"] == "FLY" and animal.has("water") \
				and not Geometry2D.is_point_in_polygon(animal["position"], animal["water"]):
			animal["heading"] = (animal["home"] - animal["position"]).angle()  # circle back and land on the water
			animal["timer"] = 0.5
		elif animal["timer"] <= 0.0 and animal["state"] == "FLY" and not animal.has("water") \
				and in_building(_waters.get(animal.get("chunk", ""), {}), animal["position"]):
			animal["leaving"] = true  # a land bird flies on out over the water, gone once out of sight
			animal["timer"] = 0.5
		elif animal["timer"] <= 0.0:
			animal.erase("leaving")  # made it over to land
			_transition(animal, activity(animal["species"], game_time_seconds))
		var speed := _speed(animal["species"], animal["state"])
		if speed > 0.0:
			var next: Vector2 = animal["position"] + Vector2.from_angle(animal["heading"]) * speed * dt
			# On foot, a building is a wall - unless it stands on one already (a bird landed on a roof walks off it).
			var grid: Dictionary = _buildings.get(animal.get("chunk", ""), {})
			var walled: bool = animal["state"] != "FLY" and in_building(grid, next) and not in_building(grid, animal["position"])
			if animal["state"] != "FLY" and in_building(_waters.get(animal.get("chunk", ""), {}), next):
				walled = true  # the shore, on foot
			if animal.has("water") and animal["state"] != "FLY":  # afloat: the shore is its wall
				walled = not Geometry2D.is_point_in_polygon(next, animal["water"])
			if animal.get("leaving", false):
				animal["position"] = next
				if next.distance_squared_to(view_centre) > LEAVING_GONE_M * LEAVING_GONE_M:
					gone.append(animal)
			elif animal["bounds"].has_point(next) and not walled: animal["position"] = next
			else: animal["heading"] += PI
	if not gone.is_empty():
		animals = animals.filter(func(animal): return not gone.has(animal))


static func _nearest_vehicle(at: Vector2, vehicles: Array) -> Vector2:
	var nearest := Vector2.INF
	var best := INF
	for position in vehicles:
		var distance := at.distance_squared_to(position)
		if distance < best:
			best = distance
			nearest = position
	return nearest


static func _transition(animal: Dictionary, active: float) -> void:
	animal["cycle"] += 1
	var phase := absf(sin(float(animal["id"] * 37 + animal["cycle"] * 101)))
	if phase > active:
		animal["state"] = "IDLE"
		animal["timer"] = 1.0 + phase * 3.0
		return
	var species: String = animal["species"]
	if species in BIRDS and phase < {"duck": 0.06, "gull": 0.35}.get(species, 0.18): animal["state"] = "FLY"
	elif (species in BIRDS or species == "squirrel") and phase < 0.45: animal["state"] = "FEED"
	else: animal["state"] = "WANDER"
	animal["heading"] = fmod(float(animal["id"] * 2 + animal["cycle"] * 3), TAU) - PI
	animal["timer"] = 0.8 + phase * 2.0


static func _speed(species: String, state: String) -> float:
	if state in ["IDLE", "FEED"]: return 0.0
	if state in ["FLEE", "FLY"]: return 7.0 if species in BIRDS else 5.0
	return {"squirrel": 1.6, "small_bird": 0.5, "pigeon": 0.55, "hare": 1.8,
		"fox": 1.5, "moose": 1.0, "roe_deer": 1.2, "crow": 0.65, "duck": 0.4, "gull": 0.5}.get(species, 1.0)


## In the outdoor 3D view the entity layer renders every species as a mesh.
const COATS := {"horse": Color8(139, 91, 57), "small_bird": Color8(54, 49, 42), "pigeon": Color8(92, 99, 108), "crow": Color8(42, 43, 45), "duck": Color8(120, 98, 72),
	"gull": Color8(242, 243, 240), "squirrel": Color8(144, 79, 38), "hare": Color8(142, 126, 101), "fox": Color8(194, 91, 38),
	"roe_deer": Color8(151, 104, 62), "moose": Color8(91, 67, 48)}


## A species' colour now, in its winter coat as the season goes.
func coat(species: String) -> Color:
	return winter_coat(species, COATS.get(species, Color.GRAY), winter)


## A Finnish winter coat, blended in with the season (moulting through
## autumn and spring): the mountain hare turns white, the red squirrel grey.
static func winter_coat(species: String, color: Color, winter_weight: float) -> Color:
	match species:
		"hare": return color.lerp(Color8(238, 238, 234), clampf(winter_weight, 0.0, 1.0))
		"squirrel": return color.lerp(Color8(120, 118, 116), clampf(winter_weight, 0.0, 1.0))
	return color
