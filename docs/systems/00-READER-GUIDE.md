# System Deep Dives — Reader Guide

This section is the implementation-oriented companion to the API reference. It is organized around responsibilities and data flow, not just source-file names.

## How to read these chapters

1. Start with [Runtime and module boundaries](01-runtime-and-module-map.md).
2. Follow a pixel through [TraceCore](02-trace-core-and-ray-evaluation.md), then read [materials and textures](04-materials-and-textures.md) and [lighting](03-lighting-and-probe-cache.md).
3. Understand how the work is scheduled in [Actors and workers](05-workers-and-parallel-execution.md) and [render scheduling](06-classic-realtime-and-frame-scheduling.md).
4. Finish with [denoising](07-denoising-and-accumulation.md), [still rendering and output](08-still-render-and-image-output.md), and [foreground layers](09-foreground-character-layer.md).
5. If using the library for gameplay raycasts rather than image rendering, read [ray-query utilities](10-ray-query-and-penetration.md).

## Evidence and terminology

The chapters describe the code present in this repository. A statement about an algorithm is intended to describe the implementation only where the relevant code path exists. Where behaviour depends on Roblox engine facilities, device capabilities, asset permissions, or scene setup, that dependency is called out. This documentation does not claim parity with a hardware ray-tracing pipeline or a physically complete offline renderer.

The authoritative implementation is under `src/RayPartTracer/`. Public entry points are exported by `src/RayPartTracer/init.lua`; internal modules may change without becoming public API. Configuration defaults and accepted ranges live in `Config.lua` and `Types.lua`.

## Chapter map

| Chapter | Main source files | Question answered |
|---|---|---|
| Runtime/module map | `init.lua`, `Renderer/*`, `Config.lua` | Who owns each responsibility? |
| Trace core | `TraceCore.lua` | What happens when a ray reaches the scene? |
| Lighting/probes | `TraceCore.lua`, `Renderer/Lights.lua` | Where does incoming light come from? |
| Materials/textures | `Pbr.lua`, `TraceCore.lua`, `Renderer/Textures.lua` | How are surface inputs built and sampled? |
| Workers | `Renderer/Workers.lua`, `RenderWorker.client.lua`, `PostWorker.client.lua` | How is work distributed? |
| Scheduling | `FrameLoop.lua`, `Results.lua`, `State.lua` | How do Classic and Realtime differ? |
| Denoising | `Denoise.lua`, `Results.lua`, `Still.lua` | How is noisy output filtered? |
| Still/output | `Still.lua`, `View.lua` | How is a frozen high-quality image produced and displayed? |
| Foreground layer | `Layers/ForegroundLayer.lua`, `CharacterLighting.lua` | How are player characters composited? |
| Ray queries | `Tracer.lua`, `FilterState.lua`, `Queries.lua`, `PenetrationRule.lua` | How do gameplay ray queries work? |

## Suggested study exercises

- Trace the public call `SetRenderMode("PathTracing")` from `init.lua` into `Renderer.SetMode` and then the Heartbeat step.
- Find where the renderer turns a pixel coordinate into a camera ray, then follow that ray into `TraceCore`.
- Change one material input in a test scene and identify which texture-library and worker data structures must be refreshed.
- Compare a worker's returned band with the main-thread image update path.
- Run the single included example and use `GetStats()`, `GetState()`, and `GetDiag()` to observe the runtime.
