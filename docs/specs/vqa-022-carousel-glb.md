# VQA-022: carousel from the amusement-park kit

## Goal

Replace the generated standard-carousel visual with Grab3D Cozy Amusement Park's actual Fairground Carousel GLB, retaining its roof, seats, poles and deck.

## Files to change

- `godot/assets/props/carousel.glb` and required import/texture sidecars: actual [Fairground Carousel](https://grab3d.com/models/city/carousel/) Light GLB.
- `godot/assets/props/SOURCES.md`, `carousel.json`: exact source/download URLs, date, hash, measured bounds, triangles/materials and transforms; reuse `CC0-1.0.txt`.
- `godot/buildings_3d.gd`: cached source surfaces and standard-carousel model placement through the existing textured chunk batching path.
- `godot/map_chunk.gd`: prepare carousel resources on the main thread before chunk workers.
- `godot/i18n.gd`, `godot/startup.gd`: show carousel/source/CC0 attribution in fi/en/de credits.
- `godot/tests/carousel_glb.gd`, `godot/tests/manifest.txt`: focused model/placement/lifecycle/source checks.
- `godot/tests/run_tests.gd`: replace obsolete procedural-carousel assertions and update other rides' carousel controls without weakening their own geometry tests.
- `tools/license_inventory.json`: cover all shipped carousel assets and provenance records.
- `tools/visual_scenarios.json`, `godot/visual_test.gd`: named real-map carousel scenario and bounded GLB readiness checks.
- Local audit plan/evidence and this spec: keep local; never stage or force-add them.

## Behaviour / acceptance criteria

1. Inspect the actual Light GLB (listing: 21,956 triangles, 1K textures; full source dimensions 7.17 × 7.17 × 6.47 m). Record measured geometry and preserve its original child transforms, source materials, textures, UVs, normals and tangents. Use the GLB rather than a procedural imitation.
2. For every valid `carousel` attraction row, centre the model's horizontal bounds on the existing closed loop's mean centre and put its base at local ground zero. Preserve authored proportions with one uniform scale: retain authored size when it fits, otherwise shrink to keep the horizontal model inside the mapped footprint. Document the fitting rule and measured resulting bounds. Degenerate or short loops produce no malformed geometry.
3. Route only standard `carousel` rows to the model. Retain the attraction row schema, server placement/generation, activities, collision/clearance behavior and 2D rendering. Swing carousel, coaster, Ferris wheel and drop tower retain their current visuals.
4. Reuse immutable cached source surfaces and distinct material keys. Main-thread preparation precedes worker builds. Multiple carousels and mixed GLB props preserve all geometry/materials across chunk replacement, unload and reload, with DEM grounding, layer separation and bounded mesh construction.
5. Ship exact source/hash/licence records and full CC0 text; inventory covers required assets. Carousel/Grab3D/CC0 credits appear in Finnish, English and German. Render and inspect the credits view.
6. Add `vqa_carousel_glb_day` using the existing Vauhtipuisto real-map location and authoritative normally loaded carousel row. Retain its map identity/path evidence and normal readiness checks. Target checks must prove that the final visible GLB surfaces/materials match the selected source, base grounding, active camera, useful screen size and unobscured roof/seats/deck. Replace obsolete procedural seat-platform readiness expectations rather than accepting an empty deck.
7. Inspect a passing named-scenario screenshot and isolated multi-angle views. Roof, poles, seats/coaches and connected deck must read clearly, with no missing faces, floating base, unintended clipping or texture artifacts. Run focused geometry/lifecycle checks and relevant licence/manifest checks with existing GLB prop and other-ride controls.
8. Audit spec, report, comparisons and screenshots remain local. Commit only the focused implementation, assets, required provenance/licence records and checks.

## Tests to add

- `godot/tests/carousel_glb.gd::test_carousel_uses_kit_geometry`: production uses all selected GLB triangles/material attributes and recognizable roof/pole/seat/deck geometry; fails on generated boxes/wedges.
- `godot/tests/carousel_glb.gd::test_carousel_placement_and_lifecycle`: translated/small/rotated/degenerate loops, uniform footprint fit, base/DEM grounding, mixed rows, replacement/unload/reload and distinct materials.
- `godot/tests/carousel_glb.gd::test_carousel_source_and_credits`: importable GLB matches recorded hash, retained CC0/source records, inventory and displayed fi/en/de attribution.
- Register the focused test; rerun existing other-ride and GLB prop controls plus `tests/test_license_inventory.py` and `tests/test_godot_manifest.py`.

## Out of scope

Ride animation or passenger motion, simulation/physics changes, other ride replacements, vehicle variety, bulk kit import, loader redesign and broad performance benchmarking.
