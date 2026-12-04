# Tile-merge lag audit

## Goal
Find the top causes of the 150 ms+ frame stalls seen while the taxi drives across
map tiles (tile merges, chunk resends/builds), then fix only the top culprit if it is clear.

## Step 1: measure (no code change unless instrumentation is missing)
- Drive bench (memory `drive-bench`): godot-shot with `--outdoor-3d --screenshot-drive 60 --bench 30`,
  dense Oulu, local PBF; plus `tools/bench_map_jitter.py --osm-source pbf --speed 69 --port N`
  with Godot attached. Two runs each.
- Record per frame: frame ms, and the existing profile keys (`chunk_add`, `chunk_prepare_main`,
  `chunk_meshes_main`, `chunk_mesh_surface`, `chunk_build_worker`, `chunk_buildings_build`,
  `chunk_unload`, `chunk_lamps_main`; see godot/visual_test.gd:3107). Server side: worst tick, late s, snaps.
- Correlate every frame >50 ms with the chunk/tile event in the same or previous frame.
- Suspects to confirm or rule out: main-thread `WorkerThreadPool.wait_for_task_completion`
  in godot/map_chunk.gd (lines ~85-93, 966, 1416-1423, 1450-1483) blocking on a building/lamp/forest
  task on resend or unload; `_queue_meshes` uploading a whole chunk's meshes in one frame;
  sim_client.gd parse waits (lines 87, 102); whole-world sync on the server.
- Output: append a table (culprit, count, total ms, worst ms) to
  `.github/performance-analysis/map-loading-03.md`. Top three by total stall time.

## Files to change (step 2, only the top culprit)
- Most likely godot/map_chunk.gd: replace the blocking wait / single-frame upload with a
  deferred, frame-budgeted path. Exact function named in the audit doc before editing.
- If the top culprit is server-side, the file it lives in under server/; nothing else.

## Behaviour / acceptance criteria
1. The audit doc lists the top three culprits with numbers from two bench runs.
2. After the fix, the top culprit's worst per-frame cost while driving is <=16 ms.
3. Driving-bench frames >100 ms drop by at least half vs the before run (same route, two runs).
4. No chunk visibly missing buildings/lamps after it settles (same final mesh count as before).
5. Server bench: no new clock snaps, worst tick not worse than before.

## Tests to add
- Headless Godot timing test for the changed function (e.g. godot/tests/test_chunk_stall.gd,
  `test_resend_does_not_block_main_thread`): build a dense fixture chunk, trigger a resend/unload
  while its building task runs; assert main-thread time of the call <16 ms. Fails today
  because the call waits on the worker task.
- Same test asserts the final building mesh count equals a non-interrupted build.

## Minimum test plan
- Changed behaviour: the new timing test; driving bench before and after (two runs each).
- Regression guard: existing map_chunk/building headless tests nearest the change, and
  `tools/bench_map_jitter.py` dense Oulu at 69 m/s once.
- Visual: only if rendering output changes, one 3D outdoor driving scenario from
  tools/visual_scenarios.json, screenshot inspected. Full suite not needed (single area).
  Run Godot with `XDG_DATA_HOME=$(mktemp -d)`.

## Out of scope
- Fixing culprits #2 and #3 (list them only), cold PBF tile parse, LOD/mesh redesign,
  the flaky NPC trip-cycle test.

## Audit result (2026-12-04)
Full table: `.github/performance-analysis/map-loading-03.md`. Top three: (1) person mesh cache miss in
`Buildings3D.place_body`, 90-108 misses, 1.63 s total, 33 ms worst each, up to 98 ms in one frame, explains
every frame over 50 ms; (2) `_people_3d` steady cost, about 5.6-6.2 s over 25 s; (3) `present`, 4.3-4.5 s,
max 15-38 ms. The suspected `wait_for_task_completion` and whole-chunk upload did not show. Fixed #1 only
(worker build, one mesh upload a frame; test `godot/tests/person_build_stall.gd`).
