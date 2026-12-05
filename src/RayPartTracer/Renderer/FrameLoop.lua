--!strict
-- RayPartTracer / Renderer / FrameLoop
-- The frame loop: realtime block size, classic / realtime steps, and `RT.step` (called every Heartbeat).

local RT: any = require(script.Parent.State)
local Constants = require(script.Parent.Constants)
local Workspace = game:GetService("Workspace")
local Types = require(script.Parent.Parent.Types)
local Config = require(script.Parent.Parent.Config)
local MAX_IMAGE_SIZE = Constants.MAX_IMAGE_SIZE
local RT_ADAPT_INTERVAL = Constants.RT_ADAPT_INTERVAL

-- State that only this part uses (the other parts do not touch it).
local rtLastAdapt = 0

----------------------------------------------------------------------------
-- THE FRAME LOOP
----------------------------------------------------------------------------

-- Realtime engine: choose the block size used while the camera moves.
-- The blocks form a ladder of 5 levels, each one costs about half of the one before:
--   level 0 = 1x1, 1 = 2x1 (wide), 2 = 2x2, 3 = 4x2 (wide), 4 = 4x4
-- Without renderMoveFineSteps only the even levels (1x1, 2x2, 4x4) are used, as before.
local function blockLevel(width: number, wide: boolean): number
	local level = if width >= 4 then 4 elseif width >= 2 then 2 else 0
	if wide and level > 0 then
		level -= 1
	end
	return level
end

local function setBlockLevel(level: number)
	RT.rtBlock = if level >= 3 then 4 elseif level >= 1 then 2 else 1
	RT.rtWide = level % 2 == 1
end

function RT.adaptBlock(cfg: Types.Config, maxBlock: number)
	local maxLevel = blockLevel(maxBlock, false)
	if not cfg.renderAutoQuality then
		setBlockLevel(maxLevel)
		return
	end
	local fine = cfg.renderMoveFineSteps
	local level = math.min(blockLevel(RT.rtBlock, RT.rtWide), maxLevel)
	if not fine and level % 2 == 1 then
		level = math.min(level + 1, maxLevel) -- the option was switched off: go back to the square blocks
	end
	setBlockLevel(level)
	local now = os.clock()
	if now - rtLastAdapt < RT_ADAPT_INTERVAL then
		return
	end
	local worst = 0
	for slot = 1, #RT.actors do
		worst = math.max(worst, RT.rtPassSeconds[slot] or 0)
	end
	if worst <= 0 then
		return
	end
	local wanted = 1 / math.max(1, cfg.renderTargetFps)
	local step = if fine then 1 else 2
	if worst > wanted * 1.3 and level < maxLevel then
		setBlockLevel(math.min(level + step, maxLevel))
		rtLastAdapt = now
		table.clear(RT.rtPassSeconds)
	elseif worst < wanted * 0.5 and level > 0 then
		setBlockLevel(math.max(level - step, 0))
		rtLastAdapt = now
		table.clear(RT.rtPassSeconds)
	end
end

function RT.realtimeStep(cfg: Types.Config, mode: string, cf: CFrame, fov: number, viewport: Vector2)
	local sun = RT.sunDirection(cfg)
	local look, key = RT.buildLook(cfg, false)
	local maxBlock = if cfg.renderMoveBlock >= 4 then 4 elseif cfg.renderMoveBlock >= 2 then 2 else 1

	-- settings that change the whole picture: start a fresh job
	if
		RT.needJob
		or RT.passEngine ~= cfg.renderEngine
		or cfg.diagEnabled ~= RT.passDiagEnabled
		or cfg.diagSeed ~= RT.passDiagSeed
		or cfg.renderBounces ~= RT.passBounces
		or cfg.renderDistance ~= RT.passDistance
		or key ~= RT.passLookKey
		or RT.wantPipeKey ~= RT.passPipeKey
	then
		RT.rtBlock = maxBlock
		RT.rtWide = false
		RT.rtMoving = false
		RT.startJob(cf, fov, viewport, cfg, mode, true, {
			engine = cfg.renderEngine,
			bounces = cfg.renderBounces,
			maxSamples = cfg.renderMaxSamples,
			budgetMs = cfg.renderBudgetMs,
			look = look,
			lookKey = key,
			sun = sun,
		})
		return
	end

	local moving = RT.cameraChanged(cf, fov, viewport, sun)
	if moving then
		RT.adaptBlock(cfg, maxBlock)
	end
	RT.rtMoving = moving
	RT.sendCam(cf, fov, viewport, cfg, sun, moving, RT.rtBlock)
end

function RT.classicStep(cfg: Types.Config, mode: string, cf: CFrame, fov: number, viewport: Vector2)
	local sun = RT.sunDirection(cfg)
	local look, key = RT.buildLook(cfg, false)
	local o = {
		engine = "Classic",
		bounces = cfg.renderBounces,
		maxSamples = cfg.renderMaxSamples,
		budgetMs = cfg.renderBudgetMs,
		look = look,
		lookKey = key,
		sun = sun,
	}

	if RT.needJob or RT.passEngine ~= "Classic" or cfg.diagEnabled ~= RT.passDiagEnabled or cfg.diagSeed ~= RT.passDiagSeed or RT.wantPipeKey ~= RT.passPipeKey then
		RT.startJob(cf, fov, viewport, cfg, mode, true, o)
	elseif mode == "PathTracing" then
		-- Path tracing averages many passes, which only makes sense while the view
		-- stays the same. If the camera or a render setting changed, start over.
		if
			RT.cameraChanged(cf, fov, viewport, sun)
			or cfg.renderBounces ~= RT.passBounces
			or cfg.renderDistance ~= RT.passDistance
			or key ~= RT.passLookKey
		then
			RT.startJob(cf, fov, viewport, cfg, mode, true, o)
		elseif cfg.renderMaxSamples ~= RT.passMaxSamples or cfg.renderBudgetMs ~= RT.passBudget then
			-- Same picture, new limits: the workers keep their averages.
			o.sun = RT.passSun
			RT.startJob(RT.passCF, RT.passFov, RT.passViewport, cfg, mode, false, o)
		end
	elseif RT.doneCount >= #RT.actors then
		-- Ray tracing: the picture is complete, draw the next one from the newest camera.
		-- v13: when the camera has not moved, wait renderIdleRefresh seconds first (a finished picture
		-- of a still world does not need to be drawn again at full speed). jobFinishedAt is set by
		-- step() right after this function, so it is still -1 in the very first frame of the wait.
		local finishedAt = if RT.jobFinishedAt >= 0 then RT.jobFinishedAt else os.clock()
		RT.lastPictureSeconds = finishedAt - RT.jobStartedAt
		if cfg.renderIdleRefresh > 0 and not RT.cameraChanged(cf, fov, viewport, sun) and os.clock() - finishedAt < cfg.renderIdleRefresh then
			return
		end
		RT.startJob(cf, fov, viewport, cfg, mode, true, o)
	end
end

-- Runs every Heartbeat. It renders NOTHING itself: it only decides what the workers do.
function RT.step(dt: number)
	RT.fpsSmooth = RT.fpsSmooth * 0.92 + (1 / math.max(dt, 1e-4)) * 0.08
	local cfg = Config.Read()
	if not (cfg.diagEnabled and cfg.diagInjectWorkerError) then
		RT.diagFailureInjectionUsed = false
	end

	RT.wantPipeline = false
	if RT.still then
		-- v14.5: "Show my avatar" in a still draws the REAL characters with the 3 layers (shadow, the model, what stands
		-- in front of it) instead of tracing a block body. They are frozen with the picture.
		if cfg.stillShowCharacter and cfg.RenderSettings.ForegroundLayer.Enabled and not RT.vrActive() then
			RT.fg.Freeze(true)
			RT.stillStep(cfg)
			local st = RT.still
			if st and st.phase ~= "start" then
				RT.fg.Update(cfg, st.camera, RT.gui, RT.image, RT.imgW, RT.imgH, RT.cachedIgnore(cfg))
			end
		else
			RT.fg.Release() -- v14.3
			RT.stillStep(cfg)
		end
		return
	end
	if RT.bench then
		RT.benchStep(cfg)
		return
	end

	local mode: string = cfg.renderMode

	-- MODE 1: Roblox default. Remove our overlay and the workers.
	if mode == "Default" then
		if RT.gui or RT.workerFolder then
			RT.teardown()
		end
		RT.activeMode = "Default"
		return
	end

	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local vr = RT.vrActive() -- v14.5
	local viewport = if vr then RT.vr.canvas else camera.ViewportSize
	if viewport.X < 1 or viewport.Y < 1 then
		return
	end

	local w, h = RT.pictureSize(RT.effectiveSize(cfg, cfg.renderSize), viewport)
	-- v11: the denoise pipeline (Realtime path tracing only) can output a bigger picture than it renders
	RT.wantPipeline = mode == "PathTracing" and RT.isRealtimeFamily(cfg.renderEngine) and cfg.renderDenoise and cfg.renderDenoiseMode ~= "Accumulate"
	local scale = 1
	if RT.wantPipeline then
		scale = math.max(1, math.min(math.floor(cfg.renderUpscale), MAX_IMAGE_SIZE // math.max(w, h)))
	end
	RT.outScale = scale
	RT.wantPipeKey = RT.pipeKeyFor(cfg, RT.wantPipeline)
	if not RT.ensureView(w, h, scale) then
		return
	end

	-- v8: start / refresh the texture library in its own thread when needed.
	RT.driveTextures(cfg)
	RT.driveEmitters(cfg, camera.CFrame.Position) -- v11
	RT.driveSky(cfg) -- v9
	RT.driveParticles(cfg, camera.CFrame.Position) -- v9

	if mode ~= RT.activeMode or cfg.renderEngine ~= RT.activeEngine then
		RT.activeMode = mode
		RT.activeEngine = cfg.renderEngine
		RT.resetProgress()
	end

	-- Wait until every worker has started.
	local postWanted = if RT.wantPipeline then math.floor(cfg.renderDenoiseWorkers) else 0
	local probeWanted = if RT.probesWanted(cfg, mode) then math.floor(cfg.renderProbeWorkers) else 0
	if not RT.ensureWorkers(math.floor(cfg.renderWorkers), postWanted, probeWanted) then
		RT.updateInfo(cfg, mode)
		return
	end

	-- v11: the Neon lights were found after this picture started: the classic path tracer starts it again
	if not RT.isRealtimeFamily(cfg.renderEngine) and mode == "PathTracing" and RT.emitterVersion ~= RT.emitterSentVersion and RT.neonWanted(cfg) then
		RT.resetProgress()
	end

	-- v8: the library was built, rebuilt, switched on or off: draw a new picture with it.
	if (if cfg.renderTextures then RT.textureVersion else 0) ~= RT.textureSentVersion or RT.skyVersion ~= RT.skySentVersion then
		RT.resetProgress()
	end

	-- v14.3: player characters as screen layers. When the set of characters changed, the picture starts again.
	-- (not in VR: the character layer is built for the flat screen camera)
	RT.fg.Freeze(false) -- v14.5: live again (a still render may have frozen the characters)
	if not vr and RT.fg.Update(cfg, camera, RT.gui, RT.image, RT.imgW, RT.imgH, RT.cachedIgnore(cfg)) then
		RT.resetProgress()
	end

	local cf = camera.CFrame
	local fov = camera.FieldOfView
	if vr then
		cf, fov = RT.vrCamera(camera) -- head pose and the narrow view
	end
	if RT.isRealtimeFamily(cfg.renderEngine) then
		RT.realtimeStep(cfg, mode, cf, fov, viewport)
	else
		RT.rtMoving = false
		RT.classicStep(cfg, mode, cf, fov, viewport)
	end

	if vr and RT.passViewport.X > 0 then
		RT.vrPlace(RT.passCF, camera.HeadScale) -- the window stays where the last picture was drawn from
	end

	if RT.jobFinishedAt < 0 and #RT.actors > 0 and RT.doneCount >= #RT.actors then
		RT.jobFinishedAt = os.clock()
	end
	RT.updateInfo(cfg, mode)
end

return RT
