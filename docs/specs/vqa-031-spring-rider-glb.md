# VQA-031: spring rider from a GLB kit

## Goal

Replace the spring-rider cuboid with Grab3D Cozy Playground & Gym's Spring Rider GLB, showing the ladybug seat, handles, footrests, coil spring and attached ground plate.

## Files to change

- `godot/assets/props/spring_rider.glb` and required import/texture sidecars: actual [Spring Rider](https://grab3d.com/models/city/spring-rider/) asset, inspected before choosing transforms.
- `godot/assets/props/SOURCES.md`, `spring_rider.json`: source/download URL/date, hash, actual bounds/triangles/materials and applied transforms; reuse retained `CC0-1.0.txt`.
- `godot/buildings_3d.gd`: add spring rider to existing cached textured prop surfaces and production routing; retain distinct per-kind material keys.
- `godot/map_chunk.gd`: prepare its immutable source surfaces on the main thread before chunk workers.
- `godot/startup.gd`, `godot/i18n.gd`: include the spring-rider source/licence credit in fi/en/de.
- `godot/tests/spring_rider_glb.gd`, `godot/tests/manifest.txt`: geometry, placement, lifecycle, provenance and credits regressions.
- `tools/license_inventory.json`: cover the new GLB, extracted textures, import sidecars and provenance records.
- `tools/visual_scenarios.json`, `godot/visual_test.gd`: named real-map target and bounded readiness through the existing prop checks.
- Local `docs/visual-quality-corrections.md` and ignored `docs/visual-quality-corrections/spring-rider-glb/`: verification report and visual evidence.

## Behaviour / acceptance criteria

1. Ship the actual Spring Rider GLB with original materials, UVs, normals and child transforms retained in its static pose. The listing reports 17,858 triangles, 0.75 × 0.95 × 0.99 m and a separate ladybug/spring part; measure the download and record the actual values.
2. Centre the footprint on the row, ground the base plate at local zero and align the ladybug's forward direction to local +X before applying row heading. Use uniform scale with a maximum 0.8 m height and footprint radius no greater than the authoritative 0.8 m spring-rider clearance in `playground_equipment.py`. Do not force the model into the old 0.3 m cuboid width; record the final bounds/scale and keep the spring, seat and base readable.
3. Every production `spring_rider` row, mapped or normally generated, renders the model. Keep server equipment placement, row schema, clearances, interactions and collisions unchanged; retain other props and 2D appearance.
4. Reuse immutable cached surfaces and material-preserving chunk batching. Mixed spring-rider/slide/swing rows retain each model's complete geometry and textures. Repeated placement, chunk replacement, unload and reload neither duplicate nor lose triangles/materials; preserve DEM grounding, layer separation and bounded work.
5. Ship full CC0 text, exact source attribution and manifest/hash records. Add matching license-inventory coverage and visible Spring Rider/Grab3D/CC0 credits for Finnish, English and German; render and inspect the credits view.
6. Add `vqa_spring_rider_glb_day` using an actual mapped playground and its authoritative normally loaded spring-rider row. Record OSM identity. Normal readiness plus bounded target checks must prove final matching GLB geometry/materials, row transform, grounded plate, active camera, useful image size and unobscured seat/spring/base. Do not inject an equipment row to satisfy readiness.
7. Inspect the screenshot only after the named scenario passes, plus an isolated eight-angle comparison. The seat, grips, spring connection and grounded plate must be recognizable without missing faces, floating/disconnected pieces, clipping or texture artifacts. Run focused Linux/native verification and relevant license/manifest checks; retain swing/slide controls.
8. Keep this spec and all audit reports/images local. Do not force-add ignored evidence or commit this spec; ship only implementation and required asset provenance/licence records.

## Tests to add

- `godot/tests/spring_rider_glb.gd::test_spring_rider_uses_kit_geometry`: complete textured source geometry and meaningful seat/spring/base samples survive production batching; fails on the cuboid.
- `godot/tests/spring_rider_glb.gd::test_spring_rider_placement_and_lifecycle`: uniform scale, forward axis, radial fit and ground contact; repeated/mixed spring-rider/slide/swing rows survive chunk replacement/unload/reload with distinct materials and no missing/duplicate triangles.
- `godot/tests/spring_rider_glb.gd::test_spring_rider_source_and_credits`: importable asset matches manifest hash; CC0/source records and fi/en/de displayed credits exist.
- Register in `godot/tests/manifest.txt`; rerun slide/swing controls and `tests/test_license_inventory.py` / `tests/test_godot_manifest.py`.

## Out of scope

Spring/character animation, simulation or collision changes, other playground equipment, bulk kit import, vehicle variety, asset-loader redesign, historical audit rewrites and broad performance benchmarking.
