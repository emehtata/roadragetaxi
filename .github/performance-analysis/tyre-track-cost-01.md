# Tyre-track cost 01 (real-play measurement, 2026-12-13)

Part A of `docs/specs/driving-performance-stalls.md`. Method: the real game path as in `driving-tile-stalls-01.md`
(Oulu preset, pbf, 1 km start box, native Windows Godot forward_plus/vulkan, `--bench 70 --screenshot-drive 40`,
screenshot wait raised to 72 s so the bench report prints). Frames counted after the 5 s warm-up.

## Change
- `entity_layer.gd`: `TRACK_SEGMENT` 200 -> 16. A new mark point rebuilds at most 16 points (60 height calls)
  instead of up to 200 points (796 height calls). Test `godot/tests/tyre_tracks.gd`.
- `buildings_3d.gd` `track_material()` and `shader_warmup.gd`: the tyre-mark material is built and drawn once in the
  menu warm-up (see "first mark" below).

## Results
| run | code | p50/p99 ms | worst ms | >16 ms | >33 ms | tracks_draw avg/max ms per call |
|---|---|---|---|---|---|---|
| d2-d4 | 200-point segments | 3.2-3.6 / 27-29 | 51-62 | 506-706 | 4-14 | 11.4-11.6 / 27-39 |
| a1-a3 | 16 points | 2.1-2.9 / 7.0-7.4 | 42-51 | 9-14 | 2-3 | 1.2 / 21 |
| b1-b2 | 16 points | 2.2-2.5 / 7.0-8.0 | 39-44 | 8-9 | 1-2 | 1.2 / 21-25 |
| c2-c6 | 16 points + warm-up material | 2.1-3.3 / 6.2-6.9 | 42-77 | 7-15 | 1-5 | 1.13-1.15 / 3.3-4.2 |
| f1-f2 (clean build) | 16 points + warm-up material | 2.3-2.7 / 6.2-6.4 | 28.6, 76.1 | 8-10 | 0, 4 | 1.13-1.16 / 3.2-3.3 |

c-runs carried temporary timing prints (not in the tree). Over-33 ms frames per run, all runs with the warm-up: 5, 1, 5, 2, 1, 1, 0, 4, 2 (the
variation is how many distinct NPC vehicle models first appear while driving).

## Findings
1. The ~21-25 ms `tracks_draw` call was the very first mark of each run (`pts=1`, one segment). It was inside
   `Buildings3D.track` node set-up: assigning the shared StandardMaterial3D to the first tyre-mark MeshInstance3D
   (timed: 22.5 ms in the block, under 2 ms for creating the material itself). Warming that material in the menu
   removed it: `tracks_draw` max is now 3.3-4.2 ms (a full 16-point segment under the height callback).
2. The over-33 ms frames that remain are not tyre marks. Per-frame section logs (threshold lowered to 33 ms) put
   them in `entities_draw` with `tracks_draw` 0-2 ms, plus one-off frames dominated by `present`/`main_process`
   around a map merge. Inside `entities_draw`, checkpoints in `_refresh_entities` put the cost in the NPC vehicle
   loop (`_vehicle` per drawn NPC): 255 ms and 92 ms (`prearrow`, the `end_cars` publish) on the first frames,
   then single frames of 22-75 ms, 1-5 per run, at irregular intervals. Likely cause: the first time an NPC
   vehicle model/variant is drawn. This is the "entities_draw 36-46 ms" LONGFRAME of the first spec version, and it
   was always there: the old figure was `tracks_draw` 17-26 ms plus this.
3. Hand-off (not fixed here): finding 2 belongs to Part B or a later spec: find which `_vehicle` call (model
   instancing or body build) takes the 22-75 ms and move it to a worker or the menu warm-up. A2 cannot be fully met
   by Part A while it exists. Timed per `_vehicle` call (threshold 8 ms): every hit was the first drawing of a model
   kind in that run, 34-47 ms each: car ids 1-4 and a van within the first second, a bicycle, a truck, another bicycle
   later (a first-seen kind appears whenever the drive meets a new one). So A2's remaining frames are first-use
   model builds, a known cause outside tyre marks.
4. Tyre marks on a deck: the mark height comes from `deck_height.call(at, 0)` for both the old and new code
   (layer 0, not the bridge layer); `tyre_tracks.gd::test_marks_follow_deck_height` pins only that the mesh follows
   the callback. Marks on a real bridge deck could not be produced in play: hard surfaces keep only braking
   skids, and the drive recipe brakes only once at the end, behind the chase camera. Whether layer 0 is right on
   a deck is a question for a later spec.
5. For Part B: in the screenshot after a drive (`--screenshot-drive 40`, Oulu recipe) the "two wide brown strips
   behind the taxi" on the flat green plane are these tyre marks (kind `dirt`, drawn continuously across
   16-point segment joins). The server lays dirt marks only on soft off-road ground, so the taxi was driving
   on soft ground there: this supports the "off road" branch of B1 (check driving/lane-assist), while the plane
   itself is still unexplained. A bridge-approach pose with the cached map (`--no-auto-fetch`) shows the road and the
   deck correctly; the same pose with auto-fetch on shows the notice "map loading" and a plane in the first seconds.
