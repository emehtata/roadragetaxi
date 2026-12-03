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
| `buildings_3d.gd` | one shaded `World3D` Node3D in the gameplay viewport; composite constructors, multiplied shadow view, shadow-ground shader, `opaque` selector and `use_shaded` activation removed; shared materials initialize before the first mesh | 3D | 6 `world_render_contract.gd`, `world_projection.gd` |
| `map_chunk.gd` | supported chunks queue dynamic 3D rebuilds under the existing mesh budget; `_marking_view` retains bounded sports-line textures on depth-tested 3D courts; renderer selectors and the dormant canvas setup are removed | 3D (phase 6 cleanup in progress) | 6 `world_render_lifecycle.gd`, `test_no_legacy_world_activation` |
| `map_layer.gd`, `chunk_detail.gd` | flat building/ground/light-pool groups and underground canvas removed; authoritative level roads become separate depth-tested 3D meshes, tags control level visibility; signs/bus stops refresh directly; obsolete detail canvas builders removed, placement/math and sports textures retained | 3D | 6 contract/lifecycle, `tunnel_oulu_level_minus2_top` |
| `buildings_25d.gd`, `water.gdshader`, `shore_waves.gdshader`, `forest.gdshader`, `surface.gdshader` | retired world builders/materials; geometry helpers live in `building_style.gd`, sports lines remain texture producers | removed in phase 6 | contract, launch and native scenario gate |
| `entity_layer.gd`, `wildlife.gd` | vehicles, trains, ferries, people, animals, tracks, smoke and roadworks use the shared 3D world; null-world canvas fallbacks, world-layer allocations and entity draw callback removed; target ring, customer dots, booked arrow, vomit, footprints, protest banner, speed signs, balls, pucks, golf and reflectors are `world_fx_3d.gd` batches / `Label3D`; bubbles, tags and bus numbers remain projected screen markers | 3D / screen UI | 4/6 `world_render_contract.gd`, `world_markers.gd`, `wildlife_models_day` |
| `night_layer.gd` | canvas headlight beams removed, including their scene allocation; fixed-pool `SpotLight3D` headlights illuminate the shared world | removed in phase 6 | 6 `run_tests.gd` light reach/fade/deck checks, `wet_asphalt_night` |
| `weather_layer.gd`, `holiday_layer.gd`, `map_layer.gd` knocked posts | ripples, splashes, mud, yard decorations, ghosts, christmas lights, flags, bonfires, fireworks, knocked posts: depth-tested `world_fx_3d.gd` batches refreshed explicitly, with no world canvas fallbacks, callback/status nodes or draw-driven refresh; precipitation is `precipitation_3d.gd` in gameplay; isolated screen-precipitation preview remains UI | 3D / screen UI | 4/6 markers/lifecycle, wet-night/holiday scenarios |
| `labels.gd`, `nav_overlay.gd`, `door_marks.gd` | screen-space world markers projected by `Buildings3D.project_marker` (Camera3D), picking in `entity_layer.entity_at` | migrated (phase 4 done) | 4 `world_markers.gd`; policy: `world-markers.md` |
| `route_3d.gd` | route ribbon, shown in every camera (not on-foot eye) | 3D | 4 |
| `home_walk.gd` | walkable 2D floor-plan gameplay | removed (phase 5); `home_plan.gd` retains geometry validation only | 5 `home_first_person.gd` |
| `home_interior.gd` | selected-home floor-plan viewer in pause menu | UI (read-only, no gameplay/controller) | stays `home_interior.gd` tests |
| `home_first_person.gd`, `home_interior_3d.gd`, `home_furniture_3d.gd` | supported 3D interior in isolated physics/render viewport; always selected, safely rejected if no spawn | 3D | 5 interior/settings/lifecycle checks |
| `instruments.gd`, `taxi_meter.gd`, `map_browser.gd` | HUD / menu drawing | UI | stays |

Retired settings/flags cannot activate another renderer: `graphics.buildings_3d`, `--outdoor-2d`, `--buildings 2d`, `run-2d`.
Baselines and resource counts are captured per phase with named scenarios on native Windows Godot
(not available from WSL headless).

Phase 6 fixture audit: GLB, forest, body-pose and speed-bump tests select only
synchronous versus queued building work. Release and visual-readiness checks
inspect the actual shared world, active camera and mesh visibility; they cannot
activate a renderer. The obsolete canvas `high_beams.gd` and `bridge_occlusion.gd`
pixel tools are removed. Direct 3D light-pool and bridge/deck geometry checks stay
in `run_tests.gd`; native `wet_asphalt_night` and `audit_wet_bridge_layers` remain
required for visible lighting and occlusion. Synthetic building/shadow tools use
the supported world; their renderer argument is removed. All `Buildings3D.opaque`
callers and the selection helper are removed. Entity route/train canvas callbacks
are retired; model/pose and sky tests construct the supported world directly.
Track meshes refresh on bounded trail/snow/world changes instead of canvas draw
callbacks; their Node2D owners retain lifetime/alpha only. Trailer and smoke
null-world canvas fallbacks are removed.
Entity batches refresh explicitly in the existing post-camera process pass;
their screen overlay alone retains a draw callback. Trail Node2Ds own lifetime
and fade state without canvas geometry. Convex body/lamp/beam math and the shared
UI circle helper remain; the legacy-only `vehicle_body.gd` pixel tool is removed.
`pedestrian_render.gd` exercises actual Santa meshes and interpolated 3D golf
balls, including balls whose owners are outside the visible area.
The screen-precipitation preview and sports
marking textures are retained independently as UI/texture producers. Every visual
scenario checks the active shared-world camera; scenario renderer flags are removed.

Underground roads retain server map-level membership and EPSG/DEM placement.
Only the selected level's chunk geometry is visible; surface trails and
street/shop/flood pools are hidden below ground. Actor/headlight pools retain
their own authoritative presentation membership. The supported underground view
stays top-down with the camera reference plane at that road's negative elevation
and the former dark fill represented by its modulated 3D clear colour.
`--test-map-level` is a hidden server visual fixture: it requires an explicit
pose on a real road in that level, then enables existing development transitions
for that isolated server. Normal garage driving remains disabled.
