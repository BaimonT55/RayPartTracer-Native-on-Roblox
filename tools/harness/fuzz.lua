-- fuzz.lua: random (but repeatable) changes of settings, camera, world and workers; looks for errors the renderer throws.
local M, requirePath, loadCommon = ...
local emit, fmt = M.emit, M.fmt
local C = loadCommon()
local Renderer, Config = C.Renderer, C.Config
local frame, frames, buildWorld = C.frame, C.frames, C.buildWorld
local camera, workspace_, lighting, player = M.camera, M.workspace, M.lighting, M.player
if M.FUZZ_LIVE then -- the real RenderWorker / PostWorker / TraceCore answer instead of the fake workers
	M.LIVE = true
	M.CLOCK_TICK = 0.00005
	M.ACTOR_START = function(actor)
		for _, child in ipairs(actor:GetChildren()) do
			if child:IsA("LocalScript") and child.Enabled then M.runScript(child) end
		end
	end
end
local rng = Random.new(M.SEED or 1)
local function pick(list) return list[rng:NextInteger(1, #list)] end
local function bool() return rng:NextNumber() < 0.5 end

local world = buildWorld()
local extra = {}
local character = nil

local function setCfg(t)
	local ok, err = pcall(Config.Set, t)
	if not ok then emit("CONFIG REFUSED " .. tostring(err):sub(1, 120)) end
end
local function randomPart()
	local p = M.part("Rnd" .. #extra, "Part", {
		Size = Vector3.new(rng:NextNumber(1, 8), rng:NextNumber(1, 8), rng:NextNumber(1, 8)),
		CFrame = CFrame.new(rng:NextNumber(-20, 20), rng:NextNumber(0, 8), rng:NextNumber(-20, 20)),
		Color = Color3.new(rng:NextNumber(), rng:NextNumber(), rng:NextNumber()),
		Material = pick({ Enum.Material.Plastic, Enum.Material.Neon, Enum.Material.Glass, Enum.Material.Metal, Enum.Material.Wood, Enum.Material.Grass }),
		Transparency = pick({ 0, 0, 0.5 }), Reflectance = pick({ 0, 0, 0.6 }),
	})
	p.Parent = workspace_
	extra[#extra + 1] = p
	return p
end
local function spawnCharacter()
	if character then return end
	character = Instance.new("Model")
	character.Name = "Tester"
	local root = M.part("HumanoidRootPart", "Part", { Size = Vector3.new(2, 2, 1), CFrame = CFrame.new(2, 3, 5), Transparency = 1 })
	root.Parent = character
	local head = M.part("Head", "Part", { Size = Vector3.new(1, 1, 1), CFrame = CFrame.new(2, 4.5, 5) })
	head.Parent = character
	local torso = M.part("Torso", "Part", { Size = Vector3.new(2, 2, 1), CFrame = CFrame.new(2, 3, 5), Color = Color3.fromRGB(200, 60, 60) })
	torso.Parent = character
	local hum = Instance.new("Humanoid")
	hum.Parent = character
	character.PrimaryPart = root
	character.Parent = workspace_
	player.Character = character
	player.CharacterAdded:Fire(character)
end
local function despawnCharacter()
	if not character then return end
	player.CharacterRemoving:Fire(character)
	character:Destroy()
	player.Character = nil
	character = nil
end

local BOOLS = { "renderProbes", "renderFog", "renderTextures", "renderPbr", "renderSkybox", "renderParticles", "renderNeonNEE", "renderLights", "renderRTContinuous",
	"renderTemporal", "renderBlueNoise", "renderAutoQuality", "renderShadows", "renderReflections", "renderDenoise",
	"renderPbrUltra", "renderTextureAuto", "renderPbrMip", "renderMoveFineSteps" }
local ACTIONS = {
	{ "mode", function() setCfg({ renderMode = pick({ "Default", "RayTracing", "PathTracing" }) }) end },
	{ "mode-rt", function() setCfg({ renderMode = "RayTracing" }) end },
	{ "engine", function() setCfg({ renderEngine = pick({ "Classic", "Realtime" }) }) end },
	{ "size", function() setCfg({ renderSize = pick(M.FUZZ_LIVE and { 12, 16, 24, 32 } or { 16, 24, 32, 48, 64, 100 }) }) end },
	{ "workers", function() setCfg({ renderWorkers = pick({ 1, 2, 3, 4, 8 }) }) end },
	{ "upscale", function() setCfg({ renderUpscale = pick({ 1, 2, 3 }) }) end },
	{ "bool", function() setCfg({ [pick(BOOLS)] = bool() }) end },
	{ "bool2", function() setCfg({ [pick(BOOLS)] = bool() }) end },
	{ "denoise", function() setCfg({ RenderSettings = { Denoise = { Enabled = bool(), EngineMode = pick({ "SpatialBlur", "Bilateral" }), DepthSigma = pick({ 0, 0.1, 0.5 }) } } }) end },
	{ "smooth", function() setCfg({ RenderSettings = { SmoothShadows = { Enabled = bool(), Samples = pick({ 2, 4, 8 }) } } }) end },
	{ "fg", function() setCfg({ RenderSettings = { ForegroundLayer = { Enabled = bool(), ShadowQuality = pick({ "Low", "Medium", "High", "Max" }), MaxCharacters = pick({ 1, 4 }), Bounce = bool(), CastShadow = bool() } } }) end },
	{ "fg-on", function() setCfg({ RenderSettings = { ForegroundLayer = { Enabled = true } } }) end },
	{ "blocks", function() setCfg({ renderMoveBlock = pick({ 1, 2, 3, 4 }), renderTargetFps = pick({ 15, 30, 60 }), renderMotionBlend = pick({ 0, 0.5, 1 }) }) end },
	{ "bounces", function() setCfg({ renderBounces = pick({ 1, 3, 6 }), renderMaxSamples = pick({ 4, 64, 256 }) }) end },
	{ "move", function() camera.CFrame = camera.CFrame * CFrame.new(rng:NextNumber(-3, 3), 0, rng:NextNumber(-3, 3)) end },
	{ "turn", function() camera.CFrame = camera.CFrame * CFrame.Angles(0, rng:NextNumber(-0.4, 0.4), 0) end },
	{ "fov", function() camera.FieldOfView = pick({ 40, 70, 90 }) end },
	{ "viewport", function() camera.ViewportSize = Vector2.new(pick({ 800, 1280, 1920, 600 }), pick({ 450, 720, 1080, 900 })) end },
	{ "add-part", function() randomPart() end },
	{ "remove-part", function() if #extra > 0 then local p = table.remove(extra, rng:NextInteger(1, #extra)) p:Destroy() end end },
	{ "recolor", function() if #extra > 0 then pick(extra).Color = Color3.new(rng:NextNumber(), rng:NextNumber(), rng:NextNumber()) end end },
	{ "decal", function()
		local p = #extra > 0 and pick(extra) or randomPart()
		local d = Instance.new(pick({ "Decal", "Texture" }))
		d.Texture = "rbxassetid://" .. rng:NextInteger(100, 130)
		d.Face = pick({ Enum.NormalId.Front, Enum.NormalId.Top, Enum.NormalId.Left })
		d.Parent = p
	end },
	{ "light", function()
		local p = #extra > 0 and pick(extra) or randomPart()
		local l = Instance.new(pick({ "PointLight", "SpotLight", "SurfaceLight" }))
		l.Range = rng:NextNumber(5, 30)
		l.Brightness = rng:NextNumber(0.5, 4)
		l.Parent = p
	end },
	{ "emitter", function()
		local p = #extra > 0 and pick(extra) or randomPart()
		local e = Instance.new(pick({ "ParticleEmitter", "Fire", "Smoke" }))
		e.Parent = p
	end },
	{ "clock", function() lighting.ClockTime = rng:NextNumber(0, 24) end },
	{ "character", function() if character then despawnCharacter() else spawnCharacter() end end },
	{ "character-move", function() if character then character.PrimaryPart.CFrame = CFrame.new(rng:NextNumber(-5, 5), 3, rng:NextNumber(0, 10)) end end },
	{ "restart", function() Renderer.Restart() end },
	{ "refresh-textures", function() Renderer.RefreshTextures() end },
	{ "still", function() Renderer.RenderStill() end },
	{ "finish-still", function() Renderer.FinishStill() end },
	{ "exit-still", function() Renderer.ExitStill() end },
	{ "bench", function() Renderer.Benchmark({ 1, 2 }) end },
	{ "bench-cancel", function() Renderer.CancelBenchmark() end },
	{ "worker-error", function() if M.FUZZ_LIVE then Config.Set({ diagInjectWorkerError = true }) frames(6, 0.1) Config.Set({ diagInjectWorkerError = false }) else C.failNext("error") end end },
	{ "silent", function() C.silent(true) frames(25, 0.1) C.silent(false) end },
	{ "api", function()
		local _ = Renderer.GetState() _ = Renderer.GetStats() _ = Renderer.GetDiag() _ = Renderer.GetFrame() _ = Renderer.GetBenchmark()
		_ = Renderer.IsPictureDone() _ = Renderer.GetStillPhase()
	end },
}
setCfg({ stillSize = 64, stillSamples = 2, renderSize = M.FUZZ_LIVE and 16 or 32, renderWorkers = 2 })
local N = M.FUZZ_STEPS or 400
for i = 1, N do
	local a = pick(ACTIONS)
	emit("--- fuzz " .. i .. " " .. a[1])
	local ok, err = pcall(a[2])
	if not ok then emit("ACTION ERROR " .. a[1] .. ": " .. tostring(err):sub(1, 300)) end
	frames(rng:NextInteger(1, 5), pick({ 0.016, 0.033, 0.1 }))
	local cfg = Config.Read()
	if cfg.renderMode == "Default" and rng:NextNumber() < 0.3 then setCfg({ renderMode = "RayTracing" }) end
end
emit("=== end")
