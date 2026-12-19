# Scenery not drawn around the taxi, and steady stutter (city drive)

## Goal
Find, then fix, why loaded map data was not drawn under the taxi (grey plain, "drawing new area")
and why the drive felt like stuttering, with the measurement done first.

## What the evidence shows (and does not)
- Server side is fine: snapshot has 14k ways, 5283 sceneries, camera ~3 km inside `current_bounds`,
  auto-fetch idle for 23 s. The data exists. The client did not draw the chunk under the taxi.
- Quit log: `SHUTDOWN_TIMEOUT phase=parse` with **23 chunk parse tasks** and **~80 chunk mesh tasks**
  still pending on the WorkerThreadPool. Chunks only reach `_chunk_queue` after their parse task
  (`sim_client.gd _parse_chunk`) finishes, so a chunk stuck in parse is simply absent: no ground,
  no road, no buildings. Nothing in `map_layer.gd` hides a loaded chunk.
- Stutter: `TMPDIAG frames=` shows 26-60 frames/s for the whole drive (menu: ~1400). `proc_ms` is
  Godot's `TIME_PROCESS` for one frame (sampled once a second) and sits at 25-60 ms. So the stutter is a
  steady ~30 ms main-thread frame, not the 12 STALL lines. STALL (>150 ms) sections do not add up to the
  gap because only Perf-timed sections are listed; untimed work (and worker contention) is invisible.
- The logs cannot show: which chunk was missing, how long it waited in parse vs. mesh build, or what
  untimed main-thread work fills each 30 ms frame.

## Hypothesis (from code, unproven)
Parse tasks and chunk 3D mesh tasks (`map_chunk.gd` `_building_task`, lamp and forest tasks) share one
FIFO WorkerThreadPool. In a dense city the ~80 queued mesh builds sit ahead of new parse tasks, so the
chunk the taxi drives into waits behind meshes for chunks it already has. Secondary: main-thread
per-frame cost ~30 ms outside the timed sections.

## Step 1: measurement (user, existing timers, before any fix)
1. Drive the same downtown route started with `--bench 120` (prints `LONGFRAME` for every frame
   over 50 ms with its sections). Count LONGFRAME lines per second next to the `TMPDIAG frames=` lines.
2. Also log, once a second, `sim.chunks_parsing()` and `Perf.counters["chunks_queued"]` (one temporary
   print next to TMPDIAG in `main.gd`, removed afterwards).
3. Pass: if parse count grows while the taxi chunk is missing, the hypothesis holds; if the queue is
   empty and parse is 0 while the plain shows, the cause is elsewhere (re-spec).

## Files to change (after Step 1 confirms)
- `godot/sim_client.gd`: parse tasks with high priority (`add_task(..., true)`) so they run ahead of mesh builds.
- `godot/map_chunk.gd`: mesh/lamp/forest tasks low priority; cap concurrent mesh tasks (e.g. pool size - 1).

## Acceptance criteria
1. With 80 mesh tasks queued, a newly received chunk is parsed and in `_chunk_queue` within 500 ms.
2. Downtown drive: no frame shows the taxi's chunk missing for more than 1 s after `chunks_parsing()`.
3. Downtown drive: under 2 LONGFRAME (>50 ms) per second on average.

## Tests to add
- `godot/tests/parse_ahead_of_mesh.gd` `test_parse_not_starved`: queue 80 slow dummy low-priority tasks,
  parse one chunk line, assert `chunk_received` within 500 ms. Fails today (FIFO behind the dummies).

## Minimum test plan
- New test above, plus `godot/tests/sim_client_parse_nonblocking.gd` and `godot/tests/shutdown.gd`
  (regression: priority/cap changes touch parse reaping and quit).
- Visual: one downtown city scenario from `tools/visual_scenarios.json` with `--screenshot-drive`,
  inspect that ground and roads surround the taxi. No full suite: two files, no shared rendering.

## Out of scope
- Removing TMPDIAG lines, chunk_buildings_build cost (docs/specs/chunk-building-stalls.md), server fetch.
