#!/usr/bin/env python3
"""Run every check and headless test of the project with one command.

    python3 tools/run_all.py <luau-dir> [--quick]

<luau-dir> is the folder with the Luau command line tools (download "luau-ubuntu.zip" / "luau-macos.zip" /
"luau-windows.zip" from https://github.com/luau-lang/luau/releases and unzip it; it holds luau, luau-compile and
luau-ast). Nothing here needs Roblox Studio.

What runs
  1. luau-compile on every .lua file                      (syntax, "too many locals")
  2. tools/check_locals.py     top-level local count per file (limit 200)
  3. tools/check_settings.py   Config.lua / Types.lua / renderer users of settings agree
  4. tools/check_rt.py         the Renderer parts: every RT.name that is read is written (and the other way round)
     tools/check_worker_modules.py   every module TraceCore requires is copied into the worker Actors
  5. tools/run_selftests.py    pure-maths self tests (maths, PBR, foreground layer, probe grid)
  6. tools/harness             the main thread (Renderer, Config) under a mock of Roblox; worker Actors are
                               faked, or - "live" scenarios - the REAL RenderWorker / PostWorker / TraceCore run
                               against a mock raycast and the picture is checked
     --quick skips the slow live scenarios.
Exit code 0 = everything passed.
"""
import pathlib
import re
import subprocess
import sys
import time

root = pathlib.Path(__file__).resolve().parent.parent
here = root / "tools"
args = [a for a in sys.argv[1:] if not a.startswith("--")]
quick = "--quick" in sys.argv
if not args:
    print(__doc__)
    sys.exit(2)
luau_dir = pathlib.Path(args[0])
exe = ".exe" if sys.platform == "win32" else ""
LUAU = str(luau_dir / ("luau" + exe))
COMPILE = str(luau_dir / ("luau-compile" + exe))
AST = str(luau_dir / ("luau-ast" + exe))
for tool in (LUAU, COMPILE, AST):
    if not pathlib.Path(tool).exists():
        sys.exit(f"missing {tool} (see the top of this file)")

failures = []


def step(name: str, ok: bool, detail: str = ""):
    print(("PASS  " if ok else "FAIL  ") + name + (("  - " + detail) if detail else ""))
    if not ok:
        failures.append(name)


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, cwd=str(root), **kw)


# 1 ------------------------------------------------------------------------------------------------ compile
bad = []
files = sorted(p for p in (root / "src").rglob("*.lua")) + sorted(p for p in (root / "tests").rglob("*.lua"))
for f in files:
    r = run([COMPILE, "--null", str(f)])
    if r.returncode != 0:
        bad.append(f"{f.relative_to(root)}: {(r.stderr or r.stdout).strip()[:200]}")
step(f"compile {len(files)} files", not bad, "; ".join(bad))

# 2-5 ---------------------------------------------------------------------------------------------- python checks
for name, cmd in (
    ("check_locals", [sys.executable, str(here / "check_locals.py")]),
    ("check_settings", [sys.executable, str(here / "check_settings.py")]),
    ("check_rt", [sys.executable, str(here / "check_rt.py"), AST]),
    ("check_worker_modules", [sys.executable, str(here / "check_worker_modules.py")]),
    ("self tests", [sys.executable, str(here / "run_selftests.py"), LUAU]),
):
    r = run(cmd)
    last = (r.stdout.strip().split("\n") or [""])[-1]
    step(name, r.returncode == 0, last if r.returncode == 0 else (r.stdout + r.stderr).strip()[-400:])

# 6 ------------------------------------------------------------------------------------------------ harness
ERROR_MARKERS = re.compile(r"^(TASK ERROR|WORKER SCRIPT|FATAL|VIOLATION|ACTION ERROR|CONTROL ERROR|NO IMAGE|NO PIXELS|NO LABEL|MESSAGE DROPPED)", re.M)
HARNESS = str(here / "harness" / "harness.py")


def harness(name: str, scenario: str, seed: str = "1", steps: str = "1", live: bool = False, expect=None):
    out = pathlib.Path("/tmp" if sys.platform != "win32" else ".") / f"rpt_{name}.txt"
    t0 = time.time()
    cmd = [sys.executable, HARNESS, str(root), LUAU, str(out), scenario, seed, steps] + (["live"] if live else [])
    r = run(cmd, timeout=900)
    if not out.exists():
        step(f"harness {name}", False, (r.stdout + r.stderr).strip()[-300:])
        return
    trace = out.read_text()
    errors = ERROR_MARKERS.findall(trace)
    detail = f"{trace.count(chr(10))} lines, {time.time() - t0:.0f}s"
    ok = not errors and r.returncode == 0
    if ok and expect:
        problem = expect(trace)
        if problem:
            ok, detail = False, problem
    if not ok and errors:
        first = next(l for l in trace.split("\n") if ERROR_MARKERS.match(l))
        detail = first[:300]
    step(f"harness {name}", ok, detail)


def picture_not_empty(trace: str):
    m = re.search(r"^TOP ROW simple-whitted: left=(\d+),(\d+),(\d+)", trace, re.M)
    if not m:
        return "no picture was produced (the workers did not answer)"
    if sum(map(int, m.groups())) < 30:
        return "the sky of the picture is black"
    return None


harness("scenario", "scenario")                       # modes, engines, textures, denoise, still, benchmark, errors
harness("fuzz", "fuzz", seed="3", steps="200")        # random settings / camera / world / worker failures
if not quick:
    harness("live2", "live2", live=True, expect=picture_not_empty)   # real workers render a small scene
    harness("live", "live", live=True)                              # ... in Classic and Realtime
    harness("live3", "live3", live=True)                            # ... still render, benchmark, characters
    harness("live-fuzz", "fuzz", seed="4", steps="80", live=True)

print()
print("ALL PASSED" if not failures else "FAILED: " + ", ".join(failures))
sys.exit(1 if failures else 0)
