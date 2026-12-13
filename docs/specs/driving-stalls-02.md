# Driving stalls 02: long server ticks while the map merges, syncs and rebuilds

## Goal
The user reports many stalls while driving, with the notice "loading map... preparing roads and traffic".
Cause class (step 1): long **server ticks** around a tile load. Step 2 profiled them. Step 3 fixes each
proven function in a way that holds for every city and every tile load, with no constant tuned to one city.
The missing-world hole (Part B of `driving-performance-stalls.md`) is out of scope.

## Step 1 result (`.github/performance-analysis/driving-stalls-02-capture.md`)
- Real play with `godot-shot`, `--bench 60 --screenshot-wait 2`, three cities, 1, 1 and 6 tile loads. The start
  was not 600 m from the edge, because tiles load on a look-ahead. A throttle-only drive crashed in about 10 s,
  so the runs used a lane-assist test flag (11 m/s). Four poses never reached a load and are not counted.
- Server ticks over 33 ms: fetch 69 (one city, PBF read contention), sync 53, rebuild/resend 20, merge 16,
  spawn 0, other 1.
- 12 ticks took 1.0-1.4 s, during merge, sync or building.
- Client frames over 50 ms came only in one city, and from present, entities_draw and time_physics; none came
  from chunk building or spawn.

## Step 2 result (`.github/performance-analysis/driving-stalls-02-profile.md`)
This is **one profiled run** (one city, lane assist). Each cause is proven there, but the shares are from that
run only.
1. `ShopperCrowds._scan` (`shopper_crowds.py`, called via `update` in `advance_simulation`) is 97-99% of the
   7 ticks of 1.0-1.3 s.
   - Its cache key includes `len(buildings)` and `len(sceneries)`, so it re-runs in full, in one tick, after
     every merge.
   - It is pure-Python distance from each supermarket to every parking polygon (`_distance_to_polygon`).
   - CPU time equals wall time, so it is not waiting for the GIL.
2. `protocol.underpass_of` → `static_world.bridge_crossings`, from `_broadcast_state`: shapely buffer and
   intersection, 110-217 ms per tick, about 10 ticks in a row. Its cache key is `(len(ways), len(rails))`,
   which changes on every merge slice.
3. `trains.rebuild_steps` → `match_timetable` → `_project`: one sync slice runs past its 4 ms budget (40 and 47 ms).
4. `ChunkIndex.encoded` (JSON encoding) inside the tick: one chunk encoded in-tick (36 and 37 ms).

## Step 3: fixes (one commit each; recommended order 1, 2, 3, 4 by tick time removed)
Every fix keys its caches on map content or the map revision (`get_map_revision()` or the synced
revision), not on list lengths or `id()`. Each keeps work per tick within the existing budget.

1. **Shopper scan.**
   - Make it incremental: on a merge, compute only the new supermarkets and the parking near them, using
     the existing spatial grid or a bbox prefilter instead of all parking.
   - Run that work in budgeted slices across ticks (or off the tick in the chunk worker process), keeping the
     old result until it is done.
   - Test: `tests/test_shopper_crowds.py::test_merge_rescan_within_tick_budget`. Merge a tile into a fixed
     sample map; no single `update` call takes over 4 ms, and the final crowds equal a full scan. Fails today
     (the full scan runs in one call).
   - Behaviour decision: shoppers spawn only after the sliced scan has finished (about 10-15 updates on a
     real city), not after a fixed number of updates; the old stores stay in use meanwhile. Tests loop, bounded,
     until the scan is done.
2. **Bridge crossings.**
   - Cache on the map revision, and compute once per synced revision, not per merge slice. Better still,
     compute it only for the changed area, merged into the cached list.
   - Test: `tests/test_bridge_crossings.py::test_not_recomputed_per_merge_slice`. Over several merge slices of
     one revision, `bridge_crossings` runs at most once; `underpass_of` gives the same results as before.
     Fails today (the length key changes each slice).
3. **Train timetable matching.**
   - Make `rebuild_steps` / `match_timetable` resumable, so that a slice stops at its deadline (per train or
     per projected stop), or project only the trains whose track changed.
   - Test: `tests/test_trains.py::test_rebuild_step_respects_budget`. On a fixed map with many trains, no step
     exceeds budget + 2 ms. Fails today (40-47 ms).
4. **Chunk encode in tick.**
   - A chunk that is not yet encoded is never encoded in the tick. Encode it in the map-growth worker
     (as `encode_in_reach` already does for the player's reach) or defer it to `_stream_map_chunks` within its
     budget, and resend once it is encoded.
   - Test: `tests/test_chunk_worker.py::test_apply_map_growth_never_encodes_in_tick`. Assert that no
     `ChunkIndex.encoded` miss happens inside `_apply_map_growth`. Fails if the in-tick path is still taken.

## Step 4 (decision for the user): commit the lane-assist test flag
`--screenshot-lane-assist` (about 4 lines, test-only) lets scripted drives reach a tile load. Commit it as
test tooling in its own commit, only with the user's approval.

## Acceptance (real play, godot-shot, lane assist on, two cities, two runs each)
1. During a 40 s drive with at least one tile load: no server tick over 33 ms (fetch ticks from PBF read
   contention are counted and listed separately, see Out of scope), and no client frame over 50 ms after the
   5 s warm-up.
2. While the loading notice shows: no tick over 33 ms and no frame over 50 ms.
3. The four tests above fail before their fix and pass after.
4. Behaviour unchanged: shopper crowds, underpass flags, train timetables and chunks are equal to the old
   full computation on the sample map.

## Minimum test plan
- The four new tests.
- Regression guards: `tests/test_tile_streaming.py`, `tests/test_chunk_worker.py`, plus the existing shopper
  and train tests.
- A profile repeat of the step 1 capture after all four fixes, in two cities.
- No full suite unless a fix touches the protocol message format or the tick loop.

## Out of scope
- Fetch ticks (PBF read contention, GIL wait), unless they remain over 33 ms after the four fixes. If they do,
  they need their own profile.
- Generation-1 GC pauses of 9-18 ms.
- GPU present frames in one city, and client chunk-pool latency.
