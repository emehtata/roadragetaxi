# VQA-030: playground slide from a GLB kit

## Goal

Replace the solid 3D slide cuboid with Grab3D Cozy Playground & Gym's Playground Slide GLB, showing its raised deck, rear ladder and sloped chute through the existing static prop pipeline.

## Files to change

- `godot/assets/props/playground_slide.glb` and required import/texture sidecars: actual [Playground Slide](https://grab3d.com/models/city/playground-slide/) asset; inspect before choosing transforms.
- `godot/assets/props/SOURCES.md` and slide source manifest: exact download URL/date, hash, source bounds/triangle/material counts and local transforms; reuse retained `CC0-1.0.txt`.
- `godot/buildings_3d.gd`: route `slide` through cached textured GLB surfaces; reuse swing batching, with distinct material keys so mixed models cannot overwrite each other.
- `godot/map_chunk.gd`: prepare slide data on the main thread before workers, using the existing prop batch lifecycle.
- `godot/startup.gd`, `godot/i18n.gd`: add the slide/source/licence notice to existing credits in fi/en/de.
- `godot/tests/slide_glb.gd`, `godot/tests/manifest.txt`: focused geometry, placement, mixed-model lifecycle and provenance checks.
- `godot/tests/swing_glb.gd` only if the reused batching interface changes: retain existing swing guarantees.
- `tools/visual_scenarios.json`, `godot/visual_test.gd`: named real-map slide scenario and bounded target-specific readiness.
- Local `docs/visual-quality-corrections.md` and ignored `docs/visual-quality-corrections/slide-glb/`: diagnosis, comparisons, accepted screenshot/readiness and verification report.

## Behaviour / acceptance criteria

1. Ship the actual Playground Slide GLB with its source materials, UVs, normals and child transforms preserved. The current listing reports a static wooden tower/ladder and yellow chute, 15,988 triangles and dimensions 1.01 × 3.87 × 2.06 m; measure the downloaded file rather than assuming those values.
2. Centre its ground footprint on the prop row, put its support base at local ground zero, and align the chute's downhill direction with local +X before applying the row heading. Apply uniform scaling to fit the existing 3.2 m length × 0.9 m width × 1.8 m height envelope; record final bounds and scale. No stretched proportions, buried ladder, floating support or missing run-out.
3. Every production `slide` row uses this model, including mapped equipment and normally generated playground rows. The row schema, server generation/clearance, gameplay interactions and collisions retain their current contracts; other prop appearances remain intact.
4. Prepare immutable source surfaces once on the main thread and append repeated placements through existing material-preserving chunk batches. Mixed slide/swing rows retain both assets' complete geometry and textures. Rebuild, replacement, unload and reload neither duplicate nor lose models; preserve terrain placement, layer separation and bounded work.
5. Record full applicable CC0 text and source attribution in shipped asset documentation. Existing in-game credits identify Playground Slide/Grab3D/CC0 in Finnish, English and German without missing/fallback keys; render and inspect the updated credits view.
6. Add `vqa_slide_glb_day` at an actual mapped playground or slide, recording the OSM identity and authoritative equipment row. Normal scenario checks and readiness must prove the target's final visible GLB triangles/materials, expected transform, ground contact, active camera, useful on-screen size and unobscured tower/ladder/chute view. No injected prop may satisfy it.
7. After readiness passes, inspect the gameplay screenshot and isolated eight-angle comparison. The ladder, raised deck, chute slope and run-out must be readable, with no missing faces, clipping or material artifacts. Run focused Linux headless tests, relevant manifest checks and native rendered verification.
8. Keep this audit spec and all audit reports/images local; do not force-add ignored evidence or include this spec in the implementation commit. Ship required model provenance/licence records separately with the asset.

## Tests to add

- `godot/tests/slide_glb.gd::test_slide_uses_kit_geometry`: actual textured source geometry and meaningful ladder/deck/chute samples survive production batching; fails on the old cuboid.
- `godot/tests/slide_glb.gd::test_slide_placement_and_lifecycle`: heading, uniform bounds and terrain placement are correct; repeated and mixed slide/swing rows survive chunk replacement/unload/reload with distinct materials and no duplicate/missing triangles.
- `godot/tests/slide_glb.gd::test_slide_source_and_credits`: importable shipped asset matches provenance hash, CC0/source records exist, and fi/en/de credits are displayed.
- Register the script in `godot/tests/manifest.txt`; rerun swing GLB controls and `tests/test_godot_manifest.py`.

## Out of scope

Character use/slide animation, new collision or simulation behavior, other playground equipment, vehicle variety, bulk kit imports, broad asset-loader redesign and historical audit rewrites.
