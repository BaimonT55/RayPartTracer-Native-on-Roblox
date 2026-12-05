# 01 — Runtime model and module boundaries

## 1. What the runtime is

RayPartTracer contains two related but distinct capabilities:

- **Image renderer:** a client-side software renderer that traces scene rays and writes a raster image to an output surface.
- **Ray-query utilities:** callable gameplay helpers for tracing a ray, testing line of sight, applying penetration rules, and optionally drawing the returned path.

They share types and some configuration infrastructure, but a gameplay ray query is not the same operation as rendering a frame. The renderer is client-only; the query modules use Roblox raycast facilities and can be used independently where the calling environment permits.

## 2. Public boundary

`src/RayPartTracer/init.lua` is the supported ModuleScript entry point. It imports the implementation modules and returns a table of public functions and exported Luau types. Consumers should require this module rather than reaching into `Renderer/*` or `TraceCore.lua` directly.

This boundary matters for maintainability: internal modules can be split or reorganized while callers continue using `RPT.SetConfig`, `RPT.SetRenderMode`, `RPT.Trace`, and the other exported methods.

## 3. Responsibility map

| Area | Responsibility | Key modules |
|---|---|---|
| Public API | Stable functions and exported types | `init.lua`, `Types.lua` |
| Configuration | Defaults, validation, copying and reset | `Config.lua` |
| Ray queries | Iterative raycast, filters, visibility, penetration | `Tracer.lua`, `FilterState.lua`, `Queries.lua`, `PenetrationRule.lua` |
| Debug ray drawing | Pooled Parts used to visualize query segments | `Visualizer.lua` |
| Pixel evaluation | Scene intersection, path continuation, material/light evaluation | `TraceCore.lua`, `Pbr.lua` |
| Render controller | Lifecycle, camera state, image target, Heartbeat scheduling | `Renderer/init.lua`, `Constants.lua`, `State.lua`, `FrameLoop.lua`, `View.lua` |
| Parallel execution | Actor creation, job dispatch, camera messages | `Workers.lua`, `RenderWorker.client.lua` |
| Texture preparation | Read and prepare texture images for workers | `Textures.lua` |
| Light preparation | Neon emitters, Roblox lights and probe work routing | `Lights.lua` |
| Post-processing | Denoising and post-worker coordination | `Denoise.lua`, `Results.lua`, `PostWorker.client.lua`, `Still.lua` |
| Character composition | Screen-space character layer, shadow approximation and occlusion | `Layers/*` |

## 4. Main thread versus workers

The controller owns Roblox-facing orchestration: it reads camera and scene state, creates the image target, prepares shared inputs, creates worker Actors, dispatches work, receives messages, and updates the output image. The expensive per-pixel scene evaluation is placed in worker execution contexts.

A worker receives a job description and the render inputs it needs. The worker's `TraceCore` copy evaluates assigned pixels and returns result data. The controller then merges returned bands into the image. This division is not zero-cost: Actor startup, data transfer, duplicated module state, image preparation, and post-processing all consume resources.

## 5. Configuration flow

`Config.lua` owns the canonical defaults and validates changes before applying them. `SetConfig` accepts partial updates; nested render settings are handled as nested configuration groups. `GetConfig` returns a copy rather than exposing the live internal table. The short helper methods `SetDenoise`, `SetSmoothShadows`, and `SetForegroundLayer` are convenience wrappers around nested `RenderSettings` updates.

The source is authoritative for exact names, types, enums, defaults, and numeric bounds. Read [Configuration Reference](../CONFIGURATION.md) for the generated setting inventory and inspect `Config.lua` / `Types.lua` when implementing against a particular revision.

## 6. Render modes are not render engines

`renderMode` selects `Default`, `RayTracing`, or `PathTracing`. `renderEngine` selects the update strategy used by the software renderer: `Classic` or `Realtime`. Do not conflate these dimensions. For example, PathTracing can use either Classic or Realtime scheduling.

## 7. Failure and teardown

The renderer has a teardown path that releases workers, output resources, texture state, and active special operations when returning to `Default`. The controller also has a fail-to-default path for runtime errors. This is important in Roblox because rendering depends on client runtime facilities and asset/image APIs that may be unavailable or fail in a particular experience.

## 8. Output UI versus control UI

The retained `Renderer/View.lua` output surface exists to display the generated image. It is not a settings editor. This repository intentionally does not ship a settings panel, preset browser, or interactive configuration controls. Applications configure the library through Luau API calls and may build their own interface separately.
