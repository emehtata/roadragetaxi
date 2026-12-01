# Autonomous investigation and resolution: Map expansion stuttering, simulation stalls and rubberbanding

You are working on the Road Rage Taxi / The Road Rage Trip repository:

https://github.com/emehtata/roadragetaxi

The latest published release is `v0.21.0beta`.

Your task is to independently investigate, diagnose, and resolve the performance problems caused by map expansion during gameplay. Work autonomously through the available `spec-writer`, `implementer`, and `tester` agents. Do not wait for user input. Make evidence-based decisions, implement the necessary fixes, and verify them.

## 1. Problem description

When the player drives into new map areas and the map expands, the game experiences:

- Noticeable stuttering and occasional freezes.
- Irregular pauses during driving.
- Rubberbanding: the vehicle may jump, snap backwards, or otherwise move inconsistently.
- An intentional vehicle movement slowdown is also present. The user dislikes this behaviour. Determine exactly where and why it happens, and whether it is connected to map streaming or a workaround for performance problems.

The goal is to make map expansion effectively seamless while driving.

**The player must not have to sacrifice normal driving behaviour because the game is loading or integrating map data.** Do not use vehicle slowdown as a substitute for fixing the underlying problem.

## 2. Architectural constraints

Preserve the existing architecture:

- Python server: authoritative simulation, game rules, world state and collision decisions.
- Godot client: rendering, presentation and client-side visual interpolation.
- The server remains authoritative. Do not move authoritative simulation or collision decisions into Godot.
- The Godot client must not gain physics or collision shapes as part of this work.
- Godot 3D rendering is the current default. Do not develop the old Pygame renderer further.
- Do not introduce BIN-based map-data architecture.
- Do not create Git tags.
- Do not publish a release.

Inspect the current repository and its actual Git state before making changes. Use the current development branch and preserve unrelated user changes. Never reset, clean, overwrite or force-push user work.

Commit coherent changes atomically. Branch pushes are permitted when consistent with the repository's existing workflow.

## 3. Agent workflow

The agents must work in this order, with clear handoffs.

### Phase A — Spec-writer: investigation and diagnosis

The spec-writer must:

1. Inspect the current implementation, not just historical performance reports.
2. Trace the complete map-expansion pipeline from detecting a new tile to the final rendered map.
3. Identify where work happens:
   - On the Python simulation thread.
   - In Python background threads or processes.
   - During network transfer and state synchronization.
   - On the Godot main thread.
   - In Godot worker threads.
   - On the rendering/GPU side.
4. Inspect existing profiling instrumentation and identify missing or misleading measurements.
5. Establish a reproducible test scenario.
6. Produce a concrete diagnosis and implementation specification.

Write the investigation and implementation specification to:

`.github/performance-analysis/map-expansion-stutter-investigation.md`

The report must distinguish confirmed bottlenecks from hypotheses. Historical measurements must not be treated as proof of current behaviour.

The spec-writer must not make speculative production-code optimizations.

### Phase B — Implementer: instrumentation and fixes

The implementer must read the specification, verify its findings against the current code, and implement the necessary changes.

If new measurements reveal that the original diagnosis was incomplete, update the specification before proceeding.

Prioritize the highest-impact confirmed bottlenecks. Do not perform an unrelated refactor.

### Phase C — Tester: independent verification

The tester must independently review the implementation and run the available tests.

The tester must specifically look for:

- Remaining main-thread stalls.
- Unbounded work hidden behind supposedly time-budgeted queues.
- Rubberbanding or state synchronization regressions.
- Changes to authoritative server behaviour.
- Memory growth and excessive retained chunks.
- Increased map-loading frequency or redundant chunk rebuilding.
- Regressions in normal driving and map streaming.

If a problem is found, return it to the implementer for correction. Repeat the test-and-fix cycle until the acceptance criteria are met or a clearly documented external limitation prevents further verification.

## 4. Investigation areas

These are important starting points, not assumptions about the root cause. Inspect the current implementation and follow the actual call paths.

### A. Python tile streaming and map integration

Inspect, among other relevant files:

- `src/theroadragetrip/osm/autofetch.py`
- `src/theroadragetrip/tile_streaming.py`
- `src/theroadragetrip/server/map_sync.py`
- `src/theroadragetrip/world_cache.py`
- `src/theroadragetrip/performance.py`

Investigate:

- Tile detection and lookahead scheduling.
- Tile fetching, cache reads and cache decoding.
- OSM parsing and object restoration.
- Tile merge and integration queues.
- Map synchronization and derived-world-structure updates.
- Tile unloading, eviction and memory management.
- Python GIL contention and garbage collection.
- Any synchronous operations that can exceed their intended time budget.

Pay particular attention to the fact that a time-budgeted queue does not guarantee a bounded execution time if one individual operation is expensive.

Inspect `_level_structures()` and other potentially synchronous map synchronization operations. Determine whether they still cause long simulation-thread stalls.

Inspect cache decoding. Background execution alone does not guarantee that Python work cannot delay the simulation thread because Python code may hold the GIL.

### B. Godot chunk construction and rendering

Inspect, among other relevant files:

- `godot/main.gd`
- `godot/map_layer.gd`
- `godot/map_chunk.gd`
- `godot/buildings_3d.gd`

Pay particular attention to the difference between worker-thread work and main-thread work.

Investigate separately:

- Chunk creation and replacement.
- `_build_2_5d()`.
- `B3.build()`.
- `B3.meshes()`.
- `_meshes_ready()`.
- Road and snow mesh construction.
- Mesh and material resource creation.
- Old chunk removal and freeing.
- Deferred callbacks that execute outside the normal chunk queue time budget.
- Unnecessary rebuilding of chunks that have already been prepared.

**Important profiling concern:** measuring `B3.build()` does not measure the full cost of creating the actual mesh resources in `B3.meshes()`. Determine whether the current performance instrumentation misses main-thread work.

Also verify whether the nominal chunk processing time budget actually covers all expensive work, including deferred callbacks.

Do not assume that moving work to a worker thread automatically makes it safe. Godot resources and scene-tree operations may have main-thread restrictions.

### C. Network synchronization and rubberbanding

Trace the complete vehicle state update path.

Determine:

- How often the server sends authoritative state.
- Whether map expansion delays state production or transmission.
- Whether the client receives state updates in bursts after a stall.
- How interpolation handles missing or delayed updates.
- When and why rubberband corrections are applied.
- Whether the vehicle's displayed position diverges from the authoritative position.
- Whether the client has stale state or queue backlog after a map expansion event.

Instrument rubberband corrections. Record their frequency, magnitude and timing relative to tile loading and map synchronization.

Do not simply increase interpolation delays or weaken server authority to hide the symptoms. Fix the actual cause wherever possible.

### D. Vehicle slowdown

Find the exact code responsible for intentional vehicle movement slowdown.

Determine:

- What triggers it.
- Whether it is related to map loading, server tick delays, client synchronization or a separate gameplay mechanic.
- Whether it modifies actual simulation speed, client-side presentation or both.
- Whether it can be removed without introducing invalid movement or synchronization behaviour.

The user does not want map loading to slow down driving.

Remove any map-streaming-related slowdown once the underlying cause has been addressed. Preserve unrelated gameplay mechanics unless there is clear evidence that they are part of the problem.

## 5. Measurement requirements

Before optimizing, establish a reproducible baseline.

Use a deterministic, valid driving scenario. Do not place the vehicle randomly in an invalid location or create artificial test conditions that do not represent real gameplay.

Where possible, use:

- The same starting position.
- The same route and driving speed.
- The same map-data source.
- The same simulation settings.
- Both cold-cache and warm-cache runs.
- At least one dense urban area and one less dense area.
- The actual Godot 3D renderer, not only headless tests.

Run a sufficiently long test to include multiple map-expansion events. Aim for approximately 180 seconds per scenario.

Record at least the following.

**Python server:**

- Simulation tick p50, p95, p99 and maximum duration.
- Number of ticks exceeding 33.3 ms.
- Longest interval between state updates.
- Tile fetching, decoding, parsing and integration durations.
- Individual map synchronization stage durations.
- GIL contention where measurable.
- Garbage collection pauses.
- Map queue lengths and backlog.

**Godot client:**

- Frame time p50, p95, p99 and maximum.
- Frames exceeding 16.7 ms and 33.3 ms.
- Main-thread time spent creating and replacing chunks.
- `_build_2_5d()` duration.
- Worker-side `B3.build()` duration.
- Main-thread `B3.meshes()` duration.
- Deferred callback durations.
- Chunk removal and freeing duration.
- Queue delays and backlog.
- Number of buildings, vertices and surfaces processed per chunk.

**Vehicle synchronization:**

- Authoritative server position and speed.
- Client-rendered position and speed.
- State update arrival intervals.
- Interpolation error.
- Rubberband correction count and distance.
- Any speed reduction triggered by map streaming.

The measurements must allow us to establish whether a particular map-expansion event causes a server stall, a client stall, a synchronization problem, or a combination of these.

Do not report only averages. Short but severe spikes are central to this problem.

## 6. Optimization priorities

Use the measurements to select the appropriate fixes.

Possible directions include, but are not limited to:

1. Split expensive map synchronization operations into resumable, bounded work.
2. Move pure data preparation away from the Godot main thread.
3. Schedule main-thread mesh and resource creation in smaller batches across frames.
4. Avoid rebuilding chunks or meshes unnecessarily.
5. Use dirty-region or incremental updates instead of repeatedly processing the entire world.
6. Improve cache decoding if it is confirmed to cause GIL contention or simulation delays.
7. Improve queue prioritization so that nearby map data is ready before it becomes necessary.
8. Prevent map expansion from delaying authoritative vehicle state updates.
9. Correct client interpolation and state handling if rubberbanding remains after server and rendering stalls are eliminated.

Do not implement all these ideas automatically. Choose the smallest set of changes that addresses the measured bottlenecks.

### Tile size must be treated as an experiment, not an assumed solution

Do not change the current tile size as the first optimization.

The current architecture uses 1,000 m world tiles and 500 m Godot chunks. Determine whether these sizes are actually contributing to the measured problem.

Changing tile size has trade-offs:

- Larger tiles can increase individual parsing, decoding, integration and rendering workloads.
- Smaller tiles can reduce individual batch sizes but increase fetching, synchronization, queue management and chunk replacement frequency.

Only perform tile-size A/B tests if the measurements indicate that tile granularity is a relevant bottleneck.

If testing alternative sizes, preserve the same physical active map area and comparable test conditions. Compare loading frequency, batch duration, synchronization overhead, memory use, rendering cost and overall gameplay smoothness.

Do not optimize one isolated measurement at the expense of the complete map-expansion pipeline.

## 7. Acceptance criteria

The work is successful when:

- Map expansion no longer causes noticeable vehicle movement pauses.
- Rubberbanding associated with map expansion is eliminated or materially reduced, with any remaining causes identified.
- Map streaming does not rely on slowing down the player's vehicle.
- Server simulation remains stable under map expansion.
- Godot does not experience large main-thread stalls when new chunks become available.
- The game continues to load new map areas correctly.
- Memory use remains controlled during extended driving.
- Existing gameplay, server authority and map correctness are preserved.

Use the existing 30 Hz simulation as the timing reference: a tick should normally complete within approximately 33.3 ms. Report actual p95, p99 and maximum values rather than claiming success based on an average.

For the client, use 60 FPS as the target reference, while reporting actual frame-time distributions and the hardware/renderer used.

If the available test environment cannot run the actual 3D renderer or reproduce the full gameplay scenario, state this explicitly. Do not claim that a headless test proves the absence of rendering hitches.

## 8. Documentation and final report

Update or create performance documentation describing:

- The confirmed root cause or causes.
- The evidence supporting each diagnosis.
- The changes implemented.
- Before-and-after measurements.
- Tests performed and their results.
- Remaining limitations and possible future work.

At the end, provide a concise report containing:

1. Root cause(s) found.
2. Fixes implemented.
3. Files changed.
4. Commits created.
5. Tests run and their results.
6. Before-and-after performance metrics.
7. Whether the vehicle slowdown was removed or modified, and why.
8. Whether tile size was changed. If not, explain why.
9. Any remaining issues that could not be verified.

Do not claim a fix is successful without measurements supporting that conclusion.

## 9. Autonomy

Work independently throughout the available session.

Do not stop after producing a diagnosis if a safe, evidence-based fix can be implemented and tested.

Do not ask the user to make routine technical decisions. Make conservative, reversible decisions and document them.

If a proposed fix is risky, unverified or likely to change gameplay behaviour, do not silently introduce it. Document the issue and choose a safer alternative.

If the root cause cannot be reproduced, improve the instrumentation and provide a precise explanation of what additional evidence is needed.

**The final objective is not merely faster map loading. It is uninterrupted, predictable driving while the world expands around the player.**