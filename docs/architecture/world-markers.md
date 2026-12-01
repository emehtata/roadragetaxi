# World markers and effects (phase 4 of remove-legacy-world-renderers)

## Effects in the shared world
`godot/world_fx_3d.gd` is one batched, unshaded, vertex-coloured, depth-tested mesh per effect
(`Buildings3D.fx(name)`), rebuilt by its owner: ripples, splashes, mud, halloween yard
decorations, ghosts, Christmas bulbs, flagpoles and flags, bonfires, fireworks, knocked posts,
target rings, customer dots, the booked-passenger arrow, vomit, shoe prints, balls, pucks, golf
pin and ball, pedestrian reflectors. Text in the world (protest banner, roadworks speed signs) is
`Label3D`. Because they are ordinary 3D meshes, bridges, roofs and terrain occlude them from the
top-down, chase and eye cameras. Already 3D before phase 4: vehicles, trains, ferries, people,
animals, tyre tracks, exhaust smoke, roadworks, route ribbon, precipitation, headlight beams (spot lights).

## Markers
Route ribbon: a 3D mesh. Labels, house-door marks, the target tag, speech bubbles, bus numbers
and the off-screen target arrow are screen-space Controls / CanvasLayer items placed by
`Buildings3D.project_marker` (the live Camera3D) from the top-down, chase and eye cameras.
Occlusion policy: navigation and interaction markers (door marks, target tag, off-screen arrow) are
intentionally drawn over the world (they must be found through walls and traffic) and are not depth tested;
they are dropped when the point is behind the camera, off the screen or the player is underground.
Map labels are occluded by buildings in the eye and chase cameras: `Labels.building_hides` drops a label
when a cached building footprint on the camera-to-label line is taller than that line there (the building
holding the label never hides it); the top-down camera is exempt. Footprints ignore roofs and upper floors,
so the check is conservative. Labels also thin out by pixels per metre at the label (distance). Picking
(`EntityLayer.entity_at`) uses the same projection with the body's own road/deck or rail elevation.

## Audio audit
Placed sounds are `AudioStreamPlayer2D` (audio_manager, animal/car/nightclub audio). Godot places the
2D listener at the viewport centre through the canvas transform, which `WorldCamera.apply()` keeps
equal to the map camera, so panning and distance fade and node lifecycles are unchanged. They are
not deleted; `world_camera.gd` stays for them until a 3D-listener migration is justified.
