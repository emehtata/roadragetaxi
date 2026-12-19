# Stutter drive harness

## Goal
A repeatable script-driven drive in downtown Oulu with lane assist on. It runs
for N seconds with the bisect switches passed to the server and writes the
STALL, TMPDIAG, BENCH and DRIVE lines to a summary file for each run, outside the repo.

## Approach (smallest change)
Reuse `.claude/skills/godot-shot/shot.sh`. Its server args already carry
`--preset Oulu --bisect-*`, `--godot-arg` already carries `--screenshot-drive`
and `--bench`. Two gaps remain:
1. shot.sh pipes the client output through a grep that drops the timing lines.
2. The scripted-drive `send()` in `godot/main.gd` (`screenshot_driving`
   branch, around line 1105) omits `lane_assist_enabled`, so the server
   (`server/__init__.py:1126`) reads False. Pressing K cannot help a headless
   script. A test flag is needed.

## Files to change
- `.claude/skills/godot-shot/shot.sh`: tee the full client output to
  `$out.client.log`. Keep the existing filtered stderr. After Godot exits,
  write `$out.summary.txt` from
  `grep -E '^(STALL|STALL_TMPDIAG|TMPDIAG|BENCH|DRIVE) '` of the client log.
  Treat a missing PNG as a normal result when `--bench` ended the run: print
  the summary path in that case.
- `.claude/skills/godot-shot/SKILL.md`: document the summary file and the
  harness command in one short paragraph.
- `godot/main.gd` (not TMPDIAG code):
  - Add the arg `"--lane-assist":  # scripted drives: start with K on`, which
    sets `lane_assist = true`.
  - Add `"lane_assist_enabled": lane_assist` to the scripted-drive `send()`.
  - Record the player position when the drive starts. While it runs, sum the
    distance driven and track the largest `taxi.taxi_smoke_timer` (the crash
    proxy). Print one line when the drive ends or the run quits:
    `DRIVE {"distance_m":..,"crashed":bool,"seconds":..}`.

## Baseline command (one run)
```
OUT=$HOME/.cache/rrt-drive/baseline-$(date +%H%M%S)/drive.png
.claude/skills/godot-shot/shot.sh "$OUT" --wait 100 \
  --godot-arg --screenshot-drive --godot-arg 90 \
  --godot-arg --bench --godot-arg 60 \
  --godot-arg --lane-assist \
  --preset Oulu --no-historical-weather
cat "${OUT%.png}.png.summary.txt"
```
For bisect runs, append server switches such as `--bisect-trains`. The map
comes from the PBF that is already configured. Never download map data.

## Acceptance criteria
1. The baseline command exits within `wait + 120` s, and Godot is no longer running.
2. `drive.png.summary.txt` exists under `$HOME/.cache/rrt-drive/...` and contains
   one BENCH line, at least one TMPDIAG line and one DRIVE line. STALL lines
   are present if stalls occurred.
3. DRIVE shows `distance_m` > 300 and `crashed: false`. The car stayed on the
   road with lane assist. Report both values.
4. Running without `--lane-assist` leaves the current behaviour unchanged:
   `lane_assist_enabled` is false.
5. `git status`: no new files inside the repo. Tracked diffs exist only in
   shot.sh, SKILL.md and the non-TMPDIAG hunks of `godot/main.gd`. Leave the
   existing TMPDIAG hunks and `tools/visual_scenarios.json` untouched and
   unstaged.

## Minimum test plan
- Changed behaviour: the baseline command once, and check criteria 1-3.
- Regression guard: one plain `shot.sh` screenshot without the new flags. It
  must still print the PNG path, and the PNG must be inspected (a visual check
  of the unchanged view).
- No full suite: the change touches one script and adds a test-only flag.
- Run Godot with `XDG_DATA_HOME=$(mktemp -d)`.

## Out of scope
- Bisect runs, and any analysis of the stalls.
- Committing or pushing anything, including the TMPDIAG lines.
- Changes to lane-assist physics, or new visual scenarios.
