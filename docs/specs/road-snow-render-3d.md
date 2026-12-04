# Rewrite road_snow_render for the 3D road path

## Goal
`godot/tests/road_snow_render.gd` fails on HEAD because it reads pixels from the 2D map renderer that commit 612e825a removed. Rewrite it to check the 3D road path, with the same intent: dry road, snowy road and snowy bridge look different, markings stay visible on snow, footways keep no snow, and ploughing, reaccumulation and melting all show.

## Findings
- The old test (`godot/tests/road_snow_render.gd:23-50`) puts a `MapLayer` on the root canvas at 10x scale and samples `root.get_texture()` pixels for dry road grey, snow `Color8(230,236,240)`, the bridge, the yellow centre line, the footway, the ploughed segment, the area past the plough blade, reaccumulation at 0.5 and melt. 612e825a ("Remove legacy 2D and 2.5D world renderers") deleted the Camera2D/2D world composite, so the canvas no longer draws roads and every sample comes back as ground colour.
- `test_plough_mask_is_feathered_corridor` (lines 54-72) already checks the 3D path and is still valid.
- Current 3D path:
  - `map_chunk.gd:834 _road_snow_3d` paints an R8 mask, one texel per metre (chunk cover, ploughed capsules with feathered edges), and `_upload_snow_mask` (`:892`) writes it to `snow_cells` and `cell_map`.
  - `road.gdshader:121-124`: `snow = mask.r * UV2.y`, then `ALBEDO = mix(albedo, snow_color, snow)`.
  - `buildings_3d.gd:2889` gives road strips `UV2.y = 1` when drivable. Bridge deck pieces get `Vector2(0,1)` (`:4215`). Centre-line ribbons (`:2903`) keep the default `UV2 = 0`, so markings never take snow.
- So the visible result is fully decided by the mesh UV2.y values and the mask values. The shader mix is one line.

## Decision: structural check, headless
Pixel reads would need a display plus a Forward+ SubViewport, camera and lighting, and the results would be fragile. The honest small check is structural: assert the inputs that the shader mixes. The pixel look is covered once by inspecting the existing snow scenario. The test then runs `--headless`, so remove the "needs a display" header.

## Files to change
- `godot/tests/road_snow_render.gd`: rewrite only. Same chunk dict as today. No production code changes.

## Behaviour / acceptance criteria
1. Mesh structure: pass the test chunk's ground dict through `B3.build(...)` (`buildings_3d.gd:2324`) and read `road_uv2` per triangle. Triangles on the drivable road and the layer-1 bridge deck have `UV2.y == 1`. Centre-line ribbon triangles (the vertex colour is the `center` colour 255,200,0) have `UV2.y == 0`. Footway (`drivable:false`) triangles have `UV2.y == 0`.
2. The dry mask: with `set_road_snow(0, [], false)` the `snow_cells` texel at road centre is 0, or the parameter is unset.
3. The snowy mask: `set_road_snow(3.0, [], true)` makes the texel at road centre and at the bridge > 0.99.
4. The ploughed mask: `set_road_snow(3.0, [[0,0,10,0,3.0]], true)` makes the texel at (5,0) 0. The texel 3 m off the lane and the one at (25,0) stay > 0.99.
5. Reaccumulation: depth 4.5 with the same plough path makes the (5,0) texel 0.5 ± 0.06.
6. Melt: `set_road_snow(0, [], false)` brings the road-centre texel back to 0.
7. `test_plough_mask_is_feathered_corridor` is kept unchanged.
8. The test prints `SNOW_VISUAL failures=0` and exits 0 under `--headless`.
- Read mask texels the way line 64 already does (`low` offset into `snow_cells.get_image()`). Attach a `ShaderMaterial` road mesh with the `snow_cells` meta, as the current test does.

## Tests to add
- `godot/tests/road_snow_render.gd`, rewritten. On HEAD the old pixel asserts fail.
- Without the fix, the new asserts catch these regressions:
  - markings given drivable UV2 (crit 1) would be buried by snow;
  - a bridge deck with no `Vector2(0,1)` would stay dry;
  - a broken mask cover, plough or reaccumulation (crit 3-6).

## Minimum test plan
- Changed behaviour:
  `XDG_DATA_HOME=$(mktemp -d) /home/ubuntu/tools/godot/Godot_v4.7.2-stable_linux.x86_64 --headless --path godot --script res://tests/road_snow_render.gd --audio-driver Dummy`
  This must exit 0.
- Regression guard: the run_tests.gd `test_road_snow_invalidation` (godot/tests/run_tests.gd:1803), via the Godot suite runner, filtered to it if the runner supports filtering.
- Visual evidence: none required. Only test code changes and rendering is untouched. If the tester wants to check the look, use the scenario `terrain_oulu_curve_snow` (snowy road, plough clipping) with its readiness checks passed.
- No full suite: one test file, no shared code.

## Out of scope
- Any shader, mesh or mask behaviour change.
- A pixel-reading 3D harness.
- A new visual scenario.
