# Roblox usage guide

RayPartTracer has two separate use cases: drawing a ray-traced image on the local player's screen, and running ray queries from gameplay scripts. The query API does not require the image renderer to be active.

## 1. Install and enable image rendering

1. Build with Rojo using `default.project.json`, or copy `src/RayPartTracer` into `ReplicatedStorage` as a ModuleScript named `RayPartTracer`.
2. For published experiences, EditableImage / EditableMesh APIs are disabled by default. In Studio, open **Experience Settings → Security** and enable **Allow Mesh & Image APIs**. In Creator Dashboard, the corresponding setting is **Enable Mesh / Image APIs**.
3. Roblox may restrict access based on the experience, creator permissions, or current platform eligibility. Follow the eligibility message shown in Studio or Creator Dashboard; do not assume the setting is available to every account.
4. Only load assets the experience is permitted to access. Roblox checks ownership or explicit sharing permissions for editable image and mesh assets; the exact permitted owner can depend on whether the call is made in Studio, on the client, or by a group-owned experience.
5. Put renderer startup code in `StarterPlayerScripts` as a LocalScript. The screen renderer is client-only.

Roblox can change API eligibility and permissions. Before publishing, check the current [EditableImage documentation](https://create.roblox.com/docs/reference/engine/classes/EditableImage), [EditableMesh documentation](https://create.roblox.com/docs/reference/engine/classes/EditableMesh), and [AssetService documentation](https://create.roblox.com/docs/reference/engine/classes/AssetService). EditableImage has strict client-side memory budgets; creation can fail when the device budget is exhausted, and only one displayed EditableImage can be updated per frame.

## 2. Start realtime path tracing

`renderSize` is measured in **pixels**, not studs or UI scale. It sets the longer side of the rendered image; the shorter side follows the viewport aspect ratio. For example, `240` means a maximum image dimension of 240 pixels (not necessarily 240 × 240).

```lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RPT = require(ReplicatedStorage:WaitForChild("RayPartTracer"))

print("RayPartTracer", RPT.GetVersion())

RPT.SetConfig({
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

This example selects the mode once with `SetRenderMode`. Alternatively, set `renderMode = "PathTracing"` inside `SetConfig` and omit the `SetRenderMode` call; there is no need to do both.

A 240-pixel output is a deliberately small starting point. It does not imply a particular FPS or render time. Device CPU capacity, viewport, scene geometry, texture/PBR reads, lighting, sample count, and worker count all affect performance. Start modestly and use `GetStats()` plus the [benchmark guide](BENCHMARKS.md) on the target device.

The library creates its own render-output view. It does not provide an in-game settings panel; your experience can add its own controls and call the public API.

## 3. Render a frozen high-quality image

Call `RenderStill()` after the player has positioned the camera. Poll `GetStillPhase()` for progress, call `FinishStill()` to stop collecting samples early, and `ExitStill()` to restore normal camera control.

```lua
RPT.RenderStill()

while RPT.GetStillPhase() ~= "done" do
    task.wait(0.25)
end

-- RPT.ExitStill()
```

## 4. Gameplay ray queries

These functions are independent of the image renderer. Put gameplay-query code in a Script or LocalScript as appropriate for your game logic. For authoritative server decisions, run the query on the server.

### Line of sight

`CanSeePoint` returns a boolean and the first blocking hit (or nil when clear). It deliberately disables penetration, so a global penetration rule cannot make a visibility check see through a wall.

```lua
local origin = character.Head.Position
local target = targetCharacter.Head.Position

local visible, blocker = RPT.CanSeePoint(origin, target)

if visible then
    print("Target is visible")
else
    print("Blocked by", blocker and blocker.Instance:GetFullName() or "unknown")
end
```

To test visibility to a BasePart rather than a point, use `RPT.CanSeePart(origin, targetPart)`. The target must have `CanQuery = true`. Pass `{ sampleCorners = true }` to test the centre plus eight inset corner points.

### Penetration-aware trace

A penetration rule decides which hit objects a ray may pass through. This example lets a ray pass through objects tagged `RayPenetrable` and stop at the first other object.

```lua
local origin = character.Head.Position
local direction = character.Head.CFrame.LookVector * 500

local result = RPT.Trace(origin, direction, {
    maxDistance = 500,
    maxPenetrations = 4,
    rule = RPT.Rules.ByTag("RayPenetrable"),
})

for _, instance in result.penetrated do
    print("Passed through:", instance:GetFullName())
end

if result.finalHit then
    print("Stopped at:", result.finalHit.Instance:GetFullName())
else
    print("No blocking hit within range")
end
```

Tag a Part or its containing Model with `RayPenetrable` using CollectionService. When the tag is on a Model, the whole Model counts as one penetration. You can also define a custom rule; return the hit Instance (or an ancestor containing it) to pass through, or return nil to stop.

## 5. Read runtime statistics

```lua
local stats = RPT.GetStats()
print("FPS", stats.fps, "workers", stats.workers)
print("resolution", stats.width, stats.height, "samples/s", stats.samplesPerSecond)
```

For repeatable worker-scaling tests, see [Performance benchmarks](BENCHMARKS.md). Do not treat one device's results as a universal performance guarantee.

## Full renderer example

The end-to-end [Reflective Room example](../examples/ReflectiveRoom.client.lua) creates a material test scene and enables realtime PathTracing with reflections, probes, and denoising. Use it as the renderer reference; the short gameplay examples above cover the separate query API.
