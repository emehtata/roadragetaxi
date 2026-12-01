# World render inventory (Phase 1 of remove-legacy-world-renderers)

Renderer contract: Forward+ / Vulkan only. Every launch path passes
`--rendering-method forward_plus --rendering-driver vulkan`
(`Makefile`, `tools/run-windows.ps1`, `godot-shot/shot.sh`, `tools/visual_test.py`,
`tools/visual_quality_audit.py`); `godot/startup.gd` logs method, driver and GPU and quits with
an error on a non-Forward+ device. Headless Linux is for parsing/server checks, never GPU evidence.
Guard: `tests/test_render_launch_contract.py`. Experimental RTX is out of scope.

Classes: migrated (to be moved to the shared 3D world), 3D (already 3D), UI (screen UI/math, stays).

| Module | Draw/viewport role | Class | Phase / owner test |
|---|---|---|---|
| `buildings_3d.gd` | world `SubViewport` -> `Sprite2D` composite, multiplied shadow viewport | migrated | 2 `world_render_contract.gd` |
| `map_chunk.gd` | 3D chunk meshes; `_marking_view` marking-texture viewport | 3D (viewport to justify) | 3 |
| `map_layer.gd`, `chunk_detail.gd`, `buildings_25d.gd` | canvas static world (roads, landuse, buildings) | migrated | 3 |
| `entity_layer.gd`, `wildlife.gd` | vehicles, trains, ferries, people, animals, tracks, smoke, roadworks were already 3D bodies; target ring, customer dots, booked arrow, vomit, footprints, protest banner, speed signs, balls, pucks, golf and reflectors now `world_fx_3d.gd` batches / `Label3D`; bubbles, tags and bus numbers are screen-space markers (Camera3D projection) | migrated (phase 4 done) | 4 `world_markers.gd` |
| `night_layer.gd` | canvas headlight beams: unused in the 3D world (spot lights, `set_headlights`) | legacy view only (phase 6 deletes) | 6 |
| `weather_layer.gd`, `holiday_layer.gd`, `map_layer.gd` knocked posts | ripples, splashes, mud, yard decorations, ghosts, christmas lights, flags, bonfires, fireworks, knocked posts: `world_fx_3d.gd` batches in the shared world (depth tested; precipitation was already `precipitation_3d.gd`) | migrated (phase 4 done) | 4 `world_markers.gd` |
| `labels.gd`, `nav_overlay.gd`, `door_marks.gd` | screen-space world markers projected by `Buildings3D.project_marker` (Camera3D), picking in `entity_layer.entity_at` | migrated (phase 4 done) | 4 `world_markers.gd`; policy: `world-markers.md` |
| `route_3d.gd` | route ribbon, shown in every camera (not on-foot eye) | 3D | 4 |
| `home_walk.gd`, `home_interior.gd` | 2D floor-plan interior | migrated (removed) | 5 `home_first_person.gd` |
| `home_first_person.gd` | 3D interior in `SubViewport` | 3D | 5 |
| `instruments.gd`, `taxi_meter.gd`, `map_browser.gd` | HUD / menu drawing | UI | stays |

Render flags to retire: `graphics.buildings_3d`, `--outdoor-2d`, `--buildings 2d`, `run-2d`.
Baselines and resource counts are captured per phase with named scenarios on native Windows Godot
(not available from WSL headless).
