# Walking people do not render

## Goal
Restore visible walking pedestrians and the on-foot taxi driver during normal gameplay,
including changing walking/running poses and cold person-mesh caches.

## Files to change
- `godot/buildings_3d.gd`: fix person mesh job/cache/publication lifecycle at its shared root cause.
- `godot/entity_layer.gd`: adjust person submission only if reproduction identifies a defect here.
- `godot/main.gd`: let focused visual verification exercise the normal asynchronous person path.
- `godot/visual_test.gd`: add readiness/evidence for actual rendered person bodies and movement.
- `tools/visual_scenarios.json`: add focused variants of sourced walking-person scenarios.
- `godot/tests/person_build_stall.gd`: extend regression coverage beyond one held pose.
- `godot/tests/manifest.txt`: register any additional focused Godot regression.

## Behaviour / acceptance criteria
1. Reproduce the reported invisibility before editing, with `Buildings3D.defer_builds = true`,
   cold caches and advancing gait time. Record whether submission, worker completion, mesh
   upload, visibility or cache eviction loses the body; fix the shared cause found by evidence.
2. A moving ambient pedestrian, an NPC driver on foot and the player's taxi driver on foot
   produce nonempty visible person meshes at their current positions in the correct map layer.
   Test the player in top and third-person views; its body stays hidden in its own eye view.
3. Advancing through all six walking and running phases does not cause persistent invisibility.
   After a bounded initial build period, every in-view test person remains drawn as its pose
   changes, and its visible gait changes with animation time rather than freezing permanently.
4. With multiple clothing/variant looks and unseen poses arriving together, completed work is
   eventually published fairly. Keep existing bounded uploads and worker-based mesh generation;
   do not repair visibility by synchronously generating every missing person mesh each frame.
5. Cache cleanup and a second game session cannot leave people permanently invisible or publish
   stale results into a destroyed renderer. Preserve the verified worker shutdown behavior.
6. Preserve person appearance, costumes, scale, elevation, indoor filtering and view culling.
   Movement, pedestrian interactions, routes, collision and traffic decisions remain on Python.
7. Run named scenarios based on `walk_figure_sprint_top_down_day`, `walk_chase_1` and
   `pedestrian_comic_closeup_day`, exercising asynchronous builds with cold caches. Readiness must
   require actual nonempty visible person meshes at expected positions, not just person state
   rows or idle map queues. Capture at least two gait phases and inspect the screenshots.
8. Existing person mesh/stall and shutdown regressions pass; no script errors or worker leaks
   introduced by this change appear during the focused runs.

## Tests to add
- `godot/tests/person_build_stall.gd::advancing_gait_visibility`: submit moving NPC/player looks
  through real `EntityLayer.person_pose` phases with deferred builds; fails on persistent missing
  bodies, starvation, frozen gait or synchronous main-thread generation.
- `godot/tests/person_build_stall.gd::cold_cache_and_restart`: exercise multiple unseen looks,
  cache turnover and renderer recreation; fails when valid completed results never become drawn.
- Focused visual scenarios above: fail readiness when any required walking body is invisible,
  even though its authoritative state and the surrounding map are ready.

## Out of scope
New models/animation systems, visual redesign, Python walking or traffic behavior changes,
unrelated cache refactors, new dependencies and pre-existing unrelated working-tree edits.
