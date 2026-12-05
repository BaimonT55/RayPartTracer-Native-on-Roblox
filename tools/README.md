# Developer tools

These scripts support static validation and local test execution. They are not required
by the Roblox runtime.

- `check_*.py` — focused static consistency checks.
- `run_all.py` — orchestrates the validation suite.
- `run_selftests.py` — runs deterministic Luau self-tests using the CLI runtime.
- `harness/` — mocked Roblox environment and renderer/worker scenarios.
- `shim.lua` — small stand-ins used by the pure-math self-test runner.

Run commands from the repository root; see [Contributing](../CONTRIBUTING.md).
