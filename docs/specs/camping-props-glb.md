# Camping props from kit GLBs

## Goal

Replace the static campsite car/caravan combination, standalone caravan, camper van and tent cuboids with fitting GLB models in one camping phase.

## Files to change

- `godot/assets/props/`: Travel Trailer, Station Wagon and A-Frame Tent GLBs, import/texture sidecars, exact provenance JSON and `SOURCES.md`; reuse `CC0-1.0.txt`.
- `godot/assets/vehicles/SOURCES.md`: record measured reuse of the existing `camper_van.glb` if needed; retain the current source/licence record.
- `godot/buildings_3d.gd`: cached model surfaces, static combination composition, uniform envelope fitting and `props()` routing.
- `godot/map_chunk.gd`: prepare required model resources before worker builds; retain row conversion and 2D drawing.
- `godot/i18n.gd`, `godot/startup.gd`, `tools/license_inventory.json`: displayed fi/en/de source/CC0 credits and complete asset coverage.
- `godot/tests/camping_props_glb.gd`, `godot/tests/manifest.txt`, `godot/tests/run_tests.gd`: focused checks and replacement of obsolete procedural assertions/cross-prop hashes.
- `tools/visual_scenarios.json`, `godot/visual_test.gd`: named real-map GLB readiness checks for each changed prop.
- This spec and audit reports/screenshots/comparisons remain local; never stage or force-add them.

## Behaviour / acceptance criteria

1. Use unchanged [Travel Trailer](https://grab3d.com/models/vehicles/travel-trailer/) GLB, 19,387 listed triangles, W/D/H 2.346/6.138/2.64 m, for the combination and standalone caravan. Exact download: `https://grab3d.com/dl/travel-trailer/travel-trailer.glb`.
2. Use unchanged Cozy Cars [Station Wagon](https://grab3d.com/models/vehicles/station-wagon/) GLB, 19,308 listed triangles, W/D/H 1.896/4.664/1.647 m, as the tow car. Exact download: `https://grab3d.com/dl/station-wagon/station-wagon.glb`. Use the existing `res://assets/vehicles/camper_van.glb` for static camper rows after inspecting its actual geometry/fit; do not replace driven models.
3. Use unchanged [A-Frame Tent](https://grab3d.com/models/props/a-frame-tent/) GLB, 14,428 listed triangles, W/D/H 3.113/3.873/1.19 m, retaining authored folded doors, poles, interior and guylines. Exact download: `https://grab3d.com/dl/a-frame-tent/a-frame-tent.glb`.
4. Inspect actual imports and retain every selected source triangle, child transform, original material/texture, UV, normal and tangent. Centre horizontal bounds at each existing row and base ground contacts at local Y=0. Align the combination/caravan/camper front and tent entrance with local +X before row heading.
5. Place the towing car ahead of the trailer with visible body separation and the authored drawbar/coupler reaching its rear towing point. Apply one common uniform scale to the composed pair so its complete X/Z bounds fit 9.4×2.5 m and height stays at most 2.5 m; wheels stay round. A small towball/connector is permitted only where necessary to join the authored coupler to the car, with measured contacts and no floating gap or body intersection.
6. Uniformly fit standalone caravan inside its existing 6.2×2.5 m camping envelope and 2.5 m height, tent including all guylines inside the server's 3.2×2.4 m envelope and at most 1.3 m height. Static camper uses its positive row-carried length, 2.5 m campsite width and 2.9 m height as limits; retain rejection of missing/nonpositive length. Record measured bounds, rotations/scales and contact points for every prop.
7. Keep campsite server generation/clearances, scenery row schemas, map identity, 2D visuals, activities, traffic/driven vehicle behavior and collision data intact. Replace only the four static camping kinds and preserve concurrent carousel/amusement-ride edits.
8. Reuse cached source surfaces with distinct model/material keys and bounded chunk uploads. Instantiate/merge resources on the main thread before workers; preserve DEM grounding, adjusted normals/tangents, layers and shadows. Mixed/repeated camping and playground/ride rows must survive build, replace, unload and reload without dropped or overwritten parts/materials.
9. Archive source hashes, retrieval date, exact page/download URLs, measured source bounds/counts, runtime transforms and original Grab3D manifests/licence notices. The three new models are CC0-1.0; retain full legal text and origin details from `https://grab3d.com/dl/<slug>/manifest.json` and `LICENSE.txt`. Cover the reused camper source and show all selected sources/CC0 in Finnish, English and German credits.
10. Add `vqa_camping_combination_glb_day` and `vqa_tent_glb_day` from the existing authoritative Nallikari rows/pitches in `vqa_caravan_with_car_day` and `vqa_tent_geometry_day`; add `vqa_caravan_glb_day` and `vqa_camper_van_glb_day` from normally generated mapped pitches (the existing `camp_pitch_2d_nallikari` source area supplies candidates). Record exact source row/OSM pitch evidence; use no synthetic camp fixtures.
11. Each named scenario requires the exact final GLB surfaces/materials, mapped position/heading/row length, complete envelope fit, ground contacts, active visible 3D camera/layer and useful unobscured screen coverage. Probe car/trailer/hitch, tent entrance/roof/guylines, caravan wheels/window/drawbar and camper cab/body/wheels. Replace obsolete procedural-deck expectations; ignore only the target's own exact geometry, including duplicate mapped rows, during surrounding-geometry occlusion checks. Cache/bound readiness work.
12. Run focused model/composition/grounding/lifecycle/source tests, retained playground/ride/street-prop controls, `tests/test_campsites.py`, licence and Godot manifest checks once for the phase. Render and inspect each passing named-scenario screenshot, isolated multi-angle camping views and fi/en/de credits. Reject missing faces, distorted wheels, floating contacts, collapsed entrances, hitch gaps or unintended clipping. Keep evidence local; ship implementation/assets/required provenance/checks only after tester PASS.

## Tests to add

- `godot/tests/camping_props_glb.gd::test_camping_uses_source_geometry`: source triangle/material attributes and recognizable parts survive production; cuboids, dropped parts or wrong model selection fail.
- `godot/tests/camping_props_glb.gd::test_camping_fit_heading_and_contacts`: translated/rotated rows, complete bounds including guylines, uniform pair proportions, hitch contacts, base/DEM grounding and camper row length/missing-length rejection; distortion, overflow or gaps fail.
- `godot/tests/camping_props_glb.gd::test_camping_mixed_chunk_lifecycle`: mixed/repeated camping, playground and ride rows keep exact counts/materials/layers/shadows across rebuild, replacement/unload/reload; lost or duplicated output fails.
- `godot/tests/camping_props_glb.gd::test_camping_source_credits_and_controls`: hashes/manifests/CC0/inventory/displayed fi-en-de credits plus retained static/live controls; source drift or changed driven visuals fail.
- Named scenarios above: absent/wrong mapped rows, unmatched/hidden/offscreen model features, failed envelope or ground contacts prevent capture.

## Out of scope

Driven/traffic model replacement or variety, towing physics, ride/camping animation, NPC parking logic, campsite generation changes, loader redesign and broad performance benchmarking.
