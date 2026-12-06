# RayPartTracer

**Native ray tracing and path tracing for Roblox.**

RayPartTracer is a Luau library for Roblox experiences with two capabilities:

- **Image rendering:** a client-side software renderer that traces the 3D scene and displays a ray-traced or path-traced image with lighting, reflections, materials, textures, denoising, and progressive rendering.
- **Gameplay ray queries:** script-callable traces, line-of-sight checks, and penetration rules. These query functions are independent of the image renderer.

## Features

- Ray tracing and progressive multi-bounce path tracing.
- Classic and Realtime render scheduling.
- Roblox materials, textures, SurfaceAppearance, and optional PBR-map evaluation.
- Sun/sky lighting, Neon emission, reflections, shadows, fog, and optional probe-assisted lighting.
- Denoising, still-image rendering, and parallel work distribution through Roblox Actors.
- Penetration-aware traces, line-of-sight queries, and ray-path visualization.

## Quick start

1. Install the ModuleScript using [Installation](docs/INSTALLATION.md).
2. Require it from a **LocalScript**.
3. Configure the renderer and select its mode:

```lua
local RPT = require(game:GetService("ReplicatedStorage"):WaitForChild("RayPartTracer"))

RPT.SetConfig({
    renderEngine = "Realtime",
    renderSize = 240,
    renderBounces = 3,
    renderMaxSamples = 128,
    renderWorkers = 4,
    renderDenoise = true,
    renderDenoiseMode = "SVGF",
})

RPT.SetRenderMode("PathTracing")
```

`renderSize` is measured in pixels and sets the longer side of the output image; the shorter side follows the viewport aspect ratio. A value of 240 is a modest starting resolution, not a performance guarantee. Frame rate and render time depend on the device, scene complexity, textures, lighting, sample count, and worker count. Measure on target devices with `RPT.GetStats()` and the [benchmark guide](docs/BENCHMARKS.md).

## Examples

- [Reflective Room](examples/ReflectiveRoom.client.lua) — end-to-end client renderer example.
- [Roblox usage guide](docs/ROBLOX_USAGE.md) — practical LocalScript setup plus line-of-sight and penetration-trace snippets.

## Documentation

| Goal | Guide |
|---|---|
| Install and understand the runtime | [Installation](docs/INSTALLATION.md) · [Architecture](docs/ARCHITECTURE.md) |
| Use functions and configure settings | [API](docs/API.md) · [Configuration](docs/CONFIGURATION.md) |
| Add rendering or gameplay queries to a Roblox experience | [Roblox usage](docs/ROBLOX_USAGE.md) |
| Understand rendering stages and constraints | [Rendering pipeline](docs/RENDERING_PIPELINE.md) · [Limitations](docs/LIMITATIONS.md) |
| Test, benchmark, or contribute | [Development and testing](docs/DEVELOPMENT_AND_TESTING.md) · [Benchmarks](docs/BENCHMARKS.md) · [Contributing](CONTRIBUTING.md) |
| Explore implementation details | [System deep dives](docs/systems/00-READER-GUIDE.md) |
| Prepare external PBR assets | [QuixelPbrTool guide](integrations/QuixelPbrTool/README.md) |
| Understand versioning and releases | [Release process](docs/RELEASING.md) · [Release notes](RELEASE_NOTES.md) |

## Repository layout

```text
src/RayPartTracer/       Public Luau library and runtime modules
examples/                Runnable example LocalScripts
docs/                    User guides and technical documentation
docs/systems/            Subsystem deep dives
tests/                   Development diagnostics and tests
tools/                   Static checks and test runners
integrations/             Optional companion tools
```

The optional QuixelPbrTool prepares external PBR assets; it is not required by the runtime library. Third-party assets remain subject to their own licenses and terms.

## Development and validation

See [Development and Testing](docs/DEVELOPMENT_AND_TESTING.md) for checks, runtime validation status, and authorship disclosure. Performance varies by device; consult [Limitations](docs/LIMITATIONS.md) before making performance assumptions.

## Roblox requirements

The screen renderer uses Roblox's EditableImage path. In Studio, enable **Allow Mesh & Image APIs** under Experience Settings → Security. For published experiences, the corresponding Creator Dashboard setting is **Enable Mesh / Image APIs**. Roblox also applies asset access permissions and device-specific editable-memory limits. Check the current [EditableImage documentation](https://create.roblox.com/docs/reference/engine/classes/EditableImage) and [EditableMesh documentation](https://create.roblox.com/docs/reference/engine/classes/EditableMesh). Gameplay ray queries do not require the image renderer.

## License

RayPartTracer source code is licensed under the [MIT License](LICENSE). This does not grant rights to third-party assets processed by optional tools.
