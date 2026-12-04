# Map loading 03: tile-merge lag audit (2026-12-04, release/v0.22.0beta)

Bench: godot-shot, Windows Godot (RTX 5060), `--screenshot-drive 60 --bench 30`, Oulu preset, Overpass cache
(no local PBF on this machine, so `tools/bench_map_jitter.py --osm-source pbf` was not run; the server is
unchanged by the fix). `--bench` now prints a `LONGFRAME ms {sections}` line for every frame over 50 ms,
listing the sections that ran since the previous frame. Two runs before, two after; sections cleared after 5 s.

Chunk work is not the stall: `chunk_add` max 4.8 ms, `chunk_mesh_surface` max 4 ms, no `chunk_unload`, no
main-thread `wait_for_task_completion` hit; `parse_chunk` (worker) 2.2 s total, max 160 ms. Server worst tick
after startup 22-41 ms, 0 ticks over 33 ms except the first, 0 snaps.

## Top three (main thread, steady state, 25 s)

| Rank | Culprit | Run 1 (n / total ms / worst ms) | Run 2 | Frames >50 ms explained |
|---|---|---|---|---|
| 1 | `Buildings3D.place_body` cache miss building a new person mesh (`person_arrays` 14 ms avg + `_mesh` 4 ms avg, 33 ms worst each; several per frame) | 90 / 1630 / 98 ms in a frame (`ed_people3d` 7229 total) | 108 / 1628 / 69 | all but 2 of the long frames in run 1 |
| 2 | `entities_draw` rest: `_people_3d` steady cost (about 3.5 ms a frame) | 5600 total | 6250 total | none (baseline) |
| 3 | `present` (HUD/state presentation) | 4537 total, max 15.2 | 4304 total, max 37.8 | none |

`ed_npc_vehicles` 2.2 s total, max 3-9 ms, is the next one. Frames: before worst 123/125 ms, >66 ms 14/8,
>50 ms 18/20.

## Fix (culprit 1)

`place_body` builds a new person look on a worker (`WorkerThreadPool`), uploads one finished mesh a frame
and skips the body until then. Live play only (`Buildings3D.defer_builds`, set in main.gd); tests and visual
scenarios stay synchronous.

After: worst frame 52/49 ms, >66 ms 0/0, >50 ms 1/0, `entities_draw` max 24/30 ms (was 107/72).
