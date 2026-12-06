# Shutdown worker deadline

## Goal
Close the game within a bounded time even when a worker never returns, while preserving
normal graceful shutdown, acknowledged saves and launcher-owned server cleanup.

## Files to change
- `godot/main.gd`: coordinate one shutdown deadline and propagate drain failure to callers.
- `godot/sim_client.gd`: bound parse draining and return completion status without dropping live tasks.
- `godot/buildings_3d.gd`: bound person draining and retain live job owners on timeout.
- `godot/startup.gd`: perform idempotent cleanup before the terminal timeout fallback.
- `godot/tests/shutdown.gd`: deterministic stalled-worker and delayed-save fixture modes.
- `tests/test_game_shutdown.py`: assert real process exit and cleanup on timeout.

## Behaviour / acceptance criteria
1. Use one monotonic 3-second deadline for all worker draining in a shutdown attempt:
   parse, person and MapChunk orphan tasks. Sequential phases must not restart the clock.
   Yield frames while waiting; only reap tasks after `is_task_completed` is true.
2. Stop new work immediately. Preserve pending task records, callbacks and their owners
   until every task has finished or the process is forcibly terminated; never free or
   detach a live owner, clear pending records, or declare successful draining on timeout.
3. If all tasks finish before the deadline, retain graceful process exit code 0 and
   normal return-to-menu/restart behaviour. Repeated concurrent stop/quit requests share
   the same attempt, result and deadline; no duplicate waits or double reaping.
4. On timeout, report the phase and pending task IDs/counts, then synchronously finish
   launcher cleanup once before terminating this Godot process with `OS.kill` and its own
   PID. Do not enter SceneTree destruction with live workers. This fallback intentionally
   skips Godot destructors; retain graceful shutdown for the ordinary path.
5. A timed-out return-to-menu attempt also closes the application after cleanup; it must
   not free the old scene or start another game with its workers still running. Direct
   gameplay/test quit paths use the same deadline and fallback; remove any earlier
   unbounded drain that prevents reaching the coordinated shutdown.
6. Cleanup stops only the server PID owned by this launcher and removes startup-status
   files. An externally owned server stays alive. Settings/time bookkeeping and music
   cleanup execute once before the forced termination, without relying on PREDELETE.
7. Save-and-quit starts its worker deadline only after a successful server save
   acknowledgement. A failed/missing acknowledgement retains the current retry/cancel
   behaviour and never triggers forced termination. Repeated save/quit requests stay safe.
8. A permanently blocked parse, person or chunk worker cannot delay actual process exit
   beyond 5 seconds from the final quit/stop request in a responsive-main-thread fixture,
   including paused play and window close. Verify Linux and native Windows Godot 4.7.2;
   tests accept platform-specific forced-exit codes only with the timeout diagnostic.
9. Run and inspect the named `pause_quit_save_confirmation` visual scenario with passing
   readiness checks; preserve existing normal-worker exit, save and restart regressions.

## Tests to add
- `godot/tests/shutdown.gd`: stalled parse/person/chunk modes block a real started worker
  on a semaphore never released; keep the owner alive and record cleanup before exit.
- `tests/test_game_shutdown.py::test_stalled_worker_exits`: parameterize those worker
  types, paused/window/menu-stop/direct quit paths; fail on a surviving process after 5 s.
- `tests/test_game_shutdown.py::test_timeout_cleans_owned_server_only`: stalled-worker
  fallback removes both status files and kills owned servers while external ones survive.
- `tests/test_game_shutdown.py::test_deadline_waits_for_save_ack`: delayed success starts
  shutdown afterwards; failure stays open. Existing finite-worker modes must still exit 0.

## Out of scope
Task cancellation/refactoring worker calculations, recovering a wedged game in-process,
traffic changes, new UI, new dependencies, and rewriting published commit history.

API basis: [WorkerThreadPool](https://docs.godotengine.org/en/4.7/classes/class_workerthreadpool.html)
has no cancellation API; [OS.kill](https://docs.godotengine.org/en/4.6/classes/class_os.html#class-os-method-kill)
provides process termination. Confirm its self-termination behaviour on both shipped platforms.
