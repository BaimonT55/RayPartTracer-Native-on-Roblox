# Release notes

## v15.0.0 — Open-source library release

### Product scope

RayPartTracer is a Luau library for client-side ray-traced image rendering and gameplay ray queries. It exposes rendering configuration and trace functions to scripts; it is not a complete in-game editor or game-building tool.

The v15.0.0 preparation focused the public package on those library capabilities:

- Removed the Roblox settings panel, gear-button bootstrap, panel skin, UI assets, and panel artwork.
- Kept the renderer's output view and image presentation path; this is the surface used to display the rendered image.
- Removed preset definitions and the `ApplyPreset` / `Presets` public API. Users configure explicit values through `SetConfig`.
- Removed the Build tool and its server-side placement endpoint because it was separate from rendering and ray-query functionality.
- Removed monetization / Game Pass checks from the library flow. The library does not gate its rendering or query API behind a purchase.
- Removed the Lumen engine from the supported configuration surface. `renderEngine` now accepts only `Classic` and `Realtime`.
- Renamed the refraction setting to `renderRefraction` because refraction is a general material feature, not a Lumen mode.
- Replaced older generated system/settings pages with focused technical documentation.
- Added the Reflective Room renderer example and expanded the Roblox usage guide with gameplay query examples.

### Important implementation note

The Lumen-only final-gather path, material response table, coloured transmissive shadow path, and Lumen-specific probe shading branches were removed from `TraceCore.lua`. The general refraction IOR lookup and optional probe-assisted PathTracing path remain as independent features.

### Third-party assets and integrations

The optional `integrations/QuixelPbrTool` utility prepares Quixel/Megascans files supplied by the user and can upload prepared images and meshes to a Roblox creator account. The repository does not grant ownership or redistribution rights to those source assets. The MIT license applies to RayPartTracer source code only; each imported asset remains governed by the license under which it was acquired. See the integration README and the applicable Quixel/Fab terms before using, uploading, sharing, or redistributing asset files.

### Development and validation disclosure

The project owner designed the project and its intended systems. The implementation code was generated with Claude Sonnet 5.5 (Free plan). This is disclosed in the repository README and `docs/DEVELOPMENT_AND_TESTING.md`.

Static Python checks passed for this package, and Roblox Studio runtime validation was completed by the project owner. Automated Luau CLI validation (`tools/run_all.py`) is configured in `.github/workflows/ci.yml`.
