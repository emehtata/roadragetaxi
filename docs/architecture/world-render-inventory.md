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
| `entity_layer.gd`, `wildlife.gd` | canvas vehicles, people, animals | migrated | 4 |
| `night_layer.gd`, `weather_layer.gd`, `holiday_layer.gd` | canvas lights, precipitation, decorations | migrated | 4 |
| `labels.gd`, `nav_overlay.gd`, `door_marks.gd` | world-attached `_draw` via Camera2D transform | migrated (Camera3D projection) | 2/4 `world_projection.gd` |
| `route_3d.gd` | route ribbon | 3D | 4 |
| `home_walk.gd`, `home_interior.gd` | 2D floor-plan interior | migrated (removed) | 5 `home_first_person.gd` |
| `home_first_person.gd` | 3D interior in `SubViewport` | 3D | 5 |
| `instruments.gd`, `taxi_meter.gd`, `map_browser.gd` | HUD / menu drawing | UI | stays |

Render flags to retire: `graphics.buildings_3d`, `--outdoor-2d`, `--buildings 2d`, `run-2d`.
Baselines and resource counts are captured per phase with named scenarios on native Windows Godot
(not available from WSL headless).
