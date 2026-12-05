--!strict
-- RayPartTracer / Renderer / Workers
-- The worker Actors: create / destroy, wait until ready, start a job, send the realtime camera message.

local RT: any = require(script.Parent.State)
local Constants = require(script.Parent.Constants)
local Players = game:GetService("Players")
local Types = require(script.Parent.Parent.Types)
local Config = require(script.Parent.Parent.Config)
local BAND_ROWS = Constants.BAND_ROWS
local WORKER_START_TIMEOUT = Constants.WORKER_START_TIMEOUT
local WORKER_FOLDER_NAME = Constants.WORKER_FOLDER_NAME

-- State that only this part uses (the other parts do not touch it).
local resultConnection: RBXScriptConnection? = nil
local EMPTY_TEXTURES = { images = {}, parts = {} }
local EMPTY_SKY: any = {}
local volumeSentVersion = 0

----------------------------------------------------------------------------
-- WORKERS
----------------------------------------------------------------------------

function RT.destroyWorkers()
	local connection = resultConnection
	if connection then
		connection:Disconnect()
	end
	resultConnection = nil
	local folder = RT.workerFolder
	if folder then
		folder:Destroy()
	end
	RT.workerFolder = nil
	table.clear(RT.actors)
	table.clear(RT.workerReady)
	RT.readyCount = 0
	table.clear(RT.workerDone)
	RT.doneCount = 0
	table.clear(RT.workerPasses)
	table.clear(RT.postActors)
	table.clear(RT.postReady)
	RT.postReadyCount = 0
	table.clear(RT.probeActors)
	table.clear(RT.probeReady)
	RT.probeReadyCount = 0
	RT.pipelineActive = false
	RT.emitterSentVersion = 0
	RT.textureSentVersion = 0
	RT.skySentVersion = 0
	volumeSentVersion = 0 -- v8: new workers know no textures yet
end

-- Forget a running still render / benchmark and give the camera back.
function RT.abortSpecial()
	local st = RT.still
	if st then
		local camera = st.camera :: Camera?
		if camera then
			camera.CameraType = st.cameraType
		end
		RT.still = nil
	end
	RT.bench = nil
end

-- Remove everything from the screen and free the memory. Used for "Default".
function RT.teardown()
	RT.abortSpecial()
	RT.destroyWorkers()
	RT.releaseTextures() -- v8: free the texture library
	RT.releaseSky()
	RT.releaseParticles()
	local screen = RT.gui
	if screen then
		screen:Destroy()
	end
	RT.vrDestroy() -- v14.5
	local oldImage = RT.image
	if oldImage then
		oldImage:Destroy()
	end
	RT.fg.Release() -- v14.3 (its screen objects were inside `gui`)
	RT.gui, RT.picture, RT.infoLabel, RT.image = nil, nil, nil, nil
	RT.dnState = nil -- v14
	RT.width, RT.height = 0, 0
	RT.imgW, RT.imgH = 0, 0
	RT.releaseNeon()
	RT.needJob = true
	RT.rowsDone = 0
end

-- Report once, remove the overlay and the workers, go back to Roblox's renderer.
function RT.failToDefault(message: string)
	warn(message)
	pcall(RT.teardown)
	Config.Set({ renderMode = "Default" })
end

-- Build the Actors. Each gets a copy of RenderWorker and TraceCore. Returns
-- false if that is not possible right now (the caller tries again next frame).
function RT.createWorkers(count: number, postCount: number, probeCount: number): boolean
	local playerGui = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return false
	end
	local library = script.Parent.Parent
	local workerTemplate = library and library:FindFirstChild("RenderWorker")
	local coreTemplate = library and library:FindFirstChild("TraceCore")
	local pbrTemplate = library and library:FindFirstChild("Pbr") -- v14.4: TraceCore requires it as script.Parent.Pbr
	if not (workerTemplate and workerTemplate:IsA("LocalScript") and coreTemplate and coreTemplate:IsA("ModuleScript")) then
		error("RayPartTracer: the modules 'RenderWorker' (LocalScript) and 'TraceCore' (ModuleScript) must be children of RayPartTracer")
	end
	if not (pbrTemplate and pbrTemplate:IsA("ModuleScript")) then
		error("RayPartTracer: the module 'Pbr' (ModuleScript) must be a child of RayPartTracer (TraceCore needs it)")
	end

	-- v14.4 FIX: every Actor gets its own copy of the maths. TraceCore does require(script.Parent.Pbr), and inside an
	-- Actor script.Parent is the Actor, so Pbr has to be copied next to it. (Before, only TraceCore was copied, every
	-- worker stopped at that require and the renderer fell back to Default mode.)
	local function addMaths(actor: Instance)
		coreTemplate:Clone().Parent = actor
		pbrTemplate:Clone().Parent = actor
	end

	local postTemplate = library and library:FindFirstChild("PostWorker")
	if postCount > 0 and not (postTemplate and postTemplate:IsA("LocalScript")) then
		error("RayPartTracer: the module 'PostWorker' (LocalScript) must be a child of RayPartTracer (needed by the denoiser)")
	end

	local folder = Instance.new("Folder")
	folder.Name = WORKER_FOLDER_NAME

	local resultEvent = Instance.new("BindableEvent")
	resultEvent.Name = "Result"
	resultEvent.Parent = folder
	resultConnection = resultEvent.Event:Connect(RT.safeOnResult)

	for slot = 1, count do
		local actor = Instance.new("Actor")
		actor.Name = "Worker" .. slot
		actor:SetAttribute("WorkerId", slot - 1) -- 0-based
		actor:SetAttribute("WorkerCount", count)

		addMaths(actor)
		local worker = workerTemplate:Clone() :: LocalScript
		worker.Enabled = true
		worker.Parent = actor

		actor.Parent = folder
		RT.actors[slot] = actor
	end

	-- v11: post Actors (denoise, fog, upscale) and probe Actors (RenderWorker with Role = "Probe")
	for slot = 1, postCount do
		local actor = Instance.new("Actor")
		actor.Name = "Post" .. slot
		actor:SetAttribute("PostId", slot - 1)
		actor:SetAttribute("PostCount", postCount)
		addMaths(actor)
		local post = (postTemplate :: LocalScript):Clone()
		post.Enabled = true
		post.Parent = actor
		actor.Parent = folder
		RT.postActors[slot] = actor
	end
	for slot = 1, probeCount do
		local actor = Instance.new("Actor")
		actor.Name = "Probe" .. slot
		actor:SetAttribute("WorkerId", slot - 1)
		actor:SetAttribute("WorkerCount", probeCount)
		actor:SetAttribute("Role", "Probe")
		addMaths(actor)
		local worker = workerTemplate:Clone() :: LocalScript
		worker.Enabled = true
		worker.Parent = actor
		actor.Parent = folder
		RT.probeActors[slot] = actor
	end

	RT.workerFolder = folder
	folder.Parent = playerGui -- scripts start here
	RT.workersCreatedAt = os.clock()
	RT.textureSentVersion = 0
	RT.resetProgress()
	return true
end

-- Make sure `count` workers exist and are ready. Returns true when they are.
function RT.ensureWorkers(count: number, postCount: number?, probeCount: number?): boolean
	local wantPost = postCount or 0
	local wantProbe = probeCount or 0
	local folder = RT.workerFolder
	-- Wrong number of workers, or something destroyed them: start clean.
	if folder and (folder.Parent == nil or #RT.actors ~= count or #RT.postActors ~= wantPost or #RT.probeActors ~= wantProbe) then
		RT.destroyWorkers()
		folder = nil
	end
	if not folder then
		if not RT.createWorkers(count, wantPost, wantProbe) then
			return false
		end
	end
	if #RT.actors > 0 and RT.readyCount >= #RT.actors and RT.postReadyCount >= #RT.postActors and RT.probeReadyCount >= #RT.probeActors then
		return true
	end
	if os.clock() - RT.workersCreatedAt > WORKER_START_TIMEOUT then
		RT.failToDefault(
			"RayPartTracer: the render workers did not start within "
				.. tostring(WORKER_START_TIMEOUT)
				.. " seconds, switching back to Default. "
				.. "Check that RenderWorker is a LocalScript (Enabled = false) and TraceCore a ModuleScript, both children of RayPartTracer."
		)
	end
	return false
end

-- Send a new job to every worker.
--   reset = true : new picture (clears the path tracing averages)
--   reset = false: classic path tracing only, same picture, just new limits
-- `o` = { engine, bounces, maxSamples, budgetMs, look, lookKey, sun, showCharacter }
function RT.startJob(cf: CFrame, fov: number, viewport: Vector2, cfg: Types.Config, mode: string, reset: boolean, o: any)
	RT.jobId += 1
	RT.passCF, RT.passFov, RT.passViewport = cf, fov, viewport
	RT.passBounces, RT.passDistance = o.bounces, cfg.renderDistance
	RT.passMaxSamples, RT.passBudget = o.maxSamples, o.budgetMs
	RT.passLookKey, RT.passSun, RT.passEngine = o.lookKey, o.sun, o.engine
	RT.passPipeKey = RT.wantPipeKey
	RT.pipelineActive = RT.wantPipeline and RT.isRealtimeFamily(o.engine) and #RT.postActors > 0
	RT.passDiagEnabled, RT.passDiagSeed = cfg.diagEnabled, cfg.diagSeed
	if cfg.diagEnabled then
		local bytes = RT.width * RT.height * 4
		if not RT.diagFrameBuffer or buffer.len(RT.diagFrameBuffer) ~= bytes then
			RT.diagFrameBuffer = buffer.create(bytes)
		else
			buffer.fill(RT.diagFrameBuffer, 0, 0)
		end
	else
		RT.diagFrameBuffer = nil
	end

	-- v8: the texture library goes along only when it changed since the last Job
	-- (or the workers are new). Version 0 means "no textures": an empty library.
	local texturePayload: any = nil
	local desiredTextures = if cfg.renderTextures then RT.textureVersion else 0
	if desiredTextures ~= RT.textureSentVersion then
		texturePayload = if desiredTextures == 0 then EMPTY_TEXTURES else RT.textureLib
		RT.textureSentVersion = desiredTextures
	end

	-- v9: the skybox only goes along when it changed, the particle clouds go along every time.
	local skyPayload: any = nil
	if RT.skyVersion ~= RT.skySentVersion then
		skyPayload = RT.skyData or EMPTY_SKY
		RT.skySentVersion = RT.skyVersion
	end
	volumeSentVersion = RT.volumeVersion

	if not (cfg.diagEnabled and cfg.diagInjectWorkerError) then
		RT.diagFailureInjectionUsed = false
	end
	local injectFailure = cfg.diagEnabled and cfg.diagInjectWorkerError and not RT.diagFailureInjectionUsed
	if injectFailure then RT.diagFailureInjectionUsed = true end
	local job = {
		id = RT.jobId,
		mode = mode,
		engine = o.engine,
		reset = reset,
		width = RT.width,
		height = RT.height,
		bandRows = BAND_ROWS,
		cf = cf,
		fov = fov,
		bounces = o.bounces,
		distance = cfg.renderDistance,
		maxSamples = o.maxSamples,
		budgetMs = o.budgetMs,
		sunDir = o.sun,
		ignore = RT.buildIgnore(cfg, o.showCharacter == true),
		terrain = RT.getTerrainColors(),
		textures = texturePayload,
		look = o.look,
		blend = if RT.pipelineActive then 1 else cfg.renderMotionBlend, -- the post Actors reproject, the workers must not ghost
		continuous = cfg.renderRTContinuous,
		sky = skyPayload,
		gmode = RT.pipelineActive,
		emitters = RT.emitterList,
		probe = if #RT.probeActors > 0 then RT.probeParams(cfg) else nil,
		volumes = RT.volumeList,
		diagEnabled = cfg.diagEnabled,
		diagSeed = cfg.diagSeed,
		diagInjectWorkerError = injectFailure,
	}

	table.clear(RT.workerDone)
	RT.doneCount = 0
	RT.rowsDone = 0
	if reset then
		table.clear(RT.workerPasses)
	end
	table.clear(RT.rtPassSeconds)
	RT.jobStartedAt = os.clock()
	RT.jobFinishedAt = -1
	RT.emitterSentVersion = RT.emitterVersion
	for _, actor in RT.actors do
		actor:SendMessage("Job", job)
	end
	for _, actor in RT.probeActors do
		actor:SendMessage("Job", job)
	end
	if RT.pipelineActive then
		RT.postIters = math.floor(cfg.renderDenoiseIters)
		RT.postHalo = if cfg.renderDenoiseMode == "SVGF" then math.floor(2 ^ RT.postIters + 0.5) else 2
		local setup = {
			job = RT.jobId,
			w = RT.width,
			h = RT.height,
			scale = RT.outScale,
			iters = RT.postIters,
			mode = cfg.renderDenoiseMode,
			temporal = cfg.renderTemporal,
			alphaMin = cfg.renderTemporalAlpha,
			sharpen = cfg.renderSharpen,
			lumaSigma = cfg.renderDenoiseLumaSigma, -- v13.8
			depthStrict = cfg.renderDenoiseDepthStrict, -- v13.8
			far = cfg.renderDistance,
			fogSteps = if cfg.renderFog then math.floor(cfg.renderFogSteps) else 0,
			look = o.look,
			budgetMs = cfg.renderBudgetMs,
			emitters = RT.emitterList,
			ignore = job.ignore,
			sunDir = o.sun,
			cf = cf,
			fov = fov,
		}
		for _, actor in RT.postActors do
			actor:SendMessage("Setup", setup)
		end
	end
	RT.needJob = false
end

-- Realtime engine: tell every worker the newest camera (every frame).
function RT.sendCam(cf: CFrame, fov: number, viewport: Vector2, cfg: Types.Config, sun: Vector3, moving: boolean, block: number)
	local prevCF = RT.passCF -- the pose of the previous frame (v14.5: needed to tell how far the picture moved)
	RT.passCF, RT.passFov, RT.passViewport, RT.passSun = cf, fov, viewport, sun
	RT.passMaxSamples, RT.passBudget = cfg.renderMaxSamples, cfg.renderBudgetMs
	local volumes: any = nil
	if RT.volumeVersion ~= volumeSentVersion then
		volumes = RT.volumeList
		volumeSentVersion = RT.volumeVersion
	end
	local emitters: any = nil
	if RT.emitterVersion ~= RT.emitterSentVersion then
		emitters = RT.emitterList
		RT.emitterSentVersion = RT.emitterVersion
	end
	local character = Players.LocalPlayer.Character
	local ignoreChanged = character ~= RT.lastCharacter
	RT.lastCharacter = character
	-- v14.5: while the camera moves the workers mix the new samples with the old pixels (renderMotionBlend). Without
	-- reprojection the old pixels belong to the OLD view, so a big move leaves a ghost, worse at high resolution
	-- (the same turn is more pixels). So the more pixels the picture shifted since the last frame, the less of
	-- the old picture is kept: under 0.5 px the setting is used as it is, from 3 px on the old picture is dropped.
	local blendValue = if RT.pipelineActive then 1 else cfg.renderMotionBlend
	if moving and blendValue < 1 and RT.imgH > 0 then
		local turn = math.acos(math.clamp(cf.LookVector:Dot(prevCF.LookVector), -1, 1))
			+ math.acos(math.clamp(cf.UpVector:Dot(prevCF.UpVector), -1, 1))
		local travel = (cf.Position - prevCF.Position).Magnitude / 40 -- 40 studs: a typical distance of the scene
		local shift = (turn + travel) * RT.imgH / math.rad(math.max(fov, 1)) -- pixels
		local k = math.clamp((shift - 0.5) / 2.5, 0, 1)
		blendValue += (1 - blendValue) * k
	end
	local message = {
		job = RT.jobId,
		volumes = volumes,
		emitters = emitters,
		cf = cf,
		fov = fov,
		sunDir = sun,
		ignore = RT.cachedIgnore(cfg),
		moving = moving,
		block = block,
		blockH = if RT.rtWide and block >= 2 then block // 2 else block, -- wide blocks (2x1, 4x2) are half as tall as they are wide
		blend = blendValue,
		maxSamples = cfg.renderMaxSamples,
		budgetMs = cfg.renderBudgetMs,
		continuous = cfg.renderRTContinuous,
		interlace = cfg.renderMoveInterlace, -- v14.7: the worker uses it only while moving
	}
	for _, actor in RT.actors do
		actor:SendMessage("Cam", message)
	end
	for _, actor in RT.probeActors do
		actor:SendMessage("Cam", message)
	end
	if RT.pipelineActive then
		local postMessage = {
			job = RT.jobId,
			cf = cf,
			fov = fov,
			sunDir = sun,
			moving = moving,
			budgetMs = cfg.renderBudgetMs,
			emitters = emitters,
			ignore = if ignoreChanged then message.ignore else nil,
		}
		for _, actor in RT.postActors do
			actor:SendMessage("Cam", postMessage)
		end
	end
end

return RT
