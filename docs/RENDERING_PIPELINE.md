# Rendering pipeline

## 1. Ray tracing and path tracing

Ray tracing evaluates scene visibility and selected light/material interactions for pixels in the output image. Path tracing extends this by following sampled paths through multiple surface interactions and accumulating samples. The number of bounces and samples controls the amount of indirect transport evaluated and the time required to converge.

The renderer exposes both tracing modes through `SetRenderMode`. `Default` returns control of the picture to Roblox's standard renderer.

## 2. Camera and image sampling

For each pixel, the camera ray is derived from the pixel centre, the camera basis vectors, vertical field of view, and viewport aspect ratio. In normalized camera coordinates the implementation uses:

```text
u = (pixelX / width * 2 - 1) * tan(FOV / 2) * aspect
v = (1 - pixelY / height * 2) * tan(FOV / 2)
direction = normalize(cameraLook + cameraRight * u + cameraUp * v)
```

The longer image dimension follows `renderSize`; the other dimension is calculated from the viewport aspect ratio. The renderer caps the actual picture dimensions according to its internal image-size limit.

The renderer derives image dimensions from the configured long-side size and the viewport aspect ratio. Work is split across worker Actors. In Realtime mode, coarse blocks may be used while the camera moves to reduce work per refresh; the image can become less detailed during fast movement and refine when the camera settles. PathTracing can accumulate samples for a stable camera.

## 3. Materials and textures

The implementation contains Roblox material response and optional texture/PBR paths. Texture preparation is coordinated on the main thread and shared with workers. PBR support includes ColorMap, NormalMap, RoughnessMap, and MetalnessMap data from SurfaceAppearance, subject to the renderer's texture projection and platform limitations. A per-part `PbrTileStuds` attribute may override the configured tiling scale.

## 4. Lighting

### Path throughput

The path tracer tracks accumulated radiance and a throughput multiplier. Each surface interaction contributes emitted/direct light, then updates throughput by the surface response before sampling the next direction. The implementation uses cosine-weighted hemisphere sampling for diffuse continuation. After the path has travelled through multiple bounces, Russian roulette probabilistically terminates low-contribution paths and compensates surviving paths by dividing by the survival probability. This bounds work while preserving an unbiased continuation estimate in the roulette step.

### Direct-light sampling

The sun is evaluated from its direction and colour, with a visibility ray when shadows are enabled. Neon parts can be sampled as explicit light sources through next-event estimation, reducing the chance that small bright emitters are missed by random bounce paths. Roblox PointLight, SpotLight, and SurfaceLight objects can also contribute when the light-object path is enabled.

### Probe cache

The optional probe system stores six directional colour lobes per grid cell (an ambient-cube representation). Probe records carry cell coordinates, a validity flag, and RGB values for the six faces. The grid follows the camera and wraps slot addressing by cell index. At a shaded point, the renderer interpolates the nearby probe values to estimate indirect irradiance. Probe updates are budgeted and blended with hysteresis so the cache does not need to be fully rebuilt every frame. This is an approximate cache, not a full replacement for tracing every indirect path.

Lighting inputs include the sun direction, sky colours, ambient contribution, material reflectivity, Neon emission, Roblox light objects, and optional fog. Probe-assisted indirect lighting is available as an independent optional PathTracing feature controlled by `renderProbes` and the `renderProbe*` settings.

## 5. Shadows and reflections

### Soft sun shadows

With smooth shadows enabled, the renderer samples multiple directions across a finite sun disc and averages the visibility results. The sample count and disc radius control quality and penumbra width. With the option disabled, it uses the single shadow test path. Area-like Roblox light objects use their own sampled positions and geometric falloff.

### Refraction

For transparent materials with a known index of refraction, the path direction is changed using Snell's law. The implementation distinguishes entering and exiting a medium, computes the discriminant for the refracted direction, and falls back to total internal reflection when no real transmitted direction exists. The supported material IOR lookup currently includes Glass, Water, Ice, and Glacier; other materials use an IOR of 1 and therefore do not bend the ray.

Reflections depend on material response and the configured bounce budget. Transparent glass, water, and ice can use the general `renderRefraction` option for Snell-law direction changes.

## 6. Denoising and accumulation

The live denoiser can use spatial/temporal information and optional normal/depth buffers. The nested `RenderSettings.Denoise` path is a separate pixel-buffer filter: `SpatialBlur` uses a local 3×3 blur, while `Bilateral` weights neighbours using normal similarity and optionally relative depth. `Strength` controls the mix between original and filtered pixels; `SkipThreshold` avoids filtering regions whose local colour variation is already small.

Temporal accumulation blends current and prior frame information using the configured temporal alpha. It can improve stability but can also retain history after scene changes, so the renderer resets/restarts accumulation when relevant render inputs change.

The live renderer contains denoising paths for reducing sampling noise. The still-render path also supports an edge-preserving filter and a Non-Local Means option. Denoising trades detail preservation against noise reduction; stronger filtering may soften fine texture or edges.

## 7. Still rendering

`RenderStill()` freezes the camera and renders a single high-quality image using still-specific sample, bounce, aperture, focus, budget, bloom, and denoise settings. It is separate from the continuously refreshed view. Use `GetStillPhase()` and `GetStats()` to observe progress programmatically.

## 8. Image output

The output view is intentionally retained. It presents the renderer's image buffer using Roblox GUI/image objects and EditableImage. This is not the removed control UI: it is the display target required to see the rendered result.
