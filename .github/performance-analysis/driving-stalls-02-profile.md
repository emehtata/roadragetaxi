# Driving stalls 02: step 2 profile of the long server ticks (no fix)

Method: throwaway worktree (removed afterwards) with the step 1 logging plus a tick sampler: a thread samples the
tick thread's Python stack every 4 ms while a tick runs; for each tick over 33 ms it logs wall ms, tick-thread CPU ms
(`time.thread_time`), GC pauses (`gc.callbacks`) and the leaf and inclusive frame counts. Wall about equal to CPU
means the tick thread ran the whole time (no GIL wait); wall far above CPU means it waited.
Run: real play, local PBF (`--osm-source pbf`), Tampere pose on a straight street, `godot-shot` client with
`--bench 46 --screenshot-drive 40 --screenshot-lane-assist`, 11 m/s, 2 tile loads (fetch, merge, sync, rebuild x2).
Ticks over 33 ms in the drive window: merging 11 (5 over 500 ms), building 2 (both over 500 ms), fetching 4, none 4.

## Result per tick kind
| Kind | Ticks | Wall / CPU | Function with the time |
|---|---|---|---|
| Long ticks 0.99-1.31 s (7: 5 merging, 2 building) | 7 | 1057/1040, 992/976, 1284/1263, 1310/1273, 1268/1218, 1211/1167, 1307/1274 ms | `ShopperCrowds._scan` (`shopper_crowds.py`), called from `ShopperCrowds.update` in `advance_simulation`: 97-99 % of samples (198-272 of 227-276), inside `_distance_to_polygon` (`point_in_polygon`, `closest_point_and_dist_to_segment`). |
| Merge, 110-217 ms (about 10, consecutive during a merge) | 10 | 217/137, 113/111, 132/130, 140/115, 120/118, 130/128, 129/127, 130/125, 127/125, 134/132 ms | `protocol.underpass_of` -> `static_world.bridge_crossings` (shapely `buffer`, `intersection`, `LineString` creation, `STRtree.query`) from `_broadcast_state` / `build_state_message`: 75-95 % of samples. |
| Sync (map_sync slice) | 2 | 47/36, 40/23 ms | `MapStreamer._advance_sync` -> `map_sync_steps` -> `trains.rebuild_steps` -> `train_timetable.match_timetable` / `_project` / `station_along` (one slice over its 4 ms budget). |
| Chunk resend/encode | 2 | 36/35, 37/36 ms | `_stream_map_chunks` -> `ChunkIndex.encoded` -> `protocol.encode` -> json `iterencode` (a chunk encoded in the tick, 2-20 ms). No tick over 33 ms came from `_apply_map_growth` (resend loop, prune) in this run. |
| Tile fetch (PBF read) | 4 | 45/13, 33/16, 33/15, 36/21 ms | Ordinary tick work; wall is 1.6-3.4 x CPU: the tick thread waited for the GIL (fetch thread parsing the PBF). A gen-1 GC of 9-18 ms sits in two of them. |

## The 1.0-1.3 s ticks
- `ShopperCrowds._scan` re-runs whenever `len(pedestrians.buildings)` or `len(sceneries)` changes, i.e. after every
  merge: for each supermarket/hypermarket building it measures the distance from the centre and every outline point
  to every parking lot (`_distance_to_polygon`, pure Python), all in one tick (`update` runs it at most every 5
  game seconds, but the scan itself is not sliced). Its cost scales with stores x parking lots x outline points,
  so it grows with the loaded area.
- Tick thread CPU is 96-99 % of wall in all seven: not GIL wait, not the `map-growth` rebuild thread, not
  `integrate_completed_tiles`, not `_apply_map_growth`.
- All seven fall in the merge and sync/building stages, which matches the step 1 pattern (1.0-1.4 s ticks, 1-3 s apart).

## The 110-217 ms merge ticks
- `underpass_of` caches on `(len(ways), len(rails))`. The merge adds ways in slices, so the key changes in consecutive ticks and
  `bridge_crossings` (all deck x road intersections with shapely) is recomputed per tick, about 110-140 ms CPU each.
  Not a sync slice, but it runs in `_broadcast_state`, every tick of the merge.

## GIL answer
- Long ticks (shopper scan, bridge crossings): CPU about equal to wall; the tick thread was running, not waiting.
- Fetch-stage ticks (33-45 ms): waiting for the GIL (CPU 13-21 ms); this is the PBF read contention and is out of
  scope unless step 3 needs it.
- The map-growth rebuild ("lights 4.1 s and 8.3 s") produced no tick over 33 ms in this run.

## What step 3 should fix
1. `ShopperCrowds._scan` (the 1.0-1.3 s ticks): do not rescan all stores in one tick after each merge (rescan only the new
   buildings/lots, or slice it under the tick budget).
2. `protocol.underpass_of` / `bridge_crossings` (about 130 ms per merge tick): do not recompute the whole world per
   merge slice.
3. Small: `trains.rebuild_steps` slice over budget (47 ms), chunk encode in `_stream_map_chunks`.
Raw log: scratchpad `p2/p2.server.log` (PROF lines); analysis script `p2/an.py`.
