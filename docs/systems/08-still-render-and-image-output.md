# 08 — Still rendering and image output

## 1. Still render is a separate lifecycle

`RenderStill()` starts a frozen-camera workflow that produces one high-quality image. It is separate from the normal live frame loop. The renderer captures the current camera reference, camera type, transform, field of view, and viewport, then switches the camera to Scriptable so the view does not move during the still operation.

The still state advances through phases exposed by `GetStillPhase()`:

`start -> render -> dump -> post -> done`

`FinishStill()` requests that sample collection stop and the current samples be finished. `ExitStill()` restores the camera type and returns the renderer to normal operation.

## 2. Render phase

The still path uses still-specific configuration for sample count, bounce count, aperture/focus, budget, and related quality controls. It is designed to spend more work on a single view than the interactive live path. The controller coordinates worker progress and records the result for post-processing.

A still render can be initiated while the normal mode is `Default`; it is not merely a button that increases live quality. This distinction is useful when designing an application workflow: capture a view, render it, present the finished image, then exit or restart the still session.

## 3. Post-processing phase

After sample collection, the still pipeline performs its finishing operations. The code includes a Non-Local Means option and other image finishing steps such as bloom and colour grading, according to the active settings. The order and exact parameters should be read from `Still.lua`; do not assume all finishing stages are always enabled.

## 4. Output surface

`Renderer/View.lua` owns the render output surface. The controller creates the output GUI/image objects and writes the worker-composed image into the EditableImage-backed target. This output display is intentionally retained in the open-source edition because it is how users see the generated image.

The settings/control panel is not part of this surface. Applications may call the API from scripts and build their own controls if desired.

## 5. EditableImage dependency

The renderer depends on Roblox image/mesh API access for the EditableImage workflow. The renderer source documents the Studio security setting **Allow Mesh & Image APIs** as a requirement. Availability and permissions can differ between Studio and published experiences, so validate the target experience's settings and runtime behaviour.

If the output image cannot be created or read, inspect the renderer's error/fallback path and use `GetState()`, `GetStats()`, and `GetDiag()` for context.

## 6. Frame readback

`GetFrame()` attempts to read RGBA pixels from the current EditableImage and returns width, height, pixel buffer, and source metadata. If that readback is unavailable, a diagnostic worker-buffer fallback may be available when diagnostics are enabled. That fallback is not a guaranteed production capture API; it exists for diagnostics.

## 7. Practical still workflow

```lua
local RPT = require(game.ReplicatedStorage.RayPartTracer)

RPT.SetConfig({
    renderMode = "Default",
    -- Set still-specific options in the configuration used by this version.
})

RPT.RenderStill()

-- Poll from your own controller/script; do not block the render thread.
local phase = RPT.GetStillPhase()
print("Still phase:", phase)

-- When you decide the current sample count is sufficient:
-- RPT.FinishStill()
-- When finished and ready to return control:
-- RPT.ExitStill()
```

The snippet intentionally leaves setting names to the versioned configuration reference; inspect `Config.lua` for the exact still-specific keys before copying additional options.

## 8. Common operational mistakes

- Moving the camera while a still is active: the still workflow intentionally freezes it.
- Forgetting to call `ExitStill()`: the camera can remain in the still lifecycle.
- Assuming `GetFrame()` always returns a buffer: EditableImage readback can fail or be unavailable.
- Treating the output GUI as the removed settings UI: the output target is essential to display the render.
