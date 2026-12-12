# Driving performance: tyre marks, first-use vehicle stalls, missing-world hole

## Goal
The user calls driving unplayable. Three separate causes, each with its own acceptance:
(A) tyre-mark redraw cost (done), (C) a stall the first time each NPC vehicle kind is drawn, and
(B) the taxi on a flat plane with no road (a major bug, measure first).
All acceptance is measured in real play (`godot-shot --screenshot-drive`, the recipe in
`.github/performance-analysis/driving-tile-stalls-01.md`), not in visual scenarios.

## Overall target (unchanged, for the whole spec)
T1. After the 5 s warm-up: at most 2 frames over 33 ms per run, in each of 3 consecutive runs.
This was A2. It stays at 33 ms (below 30 fps, which is a stutter the user can see). It now applies to the
spec as a whole, because the frames that remain over 33 ms are not tyre marks
(`tyre-track-cost-01.md`: 0-5 per run). **Decision for the user:** whether one stall per newly seen
vehicle kind is acceptable instead. That is not assumed here.

## Evidence
- Tile loads are not the stall (`driving-tile-stalls-01.md`: frames are 5-7 ms within 3 s of a merge).
- Tyre marks: the 200-point segment redraw caused the ~4 s sawtooth (p99 27-29 ms). With 16-point
  segments and the mark material warmed in the menu, p99 is 6-7 ms and `tracks_draw` max is 3-4 ms
  (`tyre-track-cost-01.md`).
- Remaining over-33 ms frames: `entities_draw` at 37-75 ms, with 34-47 ms in a single `_vehicle` call
  (`godot/entity_layer.gd`) the first time a kind is drawn in a run (car models 1-4, van, bicycle, truck).
  This is the same first-use pattern as the tyre-mark material. A few frames are dominated by `present`
  or `main_process` around a map merge; these belong to Part B.

## Part A: tyre-mark cost (implemented: `entity_layer.gd`, `buildings_3d.gd`, `shader_warmup.gd`)
A1. `tracks_draw` stays under 4 ms per frame, with no repeating spike. Met.
A2. No frame over 33 ms has `tracks_draw` over 4 ms. Met (0-2 ms in those frames).
A3. `godot/tests/tyre_tracks.gd`: the cost per new point is bounded. Exists.
A4. Marks on a bridge deck sit on the deck. Acceptable evidence is either of these:
  - (a) a real-play screenshot (godot-shot, auto-fetch on) where the taxi brakes or spins on a road bridge
    from a start pose on the bridge approach, showing marks on the deck: no marks sunk under the deck
    or floating in mid-air, and no gaps;
  - (b) a headless test in `godot/tests/tyre_tracks.gd` showing that track vertex heights follow
    `deck_height` on a deck point, plus the no-auto-fetch screenshot that shows the deck renders.
  A plain-road strip screenshot (m1.png) is not enough. If neither (a) nor (b) is available, A4 stays
  open in the report; it must not be recorded as passed.

## Part C: first-use vehicle-kind stall (in scope: same complaint, same drive, same section)
Step C1: time the inside of the first `_vehicle` call for each kind (model load or instantiate, material
assignment, shader compile) in real play. This is one run with temporary timing; record the result in
`tyre-track-cost-01.md` or a new `vehicle-first-draw-01.md`.
Step C2: fix only the cost C1 names. The likely route is to load, instantiate or draw each NPC vehicle kind
once in the existing menu warm-up (`shader_warmup.gd`), as A did for the mark material.
C3. No `_vehicle` call over 8 ms in any frame after the warm-up, in 3 runs.
C4. T1 is met in the same 3 runs, or each remaining over-33 ms frame is attributed to Part B.
C5. Headless test: after the warm-up, every NPC vehicle kind is already prepared (whatever C1 names).
    It fails without the fix.

## Part B: missing-world hole (measure first, no fix named)
B1 (logs only, real play: the recipe above, one run with lane assist on, and one in winter on a trunk road
at about 40 m/s). Record per second:
- the client chunks within 1 cell of the taxi;
- each `chunk_unload` for those cells and the time until its replacement arrives;
- the server's current road and the distance to the nearest road;
- frame sections for any frame over 33 ms within 3 s of a merge;
- a screenshot after each merge and at the end.
Write the results to `driving-tile-stalls-02.md`.
Decide between two causes:
- off road: the taxi is more than 10 m from any road while its cell is loaded;
- missing chunk: the taxi is on a road but its cell or a neighbour is not loaded.
B2 (after the fix): the taxi's cell and its 8 neighbours are loaded every second of every run.
B3: the "map loading... drawing new area" notice clears within 5 s after a merge.

## Minimum test plan
- C: the new warm-up test, `godot/tests/tyre_tracks.gd` (guard), and 3 real-play runs for T1/C3.
- A4: evidence (a) or (b) above.
- B: the B1 runs only.
- No full suite: each part touches one or two Godot files.

## Out of scope
Snow/GPU `present` noise unrelated to merges, chunk meshing, NPC spawn tuning.
