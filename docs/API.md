# API reference

The supported public entry point is the `RayPartTracer` ModuleScript. Require it from a LocalScript for rendering.

## Core information

| Member | Description |
|---|---|
| `Version` | Version string for diagnostics and bug reports |
| `GetVersion()` | Returns the version string |

## Ray-query API

| Member | Description |
|---|---|
| `Trace(origin, direction, options?)` | Traces a ray and returns a structured trace result |
| `TraceAndDraw(origin, direction, options?, visual?)` | Traces and visualizes the result |
| `Draw(result, visual?)` | Draws an existing trace result |
| `CanSeePart(origin, part, options?)` | Tests line of sight to a BasePart |
| `CanSeePoint(origin, point, options?)` | Tests line of sight to a world position |
| `Rules` | Ready-made penetration-rule constructors |

## Configuration API

| Member | Description |
|---|---|
| `SetConfig(changes)` | Validates and applies a partial configuration table |
| `GetConfig()` | Returns a copy of the current configuration |
| `ResetConfig(key?)` | Restores defaults for all settings or one setting |
| `SetDenoise(changes)` | Updates nested denoiser settings |
| `SetSmoothShadows(changes)` | Updates nested soft-shadow settings |
| `SetForegroundLayer(changes)` | Updates optional foreground/character layer settings |

There is no preset API. Configure the exact values your experience needs.

## Renderer API (client only)

| Member | Description |
|---|---|
| `SetRenderMode(mode)` | Selects `Default`, `RayTracing`, or `PathTracing` |
| `GetRenderMode()` | Returns the selected render mode |
| `RestartRender()` / `Restart()` | Restarts the current render job |
| `RefreshTextures()` | Rescans texture inputs and retries failed image loads |
| `RenderStill()` | Freezes the camera and starts a high-quality still render |
| `FinishStill()` | Stops collecting still samples and finishes post-processing |
| `ExitStill()` | Leaves still-render mode and restores normal camera operation |
| `GetStillPhase()` | Returns the still-render phase, if active |
| `Benchmark(workerCounts)` | Compares rendering time across worker counts |
| `BenchmarkDetailed()` | Runs the detailed fixed-size benchmark |
| `CancelBenchmark()` | Cancels an active benchmark |
| `GetBenchmark()` | Returns benchmark state/results |
| `GetStats()` | Returns renderer performance statistics |
| `IsPictureDone()` | Indicates whether the current picture is complete |
| `GetFrame()` | Returns the current frame data |
| `GetState()` | Returns renderer state information |
| `GetDiag()` | Returns diagnostic information |

## Configuration example

```lua
local RPT = require(game.ReplicatedStorage.RayPartTracer)
RPT.SetConfig({
    renderMode = "PathTracing",
    renderEngine = "Realtime",
    renderSize = 240,
    renderBounces = 3,
    renderMaxSamples = 128,
    renderWorkers = 4,
})
```

Setting `renderMode` in `SetConfig` selects the renderer mode. Alternatively, omit `renderMode` from the config table and call `RPT.SetRenderMode("PathTracing")` once when you want to switch modes.

## Trace data contract

`Trace` returns a `TraceResult` table with four fields:

- `segments`: ordered path pieces. Each segment contains `origin`, `finish`, optional `hit`, and optional `penetrated` instance.
- `finalHit`: the hit that stopped the ray, or `nil` if the ray reached its maximum distance without being blocked.
- `totalDistance`: the sum of all segment lengths, in studs.
- `penetrated`: ordered list of instances that the rule allowed the ray to pass through.

A `PenetrationRule` receives a `RaycastResult` and returns either the hit instance (or one of its ancestors) to skip, or `nil` to stop. Returning an unrelated instance is rejected by the tracer's containment check. Returning a Model allows all hits inside that Model to count as one penetration.

`TraceOptions` accepts `maxDistance`, `maxPenetrations`, `rule`, and `raycastParams`. The ray direction supplies the default length when neither per-call nor global `maxDistance` is set. `maxRange` is a hard cap and `maxIterations` prevents a bad penetration rule from causing an endless loop. A per-call `maxPenetrations = 0` explicitly disables penetration even if a global rule exists.

`CanSeePoint` and `CanSeePart` deliberately force `maxPenetrations = 0`; line-of-sight queries must not inherit a global penetration rule and accidentally see through blockers. `CanSeePart` checks the centre by default and can sample eight additional inset corner points with `sampleCorners = true`. The target part must have `CanQuery = true`.

## Renderer lifecycle notes

- `SetRenderMode("Default")` tears down the software-render overlay/workers and lets Roblox render normally.
- `SetRenderMode("RayTracing")` and `SetRenderMode("PathTracing")` activate the software renderer on the client.
- `RestartRender()` discards the current render job and starts from a fresh camera/scene state.
- `RefreshTextures()` asks the texture subsystem to rescan and retry failed image loads; use it after changing SurfaceAppearance or texture assets at runtime.
- `RenderStill()` is a separate frozen-camera workflow. `GetStillPhase()` reports its phase; `FinishStill()` asks it to finish with the samples already collected; `ExitStill()` returns to the live view.
- Benchmark methods are diagnostic tools. Compare worker counts on the target device rather than assuming the maximum worker count is fastest.

## Configuration rules

- Only keys defined by the library are accepted. Unknown keys raise an error.
- Values are type-checked and range-checked before the live configuration changes.
- `renderMode` accepts `Default`, `RayTracing`, or `PathTracing`.
- `renderEngine` accepts `Classic` or `Realtime`.
- The renderer API is client-side; ray-query functions are separate from image rendering.
- Refer to `Config.lua` and `Types.lua` as the authoritative source for the full setting list and type definitions.
