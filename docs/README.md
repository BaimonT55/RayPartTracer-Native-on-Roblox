# Documentation

This documentation is split into onboarding, API/configuration references, and implementation deep dives.

## Start here

- [Installation](INSTALLATION.md) — add the ModuleScript to a Roblox experience.
- [API Reference](API.md) — supported public functions and contracts.
- [Configuration Reference](CONFIGURATION.md) — defaults, accepted values, and tuning controls.
- [System Deep Dives](systems/00-READER-GUIDE.md) — implementation-focused chapters for each major subsystem.

## Core technical references

- [Architecture, sequence, and data-flow diagrams](DIAGRAMS.md) — source-grounded Mermaid diagrams for subsystem boundaries, Actor messaging, still rendering, ray queries, and data contracts.

- [Architecture](ARCHITECTURE.md) — high-level module boundaries and runtime flow.
- [Rendering Pipeline](RENDERING_PIPELINE.md) — concise overview of ray/path tracing and output.
- [Limitations](LIMITATIONS.md) — platform dependencies and known constraints.

## Deep-dive chapters

1. [Runtime and module map](systems/01-runtime-and-module-map.md)
2. [TraceCore and ray evaluation](systems/02-trace-core-and-ray-evaluation.md)
3. [Lighting, emitters, and probe cache](systems/03-lighting-and-probe-cache.md)
4. [Materials, textures, and PBR](systems/04-materials-and-textures.md)
5. [Actor workers and parallel execution](systems/05-workers-and-parallel-execution.md)
6. [Classic, Realtime, and frame scheduling](systems/06-classic-realtime-and-frame-scheduling.md)
7. [Denoising and accumulation](systems/07-denoising-and-accumulation.md)
8. [Still rendering and image output](systems/08-still-render-and-image-output.md)
9. [Foreground character layer](systems/09-foreground-character-layer.md)
10. [Ray-query utilities and penetration](systems/10-ray-query-and-penetration.md)

## Release scope

For the v15.0.0 scope boundaries and authorship/validation details, see [Release Notes](../RELEASE_NOTES.md) and [Development and Testing](DEVELOPMENT_AND_TESTING.md).
