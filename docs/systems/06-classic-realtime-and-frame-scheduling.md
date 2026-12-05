# 06 — Classic, Realtime, and frame scheduling

## 1. Two separate choices

The renderer exposes two independent controls:

- `renderMode`: Default / RayTracing / PathTracing.
- `renderEngine`: Classic / Realtime.

The first selects the tracing mode. The second selects how the controller schedules updates as the camera and scene evolve.

## 2. Classic scheduling

Classic mode treats rendering as a discrete picture job. The controller captures the current camera and relevant inputs, dispatches work, and collects the resulting bands. If the camera or important render inputs change, the renderer may restart the picture so the output corresponds to the new view. The idle refresh setting controls the pause between pictures when the camera is stationary for the relevant Classic path.

Classic is useful for understanding the renderer because the relationship between a job and its camera snapshot is relatively straightforward. It is also useful for still-ish scenes where a complete pass is more important than immediate response during movement.

## 3. Realtime scheduling

Realtime is designed for a moving camera. The controller sends workers the newest camera state and lets them continue rendering with updated camera information rather than waiting for a complete old picture before beginning the next one.

While the camera moves, the renderer can use coarse pixel blocks: one ray/sample represents a block of pixels, reducing work per refresh. When the camera settles, it can refine toward full-resolution work. PathTracing may blend new samples into the existing image and accumulate when the view is stable.

The result is a responsiveness/quality trade-off: motion can look blocky or noisy, then become more detailed after movement stops.

## 4. Adaptive block sizing

`FrameLoop.lua` contains the block-level selection and adaptation logic. The source describes a ladder of block sizes and an optional fine-step setting. Coarser blocks reduce the number of primary pixel evaluations in a refresh; finer blocks increase detail and cost.

The controller uses timing/target information to choose a block level. This is an adaptive heuristic, not a guarantee that every frame will meet a fixed FPS target on all devices.

## 5. Temporal accumulation

For PathTracing, stable-camera samples can be accumulated across time. Accumulation reduces Monte Carlo noise as more samples contribute. However, old samples become invalid when the camera, geometry, lighting, or material inputs change. The renderer therefore resets/restarts progress when relevant inputs change.

Temporal blending can also retain history during movement. That can reduce flicker, but excessive history may cause ghosting or stale colour. Use the configured blend/alpha controls carefully and test camera motion as well as static convergence.

## 6. Choosing a mode

| Scenario | Starting point | Why |
|---|---|---|
| Debugging correctness | Classic + RayTracing | Easier to reason about a discrete view |
| Moving camera | Realtime + RayTracing | Prioritizes responsive updates |
| Static view with indirect light | Classic or settled Realtime + PathTracing | Allows sample accumulation |
| Interactive exploration | Realtime | Coarse-to-fine response while moving |
| Final frozen image | `RenderStill()` | Uses a dedicated still-render lifecycle |

These are starting points, not universal performance recommendations.

## 7. What to measure

Use `GetStats()` for timing/sample/worker information and `GetDiag()` for ray counts and diagnostic totals. Measure both motion and settled states. Compare the same camera path, resolution, lighting, and material setup when evaluating changes.

## 8. Restart semantics

`RestartRender()` resets the current render progress and diagnostic totals so a fresh job can be generated from the current state. Call it after scripted scene changes that the renderer does not automatically recognize or when testing a controlled before/after comparison.
