# People vanish from view (step 1: is the worker pool saturated?)

Spec: `docs/specs/people-vanish-and-walk-anim.md`. Follow-up to `people-vanish-01.md`.

## Method

Real play (godot-shot, Windows Godot, forward_plus) at f855dbcb, on foot, 60 s of sprinting after the
first state. Temporary instrumentation in a throwaway worktree, never committed: every
`WorkerThreadPool.add_task` in `buildings_3d.gd` (person), `map_chunk.gd` (chunk build, lamp, forest) and
`sim_client.gd` (parse) was wrapped to record the submit, start and end times, plus a once-per-second log
line. Oulu: 2026-10-21T13:00, generated weather. The player crossed a 500 m tile boundary at t = 41 s
(`chunk_y` 14421 to 14420).

Machine: 12 logical CPUs; project setting `threading/worker_pool/max_threads` is -1 (engine default), low
priority ratio 0.3.

## Result (Oulu, tile crossed)

- The number of tasks running at the same instant is exactly 3 in every one of the 59 seconds, and in all
  but a few of them all 3 are chunk-building tasks. The pool never ran more than 3 tasks at once although
  the machine has 12 logical CPUs. Person, lamp and forest tasks run only in the gaps.
- Chunk-build tasks are long: a single task runs 1.5-21 s (longest 21.2 s); 165 s of chunk-build busy
  time in 60 s (about 2.8 threads busy). 10-31 chunk builds are queued at any time, and 2-26 forest
  tasks.
- Person jobs are short: 4-7 ms each (longest 33 ms), 2.2 s of busy time in 60 s in total.
- Person jobs wait: 298 jobs finished in the minute, mean wait 3.8 s, max wait 48.5 s, mean run 6 ms. Up
  to 166 person jobs were queued. In 36 of the 55 seconds from t = 5 s with a queue, no person job
  started; in all 55 a chunk-build task was running.
- Sample seconds:

| t (s) | person queued | person done | person wait max | person run avg | chunk build running / queued / longest | forest queued |
|---|---|---|---|---|---|---|
| 1 | 64 | 154 | 0.5 s | 6 ms | 3 / 1 / 0 | 2 |
| 12 | 57 | 0 | 0 | 0 | 3 / 30 / 1.8 s | 26 |
| 24 | 96 | 0 | 0 | 0 | 3 / 24 / 0 | 19 |
| 36 | 158 | 0 | 0 | 0 | 3 / 20 / 0 | 15 |
| 44 | 165 | 1 | 34.0 s | 5 ms | 3 / 19 / 5.6 s | 11 |
| 52 | 165 | 1 | 42.3 s | 5 ms | 3 / 16 / 6.8 s | 10 |

  A person job starts only when a chunk-build task ends: its wait (34 s) equals the wait of the chunk
  build that ended in the same second (33.9 s).

## Second city (Helsinki)

The same pool picture, but the walker did not move, so no tile was crossed: three runs (fixed heading, a
turn pulse, rotating look headings) left the walker within 7 m of the start. The pool data from the first
run: 3 tasks running in every second, all chunk builds (longest 17.6 s, 158 s busy in 60 s); person jobs
367 done, mean run 6 ms, max wait 48.5 s; up to 260 person jobs and 32 chunk builds queued. Two other
presets (Tampere, Kemi) could not be loaded in this environment (Overpass 502, no cache), so a Helsinki
run that crosses a tile is still open. The first Oulu run (walker not logged, no tile crossing) agrees.

## Decision: confirmed

By the spec's rule: in the seconds with an old head job the pool is full of non-person tasks (3 of 3 running
are chunk builds), and person jobs wait 3.8 s on average and up to 48.5 s against a 6 ms run time. The
person path itself is not slow; its jobs queue behind chunk builds on a pool that runs only 3 tasks.

## Not established

- Why the pool runs only 3 tasks at once with 12 CPUs (the engine's default thread count and the 0.3 low
  priority ratio, or the platform). The instrumentation counts running tasks, not threads.
- Why single chunk-build tasks take 5-21 s.
- A tile crossing in a second city, and the player's own pose staying stale (not logged per person).
