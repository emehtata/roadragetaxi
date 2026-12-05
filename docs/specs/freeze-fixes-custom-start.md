# Freeze fixes at the custom start

## Goal
Fix the top three freeze findings in `docs/specs/crash-freeze-search.md`: unbounded road search on the tick thread, a main-thread wait on a worker task, and the slow-client send policy.

## Files to change
- `src/theroadragetrip/taxi.py` `passenger_waiting_position(target)` (~1362): replace the x4 loop that runs up to 1e6 m with fixed steps 250 -> 1000 -> 4000 m (`PASSENGER_ROAD_MAX_REACH_M = 4000.0`). If no road is found within that reach, return the fallback `(target.x, target.y, 0.0)`, the same value the code returns today when there is no road. Both callers (taxi.py:1720, 1948) get the fix through this function.
- `godot/map_chunk.gd` `_lamps_3d()` (~1418): remove `WorkerThreadPool.wait_for_task_completion(_lamp_task)`. The `build_id` / `_lamp_build` check in `_lamps_ready` already throws away stale results. Track every live task id in an array, and only call `wait_for_task_completion` on an id once `is_task_completed(id)` is true (that reaps it without blocking). Do the same on free/exit, so finished task ids are never leaked. A frame never waits on a task that is still running.
- `src/theroadragetrip/transport.py`: no code change. The chosen behaviour stays: writes happen on the per-connection `_send_loop` thread. `send` and `send_state` never block (states are latest-wins, and a full reliable queue drops the client). A client that makes no write progress for `SEND_STALL_TIMEOUT_S` (10 s) is dropped without affecting the tick. Fill in the gap with a test only.

## Behaviour / acceptance criteria
1. When the target is more than 4 km from every road, `passenger_waiting_position` returns `(target.x, target.y, 0.0)` and calls `_ways_near` at most 3 times.
2. A target within 4 km of a road still gets the right-edge sidewalk position from today's code (existing tests unchanged).
3. `_lamps_3d()` called twice in a row while the first worker task is still running returns at once. Only the newer build's result is applied.
4. When a chunk is freed with a lamp task still running, there is no error and no leaked task id warning.
5. A server whose peer never reads keeps `send_state` returning in under 5 ms per call. The peer is closed with "client stopped reading" (or "outgoing queue full") and the server keeps ticking.

## Tests to add
- `tests/test_taxi.py::test_waiting_position_far_from_roads_is_bounded`: puts a road 50 km away, counts calls to `_ways_near` (expects 3 or fewer), and asserts the fallback result. Without the fix: 7 calls, reach up to 1e6 m.
- `godot/tests/lamp_rebuild_nonblocking.gd`: starts two lamp builds back to back on a chunk with `build_async=true` and a slowed `lamp_posts_arrays` (a test hook or a large row count). Asserts the second call returns in under 2 ms and only the build_id of the second build is applied. Without the fix, the second call blocks until the first task finishes.
- `tests/test_protocol.py::test_send_state_never_blocks_on_non_reading_peer`: a socketpair whose peer never reads, with `SEND_STALL_TIMEOUT_S` patched to 0.5. Pushes large states in a loop and asserts each call takes under 5 ms and that the connection closes with the stall error. It guards the policy (it passes today).

## Minimum test plan
- Changed behaviour: `pytest tests/test_taxi.py tests/test_protocol.py -k "waiting_position or never_blocks"`, plus the new Godot test run headless with Linux Godot.
- Headless repro (required): start the server headless at the custom-start spot from crash-freeze-search.md and run 60 s of ticks. Check through a log or counter that `passenger_waiting_position` never goes past 4000 m and that no tick takes longer than 50 ms from it. This is the 1e6 m loop regression check.
- Regression guards (one per fix):
  - taxi: `tests/test_taxi.py` existing waiting-position tests (lines 50, 74, 283).
  - lamps: `godot/tests/street_light_glb.gd`.
  - transport: `tests/test_client_server_integration.py`.
- Visual: one street-lamp scenario from `tools/visual_scenarios.json` (night, lamps visible), with the screenshot inspected after a rebuild. Lamps must still appear.
- No full suite: the change is 2 files, with no change to the protocol or shared rendering.

## Out of scope
- Making the road search cheaper (a spatial index), and placing far fares smarter (choosing a different pickup).
- Changing `SEND_STALL_TIMEOUT_S` or the queue limits.
- Other async builders in map_chunk.gd (buildings, see chunk-building-stalls.md).
