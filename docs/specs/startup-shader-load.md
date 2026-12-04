# Startup shader load

## Goal
Make sure the 12 `.gdshader` files compile before the first 3D frame of play, not
lazily on first draw, and leave the engine's shader and pipeline caches on.

## Findings
- Settings: `godot/project.godot:47-53` sets no `rendering/shader_compiler/*` keys, so the
  Godot 4.7 defaults apply. The shader cache (`shader_cache/enabled`) and the Vulkan pipeline
  cache are on, and ubershaders (4.4+) hide pipeline-variant stalls. Nothing turns these off.
- Nothing warms shaders up. No precompile step exists (grep for warm/precompile found none).
- Load points. All of them compile lazily the first time a mesh using them is drawn:
  - `godot/buildings_3d.gd:2558-2561` `_shared`: static materials for ground, road, car and
    character, plus `building_snow` (via `_make_material`). They are built when the script
    loads, which happens with `main.tscn` (`godot/startup.gd:114`), but they compile on first draw.
  - `buildings_3d.gd:92`: the roof is a runtime `Shader` copy of `building_snow`. It is a new
    shader, so it has no cache hit across code edits.
  - `buildings_3d.gd:124` sky_clouds, `:962` smoke, `:1178` cozy_car, `main.gd:358` picture.
  - `precipitation_3d.gd:113`: `load("res://precip_%s.gdshader")`. It is first drawn when
    rain or snow starts, which is a stall in the middle of play.
- The menu (`startup.gd`) sits idle before `main.tscn` is instantiated. That idle time is free
  for a warm-up.
- Not measured. Only an RD-capable renderer gives a meaningful number, so headless timing
  does not count. The tester measures with the startup run below.

## Measurements (native Windows Godot 4.7.2, Vulkan Forward+, RTX 5060)
- `godot/tests/shader_warmup.gd` (the warm-up drawn in a rendering run): script time from `warm_up`
  to the end of the shader coverage check 565 ms on the first run, 183-193 ms on later runs
  (shader cache warm). The first drawn frame of the warm-up viewport takes 21-23 ms with a warm
  cache (frames: 0.08, 21-23, 4 ms). This is the cost the warm-up moves from play into the menu.
- Menu run (startup.tscn): the warm-up SubViewport exists at frames 0 and 1 and is gone by
  frame 33. The menu screenshot shows no artefact.
- Regression: planet_sky passes (failures=0). road_snow_render fails the same 3-4 pixel checks on
  HEAD and with the change (pre-existing: renders the ground colour under the road).
- Play path (throwaway script: menu idle ~3.5 s with or without the warm-up, then `main.tscn` as
  `startup.gd` Play does, against a real Oulu server; 4 runs per weather, ms):
  - Clear, first frame with sim state: no warm-up 206, 202; warm-up 151, 118 (mean 204 -> 134, 34% faster; criterion 3 met).
    Worst frame in the next 20 s: 143, 132 -> 99, 126. Frames over 50 ms: 2 each run, both modes.
  - Rain from the first frame: no warm-up 161, 138; warm-up 110, 158 (mean 149 -> 134, 10%; criterion 3 not met here).
    Worst frame 136, 122 -> 100, 105; frames over 50 ms: 2 each run, both modes.
  - Criterion 4 is NOT met: two frames of 67-126 ms remain with the warm-up (chunk build, not shaders).
    Rain was on from the first frame, not started mid-play; the rain shader no longer compiles there.
- Rain scenario screenshot (godot-shot, rain, Oulu): renders correctly.
- Regression: planet_sky passes. road_snow_render fails the same pixel checks on a clean HEAD worktree: it
  draws the removed 2D renderer (612e825a), so every pixel is the ground colour. Pre-existing; not fixed.

## Files to change
- `godot/shader_warmup.gd` (new, about 40 lines): `static func warm_up(parent: Node) -> SubViewport`.
  It builds a 16x16 SubViewport (`UPDATE_ONCE`), with a camera, a directional light with
  shadows, and one small QuadMesh per material from `Buildings3D._shared`. It also adds the
  roof material, sky_clouds as the sky, smoke, cozy_car, picture and precip rain/snow.
  It frees itself after 2 drawn frames.
- `godot/startup.gd` `_ready`: call `ShaderWarmup.warm_up(self)` once, after the shell is
  built. Skip it under `--headless`.
- `godot/buildings_3d.gd`: expose the roof material as a static (e.g. `static func roof_material()`)
  so the warm-up uses the same instance. Do not create a second copy.

## Behaviour / acceptance criteria
1. On a normal launch, every shader listed above is drawn once while the menu is visible, before Play.
2. The warm-up viewport is gone (freed) within 1 s of the menu appearing. The menu stays
   responsive and shows no visible flash.
3. In the startup run, the first 3D frame after Play is at least 30% faster than on HEAD, or
   under 50 ms.
4. When rain or snow first starts, no frame takes over 50 ms (the drive bench logs any frame
   over 50 ms, see commit 0967a7a2).
5. With `--headless`, no warm-up runs.

## Tests to add
- `godot/tests/shader_warmup.gd`, `test_warmup_covers_every_shader`. It calls `warm_up` on a
  test node and collects every `ShaderMaterial.shader.resource_path` (and the roof copy). It
  asserts that the set covers all `res://*.gdshader` except `smoke`, if smoke is unused, and that
  the node frees itself after frames. Without the fix, the script does not exist and the
  coverage check fails, so a newly added shader that is not warmed fails here.

## Minimum test plan
- Changed behaviour: `godot/tests/shader_warmup.gd`. One startup run with native Windows Godot
  (`make run`, or `godot-shot` with `--screenshot-drive 5`). Compare the first-3D-frame time
  and the frames over 50 ms in the log against HEAD.
- Regression guard: `godot/tests/road_snow_render.gd` and `godot/tests/planet_sky.gd`. Both use
  the shared materials and the sky shader.
- Visual: run the menu once with `XDG_DATA_HOME=$(mktemp -d)` and take a screenshot. It must
  show no warm-up artefact. Do one named driving scenario from `tools/visual_scenarios.json`
  (a rain one, if one exists) to confirm the materials still render.
- No full suite. The change is 3 files and local to startup.

## Out of scope
- Changing the cache or ubershader settings (the defaults are already right).
- Shipping a prebuilt pipeline cache.
- The chunk_buildings_build stalls (CPU mesh building, not shaders).
