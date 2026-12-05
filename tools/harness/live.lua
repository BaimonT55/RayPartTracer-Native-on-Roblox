-- live.lua: the REAL RenderWorker / PostWorker / TraceCore run inside the mock (raycasts hit the mock parts),
-- the picture is written to PNG files. Checks the worker half of the library end to end.
local M, requirePath, loadCommon = ...
local emit, fmt = M.emit, M.fmt
local C = loadCommon()
local Renderer, Config = C.Renderer, C.Config
local frame, frames, buildWorld = C.frame, C.frames, C.buildWorld
local STORE = M.STORE
local camera = M.camera

M.LIVE = true
M.KEEP_PIXELS = true
M.CLOCK_TICK = 0.00005
M.ACTOR_START = function(actor)
	for _, child in ipairs(actor:GetChildren()) do
		if child:IsA("LocalScript") and child.Enabled then M.runScript(child) end
	end
end

local function currentImage()
	for _, d in ipairs(M.playerGui:GetDescendants()) do
		if d.ClassName == "ImageLabel" and d.ImageContent and d.ImageContent.Object then return d.ImageContent.Object end
	end
end
local function dump(tag)
	local img = currentImage()
	if not img then emit("NO IMAGE for " .. tag) return end
	local s = STORE[img]
	local px = s.pixels
	if not px then emit("NO PIXELS for " .. tag) return end
	local nonzero, sum = 0, 0
	local parts = {}
	for i = 0, buffer.len(px) - 1 do
		local b = buffer.readu8(px, i)
		if b ~= 0 then nonzero += 1 end
		sum += b
		parts[#parts + 1] = string.format("%02x", b)
	end
	emit(string.format("PICTURE %s %dx%d nonzero-bytes=%d mean=%.2f", tag, s.props.Size.X, s.props.Size.Y, nonzero, sum / buffer.len(px)))
	print("IMG|" .. tag .. "|" .. s.props.Size.X .. "|" .. s.props.Size.Y .. "|" .. table.concat(parts))
end

local world = buildWorld()
camera.CFrame = CFrame.new(Vector3.new(14, 9, 22), Vector3.new(0, 2, 0))
Config.Set({ renderSize = 40, renderWorkers = 2, renderTextures = false, renderIdleRefresh = 0 })

local function run(tag, settings, count, dt)
	emit("=== " .. tag)
	Config.Set(settings)
	frames(count or 40, dt or 0.05)
	emit("RAYCASTS " .. M.RAYCASTS)
	emit("STATE " .. fmt(Renderer.GetState()))
	dump(tag)
end

run("whitted", { renderMode = "RayTracing", renderEngine = "Classic" }, 120)
run("pathtracing", { renderMode = "PathTracing", renderEngine = "Classic" }, 160)
run("realtime", { renderMode = "RayTracing", renderEngine = "Realtime" }, 80)
run("textures", { renderTextures = true, renderPbr = true }, 120)
run("bilateral", { renderEngine = "Classic", renderMode = "RayTracing", renderDenoise = false, RenderSettings = { Denoise = { Enabled = true, EngineMode = "Bilateral" } } }, 120)
emit("=== end")
