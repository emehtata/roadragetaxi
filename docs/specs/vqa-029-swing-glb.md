# VQA-029: swing set from a GLB kit

## Goal

Replace the solid swing cuboid with Grab3D Cozy Playground & Gym's Swing Set GLB, preserving the existing static playground prop contract and visible open frame, hangers and seats.

## Files to change

- `godot/assets/props/swing_set.glb` and its import settings: selected Swing Set from https://grab3d.com/models/toys/swing-set/; use a lighter offered variant only if its silhouette remains intact.
- `godot/assets/props/SOURCES.md`, source manifest and licence text: record exact download URL/date, hash, source dimensions, triangle count, CC0 text and any local conversion.
- `godot/buildings_3d.gd`: replace only `props()`'s `swing` cuboid with cached GLB-derived geometry/materials; reuse existing model/mesh batching patterns and ground placement.
- `godot/map_chunk.gd` only if required for the existing batched material-preserving GLB path; avoid a separate scene node per swing.
- `godot/startup.gd`, `godot/i18n.gd`: credit the Swing Set/Grab3D and CC0 in the credits shown in Finnish, English and German; preserve other notices.
- `godot/tests/swing_glb.gd`, `godot/tests/manifest.txt`: focused asset, geometry, placement and lifecycle checks.
- `tools/visual_scenarios.json`, `godot/visual_test.gd`: a real-map named swing scenario with target-specific readiness.
- Local ignored `docs/visual-quality-corrections.md` and `docs/visual-quality-corrections/swing-glb/`: diagnosis, before/after comparison, accepted screenshot/readiness and results; keep audit evidence local.

## Behaviour / acceptance criteria

1. Download and inspect the actual GLB before integration. Confirm this is the two-seat Swing Set with A-frame supports, crossbeam, hangers and seats, not the carnival swing ride. Preserve its source colours/material appearance; do not substitute a procedural swing when a suitable kit model is available.
2. In the source's neutral pose, centre the ground footprint on the prop row position, ground its feet at zero before existing terrain placement, and align the crossbeam/long axis with the row angle. Use a uniform scale that fits the current 3.4 × 1.8 × 2.2 m envelope; document measured final bounds. Reject visible proportion distortion, floating feet, disconnected hangers or seats intersecting the ground.
3. All `swing` prop rows, including mapped items and generated playground equipment, use the selected asset. Other props, row schema, server equipment generation/clearance, interaction and collision behaviour remain unchanged.
4. Load/prepare shared asset data once, including correct child transforms and normals; place repeated swings through the chunk batch/cached mesh path. Rebuild, replacement, unload and reload produce stable geometry without duplicate models or leaked scene roots. Keep imported geometry/materials in exports and preserve existing terrain/layer separation.
5. Add source attribution and the full applicable licence text in repository documentation; show Swing Set/Grab3D and CC0 attribution in the existing in-game credits for all shipped locales (fi/en/de), with no fallback/missing key. Reuse an existing suitable Grab3D notice if present and accurate.
6. Add `vqa_swing_glb_day` using an actual mapped playground or mapped swing, with its OSM identity and equipment row recorded. Readiness must prove the exact target row's GLB-derived geometry is present in the final visible chunk at the expected transform, terrain contact, camera and unobscured view, in addition to normal scenario checks.
7. Capture only after the named scenario passes readiness, then inspect the gameplay screenshot and an isolated eight-angle before/after comparison. The open frame, suspended seats and supports must be readable without missing surfaces, clipping or material artifacts. Render and inspect the updated credits view as well.
8. Run focused Linux headless checks, relevant manifest checks and native rendered verification. Keep screenshots/audit reports in ignored local paths; do not force-add the earlier removed audit trees.

## Tests to add

- `godot/tests/swing_glb.gd::test_swing_uses_kit_geometry`: production swing output matches the cached chosen GLB geometry and has open frame/seat/hanger silhouette; fails on the old 12-triangle solid cuboid.
- `godot/tests/swing_glb.gd::test_swing_placement_and_lifecycle`: translated/rotated rows fit the envelope and terrain; repeated rows, rebuild/unload/reload stay stable; unrelated prop controls stay unchanged.
- `godot/tests/swing_glb.gd::test_swing_source_and_credits`: asset is importable and provenance/licence exists; fi/en/de credits contain the source/licence; fails without shipped asset or source notice.
- `godot/tests/manifest.txt`: include the new focused script; `tests/test_godot_manifest.py` confirms registration.

## Out of scope

Swing motion, child animation/occupants, new collisions or gameplay, other playground props, vehicle variety, bulk kit imports, broader asset-loader refactoring and historical audit rewrites.
