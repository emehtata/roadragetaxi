# Rider follows riding/fallen state: test failures

## Goal
Fix the 2 failures "bicycle/e_scooter: 3D rider follows riding/fallen state" in
the full Godot run. The game code is correct. Global state set by an earlier test leaks into this one.

## Failing assertion
`godot/tests/run_tests.gd:1902`: `(renderer._cars_used == before + 2) == case[2]`
for the riding case `[true, false, true]`. Only the frame is placed, not the rider.

## Commit that changed behaviour
`cc10eaaf` "Build person meshes on workers to stop frame stalls" added
`static var defer_builds` to `godot/buildings_3d.gd`. With it set, `place_body(..., organic=true)`
builds the rider on a WorkerThreadPool task and returns without placing a body.

## Root cause
`test_credits` (`run_tests.gd:759`) instantiates `main.tscn`. `main.gd:301` sets
`Buildings3DScript.defer_builds = _visual_test == null and not _selftest`. The test
runner does not pass `--selftest`, so this sets it to `true`. Nothing resets it on
`scene.free()`. In the later rider check, the first rider build is deferred and
`_cars_used` grows by 1 instead of 2. The rider gating in `entity_layer.gd:843`
(`riding = engine_on and not fallen`) and `_place_rider` are correct. The `fallen`
and parked cases still pass. Other tests that load `main.tscn` (electronic_signs,
binoculars, walk_camera_keys, ...) leak in the same way.

## Fix (code, in main.gd, so every main.tscn consumer is covered)
- `godot/main.gd` `_exit_tree()`: add `Buildings3DScript.defer_builds = false`.
  The static then lives only as long as the main scene. Live play is unchanged.
- Do not change the assertion. Its expectations match rrt-019 (rider only while
  riding, not parked, not fallen).

## Acceptance criteria
1. After `main.tscn` is instantiated, added to the tree and freed, `Buildings3D.defer_builds == false`.
2. `run_tests.gd` reports no failure for either "3D rider follows riding/fallen state" check.
3. In live play `defer_builds` is still `true` while main is in the tree (person_build_stall still passes).

## Tests to add
- `godot/tests/run_tests.gd`, in `test_credits` right after `scene.free()`:
  `check(not B3.defer_builds, "freeing the main scene stops deferred person builds")`.
  Without the fix it fails, and so do the two rider checks.

## Minimum test plan
- Changed behaviour: `XDG_DATA_HOME=$(mktemp -d) python3 tools/run_godot_tests.py`
  limited to `res://tests/run_tests.gd`. The new check and both rider checks pass.
- Regression guard: `res://tests/person_build_stall.gd` and `res://tests/cyclist_rider.gd`.
- No full suite: one line in main.gd teardown, no shared rendering change.
- Visual evidence: none. No rendering or UI output changes. Only a test-process static is reset.

## Out of scope
- Moving `defer_builds` out of a static, and changing the selftest detection in main.gd.
- The flaky NPC trip-cycle test.
