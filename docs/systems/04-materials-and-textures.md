# 04 — Material evaluation, textures, and PBR inputs

## 1. Surface evaluation stages

A hit does not immediately become a final pixel colour. The renderer gathers surface inputs, applies texture/material response, and then uses those values in direct and indirect lighting. Relevant code is distributed across `TraceCore.lua`, `Pbr.lua`, and `Renderer/Textures.lua`.

A useful mental model is:

`RaycastResult + BasePart properties + optional texture data -> surface parameters -> lighting response -> path contribution`

## 2. Roblox material response

TraceCore contains material-detail and surface-colour helpers. The BasePart's colour/material and hit information are part of the base response. Transparent/refraction-capable materials may alter the path direction when the refraction option is enabled. The supported index-of-refraction lookup is explicit in TraceCore; materials not listed there use the fallback value described by the source.

Do not assume every Roblox material has a unique physically based BRDF. The renderer is a software approximation built on Roblox's raycast-visible properties and its own shading functions.

## 3. Texture-library preparation

`Renderer/Textures.lua` runs on the controller side. It scans Workspace for supported texture-bearing instances, reads image content, shrinks images to configured caps, and builds a library that can be supplied to workers. The image read can yield while content is loaded, so texture preparation is performed in spawned work rather than blocking the main render loop.

The module maintains image caches and statistics, watches for supported instances being added or removed, and marks the library dirty when it needs rebuilding. `RefreshTextures()` explicitly requests a rescan and retries previously failed image loads.

The source notes an important boundary: adding/removing supported objects is watched automatically, but changing a property on an existing object may require an explicit refresh.

## 4. Image sampling

TraceCore contains helpers for reading a texel, sampling an image bilinearly, and blending texture layers. The sampling path accounts for whether an image should wrap (for repeating Texture content) and uses a documented vertical convention where `v = 0` addresses the top row.

Bilinear filtering blends the four neighbouring texels around the fractional image coordinate. It avoids the hard nearest-texel jumps that would otherwise be visible when UV coordinates move across the image. The actual coordinate generation depends on the texture type and projection path.

## 5. SurfaceAppearance PBR maps

The project supports optional PBR map inputs for SurfaceAppearance on MeshParts, including:

- ColorMap — surface colour/albedo input;
- NormalMap — perturbs the shading normal;
- RoughnessMap — controls the roughness response;
- MetalnessMap — controls metallic response.

The renderer's raycast hit does not provide a general-purpose mesh UV coordinate suitable for sampling arbitrary Roblox mesh maps. The implementation therefore uses a triplanar projection approach for the PBR map path. It projects texture coordinates along three axes and blends the projections according to the surface normal; configured sharpness affects the blend.

`PbrTileStuds` can override the global tiling scale on an individual part. Normal-map green-channel orientation can be flipped for DirectX-style maps. Mip selection uses smaller map copies for distant surfaces to reduce shimmer.

## 6. Memory and performance

Texture images are copied/prepared for worker use, so texture size and worker count interact. The configuration comments document approximate per-worker memory costs for image/PBR copies and mip chains. Increasing texture resolution can increase memory substantially, and each additional worker may duplicate relevant data.

A practical tuning order is:

1. Verify textures work at a small texture cap.
2. Enable PBR only when needed.
3. Increase the map cap gradually while monitoring memory.
4. Keep mip selection enabled for scenes with distant textured surfaces unless a specific diagnostic requires otherwise.
5. Benchmark worker counts after texture settings are final; the best count can change with memory pressure.

## 7. Common failure modes

| Symptom | Likely area to inspect |
|---|---|
| Texture absent | Asset permission/loading, content URI, texture scan state, `GetState()` texture status |
| Texture changes are stale | Call `RefreshTextures()` after property changes |
| Texture appears stretched or tiled oddly | Projection path, wrap behaviour, tile scale, per-part `PbrTileStuds` |
| PBR looks too strong | Normal strength, roughness scale, metalness map, normal-map convention |
| Memory rises sharply | Texture cap, PBR map cap, mip chains, number of workers |
| Distant texture shimmers | Mip selection and map resolution |

## 8. What this is not

This is not a general asset baking pipeline, a mesh UV unwrapping system, or a physically exact reconstruction of Roblox's complete material shader. It is a worker-compatible texture/material approximation that fits the renderer's raycast and image-buffer architecture.
