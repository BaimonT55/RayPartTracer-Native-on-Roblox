-- common.lua: the fake worker Actors, the frame pump and a small world, shared by scenario.lua and fuzz.lua.
-- Arguments: M (mock), requirePath (function(path) -> module)
local M, requirePath = ...
local emit, fmt = M.emit, M.fmt

local Renderer = requirePath("RayPartTracer/Renderer")
local Config = requirePath("RayPartTracer/Config")
local hb = M.service("RunService").Heartbeat
local camera, workspace_, lighting = M.camera, M.workspace, M.lighting
local STORE = M.STORE

-- ------------------------------------------------------------------------------------------------ fake workers
local startQueue = {}
M.ACTOR_START = function(actor) startQueue[#startQueue + 1] = actor end
local lastJob, setups, camTurn = {}, {}, {}
local replyEnabled = true
local failNext = nil -- "error" -> next Job answer is an error message
local silent = false -- true: the workers answer nothing (a stuck worker)

local function fireResult(actor, message)
	local folder = actor.Parent
	local ev = folder and folder:FindFirstChild("Result")
	if ev then ev:Fire(message) else emit("NO RESULT EVENT for " .. fmt(actor)) end
end
local function pixelString(w, n, seed, bytes)
	local t = {}
	for i = 0, w * n * (bytes or 4) - 1 do t[#t + 1] = string.char((i * 7 + seed * 13) % 256) end
	return table.concat(t)
end
local function bandsFor(actor, job, withNormals)
	local wid, count = actor:GetAttribute("WorkerId"), actor:GetAttribute("WorkerCount")
	local out = {}
	local bandRows = job.bandRows
	local nb = math.ceil(job.height / bandRows)
	for b = 0, nb - 1 do
		if b % count == wid then
			local y0 = b * bandRows
			local n = math.min(bandRows, job.height - y0)
			out[#out + 1] = { y0, n, pixelString(job.width, n, b + job.id), withNormals and pixelString(job.width, n, 3) or nil, withNormals and pixelString(job.width, n, 5) or nil }
		end
	end
	return out
end

local handlers = {}
function handlers.Job(actor, job)
	lastJob[actor] = job
	local wid = actor:GetAttribute("WorkerId")
	if actor:GetAttribute("Role") == "Probe" then
		fireResult(actor, { worker = wid, job = job.id, probe = true, data = "probe" .. tostring(wid) })
		return
	end
	if failNext == "error" then
		failNext = nil
		fireResult(actor, { worker = wid, job = job.id, err = "boom from worker " .. tostring(wid) })
		return
	end
	fireResult(actor, {
		worker = wid, job = job.id, bands = bandsFor(actor, job, true), passes = 1, done = true, passSeconds = 0.01,
		fmt = job.gmode and "G" or nil, heapKB = 100 + wid,
		diag = { rays = 100, primaryRays = 50, shadowRays = 20, bounceRays = 30, setupRays = 0, shadowRaycasts = 10, passThrough = 1, misses = 2, fireflyClamped = 0, nonFinite = 0, hitsByMaterial = { Plastic = 5 } },
	})
end
function handlers.Cam(actor, msg)
	local job = lastJob[actor]
	if not job or actor:GetAttribute("Role") == "Probe" then return end
	local bands = bandsFor(actor, job, true)
	camTurn[actor] = (camTurn[actor] or 0) + 1
	local one = bands[(camTurn[actor] - 1) % math.max(#bands, 1) + 1]
	fireResult(actor, { worker = actor:GetAttribute("WorkerId"), job = msg.job or job.id, bands = one and { one } or {}, passes = 2, done = false, passSeconds = 0.02, fmt = job.gmode and "G" or nil })
end
function handlers.Setup(actor, setup) setups[actor] = setup end
function handlers.Bands(actor, msg)
	local su = setups[actor]
	if not (su and msg and msg.bands and msg.bands[1]) then return end
	local row = msg.bands[1][1]
	local rows = 1
	local imgW = su.w * su.scale
	fireResult(actor, { post = true, worker = actor:GetAttribute("PostId"), job = msg.job, row = row * su.scale, rows = rows, data = string.rep("\128", imgW * rows * 4) })
end
function handlers.Dump(actor, msg)
	local job = lastJob[actor]
	if not job then return end
	local wid, count = actor:GetAttribute("WorkerId"), actor:GetAttribute("WorkerCount")
	local hdr = {}
	local bandRows = job.bandRows
	for b = 0, math.ceil(job.height / bandRows) - 1 do
		if b % count == wid then
			local y0 = b * bandRows
			local n = math.min(bandRows, job.height - y0)
			hdr[#hdr + 1] = { y0, n, pixelString(job.width, n, b + 1, 12) }
		end
	end
	fireResult(actor, { worker = wid, job = msg.job or job.id, hdr = hdr })
end
function handlers.Stop(actor) end
function handlers.Probes(actor) end

local function pump()
	local guard = 0
	while guard < 2000 do
		guard += 1
		if #startQueue > 0 then
			local a = table.remove(startQueue, 1)
			local wid, pid = a:GetAttribute("WorkerId"), a:GetAttribute("PostId")
			if pid ~= nil then fireResult(a, { worker = pid, ready = true, post = true })
			elseif a:GetAttribute("Role") == "Probe" then fireResult(a, { worker = wid, ready = true, role = "Probe" })
			else fireResult(a, { worker = wid, ready = true }) end
		elseif #M.OUTBOX > 0 then
			local m = table.remove(M.OUTBOX, 1)
			local h = handlers[m.topic]
			if h and replyEnabled and not silent then h(m.actor, table.unpack(m.args)) elseif not h then emit("UNHANDLED TOPIC " .. tostring(m.topic)) end
		else
			break
		end
	end
end

local function frame(dt)
	dt = dt or 0.05
	M.advance(dt)
	hb:Fire(dt)
	pump()
	M.advance(0)
end
local function frames(n, dt, each)
	for i = 1, n do
		if each then each(i) end
		frame(dt)
	end
end
local function step(name) emit("=== " .. name) end
local function api(name, v) emit("API " .. name .. " = " .. fmt(v)) end
local function snapshot(tag)
	api(tag .. ".IsPictureDone", Renderer.IsPictureDone())
	api(tag .. ".GetState", Renderer.GetState())
	api(tag .. ".GetDiag", Renderer.GetDiag())
	api(tag .. ".GetStats", Renderer.GetStats())
	api(tag .. ".GetStillPhase", Renderer.GetStillPhase())
	api(tag .. ".GetBenchmark", Renderer.GetBenchmark())
end
local function nudge(i) camera.CFrame = camera.CFrame * CFrame.new(0.2, 0, 0) end

-- ------------------------------------------------------------------------------------------------ world
local function buildWorld()
	local ground = M.part("Ground", "Part", { Size = Vector3.new(200, 2, 200), CFrame = CFrame.new(0, -1, 0), Color = Color3.fromRGB(90, 140, 80), Material = Enum.Material.Grass })
	ground.Parent = workspace_
	local box = M.part("Box", "Part", { Size = Vector3.new(4, 4, 4), CFrame = CFrame.new(0, 2, 0), Color = Color3.fromRGB(200, 40, 40) })
	box.Parent = workspace_
	local neon = M.part("NeonPart", "Part", { Size = Vector3.new(2, 2, 2), CFrame = CFrame.new(6, 3, 0), Material = Enum.Material.Neon, Color = Color3.fromRGB(255, 80, 200) })
	neon.Parent = workspace_
	local ball = M.part("Ball", "Part", { Size = Vector3.new(3, 3, 3), CFrame = CFrame.new(-6, 2, 2), Shape = Enum.PartType.Ball, Reflectance = 0.4 })
	ball.Parent = workspace_
	local glass = M.part("Glass", "Part", { Size = Vector3.new(6, 6, 0.5), CFrame = CFrame.new(0, 3, 8), Material = Enum.Material.Glass, Transparency = 0.6 })
	glass.Parent = workspace_
	local decalPart = M.part("DecalPart", "Part", { Size = Vector3.new(6, 6, 1), CFrame = CFrame.new(10, 3, -4) })
	local decal = Instance.new("Decal")
	decal.Texture = "rbxassetid://111"
	decal.Face = Enum.NormalId.Front
	decal.Parent = decalPart
	local tex = Instance.new("Texture")
	tex.Texture = "rbxassetid://222"
	tex.StudsPerTileU = 4
	tex.StudsPerTileV = 4
	tex.Face = Enum.NormalId.Top
	tex.Parent = decalPart
	decalPart.Parent = workspace_
	local sa = Instance.new("SurfaceAppearance")
	sa.ColorMap = "rbxassetid://333"
	sa.NormalMap = "rbxassetid://334"
	local saPart = M.part("SAPart", "MeshPart", { Size = Vector3.new(4, 4, 4), CFrame = CFrame.new(-10, 2, -4), TextureID = "rbxassetid://444" })
	sa.Parent = saPart
	saPart.Parent = workspace_
	local lamp = M.part("Lamp", "Part", { Size = Vector3.new(1, 1, 1), CFrame = CFrame.new(3, 8, 3) })
	local light = Instance.new("PointLight")
	light.Range = 20
	light.Brightness = 3
	light.Color = Color3.fromRGB(255, 220, 180)
	light.Parent = lamp
	local spot = Instance.new("SpotLight")
	spot.Range = 30
	spot.Brightness = 2
	spot.Angle = 60
	spot.Parent = lamp
	lamp.Parent = workspace_
	local emitterPart = M.part("Smoke", "Part", { Size = Vector3.new(4, 1, 4), CFrame = CFrame.new(-3, 1, 10), Transparency = 1 })
	local pe = Instance.new("ParticleEmitter")
	pe.Rate = 20
	pe.Lifetime = NumberRange.new(2, 3)
	pe.Size = NumberSequence.new(2, 4)
	pe.Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.new(0.5, 0.5, 0.5))
	pe.Transparency = NumberSequence.new(0.3, 1)
	pe.Texture = "rbxassetid://555"
	pe.Parent = emitterPart
	local att = Instance.new("Attachment")
	att.Parent = emitterPart
	local pe2 = Instance.new("ParticleEmitter")
	pe2.Rate = 5
	pe2.Parent = att
	local fire = Instance.new("Fire")
	fire.Parent = emitterPart
	local smoke = Instance.new("Smoke")
	smoke.Parent = emitterPart
	emitterPart.Parent = workspace_
	M.addSky()
	return { ground = ground, box = box, neon = neon, decalPart = decalPart }
end


return {
	frame = frame, frames = frames, step = step, api = api, snapshot = snapshot, nudge = nudge, buildWorld = buildWorld, pump = pump,
	failNext = function(v) failNext = v end,
	silent = function(v) silent = v end,
	Renderer = Renderer, Config = Config,
}
