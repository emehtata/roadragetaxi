# Train bridge height continuity

## Goal
Remove the abrupt train rise at the Oulu rail bridge in F12 screenshot
`screenshot_1796579862984999936`, keeping the coach on the visible track surface.

## Files to change
- `godot/map_chunk.gd`: prepare connected rail approach profiles before clipping; pass them to mesh building and height lookup.
- `godot/buildings_3d.gd`: share the rail height profile between rails, ballast/deck geometry and train support sampling.
- `godot/map_layer.gd`: sample the appropriate rail profile across ground/bridge boundaries and chunk seams.
- `godot/tests/run_tests.gd`: focused rail continuity, connectivity and mesh-height regressions.
- `godot/visual_test.gd`, `tools/visual_scenarios.json`: add a named real-map bridge scenario with a deterministic train render fixture if needed.
- `src/theroadragetrip/static_world.py`, `src/theroadragetrip/map_chunks.py`: prepare and stream render-only bridge endpoints from the complete elevated track graph, including endpoints near chunk borders.
- `godot/tests/rail_bridge_continuity.gd`, `tests/test_train_bridge_height_continuity.py`: run the focused client geometry/support regressions through pytest.

## Behaviour / acceptance criteria
1. Use the real reported junction near `(428693.686, 7212406.966)` EPSG:3067; the taxi/camera reference is `(428676.777, 7212402.664)`.
2. Train support height is continuous while crossing from the mapped ground track onto the elevated span. Samples 0.1 m either side of the join differ by at most 0.05 m on flat ground.
3. The approach rises smoothly to the existing 6 m bridge height. The train, rails and ballast/deck use the same height profile; no rail sinks inside a flat slab or coach crosses a vertical wall.
4. Approach endpoints come only from connected track geometry. Adding an unrelated long ground rail cannot change any existing approach height. A shared node inside a chain of elevated ways does not create a false ramp.
5. Prepared profiles retain the full source line information needed before chunk clipping. The same rail position has the same height whichever neighbouring chunk arrives first, including across chunk boundaries.
6. Ground rails outside an approach retain their existing height; DEM height, ferries and road bridge profiles retain their existing behavior.
7. Keep train routing, timetables and rail priority on the Python server unchanged. Preserve separation between roads under rail bridges and level crossings, as required by `docs/finnish-npc-traffic-law.md`.
8. A named visual scenario at this real junction passes readiness, shows a coach straddling the join with useful projected size, and captures at least two positions across the transition. Inspect the screenshots for continuous support and acceptable coach pitch; record the scenario result paths.
9. Preserve bounded frame work and unrelated shared-tree edits. A headless suite pass alone does not satisfy visual verification.

## Tests to add
- `godot/tests/run_tests.gd`, `test_rail_bridge_height_continuity`: sample the production MapLayer path before/at/after the ground-to-bridge join; fails with the binary deck height step.
- `godot/tests/run_tests.gd`, `test_rail_bridge_profile_connectivity`: elevated chain plus joined ground rail and unrelated long line; fails if an arbitrary far endpoint changes the ramp.
- `godot/tests/run_tests.gd`, `test_rail_bridge_chunk_seam`: adjacent chunks and reversed arrival order; fails if clipping or missing approach metadata changes height.
- `godot/tests/run_tests.gd`, `test_rail_bridge_mesh_support`: compare emitted rail/deck geometry against support samples at intermediate approach points; fails if only endpoint heights or a flat slab remain.
- `tools/visual_scenarios.json`, `train_bridge_oulu_approach`: readiness requires loaded real bridge geometry and visible coach positions on both sides of the reported join.

## Out of scope
Train route graph changes, new elevation data, timetable changes, road traffic decisions, walking animation and unrelated shutdown/performance diagnostics.

## Implementation verification
- Targeted pytest command: `.venv/bin/python -m pytest -q -n auto tests/test_train_bridge_height_continuity.py tests/test_map_chunks.py tests/test_railways_and_railings.py`.
- Named native Windows/Vulkan scenario `train_bridge_oulu_approach` passed readiness with two coach positions; both screenshots were inspected in `visual-test-results/train_bridge_oulu_approach/2026-06-20T1300_20261206-210142_10000a5c-dirty/`.
- Captured pitch was 0.0354 and 0.1681 rad at projected lengths 218.7 and 221.0 px. The run used the existing local Oulu PBF extract; its `scenario.json` records that machine-specific override.
- After capture the client logged the existing shutdown timeout fallback for a chunk worker; it exited and the visual runner stopped its server.
