# Tall residential lower storeys flicker brown/grey (coplanar walls)

## Goal
Stop z-fighting on lower storeys of tall Oulu apartment blocks (screenshot_1796335624236000000,
taxi 427453, 7215462, heading 0.59, day). Likely cause: an OSM `building=*` outline and its
`building:part` volumes are both drawn by `buildings_3d._building` (walls at lines ~2702-2723),
so outline and part walls share a plane up to the lower height, each with its own palette colour
(brown vs grey), and fight in depth. Step 1 confirms this against the cached Oulu data before any fix.

## Files to change
- `src/theroadragetrip/static_world.py`: next to `inherit_part_colours`, add
  `drop_outlines_with_parts(buildings) -> int`. It removes (or flags `has_parts = True` so the
  style row skips it) every outline that contains at least one `building:part` centroid. This
  follows OSM Simple 3D Buildings: an outline with parts is not rendered.
- `src/theroadragetrip/map_chunks.py` (`ChunkIndex`, where the 3D style rows are built): call it
  after `inherit_part_colours`. Collision, `world.buildings` and the 2D map keep the outline. Only the
  `buildings`/`building_styles` rows are dropped; `shop_hours` (index -1: no drawn row), flagpole and
  holiday-yard rows are kept.
- If step 1 shows a different cause instead (e.g. two parts with identical footprints, or a
  duplicate way), fix that at the same server-side filter. Never fix it with a Godot depth bias.
- `tools/visual_scenarios.json`: add `oulu_tall_residential_parts` at the screenshot pose
  (city Oulu, 427453, 7215462, heading 0.59, 15:39, layer 0). Readiness: the block's chunk is
  built and at least one building with a part is in view.

## Behaviour / acceptance criteria
1. Step 1 (diagnosis): a short script or test lists the buildings within 150 m of the pose
   whose wall segments are collinear and overlapping with another building's walls, and records
   their tags in the commit message. Do not put OSM ids in files.
2. An outline that contains `building:part`s produces no 3D wall or roof quads. Its parts still
   draw at their own height and colour.
3. An outline without parts draws exactly as before (same count in `stats.buildings`).
4. Collision against the outline is unchanged (`taxi.check_building_collision`).
5. `inherit_part_colours` still colours parts from a colour-named outline. Run it before the drop.
6. The scenario `oulu_tall_residential_parts` passes its readiness checks on Forward+/Vulkan
   (native Windows Godot via `godot-shot`). The screenshot is inspected and shows one uniform
   wall colour per part on the lower storeys. The scenario takes a second shot 0.5 s later with the chase
   camera orbited 12 degrees (`second_shot_s`, `second_shot_orbit_deg`; `screenshot_2.png`); the lower
   storeys must keep one colour across the change (z-fighting is stable in a fixed view). Follow docs/visual-testing.md.

## Tests to add
- `tests/test_building_parts.py::test_outline_with_parts_not_drawn`: a 20x20 m outline (grey,
  12 m) contains a 20x10 m `building:part` (brown, 30 m). The style rows contain only the part.
  This fails on the old code, which emits both rows.
- `tests/test_building_parts.py::test_outline_without_parts_kept`: a lone outline is still emitted.
- `tests/test_building_parts.py::test_part_colour_still_inherited`: a colour-named outline with
  a part still gives that part its `colour_name` after the drop.
- Run the full pytest suite and the Godot tests (`XDG_DATA_HOME=$(mktemp -d)`). Every test must pass.

## Out of scope
- Roof-shape or `min_height`/`building:min_level` support for parts.
- Window/door shader changes in building_snow.gdshader.
- The 2D/2.5D renderers (removed in 612e825a).

## Step 1 finding (confirmed against the cached Oulu map)
Within 150 m of the pose, one `building=apartments` outline (about 2650 m2) contains the centroids of two
`building:part=yes` ways (`height=16`, `building:levels=4`, about 1900 m2; and `height=30`, `building:levels=8`,
about 750 m2). Their footprints share 259 m and 107 m of edge with the outline's walls (same plane), the
outline having its own default height and palette colour. Cause confirmed: outline and parts both drawn.
Fix: `static_world.drop_outlines_with_parts` flags the outline `has_parts`; `map_chunks.ChunkIndex` (where
the style rows are built, after `inherit_part_colours`) skips only the flagged outline's `buildings` and
`building_styles` rows. `world_loader` is untouched:
collision and `world.buildings` keep the outline.
The motion check is the scenario's second shot (`screenshot_2.png`): 0.5 s later, camera orbited 12 degrees
(`second_shot_s`, `second_shot_orbit_deg`, handled in `godot/visual_test.gd`). Both shots show the lower
storeys of the tall block in one grey colour with no brown patches.
