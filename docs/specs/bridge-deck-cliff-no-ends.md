# Bridge deck drawn as a floating slab (no ramp ends)

## Goal
Bridge decks on Haukiputaantie (Oulu, EPSG:3067 ~426532, 7215700; screenshot_1796320522048999936)
render as a tall grey slab with a floating wedge instead of a deck ramping from the road. Decks must meet the road they join.

## Most likely root cause
- `godot/buildings_3d.gd:3011-3018` `deck_base`: for layer > 0, `nearest` starts at INF and stays INF when
  `ends` has no point near this bridge, so `smoothstep(0, RAMP_M, INF)` = 1 and the whole deck sits at
  `layer * DECK_M` (6 m) right up to its endpoints: a cliff/slab.
- `godot/map_chunk.gd:357-372` `bridge_ends_of` only adds an end when a road with a *lower* layer shares the
  exact rounded endpoint, and only from the roads sent to this chunk. It misses: (a) a bridge split into several
  layer>0 ways (inner joins are not ends, so a multi-way bridge's ends can be found only on the outer ways);
  (b) the joining layer-0 way outside the chunk's road list; (c) endpoints a few cm off after rounding to 1 m.
- The white wedge is the centre line / ramp piece of `_deck_piece` (`buildings_3d.gd:3190-3204`) at one end that
  did find an end, next to a piece that did not.
- Step 1 of the work: confirm by dumping the bridge/layer tags and endpoints of the ways within 150 m of the camera
  from the cached Oulu map data; record which of (a)-(c) holds in this spec's commit message.

## Step 1 findings (osm_cache/bbox_65p0525_25p38123_65p07953_25p44535.json)
- Bridge is OSM way 22445887: highway=secondary, bridge=yes, layer=3, one 2-node way (426441.4, 7215755.2) to (426503.0, 7215721.5), 70 m. Joined at both ends by layer-0 ways 475841947 (west, shares node 205195743) and 813725050 (east, shares node 7600914497).
- Cause (b): the east joining way starts 3 m past the 500 m chunk edge x=426500, so the chunk holding the bridge never received it and found no east end; deck_base then kept full height (18 m = 3 x DECK_M) up to the east end (slab). The west end was found and ramped correctly (rendered with the old code: `oulu_haukiputaantie_bridge_far`). Causes (a) and (c) do not apply to this bridge (single way, endpoints are the same OSM nodes).
- Remaining steepness (18 m over a 45 m ramp) is layer=3 times DECK_M, out of scope here.

## Files to change
- `godot/map_chunk.gd` `bridge_ends_of(roads: Array, origin: Vector2) -> PackedVector2Array`: treat an endpoint as an end
  when it is shared with a lower-layer road, *or* when no same-or-higher-layer way continues from it (chain end).
  Snap-match within 1 m, not exact rounding.
- `godot/buildings_3d.gd` `deck_base`: if no end lies within the bridge way's own length, ramp toward the way's own
  first/last point (passed in from the `bridges` rows, `map_chunk.gd:710-716`) instead of using INF.
- `tools/visual_scenarios.json`: add scenario `oulu_haukiputaantie_bridge` at the camera above (3D view, heading
  from the snapshot, real map data), with readiness checks per docs/visual-testing.md.

## Acceptance criteria
1. No bridge deck vertex with layer > 0 is more than 0.5 m above the ground at either endpoint of its bridge chain.
2. Deck height is continuous along a multi-way bridge (no step > 0.5 m between adjacent way joins).
3. `oulu_haukiputaantie_bridge` passes its readiness checks; the screenshot shows the deck joined to the road with
   no floating wedge or slab. Screenshot rendered and inspected before commit.
4. Layer/map-level separation is preserved: the deck stays a separate layer>0 surface; layer-0 roads under it do
   not rise; `car.layer` / `map_level` handling and `road_surface_height` for layer 0 unchanged.
5. No traffic/legal behaviour change (docs/finnish-npc-traffic-law.md not affected); no Python server change.
6. Full test suite passes (Godot tests with `XDG_DATA_HOME=$(mktemp -d)`).

## Tests to add
- `godot/tests/world_render_contract.gd` `test_bridge_ends_split_way`: two layer-1 ways chained, outer ends meet a
  layer-0 road; expects 2 ends, not 0. Fails today when the join is only in another chunk's list / off by <1 m.
- `godot/tests/world_render_contract.gd` `test_deck_base_without_ends_ramps`: `deck_base` at a bridge endpoint with
  empty `ends` returns ~ground. Fails today (returns 6 m).

## Out of scope
- Bridge piers/guardrail style, rail decks, tunnels (layer < 0), DECK_M/RAMP_M tuning, server-side bridge data.
