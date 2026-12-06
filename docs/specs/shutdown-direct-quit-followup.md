# Direct quit shutdown follow-up

## Goal
Complete and commit the remaining shutdown follow-up: direct quit must honor a
failed worker drain, and completed orphan tasks must retire during ordinary play.

## Files to change
- `godot/main.gd`: retain the direct-quit timeout fallback, reap completed orphan
  tasks during frame processing, and keep useful exit diagnostics.
- `godot/map_chunk.gd`: retain pending worker diagnostics during chunk deletion.
- `godot/sim_client.gd`: retain pending parse count diagnostics during exit.
- `godot/startup.gd`: retain cleanup phase timestamps without changing cleanup order.
- `godot/tests/shutdown.gd`, `tests/test_game_shutdown.py`: focused direct-quit and
  orphan-retirement regression coverage where existing fixtures need extension.

## Behaviour / acceptance criteria
1. When `request_quit(code)` receives `false` from `shutdown()`, call the existing
   `force_quit()` path and return without entering SceneTree destruction. Parse,
   person and chunk workers that never return still exit within the existing
   5-second fixture limit, with owners and task records retained until termination.
2. A successful direct quit keeps graceful exit and the requested exit code.
   Concurrent direct quit requests retain the existing shared shutdown result;
   launcher cleanup runs once before forced termination.
3. During ordinary frame processing, completed MapChunk orphan tasks are reaped
   even when no further lamp build occurs. Incomplete tasks remain recorded;
   the cleanup checks completion before waiting and never blocks on a live task.
4. Exit logs report pending parse/orphan counts, outstanding chunk worker IDs,
   and launcher cleanup phase times. Logging performs no extra waits, task
   disposal, server shutdown, or settings writes, and tolerates direct test scenes.
5. Existing save acknowledgement, return-to-menu, owned-server cleanup, normal
   worker drain and stalled-worker tests continue to pass.
6. Run `pause_quit_save_confirmation` with passing readiness and inspect its
   screenshot, as required for Godot changes. Preserve unrelated shared edits;
   commit only this spec and shutdown follow-up hunks after tester PASS.

## Tests to add or extend
- `tests/test_game_shutdown.py::test_stalled_worker_exits`: retain the `direct`
  parameter for parse/person/chunk workers; it fails without the fallback because
  direct quit destroys the tree after a failed drain.
- `godot/tests/shutdown.gd`: add a normal direct-quit fixture with a nonzero exit
  code, checked by `test_direct_quit_preserves_exit_code` in the Python wrapper.
- `godot/tests/shutdown.gd`: add an orphan-retirement fixture where an actual task
  finishes after its chunk is removed and no new lamp build occurs; Python test
  `test_orphan_tasks_reaped_during_play` fails if its ID remains after frame cleanup.

## Out of scope
Changing the committed 3-second deadline, force-exit mechanism, save policy,
worker cancellation, rendering, traffic behavior, unrelated pending files, or
rewriting published commits.
