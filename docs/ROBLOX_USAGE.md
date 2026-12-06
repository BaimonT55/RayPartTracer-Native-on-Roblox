# Roblox usage guide

This guide demonstrates the supported integration pattern: install the ModuleScript, configure it from a client LocalScript, then use either the image renderer or the independent gameplay ray-query API.

## 1. Install

1. Build with Rojo using `default.project.json`, or copy `src/RayPartTracer` into `ReplicatedStorage` as a ModuleScript named `RayPartTracer`.
2. In Roblox Studio, enable **Allow Mesh & Image APIs** in the experience security settings so `EditableImage` can be used.
3. Put renderer startup code in `StarterPlayerScripts` as a LocalScript. Image rendering is client-only.

## 2. Start realtime path tracing

```lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RPT = require(ReplicatedStorage:WaitForChild("RayPartTracer"))

print("RayPartTracer", RPT.GetVersion())

RPT.SetConfig({
    renderMode = "PathTracing",
    renderEngine = "Realtime",
    renderSize = 240,
    renderBounces = 3,
    renderMaxSamples = 128,
    renderWorkers = 4,
    renderShadows = true,
    renderReflections = true,
    renderDenoise = true,
    renderDenoiseMode = "SVGF",
})

RPT.SetRenderMode("PathTracing")
```

The library owns its render-output view. It does not create a settings panel or preset UI; your experience may provide its own controls and call the public API.

## 3. Render a frozen high-quality image

Call `RenderStill()` after the player has positioned the camera. Poll `GetStillPhase()` for progress, call `FinishStill()` to stop collecting samples early, and `ExitStill()` to restore normal camera control.

```lua
RPT.RenderStill()

while RPT.GetStillPhase() ~= "done" do
    task.wait(0.25)
end

-- Keep the still visible until you explicitly leave still mode.
-- RPT.ExitStill()
```

## 4. Gameplay ray queries

The ray-query API is separate from the renderer. It can be used for line-of-sight, penetration-aware hits, or debug visualization.

```lua
local origin = workspace.CurrentCamera.CFrame.Position
local direction = workspace.CurrentCamera.CFrame.LookVector * 500

local result = RPT.Trace(origin, direction, {
    maxDistance = 500,
    maxPenetrations = 0,
})

if result.finalHit then
    print("Hit:", result.finalHit.Instance:GetFullName())
else
    print("No blocking hit")
end
```

For simple visibility checks, use `RPT.CanSeePoint(origin, point)` or `RPT.CanSeePart(origin, part)`. These helpers deliberately disable penetration so blockers remain blockers.

## 5. Read runtime statistics

```lua
local stats = RPT.GetStats()
print("FPS", stats.fps, "workers", stats.workers)
print("resolution", stats.width, stats.height, "samples/s", stats.samplesPerSecond)
```

For repeatable worker scaling tests, see [Performance benchmarks](BENCHMARKS.md). Do not treat one device's results as a universal performance guarantee.

## Full example

The repository's end-to-end [Reflective Room example](../examples/ReflectiveRoom.client.lua) creates a material test scene and enables realtime PathTracing with reflections, probes, and denoising. Use that as the reference scene rather than duplicating its setup in another demo.
