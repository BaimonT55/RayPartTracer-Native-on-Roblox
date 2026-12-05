# Contributing

Thanks for considering a contribution to RayPartTracer.

## Before opening a pull request

1. Describe the user-visible problem or technical improvement.
2. Keep changes focused; avoid unrelated refactors in the rendering core.
3. Preserve the separation between the render-output view and application-owned controls. This library intentionally has no settings panel or control UI.
4. Do not reintroduce preset profiles, the removed Lumen mode, build-tool UI, or monetization checks.
5. Update `docs/` whenever a public API, configuration key, algorithm, or runtime requirement changes.
6. Add or update diagnostics/self-tests when a pure function or deterministic subsystem changes.

## Local checks

Run the Python checks:

```bash
python3 tools/check_locals.py
python3 tools/check_settings.py
python3 tools/check_worker_modules.py
```

When the Luau command-line tools are installed, run the complete validation suite:

```bash
python3 tools/run_all.py /path/to/luau-binaries --quick
python3 tools/run_all.py /path/to/luau-binaries
```

The full suite includes compilation, static module-wiring checks, pure-math self-tests, and mocked worker/render scenarios. It does not replace a Roblox Studio test on actual target devices.

## Pull request checklist

- [ ] Public API and types remain consistent.
- [ ] Configuration defaults, validation, and documentation agree.
- [ ] Worker modules required by `TraceCore` are copied into worker Actors.
- [ ] No Roblox control UI or removed feature has been reintroduced.
- [ ] One-example policy is preserved; update the existing example rather than adding another full demo.
- [ ] Validation results and any untested behaviour are stated clearly.


## Documentation standards

When changing a subsystem, update the matching chapter under `docs/systems/` as well as the API/configuration reference when public behaviour changes. Explain the actual implementation and its dependencies; distinguish implemented behaviour from planned work or general rendering theory. Include source file links, data contracts, failure modes, and measurable trade-offs. Do not document removed presets, the dedicated Lumen engine, Game Pass gates, or settings-panel UI as active features.
