# Cozy Cars GLB fleet

## Goal

Use fitting Grab3D Cozy Cars models as the primary 3D passenger-car bodies, including the taxi, and replace their generated body appearance with authored kit geometry. Normal play already uses GLBs; `car_arrays()` is the explicit unshaded/2D compatibility path and must not be mistaken for the normal renderer.

## Files to change

- `godot/assets/vehicles/cozy_cars/`: selected unchanged GLBs, required imports/textures, original manifests/notices, full CC0 text and measured provenance; reuse the existing props Station Wagon GLB when practical.
- `godot/assets/vehicles/SOURCES.md`, `tools/license_inventory.json`: selected mappings, hashes, measured bounds, source parts and runtime adaptations.
- `godot/buildings_3d.gd`: primary car mappings, cached merged surfaces/material handling, source orientation/scale and attached live details.
- `godot/entity_layer.gd`: only if a minimal model-aware call is needed; retain server identity/body-style selection and compatibility drawing.
- `godot/i18n.gd`, `godot/startup.gd`: displayed Finnish/English/German kit/source/CC0 credits.
- `godot/tests/cozy_cars.gd`, `godot/tests/manifest.txt`, affected existing car tests: source, fit, lamps, taxi roof/sign and pooled lifecycle regressions.
- `godot/visual_test.gd`, `tools/visual_scenarios.json`: named mapped day/night/chase scenarios with final kit-mesh readiness.
- This spec and all audit reports/screenshots remain local; stage only implementation/assets/provenance/checks and preserve unrelated shared-tree edits.

## Behaviour / acceptance criteria

1. Inspect the exact kit at `https://grab3d.com/kits/cozy-cars/` and its official API. Sedan/Hatchback/SUV/Pickup Truck/Taxi/Delivery Van slugs belong to Cozy Vehicles, so do not silently substitute that different kit. Select Cozy Cars candidates: saloon→Electric Car, city_car→Compact Car, hatchback→Rally Car, estate→Station Wagon, sports→Coupe, suv→Off-Road 4x4, pickup→Vintage Truck; assess panel_van→Minivan only if its body/doors still represent the existing cargo-van role. Retain the existing GLB for any rejected match and report its reason.
2. Reference source W/L/H metres and triangles: electric-car 1.915/4.532/1.450,17,770; compact-car 1.755/3.724/1.483,17,338; rally-car 1.896/4.393/1.690,19,726; station-wagon 1.896/4.664/1.647,19,308; coupe 1.815/4.697/1.370,16,856; off-road-4x4 2.145/4.960/2.530,19,882; vintage-truck 1.980/5.444/2.020,19,709; minivan 2.087/4.814/1.891,19,947. Confirm actual imported bounds, parts, materials and source forward axis before selection.
3. Wire selected models into actual `car()` calls for NPCs, parked cars and player taxi in the default shaded view, at every existing distance. Change primary mappings rather than adding random variants or unused imports. Keep stable `CAR_SHAPES` selection, existing model kind keys and server vehicle dimensions/identities; no new vehicle kinds or traffic behavior.
4. Preserve authored proportions with one uniform scale per placement, fit the simulated footprint and document legitimate mirror/accessory overhang. Reject candidates that require more than 15% horizontal size discrepancy or visibly distorted/incompatible silhouettes. Feet/wheels use source ground zero and existing road/deck elevation plus wheel pitch/roll; no backward, floating, sunken or miniature cars. Keep source GLBs unchanged and retain all selected child parts, surface attributes and textures.
5. Adapt existing material-name assumptions to measured kit materials. Clone per pooled instance only for live paint/glass/lamp overrides; keep nonpaint texture detail and never recolor wheels, glazing or trim with the body. Preserve assigned taxi paint; keep source interior only where it stays inside a hollow cabin and does not protrude through roof or glazing. Document intentional source-part exclusions, with geometry checks.
6. Preserve head/tail/brake/reverse/left/right signal states from existing `LAMPS_*` bits, taxi free/occupied roof-sign states and headlights' existing server-driven behavior. Kit lamps cannot glow while off. If lenses are baked into a body atlas, retain the existing small live overlay path with measured source attachment points; avoid a new full lighting framework. Signs and overlays contact the selected body and follow its complete tilt/elevation transform without duplicate or floating parts.
7. Keep the explicit `--outdoor-2d` view and `car_arrays()` compatibility drawing intact. Normal shaded car bodies use kit GLBs; small state-dependent lamps/sign geometry is allowed. Preserve other live vehicle models, static camping props, map layers, collisions and simulation. No law/priority decision moves to Godot.
8. Reuse cached material-merged meshes, LODs and existing instance pools; no per-frame source instantiation/mesh rebuild. After warm-up, repeated frames reuse nodes and preserve distinct paint/light state. Run the same native-GPU dense-traffic scenario before/after; investigate a p95 regression over 10% before completion, without adding caps or dropping visible vehicles.
9. For every shipped source retain exact page/download URL (`https://grab3d.com/dl/<slug>/<slug>.glb`), retrieval date, unchanged SHA-256, original manifest/license notice, full CC0 legal text, measured bounds/counts and runtime selections/transforms. Credits name Cozy Cars/Grab3D/CC0 in fi/en/de. Ship no unused candidates and preserve the existing static wagon resource.
10. Add `cozy_cars_fleet_day` and `cozy_cars_fleet_night` at an existing mapped vehicle-lineup scenario location, plus a taxi chase scenario. Readiness must verify each selected primary model in the final visible pool, source part/material correspondence, useful on-screen size, ground/heading/attachment checks and authoritative light states. Cover every selected body style in inspectable captures, plus taxi front/rear, dark lamps, brake/indicator/reverse and slope/deck placement; do not use a wide screenshot where cars are only a few pixels.
11. Inspect passing named screenshots, isolated front/side/rear views and all translated credits. Run focused car/lighting/fit/pool checks, retained vehicle/camping controls, relevant licence/manifest/vehicle-definition checks and `make check`; record unrelated pre-existing broad-suite failures precisely. Follow `docs/visual-testing.md`; an unready screenshot never counts. Ship only after independent tester PASS.

## Tests to add

- `godot/tests/cozy_cars.gd::test_primary_models_use_kit_sources`: selected production mappings and source triangles/parts/materials, fails on old/generated bodies or unused imports.
- `::test_car_fit_heading_ground_and_attachments`: scale/aspect, body forward axis, wheels, roof sign, lamp contact and full slope/deck transform; fails on distorted/backward/floating models or detached details.
- `::test_live_material_states_and_pool_reuse`: off/on/brake/reverse/side indicators, taxi sign states, separate per-car paint and stable node/mesh counts across repeated/mixed frames; fails on glowing off lamps or shared-state leakage.
- `::test_source_credits_and_compatibility`: hashes/CC0/inventory/displayed fi/en/de credits plus explicit 2D and retained vehicles/camping controls; fails on source drift, attribution gaps or changed compatibility behavior.
- Update source-specific `taxi_model_parts.gd`/windscreen/size tests only where selected mappings change their assumptions; retain old-source repair coverage and meaningful roof/glass acceptance.

## Out of scope

New spawners, traffic/parking rules, physics/collision dimensions, door/wheel animation, a new variant framework, interior gameplay, replacing trucks/buses/trams/two-wheelers, bulk kit import and unrelated procedural scenery.
