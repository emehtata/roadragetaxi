# Third-Person Camera – Road Rage Taxi

Implement a third-person camera behind the player's taxi as the default driving view. Retain the existing top-down and driver-eye views, with the new keyboard controls described below.

**Starting point:** Begin only after the terrain and road geometry smoothing work has been completed and verified. Work on the resulting branch. Do not assume that `release/v0.22.0beta` is still the current baseline.

## Agent roles

- **Spec-writer:** Inspect the current implementation, identify architectural constraints, and produce an implementation specification. Do not modify production code.
- **Implementer:** Implement the approved specification in focused, atomic commits.
- **Tester:** Independently test camera switching, visual quality, route rendering, transitions, and performance. Do not rely solely on the implementer's report.

All agents must read `AGENTS.md`, `.github/copilot-instructions.md`, `docs/visual-testing.md`, and the relevant Godot skills before working.

## Phase 1 – Architecture audit

Inspect at least:

- `godot/main.gd`
- `godot/buildings_3d.gd`
- `godot/map_layer.gd`
- `godot/map_chunk.gd`
- `godot/entity_layer.gd`
- `godot/visual_test.gd`
- `tools/visual_scenarios.json`
- `docs/specs/driver-eye-first-person.md`
- `docs/architecture/godot-client.md`

Current implementation observations to verify against the actual working branch:

- `main.gd` follows the player using a `Camera2D`.
- `buildings_3d.gd` owns a `Camera3D` inside a `SubViewport`. It currently supports a top-down perspective and the driver-eye view.
- The driver-eye view is activated with `I`.
- `entity_layer.gd` draws the navigation route as a 2D `draw_polyline()` using the server's `navigation.points`.
- `map_layer.gd` provides terrain and bridge-deck height information through `deck_height()`.

Before implementation, determine whether the current 3D rendering pipeline contains all geometry needed for a genuine third-person perspective:

- Terrain and elevation.
- Road surfaces and road markings.
- Buildings and vegetation.
- Player taxi and NPC vehicles.
- Pedestrians, animals, traffic lights and other relevant objects.
- Navigation route.
- Weather, lighting, shadows and road effects.

Do not assume that rotating the existing `Camera3D` is sufficient. Verify that roads, terrain and other world layers are rendered in the same perspective view and remain correctly aligned.

If the current architecture cannot support this without a substantial rendering change, document the gap and propose the smallest coherent solution before implementation.

## Phase 2 – Camera modes and keyboard controls

Implement three explicit camera modes:

| Key | Mode | Behaviour |
|---|---|---|
| `1` | Third-person | Camera behind and above the player's taxi |
| `2` | Top-down | Existing top-down camera, preserving its previous behaviour |
| `3` | Driver-eye | Existing interior/windshield camera, previously activated with `I` |

### Default behaviour

- Third-person is the default driving view.
- When the player first enters the taxi, use third-person.
- The selected driving camera mode should remain consistent when temporarily leaving and re-entering the taxi, unless there is a compelling reason to reset it.
- Preserve the existing on-foot camera behaviour.
- `I` must no longer switch the driving camera. Preserve its existing on-foot first-person behaviour.
- Do not let camera-mode keys interfere with text input, menus or other UI controls.

Camera selection must be deterministic: pressing `1`, `2` or `3` selects that mode rather than toggling unpredictably between modes.

### Top-down mode

Preserve the existing camera behaviour:

- Follow the player.
- Retain current zoom controls.
- Retain existing look-ahead behaviour.
- Preserve mouse-based map panning and entity inspection.
- Preserve existing map rendering and navigation-route appearance.

### Third-person mode

Create a proper perspective camera behind the taxi.

Requirements:

- Follow the interpolated player vehicle position and heading.
- Position the camera behind and above the vehicle.
- Aim slightly ahead of the taxi rather than directly at its centre.
- Keep the taxi visible in the lower central part of the screen.
- Use smooth camera movement without visible jitter, sudden jumps or rubberband-like camera corrections.
- Use the same interpolated state sample as the vehicle rendering.
- Avoid excessive camera movement during steering, braking and acceleration.
- Keep the camera upright. Do not introduce unwanted roll.
- Use a suitable perspective FOV.
- Make camera distance and height constants configurable in code.
- Handle terrain elevation, slopes, bridges and tunnels correctly.
- Prevent the camera from passing below the terrain or through bridge decks.
- Investigate building and other geometry obstruction. Do not add client-side gameplay physics or collision shapes merely to solve camera positioning.

The camera should feel stable and natural at both low and high driving speeds.

The player must remain the visual focus without the camera hiding the road immediately ahead.

### Driver-eye mode

Keep the existing driver-eye view and its behaviour.

- Move its keyboard activation from `I` to `3`.
- Preserve the existing driver-eye position and view transitions.
- Preserve the existing on-foot first-person functionality on `I`.
- Switching from driver-eye to either other driving mode must restore the appropriate camera state.
- Switching modes must not leave the mouse captured or alter driving controls unexpectedly.

## Phase 3 – Navigation route in perspective views

The navigation route must remain visible in third-person mode in the same way it is visible in the top-down game.

The current route is drawn in `entity_layer.gd` as a 2D polyline. This is not sufficient for a perspective 3D camera.

Implement a 3D route rendering solution:

- Use the existing server-provided `navigation.points`.
- Render the route along the actual road surface.
- Follow terrain elevation and road/bridge deck heights.
- Keep the route slightly above the road surface to prevent z-fighting.
- Avoid floating sections, terrain intersections and abrupt height changes.
- Keep the route visually recognisable from the third-person camera.
- Preserve its existing colour and visual identity.
- Update the geometry only when the route or relevant map geometry changes, not unnecessarily every frame.
- Preserve the existing route visibility rules and navigation state.
- Keep the existing top-down route rendering unchanged.

The route must not become a screen-space HUD line in third-person mode. It must appear attached to the road in the world.

Investigate how route points can be assigned the correct elevation, especially on bridges, ramps and roads at different map levels. The current navigation points contain horizontal coordinates; do not silently assume that every route point is at ground level.

If the current protocol does not provide enough information, document the limitation and propose the smallest necessary change. Do not modify the server's routing algorithm without justification.

The route should also remain correctly positioned in the driver-eye view if that view uses the same 3D world.

## Phase 4 – Visual testing

Use named scenarios based on real map data. Never invent arbitrary vehicle positions or place the taxi at unverified coordinates.

Add or extend visual scenarios for:

1. Third-person driving on a straight urban road.
2. Third-person driving on a curved road.
3. Third-person driving through a dense urban area with buildings close to the road.
4. Third-person driving on an elevated road or bridge.
5. Third-person driving on uneven terrain.
6. Third-person navigation route visibility.
7. Top-down mode after switching from third-person.
8. Driver-eye mode after switching from third-person.
9. Repeated switching between all three modes.
10. On-foot first-person behaviour with `I`.

For every scenario:

- Use identical vehicle pose, game time, weather and graphics settings when comparing modes.
- Verify that the correct camera mode is active.
- Capture screenshots only after all visual-test readiness checks pass.
- Inspect the actual screenshots, not just the test output.
- Verify that the road, vehicle, terrain and route are correctly aligned.

Test camera switching while the taxi is stationary and while driving.

Test at low and high speeds, during turns, on slopes, and near buildings.

## Phase 5 – Performance and stability

Measure performance before and after the change.

Record:

- Frame-time average, p50, p95 and p99.
- GPU and CPU render times.
- Draw calls and rendered primitives.
- Mesh construction and update costs.
- Any additional per-frame allocations.

Avoid rebuilding the terrain, roads or route mesh every frame.

Do not introduce expensive camera calculations into the Python simulation tick.

The third-person view must not cause significant performance regressions compared with the existing top-down view.

Use native GPU rendering for meaningful performance measurements. Do not treat WSL software rendering as representative of native GPU performance.

## Architectural constraints

- Python remains authoritative for simulation, vehicle physics, collisions, routing and gameplay rules.
- Godot remains responsible for rendering, camera behaviour and presentation.
- Do not add client-side gameplay collision or physics logic.
- Do not change vehicle handling to compensate for camera behaviour.
- Do not change the server navigation algorithm merely to simplify route rendering.
- Preserve the existing top-down mode as a fully functional alternative.
- Keep changes modular and avoid turning `main.gd` into an even larger monolithic camera implementation.

## Acceptance criteria

The task is complete only when:

1. Third-person is the default driving view.
2. `1` selects third-person.
3. `2` selects the original top-down view.
4. `3` selects the driver-eye view.
5. `I` no longer switches the driving camera, while existing on-foot first-person behaviour remains intact.
6. All three modes work reliably during a game session.
7. Third-person shows a coherent 3D world, including roads and terrain.
8. The navigation route is visibly attached to the road in perspective mode.
9. Bridges, ramps and terrain elevation do not cause obvious camera or route errors.
10. Camera movement is smooth and does not visibly jitter.
11. Existing simulation behaviour and vehicle handling remain unchanged.
12. Named visual scenarios pass and their screenshots have been inspected.
13. Performance measurements show no unacceptable regression.
14. Documentation and in-game key hints reflect the new controls.

## Delivery

- Spec-writer delivers the architecture audit and implementation specification first.
- Implementer follows the approved specification.
- Tester independently verifies the implementation.
- Keep commits atomic and focused.
- Update README, help text, key hints and relevant camera specifications.
- Never create or push Git tags.
- Final report must clearly separate verified results, known limitations and untested behaviour.