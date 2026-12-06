# Limitations and validation

## Platform dependencies

- Rendering runs on the client and consumes that player's CPU and memory budget.
- Published experiences have EditableImage / EditableMesh access disabled by default. Enable the Mesh / Image APIs in the experience's Security settings only when the Creator Dashboard shows the experience/account is eligible. Roblox may require age or identity verification; requirements and labels can change. For asset-backed EditableImage / EditableMesh loading, the asset must be owned by or explicitly shared with the experience owner, Studio user, or applicable player/group role. See the current [EditableImage](https://create.roblox.com/docs/reference/engine/classes/EditableImage) and [EditableMesh](https://create.roblox.com/docs/reference/engine/classes/EditableMesh) documentation.
- Worker Actors provide parallel execution, but performance varies by device, available cores, scene complexity, and worker count.
- Texture and PBR paths increase memory use because image data and PBR mipmaps are copied or retained per worker (as an optional approach when scaling to large scenes, read-only texture and PBR mipmap data could be kept in a `SharedTable` instead of per-worker buffer copies).
- Large image sizes, high sample counts, high bounce counts, dense fog, many lights, and expensive denoisers can substantially increase render time.

## Visual limitations

- This is a software renderer implemented with Roblox APIs, not a replacement for Roblox's native real-time renderer.
- The image is an approximation of scene lighting and material behaviour. It should not be assumed to match a physically based offline renderer in all cases.
- Triplanar texture projection is used where mesh UV access is not available to the implementation; seams and scale differences may be visible.
- Temporal accumulation can retain stale information after rapid scene/camera changes until the render restarts or converges.
- Realtime coarse blocks reduce detail during camera motion.
- Denoising can soften thin geometry, small highlights, and high-frequency texture.

## Validation status

The repository includes static checks, diagnostics, self-tests, and mocked harness scenarios under `tools/` and `tests/Diagnostics/`.

For the packaged revision dated 2026-12-05, `check_locals.py`, `check_settings.py`, and
`check_worker_modules.py` passed, and the project owner completed runtime validation in
Roblox Studio. The headless Luau CLI suite (`tools/run_all.py`) is wired into
`.github/workflows/ci.yml` for automated checks with `luau`, `luau-compile`, and
`luau-ast`. See [Development and Testing](DEVELOPMENT_AND_TESTING.md) for the exact scope.

Test on your target low-end and high-end client devices before deploying to a live
production experience.

Before production use, validate: initial load, both render engines, RayTracing and PathTracing, still rendering, worker shutdown/restart, texture loading, EditableImage memory behaviour, and client disconnect/rejoin.
