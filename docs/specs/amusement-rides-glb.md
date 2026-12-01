# Amusement rides from Grab3D kits

## Goal

Replace the remaining suitable amusement-ride visuals with actual Cozy Amusement Park GLBs in one phase, preserving mapped placement and the existing carousel GLB work.

## Files to change

- `godot/assets/props/`: Swing Ride Light GLB, Ferris Wheel GLB, required textures/imports, per-model provenance JSON and `SOURCES.md`; reuse `CC0-1.0.txt`.
- `godot/buildings_3d.gd`: cached ride surfaces, footprint fitting/orientation and `attractions()` routing through existing textured chunk batches.
- `godot/map_chunk.gd`: prepare ride resources on the main thread before chunk workers.
- `godot/i18n.gd`, `godot/startup.gd`: visible Finnish, English and German ride/source/CC0 credits.
- `tools/license_inventory.json`: cover all new shipped assets and provenance records.
- `godot/tests/amusement_rides_glb.gd`, `godot/tests/manifest.txt`: focused source, placement, lifecycle and control checks.
- `godot/tests/run_tests.gd`: replace obsolete procedural assertions for replaced rides and update cross-ride controls.
- `tools/visual_scenarios.json`, `godot/visual_test.gd`: named real-map GLB readiness and view checks for each replaced ride.
- This spec and audit reports/evidence remain local; never stage or force-add them.

## Behaviour / acceptance criteria

1. Use [Swing Ride](https://grab3d.com/models/city/swing-ride/) Light GLB (listed 18,532 triangles; W/D/H 7.54/7.74/7.80 m) for `swing_carousel`, and [Ferris Wheel](https://grab3d.com/models/city/ferris-wheel/) GLB (39,652 triangles; W/D/H 10.07/3.32/11.68 m) for `ferris_wheel`. Inspect actual imports and record measured bounds, materials, child transforms and selected source triangle counts; retain source textures, normals, UVs and tangents.
2. Apply a suitability gate to [Roller Coaster](https://grab3d.com/models/city/roller-coaster/) Light GLB (14,832 triangles; W/D/H 14/2.51/6.93 m): the listing describes an open modular section. Replace the current complete closed ride only if actual source inspection proves a complete continuous ride can be used without fabricated extensions or broken rail ends. Otherwise retain the corrected procedural coaster and record the mismatch in local evidence; do not ship unused assets or claim it replaced.
3. Centre each selected model's horizontal bounds on the existing closed loop's mean centre and base at local ground zero. Preserve proportions with uniform scale, retaining authored size when it fits and otherwise shrinking into a circle contained by the mapped polygon. Align the Ferris wheel's wide axis with the existing footprint's farthest-from-centre axis; keep deterministic orientation for round rides. Reject short, open or degenerate loops without malformed geometry.
4. Keep row schemas, server attraction generation/activities/clearance, map identity and 2D drawings intact. Route only selected ride kinds to GLBs. Preserve the concurrent VQA-022 carousel and existing playground GLBs, drop tower and any unsuitable coaster.
5. Reuse immutable cached source surfaces, kind-specific material keys and bounded chunk mesh uploads. Resource instantiation/merging must occur on the main thread before workers. Retain existing terrain grounding and normal/tangent adjustment, drawing layers and shadows. Mixed rows, duplicate target rows and chunk replacement/unload/reload must retain exactly the expected geometry/materials.
6. Record exact page/download URLs, retrieval date, unchanged GLB hashes, measured dimensions, counts and runtime transforms in provenance. Retain full CC0 text and source attribution; show Swing Ride/Ferris Wheel/Grab3D/CC0 credits in fi/en/de. Extend coverage only to assets actually selected.
7. Add `vqa_swing_ride_glb_day` and `vqa_ferris_wheel_glb_day` using the existing normally loaded mapped rows/paths from the corresponding VQA scenarios. Replace obsolete procedural support checks with final-GLB checks for all source triangles/materials, authoritative target row, ground contacts, active visible camera/layer, useful screen size and unobscured recognizable features. Retain normal scenario readiness checks; an empty procedural deck is not evidence. If coaster is replaced, add equivalent `vqa_roller_coaster_glb_day`; otherwise keep its existing closed-track control scenario.
8. Exclude a ride's own matching GLB geometry from self-occlusion checks, including exact duplicate mapped rows in overlapping chunks; surrounding drawn geometry must still be checked. Readiness work must remain bounded/cached and must not broadly ignore every prop or building.
9. Run focused geometry/lifecycle/source checks and relevant licence/manifest checks once for the phase, plus existing carousel/playground and retained-ride controls. Render each changed ride with its passing named scenario, inspect the screenshot and isolated multi-angle views, and inspect localized credits. Roof/chains/chairs and wheel/rims/spokes/gondolas/A-frames/platform must remain recognizable, connected and grounded without unintended clipping or missing faces.
10. Preserve unrelated shared-tree edits. Ship this cohesive phase after tester PASS; keep all audit specs/reports/screenshots/comparisons local as the user requested.

## Tests to add

- `godot/tests/amusement_rides_glb.gd::test_rides_use_kit_geometry`: actual selected triangles, materials and surface attributes survive production; procedural substitutes or dropped model parts fail.
- `godot/tests/amusement_rides_glb.gd::test_rides_fit_and_ground`: translated/rotated/small/invalid footprints, uniform fit, orientation and flat/sloped DEM contacts; overflow, distortion or floating bases fail.
- `godot/tests/amusement_rides_glb.gd::test_rides_mixed_chunk_lifecycle`: mixed models and repeated rows through build/replace/unload/reload retain counts, textures, layers and shadows; lost/overwritten/duplicated output fails.
- `godot/tests/amusement_rides_glb.gd::test_rides_source_and_controls`: hashes/provenance/licence/fi-en-de displayed credits plus retained carousel, playground, drop-tower and unsuitable-coaster controls; source drift or unrelated visual changes fail.
- Named scenarios above: wrong mapped rows, absent source surfaces, hidden/offscreen features or failed ground contacts prevent capture.

## Out of scope

Ride animation/passenger motion, simulation/physics changes, arbitrary coaster reconstruction, camping/street props, vehicle variety, loader redesign and broad performance benchmarking.
