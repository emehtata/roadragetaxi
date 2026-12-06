# Shutdown hang

## Goal
Investigate and fix the game process hanging after a quit request, including while map
or person workers are active. Close cleanly without losing an acknowledged save.

## Files to change
- `godot/startup.gd`: coordinate menu quit and window close with safe game/server teardown.
- `godot/main.gd`: stop new game work and coordinate worker shutdown before scene destruction.
- `godot/sim_client.gd`: stop receive/reconnect work and safely retire parse jobs and callbacks.
- `godot/map_chunk.gd`: retire building, forest and lamp workers safely during teardown.
- `godot/buildings_3d.gd`: include pending person jobs if investigation confirms they affect exit.
- `godot/tests/shutdown.gd`: exercise the real shutdown paths and active worker lifecycle.
- `tests/test_game_shutdown.py`: run bounded child-process exit regressions.
- `godot/tests/manifest.txt`: register the focused Godot regression where appropriate.

## Behaviour / acceptance criteria
1. Reproduce the hang with a bounded launch and record the blocking phase/task or stack;
   distinguish launcher/server cleanup from Godot worker/scene destruction. Base the fix
   on this evidence, preserving unrelated existing working-tree changes and diagnostics.
2. Main-menu Quit, in-game Quit without saving, successful Save and quit, and window
   close all terminate the Godot process within 5 seconds of the final quit request
   in the regression fixture. Test both a running game and a paused game.
3. Quit while chunk parsing and building/forest/lamp/person work is queued or running
   produces neither a hang nor a crash. Prevent new work and late publication during
   teardown; keep task/result owners alive until their work has safely finished.
4. Cleanup runs once even when close requests repeat. Never block the main thread
   waiting for a worker that needs main-thread progress; reap each task at most once.
5. A launcher-owned server is stopped and startup-status files are removed. A server
   owned by another process is not terminated.
6. Save and quit still waits for acknowledgement; a failed save keeps the game open
   with the existing retry/cancel choices. Existing quit-confirmation tests pass.
7. Returning to the main menu and starting a second game still builds and publishes
   chunks: shutdown flags and stale tasks cannot poison the next session.
8. Run a named visual scenario with passing readiness checks and inspect its screenshot
   as required for Godot changes; `pause_quit_save_confirmation` covers the quit UI.
   Also exercise shutdown after a real loaded-map run and report its exit duration.

## Tests to add
- `tests/test_game_shutdown.py::test_quit_exits_with_active_workers`: launch the Godot
  fixture with a subprocess timeout and require actual process exit, including paused
  shutdown. Fails if tree teardown deadlocks or crashes after a test prints success.
- `godot/tests/shutdown.gd::test_repeated_quit_and_pending_work`: hold representative
  worker jobs briefly, request quit twice and verify safe completion without late
  scene mutation; expose a fixture mode for the process-exit assertion.
- `godot/tests/shutdown.gd::test_stop_then_restart`: retire one game's pending work,
  start the next session and verify its worker result publishes normally.
- Reuse `godot/tests/pause_save.gd` to guard save acknowledgement and failure behaviour.

## Out of scope
Traffic rules, map geometry, visual redesign, broad worker infrastructure rewrites,
new dependencies, and committing pre-existing unrelated changes.
