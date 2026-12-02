# Selected-home floor plans

Choose a home with the existing **H** action while stopped in a detached house's
yard. Open **Esc → Home floor plan** to inspect it. **Back / Esc** returns to the
pause menu; Resume returns to driving. On foot at any house's front door, **E**
opens its generated 3D interior; **H** inside makes that house home; **E** at the
front door inside goes out again (see "Entering the home" below).
The UI and errors support English, Finnish and German.

## Architecture audit and implementation

- `osm/build.py` imports `Building.points_m`, bounds, house type, address and
  entrances. `Building` does not retain OSM object IDs. Generated house parking
  already identifies its source building by bounds rounded to centimetres
  (`parking._house_parking_key`). Home selection reuses this identity rather than
  changing the importer, caches or exterior chunks.
- `home.py` already saves a yard position and heading per city, either in the
  career homes file or the gig save slot. It now adds an optional `building_key`.
  Existing positional saves still work and acquire a building key when their
  loaded house is first inspected. Clearing homes clears the key too; ordinary
  save-slot writes preserve it. Selection validates the actual house polygon and
  keeps the previous home when validation fails.
- `SimulationServer` resolves the house through the existing building grid around
  the saved yard. A generated parking bay's source key takes precedence over a
  nearer neighbour. It never substitutes a neighbour for a saved building key.
- The existing newline-delimited JSON protocol carries an optional strict boolean
  `home_interior` on a command envelope. The server replies once to that connection
  with `{"type":"home_interior","version":1,"plan":...}`. Layouts are not added
  to recurring state or world-chunk messages.
- `interior.py` owns generation independently of Godot. Shapely was already a
  project dependency. The footprint is validated and normalized, translated into
  local metres and aligned temporarily with its longest bounding-box axis. A
  straight hall divides clipped wings into connected, non-overlapping rooms.
  Doors remove openings from the shared wall linework and swing into their
  destination room. Furniture candidates must fit the room and clear doors,
  other furniture and routes from the doors to a room's interior point.
- The seed uses SHA-256 of the existing building key and generator version.
  A bounded eight-entry cache includes the complete normalized footprint,
  entrance and generator version, so changed source geometry regenerates a plan.
  Generation happens only on request, with at most six wing rooms and bounded
  furniture candidates. No geometry work is added to normal frame updates.
- `startup.gd` adds the action to the existing pause menu. The separate
  `home_interior.gd` Control uses the shell's foreground CanvasLayer, simple
  procedural furniture shapes, room colours and a numbered legend. It uniformly
  scales the complete plan and flips the map's north-positive Y for Godot.
  While waiting for the reply, the shell polls the paused `SimClient`; it does
  not change its processing mode, the game camera or the game's pause state.
  Held driving keys are cleared before opening. Closing is safe during loading,
  after an error, or after a lost connection.

## Changed files

- Generation and persistence: `src/theroadragetrip/interior.py`, `home.py`,
  `server/__init__.py`, `localization.py`.
- Presentation and transport: `godot/home_interior.gd`, `startup.gd`,
  `sim_client.gd`, `i18n.gd` and the new Godot script UIDs.
- Checks: `tests/test_home_interior.py`, updated home fixtures in
  `tests/test_home.py`, `godot/tests/home_interior.gd`, and its `Makefile` entry.

## Validation (2026-10-28)

- **139 Python tests passed** across home/interior, save-slot, protocol,
  headless-server, home preparation and client/server integration suites.
  Geometry cases include rectangular, irregular convex, concave, tiny, narrow,
  U-shaped, rotated, reversed-winding, invalid and non-finite footprints.
  Checks cover deterministic regeneration, changed seeds and geometry/version
  cache keys, room coverage and overlap, room connectivity, door openings and
  swings, furniture containment and clearance, and furnished bedrooms.
- A real loopback TCP test selects a house through H, persists its identity and
  receives its generated plan through the actual server dispatch and transport.
- **3,522 Godot checks passed** with isolated temporary user data. The broader
  existing suite still reports shutdown resource leaks and synthetic input
  diagnostics; these are not introduced or fixed here.
- The dedicated Godot lifecycle script passed: menu discoverability, missing-home
  guidance, connection failure, Esc and Back, cleared driving keys, unchanged
  camera and client processing mode, and return to the pause menu and game.
  It is included in `make godot-test`.
- Rendered and visually inspected rectangular, concave and compact Python-generated
  plans in the real viewer at **1280×720 and 800×600**. Screenshots are in
  `/tmp/rrt-home-{rectangle,concave,compact}-{1280,800}.png` for this session.
  Also started the real sample-map Python server and Godot game and inspected
  night/day exterior screenshots. Rendering used Linux Godot 4.7.2 with Mesa;
  no native GPU performance claim is made.
- Python static analysis and `git diff --check` passed.

## Intentional limits

Generator version 4 adds a ground-floor layout based on the supplied Finnish
L-shaped house reference. Suitable orthogonal L footprints get an inner-corner
vestibule, a short central hall, bedroom, bathroom and walk-in closet in the
cross-wing, and an open kitchen/living area along the long wing. A separate
stair area is reserved beside the vestibule; it has no stairs or upper-floor
transition yet. Room labels support English, Finnish and German.

The template rotates with the footprint and uses the existing door-clearance,
furniture and wall generation. It requires enough space for a 1.5 m hall,
3.5 m bedroom width and usable service rooms. Very small or strongly irregular
L shapes keep the previous layout fallback. The new generator version regenerates requested
plans, including furniture placement; saved home selections are preserved.

Generator version 5 also fits real compact L-shaped house footprints
(three mapped houses, kept without their location). Shape matching
allows up to 25 cm wall deviation and 2% area difference from an ideal L;
rooms are clipped to the original footprint, so this does not straighten or
replace the mapped exterior. Both mirrored arrangements are considered.
Compact layouts retain the vestibule, short 1.5 m hall, open kitchen/living
room, 3 m wide bedroom and bathroom; they omit a separate closet and stairs.
The bathroom is 2.6 m deep to leave room for the door, toilet and sink.

`tests/test_home_interior.py` keeps their shapes in local metres. Regression
checks exercise all three through the server's selected-home and indoor plan
paths, including rotated and mirrored footprints. Generated plans are also
fixtures for the Godot floor coverage, collision, spawn and first-person checks.

These are generated ground-floor concepts, not surveyed interiors. A footprint
that cannot support the straight hall receives an open-layout fallback; an
extremely small house may have no furniture. There are no additional floors,
physics or NPC interior activities.

The house must already exist in the loaded map. An unloaded or changed home
shows guidance instead of fetching more map data. Its identity follows the
existing parking key: changed bounds require selecting the house again, and
coincident duplicate footprints share that identity. Persisting OSM object IDs
would require a separate importer/cache migration.

The automated network test and visual fixture/lifecycle tests exercise separate
parts of the flow. A human driving to a real OSM house, selecting it, quitting and
reopening its viewer has not been manually exercised in this session.

Ponytail was used to keep this within existing home, save, geometry and UI
systems. Graphify was requested but no executable, skill, connected tool or local
installation was available; references and callers were traced directly with
repository searches instead. Shared Godot skill symlinks were broken; the local
`godot-shot` workflow was available and used.

## Entering houses

**Decision: the server owns the door, the client owns the walk.** Being indoors
changes what the simulation may do with the player, so it is server state
(`SimulationServer._inside` = (house, front door), sent as
`state.home_door = {indoors, available, is_home}`). The walk itself only moves
the player figure over a static plan; nothing in the simulation reads it, so it
stays in Godot (`home_first_person.gd`, `home_player_3d.gd`) instead of adding interior coordinates to the
server's player.

- **Any house:** `home.house_plan` gives every house (`_building_is_house_by_tag`)
  its plan, with the front door toward the mapped entrance nearest its yard bay,
  else the bay, else the generator's own choice: the same door whether or not it
  is home. The plan's `origin` maps the door to the map; doors are cached per house.
- **In:** command flag `home_door` (E, one press). The server allows it on foot,
  outside, within `DOOR_REACH_M` (2.5 m) of a house's front door (the nearest one).
- **Indoors:** the map player waits at the door: walking, F (taxi) and R are
  ignored; the world runs on as usual. The client opens an isolated 3D world with a
  CharacterBody3D, mouse look and WASD movement. Walls, furniture, floors and
  the front-door threshold have real collision. The capsule radius is 0.30 m.
- **H indoors:** this house becomes home (replacing a home asks first: H again).
  The taxi's home spot is its yard bay, or the doorstep without one; the building
  key is saved as before.
- **Out:** E within 0.9 m of the front door inside; the server puts the player on
  the doorstep 1 m outside, facing away, still on foot. There is no other way out.
- **Keys:** keys are matched by keycode in `main.gd` (no InputMap actions), so E
  follows that convention. On foot E had no use; it is sent only when the server
  says a door is in reach, or from inside at the door.
- **Prompts:** "Press E to go in" ("to enter home" at home) leads the on-foot hint
  while in reach; inside, the hint names E at the door and, if not home, H.
- **Cost:** one bounded building query around the player per broadcast while on
  foot, cached doors; the plan is requested once per visit; shared source meshes/materials are cached,
  per-visit furniture/world/controller nodes are freed on exit. The opaque interior
  suspends the covered exterior world's drawing and restores its previous visibility
  on exit; streamed map data and simulation continue normally. Collision is
  handled by the interior physics world.

Generator version 2: real Oulu family houses of 76-83 m² came out as one open
room (a 30 m² wing got one room, three in all), and one whose hall ends had no
straight wall too. Wings of 24 m² or more now split in two, and the front door
may open into the outer room nearest the entrance.

Checks: `tests/test_home_door.py` (in the taxi, out of reach, any house opens and
`is_home` tells home apart, the doorstep after leaving, repeated visits, H inside
with and without a bay and its confirmation, frozen movement through the real
tick, plan origin), `tests/test_home_interior.py`'s real footprints, and
`godot/tests/home_first_person.gd` and `home_interior_3d.gd` on 35 generated plans
(spawn, floor, walls/lintels, furniture fit/collision, movement/input, pause, failure
rejection and cleanup).
Rendered and inspected at 1280×720.

Not exercised: a human walking a real save into a real OSM house end to end.


## Phase 5: supported 3D interiors (2026-12-01)

3D gameplay interiors are always used. The pause-menu `home_interior.gd` floor-plan
viewer remains an intentional read-only UI: it has no player/controller or gameplay fallback.
The former walkable `home_walk.gd` has been removed; `home_plan.gd` only validates plan
geometry and locates the front door for the first-person view.

A missing/malformed/error plan, a ten-second loading timeout, or an unsafe capsule
spawn keeps the exterior visible, clears held movement, shows a localized failure
notice, and sends one existing `home_door` exit command. Exterior input resumes only
after the server acknowledges outdoors. A rejected request cannot retry every frame.
Disconnect frees the interior and releases mouse capture; reconnect can request a fresh plan.

Every authoritative furniture footprint has grounded 3D geometry and a matching collision
envelope. Five fitting Cozy Home sources replace the existing bed/sofa/wardrobe/shelf/toilet
kinds, retaining all source parts and materials under uniform scale. Their fixed five-scene
cache starts on background resource threads when an on-foot player is near mapped house doors;
outdoor startup and ordinary outdoor travel do not load or retain these model textures. This
keeps first entry responsive while presentation waits for completion instead of blocking on the
first GLB/texture read. Other kinds use simple
3D geometry within the same plan footprint. The bathroom-sink kit piece includes a wide
vanity/mirror; fitting it to the small server sink footprint lowers the basin too far, so it
is rejected. The Kitchen Table Set combines chairs with its table and does not match the
independent table/chair rows. Sources, hashes and CC0 notices are retained with the assets.

Runtime fitting uses the polygon's longest edge as local +X and its centre as
`(map_x, 0, -map_y)`. Bed and toilet sources rotate 90° about Y; other selected
sources use their original orientation. A 180° turn when needed faces the authored
front toward the room label point. Every source part uses the same positive uniform
scale `min(footprint_width / source_width, footprint_depth / source_depth)` after
that rotation. The source AABB is centred in X/Z and its lowest Y is placed at zero.
For the ordinary server footprints this gives approximately: bed 0.776×, sofa 0.944×,
wardrobe 0.965×, bookshelf 1.115× and toilet 1.008×. Rotated plans keep the same fit.


Settings loading erases only `graphics.buildings_3d` and `experimental.interior_3d`,
persists the migrated config, and preserves unrelated sections, home/save files and HUD
layout. There are no persisted camera-mode keys: `CameraModes.mode` is session state and
starts at the supported third-person default; top/chase/eye switching is preserved.
Both mouse sensitivity controls now live in Gameplay. Shadows are independent.
`--outdoor-2d`, `--buildings` and `--outdoor-3d` are retired with nonzero actionable
errors before server startup; `make run-2d` directs callers to `make run`.
