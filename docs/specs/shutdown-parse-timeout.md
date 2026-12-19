# Shutdown times out and force-quits

## Goal
Quitting must finish cleanly within its 3 s deadline (`main.gd` `shutdown()`), without `force_quit()`
(`OS.kill`). First find out why the worker tasks are still pending at the deadline; name the fix only after that.

## Current behaviour (verified in code)
- `shutdown()` sets a 3000 ms deadline, disables the main node and calls `MapChunk.stop_workers()` on every
  chunk. That moves each chunk's building, forest and lamp task ids into `MapChunk._lamp_orphans`; nothing
  is cancelled, because `WorkerThreadPool` cannot cancel. It then drains in three phases, all against the same
  deadline:
  1. `parse`: `sim_client.gd` `close_connection` polls `_parsing` (chunk JSON parse and
     `MapChunk.prepare`, `add_task` around line 82).
  2. `person`: `Buildings3D.stop_workers`.
  3. `chunk`: `_reap_lamps(_lamp_orphans)`.
  On a miss it prints `SHUTDOWN_TIMEOUT` and `request_quit` force-quits.
- The printed `chunk_tasks` list is `_lamp_orphans`, i.e. building, forest and lamp tasks, not only lamps.
- All of these are low-priority pool tasks. `people-vanish-02.md` measured the pool running only 3 at once
  (12 CPUs, low-priority ratio 0.3), with chunk-build tasks taking 1.5-21 s each and 10-31 queued.

## Evidence (scratch runs, 2026-12-14)
- After a 40 s drive: `SHUTDOWN_TIMEOUT phase=parse` with 20 parse tasks and 21 orphaned chunk tasks pending.
- No drive, quit after 8 s, at one start pose: 3 of 4 runs failed with `phase=chunk`, one orphan task each
  (the same id in each run). This happened with and without the trial fix, so that fix does not help. The 4th
  run (`nd_base_2`) is not unexplained: its `.out` is empty because it **passed**. The client log shows a
  clean exit (`parsing=0 orphans=0`, `QUIT phase end`). So the failure is intermittent: 3 in 4.
- Reading (hypothesis, not proven): parse tasks and orphaned tasks wait in the 3-slot low-priority pool behind
  long chunk builds that cannot be cancelled. An idle start still has the startup chunk builds running at 8 s.
  The other possibility is a single task that hangs (deadlock in `MapChunk.prepare` or in a build).

## Step 1: measurement (temporary logging, not committed)
In a throwaway worktree, wrap every `WorkerThreadPool.add_task` in `sim_client.gd` (parse) and `map_chunk.gd`
(building, forest, lamp). Record kind, submit time, start time and end time. At `SHUTDOWN_TIMEOUT` also dump,
per pending id: its kind, whether it has started, and how long it has run or waited.
Runs: 5x no-drive (quit after 8 s) and 3x after a 40 s drive, two cities.
Decide:
- **Queued:** the pending tasks have not started, while the 3 running tasks are long chunk builds. Then it is
  pool contention: the cause is the queue, not a hang.
- **Hang:** a task started and never ends; it is still running after +30 s when the force-quit is replaced by a
  wait. Name the function it is in, from a stack sample if possible.
- **Neither:** report the numbers and stop.
Write `.github/performance-analysis/shutdown-timeout-01.md`.

## Step 2: fix (named only from step 1)
The fix is written into this spec after step 1. Constraints: no longer deadline as the only change; no
per-city tuning; owners stay alive until their tasks end (the existing deadlock note in `shutdown()`).

## Acceptance
1. Real play (`godot-shot`): 10 quits in a row with no `SHUTDOWN_TIMEOUT` and no force-quit, 5 idle (8 s)
   and 5 after a 40 s drive with a tile load, in two cities. Each quit takes under 3 s from request to process exit.
2. A headless test, `godot/tests/shutdown.gd` (existing file), for the proven cause. For contention: fill the
   pool with long dummy tasks, queue a parse task, call `shutdown()`, and it returns true within the deadline.
   This fails today if the cause is the queue.
3. No crash or deadlock on exit. `godot/tests/shutdown.gd` (existing tests) passes with `XDG_DATA_HOME=$(mktemp -d)`.

## Minimum test plan
- The step 1 runs, and the same quit runs after the fix.
- `godot/tests/shutdown.gd`. Regression guards `godot/tests/person_build_stall.gd` and
  `godot/tests/sim_client_parse_nonblocking.gd`.
- No full suite.

## Out of scope
- The pool's chunk-build latency during play (`driving-stalls-02.md`), unless step 1 shows that it alone
  causes this.
