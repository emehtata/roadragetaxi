# Outdoor infrastructure from Grab3D kits

## Goal

Replace suitable VQA-028 picnic-table visuals with the actual kit GLB, while evaluating VQA-020 and VQA-027 against source geometry, metadata and existing behavior. Keep unsuitable crossings and racks procedural.

## Files to change

- `godot/assets/props/`: selected GLBs/import textures, measured provenance JSON, original manifests/notices and `SOURCES.md`; reuse `CC0-1.0.txt`.
- `godot/buildings_3d.gd`: cached source surfaces, uniform fitting, paired crossing placement and selected `props()` routing; remove superseded procedural branches only.
- `godot/map_chunk.gd`: main-thread resource preparation before workers; retain row conversion and 2D drawings.
- `godot/i18n.gd`, `godot/startup.gd`, `tools/license_inventory.json`: visible Finnish/English/German source/CC0 credits and selected-asset coverage.
- `godot/tests/outdoor_infrastructure_glb.gd`, `godot/tests/manifest.txt`, `godot/tests/run_tests.gd`: focused checks and obsolete procedural assertion/control updates.
- `godot/visual_test.gd`, `tools/visual_scenarios.json`: named real-map final-GLB readiness and approach views.
- This spec and audit reports/screenshots/comparisons remain local; never stage or force-add them.

## Behaviour / acceptance criteria

1. Inspect unchanged [Picnic Table](https://grab3d.com/models/furniture/picnic-table/) GLB (5,544 listed triangles; W/D/H 1.80/1.62/0.76 m). Retain tabletop, benches, legs, braces and parasol hole; uniformly fit every part inside 1.8×1.5×0.75 m.
2. Evaluate [Bike Rack](https://grab3d.com/models/city/bike-rack/) GLB (13,092 listed triangles; 2.60/0.74/0.80 m) against the four required slots at local X=-1.2,-0.4,0.4,1.2 m. Source inspection found one inseparable three-hoop mesh, so it cannot preserve four bicycle positions without fabricating geometry. Keep the corrected procedural rack; ship no unused model.
3. Evaluate [Railway Crossing Signal](https://grab3d.com/models/city/railway-crossing-signal/) (9,898 triangles; 1.40/0.832/3.845 m) and [Level Crossing Gate](https://grab3d.com/models/city/level-crossing-gate/) (6,308; 7.048/0.98/2.245 m). The signal crossbuck/post/base share one inseparable mesh with lamp housings and bell, while generic OSM `level_crossing` rows contain no warning-equipment evidence or authoritative signal state. The gate fit shortens its 3.8 m reach or overlaps the opposing boom. Keep both corrected procedural kinds; ship no unused assets or inferred warning apparatus/state.
4. Apply a crossing suitability gate per kind: preserve two posts/housings at `at ± across*4 m`, crossbuck broad faces readable from opposite road approaches, and opposing lowered booms with existing 3.8 m inward coverage/base near 0.85 m. Use uniform scale/orientation without drive/rest-post collisions, opposite-pair overlap, unreadably small signs or fabricated boom extensions. If unsuitable, retain that corrected procedural kind and record the precise mismatch locally; ship no unused source.
5. Centre table/rack horizontal bounds at each row, contacts at local Y=0, long/row axis along local +X before row yaw. Ground crossing supports at the existing road-relative offsets. Record measured rotations/scales, envelopes and contacts; reject malformed inputs without malformed geometry.
6. Current crossing GAP_KINDS are static: preserve the corrected procedural crossbuck and lowered barrier pair. Generic crossbuck rows must contain no warning-light housing or bell. Do not infer train state or invent client control.
7. Preserve scenery schemas, OSM identity/classification, server collision/traffic decisions, rack capacity/claims/arrival headings, activities, 2D drawings and surface-map-level filtering. Follow applicable `docs/finnish-npc-traffic-law.md` cyclist/parking and rail (§11) policies; grade-separated rail/road intersections remain distinct. A rendered warning device does not implement train priority.
8. Reuse immutable caches and bounded chunk uploads with main-thread merging before workers. Retain all selected table triangles, materials/textures, UVs, normals/tangents, DEM grounding/slope adjustment, layers/shadows and material isolation through mixed/repeated build/replacement/unload/reload; preserve existing playground/camping/ride GLBs.
9. For the shipped table, archive exact page/download URLs, date, unchanged hash, bounds/counts and transforms; retain its source manifest/license notice and full CC0 text, plus displayed fi/en/de Grab3D/CC0 credits. Inventory only selected assets.
10. Add `vqa_picnic_table_glb_day` from existing Oulu node10053759118 and use the existing mapped crossing scenario as the procedural control. No synthetic map fixtures.
11. Readiness proves exact selected table triangles/materials in final visible batches, authoritative row/heading, envelope fit, ground contacts, active camera/layer and unobscured seats/supports. Keep crossing readiness on the procedural crossbuck and verify generic rows add no warning apparatus. Exclude only exact target geometry from occlusion checks; cache/bound work.
12. Run focused table source/fit/lifecycle/controls and relevant scenery/cyclist/activity/licence/manifest checks. Render and inspect the passing table scenario, isolated multi-angle table views and localized credits. Obtain a traffic-law reviewer report on the final diff before completion; ship only after tester PASS.

## Tests to add

- `godot/tests/outdoor_infrastructure_glb.gd::test_selected_source_geometry`: exact table triangles/material attributes; omitted parts fail.
- `godot/tests/outdoor_infrastructure_glb.gd::test_fit_heading_and_contacts`: translated/rotated table rows, uniform envelope, DEM contacts and malformed placements; overflow, distortion or floating supports fail.
- `godot/tests/outdoor_infrastructure_glb.gd::test_mixed_chunk_lifecycle_and_controls`: mixed/repeated fixtures with existing GLBs retain counts/materials/layers/shadows through rebuild/replace/unload/reload; lost parts, shared material mutations or behavior drift fail.
- `godot/tests/outdoor_infrastructure_glb.gd::test_provenance_credits_and_retained_kinds`: hashes/manifests/CC0/inventory/displayed fi/en/de credits and rejected-kind controls; drift, attribution gaps or unintended changes fail.
- Relevant existing `tests/test_scenery_and_buildings.py`, `tests/test_cyclists.py`, `tests/test_activities.py`, `tests/test_license_inventory.py`, `tests/test_godot_manifest.py` plus named scenarios; wrong/hidden geometry must prevent capture.

## Out of scope

Cycling/parking capacity or logic, train-warning simulation, new protocol fields, boom/bell animation, NPC rail rules, collisions, biergarten tables, arbitrary road/map reconstruction, loader redesign and broad performance benchmarking.
