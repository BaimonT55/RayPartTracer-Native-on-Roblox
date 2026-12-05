# 07 — Denoising, filtering, and accumulation

## 1. Why denoising is separate

Path tracing estimates pixel colour from a finite number of samples. With limited samples, the estimate contains variance that appears as noise. Denoising filters the rendered buffer to reduce visible variation. It does not create missing geometric or lighting information; it trades some detail for a smoother estimate.

This repository has more than one filtering path. Do not treat all settings named “denoise” as the same algorithm.

## 2. Live render denoising

`Denoise.lua` contains image filtering routines used by the live renderer's result/post-processing path. The renderer coordinates the buffer and optional auxiliary information. Depending on the selected mode and available data, filtering can use spatial neighbourhoods and temporal/normal/depth guidance.

The nested `RenderSettings.Denoise` configuration exposes a separate pixel-buffer filter with `SpatialBlur` and `Bilateral` modes:

- **SpatialBlur:** a local 3×3 blur. It is simple and relatively inexpensive but can soften edges and fine texture.
- **Bilateral:** weights neighbouring pixels using colour and normal similarity, with optional relative-depth guidance. It aims to smooth within similar surfaces while reducing cross-edge bleeding.

`Strength` controls the blend between the original and filtered result. `SkipThreshold` can avoid filtering regions whose local colour variation is already small. Exact defaults and bounds are in `Config.lua`.

## 3. Temporal accumulation is not a denoiser

Accumulation combines multiple samples/frames to reduce Monte Carlo variance. Denoising filters an existing estimate. The two can be used together, but they solve different problems:

- Accumulation improves the estimator by gathering more observations.
- Denoising modifies the current image using spatial/temporal assumptions.

Accumulation needs a stable view/scene history. If the scene changes, the history can become stale; the renderer resets progress for relevant changes. Denoising can make a low-sample image look smoother, but may hide fine detail.

## 4. Still-render denoising

`Renderer/Still.lua` has its own finishing path. It contains an optional Non-Local Means (NLM) filter for the final still image. NLM compares patches in a search window and weights similar patches, rather than only looking at immediate adjacent pixels.

The source comments describe its cost as approximately:

`(2 * search + 1)^2 * (2 * patch + 1)^2` reads per pixel.

This explains why NLM is suited to a deliberate still-render finishing stage rather than an always-on high-frequency live path. Its quality depends on patch/search parameters and the noise/detail characteristics of the image.

## 5. Choosing a filter

| Need | Consider | Trade-off |
|---|---|---|
| Minimal processing | Denoising disabled | More visible sampling noise |
| Cheap smoothing | SpatialBlur | Can blur edges and textures |
| Preserve surface boundaries | Bilateral | More work; depends on useful normal/depth guidance |
| High-quality still cleanup | NLM in still post | Potentially expensive per pixel |
| Reduce path noise at source | Increase sample count | More ray work and render time |

## 6. Debugging over-filtering

If details disappear, compare the raw or minimally filtered result first. Reduce strength, disable filtering, and inspect high-contrast edges, thin geometry, normal-map detail, and texture patterns. If an edge is already missing before filtering, the issue is likely in sampling/resolution or surface evaluation rather than the denoiser.

## 7. Reproducible comparisons

Use a fixed camera, fixed scene, same resolution, same random/sample settings, and capture both filtered and unfiltered output. Compare noise reduction, edge preservation, texture retention, and execution time. Avoid comparing two images with different sample counts and attributing every difference to denoising.
