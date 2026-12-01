# Implement unified third-person camera with always-on mouse look

The game currently has a third-person camera. Its controls must be changed to match the conventional mouse-look behavior used in third-person games.

The camera must work identically whether the player is walking outside a vehicle or driving a taxi.

## 1. Always-on mouse look

- Moving the mouse horizontally continuously rotates the camera around the current player-controlled entity.
- Moving the mouse vertically adjusts the camera elevation.
- No mouse button should need to be pressed to rotate the camera.
- Do not use right-click, left-click or mouse dragging to activate camera rotation.
- Mouse movement should directly control camera orientation whenever gameplay is active.
- Camera sensitivity must be configurable.

## 2. Unified player-follow camera

The camera follows whichever entity the player currently controls:

- On foot: follow the walking character.
- In a vehicle: follow the currently controlled taxi.
- When entering or exiting a vehicle: smoothly transition the camera follow target.

Maintain a consistent mouse-look experience across all gameplay modes.

## 3. Camera positioning and orientation

On foot:
- Position the camera behind and slightly above the player.
- Allow unrestricted horizontal rotation through 360 degrees.
- Allow vertical adjustment within configurable pitch limits.
- Keep the character visible.

In a vehicle:
- Position the camera behind and slightly above the taxi.
- Allow looking freely at the front, sides and rear of the vehicle.
- Keep the camera orientation independent of vehicle heading.

In both modes:
- Preserve the manually selected viewing direction when the player or vehicle turns.
- Do not automatically snap the camera behind the controlled entity.
- Movement direction must remain independent of camera viewing direction where appropriate.

## 4. Camera reset

Provide a configurable keyboard shortcut to restore the default behind-the-player view.

The reset must adapt to whether the player is walking or driving and use smooth interpolation.

## 5. Mouse and UI handling

- Capture mouse movement during active gameplay without requiring a mouse button.
- Prevent the operating system cursor from interfering with camera control.
- Restore normal cursor interaction when menus, phone UI or other interactive interfaces are opened.
- Resume camera control when gameplay regains focus.
- Ensure mouse movement over UI elements does not unintentionally rotate the camera.

## 6. Technical requirements

- Inspect the existing Godot camera and input architecture before implementation.
- Prefer one shared camera controller for both walking and driving.
- Keep camera control entirely client-side.
- Do not introduce client-side vehicle physics or collision logic.
- Use frame-rate-independent camera updates.
- Camera movement must not depend on simulation time scale.
- Avoid jitter, unwanted lag and abrupt camera transitions.
- Preserve all existing gameplay controls.

## 7. Testing

Test:
1. Continuous mouse movement while walking.
2. Looking in different directions while walking in a straight line.
3. Rotating the camera 360 degrees.
4. Driving while looking sideways and backwards.
5. Camera behavior while the vehicle turns.
6. Entering and exiting the taxi without losing camera control.
7. Opening and closing the phone UI and other menus.
8. Camera reset in both gameplay modes.
9. Different frame rates and mouse sensitivities.

## 8. Acceptance criteria

The result must feel like a conventional third-person camera in a modern open-world game.

Simply moving the mouse must rotate the camera. No mouse button or additional activation action is required.

The same controls must work seamlessly both on foot and inside the taxi.

Audit first, implement, test and commit the changes atomically. Do not create or push Git tags.

## 9. Mouse wheel camera zoom

Implement smooth camera zoom using the mouse scroll wheel.

- Scroll up: zoom in (move camera closer to the player or vehicle).
- Scroll down: zoom out (move camera farther away).
- Zoom must work continuously without requiring any mouse button.
- Use smooth interpolation rather than abrupt distance changes.
- Support zoom independently in both walking and driving modes.
- Maintain separate configurable minimum and maximum camera distances for on-foot and vehicle modes.
- Preserve the current zoom level when rotating the camera.
- When entering or exiting a vehicle, transition smoothly to the appropriate camera distance without unexpected jumps.
- Prevent zoom input from affecting the game while menus, phone UI or other interfaces are active.
- Make zoom sensitivity configurable.

### Zoom testing

1. Zoom in and out while walking.
2. Zoom in and out while driving.
3. Rotate the camera while zooming.
4. Enter and exit the taxi at different zoom levels.
5. Verify minimum and maximum zoom limits.
6. Verify that zoom does not cause camera clipping through the player, vehicle or nearby geometry.

### Acceptance criteria

Mouse movement controls camera orientation, and the scroll wheel controls camera distance. Neither operation requires holding a mouse button.