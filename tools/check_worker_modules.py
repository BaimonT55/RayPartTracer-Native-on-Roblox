#!/usr/bin/env python3
"""Check that every module a worker needs is copied into the worker Actors.

Each worker Actor gets its own copy of TraceCore (Renderer/Workers.lua, function addMaths). Inside an Actor
`script.Parent` is the Actor, so a `require(script.Parent.Pbr)` in TraceCore only works when Pbr is copied into the
Actor too. v13.8 - v14.3 forgot that: every worker stopped at start-up and the renderer fell back to Default mode.

    python3 tools/check_worker_modules.py
"""
import pathlib
import re
import sys

src = pathlib.Path(__file__).resolve().parent.parent / "src" / "RayPartTracer"
workers = (src / "Renderer" / "Workers.lua").read_text(encoding="utf8")

# modules the worker side loads next to TraceCore: require(script.Parent.X) / script.Parent:WaitForChild("X")
needed = set()
core = (src / "TraceCore.lua").read_text(encoding="utf8")
needed |= set(re.findall(r"require\(script\.Parent\.(\w+)\)", core))
needed |= set(re.findall(r'require\(script\.Parent:WaitForChild\("(\w+)"\)', core))

# template variables -> module names:  local pbrTemplate = library and library:FindFirstChild("Pbr")
template_of = dict(re.findall(r'local (\w+) = library and library:FindFirstChild\("(\w+)"\)', workers))
body = re.search(r"local function addMaths\(.*?\n\tend\n", workers, re.S)
if not body:
    sys.exit("PROBLEM  Renderer/Workers.lua has no addMaths function")
cloned = {template_of.get(v) for v in re.findall(r"(\w+):Clone\(\)\.Parent = actor", body.group(0))}
cloned.discard(None)

print(f"TraceCore needs: {sorted(needed)};  addMaths copies: {sorted(cloned)}")
missing = sorted(needed - cloned)
for name in missing:
    print(f"PROBLEM  TraceCore requires script.Parent.{name}, but addMaths does not copy {name} into the worker Actors")
if "TraceCore" not in cloned:
    print("PROBLEM  addMaths does not copy TraceCore")
    missing.append("TraceCore")
print("OK" if not missing else f"{len(missing)} problem(s)")
sys.exit(1 if missing else 0)
