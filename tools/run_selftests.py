#!/usr/bin/env python3
"""Run Smooth14SelfTest, PbrSelfTest, ForegroundLayerSelfTest and ProbeGridSelfTest (tests/Diagnostics) outside Roblox, with the plain `luau` binary.

    python3 tools/run_selftests.py /path/to/luau

Get the binary from https://github.com/luau-lang/luau/releases (luau-ubuntu / luau-macos / luau-windows).
The library is bundled into one temporary file together with tools/shim.lua (small stand-ins for
Vector3, CFrame, Color3, Enum, Random). Only pure-maths modules can run this way; nothing here
touches EditableImage, Actors, Raycast or the GUI.
"""
import pathlib
import subprocess
import sys

here = pathlib.Path(__file__).resolve().parent
src = here.parent / "src"
luau = sys.argv[1] if len(sys.argv) > 1 else "luau"

out = [
    (here / "shim.lua").read_text(encoding="utf8"),
    "local SHIM = { Vector3 = Vector3, CFrame = CFrame, Color3 = Color3, Enum = Enum, Random = Random, RaycastParams = RaycastParams, OverlapParams = OverlapParams, game = game, workspace = workspace }\n",
    "local SOURCES = {}\n",
]
tests_dir = here.parent / "tests" / "Diagnostics"
def module_key(p: pathlib.Path) -> str:
    """Rojo naming: <folder>/init.lua is the module <folder> (RayPartTracer, RayPartTracer/Renderer)."""
    key = p.relative_to(src).with_suffix("").as_posix()
    return key[: -len("/init")] if key.endswith("/init") else key


files = [(p, module_key(p)) for p in sorted((src / "RayPartTracer").rglob("*.lua"))]
# Diagnostics are development-only and are bundled under RayPartTracerDiagnostics/<name>.
files += [(p, "RayPartTracerDiagnostics/" + p.stem) for p in sorted(tests_dir.glob("*.lua"))]
for p, key in files:
    if p.name.endswith(".client.lua"):
        continue
    text = p.read_text(encoding="utf8")
    level = 1
    while "]" + "=" * level + "]" in text:
        level += 1
    eq = "=" * level
    out.append("SOURCES[%r] = [%s[\n%s]%s]\n" % (key, eq, text, eq))

out.append(
    """
local P = {}
local function path(segs) return setmetatable({ segs = segs }, P) end
P.__index = function(t, k)
	if k == "WaitForChild" or k == "FindFirstChild" then
		return function(self, name)
			local s = {}
			for i, v in ipairs(self.segs) do s[i] = v end
			s[#s + 1] = name
			return path(s)
		end
	end
	if k == "Parent" then
		local s = {}
		for i = 1, #t.segs - 1 do s[i] = t.segs[i] end
		return path(s)
	end
	local s = {}
	for i, v in ipairs(t.segs) do s[i] = v end
	s[#s + 1] = k
	return path(s)
end
SHIM.game = {
	GetService = function(_, name)
		if name == "ReplicatedStorage" then return path({}) end
		return {}
	end,
}
local cache = {}
local myRequire
function myRequire(p)
	local key = table.concat(p.segs, "/")
	if cache[key] ~= nil then return cache[key] end
	local text = SOURCES[key]
	if not text then error("missing module " .. key) end
	local fn = assert(loadstring(text, "=" .. key))
	setfenv(fn, setmetatable({ script = path(p.segs), require = myRequire }, {
		__index = function(_, k)
			local v = SHIM[k]
			if v ~= nil then return v end
			return _G[k]
		end,
	}))
	local r = fn()
	cache[key] = r
	return r
end
local failed = 0
for _, name in ipairs({ "Smooth14SelfTest", "PbrSelfTest", "ForegroundLayerSelfTest", "ProbeGridSelfTest" }) do
	local ok, mod = pcall(myRequire, path({ "RayPartTracerDiagnostics", name }))
	if not ok then
		print("LOAD FAIL", name, mod)
		failed += 1
	else
		local ok2, res = pcall(mod.Run)
		if not ok2 then
			print("RUN ERROR", name, res)
			failed += 1
		else
			print(string.format("== %s: passed=%s failed=%s", name, tostring(res.passed), tostring(res.failed)))
			failed += res.failed
		end
	end
end
print(failed == 0 and "ALL PASS" or ("FAILURES: " .. failed))
"""
)

bundle = here / "_bundle.lua"
bundle.write_text("".join(out), encoding="utf8")
try:
    r = subprocess.run([luau, str(bundle)], capture_output=True, text=True)
finally:
    bundle.unlink(missing_ok=True)
print(r.stdout[-4000:], r.stderr[-1500:])
sys.exit(0 if "ALL PASS" in r.stdout else 1)
