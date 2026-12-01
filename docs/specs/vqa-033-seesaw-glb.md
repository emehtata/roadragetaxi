# VQA-033: seesaw from a GLB kit

## Goal

Replace the flat 3D seesaw cuboid with Grab3D Cozy Playground & Gym's Seesaw GLB, showing its raised beam, fulcrum, seats, handles and ground supports.

## Files to change

- `godot/assets/props/seesaw.glb` and required import/texture sidecars: actual [Seesaw](https://grab3d.com/models/city/seesaw/) download.
- `godot/assets/props/SOURCES.md`, `seesaw.json`: exact download/source URL, date, hash, measured bounds/triangles/materials and runtime transforms; reuse retained `CC0-1.0.txt`.
- `godot/buildings_3d.gd`: add seesaw to the existing immutable cached textured prop surfaces and production routing, with distinct per-kind material keys.
- `godot/map_chunk.gd`: prepare seesaw surfaces on the main thread before chunk workers through the established GLB prop path.
- `godot/startup.gd`, `godot/i18n.gd`: show the model/source/licence credit in fi/en/de.
- `godot/tests/seesaw_glb.gd`, `godot/tests/manifest.txt`: focused geometry, placement, lifecycle, provenance and credits checks.
- `tools/license_inventory.json`: cover the GLB, required textures/import sidecars and provenance records.
- `tools/visual_scenarios.json`, `godot/visual_test.gd`: named real-map target and bounded readiness using existing prop checks.
- Local `docs/visual-quality-corrections.md` and `docs/visual-quality-corrections/seesaw-glb/`: verification report/evidence; keep this spec local too.

## Behaviour / acceptance criteria

1. Inspect and use the actual downloaded GLB (listing: 10,940 triangles, 998 KB, 3.12 × 0.48 × 1.25 m). Measure it and preserve its source materials, UVs, normals and child transforms, including the beam's authored static tilt. Do not substitute a procedural imitation.
2. Centre its horizontal bounds on the scenery row; align the beam's long axis with local +X before applying the row heading. Uniformly fit the actual static model inside the current 3.0 m length × 0.3 m width × 0.6 m height envelope, keeping its footprint within the existing 1.7 m server clearance in `src/theroadragetrip/playground_equipment.py`. Record scale/final bounds and ground intended support contacts at local zero; designed partly buried tyre bumpers are intentional.
3. Every production `seesaw` row, mapped or normally generated, uses the model. Retain existing prop metadata, row schema, server equipment generation/clearances, interactions, collision behavior and 2D appearance.
4. Reuse cached source surfaces and material-preserving chunk batching. Mixed seesaw/climbing-frame/spring-rider/slide/swing rows retain all source geometry and material attributes. Repeated placements, replacement, unload and reload do not lose/duplicate geometry or overwrite materials; retain DEM grounding, map-layer separation and bounded work.
5. Ship full CC0 text and exact attribution/provenance; the license inventory covers every required shipped file. Display Seesaw/Grab3D/CC0 credits in Finnish, English and German and render/inspect that credits view.
6. Add `vqa_seesaw_glb_day` for an actual mapped playground containing an authoritative normally loaded seesaw row; record OSM identity and exact row. Normal readiness plus bounded target checks prove final visible selected-GLB geometry/materials, row transform, grounded support, active camera, useful on-screen size and unobscured beam/fulcrum/seats. Do not inject equipment for the scenario.
7. Inspect the screenshot after that named scenario passes and an isolated eight-angle comparison. Raised beam, central support, both seats/handles and open space underneath must remain recognizable without missing faces, floating supports, clipping or texture artifacts. Run focused Linux/native checks and relevant licence/manifest checks alongside existing GLB prop controls.
8. Keep this audit spec, report, comparisons and screenshots local; do not force-add evidence or include audit documentation in the implementation commit. Ship required asset provenance/licence documents separately.

## Tests to add

- `godot/tests/seesaw_glb.gd::test_seesaw_uses_kit_geometry`: selected source triangles/material attributes and meaningful beam/seat/support/open-space samples survive batching; fails on the flat cuboid.
- `godot/tests/seesaw_glb.gd::test_seesaw_placement_and_lifecycle`: uniform envelope/clearance fit, heading/translation/DEM contact, repeated and mixed prop rows survive replacement/unload/reload without lost/duplicate triangles or material collision.
- `godot/tests/seesaw_glb.gd::test_seesaw_source_and_credits`: importable GLB matches provenance hash; retained CC0/source records and displayed fi/en/de credits exist.
- Register in `godot/tests/manifest.txt`; rerun climbing-frame/spring-rider/slide/swing controls and `tests/test_license_inventory.py` / `tests/test_godot_manifest.py`.

## Out of scope

Seesaw animation, character use, physics/simulation changes, other equipment or vehicles, bulk kit import, loader redesign, historical audit rewrites and broad performance benchmarking.
