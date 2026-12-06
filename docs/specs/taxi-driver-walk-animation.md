# Taxi driver slides without a walking animation

## Goal
Restore visible alternating leg and arm movement for the on-foot taxi driver while
walking or sprinting, including normal asynchronous person-mesh generation.

## Evidence
`screenshots/screenshot_1796582827326999808.png` shows the straight-legged driver
from behind in Oulu; its JSON confirms `world.on_foot` and `driver_on_foot` at
taxi pose `(428676.777, 7212402.664, -4.72309)`. The user reports sliding and
audible footsteps. The snapshot omits player walker speed, so it cannot prove
which stage freezes. Python serialization reads walker speed; the Godot client emits footstep audio
from actual position changes. Godot derives pose from speed and its local clock, then asynchronously
builds/caches a separate mesh per pose. Trace this complete path before choosing
the smallest fix; do not assume an audio/speed mismatch from the still image.

## Files to change
- `godot/entity_layer.gd`: repair player gait state/time submission if tracing identifies it.
- `godot/buildings_3d.gd`: repair requested pose, asynchronous publication or fallback selection if identified.
- `godot/visual_test.gd`: require movement and changing rendered leg geometry for the player.
- `tools/visual_scenarios.json`: add a named Oulu chase regression using the screenshot's real map location.
- `godot/tests/person_build_stall.gd`: test the complete moving-player asynchronous pose path.
- `godot/tests/run_tests.gd`: targeted player gait selection coverage, if changed.
- `src/theroadragetrip/protocol.py` or `simulation.py`: only if a reproduced authoritative gait signal is incorrect.
- `tests/test_fps_walk.py` / `tests/test_protocol.py`: cover any such server correction.

## Behaviour / acceptance criteria
1. Reproduce with normal deferred builds and cold person caches. Record successive
   player positions, speed, requested pose and the geometry actually drawn; identify
   the first stage that stops changing. Retain the finding in the implementation report.
2. During sustained forward, backward and sideways movement, the visible player
   alternates feet and arm swing through the existing walking/running cycle. The
   rendered geometry must change while position changes, rather than holding an idle fallback.
3. Stopping returns to idle after deceleration; restarting and toggling sprint resume
   the appropriate gait. Turning in place alone must not trigger steps.
4. With cold caches or a crowded worker queue, retain a visible completed body and
   publish advancing gait fairly after warmup. Keep mesh generation off the main
   thread, bounded uploads, current layer/elevation and verified shutdown behavior.
5. A passing named Oulu chase scenario must exercise real server walking commands
   with `async_people: true`, require nonzero authoritative speed and displacement,
   and capture at least two distinct foot configurations while still moving.
   Readiness must validate rendered vertex/foot positions, not only different mesh IDs.
   Inspect both screenshots; document the result directory per `docs/visual-testing.md`.
6. Preserve footstep audio, collision/routing authority, existing appearance and the
   hidden player figure in first-person view. Follow the traffic-law guide's server authority policy.

## Tests to add
- `person_build_stall.gd::player_gait_geometry_advances`: feed moving-player state
  through the production pose/render path with asynchronous builds; fails on frozen
  rendered leg geometry, persistent idle fallback, disappearance or synchronous generation.
- Named Oulu chase scenario: fails if the driver merely slides, if capture occurs
  after stopping, or if two allocated meshes contain the same leg configuration.
- Relevant existing person-build, player-walking, rendering and shutdown checks pass.

## Out of scope
New models or animation systems, redesigned walk cycles, audio redesign, traffic
rules, unrelated train changes and other sessions' working-tree edits.

## Investigation result
On 2026-12-06, the named Oulu chase scenario ran with real movement commands,
deferred person meshes, and winter-night conditions matching the screenshot.
It recorded speed 4.0, all six `run_0..5` poses, six actual shoe configurations,
and 0.638 m of movement between captures. Both screenshots show alternating
feet. The production animation freeze was not reproduced, so no gameplay code
change is justified yet. The supplied F12 JSON records `on_foot` but omits the
walker speed and rendered gait; a short capture from the session while sliding
is needed to distinguish an idle player state from a frozen rendered mesh.

## Investigation result (current source, 2026-12-06)
No frozen stage was reproduced in current production code. A cold deferred renderer
trace and the complete `EntityLayer._refresh_entities` regression both produce six
different shoe vertex sets for the player, including forward/backward/sideways states.
The real-server `taxi_driver_walk_oulu_chase_night` scenario passed ordinary readiness
at the screenshot location and recorded speed 4.0 m/s, requested `run_0` through
`run_5`, six actual foot configurations and 0.638 m displacement between captures.
Both images show alternating feet. Accepted result:
`visual-test-results/taxi_driver_walk_oulu_chase_night/2026-12-05T0032_20261206-213002_e0ebe41e-dirty/`.
The earlier day trace also shows advancing feet, but its actor reached a building
while the map warmed up; the final fixture waits for the map before walking and
requires displacement between captures. No gameplay animation code has been changed.
Criterion 1 remains blocked on a reproduction of the reported freeze in the user's
running build/session; these diagnostics distinguish idle speed from a frozen mesh.
