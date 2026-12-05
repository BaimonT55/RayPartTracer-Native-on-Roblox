# Open-source preparation notes

## Scope changes

- Bumped the public library version to `15.0.0` because this preparation removes previously exposed APIs and configuration options.

- Removed the Roblox settings panel, gear-button bootstrap, panel skin, UI assets, and panel artwork.
- Kept the renderer's output view and image presentation path.
- Removed preset definitions and the `ApplyPreset` / `Presets` public API.
- Removed the Build tool and its server-side placement endpoint because it was a separate in-game control feature, not part of rendering.
- Removed the Lumen engine from the supported configuration surface. `renderEngine` now accepts only `Classic` and `Realtime`.
- Renamed the refraction setting to `renderRefraction` because refraction is a general material feature, not a Lumen mode.
- Removed obsolete generated settings/system docs and replaced them with focused technical documentation.
- Added one complete example: `examples/ReflectiveRoom.client.lua`.

## Important implementation note

The Lumen-only final-gather path, material response table, coloured transmissive shadow path, and Lumen-specific probe shading branches have been removed from `TraceCore.lua`. The general refraction IOR lookup and optional probe-assisted PathTracing path remain as independent features.

## Game Pass

The supplied source already identified v14.6 as the point where Game Pass checks were removed. This release keeps that unrestricted model and removes stale monetization/UI descriptions from the public documentation.

## Development and validation disclosure

The project owner designed the project and its intended systems. The implementation code
was generated with Claude Sonnet 5.5 (Free plan). This is disclosed in the repository
README and `docs/DEVELOPMENT_AND_TESTING.md`.

Static Python checks passed for this package, and Roblox Studio runtime validation was
completed by the project owner. Automated Luau CLI validation (`tools/run_all.py`) is
configured in `.github/workflows/ci.yml`.
