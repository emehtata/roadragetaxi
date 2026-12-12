# Footway and cycleway bridges must clear the road below (every crossing)

## Goal
No deck lies on a road. Every bridge way, drivable or not, that crosses a drivable road is a case-A deck with full clearance.

## Evidence (screenshots/screenshot_1797103887464999936.png, Oulu, Saaristonkatu underpass)
1. The geometry on the road is a road-style deck slab, not track, a column or a wall. A footway bridge way (layer 1, `bridge=yes`, 46 m long) crosses both tunnel carriageways (layer -1).
   The taxi is about 20 m ahead of the crossing point. The grey box on the right is a rail column of the inferred rail spans, and it is correct.
2. Height: `deck_base` (buildings_3d.gd:3065) ramps the deck from the way's own ends over RAMP_M = 45 m. Mid-span it is 23 m from each end, so the top is 6 x smoothstep(0.51) = about 3.1 m and the underside about 2.3 m (SLAB_M 0.8). Near the kerbs it is lower.
   Case C draws the tunnel road at grade (0 m), so the slab sits at windscreen height over the asphalt.
3. Which rule fails: none of cases A-E. `bridge_crossings` (static_world.py:166-168) takes decks only from `roads` (`is_drivable`), so a footway or cycleway bridge never becomes a crossing:
   - It gets no case-A clearance, no `road_bridge_ramps` entry and no probe row.
   - Case C then lowers the road under it to 0. The probe is blind to the deck, because it only iterates `bridge_crossings`.
4. Scope: this hits every pedestrian or cycle bridge over a road in every city. It is worst over case-C underpasses and over short bridges (shorter than 2 x RAMP_M), whose own-end ramps never reach 6 m.
   Rail decks are not affected, because they are crossings and `rail_end_tops` applies.

## Files to change
- `src/theroadragetrip/static_world.py`: in `bridge_crossings`, take decks from every way with `layer >= 1 or is_bridge` (drivable or not). Roads below stay drivable only. `drawn_layers` already gives a deck `max(1, layer)`.
- `src/theroadragetrip/map_chunks.py`: check that the bridge ends and ramps sent for non-drivable bridge ways use `road_bridge_ramps`, so the deck is full height over the footprint. Verify only, change if needed.
- `tools/bridge_clearance_probe.py`: add a new criterion 0 that is independent of `bridge_crossings`.
  For every way with `layer >= 1` or `bridge=*` that intersects a drivable road with a lower drawn layer, compute `deck_underside - drawn road top` at each intersection point. It must be at least `clearance_target_m(road)`. An unlisted crossing counts as a failure.

## Acceptance criteria
1. `bridge_crossings` lists the footway bridge over each tunnel carriageway on the Oulu cache.
2. At every intersection of any bridge way with a lower drivable road, the deck underside minus the drawn road top is at least the target (4.6 m, or a lower maxheight or signed height), within 0.01 m.
3. The probe's criterion 0 reports zero failures on the Oulu and Helsinki caches. Before the fix it reports the footway bridge at about 2.3 m.
4. Pedestrian and cyclist sim layers, routing and collision are unchanged (`test_sim_unchanged` still passes).

## Tests to add
- `tests/test_bridge_rules.py::test_footbridge_over_underpass_is_a_deck`: a synthetic 46 m `highway=footway`, `bridge=yes`, layer 1 way over a 60 m layer -1 tunnel road under a rail span.
  Asserts that it is in `bridge_crossings` and that its drawn underside at the crossing is at least 4.6 m above the drawn road. It fails now because the footway is not a crossing.
- `tests/test_bridge_rules.py::test_every_bridge_way_over_a_road_is_a_crossing`: the probe's criterion 0 on the synthetic map of `test_drawn_layer_cases` with one footbridge added.

## Minimum test plan
- Changed behaviour: the two new tests, plus `tools/bridge_clearance_probe.py` on the Oulu cache and one Helsinki cache, with zero failures.
- Regression guard: `tests/test_bridge_rules.py` (all of it) and `test_no_ground_track_on_road_under_span`.
- Visual: `taxi_in_saaristonkatu_underpass`, inspected for the footbridge slab clearing the taxi roof by at least 4 m. Add one footbridge-over-road scenario picked by the probe in Helsinki.
- No full suite is needed: this is one predicate in one shared function, and the payload format is unchanged.

## Out of scope
Footbridge styling and stairs, pedestrian routing on bridges, and rail decks (already covered).
