#!/usr/bin/env python3
"""Check configuration keys against public Luau types and their code users.

Run: python3 tools/check_settings.py
"""
import pathlib, re, sys
src = pathlib.Path(__file__).resolve().parent.parent / "src" / "RayPartTracer"
KEY = re.compile(r"\b(render[A-Z]\w*)\b")
def keys(path):
    files = sorted(path.glob("*.lua")) if path.is_dir() else [path]
    out=set()
    for f in files: out |= set(KEY.findall(f.read_text(encoding="utf8")))
    return out
config, types = keys(src/"Config.lua"), keys(src/"Types.lua")
users = {"Renderer/":keys(src/"Renderer"), "TraceCore.lua":keys(src/"TraceCore.lua"), "RenderWorker.client.lua":keys(src/"RenderWorker.client.lua"), "PostWorker.client.lua":keys(src/"PostWorker.client.lua")}
NOT_SETTINGS={"renderStart"}
problems=[]
for k in sorted(config-types): problems.append(f"{k}: in Config.lua but not in Types.lua")
for k in sorted(types-config): problems.append(f"{k}: in Types.lua but not in Config.lua")
for fname, used in users.items():
    for k in sorted(used-config-NOT_SETTINGS): problems.append(f"{k}: used in {fname} but not defined in Config.lua")
print(f"{len(config)} render* settings in Config.lua, {len(types)} in Types.lua")
for p in problems: print("PROBLEM "+p)
print("OK" if not problems else f"{len(problems)} problem(s)")
sys.exit(1 if problems else 0)
