# People vanish from view; the on-foot driver stops animating

## Goal
Pedestrians disappear from view, and the player on foot may freeze in one pose. Fix this for every person,
in every city, during startup and while new tiles are loaded.

## Results so far (`.github/performance-analysis/people-vanish-01.md`)
- Not a recent regression. It reproduces at 79201e97, 157f7da9, 31afcfa2, 6e96e4ae and f855dbcb. The warm-up,
  the startup gate and the tyre-mark commits are cleared, and the bisect is dropped.
- From t >= 5 s in each run: people are missing in 32-55 of 55 seconds (max 20-81 missing at once).
  Up to 134-218 person jobs are queued, and the head job reaches 38-50 s old.
- Eviction is ruled out: 0 evictions, and the cache stays at or below 533 of 1024.
- At t = 1 s all 80 people are undrawn with 218 jobs queued; they fill in over about 4 s. From 10-45 s,
  5-19 people are undrawn and 7-18 are stale each second. It is worst at start and when entering new tiles.
- Publishing is not the limit. In one run, 44 of 59 seconds had no finished job while the head job was more than 3 s old,
  and then 35 finished at once (t = 46 s). The jobs themselves are not completing.
- Mechanism (verified in code, `buildings_3d.gd`): `place_body` queues a missing look and pose on the shared
  `WorkerThreadPool`. Until it is ready, the last finished pose of that look is drawn (a frozen gait), or
  nothing if there is none (the person is gone).
- Inferred but NOT logged: the pool is full of chunk work, so person jobs wait behind it. The same pool also
  runs `map_chunk.gd` (`_building_task`, `_lamp_task`, `_forest_task`) and `sim_client.gd` (`_parsing`).

## Step 1: confirm pool saturation (logging only, no fix)
Repeat the step-1 run (real play, `godot-shot`, on foot 60 s, crossing at least one tile, two cities). Add a
temporary log line per second (a perf counter is fine, not committed if noisy) with:
- tasks running and tasks queued in `WorkerThreadPool`, by kind: person, chunk building, lamps, forest, parse;
- for each kind, its longest task duration and its total busy ms in that second;
- the pool thread count (`OS.get_processor_count()`, project setting `threading/worker_pool/max_threads`);
- the person-job wait time from submit to start, and the run time from start to finish.
The hypothesis is confirmed if, in the seconds with an old head job, the pool is full of non-person tasks
and the person job's wait time is much larger than its run time. If instead person jobs run long, or the
pool is idle, the hypothesis is rejected; report that and stop. Write
`.github/performance-analysis/people-vanish-02.md`.

## Step 2: fix (only what step 1 supports, general)
- If the pool is saturated by chunk tasks: person builds must not queue behind them. The decision on how is
  left to the implementer after step 1. Options:
  - a dedicated small person worker (one `Thread` with its own queue, newest-visible first);
  - or capping concurrent chunk tasks so at least one pool thread stays free.
  Both must avoid any city-specific tuning, keep per-frame work bounded and shut down cleanly in `stop_workers`.
- If step 1 shows something else: write that finding and propose a fix; do not implement a guess.

## Acceptance
1. Real play (godot-shot, on foot 60 s, two cities, crossing a tile): every person in the state and in view
   is drawn within 2 s of first sight, including during the first 5 s and around tile entry.
2. Real play: while the player is walking (speed above 0.5 m/s), the player's pose key changes at least 4 times
   per second. The seconds where the player stands still are excluded and logged.
3. Headless, `godot/tests/person_build_stall.gd` `test_person_job_not_starved_by_chunk_tasks`: with
   `defer_builds` true, fill the pool with long dummy tasks, then queue a person pose. The pose is published
   within 3 frames. This fails today because the person job waits behind the dummy tasks.
4. Chunk build time per tile does not regress by more than 10% (`chunk_build_worker` in the bench).

## Minimum test plan
- `godot/tests/person_build_stall.gd` (new and existing tests); regression guard
  `godot/tests/fixed_model_warmup.gd` and the chunk-build test from `chunk-building-stalls.md`.
- Real play: the step-1 run before and after, with inspected screenshots of a crowd right after tile entry and of
  the player walking.
- No full suite: one or two Godot files.

## Not confirmed
- That the pool is full of chunk tasks (step 1 must show it).
- Whether the user sees the player's own gait freeze; the walker was standing still in some sampled seconds.
