# Development, authorship, and testing status

## Project authorship

The project owner designed RayPartTracer: its concept, goals, requirements, feature scope,
and intended system architecture.

The implementation code in this repository was generated with **Claude Sonnet 5.5
(Free plan)** from that design direction. The project owner is the designer, not the
person who manually authored the implementation code.

This disclosure describes the development process; it is not a claim that generated code
is correct, complete, or free of defects. AI-generated code can contain mistakes,
incorrect assumptions, edge-case failures, and issues that are not obvious from static
inspection.

## Validation performed for this packaged revision

The following checks were run on the packaged repository on **2026-12-05**:

| Check | Result | What it establishes |
|---|---|---|
| `tools/check_locals.py` | Passed | The configured top-level local-count limit was not exceeded |
| `tools/check_settings.py` | Passed | The 90 `render*` settings in `Config.lua` and `Types.lua` are consistent |
| `tools/check_worker_modules.py` | Passed | The checked worker module-copy list includes the dependency identified by the checker |

These are narrow static consistency checks. They do **not** prove that the renderer works
correctly in a live Roblox experience.

## Roblox Studio & Luau CLI validation

- **Roblox Studio runtime:** Run and verified by the project owner in Roblox Studio.
- **Luau CLI suite (`tools/run_all.py`):** Configured in `.github/workflows/ci.yml`
  (runs `luau-compile`, `tools/check_rt.py`, `tools/run_selftests.py`, and
  `tools/harness`). Not executed locally in this packaging environment because `luau`,
  `luau-compile`, and `luau-ast` were not installed here.
- **Cross-device testing:** Test on target low-end and high-end client devices before
  shipping in a live experience.

## Known uncertainty and possible undiscovered bugs

**Bugs may still exist and may not have been discovered yet.** This includes syntax or
runtime problems that require the Luau toolchain or Roblox Studio to reveal, as well as
rendering artefacts, race conditions, resource leaks, device-specific failures, and
unexpected behaviour in scenes or configurations that have not been tested.

Treat this repository as an experimental open-source project until the remaining
validation is completed. Review the code before using it in a production experience,
and report reproducible issues with the Roblox version, device, render mode, settings,
and steps to reproduce.

## Reproducing the full validation

Install a compatible Luau CLI release containing `luau`, `luau-compile`, and `luau-ast`.
Then follow the commands in [Contributing](../CONTRIBUTING.md). Finally, open the project
in Roblox Studio and run the live test checklist in [Limitations](LIMITATIONS.md).
