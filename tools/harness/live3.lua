-- live3.lua: still render, benchmark, foreground layer, lights / particles / textures with the real workers.
local M, requirePath, loadCommon = ...
local emit, fmt = M.emit, M.fmt
local C = loadCommon()
local Renderer, Config = C.Renderer, C.Config
local frame, frames = C.frame, C.frames
local STORE = M.STORE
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
	local parts, sum = {}, 0
	for i = 0, buffer.len(px) - 1 do local b = buffer.readu8(px, i) sum += b parts[#parts + 1] = string.format("%02x", b) end
	emit(string.format("PICTURE %s %dx%d mean=%.2f", tag, s.props.Size.X, s.props.Size.Y, sum / buffer.len(px)))
	print("IMG|" .. tag .. "|" .. s.props.Size.X .. "|" .. s.props.Size.Y .. "|" .. table.concat(parts))
end

local world = C.buildWorld()
M.camera.CFrame = CFrame.new(Vector3.new(14, 9, 22), Vector3.new(0, 2, 0))
Config.Set({ renderSize = 48, renderWorkers = 2, renderTextures = true, renderPbr = true, renderIdleRefresh = 0, renderMode = "RayTracing", renderEngine = "Classic" })
emit("=== world (textures, sky, lights, particles)")
frames(150, 0.1)
dump("world-whitted")
Config.Set({ renderMode = "PathTracing", renderNeonNEE = true, renderLights = true })
frames(200, 0.1)
dump("world-path")

emit("=== still render")
Config.Set({ stillSize = 64, stillSamples = 2, stillBounces = 2, stillBudgetMs = 50 })
Renderer.RenderStill()
local last
for i = 1, 800 do
	frame(0.1)
	local ph = Renderer.GetStillPhase()
	if ph ~= last then emit("still phase -> " .. tostring(ph)) last = ph end
	if ph == "done" then break end
end
dump("still")
Renderer.ExitStill()
frames(10, 0.1)

emit("=== benchmark")
Config.Set({ renderSize = 24, renderMode = "RayTracing" })
Renderer.Benchmark({ 1, 2 })
for i = 1, 800 do
	frame(0.1)
	local b = Renderer.GetBenchmark()
	if not b.running and #b.results > 0 then break end
end
emit("BENCH " .. fmt(Renderer.GetBenchmark()))

emit("=== foreground layer")
local character = Instance.new("Model")
character.Name = "Tester"
local root = M.part("HumanoidRootPart", "Part", { Size = Vector3.new(2, 2, 1), CFrame = CFrame.new(4, 3, 8), Transparency = 1 })
root.Parent = character
for i, nm in ipairs({ "Head", "Torso", "LeftArm", "RightArm" }) do
	local p = M.part(nm, "Part", { Size = Vector3.new(1, 1, 1), CFrame = CFrame.new(4 + i * 0.3, 3 + i * 0.5, 8), Color = Color3.fromRGB(200, 60 + i * 30, 60) })
	p.Parent = character
end
local hum = Instance.new("Humanoid")
hum.Parent = character
character.PrimaryPart = root
character.Parent = M.workspace
M.player.Character = character
M.player.CharacterAdded:Fire(character)
Config.Set({ renderSize = 48, renderMode = "RayTracing", renderEngine = "Realtime", RenderSettings = { ForegroundLayer = { Enabled = true } } })
frames(120, 0.05)
dump("foreground")
emit("=== end")
