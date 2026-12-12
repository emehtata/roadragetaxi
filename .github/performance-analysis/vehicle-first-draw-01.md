# Vehicle first-draw stall 01 (Part C of docs/specs/driving-performance-stalls.md)

Method: as `tyre-track-cost-01.md` (Oulu pbf, tile loading on, native Windows Godot, `--bench 70 --screenshot-drive 40`),
with temporary timers inside `Buildings3D.place_model_car`, `Buildings3D.place_body` and `Entities._vehicle`
(not in the tree).

## C1: what the first call of a kind costs (one run, main thread)
| first draw of | merged model (`merged_model`) | materials + add node | detail body (`cozy_car_details`) |
|---|---|---|---|
| saloon / sports / pickup / station wagon / sedan (cars) | 32-36 ms | 0.2-0.4 ms | 12-15 ms |
| panel van | 41 ms | 0.6 ms | |
| bicycle / mountain bike | 34-38 ms | 0.1 ms | 0.5 ms |
| e-scooter (grab3d) | 23 ms | 0.0 ms | 0.3 ms |
| box truck | 43 ms | 0.5 ms | 0.6 ms |
| estate / suv | 28-33 ms | 0.3 ms | |
Second and later draws of the same kind: 0.0-0.3 ms. Shader/material assignment is not the cost.
Two first-use costs per kind, both in Buildings3D static caches:
1. `merged_model(kind)`: instantiates the GLB, merges its meshes and generates LODs (22-43 ms).
2. For a cozy car, `cozy_car_details` builds `_cozy_contact_meshes[kind]` with `generate_triangle_mesh()` the first time
   (12-15 ms, per kind; later detail keys of the same kind raycast against it).

## C2: fix
`Buildings3D.prepare_model(kind)` does both. `shader_warmup.gd` (run while the menu idles) calls it for every
`MODEL_SCENES` kind. Test: `godot/tests/vehicle_warmup.gd` (fails with 28 kinds unprepared before the fix; 16 cozy
contact meshes when only `merged_model` is warmed; 0 after).

## C3 / T1 after the fix (3 clean runs w1-w3, tile loading on, timers in `_vehicle` threshold 8 ms)
| run | p50 / p99 ms | worst ms | >16 ms | >33 ms | `_vehicle` calls >8 ms | LONGFRAME | tracks_draw max ms |
|---|---|---|---|---|---|---|---|
| w1 | 2.5 / 7.5 | 28.3 | 10 | 0 | 0 | 0 | 7.0 |
| w2 | 2.8 / 6.0 | 22.7 | 7 | 0 | 0 | 0 | 2.7 |
| w3 | 2.1 / 6.1 | 25.3 | 4 | 0 | 0 | 0 | 3.2 |
Before the fix with only the model merge warmed (v1): 7 `_vehicle` calls of 10-19 ms (the cozy contact mesh) and 0 frames over
33 ms in that run; before any Part C fix: 0-5 frames over 33 ms per run (`tyre-track-cost-01.md`).
Cost: the menu warm-up now takes about 1.4 s once at start-up (test `shader_warmup.gd` first_draw_ms 252 -> 1441): the
models are prepared in one block while the menu idles. Spread over frames if that freeze is not acceptable.
Remaining notes: one `tracks_draw` call of 7.0 ms in w1 (A1 asks under 4 ms; it never coincided with a frame over 33 ms).
No frame in these runs was dominated by `present` or `main_process` around a merge; any that appear belong to Part B.
