# Street fixtures from Grab3D kits

## Goal

Replace the remaining suitable VQA-027 bicycle-rack and VQA-028 picnic-table visuals with actual kit GLBs in one phase, preserving existing mapped placement and use.

## Files to change

- `godot/assets/props/`: selected Bike Rack/Picnic Table GLBs, import/texture sidecars, provenance JSON and `SOURCES.md`; reuse `CC0-1.0.txt`.
- `godot/buildings_3d.gd`: cached source surfaces, uniform envelope fitting and selected `props()` routing; remove superseded procedural branches.
- `godot/map_chunk.gd`: prepare selected source resources on the main thread before workers; retain 2D drawings.
- `godot/i18n.gd`, `godot/startup.gd`, `tools/license_inventory.json`: visible fi/en/de credits and full selected-asset coverage.
- `godot/tests/street_fixtures_glb.gd`, `godot/tests/manifest.txt`, `godot/tests/run_tests.gd`: focused checks and replacement of obsolete procedural assertions/cross-prop controls.
- `tools/visual_scenarios.json`, `godot/visual_test.gd`: named real-map scenarios with final-GLB readiness checks.
- This spec and audit reports/screenshots/comparisons remain local; never stage or force-add them.

## Behaviour / acceptance criteria

1. Use unchanged [Picnic Table](https://grab3d.com/models/furniture/picnic-table/) GLB from Cozy Playground & Gym, listed at 5,544 triangles and W/D/H 1.80/1.62/0.76 m. Exact download: `https://grab3d.com/dl/picnic-table/picnic-table.glb`. Inspect actual source transforms/materials and retain its tabletop, benches, A-frame legs, braces and parasol hole.
2. Inspect [Bike Rack](https://grab3d.com/models/city/bike-rack/) GLB from Urban Street, listed at 13,092 triangles and W/D/H 2.60/0.74/0.80 m. Exact download: `https://grab3d.com/dl/bike-rack/bike-rack.glb`. Its listing has three U hoops; the existing simulation and 2D drawing use four slots at local X=-1.2,-0.4,0.4,1.2 m. Replace it only if actual authored source geometry can accommodate all four existing bicycle positions without rail/body clipping or fabricated hoop geometry. Reusing separate authored hoop submeshes is permitted if available; document every selection/repetition. Otherwise retain the corrected procedural rack, record the mismatch locally and ship no unused rack asset.
3. Centre selected horizontal bounds on the existing row, put authored ground contacts at local Y=0 and align the table's long axis/rack row with local +X before row heading. Preserve proportions with uniform scale, including every selected foot/anchor/rail. Fit the picnic table inside 1.8×1.5×0.75 m and any selected rack inside 3.0×0.6×0.8 m. Record measured bounds, scale, rotation and source/selected triangle counts.
4. Keep scenery row schemas, OSM identities, path alignment, Python generation, activity reservations, cycling rack slots/claims/arrival headings, collisions, 2D rendering and traffic behavior intact. Read applicable cyclist/parking policies in `docs/finnish-npc-traffic-law.md`; do not move traffic decisions to the client. A rack whose parked bikes visibly miss the hoops is unsuitable.
5. Reuse immutable cached source surfaces with distinct model/material keys and existing bounded chunk uploads. Instantiate/merge only before worker builds. Preserve original materials/textures, child transforms, UVs, normals and tangents, DEM grounding and slope adjustment, layers and shadows. Mixed/repeated fixtures and existing playground/camping/ride models must retain geometry and materials through build/replacement/unload/reload.
6. Record exact source/download URLs, retrieval date, unchanged GLB hash, measured bounds/counts, source-node selections and runtime transforms. Archive original Grab3D `manifest.json` and `LICENSE.txt` from `https://grab3d.com/dl/<slug>/`, reuse full CC0 legal text and show all selected sources/Grab3D/CC0 in Finnish, English and German credits. Cover only shipped assets in inventory.
7. Add `vqa_picnic_table_glb_day` using the authoritative existing Oulu table row from `vqa_picnic_table_geometry_day` (OSM node10053759118). If rack is selected, add `vqa_bicycle_rack_glb_day` using the normally loaded row from `vqa_bicycle_parking_rack_day` (OSM node12866515228). Retain exact source position/heading evidence and normal scenario readiness; introduce no synthetic map fixture.
8. Named checks require every selected source triangle/material in final visible batches, authoritative mapped row/heading, envelope fit, ground contacts, active 3D camera/layer and useful unobscured screen coverage. Probe tabletop/benches/legs/knee space and rack openings/top rails/anchors. Replace obsolete procedural-deck checks; an empty deck cannot pass. Exclude only the target's own exact GLB geometry, including duplicate mapped rows, from surrounding-geometry occlusion checks; keep work bounded/cached.
9. Run focused source/placement/lifecycle checks once for the phase, existing GLB controls and retained-rack control if unsuitable, relevant scenery/cyclist/activity tests plus licence/manifest checks. Render and inspect each passing named screenshot, isolated multi-angle fixture views and fi/en/de credits. Selected rack evidence must also show bicycles at all four existing parking positions; this may be an isolated render using production placement values. Reject missing faces, floating feet, blocked openings or unintended clipping.
10. Preserve concurrent amusement/camping changes and unrelated shared-tree edits. Ship the cohesive phase only after tester PASS; keep all audit specs/reports/screenshots/comparisons local.

## Tests to add

- `godot/tests/street_fixtures_glb.gd::test_fixtures_use_source_geometry`: selected source parts/material attributes survive production; cuboids, missing benches/hoops or wrong triangle selection fail.
- `godot/tests/street_fixtures_glb.gd::test_fixture_fit_heading_and_contacts`: translated/rotated rows, uniform fit, flat/sloped DEM contacts and open usable geometry; overflow, distortion, floating feet or incompatible rack slots fail.
- `godot/tests/street_fixtures_glb.gd::test_fixture_mixed_chunk_lifecycle`: mixed/repeated fixtures with existing GLBs keep exact counts/materials/layers/shadows after rebuild/replace/unload/reload; dropped, overwritten or duplicated output fails.
- `godot/tests/street_fixtures_glb.gd::test_fixture_source_credits_and_controls`: source hashes/provenance/CC0/inventory/displayed fi-en-de credits and retained live/static controls; drift or unrelated changes fail.
- Run relevant existing `tests/test_scenery_and_buildings.py`, `tests/test_cyclists.py`, `tests/test_activities.py`, `tests/test_license_inventory.py` and `tests/test_godot_manifest.py` checks; existing server placement/parking/activity behavior must pass unchanged.

## Out of scope

Cycling/parking logic, capacity changes, NPC interactions, animation, new furniture variants, biergarten table replacement, map reconstruction, loader redesign and broad performance benchmarking.
