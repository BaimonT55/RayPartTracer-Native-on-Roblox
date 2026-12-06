# Release process

## Current source version

The checked-in public API reports `15.0.0` from `src/RayPartTracer/init.lua`. The root `VERSION` file is the release source-of-truth and must match that constant.

## Versioning policy

Use Semantic Versioning:

- **MAJOR**: breaking public API/configuration changes or removal of supported behaviour.
- **MINOR**: backward-compatible public features.
- **PATCH**: backward-compatible fixes, documentation corrections, and maintenance.

Before a release:

1. Update `VERSION`, `src/RayPartTracer/init.lua`, and `RELEASE_NOTES.md` to the same version.
2. Run the Python checks and the full Luau CLI suite described in [Contributing](../CONTRIBUTING.md).
3. Test in Roblox Studio and record the Roblox client/device used.
4. Review the README, API/configuration docs, diagrams, and example for consistency.
5. Commit the release and create an annotated Git tag named `vX.Y.Z` pointing at that commit.
6. Publish a GitHub Release for the same tag. Include highlights, breaking changes, installation notes, validation status, and known limitations.

Do not label a release as stable if its runtime validation is incomplete. State clearly which checks ran and which platforms were not tested.

## Current release status

The source currently identifies itself as **15.0.0**. A source version string and release notes are not, by themselves, proof that a GitHub Release or Git tag exists. Check the repository's Releases and Tags pages before describing it as a published GitHub release.
