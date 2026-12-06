# Performance benchmarks

This document explains how to measure RayPartTracer on a real Roblox client. It deliberately does **not** publish fabricated FPS or render-time claims: benchmark numbers depend on the device, Roblox build, scene, and current client load.

## What the built-in benchmarks measure

RayPartTracer exposes two client-only benchmark entry points:

| API | Workload | Measurement |
|---|---|---|
| `Benchmark({1, 4, 8})` | Same captured camera view, RayTracing, 256-pixel benchmark image | Runs each worker count twice and retains the faster run |
| `BenchmarkDetailed(options)` | Fixed square PathTracing image with a fixed sample count | Discards one warm-up run per worker count, then reports the median of repeated runs, plus min/max |

The detailed benchmark reports `workers`, `repeats`, `warmupSeconds`, `seconds` (median), `minSeconds`, `maxSeconds`, `repeatSeconds`, `speedup`, and `efficiency`. Speedup is relative to the one-worker result:

```text
speedup    = oneWorkerMedian / thisWorkerMedian
efficiency = speedup / workerCount
```

These are **worker-scaling benchmarks**, not a comparison against Roblox's native renderer, GPU ray tracing, or another ray-tracing library.

## Run a repeatable detailed benchmark

Run this from a LocalScript in `StarterPlayerScripts`, after requiring RayPartTracer. Keep the camera, scene, lighting, graphics quality, and client device unchanged between runs.

```lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RPT = require(ReplicatedStorage:WaitForChild("RayPartTracer"))

RPT.SetConfig({
    renderBounces = 3,
    renderShadows = true,
    renderReflections = true,
    renderTextures = false,
    renderPbr = false,
})

RPT.BenchmarkDetailed({
    workers = { 1, 2, 4, 8 },
    repeats = 5,
    samples = 16,
    resolution = 256,
})

while RPT.GetBenchmark().running do
    task.wait(0.25)
end

local benchmark = RPT.GetBenchmark()
for _, result in ipairs(benchmark.results or {}) do
    print(
        result.workers,
        result.seconds,
        result.speedup,
        result.efficiency,
        result.minSeconds,
        result.maxSeconds
    )
end
```

The detailed API clamps repeats to 2–20, samples to 16–1024, resolution to 256–1024, and worker counts to 1–64. The first run for each worker count is a warm-up and is excluded from the reported median. Do not change settings or move the camera during a run.

To stop an active run, call `RPT.CancelBenchmark()`.

## How to report results

Record the following alongside every result:

- RayPartTracer version (`RPT.GetVersion()`).
- Roblox client version and operating system.
- Device model, CPU, available memory, and whether the device was thermally throttled.
- Scene description and approximate part/light/texture counts.
- Exact benchmark options and renderer settings.
- Worker count, median seconds, minimum/maximum seconds, speedup, and efficiency.
- Whether the run was repeated after a fresh client launch.

Use this table for measured results. Fill it only with numbers collected on the stated hardware:

| Device / client | Version | Resolution | Samples | Workers | Median (s) | Speedup | Efficiency |
|---|---|---:|---:|---:|---:|---:|---:|
| Not measured yet | — | — | — | — | — | — | — |

For a fair comparison, use the same device, scene, camera, lighting, graphics quality, settings, and client conditions. Run several independent benchmark sessions and report variation rather than selecting only the best result.

## Interpreting the results

- More workers are not guaranteed to be faster. Actor scheduling, memory bandwidth, device thread limits, and competing client work can reduce or reverse gains.
- Speedup above 1 means faster than the one-worker baseline for that run.
- Efficiency near 1 means worker scaling is close to linear; lower values indicate diminishing returns.
- Compare devices separately. Do not combine mobile and desktop results into one ranking.
- The benchmark does not measure the full user experience, input latency, GPU rendering performance, or native Roblox renderer cost.

## Implementation references

- `src/RayPartTracer/Renderer/Benchmark.lua` — benchmark execution and result calculation.
- `src/RayPartTracer/Renderer/Constants.lua` — legacy benchmark size and run count.
- `src/RayPartTracer/Renderer/init.lua` — public API and detailed benchmark options.
- `docs/API.md` — public method signatures.
