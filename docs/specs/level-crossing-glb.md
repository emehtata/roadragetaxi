# Level-crossing kit GLBs

## Goal

Replace suitable VQA-020 crossing visuals with actual Grab3D signal/gate GLBs, preserving the mapped approach orientation and authoritative traffic behavior.

## Files to change

- `godot/assets/props/`: selected GLBs, import/texture sidecars, measured provenance JSON, original source manifests/notices and `SOURCES.md`; reuse `CC0-1.0.txt`.
- `godot/buildings_3d.gd`: cached source surfaces, paired crossing placement and GLB routing for selected crossing kinds.
- `godot/map_chunk.gd`: prepare selected resources on the main thread before workers; retain scenery row conversion and 2D rendering.
- `godot/i18n.gd`, `godot/startup.gd`, `tools/license_inventory.json`: displayed fi/en/de source/CC0 credits and coverage of selected shipped assets.
- `godot/tests/level_crossing_glb.gd`, `godot/tests/manifest.txt`, `godot/tests/run_tests.gd`: focused model/placement/lifecycle checks and obsolete procedural assertion updates.
- `godot/visual_test.gd`, `tools/visual_scenarios.json`: named real-map final-GLB readiness checks and approach views.
- This spec and audit reports/screenshots/comparisons remain local; never stage or force-add them.

## Behaviour / acceptance criteria

1. Inspect unchanged [Railway Crossing Signal](https://grab3d.com/models/city/railway-crossing-signal/) GLB from `https://grab3d.com/dl/railway-crossing-signal/railway-crossing-signal.glb`: listed 9,898 triangles, W/D/H 1.40/0.832/3.845 m. Actual source has `body`, `lens_left` and `lens_right` mesh children with three materials; retain their authored transforms and document measured bounds/counts.
2. Inspect unchanged [Level Crossing Gate](https://grab3d.com/models/city/level-crossing-gate/) GLB from `https://grab3d.com/dl/level-crossing-gate/level-crossing-gate.glb`: listed 6,308 triangles, W/D/H 7.048/0.98/2.245 m. Source has separate `body`, `boom` and `warning_lens` children, with boom pivot near the drive housing; preserve that part identity/pivot in cached source data and document its neutral pose.
3. Apply a suitability gate per kind. Use the real GLB only if uniform scaling/orientation can preserve two grounded posts at the current road-relative offsets, clear approach-facing crossbucks, and gate booms reaching inward across the existing half-road coverage without overlapping drive/rest posts or obstructing the opposite pair. Do not distort axes, fabricate missing boom parts or shrink the warning sign beyond useful readability. Retain the corrected procedural kind and record the precise mismatch locally if the source cannot fit; ship no unused model.
4. For `level_crossing`, preserve each post at `at ± across*4 m`, with both crossbuck broad faces readable from their road approach. For `level_crossing_barrier`, preserve paired housing positions and opposing inward lowered booms (existing reach 3.8 m, base near 0.85 m); record any fit tolerance and source support contacts. Align using the scenery row road angle before DEM grounding; preserve proportions, original textures, UVs, normals and tangents.
5. Current crossing rows are static decorative GAP_KINDS: no warning phase, bell state or boom animation is carried by the protocol. Preserve that behavior; unlit lenses must not remain emissive or flash merely because the source material glows. Do not infer trains or invent client-side control state. If an authoritative state path is found during implementation, retain its existing phase/pivot mapping and test it before selecting a model; otherwise animation/state additions stay out of scope.
6. Keep row schemas, OSM classification, 2D visuals, server collision/traffic decisions and surface-map-level filtering unchanged. Follow `docs/finnish-npc-traffic-law.md` §11 requirements: a rendered warning device does not implement train priority or permission to cross. Do not treat grade-separated rail/road intersections as level crossings.
7. Reuse immutable source caches and kind-specific material keys with main-thread preparation, bounded mesh upload, existing drawing layers/shadows and DEM normal/tangent adjustment. Both crossing models, repeated rows and mixed props must retain expected source geometry/materials across chunk build, replace, unload and reload without shared material mutation.
8. Archive exact source/page/download URLs, date, unchanged GLB hashes, measured bounds/counts, rotations/scales and any unlit-material adaptation. Retain full CC0 text and source `manifest.json`/`LICENSE.txt`; show selected model/Grab3D/CC0 credits in Finnish, English and German.
9. Add `vqa_crossing_signal_glb_day` from the authoritative mapped row in `vqa_crossbuck_orientation_day` (Oulu node1018789030, row428628.3/7210670.8, angle2.62), plus a real normally loaded barrier row for `vqa_crossing_gate_glb_day`. Reuse map evidence or find a mapped barrier crossing; no synthetic fixture. Keep a named procedural control if a model is rejected.
10. Readiness must match exact final source triangles/materials, mapped row/heading and paired placement, ground contacts, active visible camera/layer, useful unobscured crossbuck/boom/housing coverage and unlit lenses. Check both approach directions and full boom/rest-post fit; surrounding geometry remains an occluder while only exact target geometry is excluded. Cache/bound checks. A missing procedural deck is not evidence.
11. Run focused source/placement/lifecycle checks, retained prop/ride controls and licence/manifest checks once for the phase. Render each changed kind with its passing named scenario, inspect screenshots and isolated multi-angle views, and inspect fi/en/de credits. Reject missing faces, edge-on crosses, floating posts, boom/rest collisions or false active warnings. Run the traffic-law reviewer for the final diff before completion.

## Tests to add

- `godot/tests/level_crossing_glb.gd::test_crossings_use_selected_source`: production retains selected triangles/material attributes/part identity; cuboids, omitted parts, wrong source or unintended emissive lenses fail.
- `godot/tests/level_crossing_glb.gd::test_crossing_approaches_and_fit`: translated/rotated rows, opposite approach normals, paired offsets, uniform scale, boom/rest contacts and flat/sloped DEM grounding; mirrored/overflowing/floating geometry fails.
- `godot/tests/level_crossing_glb.gd::test_crossing_chunk_lifecycle_and_controls`: repeated/mixed rows, replacement/unload/reload, layer/shadow/material isolation, unchanged 2D/map row/state semantics and retained-kind controls; lost parts or behavior drift fails.
- `godot/tests/level_crossing_glb.gd::test_crossing_provenance_and_credits`: hashes/manifests/CC0/inventory/displayed fi/en/de credits; incomplete attribution or source drift fails.
- Named scenarios above: wrong mapped row, absent GLB surfaces, obscured/edge-on crossbucks, failed base/boom contacts or active source emission prevents capture.

## Out of scope

Train-warning simulation, new protocol/control fields, boom/bell animation, NPC rail rules, collision changes, arbitrary road-width reconstruction, 2D redesign and broad performance benchmarking.
