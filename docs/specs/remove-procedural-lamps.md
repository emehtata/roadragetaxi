# Spec: stop building 3D lamp posts in the chunk path (experiment)

## Goal
Stop `godot/map_chunk.gd` building the 3D lamp-post MultiMesh, to test whether the ~10 s
client main-thread freeze seen right after a lamp rebuild goes away. **This is an experiment:**
the user runs the game to see if the freeze stops, then decides to keep the removal or do a proper fix.

## Files to change
- `godot/map_chunk.gd`
  - `set_obstacles()` (~l.592): remove the `_lamps_3d()` call. Keep `_broken = broken` and the
    `lamps_changed` return value (light pools in `buildings_3d.gd` still use the broken list).
  - `_apply` build step 6 (~l.769-771): remove `_lamps_3d()` and its `chunk_lamps_3d` Perf timing.
  - Leave `_lamps_3d()`, `_lamps_ready()`, `_reap_lamps()` and the task fields in place (smallest
    diff; `_lamp_task` stays -1, so the readiness check in `visual_test.gd` l.2153 still passes).
- `godot/tests/lamp_rebuild_nonblocking.gd`, `godot/tests/street_light_glb.gd`: unchanged. They call
  `_lamps_3d()` directly, so they still pass and keep the code tested for a later revert.

Note: the lamp posts use the GLB mesh (`B3.street_light_mesh()` -> `lamp_posts_node`). "Keep the
GLB street light path" here means keep that code in `buildings_3d.gd` untouched. The GLB posts
on chunks go away with this change because `_lamps_3d` is the only chunk caller. Light pools
(SpotLight3D, `set_area_lights` / `fade_lamps` in `buildings_3d.gd`) and the server's
`street_light_points` / chunk `street_lights` data are unchanged.

## Behaviour / acceptance criteria
1. A chunk build creates no `"lamps"` entry in `chunk._dynamic_3d` and starts no lamp
   WorkerThreadPool task (`_lamp_task == -1`, `_lamp_tasks` empty).
2. `set_obstacles()` with a knocked `street_lamp` still updates `_broken` and returns `true`,
   but creates no lamp node.
3. Light pools still appear at night at street-light points; a knocked lamp's pool still goes out.
4. No new main-thread waits: the diff only removes calls; no `wait_for_task_completion` added.
5. `chunk_lamps_3d` no longer shows in Perf output.

## Tests to add
- `godot/tests/lamp_rebuild_nonblocking.gd`: add `test_chunk_build_skips_lamp_posts` - build a
  `MapChunk` with `street_lights` data through the normal build/`set_obstacles` path and check
  `_dynamic_3d.get("lamps") == null` and `_lamp_task == -1`. Fails without the fix because
  step 6 and `set_obstacles` create the lamp node/task.

## Minimum test plan
- Changed behaviour: `godot --headless --path godot --script res://tests/lamp_rebuild_nonblocking.gd`
  (incl. the new check).
- Regression guard: `godot --headless --path godot --script res://tests/street_light_glb.gd`
  (pool fading and broken-lamp handling) and `pytest tests/test_street_lights.py` (server data).
- No full suite: one file, two call removals, no shared code changed.
- Visual: scenario `metallic_vehicle_paint_night` (Helsinki city centre, 22:30, `lamps_in_view: 3`).
  Its readiness counts chunk `street_lights` data, not post meshes, so it still passes.
  **Expected visual change:** warm light pools on the road and walls as before, but **no lamp
  posts / poles / lamp heads** standing at the pools. Posts visible = fail; pools gone = fail.

## Out of scope
- Deleting `_lamps_3d` and its task plumbing, or the GLB mesh code in `buildings_3d.gd`.
- Root-cause fix of the freeze (decided after the user's play test).
- Server street-light data, light pools, NPC/traffic behaviour.
