#!/usr/bin/env python3
"""Headless tests of RayPartTracer under a mock of Roblox (no Studio needed).

    python3 harness.py <project_root> <luau_binary> <out_trace.txt> [scenario] [seed] [steps] [live]

It bundles src/RayPartTracer into a mock instance tree (mock.lua), runs one scenario and writes a trace of everything
that touched the mock (instances created, properties set, messages sent, picture writes, API results). Two versions of
the library can be compared with `diff` after the instance numbers (#123) are blanked out.

Scenarios (the .lua files next to this script; common.lua holds the fake workers they share)
  scenario  modes, engines, textures, sky, lights, denoise, still render, benchmark, worker errors
  fuzz      random but repeatable changes of settings, camera, world, character and workers
            (seed = random seed, steps = number of actions; add "live" to use the real workers)
  live      the REAL RenderWorker / PostWorker / TraceCore run (mock raycast); supported engines; pictures -> PNG files
  live2     the same for a tiny scene (ground + box)         live3  still render, benchmark, characters, textures

Lines of the trace that start with TASK ERROR, WORKER SCRIPT, VIOLATION, ACTION ERROR, CONTROL ERROR or FATAL are
errors (tools/run_all.py fails on them). VIOLATION = the library broke a Roblox rule (EditableImage size / buffer,
a function inside an Actor message).
"""
import json
import pathlib
import subprocess
import sys
import tempfile

root = pathlib.Path(sys.argv[1]).resolve()
luau = sys.argv[2]
out_path = pathlib.Path(sys.argv[3])
here = pathlib.Path(__file__).resolve().parent
src_root = root / "src" / "RayPartTracer"


def lua_long(s: str) -> str:
    n = 0
    while ("]" + "=" * n + "]") in s:
        n += 1
    return "[" + "=" * n + "[\n" + s + "]" + "=" * n + "]"


nodes = []  # (path, class, source or None, enabled)


def add_dir(d: pathlib.Path, path: str):
    init = d / "init.lua"
    nodes.append((path, "ModuleScript" if init.exists() else "Folder", init.read_text(encoding="utf8") if init.exists() else None, True))
    for p in sorted(d.iterdir()):
        if p.name.startswith("init.") or p.name.endswith(".meta.json"):
            continue
        if p.is_dir():
            add_dir(p, path + "/" + p.name)
        elif p.name.endswith(".client.lua"):
            name = p.name[: -len(".client.lua")]
            enabled = True
            meta = p.with_name(name + ".meta.json")
            if meta.exists():
                enabled = json.loads(meta.read_text()).get("properties", {}).get("Enabled", True)
            nodes.append((path + "/" + name, "LocalScript", p.read_text(encoding="utf8"), enabled))
        elif p.name.endswith(".lua"):
            nodes.append((path + "/" + p.name[:-4], "ModuleScript", p.read_text(encoding="utf8"), True))


add_dir(src_root, "RayPartTracer")

lua = []
lua.append("local GENV = getfenv(1) -- the Luau CLI runs scripts on a sandboxed thread: its globals are not _G")
lua.append("local M = (function()\n" + (here / "mock.lua").read_text() + "\nend)()")
lua.append("local NODES = {")
for path, cls, source, enabled in nodes:
    lua.append("  { %s, %s, %s, %s }," % (json.dumps(path), json.dumps(cls), lua_long(source) if source is not None else "nil", "true" if enabled else "false"))
lua.append("}")
lua.append(r'''
local STORE = M.STORE
local rs = M.service("ReplicatedStorage")
for _, n in ipairs(NODES) do
	local path, class, source, enabled = n[1], n[2], n[3], n[4]
	local inst = M.newInstance(class)
	local parentPath, name = path:match("^(.*)/([^/]+)$")
	STORE[inst].props.Name = name or path
	STORE[inst].source = source
	if class == "LocalScript" then STORE[inst].props.Enabled = enabled end
	local parent = rs
	if parentPath then
		parent = rs
		for seg in parentPath:gmatch("[^/]+") do parent = parent:FindFirstChild(seg) end
	end
	inst.Parent = parent
end

M.resetTrace()
local cache = {}
local function myRequire(inst)
	local s = STORE[inst]
	if not s or not s.source then error("require: not a ModuleScript with source: " .. tostring(inst)) end
	local c = cache[inst]
	if c then
		if c.loading then error("cyclic require of " .. inst:GetFullName()) end
		return c.value
	end
	local fn, err = loadstring(s.source, "=" .. inst:GetFullName())
	if not fn then error(err) end
	local env = setmetatable({ script = inst, require = myRequire }, { __index = GENV })
	setfenv(fn, env)
	c = { loading = true }
	cache[inst] = c
	local v = fn()
	c.value = v
	c.loading = false
	return v
end
-- run a script that was cloned into an Actor (RenderWorker / PostWorker), the way Roblox does when the Actor enters the game
function M.runScript(inst)
	local fn, err = loadstring(STORE[inst].source, "=" .. inst:GetFullName())
	if not fn then M.emit("WORKER SCRIPT COMPILE ERROR " .. tostring(err)) return end
	setfenv(fn, setmetatable({ script = inst, require = myRequire }, { __index = GENV }))
	task.spawn(function()
		local ok, e = xpcall(fn, function(m) return tostring(m) .. "\n" .. debug.traceback() end)
		if not ok then M.emit("WORKER SCRIPT ERROR " .. tostring(e):sub(1, 700)) print("WORKER SCRIPT ERROR", e) end
	end)
end
local function requirePath(p)
	local inst = rs
	for seg in p:gmatch("[^/]+") do inst = inst:FindFirstChild(seg) end
	return myRequire(inst)
end
''')
scenario_name = sys.argv[4] if len(sys.argv) > 4 else "scenario"
seed = sys.argv[5] if len(sys.argv) > 5 else "1"
steps = sys.argv[6] if len(sys.argv) > 6 else "400"
live_flag = len(sys.argv) > 7 and sys.argv[7] == "live"
lua.append("local SEED_ARG, STEPS_ARG = %s, %s" % (json.dumps(seed), json.dumps(steps)))
lua.append("local LIVE_ARG = %s" % ("true" if live_flag else "false"))
lua.append("local COMMON = " + lua_long((here / "common.lua").read_text()))
lua.append("local SCENARIO = " + lua_long((here / (scenario_name + ".lua")).read_text()))
lua.append(r'''
local fn, err = loadstring(SCENARIO, "=scenario")
if not fn then print("FATAL|" .. tostring(err)) return end
setfenv(fn, setmetatable({}, { __index = GENV }))
M.SEED = tonumber(SEED_ARG) or 1
M.FUZZ_STEPS = tonumber(STEPS_ARG) or 400
M.FUZZ_LIVE = LIVE_ARG
local function loadCommon()
	local cf, cerr = loadstring(COMMON, "=common")
	if not cf then error(cerr) end
	setfenv(cf, setmetatable({}, { __index = GENV }))
	return cf(M, requirePath)
end
local ok, e = xpcall(function() fn(M, requirePath, loadCommon) end, function(m) return tostring(m) .. "\n" .. debug.traceback() end)
if not ok then print("FATAL|" .. e) end
for _, line in ipairs(M.TRACE) do print("T|" .. line) end
''')

with tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False, dir="/tmp") as f:
    f.write("\n".join(lua))
    bundle = f.name
res = subprocess.run([luau, bundle], capture_output=True, text=True, timeout=900)
lines = res.stdout.split("\n")
trace = [l[2:] for l in lines if l.startswith("T|")]
imgs = [l for l in lines if l.startswith("IMG|")]
other = [l for l in lines if not l.startswith("T|") and not l.startswith("IMG|") and l.strip()]
import struct, zlib


def write_png(path, w, h, rgba):
    raw = b"".join(b"\x00" + rgba[y * w * 4:(y + 1) * w * 4] for y in range(h))
    def chunk(kind, data):
        c = struct.pack(">I", len(data)) + kind + data
        return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


for l in imgs:
    _, tag, w, h, hexdata = l.split("|", 4)
    write_png(out_path.with_name(out_path.stem + "." + tag + ".png"), int(float(w)), int(float(h)), bytes.fromhex(hexdata))
fatal = [l for l in other if l.startswith("FATAL|")]
for l in fatal:
    trace.append("FATAL " + l[6:].replace("\n", " ")[:500])
out_path.write_text("\n".join(trace) + "\n")
print(f"trace lines: {len(trace)}   rc={res.returncode}")
for l in other[:40]:
    print("  stdout:", l[:600])
if fatal:
    sys.exit(1)
if res.stderr.strip():
    print("stderr:", res.stderr[:3000])
