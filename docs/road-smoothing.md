# Terrain and Road Geometry Smoothing – Road Rage Taxi

Repository: `emehtata/roadragetaxi`
Baseline: `release/v0.22.0beta`

## Objective

Improve the visual quality of terrain and road geometry in the 3D Godot renderer.

The current Copernicus DEM terrain and OSM road geometry look too angular. The goal is a smoother, more natural-looking landscape and road network without sacrificing geographic accuracy, performance or simulation correctness.

This is a rendering task, not a simulation redesign.

## Agent workflow

Use the existing three-agent workflow:

1. **Spec-writer:** Audit the implementation, identify root causes, write an implementation specification and define acceptance criteria. Do not modify runtime code.
2. **Implementer:** Implement the approved specification in focused, atomic commits.
3. **Tester:** Independently inspect the implementation, run automated tests and perform visual verification. Do not approve based on code inspection alone.

Read `AGENTS.md`, `.github/copilot-instructions.md` and `docs/visual-testing.md` first.

Read relevant Godot skills before implementation.

## Phase A – Terrain geometry

Investigate:

- `src/theroadragetrip/map_chunks.py`
- `godot/map_chunk.gd`
- `godot/map_layer.gd`
- `godot/buildings_3d.gd`
- `godot/tests/dem_terrain.gd`
- `docs/dem-terrain-80m.md`

Current implementation:

- Copernicus DEM source resolution: 80 m.
- Source values are block-averaged during conversion.
- Python provides a 20 m `ground_heights` grid.
- Godot uses bilinear height interpolation.
- Terrain triangles are subdivided to a maximum edge length of 20 m.
- `flat_normals()` currently assigns flat normals per triangle.

### Requirements

1. Investigate whether the faceted appearance is primarily caused by geometry resolution, flat normals or both.
2. Evaluate a regular terrain mesh aligned to the global height grid.
3. Compare 20 m, 10 m and, if practical, 5 m mesh spacing.
4. Evaluate smooth vertex normals for terrain surfaces.
5. Ensure neighbouring chunks have continuous heights and compatible normals.
6. Preserve the actual DEM elevation profile. Do not apply aggressive smoothing that removes hills or changes elevation.
7. Keep terrain rendering independent of server-side physics and collision calculations.
8. Measure vertex counts, mesh construction time and rendering performance.

Important: Increasing mesh resolution does not create additional elevation information in the 80 m source data. It only improves the geometric approximation of the interpolated surface.

Do not apply smooth normals indiscriminately to buildings, vertical walls, kerbs or other geometry that should retain sharp edges.

## Phase B – Road geometry

Investigate:

- `godot/map_chunk.gd`, especially `_build_2_5d()` and `_draw_roads()`.
- `godot/buildings_3d.gd`, especially `_ground()`, `_ribbon()` and road mesh generation.
- Existing OSM road geometry and chunk clipping.

Current implementation creates individual road ribbon quads from consecutive OSM points.

### Requirements

1. Evaluate centripetal Catmull-Rom interpolation or an equivalent controlled spline.
2. Produce a smooth road centreline with adaptive sampling.
3. Preserve exact road endpoints.
4. Preserve shared intersection locations and road connectivity.
5. Detect and protect sharp corners, intersections and other geometrically significant points.
6. Avoid spline overshoot and excessive deviation from original OSM geometry.
7. Use continuous road geometry with properly constructed joins.
8. Use miter joins with a safe limit and bevel or round fallback where necessary.
9. Ensure the asphalt surface does not develop gaps, overlapping wedges or visible seams.
10. Keep road markings, wet-road overlays and snow rendering aligned with the resulting road geometry.
11. Preserve bridges, tunnels, elevated roads and road-level separation.
12. Ensure geometry remains continuous across streamed chunk boundaries.

The smoothing must be subtle. Do not turn ordinary Finnish city streets into exaggerated curves.

### Simulation constraints

Do not modify:

- Python vehicle physics.
- Server-side road geometry used by simulation.
- NPC routing.
- Collision detection.
- Road connectivity or traffic rules.

The rendered geometry may be interpolated, but the server remains authoritative.

## Phase C – Visual verification

Use existing visual scenarios:

- `terrain_oulu_dem80`
- `terrain_oulu_dem80_off`

Add a suitable real-world scenario if the existing terrain scenario does not adequately expose curved roads and terrain transitions.

Find valid coordinates using the documented visual-testing workflow. Never invent a vehicle test position.

Verify:

- Smooth terrain appearance.
- Natural road curvature.
- Road-to-ground contact.
- Road intersections and roundabouts.
- Chunk boundaries and streaming transitions.
- Bridges and elevated roads.
- Road markings.
- Wet and snowy road appearance.
- No visible cracks, flickering or z-fighting.

Capture and inspect screenshots from passing named visual scenarios.

Compare before/after images under identical conditions.

## Performance requirements

Measure:

- Terrain vertex and triangle counts.
- Road vertex and triangle counts.
- Chunk mesh construction time.
- Frame-time p50, p95 and p99.
- FPS under identical visual scenarios.

Do not assume higher mesh density is acceptable without measurements.

Avoid unnecessary allocations and per-frame spline calculations. Geometry should be generated and cached when chunks are prepared.

## Acceptance criteria

1. Terrain looks visibly smoother without losing meaningful elevation differences.
2. Road curves look more natural without visibly changing their geographic alignment.
3. Intersections remain connected.
4. No cracks appear between neighbouring terrain or road chunks.
5. Roads follow the terrain without floating or clipping.
6. Road markings and weather effects remain aligned.
7. Simulation behaviour remains unchanged.
8. All relevant automated tests pass.
9. Named visual scenarios pass and their screenshots have been inspected.
10. Performance measurements demonstrate that the chosen solution is acceptable.

## Delivery

Keep terrain and road improvements in separate implementation commits.

Document the selected algorithms, mesh resolution, performance measurements and known limitations.

Run the relevant test suites before committing.

Follow the repository's commit and tester approval rules. Do not create Git tags.

The final report must distinguish verified results from assumptions and remaining limitations.