# RayPartTracer

**Native Ray & Path Tracer on Roblox.**

RayPartTracer is a Luau library that traces the Roblox 3D scene on the client, evaluates lighting and material response, and presents the resulting image through Roblox's editable-image rendering path. It also exposes a small ray-query API for gameplay systems.

> This repository is a code-first library. It does not ship an in-game settings panel, gear button, build-tool interface, monetization gate, or preset collection. Configure it from your own LocalScripts with `SetConfig`. The render-output surface is retained because it is how the picture is displayed.

## What it provides

- **Ray tracing** for direct visibility, shadows, reflections, and scene queries.
- **Path tracing** with multi-bounce light transport and progressive sample accumulation.
- **Realtime camera mode** that refreshes the view while the camera moves and adapts pixel block size to a target frame rate.
- **Material and texture support**, including Roblox materials, textures, SurfaceAppearance maps, and optional PBR evaluation.
- **Lighting features** such as sun/sky response, Neon emission sampling, optional probe-assisted indirect lighting, fog, and soft shadows.
- **Denoising and still rendering** for cleaner accumulated images and higher-quality frozen-camera output.
- **Parallel workers** using Roblox Actors, with the main client coordinating jobs and assembling image updates.
- **Gameplay ray utilities** for penetration-aware traces, line-of-sight checks, and beam visualization.

## Scope

RayPartTracer is a focused rendering and ray-query library configured through `SetConfig` (supported engines: `Classic` and `Realtime`; optional probe-assisted lighting under `PathTracing`). In-game control UI, presets, build tools, and monetization gates are excluded—see [Release Notes](RELEASE_NOTES.md) for the v15.0.0 scope summary.

## Quick start

1. Build the project with Rojo (see [Installation](docs/INSTALLATION.md)).
2. Require `ReplicatedStorage.RayPartTracer` from a **LocalScript**.
3. Set the options you need with `SetConfig`.
4. Select `RayTracing` or `PathTracing` with `SetRenderMode`.

```lua
local RPT = require(game.ReplicatedStorage.RayPartTracer)

RPT.SetConfig({
    renderMode = "PathTracing",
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

## Example

The repository contains exactly one end-to-end example: [Reflective Room](examples/ReflectiveRoom.client.lua). It builds a small material test scene and configures the renderer through code—no control UI or preset is involved.

## Documentation

- [Architecture](docs/ARCHITECTURE.md) — modules, worker model, data flow, and runtime boundaries.
- [Installation](docs/INSTALLATION.md) — Rojo and manual Studio installation.
- [API Reference](docs/API.md) — public functions and configuration patterns.
- [Configuration Reference](docs/CONFIGURATION.md) — supported settings, defaults, ranges, and nested render options.
- [Rendering Pipeline](docs/RENDERING_PIPELINE.md) — ray/path tracing, materials, lighting, denoising, and image output.
- [Limitations and Validation](docs/LIMITATIONS.md) — platform requirements, performance considerations, and what has not been verified.
- [Development and Testing](docs/DEVELOPMENT_AND_TESTING.md) — authorship disclosure, checks run, and remaining validation.
- [Roblox Usage Guide](docs/ROBLOX_USAGE.md) — practical LocalScript integration, still rendering, ray queries, and runtime stats.
- [Performance Benchmarks](docs/BENCHMARKS.md) — reproducible worker-scaling tests, measurement rules, and result reporting.
- [Release Process](docs/RELEASING.md) — semantic versioning, release checklist, and tag policy.

## Development and validation

Static Python checks (`check_locals.py`, `check_settings.py`, `check_worker_modules.py`) passed on this revision, runtime validation has been run in **Roblox Studio**, and full Luau CLI checks (`tools/run_all.py`) are wired into `.github/workflows/ci.yml`. See [Development and Testing](docs/DEVELOPMENT_AND_TESTING.md) for authorship disclosure and validation details.

## Requirements

- Roblox client execution.
- `EditableImage` support enabled in the experience's security settings (**Allow Mesh & Image APIs**).
- A Rojo workflow is recommended.

## Repository layout

The repository is grouped by purpose. The public runtime source remains under
`src/RayPartTracer` so the Rojo mapping and ModuleScript hierarchy stay predictable.

```text
RayPartTracer/
├── src/
│   └── RayPartTracer/       Runtime library (public ModuleScript)
│       ├── Renderer/        Camera loop, output, workers, textures, stills
│       ├── Layers/          Foreground and character composition helpers
│       ├── TraceCore.lua    Ray/path evaluation core
│       ├── Pbr.lua          Material and PBR evaluation
│       ├── Denoise.lua      Image denoising
│       ├── Config.lua       Configuration defaults and validation
│       └── ...              Public API and supporting modules
├── examples/
│   └── ReflectiveRoom.client.lua
├── docs/                    Technical documentation and references
├── tests/
│   ├── Diagnostics/         Development-only Luau diagnostics/self-tests
│   └── README.md
├── tools/                   Static checks, test runners, and mock harness
├── integrations/
│   └── QuixelPbrTool/        Optional external PBR asset-preparation utility
├── default.project.json     Production Rojo mapping
└── dev.project.json         Development Rojo mapping (includes diagnostics)
```

### Where to start

| If you want to... | Start here |
|---|---|
| Understand the project | This README, then [Architecture](docs/ARCHITECTURE.md) |
| Study each subsystem in depth | [System Deep Dives](docs/systems/00-READER-GUIDE.md) |
| Install it in Roblox Studio | [Installation](docs/INSTALLATION.md) |
| Call the library from Luau | [API Reference](docs/API.md) |
| Tune renderer behaviour | [Configuration Reference](docs/CONFIGURATION.md) |
| Understand the image-generation stages | [Rendering Pipeline](docs/RENDERING_PIPELINE.md) |
| Run checks or contribute | [Contributing](CONTRIBUTING.md) and `tools/` |
| Prepare external PBR assets | `integrations/QuixelPbrTool/README.md` |

The Quixel PBR utility is an optional companion tool, not a runtime dependency of
RayPartTracer. You can ignore `integrations/` if your workflow does not use it.

## Explore the internals

Want to go beyond setup and API usage? The [System Deep Dives reader guide](docs/systems/00-READER-GUIDE.md) maps the runtime and suggests a reading order. Each chapter explains one part of the implementation and links to its source modules.

| Topic | Deep dive |
|---|---|
| Runtime structure and module boundaries | [Runtime and module map](docs/systems/01-runtime-and-module-map.md) |
| Ray evaluation, hits, and path samples | [Trace core](docs/systems/02-trace-core-and-ray-evaluation.md) |
| Sun, emitters, and probe-assisted lighting | [Lighting and probe cache](docs/systems/03-lighting-and-probe-cache.md) |
| Roblox materials, textures, and PBR maps | [Materials and textures](docs/systems/04-materials-and-textures.md) |
| Actor workers and parallel execution | [Workers](docs/systems/05-workers-and-parallel-execution.md) |
| Classic and Realtime modes, frame scheduling | [Render scheduling](docs/systems/06-classic-realtime-and-frame-scheduling.md) |
| Progressive samples and image cleanup | [Denoising and accumulation](docs/systems/07-denoising-and-accumulation.md) |
| Frozen-camera renders and image display | [Still rendering and output](docs/systems/08-still-render-and-image-output.md) |
| Character rendering over the traced scene | [Foreground character layer](docs/systems/09-foreground-character-layer.md) |
| Penetration, line of sight, and gameplay traces | [Ray-query utilities](docs/systems/10-ray-query-and-penetration.md) |

For a guided route, start with the [module map](docs/systems/01-runtime-and-module-map.md), follow a pixel through [TraceCore](docs/systems/02-trace-core-and-ray-evaluation.md), then read [materials](docs/systems/04-materials-and-textures.md) and [lighting](docs/systems/03-lighting-and-probe-cache.md). Continue with [workers](docs/systems/05-workers-and-parallel-execution.md), [scheduling](docs/systems/06-classic-realtime-and-frame-scheduling.md), and the [output stages](docs/systems/07-denoising-and-accumulation.md). If you are here for gameplay queries, jump straight to [ray-query utilities](docs/systems/10-ray-query-and-penetration.md).

## License

Licensed under the [MIT License](LICENSE).

