# One rule set for drawing bridges, underpasses and tunnels (every city)

## Goal
The client draws every road and rail way's layer and height from one server rule, the same everywhere. Drawn ground and the entities on it (taxi, NPCs, pedestrians, trains) never disagree.
This replaces per-location patches. It supersedes the layer parts of `rail-over-saaristonkatu-underpass.md` and `taxi-underground-in-rail-underpass.md`.

## Evidence it must cover
- Since faa49baf, `map_chunks.py` sends a layer -1 tunnel road under a rail span as `layer 0`, but `protocol.py:_road_to_dict` and the NPC and pedestrian dicts still send -1.
  `buildings_3d.gd` (`float(layer) * DECK_M + ground`) then draws the taxi 4.6 m under the asphalt it drives on. See `taxi-underground-in-rail-underpass.md`.
- Before faa49baf, the ground copy of lifted track lay on the road under the span: "tracks on road".
  The fix (cut a ground way only along its own lifted part) stays. It becomes the "rail" case of the rule below.

## 1. Drawn-layer rule (server, one function)
`static_world.drawn_layer(way, crossings) -> int` and `static_world.drawn_top_m(way, at, crossings) -> float` (height above ground at `at`).
Cases are evaluated in order, the first match wins:
| Case | Detection (map data only) | Drawn layer | Drawn height |
|---|---|---|---|
| A. Bridge deck (road or rail) over a drivable road, tunnel road or water | `bridge_crossings` deck, or a `bridge=*` way over water | `max(1, layer)` | deck top = clearance target + `STRUCTURE_M` over every footprint. Ramps only outside footprints. |
| B. Road under a bridge deck | road side of a crossing, layer >= 0 | 0 | ground (road at grade) |
| C. Tunnel road under a rail or road span only (underpass) | road side of a crossing, `layer < 0` or `tunnel=*`, whole length within span footprints + ramp margin | 0 | ground |
| D. True road tunnel (longer than the spans over it, or under terrain or water) | `layer < 0`/`tunnel=*`, not case C | `layer` | `layer * DECK_M` below ground (current behaviour) |
| E. At-grade road or rail | everything else | 0 | ground |
Rail ground copies: a railway's ground line is cut along every part lifted from that same railway (case A). Stubs shorter than the end cap are dropped.
Columns: at both kerbs and in each median gap of each case-A rail footprint. None inside a carriageway.
The crossing set comes from `bridge_crossings(ways, railways)`. It is computed once per world load and per chunk-worker region, with a region margin of at least ramp + 4 m. It is never computed per tick.

## 2. One source for every client message
Each of these sends `drawn_layer` and uses the same `drawn_top_m`; none keeps its own set or rule:
- chunk `roads`, `railways`, `rail_bridges`, `rail_decks`, `rail_bridge_tops`, `rail_columns` (`map_chunks.py`)
- taxi road and car (`protocol.py:_road_to_dict`), NPC cars (`:217`), pedestrians (`:267,:286`), trains (support height).
The client (`buildings_3d.gd`, `entity_layer.gd`, `map_layer.gd`) takes layer and top from the payload. It makes no geometric guesses of its own: `rail_deck_height` and `deck_base` read the sent tops.

## 3. Clearance rule
Each crossing's target = `min(signed, maxheight, 4.6 m)`, using whichever of those values exist.
- 4.6 m: `DECK_M` comment, `buildings_3d.gd:2984`.
- `maxheight`: the OSM tag on the road below.
- `signed`: an optional override table, `data/height_overrides.json` (way id -> m), for posted signs that OSM lacks. Example: 4 Kainuuntie, Oulu, sign 4.2 m vs OSM 4.4. The override is data, not code.
Drivers obey the sign, so the lowest known value wins. The deck underside sits at the target, and its top at target + `STRUCTURE_M` (1.4 m).

## 4. Simulation unchanged
`car.layer`, NPC and pedestrian sim layers stay the OSM layer, so a tunnel at -1 stays separated from the layer 0 cross streets.
Collision (`physics.py`), routing, traffic rules and level-crossing logic do not change. `drawn_layer` is presentation only and is never read by the simulation.
Guard: a test asserts the route graph and collision results are identical with and without the drawn rule.

## 5. Acceptance (every crossing in a city)
Probe: `tools/bridge_clearance_probe.py --bbox <osm_cache>`. It builds through `chunk_worker` and checks every crossing from `bridge_crossings`:
1. `deck_underside - road_top >= target`, at the road centreline in the footprint.
2. No ground `railways` line (buffered by ballast half-width + end cap) overlaps a carriageway inside a footprint.
3. Every railway crossing the road has a lifted part, and the train support height there equals the deck top (±0.05 m).
4. The payload road layer equals the protocol road, NPC and pedestrian layer for every way (one function).
   For case B/C ways: entity drawn y minus road drawn y is within ±0.1 m.
5. No column point lies inside any carriageway.
6. Ramp steps are at most 0.05 m per 0.1 m.
The probe prints the per-case count, the failures and the worst clearance. Pass means zero failures on the Oulu and Helsinki caches.

## Tests to add
- `tests/test_bridge_rules.py::test_drawn_layer_cases`: one synthetic map with cases A-E, including a 20 m rail span over a 2-carriageway tunnel and a 300 m true tunnel.
  Asserts the table above. It fails now: the protocol sends -1 for C.
- `tests/test_bridge_rules.py::test_payload_and_entities_agree`: probe checks 1-6 on that map, built via `chunk_worker`.
- `tests/test_bridge_rules.py::test_sim_unchanged`: route graph and collision results are equal with and without the drawn rule.
- Keep `test_no_ground_track_on_road_under_span`.

## Visual checks (one per case, from real data, in `tools/visual_scenarios.json`)
- A: `train_bridge_oulu_approach` (tagged rail bridge over a road).
- B: a road overpass over a road. Pick one with the probe.
- C: `taxi_in_saaristonkatu_underpass`. The taxi is on the asphalt under the slab, compared with the Street View photo of 4 Kainuuntie.
- D: one long road tunnel, picked with the probe.
- Water: one rail or road bridge over a river.
Each passes readiness, and its screenshot is inspected.

## Files likely to change
`src/theroadragetrip/static_world.py`, `map_chunks.py`, `protocol.py`, `chunk_worker.py`. In Godot: `buildings_3d.gd`, `entity_layer.gd`, `map_layer.gd`.
Also `tools/bridge_clearance_probe.py`, `tools/visual_scenarios.json`, `data/height_overrides.json`, and the tests.
## Test plan
Full suite (`make check` + the Godot suite): the change is cross-cutting (protocol, chunk payload, shared rendering).
Add the probe on Oulu and Helsinki and the five visual checks above.

## Out of scope
Re-enabling underground driving, editing OSM, level-crossing behaviour, and bridge styling (rails, lighting).
