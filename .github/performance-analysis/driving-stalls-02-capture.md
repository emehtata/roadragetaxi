# Driving stalls 02: step 1 capture (real play, PBF, Windows Godot, forward_plus/vulkan)

Method: throwaway worktree with temporary logging (diff: scratchpad `c2/capture-logging2.diff`, not committed).
Server `--osm-source pbf` with the local Finland extract, `--bbox` 1 km start box, `--test-pose` on a straight
street, client `--bench 46..60 --screenshot-drive 40`. Raw logs and screenshots: scratchpad `c2/` (o1, h1, t2 = valid
runs). `--print-fps` is not used. Deviations: bench 60 (not 46) and `--screenshot-wait 2` so the screenshot is taken;
a test-only flag `--screenshot-lane-assist` turns lane assist on during the drive (needed: throttle-only drive
crashes within ~10 s in Helsinki, 3 of 3 runs). With lane assist the speed is capped at 11 m/s (road limit 40).
The start is not 600 m from the loaded edge: tiles load on a 90 s look-ahead, a load starts once the taxi nears the
start tile's edge. Oulu/Helsinki lane-assist runs from mid-road poses (o2, o3, h4, h5) did not move far enough
for a load, so they are not counted.

## Valid runs
| run | city | drive | tile loads | client frames >50 ms | server ticks >33 ms |
|---|---|---|---|---|---|
| o1 | Oulu, pose on a NE street ~700 m from the centre | no assist, 11-23 m/s, 35 s | 1 | 0 (worst 43 ms) | 3 in window (+1 just after) |
| h1 | Helsinki, NE street near the centre | no assist, taxi crashed at ~11 s, stopped from t=24 | 1 | 15 | 118 |
| t2 | Tampere, N-bound primary road into the centre | lane assist on, 11 m/s, 6 tile loads | 6 | 0 | 33 |

## Server ticks over 33 ms, sorted by map stage at the tick (drive window)
- o1: merging 3 (78, 90, 994 ms), plus one 944 ms tick right after the "Map grew" resend (syncing).
- h1: fetching 68 (33-76 ms), merging 7 (one 1322 ms), syncing 36 (one 1308 ms), building 10, other 1.
- t2: syncing 17 (130-210 ms in a run of 12, three 1.2-1.4 s), merging 6 (1.0-1.3 s), building 9 (one 1.2 s), fetching 1.
- NPC spawn: 0. `search_ms` was +0 in every second except the first (40 ms at connect). Startup ticks (first tick 0.85-1.4 s,
  connect 30-80 ms) are outside the window.
- Map sync steps over 4 ms: all 4.0-8.5 ms slices (house_parking, railways, traffic, pedestrians), one 13.6 ms.
  Each slice is on budget, yet the ticks around them are 130-1400 ms: the cost is not in the step slices.
- Pattern: 1.0-1.4 s ticks recur 1-3 s apart through merging/syncing/building (while "Map chunks rebuilt ... lights
  2.3-3.9 s" runs in the background): the server loop stops for ~1.2 s repeatedly. In h1 the 12 s PBF read also
  made ~68 ticks of 33-76 ms while "fetching".

## Client frames over 50 ms (after 5 s warm-up)
- o1: 0. t2: 0. h1: 15 (fetching 5, merging 2, syncing 6, building 1, none 1), max 199 ms; sections are
  `phase_process_to_render`/`present` (GPU/present), `entities_draw` 10-30 ms, `time_physics` 13-28 ms; no chunk
  build or tile-load section on the main thread. Helsinki's baseline is ~21 ms/frame (48 fps), 190 frames >33 ms.
- Chunk pool: `chunk_build` 3 running, 10-33 queued for the whole run, tasks 1-15 s each (o1: still 4 queued at
  t=62 s, never below 3 running); `parse` <= 176 ms; `forest` <= 55 ms. No client frame is long because of it,
  but new chunks arrive late (pool wait; invisible to frame time).

## Sorted result (all valid runs, drive window)
Server ticks >33 ms: tile fetch (PBF read contention) 69, sync 53, tile merge 16, chunk rebuild/resend 20,
NPC spawn 0, other 1. Server ticks >500 ms: 12, all in merging/syncing/building.
Client frames >50 ms: 15 total, all in h1, 14 coincide with a map stage, none attributable to chunk build or spawn.
Top kind: server tick stalls during the map stages (merge/sync/rebuild-resend, 1.0-1.4 s ticks), not client frames.
The notice "Ladataan karttaa ... piirretaan uutta aluetta" showed (screenshot t2.png, lane assist K on, 11 m/s)
while moving, for 10-15 s per load in t2.

## Not determined
Which code inside the 1.2 s tick (merge, resend, GIL held by the rebuild thread) is the cause; step 2 needs
a per-tick profile of one such tick.
