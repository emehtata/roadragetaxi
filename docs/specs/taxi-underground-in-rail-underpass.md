# Taxi drawn underground in a rail-bridge underpass (Saaristonkatu, Oulu)

## Goal
A road tunnel (layer < 0) under a rail span is drawn at grade (rev 5 of rail-over-saaristonkatu-underpass.md). Cars and people on it must be drawn at the same height as the road, not 4.6 m below it.

## Findings
1. The tunnel road is a real `highway=primary`, `layer=-1` way. The car enters it legally. `physics.py:794/820/881/2126` set `car.layer = way.layer` = -1.
   The garage closure (`level_transitions.py:43`) only covers `parking_aisle`/`driveway`. `blocks_entry` (`:135`) returns early when layer != 0. Neither applies here, which is correct.
2. `map_level 0, layer -1` is a valid state: a road tunnel is on the surface level. map_level < 0 means only a garage level. Underground driving stays off (GARAGE_DRIVING_ENABLED=False).
3. This is a separate regression from faa49baf, not a gap in 6f25aa31. Cause: the two places use different layers for the same road.
   - `map_chunks.py:274,281` sends underpass roads to the client as `"layer": 0`, so the road is drawn at grade.
   - `protocol.py:481` (`_road_to_dict`) still sends the way's -1. `entity_layer.gd:229-231` `taxi_layer` returns -1 for any layer < 0.
     `buildings_3d.gd:3049-3068` places it at `-1 * DECK_M + ground` = 4.6 m below the drawn road.
   - The camera uses `chase` -> `_follow(layer=-1)` (`camera_modes.gd:117,149`). The surface cover then counts as a deck above it, which gives the flat grey ground and the pale blocks in the shot.
   - NPCs (`protocol.py:217`) and pedestrians (`:267,286`) on that way have the same mismatch (`entity_layer.gd:283,587,1517,1689`).
4. Correct rule for every crossing (general): the layer drawn for a way is one server function, used by every payload. It is 0 for a layer < 0 road under a rail span (`rail_deck_crossings`), and else `way.layer`.
   The simulation layer stays -1, so collision, routing and the separation from layer 0 cross streets do not change.
   A road tunnel that is not under a rail span is drawn at -1, as before. A road deck over a road keeps its layers. The rail spec agrees with the underground-off rule (the rule covers garages only), so there is no contradiction.

## Files to change
- `src/theroadragetrip/static_world.py`: `underpass_ids(ways, railways) -> set[int]` (osm ids, from `bridge_crossings` + `rail_deck_crossings`, layer < 0).
  `presented_layer(way, underpass) -> int`. Compute the set once per world load (not per tick) and keep it on the world.
- `src/theroadragetrip/map_chunks.py:274-281`: use `presented_layer` in place of the local set.
- `src/theroadragetrip/protocol.py:481,217,267,286`: send `presented_layer` for the taxi road, NPCs and pedestrians on such a way.

## Acceptance criteria
1. On any layer -1 way in the underpass set, the state `road.layer`, the NPC `layer` and the pedestrian `layer` are 0. `car.layer` in the simulation stays -1.
2. The chunk payload road layer and the entity layer are equal for every way (one function).
3. A tunnel way that is not under a rail span still reports -1.
4. At the screenshot pose, the taxi is drawn on the asphalt under the slab (|taxi y - road y| < 0.1 m), and the camera is not clamped under the ground.
5. The garage closure is unchanged: tests/test_level_transitions.py passes.

## Tests to add
- `tests/test_railways_and_railings.py::test_underpass_presented_layer_matches_payload`. Synthetic: a rail span over a layer -1 primary, plus a separate tunnel with no rail.
  Assert that `_road_to_dict(way)["layer"]`, the NPC dict layer and the chunk payload layer are 0 for the underpass and -1 for the plain tunnel. It fails now: protocol sends -1.

## Minimum test plan
- Changed: the new test above, plus `tests/test_level_transitions.py`.
- Regression guard: `tests/test_railways_and_railings.py::test_no_ground_track_on_road_under_span`, and the protocol tests (`tests/test_protocol*.py`).
- Visual: add the scenario `taxi_in_saaristonkatu_underpass` (pose `[428351.083, 7210195.614, 2.631]`, Oulu, 13:00 clear, chase camera, `server_args --no-auto-fetch`).
  Readiness must pass (map loaded). Inspect: the taxi is on the road under the slab, and walls and the deck are visible. Also re-run `rail_over_saaristonkatu_underpass`.
- No full suite: 3 server files, protocol fields unchanged in shape.

## Out of scope
- Dropping garage/underground support, the flaky NPC trip-cycle, and the deck clearance itself (covered by the rail spec).
