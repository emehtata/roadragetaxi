# VQA-038: visible world-space snowfall

## Goal
Make falling snow discernible from the existing gameplay cameras, including DEM terrain, while retaining the established world-space weather effect. This atmospheric effect has no suitable GLB replacement.

## Files to change
- `godot/precipitation_3d.gd`: correct the demonstrated spawn/volume/height or initialization defect; retain its public weather API and bounded GPU simulation.
- `godot/precip_snow.gdshader`: change billboard/flake drawing only if native rendering proves it contributes to the defect.
- `godot/tests/precipitation_3d.gd`: add focused regression coverage for the diagnosed placement/initialization failure and weather transitions.
- `godot/tests/snow_visibility_render.gd` (new, standalone native render check): exercise production precipitation over flat and elevated ground with the real shader and collision height field.
- `godot/visual_test.gd` and `tools/visual_scenarios.json`: add production snow readiness/metadata and named correction scenarios using the existing sourced day-city and night-forest poses.
- `docs/visual-quality-corrections.md` and `docs/visual-quality-corrections/snow-visibility/`: local diagnosis, test commands, before/after frames and inspected evidence; keep this spec and all audit documents/images out of commits.

## Behaviour / acceptance criteria
1. Reproduce the appearance failure before editing and record its demonstrated cause. Inspect absolute DEM ground/camera heights, particle spawn/death positions, first-frame uniforms and billboard coordinates; do not assume particle emission proves visible snow.
2. In normal gameplay snow at intensity 0.7, distinct round flakes are visible outside the HUD in both 1280×720 daytime city windshield and night dark-forest views. Retain two ready frames 0.5–2 seconds apart and identify at least five recognizable flakes per context, with local annotated crops/coordinates; verify their changing positions as falling/drifting snow rather than moving traffic or whole-frame differences.
3. Use named `vqa_snow_city_eye_day` and `vqa_snow_forest_eye_night` scenarios copied from the sourced `audit_snow_windshield_animation` and `audit_snow_forest_eye` poses, times, weather and existing camera. Preserve normal map/pose/weather readiness and check readiness again before the second capture. Inspect both full frames; a failed scenario is not accepted evidence.
4. The regular `tools/visual_test.py run` path must execute any new snow checks directly; the old `audit_live_weather` flag is only implemented by the separate audit wrapper. Record camera/ground height, emitter/volume bounds, material, count, emitting state and speed scale in accepted results. Use a small rendered regression to reject invisible/below-ground output; metadata alone cannot close VQA-038.
5. Snow falls in the current visible world above terrain and roofs rather than inside/below them, including terrain at y=0 and y=70 m. Preserve the height-field collision path and inspect terrain/roof depth occlusion. A camera height/origin change and clear→snow→clear→snow transition must recover a filled, visible volume without waiting a complete fall lifetime.
6. Preserve snow 0.8–1.6 m/s fall range, 0.9× wind drift, existing sway/spin, near/far layering, intensity counts and the 8,000-particle ceiling. Do not inflate the count, disable depth/collision or add a screen overlay merely to obtain visibility.
7. Rain/slush retain their speed, streak and wind behaviour. Clear/underground/disabled precipitation stays hidden; the 2D fallback remains active only without 3D. Run the existing precipitation controls plus one inspected passing `wet_asphalt_night` rain capture and a top-camera snow control.
8. Keep all per-particle motion on the GPU, with no new per-particle nodes or GDScript loops and no per-frame amount/restart churn. Record native `precipitation_3d` CPU timing against the existing <1 ms budget; report rendering cost limits without using WSL software rendering as native performance.
9. Preserve simulation weather/protocol, input, gameplay camera selection, accumulation and road/roof snow. Do not alter server/map data or force a decorative fixture into gameplay to pass verification.

## Tests to add
- `godot/tests/precipitation_3d.gd::test_snow_volume_follows_ground_height`: assert the diagnosed production placement contract for sea-level/elevated ground and camera relocation; it must fail on the original below-ground/incorrect-volume behaviour if that cause is confirmed.
- `godot/tests/precipitation_3d.gd::test_snow_reentry_initialization`: check clear/snow transitions and valid initial parameters without amount/restart churn; target the demonstrated initialization defect if present rather than shader text matching.
- `godot/tests/snow_visibility_render.gd::test_visible_snow_at_ground_heights`: fixed-seed native GPU renders using production particles/shader over y=0 and y=70 ground, plus a roof occluder; assert meaningful flake pixels in the expected view and no below-surface flakes. Show original failure and corrected pass, and inspect the rendered images.
- Existing `precipitation_3d.gd` velocity/count/hide/fallback checks must pass; run relevant manifest tests and `make check` before tester handoff.

## Out of scope
GLB imports, new weather assets or dependencies, simulation changes, snow accumulation, rain redesign, screen-space snow overlays, new gameplay cameras and broad weather/performance rework. Audit spec, reports and screenshots remain local; commit only verified production/test/scenario changes.
