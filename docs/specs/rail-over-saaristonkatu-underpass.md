# Clearance under every bridge over a drivable road (rev 3; named case: Saaristonkatu, Oulu)

## Goal
Every elevated rail or road bridge over a drivable road leaves the required clearance above it. A car can drive under it, and the track, train or road sits on the deck.
Rev 1 measured only absolute deck height (10.4-10.7 m at Saaristonkatu) and never measured clearance. The user's screenshots show the deck too low.

## Location and required clearance
- Real place: rail underpass at **4 Kainuuntie, Oulu** (Google Street View, Apr 2026, user-confirmed). The street continues as Saaristonkatu west of the tracks.
  In the OSM cache, the tunnel ways are named Saaristonkatu: primary, layer -1, `lanes=2` each way, `maxheight=4.4`,
  from about (428318-428379, 7210167-7210216). The taxi pose `(428290.834, 7210223.364, -0.681)` is about 30 m before it.
- Target per crossing: the posted (signed) height when known, else OSM `maxheight`, else **4.6 m** (`DECK_M` comment, `buildings_3d.gd:2984`).
  Drivers obey the sign, and OSM may be stale. Here the sign on the deck reads **4.2 m** and OSM says 4.4, so the target is **4.2 m**.
  Deck underside to road: 4.2 m minimum, 4.4 m maximum (stays within the OSM value).
  Data has no sign field: use `min(maxheight, 4.2)` via a one-entry override for this way, with a `ponytail:` note. Do not edit OSM.
  `docs/finnish-npc-traffic-law.md` gives no figure.

## Reference (photos 1-2, user)
Flat concrete slab, no arch and no ramp within the span. Columns stand at both kerbs and in the median between the two carriageways.
Retaining walls with railings line the approach, and rail embankments flank the abutments. Catenary masts and tracks are on top.
The road is at grade under the slab. Yellow-black clearance beam with a 4.2 m sign, and 40 km/h plates on the columns.

## Mismatches in the current render (screenshot_1797022534982000128, scenario pose)
1. Trains and track sit at road level across the road. No deck is visible: the cars' bogies are on the asphalt. Must be on the slab, 4.2-4.4 m up.
2. No slab, no abutments and no columns. Add a flat deck over the full road footprint plus roadside and median supports outside the lanes.
3. The road appears as an at-grade crossing with the station yard. The approaches need retaining walls or embankment, not open flat ground.
4. Lighting and weather differ from the photo (night, overcast): the scenario says 13:00 clear, but the shot was taken during "Ladataan karttaa…".
   Readiness failed, so this shot does not count (docs/visual-testing.md).
5. No height sign or beam. Nice-to-have, out of scope unless cheap.

## Suspected cause (shared by rail and road decks; verify in step 1)
- Rail: `rail_deck_height` (`buildings_3d.gd:3077`) lifts by `DECK_M * smoothstep(0, RAMP_M=45, nearest_end - 4)`.
- Road: `deck_base` (`:3063`) lifts by `layer*DECK_M * smoothstep(0, RAMP_M, nearest_end)`.
- Any span shorter than about 2 x 45 m never reaches full height over the crossed road.
  The Saaristonkatu underpass part (`static_world.rail_bridge_parts`) is about 20 m long, so its centre rises about 0.3 m.
- The ramp must lie outside the crossing footprint, on the approach, not inside the span.

## Ground track on the road under the span (rev 5, user report)
Evidence: `visual-test-results/rail_over_saaristonkatu_underpass/2026-06-20T1300_20261211-235205_dc8c6688-dirty/screenshot.png`.
About 6 bands of rail and ballast lie on the asphalt across the road. Above them, only thin curved deck strips carry the train. Compare photo 2: nothing on the road.
OSM facts (checked): 7 untagged `railway=rail` ways cross the two Saaristonkatu tunnel ways (layer -1, 61 m and 74 m long).
No rail crosses the layer 0 Saaristonkatu, so every band in the shot lies over the tunnel road.
The implementer's uncommitted work is in `static_world.py` (+163), `map_chunks.py` (+31) and `buildings_3d.gd` (+77). Its pieces:
- `_rail_spans` (the old `rail_bridge_parts`)
- the new `rail_bridge_parts`, which adds `_approach` extras
- `bridge_crossings`, `road_bridge_ramps`, `rail_end_tops`, `rail_columns`
- in the chunk payload: the tunnel road forced to layer 0, and ground track cut by `difference(parts.buffer(0.5))`

Cause, read from the code but not run (step 1 must confirm with the payload check below and record the result):
1. The ground cut and the deck use different line sets. `_approach` follows the *best-aligned* ground way at each join, not the track the span came from.
   In a 25-track yard, the extra can run along a neighbour. The neighbour gets cut and the span's own track stays at grade, and that track runs on into the span's footprint.
   The cut also only applies to `bridge_parts[explicit_bridge_count:]`. Any inferred span that is not in that list keeps its full ground copy.
2. The ground pieces end exactly at the span end. The client's ballast polygon and track end caps run past a line end
   (`rail_deck_height` comment, and `map_chunk.gd` offset of 4.0 m with square ends), which is more than the 3.0 m `RAIL_UNDERPASS_MARGIN_M`. Stubs reach the kerb.
3. Payload is computed per region in `chunk_worker` (`_RegionWorld`, `REGION_MARGIN_M`). A chunk whose region misses the tunnel way gets no spans,
   so its ground track is not cut. The fix must use the same region margin as the deck ramp, at least the 45 m ramp + 4 m.
The general fix is to replace each lifted track by its own ground track. Cut a ground way only along the line that was lifted from *that way* (keep the source way id with each part),
and drop ground pieces shorter than the end cap. Tie the inferred-span extraction to the same crossing set and region margin. No per-location rules.

Extra acceptance (every crossing from `bridge_crossings`):
7. No `railways` (ground) payload line, buffered by its ballast half-width + end cap, intersects the drivable carriageway of R (`half_width_m`) inside the footprint.
8. For every rail way that crosses R, the payload has a `rail_bridges` part over the footprint, and the train support height there equals the deck top.
General check: `tools/bridge_clearance_probe.py` asserts 1, 7 and 8 for every crossing in the merged chunk payload of a bbox, built through `chunk_worker`, not `ChunkIndex(world)` directly. Run it on the Oulu cache.
Test: `tests/test_railways_and_railings.py::test_no_ground_track_on_road_under_span`. Synthetic yard: 4 parallel untagged tracks 4.5 m apart cross a tunnel road, and one track bends within 20 m.
The payload is built through the chunk worker. Assert 7 and 8 for all 4 tracks. It fails if the approach follows a neighbour or the region cut drops the span.

## How the set of bridges is found (map data, no hard-coded places)
A "crossing" is a pair (deck way D, road way R), built per chunk in `map_chunks` from `world.ways` and the rails:
- D is a road way with `layer >= 1` or `bridge=*`, a tagged rail bridge, or an untagged rail part from `rail_bridge_parts`.
- R is an `is_drivable` way with a lower layer, a tunnel (`layer < 0`), or the layer 0 road under a raised D.
- D and R intersect in XY. The crossing footprint is R's buffer `half_width + RAIL_UNDERPASS_MARGIN_M` intersected with D.
Add one helper with the signature `bridge_crossings(ways, railways) -> list[(deck_way, road_way, footprint)]` in `static_world.py`.
Decks and the debug probe both use it.

## Files likely to change
- `src/theroadragetrip/static_world.py`: `bridge_crossings`. Make `rail_bridge_parts` / `rail_bridge_ends` return ends outside the footprint.
- `src/theroadragetrip/map_chunks.py`: pass the crossing footprints and ends to the chunk payload.
- `godot/buildings_3d.gd`: `deck_base` and `rail_deck_height` are full height inside any footprint. Ramps run outside it. Deck colliders stay above `road_y + 4.6`.
- `godot/map_layer.gd`: train support height uses `rail_deck_height`.
- Tests and `tools/visual_scenarios.json`.

## Acceptance criteria (per crossing from `bridge_crossings`)
1. At R's centreline inside the footprint: `deck_underside - road_surface >= target` (signed, else maxheight, else 4.6 m).
2. A car-height (0-1.5 m) shape cast along R, ±15 m through the footprint, hits no deck, abutment, rail support or ballast collider.
3. The server route along R through the footprint is unchanged: same nodes, no detour, not blocked.
4. The top of D within the footprint is at deck height: rails, sleepers and train support for rail, the road surface for road, within 0.05 m.
   Ramp steps are at most 0.05 m per 0.1 m.
5. On real Oulu data, every crossing in the loaded chunks passes 1-2. The probe prints a count and the worst clearance, and each crossing meets its target.
   This includes Saaristonkatu `(428290.834, 7210223.364)` and the junction in `train-bridge-height-continuity.md` `(428693.7, 7212407.0)`.
6. Level crossings (at grade, e.g. near `(428370, 7210280)`) are not crossings and stay at grade. Rail priority logic is unchanged.

## Tests to add
- `tests/test_railways_and_railings.py::test_bridge_crossings_found_from_data`: one synthetic map with three crossings and one control.
  The crossings are a short untagged rail over a tunnel road, a tagged rail bridge over a layer 0 road, and a layer 1 road over a layer 0 road. The control is a level crossing.
  Expect exactly 3 crossings. It fails today because the helper does not exist.
- `godot/tests/run_tests.gd::test_clearance_under_all_bridges`: same three short (20 m) and long (120 m) spans.
  Assert clearance >= target (4.6 m untagged, tagged maxheight respected) at each footprint centre. It fails today on the short spans (about 0.3 m).
- `godot/tests/run_tests.gd::test_train_support_on_short_deck`: support height equals deck top at the centre.
- Probe: `tools/bridge_clearance_probe.py --bbox <osm_cache>`. It lists the crossings with clearance and is used for criterion 5.

## Minimum test plan
- Changed: the three tests, and the probe on the Oulu cache, with count and minimum clearance reported.
- Visual: scenario `rail_over_saaristonkatu_underpass` (taxi pose above, heading -0.681, `--screenshot-drive 4`).
  Compare with photo 2: flat slab about 2.5 car heights above the road, columns at kerbs and median only, the train on the deck, and the taxi passes under. One more: `train_bridge_oulu_approach` (road under a tagged rail bridge).
- Regression: `tests/test_train_bridge_height_continuity.py` and a road overpass scenario from `tools/visual_scenarios.json`, if one exists.
- Full Godot suite + `make check`: required. This changes shared deck rendering and the map chunk payload (cross-cutting).

## Out of scope
Re-enabling underground driving, editing OSM tags, level-crossing behaviour, pedestrian/cycle-only roads under bridges.
