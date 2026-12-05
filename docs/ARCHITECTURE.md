# Architecture

For detailed Mermaid architecture, sequence, and data-flow diagrams grounded in the implementation, see [DIAGRAMS.md](DIAGRAMS.md).

## 1. Runtime model

RayPartTracer is primarily a **client-side renderer**. The client owns the camera, reads scene and lighting state, schedules rendering work, receives worker results, and updates the output image. The ray-query utilities can be required from server or client scripts subject to the capabilities of the underlying Roblox APIs.

The library separates orchestration from pixel evaluation:

- `init.lua` is the public entry point. It exports the stable module surface.
- `Config.lua` owns defaults, validation, and safe configuration updates.
- `Renderer/` owns the render lifecycle, camera tracking, image output, worker orchestration, texture preparation, still rendering, and denoising coordination.
- `RenderWorker.client.lua` executes rendering work inside worker Actors.
- `TraceCore.lua` performs the per-ray/per-sample scene evaluation.
- `Pbr.lua` evaluates PBR material inputs and related lighting helpers.
- `Denoise.lua` contains image filtering routines.
- `Tracer.lua`, `Queries.lua`, `PenetrationRule.lua`, and `Visualizer.lua` provide gameplay-oriented ray utilities.
- `Layers/` contains optional foreground/character compositing logic.

## 2. Main-thread and worker responsibilities

The main client thread should coordinate rather than perform the entire pixel workload. It creates the render view, prepares scene-wide inputs, partitions the image into work units, and dispatches them to Actors. Workers evaluate assigned pixels and return row/band results. The controller merges those results into the image buffer and applies the configured post-processing path.

This division reduces the amount of long-running ray work performed on the coordinating thread. It does not make the renderer free: each worker still consumes CPU time, and the best worker count depends on the device.

## 3. Render lifecycle

1. **Initialization** — the public module loads the renderer and its supporting modules.
2. **Configuration** — `SetConfig` validates each change before applying it.
3. **Mode selection** — `SetRenderMode` selects Roblox default rendering, software ray tracing, or software path tracing.
4. **Scene snapshot** — the renderer collects camera, sun, sky, ignore-list, texture, and material inputs.
5. **Dispatch** — the controller starts or updates worker jobs.
6. **Evaluation** — workers trace rays and evaluate material/light interactions.
7. **Composition** — returned samples update the render buffer and the output image.
8. **Post-processing** — denoising, temporal accumulation, upscale/sharpen, or still-image finishing are applied when configured.

## 4. Classic and Realtime engines

`Classic` renders a view as a discrete image job. A camera or relevant scene-setting change causes the renderer to restart or refresh the job. `Realtime` is designed for a moving camera: workers receive camera updates, use coarser pixel blocks during motion, and refine/accumulate when the camera settles.

`renderMode` and `renderEngine` are separate concepts. `renderMode` chooses the tracing method (`Default`, `RayTracing`, or `PathTracing`); `renderEngine` chooses the update strategy for software tracing (`Classic` or `Realtime`).

## 5. Output surface

The renderer's output view (`Renderer/View.lua`) hosts the generated image and optional status information. Configuration is performed in code via `SetConfig`, leaving any settings UI to the host experience.

## 6. Probe-assisted lighting

Probe data is an optional PathTracing feature configured through `renderProbes` and `renderProbe*` settings (independent of `Classic`/`Realtime` engine selection).

## 7. Configuration boundary

`Config.Set` accepts a partial table. The module validates key names, value types, enumerated values, numeric ranges, and nested render settings before changing the live configuration. `Config.Get` returns a copy so callers cannot mutate internal state accidentally. Prefer calling `SetConfig` rather than reaching into internal modules.
