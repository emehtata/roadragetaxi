# Fix terrain showing through 3D road surfaces

Investigate and fix the issue where terrain intermittently becomes visible through road surfaces in the Godot 3D renderer.

This is a geometry correctness issue. Do not hide the symptoms with arbitrary global height offsets or by changing terrain rendering settings without identifying the cause.

## Agent responsibilities

- **Spec-writer:** Inspect the current implementation, identify likely causes and produce a technical investigation and fix specification. Do not modify implementation code.
- **Implementer:** Implement the approved fix in small, atomic commits.
- **Tester:** Independently reproduce the issue, verify the fix and check for regressions.

## 1. Investigate the geometry

Inspect the actual current implementation, including:

- Terrain mesh generation and height sampling.
- Road mesh generation, vertex positions and triangulation.
- Road width and cross-section geometry.
- Terrain and road coordinate transformations.
- Terrain interpolation and road elevation calculations.
- Chunk boundaries and mesh update/rebuild logic.
- Bridge, tunnel and other non-ground-level road geometry.
- Depth-buffer behaviour and material settings.

Trace how a road vertex obtains its elevation and compare it with the terrain elevation at the same world position.

Do not assume that the road and terrain currently use the same height source or interpolation method. Verify this in code.

## 2. Identify the actual failure mode

Determine whether the visible problem is caused by:

- Actual terrain penetration through the road mesh.
- Small gaps between adjacent road mesh segments.
- Incorrect road-edge elevation.
- Incorrect triangulation or missing triangles.
- Z-fighting between nearly coplanar surfaces.
- Chunk boundary mismatches.
- Incorrect handling of bridges, tunnels or map levels.
- Mesh updates that temporarily or permanently leave inconsistent geometry.

Add temporary diagnostic visualisation if necessary. For example, visualise road and terrain heights at corresponding positions and highlight locations where terrain is above the road surface.

Record the exact reproduction scenarios and screenshots.

## 3. Implement a geometrically correct solution

Requirements:

- At-grade roads must follow the terrain consistently without allowing terrain to penetrate their visible surface.
- Road edges must be handled correctly, not just the road centreline.
- Adjacent road segments must connect without visible gaps.
- Chunk boundaries must not introduce height discontinuities.
- Bridges must follow their deck elevation rather than being forced to terrain elevation.
- Tunnels and other special road levels must retain their correct behaviour.
- Any small render-only separation between road and terrain must be justified, minimal and consistent with the game's world scale.
- Do not modify authoritative server-side physics, collision or simulation behaviour to solve a rendering problem.
- Avoid rebuilding road or terrain meshes every frame.

Do not simply raise every road by an arbitrary amount. That could create floating roads, especially on bridges, uneven terrain and road edges.

## 4. Test properly

Use named, real-world locations in the existing visual test scenarios. Do not create arbitrary random vehicle positions.

Test at least:

- Flat urban roads.
- Roads on uneven terrain.
- Roads with noticeable cross-slope.
- Curves and intersections.
- Road segment joins.
- Terrain chunk boundaries.
- Bridges and elevated roads.
- Tunnels, if supported by the current renderer.

Inspect the road from multiple camera angles, including the new third-person perspective and the top-down view.

Test both stationary and moving scenes. Check whether the problem appears during chunk loading or mesh updates.

Capture before-and-after screenshots from identical positions and camera angles.

## 5. Performance and regression checks

Measure the effect of the fix on:

- Mesh generation time.
- Mesh update frequency.
- CPU and GPU frame times.
- Draw calls and rendered geometry.

Ensure that the fix does not introduce continuous mesh rebuilding or unnecessary per-frame calculations.

Verify that terrain rendering, road markings, navigation routes, bridges and the existing camera modes still work correctly.

## 6. Delivery

Provide:

1. Root cause, supported by code-level evidence.
2. Explanation of the chosen fix.
3. Atomic implementation commits.
4. Reproduction and regression test results.
5. Before-and-after screenshots.
6. Any remaining limitations.

Do not create or push Git tags.

Do not declare the issue fixed solely because one screenshot looks correct. The fix must work across the different road and terrain scenarios listed above.