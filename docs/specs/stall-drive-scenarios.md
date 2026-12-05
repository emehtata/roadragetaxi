# Stall drive scenarios

## Goal
Three named driving scenarios that measure client stalls the same way every run. Each run records the client's `STALL` (frame gap over 150 ms) and `WAIT` (blocking worker wait over 30 ms) lines in `result.json`.

## Files to change
- `tools/visual_scenarios.json`: add `stall_drive_city_day`, `stall_drive_tile_cross` and `stall_drive_city_night`.
- `tools/visual_test.py`: after the client exits in the normal pose path (`run`, next to `path = out / "result.json"`), read `godot.log` and merge a `stalls` object into `result.json`. Do this only when the scenario has `"record_stalls": true`. Signature: `def _stall_lines(log_path: Path) -> dict`, which returns `{"stall_count", "wait_count", "stall", "wait"}`. `stall` and `wait` are lists of raw lines that start with `STALL ` / `WAIT `.
- `docs/visual-testing.md`: add one row for `record_stalls` to the key table.
- Do NOT touch `godot/main.gd`, `perf.gd`, `map_chunk.gd`, `sim_client.gd` or `buildings_3d.gd`. They already print the lines.

## Map spots (existing, real map data)
- City centre: the Helsinki pose `[385325.8, 6671757.1, 0.59]`, already used by `dense_city_performance` and `glb_only_traffic_day`. It is a paved inner-city street with dense blocks and lamps.
- Tile crossing: the same pose. It lies 243 m south of the 1000 m tile edge at y=6672000 (`TILE_SIZE_M`) and points north-east. Settings: `box_km: 1.0`, no `--no-auto-fetch`, `speed_limiter: false`. A 60 s drive (about 30 m/s once at speed) leaves the preloaded box, so auto-fetch tiles load and merge during the drive. The `why` field states this. No new spot, no addresses, no OSM ids.

## Behaviour / acceptance criteria
1. All three scenarios have `drive_s: 60`, `lane_assist: true`, `record_stalls: true`, `seed: 1`, `weather: "clear"` and `requires: {"buildings_in_view": 3}`.
2. `stall_drive_city_day` uses `start_time` `2026-06-20T13:00` with `sun_altitude_deg [40, 90]`. That matches `glb_only_traffic_day`.
3. `stall_drive_city_night` is the same as item 2 except `start_time` `2026-10-20T22:30` with `sun_altitude_deg [-90, -12]`.
4. `stall_drive_tile_cross` uses the day settings plus the tile-crossing settings above. Its `result.json` shows at least one tile arrival during the drive in the existing timeline/tile status. If it shows none, the run fails with the error "no tile merge during drive".
5. If the readiness checks fail (stalled, or not ready within the timeout), the client still writes `status: "failed"`. The merge in `visual_test.py` never changes `status`. A missing result stays failed.
6. `result.json` for every run has `stalls.stall_count`, `stalls.wait_count`, `stalls.stall` and `stalls.wait`. Counts are 0 when there are no lines; the key is never left out.
7. Each scenario runs with `tools/visual_test.py run <name>` and makes a screenshot.

## Tests to add
- `tests/test_visual_test_stalls.py::test_stall_lines_parses_log`: writes a fake godot.log with 2 STALL lines, 1 WAIT line and noise lines, then checks the counts and lines. Fails without `_stall_lines`.
- `tests/test_visual_test_stalls.py::test_stall_scenarios_defined`: loads the json and checks items 1-3 for the three ids. Fails until they are added.

## Minimum test plan
- `pytest tests/test_visual_test_stalls.py`.
- Run `tools/visual_test.py run` for `stall_drive_city_day`, `stall_drive_tile_cross` and `stall_drive_city_night`. Check that each result has `stalls` counts and a tile arrival (tile_cross only), and look at each screenshot once.
- Regression guard: `tools/visual_test.py run glb_only_traffic_day` (an existing drive on the same pose) must still pass and must have no `stalls` key.
- No full suite: the change touches only tools and data, not shared code.

## Out of scope
- Fixing any stall, and changing stall thresholds or the print format.
- Pass/fail limits on the stall counts (they are measurement only for now; add limits once a baseline exists).
- Native Windows GPU benchmarking.
