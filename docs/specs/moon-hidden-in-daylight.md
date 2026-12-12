# Moon hidden in daylight

## Goal
A textured Moon should not show in a bright blue day sky. Hide the Moon while the Sun is up and fade
it in through civil twilight. Keep the textured, phased Moon at night (binoculars-fps-moon, moon-phase-and-roof-height).

## Cause
- `godot/buildings_3d.gd:416`: `moon_visible = 1.0 if moon_alt > 0.0`. The sun altitude is never checked,
  so a Moon above the horizon is drawn at noon. This follows sun-moon-in-sky.md line 37 ("alt > 0, also by day").
- `godot/sky_clouds.gdshader:131-134`: the disc replaces the sky colour opaquely (`mix(sky, moon, moon_mask*clear)`).
  It uses full-contrast `moon_texture` albedo (0.25..0.85), and the unlit part is drawn as `sky_no_sun + 0.03`.
  In daylight this makes a grey, cratered disc that stands out against the blue.

## Files to change
- `godot/buildings_3d.gd` `set_sky_bodies`: `moon_visible` becomes a 0..1 fade by sun altitude.
  It is 0 at `sun_alt >= -0.833` and 1 at `sun_alt <= -6.0`, with a smoother step between (reuse the
  `Daylight._smoother` pattern or add `static func Daylight.moon_sky_visibility(sun_alt: float) -> float`).
  It is still multiplied by `moon_alt > 0`. An eclipse keeps it at 1 (the Moon disc must cover the Sun).
- `godot/sky_clouds.gdshader`: no logic change needed. `moon_mask` already scales by `moon_visible`, and the
  `moon_visible > 0.0` guard skips the disc at 0. Check that the star/planet occlusion (lines 94 and 105) uses the same factor.
- `docs/specs/sun-moon-in-sky.md` line 37: change "also by day" to point to this spec.
- `godot/visual_test.gd` (+ `visual_test_moon_roofs.gd`): new readiness check `requires.moon_hidden`.
  It passes when the server's moon altitude is > 0 and the shader's `moon_visible == 0`, and no disc pixels
  differ from the sky at the projected moon position.
- `tools/visual_scenarios.json`: new scenario (below).

## Acceptance criteria
1. With sun_alt >= -0.833 and moon_alt > 0 (no eclipse), `moon_visible == 0`: no disc and no texture are drawn.
2. With sun_alt <= -6 and moon_alt > 0, `moon_visible == 1`: the textured, phased Moon is unchanged
   (`sky_moon_oulu_night` still passes its surface-contrast check).
3. Between -0.833 and -6 the factor rises monotonically (no pop).
4. During an active eclipse, the Moon is still drawn over the Sun (solar-eclipse-sky unchanged).
5. Moon below the horizon: hidden, as now.

## Tests to add
- `godot/tests/run_tests.gd`, next to line 5310, `test_moon_hidden_in_daylight`:
  `set_sky_bodies(30, 180, 20, 90, 0.5)` gives `moon_visible == 0`. Today it fails because the value is 1.0.
  Also: `(-10, 0, 20, 90, 0.5)` gives 1, and `(-3, 0, 20, 90, 0.5)` gives a value strictly between 0 and 1.
- Same file: an eclipse call with sun_alt 30 still gives `moon_visible == 1`.

## Visual scenario to add
- `sky_moon_hidden_oulu_day`: extends `sky_sun_oulu_day` (same Oulu windshield pose). Use a clear daytime
  date/time with the Moon well above the horizon (pick with PyEphem; e.g. a first-quarter afternoon), with
  `cloud: 0`, `weather: clear`, `sun_altitude_deg: [10, 90]`, and the camera yaw/pitch aimed at the Moon's
  az/alt. Set `requires: {moon_hidden: true}`. Record the PyEphem alt/az in `why`.

## Minimum test plan
- Changed behaviour: `godot/tests/run_tests.gd` (the new tests) and scenario `sky_moon_hidden_oulu_day`, with its screenshot inspected.
- Regression guard: scenario `sky_moon_oulu_night` (textured night Moon) and `godot/tests/moon_phase.gd`.
- No full suite: the change is two files of sky code, with no shared rendering pipeline change.

## Out of scope
- A physically faint daytime Moon (a pale, low-contrast disc). Add it later as a separate spec if wanted.
- Changes to the moon texture, phase, orientation, binoculars and moonlight (`Daylight.moonlight`).
