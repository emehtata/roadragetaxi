# Scenery load stalls

## Goal
User: "problems with scenery load, it causes stalls". Find which scenery stage (server tick or client frame) stalls
during a tile load, prove it by measurement, then fix only that function. No fix is named before step 1 exists.

## Where scenery work runs (from the code)
- Server tick, sliced by `map_sync_steps` (`src/theroadragetrip/server/map_sync.py`): `trees_under_roads`
  (`osm/trees.remove_trees_under_roads_steps`), `scenery_grid` rebuild, pedestrian `sceneries` stage
  (`pedestrian.py` `_index_scenery` / `_commit_scenery_index`), `shopper_crowds.map_changed` (sliced in 86fc3d88).
- Server tick, NOT sliced: `taxi.py` `static_index.sync("sceneries", ...)` (`collision.py` `StaticIndex.sync`)
  runs on the first collision query after a merge; a replaced list goes through `_diff`.
- Chunk worker process: `ChunkIndex` scenery rows (`map_chunks.py` `_add_static_world`, trees, equipment_rows,
  shapely stands/floodlights). In-tick only when `ChunkIndex.encoded` runs on resend (profile: 2-20 ms).
- Client: `godot/map_chunk.gd` `_trees_3d` (all trees/bollards/scenery_objects of a chunk in one call via
  `_queue_dynamic("trees")`), landuse polygons in `_build_world`.

## Hypothesis (unproven)
Most likely: one unsliced step inside `remove_trees_under_roads_steps`. It yields per way and per scenery, but the
`tree_cells` set over every pending tree is built in one step, and one large forest (thousands of trees) is swept
in one step. That can exceed the 4 ms sync budget by tens of ms per merge. Second candidate: the unsliced
`StaticIndex.sync("sceneries")` after a merge. Third (client): `_trees_3d` for a forest chunk in one frame.

## Step 1: measurement (do first, write `.github/performance-analysis/scenery-load-stalls-01.md`)
1. Real play, `godot-shot --bench 40 --screenshot-wait 2`, lane-assist test flag, two cities, each pose chosen so
   at least one tile load happens in the 40 s.
2. Per server tick over 33 ms: record `MapStreamer.sync_stage_max_ms` stage (wall and CPU), plus
   `COLLISION_COUNTERS.index_update_ms` for that tick. Add a temporary timer around each step of
   `remove_trees_under_roads_steps` (tree_cells, per-way, per-scenery) if `trees_under_roads` shows up.
3. Per client frame over 50 ms: split time into `_trees_3d`, `_build_world` landuse, and other.
4. Table: stage -> count over limit, max ms. Name the proven function(s). Stop if no scenery stage is over limit
   and report that the stall is elsewhere.

## Step 2: fix (only the function step 1 proves)
Files: the proven function's file only (expected one of `osm/trees.py`, `collision.py`, `godot/map_chunk.gd`).
Fix must hold for every city: slice by budget, not by a constant tuned to one map.

## Acceptance criteria
1. 40 s drive with a tile load, lane assist on, two cities: no client frame over 50 ms, no server tick over 33 ms.
2. The proven function's longest single step/slice stays under the sync budget (4 ms) on a synthetic large forest.
3. Result (trees removed under roads, collision hits, drawn trees) is unchanged versus before the fix.

## Tests to add
- If `trees.py`: `tests/test_trees_under_roads.py::test_large_forest_sweep_is_sliced` - one scenery with 20 000
  trees and 500 roads; assert each generator step under 4 ms (or bounded item count). Fails today: tree_cells and
  the per-scenery sweep run in one step.
- If `collision.py`: `tests/test_collision_index.py::test_scenery_sync_after_merge_is_bounded` - same idea.
- If Godot: `godot/tests/trees_build_nonblocking.gd` - a chunk with 5 000 trees builds over several frames, none
  over a set work budget.

## Minimum test plan
- Changed behaviour: the one new test above, plus the step 1 bench rerun (two cities) after the fix.
- Regression guard: `tests/test_trees*.py` (tree removal results) or `tests/test_collision*.py`, whichever file
  changed; for Godot, `godot/tests/person_build_stall.gd`.
- Visual: if Godot changed, one scenario from `tools/visual_scenarios.json` with forest in view, screenshot
  inspected. No full suite: one-file change.

## Out of scope
Building chunk stalls (`chunk-building-stalls.md`), PBF fetch GIL contention, shopper scan and bridge crossings
(already fixed), snow frame stalls.
