# Startup gate: all 9 startup tiles prepared before driving

## Goal
The player cannot start driving until the 3x3 tile window around the start point is loaded on the server
and its chunks are drawn on the client. Today, startup can let the player in with tiles still missing.

## Current state (verified)
- Server: `server/map_sync.py` `prepare_initial_window` waits for the initial 3x3 window
  (`autofetch.start_initial_tile_streaming`), but it gives up after `INITIAL_PREPARE_TIMEOUT_S` (190 s)
  without an error ("continuing in gameplay"). It also returns at once when the fetch is already pending.
  It is called from `server/__init__.py` (~309) with progress stages "tiles" and "merging".
- Client: `startup.gd` already shows the "startup_" + stage text (`startup_tiles`, `startup_merging`) from
  the status file. `_server_connected` hides the loading panel as soon as the socket connects, before any
  chunk is built. `main.gd` computes `map_ready` (`_chunk_queue` empty and `chunk_count() > 0`) only for the HUD.
- The menu warm-up (`shader_warmup.gd`, `buildings_3d.gd` `prepare_model` / `prepare_fixed_models`) runs before
  the start, separate from this gate.

## Definition of "prepared" (the smallest one that matches the request)
A start is prepared when both of these hold:
1. Server: all 9 tiles of `active_tiles(start_tile)` are in `loaded_tiles` and merged, and map sync is done.
2. Client: every chunk the server sends at start has been built. That means `_chunk_queue` is empty, there
   is at least one chunk, and the chunk under the taxi plus its 8 neighbours are present.
The client draws only chunks within `LOAD_RADIUS`, not all 9 km², so "tile prepared on the client" means
"its chunks in reach are built". No extra warm-up is added per tile; the menu warm-up covers models and shaders.

## Where the gate sits
- Server: if the window is not merged when `prepare_initial_window` reaches its deadline, the server
  reports stage "error" with a tile-load message instead of continuing. The startup screen already shows
  errors. If the fetch is already pending, the function waits for it instead of returning.
- Client: `startup.gd` keeps the loading panel up after the connection, showing the stage `startup_building`
  (a new i18n key in every shipped language, with progress = built chunks / sent chunks), until `main.gd`
  reports that the start is prepared (a new signal or method, e.g. `func start_prepared() -> bool`). Until
  then `main.gd` sends no engine start or drive input.
- Automated runs (`--bench`, `--screenshot-drive`, `--visual-test`, headless): they wait at the same gate
  before driving. `_screenshot_drive` and the bench timers start when the gate releases.
- Cached start: the same gate applies. With every tile in the cache it releases as soon as the chunks are
  built, so there is no fixed delay.

## Files to change
`src/theroadragetrip/server/map_sync.py`, `src/theroadragetrip/server/__init__.py` (error stage),
`godot/startup.gd`, `godot/main.gd`, `godot/i18n.gd` (`startup_building`, all languages).

## Acceptance
1. In a cold start, the engine or drive command is not sent before all 9 tiles are merged on the server and
   `start_prepared()` is true. Log both timestamps; the first drive command comes after both.
2. The gate releases within 1 s after both conditions hold, and the panel hides then, not when the socket connects.
3. A tile load that never finishes ends in the startup error screen, not in gameplay with missing tiles.
4. A cached start releases without any added fixed wait.
5. Startup time is reported in two parts: the menu warm-up (the accepted 1.4 s + 1.45 s, unchanged and
   not counted here) and the new gate wait, measured from connection to release. Record both, for one cold
   start and one cached start, in the PR.

## Tests to add
- `tests/test_map_sync.py::test_initial_window_waits_for_pending_fetch` and
  `::test_initial_window_timeout_is_error`: these fail today (early return; silent continue).
- `godot/tests/startup_gate.gd::test_no_drive_before_start_prepared`: feed chunk messages one by one. Assert
  that `start_prepared()` is false and no engine command is sent until the last one is built. This fails
  today because driving is allowed as soon as the connection is up. Run with `XDG_DATA_HOME=$(mktemp -d)`.

## Minimum test plan
- The three tests above, plus `tests/test_tile_streaming.py` (regression guard).
- Real play: one cold start and one cached start with `godot-shot --screenshot-drive 10`. Inspect the
  loading-panel screenshot during the gate and the first driving frame (road and chunks present).
- No full suite: 5 files, but no protocol or shared-rendering change.

## Out of scope
Changing the menu warm-up, the tile size or the window size, and streaming after the start.
