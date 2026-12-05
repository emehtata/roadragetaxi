# Crash and freeze search (no fixes)

## Goal
List the code points that can freeze or crash the server or the client. Trigger: a full freeze while
driving from a custom start on a main road. The logs show a 1005 ms server tick and "Dropping a client that stopped reading (no progress for 10 s)".

## Findings (ranked)
| # | file:line | What blocks or crashes | Trigger | Severity |
|---|-----------|------------------------|---------|----------|
| 1 | src/theroadragetrip/transport.py:187-195 | Send loop drops the client after 10 s without write progress. The client stays alive but gets no more state, so it looks frozen | Godot main thread stalls for more than 10 s (see 6-9), or the socket buffer fills during chunk bursts | High |
| 2 | src/theroadragetrip/server/__init__.py:1738-1755 | The tick loop has no tick budget. One slow `tick()` (1005 ms seen) stalls every system, and the loop only resets `next_tick` | Any hot spot below that runs inside `tick()` | High |
| 3 | src/theroadragetrip/taxi.py:1365-1383 | `passenger_waiting_position` multiplies `reach` by 4 until it passes 1e6 m. The last passes scan every way on the tick thread | Phone fare target far from any loaded road (custom start, edge of the map) | High |
| 4 | src/theroadragetrip/server/__init__.py:1532-1533 | `.result()` on the chunk executor has no timeout. If the worker process hangs, the map-growth thread waits forever and the map stops growing | Chunk worker deadlock or swap pressure on a large merged tile | High |
| 5 | src/theroadragetrip/world_cache.py:637-640, 652-655 | `.result()` on the build process pool has no timeout. Uncached areas fall back to a synchronous `fetch_func` (Overpass) | A new area with no cache. Driving into unloaded tiles | High |
| 6 | src/theroadragetrip/osm/autofetch.py:733 | `preload_region(...).result()` has no timeout | Same as 5. The autofetch thread hangs and no new tiles arrive | Medium |
| 7 | src/theroadragetrip/osm/overpass.py:265, 324-343 | 60 s HTTP timeout times the endpoint count times retries, plus exponential sleeps. Can take minutes | Overpass slow or rate-limiting | Medium |
| 8 | godot/map_chunk.gd:1418-1419 | The main thread calls `wait_for_task_completion` on a lamp task that is still running (rebuild before the earlier task finished) | Tile merge rebuilds the same chunk twice in quick succession | High |
| 9 | godot/map_chunk.gd:85-93 | Teardown waits on running building, forest and lamp tasks on the main thread (building about 130 ms per chunk) | Unloading several chunks in one frame while driving fast | Medium |
| 10 | godot/sim_client.gd:100-102, 168-170 | Waits on every parse task in flight on the main thread | Reconnect or close during a chunk burst | Medium |
| 11 | godot/sim_client.gd:108-115 | `_drain_lines` handles every complete line in one frame, with no budget for non-chunk lines | Large backlog after a stall: a single-frame spike that feeds back into 1 | Medium |
| 12 | src/theroadragetrip/npc.py:5645-5650 | `while True` over walked transit steps. Check that a deadline caps it the way 5883 does | Long walking trip in a sparse network | Medium |
| 13 | src/theroadragetrip/pedestrian.py:295 | Ring search `while True`. It ends only when `remaining` reaches 0. An empty grid or a point far away gives many rings | Point far outside the loaded grid (custom start) | Medium |
| 14 | godot/buildings_3d.gd:1119, 1862 | `while node != source` walks up parents. If the node is not under `source`, a null parent crashes | Model scene restructured or freed during import | Low |
| 15 | src/theroadragetrip/world_loader.py:194-195 | Busy wait with sleep, then `load_future.result()` with no timeout at startup | Startup with a hung loader. The menu freezes | Low |

Verified by reading at HEAD (release/v0.22.0beta): all 15 file:line ranges match the code. Nothing was run.
Notes: 12 yields once per step and the caller (npc.py:5881) bounds each slice by `slice_end`, so it is lower risk than listed (Low).
13 costs O(ring^2) cell visits per query, ending only when every non-empty cell is seen. 3 and 13 share the
trigger of a far-from-network point and are the likeliest main-thread tick stalls for a custom start (1005 ms tick).
8 is the likeliest client-side 10 s stall (blocking wait on a task) that feeds 1.

## Acceptance criteria (for the search)
1. Each finding has a file:line that exists at HEAD, a mechanism, a trigger and a severity.
2. At most 15 findings, ranked by how likely they explain the observed freeze.
3. No code changes come with this spec.

## Tests to add
None in this spec. Each fix spec adds its own regression test. For example, #3 gets a test in
tests/test_taxi.py with a target far from roads that asserts a bounded number of ways scanned.

## Minimum test plan
- Check that each listed line still matches: open each file:line at HEAD.
- Optional reproduction for 1 and 2: the drive bench at 69 m/s from a custom start on a main road.
  Look for "Server behind" or "stopped reading" in the log. No full suite and no screenshots, because no code changes.

## Out of scope
Fixes, profiling numbers, and the flaky NPC trip-cycle test.
