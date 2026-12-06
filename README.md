# RayPartTracer

**Native ray tracing and path tracing for Roblox.**

RayPartTracer is a client-side Luau library that casts rays through a Roblox 3D scene, evaluates lighting and material response, and displays the result through an editable-image view. It also exposes independent ray-query utilities for gameplay logic such as line of sight and penetration-aware traces.

## Features

- **Ray tracing and path tracing** for visibility, shadows, reflections, and multi-bounce light transport.
- **Classic and Realtime render engines**, including progressive samples and adaptive image blocks while the camera moves.
- **Materials and textures**, including Roblox materials, Decal/Texture content, SurfaceAppearance maps, and optional PBR evaluation.
- **Lighting and image processing**: sun/sky, Neon emission, optional probes, fog, soft shadows, and denoising.
- **Still rendering** for a frozen camera and higher-quality output.
- **Parallel rendering** with Roblox Actors coordinated by a client controller.
- **Gameplay ray queries** for line-of-sight checks, penetration rules, and ray visualization.

## Scope

This library provides two capabilities:

1. **Image rendering:** a client-side software renderer that draws a traced view of the Roblox scene into an image displayed by the library.
2. **Gameplay ray queries:** functions that let game scripts test visibility or trace through selected objects according to rules you define.

It is a code library, not a complete in-game editor or game-building product. Your experience calls its API from Luau scripts and can build its own controls around that API.

## Quick start

1. Install the ModuleScript using [the installation guide](docs/INSTALLATION.md).
2. Require it from a **LocalScript**.
3. Configure the renderer. `renderSize` is the number of pixels along the longer side of the output image; the other side follows the viewport aspect ratio.

```lua
local RPT = require(game:GetService("ReplicatedStorage"):WaitForChild("RayPartTracer"))

RPT.SetConfig({
    renderMode = "PathTracing",
    renderEngine = "Realtime",
    renderSize = 240, -- 240 pixels on the longer image side
    renderBounces = 3,
    renderMaxSamples = 128,
    renderWorkers = 4,
    renderDenoise = true,
    renderDenoiseMode = "SVGF",
})
```

This is a low-resolution starting point, not an FPS promise. Actual frame rate and render time depend on the client device, viewport, scene complexity, textures, lighting, and worker count. Measure on the devices you intend to support. See [Roblox usage](docs/ROBLOX_USAGE.md) and [benchmarks](docs/BENCHMARKS.md).

## Examples

- [Reflective Room](examples/ReflectiveRoom.client.lua) — end-to-end renderer setup and a small material test scene.
- [Roblox usage guide](docs/ROBLOX_USAGE.md) — short examples for still rendering, line of sight, and penetration-aware gameplay traces.

## Documentation

| Need | Read |
|---|---|
| Understand the architecture and data flow | [Architecture](docs/ARCHITECTURE.md) |
| Install in Roblox Studio | [Installation](docs/INSTALLATION.md) |
| Use the public API or configure settings | [API reference](docs/API.md) and [configuration](docs/CONFIGURATION.md) |
| Understand rendering internals | [Rendering pipeline](docs/RENDERING_PIPELINE.md) and [system deep dives](docs/systems/00-READER-GUIDE.md) |
| Integrate rendering and gameplay queries | [Roblox usage guide](docs/ROBLOX_USAGE.md) |
| Check platform requirements and known limits | [Limitations and validation](docs/LIMITATIONS.md) |
| Run tests or contribute | [Contributing](CONTRIBUTING.md) and [development/testing](docs/DEVELOPMENT_AND_TESTING.md) |
| Reproduce performance measurements | [Benchmarks](docs/BENCHMARKS.md) |
| Prepare a release | [Release process](docs/RELEASING.md) and [release notes](RELEASE_NOTES.md) |

## Repository layout

```text
RayPartTracer/
├── src/RayPartTracer/       Runtime library (public ModuleScript)
│   ├── Renderer/            Camera loop, image output, workers, textures, stills
│   ├── Layers/              Foreground and character composition helpers
│   ├── TraceCore.lua        Ray/path evaluation core
│   ├── Pbr.lua              Material and PBR evaluation
│   ├── Denoise.lua          Image denoising
│   └── Config.lua           Configuration defaults and validation
├── examples/                Runnable LocalScript examples
├── docs/                    User and technical documentation
├── integrations/            Optional companion utilities
├── tests/                   Development diagnostics and self-tests
└── tools/                   Static checks and test runners
```

The optional `integrations/QuixelPbrTool/` utility prepares PBR maps and meshes supplied by the user. It is not a runtime dependency. Quixel/Fab assets remain subject to their own licenses; see that tool's README before using or distributing asset files.

## Development and validation

Static checks and the Luau CLI test workflow are documented in [Development and Testing](docs/DEVELOPMENT_AND_TESTING.md). Runtime behaviour and performance should also be checked in Roblox Studio on target client devices. The benchmark guide explains how to collect comparable results; it does not claim universal performance figures.

## Requirements

- Roblox client execution for image rendering.
- Roblox's **Mesh / Image APIs** enabled for the experience where required by the current Creator Dashboard eligibility and security settings. Published experiences have these APIs disabled by default; see [Roblox usage](docs/ROBLOX_USAGE.md).
- Rojo is recommended for building and syncing the project.

## License

The RayPartTracer source code is licensed under the [MIT License](LICENSE). Third-party assets and external tools may have separate terms; the MIT license does not grant rights to Quixel/Fab content.
