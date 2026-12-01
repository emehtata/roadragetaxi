# Godot rendering approach for accurate stars

## Which representation suits a location- and time-aware star sky?

### Takeaway
Godot's `Sky` is the natural background renderer. A baked equirectangular star atlas avoids per-star scene objects and can be sampled cheaply, but a fixed panorama alone cannot represent different observer positions/times. A small custom sky shader can map each view direction through the current celestial orientation into a catalog-derived atlas; a batched point representation is an alternative when retaining each catalog coordinate and magnitude explicitly is more important than baking.

### Cited Findings
- Godot `PanoramaSkyMaterial` renders an equirectangular 360-degree sky map rather than a cubemap; it is intended as a `Sky` background material. [Godot 4.7 PanoramaSkyMaterial](https://docs.godotengine.org/en/4.7/classes/class_panoramaskymaterial.html)
- Godot sky shaders expose `EYEDIR` (normalized direction for the current sky pixel) and `SKY_COORDS` (spherical/panorama UV), so a custom shader can transform a view ray to catalog coordinates and sample a prebuilt atlas. [Godot 4.7 sky shaders](https://docs.godotengine.org/en/4.7/tutorials/shaders/shader_reference/sky_shader.html)
- Godot's sky is rendered as the 3D background and can also feed radiance cubemaps for ambient/reflected lighting. [Godot 4.7 Sky](https://docs.godotengine.org/en/4.7/classes/class_sky.html)

### Inferences
- A single atlas sample per visible sky pixel is likely cheaper and simpler than one scene node or draw submission per star, while preserving a coordinate-generated source map. This is a rendering inference; Godot's documentation does not benchmark a star atlas against a batched point-star mesh.
- If the target is to show the maximum real naked-eye star count and retain exact source positions, star dots must be generated from catalog coordinates and magnitude rather than procedurally randomized. A baked atlas can satisfy that if its projection/resolution preserves the selected dots; an instanced point batch preserves them directly but requires magnitude/visibility and projection handling in the batch.
- A static panorama can be precomputed once in a celestial coordinate frame. Observer latitude and local sidereal time still need to orient that frame in the custom sky shader (or in a batched sky transform); a single fixed sky image without this transform would put stars at the wrong apparent positions as the game location/time changes.

### Gaps
- Godot's official docs describe the sky/material/shader interfaces but do not give star-specific atlas resolution, catalog-size, or draw-cost comparisons. The best atlas dimensions and filtering need an in-game visual/performance comparison.

## How should the sky avoid repeat work and radiance-map churn?

### Takeaway
Keep catalog conversion and atlas generation out of the per-frame path. Update the apparent orientation only when game time/location changes; do not make expensive sky calculations depend on a continuously changing uniform unless the radiance update mode and cost are deliberate.

### Cited Findings
- Godot documents that the sky shader can run in background, radiance-cubemap, and optional lower-resolution subpasses (up to six invocations per frame); the background shader still runs for every non-occluded pixel. [Godot 4.7 sky shaders](https://docs.godotengine.org/en/4.7/tutorials/shaders/shader_reference/sky_shader.html)
- A change to `TIME`, camera `POSITION`, a light input, or any custom sky-shader uniform triggers a radiance cubemap update. Godot recommends avoiding needless updates; for every-frame updates use `PROCESS_MODE_REALTIME`, which is limited to 256×256 radiance cubemaps. [Godot 4.7 sky shaders](https://docs.godotengine.org/en/4.7/tutorials/shaders/shader_reference/sky_shader.html); [Godot 4.7 Sky process modes](https://docs.godotengine.org/en/4.7/classes/class_sky.html)
- The sky shader can render its full calculation into the radiance cubemap once and display it by sampling `RADIANCE`, if the sky is static; the docs say this avoids rerunning the full fragment calculation on every visible frame. [Godot 4.7 sky shaders](https://docs.godotengine.org/en/4.7/tutorials/shaders/shader_reference/sky_shader.html)
- Project guidance in `game-mechanics-optimizations/04_dirty_flags.md` recommends cached results with invalidation only when inputs change; `41_2d_sprite_batching.md` recommends grouping repeated same-material visuals. These are local optimization tips, not measured advice specific to sky shaders.

### Inferences
- Precompute the catalog-to-atlas asset offline and cache the loaded texture/resource. Compute the observer transform on the CPU at a coarse game-time cadence (or on date/location changes), then pass a compact orientation to a simple sample shader. Avoid rescanning all stars or re-rasterizing a texture every frame.
- If the sky shader uses a changing orientation uniform, test the actual radiance-cubemap behavior. A separate display-only sky path or a static sky-radiance branch may avoid refreshing lighting/reflections when only star orientation changes; this must be validated in the project renderer.

### Gaps
- No official Godot benchmark was found for repeated uniform updates on a star-only shader. The implementation should measure the existing Forward+ path and verify the radiance update mode rather than assuming the static-atlas path is free.

## How should light pollution affect stars through magnitude 6?

### Takeaway
Keep the complete magnitude-6 catalog available, but attenuate the faint end according to the game's local night-sky brightness. A true dark site can reveal nearly all of that range; brighter skies should progressively hide the faintest stars while preserving the brightest ones.

### Cited Findings
- NASA says most visible stars lie between apparent magnitudes 1 and 6, and a magnitude-1 star is 100 times brighter than magnitude 6. [NASA Night Sky Network: Check Your Sky Quality with Orion](https://science.nasa.gov/solar-system/skywatching/night-sky-network/check-your-sky-quality-with-orion/)
- NASA says excellent eyes under perfect, unpolluted skies may see stars down to magnitude 6.5, while artificial light pollution drastically limits visibility in much of the world; limiting magnitude is the dimmest star visible straight overhead. [NASA Night Sky Network](https://science.nasa.gov/solar-system/skywatching/night-sky-network/check-your-sky-quality-with-orion/)
- Godot's panorama sky exposes an overall energy multiplier, but does not implement an astronomical limiting-magnitude model. [Godot 4.7 PanoramaSkyMaterial](https://docs.godotengine.org/en/4.7/classes/class_panoramaskymaterial.html)

### Inferences
- Modulate each star's rendered intensity/size or atlas visibility from its catalog magnitude and one local light-pollution/sky-brightness value. Preserve stars brighter than the local threshold and smoothly suppress those near/fainter than it; keep magnitude 6 available at genuinely dark locations.
- Do not interpret a single global sky-energy multiplier as light pollution: it changes the entire panorama equally, whereas the desired behavior should chiefly reduce the faint end. This follows from the cited definition of limiting magnitude and is a rendering recommendation, not a NASA-prescribed game model.

### Gaps
- NASA's page gives the limiting-magnitude concept and ideal 6.5 endpoint, not a calibrated relationship between this game's road lighting/city state and visual limiting magnitude. Any mapping from game light pollution to cutoff/attenuation needs game-specific tuning and named dark-versus-city scenarios.
