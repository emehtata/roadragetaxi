# Driving tile stalls 01 (real-play measurement)

Method: real game path, no visual-test harness. Server `--preset Oulu` with a 1 km start box, `--osm-source=pbf`,
auto-fetch on (default), `--test-pose` only as the start place (a motorway of `motorway_through_traffic`).
Client (native Windows Godot, forward_plus/vulkan): `--bench 46 --screenshot-drive 40 --print-fps`, so the
taxi is driven by the game at full throttle. Timestamps per client line vs the server log. 4 runs.

## Results
- Tile loads: 2 per run, 3.5 s and 8.5 s after the client connected (the taxi starts at the 1 km box edge).
  `Tile streaming loaded` 22-27 ms, `Map sync complete` ~2 s later, `Map chunks rebuilt ... lights ~590 ms` and
  `Map grew ... 14 chunks changed` run in the background; server tick max 20-27 ms, 0 of ~300 over 33.3 ms.
- Frame times (after 5 s warm-up): avg 160-204 fps, p50 3.2-3.6 ms, p95 19-23 ms, p99 27-29 ms,
  over_33ms 4-14, over_66ms 0, worst 51-62 ms.
- Within 3 s of either merge: per-second fps 4.7-7 ms, no LONGFRAME in any of the 4 runs.
- LONGFRAMEs: 1-2 per run (51-62 ms), 16-30 s after the merges; sections `entities_draw` 36-46 ms and
  `tracks_draw` (rail tracks, `entity_layer.gd`) 17-26 ms. `tracks_draw` averages 11 ms over 1100-1500 frames
  (max 33-39 ms): the 20-28 ms/frame sawtooth every ~4 s is this, not the merge.
- NPC spawn `search_ms`: not measured.

## Not measured / open
- `chunk_unload` messages near the player and per-second client chunk count: not recorded.
- The user's hole: one run's screenshot after the drive (taxi stopped, 39 s after the last merge) showed a flat
  plane, brown strips and the notice "Ladataan karttaa... piirretaan uutta aluetta". The same runs ended with
  `chunks` 35, `chunks_queued` 0. Not yet known whether the taxi was off the road (no lane assist) or a chunk gap.
