# VQA-032: climbing frame from a GLB kit

## Goal

Replace the solid 3D climbing-frame cuboid with Grab3D Cozy Playground & Gym's Climbing Frame GLB, showing its open frame, climbing wall, net, ladder and monkey bars.

## Files to change

- `godot/assets/props/climbing_frame.glb` and required import/texture sidecars: actual [Climbing Frame](https://grab3d.com/models/city/climbing-frame/) asset; prefer the offered Light GLB after inspection.
- `godot/assets/props/SOURCES.md`, `climbing_frame.json`: exact source/download URL, date, variant, hash, actual bounds/triangles/materials and applied transforms; reuse retained `CC0-1.0.txt`.
- `godot/buildings_3d.gd`: add climbing frame to existing immutable cached textured prop surfaces and production routing with distinct per-kind material keys.
- `godot/map_chunk.gd`: prepare the source surfaces on the main thread before chunk workers through the existing GLB prop path.
- `godot/startup.gd`, `godot/i18n.gd`: include the model/source/licence credit in fi/en/de.
- `godot/tests/climbing_frame_glb.gd`, `godot/tests/manifest.txt`: focused geometry, placement, lifecycle, provenance and credits checks.
- `tools/license_inventory.json`: cover the GLB, extracted textures, import sidecars and provenance records.
- `tools/visual_scenarios.json`, `godot/visual_test.gd`: named real-map target and bounded readiness using existing prop checks.
- Local `docs/visual-quality-corrections.md` and `docs/visual-quality-corrections/climbing-frame-glb/`: verification report and visual evidence; keep this spec local too.

## Behaviour / acceptance criteria

1. Inspect and use the actual Light GLB offered by the source (listed as 13,734 triangles and 1K textures; full is 27,468 triangles and 2K). Preserve source materials, UVs, normals and child transforms. Measure the selected download rather than assuming the listing dimensions (2.28 × 1.83 × 2.19 m). If Light loses needed frame/net geometry, materials or fails import, use the full GLB and record concrete evidence for that choice.
2. Centre the footprint at the scenery row, ground support feet at local zero and record the chosen source-facing axis before applying the existing row heading. Uniformly fit the actual model inside the current 2.4 m length × 2.4 m width × 1.6 m height envelope; footprint radius must stay within the existing 1.8 m server clearance in `src/theroadragetrip/playground_equipment.py`. Retain these metadata values and document final scale/bounds; no stretched proportions, buried supports or floating frame.
3. Every production `climbing_frame` row, mapped or normally generated, uses the model. Preserve server equipment placement, row schema, clearances, interactions, collision behavior, other prop appearance and the existing 2D rendering.
4. Reuse cached source surfaces and material-preserving chunk batching. Mixed climbing-frame/spring-rider/slide/swing rows retain all selected source triangles, normals, tangents, UVs and distinct materials. Repeated placements, chunk replacement, unload and reload neither duplicate nor lose geometry; retain DEM grounding, map-layer separation and bounded work.
5. Ship the full CC0 text and exact attribution/source manifest; the license inventory covers every required shipped file. Display Climbing Frame/Grab3D/CC0 credits in Finnish, English and German and render/inspect the credits view.
6. Add `vqa_climbing_frame_glb_day` for an actual mapped playground containing an authoritative normally loaded climbing-frame row; record OSM identity and exact row. Normal readiness and bounded target checks prove final visible selected-GLB geometry/materials, row transform, grounded supports, active camera, useful on-screen size and unobscured open structure. Do not inject equipment to satisfy the scenario.
7. Inspect the screenshot after that named scenario passes, plus an isolated eight-angle comparison. Frame openings, ladder/monkey bars and wall/net remain recognizable with no missing faces, disconnected supports, clipping or texture artifacts; the designed solid climbing wall is intentional. Run focused Linux/native verification and relevant licence/manifest checks while retaining previous GLB prop controls.
8. Keep this audit spec, reports, comparisons and screenshots local. Do not force-add ignored evidence or include this spec in the implementation commit; ship the asset's required provenance/licence documentation separately.

## Tests to add

- `godot/tests/climbing_frame_glb.gd::test_climbing_frame_uses_kit_geometry`: complete selected source geometry/material attributes and meaningful open-frame/ladder/net samples survive production batching; fails on the solid cuboid.
- `godot/tests/climbing_frame_glb.gd::test_climbing_frame_placement_and_lifecycle`: uniform fit, footprint radius, row heading and terrain contact; repeated and mixed climbing-frame/spring-rider/slide/swing rows survive replacement/unload/reload with distinct materials and no missing/duplicate triangles.
- `godot/tests/climbing_frame_glb.gd::test_climbing_frame_source_and_credits`: importable asset matches manifest hash/variant; CC0/source records and displayed fi/en/de credits exist.
- Register in `godot/tests/manifest.txt`; rerun spring-rider/slide/swing controls and `tests/test_license_inventory.py` / `tests/test_godot_manifest.py`.

## Out of scope

Character climbing or animation, physics/simulation changes, other equipment, vehicle variety, bulk kit import, loader redesign, historical audit rewrites and broad performance benchmarking.
