--!strict
-- RENDERER (choose how the world is drawn) - MULTI-THREADED, TEXTURES, STILL, REALTIME,
-- DENOISER / PROBES / NEON LIGHTS / FOG (v11 pipeline: see the v11 sections)
-- --------------------------------------------------------------------------------------
-- Modes (Config.renderMode):   "Default" | "RayTracing" | "PathTracing"
-- Engines (Config.renderEngine, for RayTracing / PathTracing):
--     "Classic"   the v7/v8 behaviour: whole pictures from the newest camera
--     "Realtime"  v9: a special engine for moving cameras (see below)
-- Still render (RenderStill): freezes the camera and renders ONE picture as beautifully as
--     the settings allow: many samples, many bounces, depth of field, soft shadows, final
--     denoise + bloom + colour grading. Needs no render mode: it works from "Default" too.
-- Benchmark: renders the same picture with 1 worker (single thread) and with N workers and
--     reports the times, so single-thread and multi-thread can be compared.
--
-- THE REALTIME ENGINE (v9)
--   * No picture is "finished": every frame the workers get the newest camera (message "Cam")
--     and go on rendering their rows with it. There is no waiting for a whole picture.
--   * While the camera moves the workers render blocks of 4x4 (or 2x2) pixels with one ray
--     per block; path tracing blends the new samples into the old picture (renderMotionBlend).
--   * When the camera stops they start a full-detail pass; ray tracing finishes, path tracing
--     accumulates up to renderMaxSamples samples (or forever with renderRTContinuous).
--   * Auto quality picks the block size (1, 2 or 4) so that one whole refresh of the picture
--     takes about 1 / renderTargetFps seconds.
--
-- HOW THE PIECES TALK
--   This module is the CONTROLLER on the main thread: it builds the full-screen ImageLabel +
--   EditableImage, creates `renderWorkers` Actors (RenderWorker + TraceCore), sends them jobs,
--   receives finished rows and writes them to the image. The maths lives in TraceCore.
--   Textures (v8): the main thread reads the images and sends a library to the workers.
--
-- THINGS TO KNOW
--   * CLIENT ONLY. On the server this module does nothing.
--   * renderBudgetMs is PER WORKER per frame (stillBudgetMs for a still render).
--   * Needs EditableImage (Game Settings > Security > "Allow Mesh & Image APIs").
--   * Terrain colours are read once, when the workers start.
--   * If anything throws (here or in a worker) it is reported ONCE and the mode goes back to
--     "Default".
--
-- FILES (v14.4: the old single Renderer.lua of 3,388 lines was split into the parts below; behaviour is the same)
--   Renderer/init.lua          this file: the public functions (SetMode, RenderStill, GetStats ...) and the Heartbeat hook
--   Renderer/Constants.lua     fixed numbers (rows per band, timeouts, texture limits)
--   Renderer/State.lua         the ONE table `RT` all parts share: state variables + helpers used by more than one part
--   Renderer/Helpers.lua       small helpers: look key sent to the workers, ray ignore list, PBR fallback, camera change test
--   Renderer/Textures.lua      Decal / Texture / SurfaceAppearance library (main thread)
--   Renderer/SkyParticles.lua  skybox faces, particle clouds
--   Renderer/Lights.lua        Neon parts, Roblox lights, probe layout, routing of G records
--   Renderer/Workers.lua       create / destroy the worker Actors, start a job, send the realtime camera
--   Renderer/Results.lua       everything the workers send back + the optional denoise of the pixel buffer
--   Renderer/View.lua          Render-output ScreenGui / ImageLabel / EditableImage and optional info text
--   Renderer/PictureSize.lua   picture size cap
--   Renderer/Still.lua         still render      Renderer/Benchmark.lua  benchmark      Renderer/FrameLoop.lua  the Heartbeat step
--   A part adds its functions to `RT` when it is required, so a part can call a function of another part as RT.name(...)
--   (it is looked up when the call happens, so the order of the requires below only matters for State, which must be first).

local RT: any = require(script.State)
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local Lighting = game:GetService("Lighting")
local Types = require(script.Parent.Types)
local Config = require(script.Parent.Config)

local Renderer = {}

-- Load the parts (each one adds its functions to RT). State is required above, first.
require(script.Helpers)
require(script.Textures)
require(script.SkyParticles)
require(script.Lights)
require(script.Workers)
require(script.Results)
require(script.View)
require(script.Vr)
require(script.PictureSize)
require(script.Still)
require(script.Benchmark)
require(script.FrameLoop)

----------------------------------------------------------------------------
-- PUBLIC FUNCTIONS (re-exported by the init module)
----------------------------------------------------------------------------

function Renderer.SetMode(mode: Types.RenderMode)
	Config.Set({ renderMode = mode })
end

function Renderer.GetMode(): Types.RenderMode
	return Config.Read().renderMode
end

-- Forget the picture and start again. Path tracing assumes a still scene, so
-- call this after something in the world changed.
function Renderer.Restart()
	RT.diagTotals = { rays = 0, primaryRays = 0, shadowRaycasts = 0, bounceRays = 0, setupRays = 0, shadowRays = 0, passThrough = 0, misses = 0, fireflyClamped = 0, nonFinite = 0, hitsByMaterial = {}, workers = {}, heapKB = {} }
	RT.resetProgress()
end

function Renderer.IsPictureDone(): boolean
	return #RT.actors > 0 and RT.doneCount >= #RT.actors
end

function Renderer.GetFrame(): any
	local target = RT.image
	if target then
		local ok, rgba = pcall(function() return target:ReadPixelsBuffer(Vector2.zero, Vector2.new(RT.imgW, RT.imgH)) end)
		if ok then return { w = RT.imgW, h = RT.imgH, rgba = rgba, source = "EditableImage" } end
	end
	-- Realtime diagnostics can read the worker's last completed pixel bands when the
	-- EditableImage readback is unavailable. This buffer exists only with diagEnabled.
	local captured = RT.diagFrameBuffer
	if Config.Read().diagEnabled and captured then
		local copy = buffer.create(buffer.len(captured))
		buffer.copy(copy, 0, captured, 0, buffer.len(captured))
		return { w = RT.width, h = RT.height, rgba = copy, source = "worker-buffer" }
	end
	return nil
end

function Renderer.GetState(): any
	local cfg = Config.Read()
	local state = "ready"
	if cfg.renderTextures and (RT.textureLoading or (RT.textureLib == nil and RT.textureDirty and RT.textureBuiltAt == -math.huge)) then state = "loading"
	elseif RT.textureStats.failed > 0 then state = "partial" end
	return {
		mode = cfg.renderMode, engine = cfg.renderEngine, passes = RT.minPasses(), done = Renderer.IsPictureDone(),
		textureState = state, textureStats = table.clone(RT.textureStats), failLog = table.clone(RT.textureFailLog),
		textureRefreshSeconds = RT.textureInterval(cfg), -- v13.2: the pause the engine currently uses between scans
	}
end

function Renderer.GetDiag(): any
	return table.clone(RT.diagTotals)
end

-- v8: scan the world for textures again (a Decal changed its image, a part was
-- resized, ...). Images that failed to load before are tried again. Decals,
-- SurfaceAppearances and textured meshes that are ADDED or REMOVED are noticed
-- automatically; changes of a property are not.
function Renderer.RefreshTextures()
	for uri, entry in RT.textureImageCache do
		if entry == false then
			RT.textureImageCache[uri] = nil
		end
	end
	RT.textureDirty = true
	RT.textureDirtyAt = -math.huge
	RT.textureBuiltAt = -math.huge
end

-- v9: freeze the camera and render ONE picture as well as the still settings allow.
-- Calling it again after a still is DONE renders the same view again with the current settings.
function Renderer.RenderStill()
	if not (RunService:IsClient() and Players.LocalPlayer) then
		return
	end
	local st = RT.still
	if st then
		if st.phase == "done" then
			st.phase = "start"
			st.startedAt = os.clock()
			st.finishNow = false
			st.hdr = nil
			RT.resetProgress()
		end
		return
	end
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	RT.bench = nil
	RT.still = {
		phase = "start",
		camera = camera,
		cameraType = camera.CameraType,
		cf = camera.CFrame,
		fov = camera.FieldOfView,
		viewport = camera.ViewportSize,
		startedAt = os.clock(),
		finishNow = false,
	}
	camera.CameraType = Enum.CameraType.Scriptable
	camera.CFrame = camera.CFrame
	RT.resetProgress()
end

-- v9: stop collecting samples now and finish the still with what there is.
function Renderer.FinishStill()
	local st = RT.still
	if st and st.phase == "render" then
		st.finishNow = true
	end
end

-- v9: leave the still, give the camera back, go on with the normal render mode.
function Renderer.ExitStill()
	local st = RT.still
	if not st then
		return
	end
	local camera = st.camera :: Camera?
	if camera then
		camera.CameraType = st.cameraType
	end
	RT.still = nil
	RT.activeMode = ""
	RT.resetProgress()
end

-- v9: nil when no still render is active, else "start" | "render" | "dump" | "post" | "done".
function Renderer.GetStillPhase(): string?
	local st = RT.still
	if st then
		return st.phase
	end
	return nil
end

-- v9: compare thread counts. counts = e.g. {1, 4, 8}; nil = {1, renderWorkers} (8 if that is 1).
function Renderer.Benchmark(counts: { number }?)
	if not (RunService:IsClient() and Players.LocalPlayer) or RT.still then
		return
	end
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local cfg = Config.Read()
	local list: { number } = {}
	if counts and #counts > 0 then
		for _, c in counts do
			table.insert(list, math.clamp(math.floor(c), 1, 64))
		end
	else
		local n = math.floor(cfg.renderWorkers)
		if n <= 1 then
			n = 8
		end
		list = { 1, n }
	end
	RT.bench = {
		counts = list,
		idx = 1,
		run = 0,
		phase = "setup",
		results = {},
		cf = camera.CFrame,
		fov = camera.FieldOfView,
		viewport = camera.ViewportSize,
		sun = Lighting:GetSunDirection(),
	}
	RT.resetProgress()
end

-- Diagnostic-only robust benchmark. The legacy Benchmark API stays unchanged.
function Renderer.BenchmarkDetailed(options: any)
	if not (RunService:IsClient() and Players.LocalPlayer) or RT.still then return end
	local camera = Workspace.CurrentCamera
	if not camera then return end
	local requested = options or {}
	local counts: { number } = {}
	for _, value in requested.workers or { 1, Config.Read().renderWorkers } do
		table.insert(counts, math.clamp(math.floor(value), 1, 64))
	end
	local repeats = math.clamp(math.floor(requested.repeats or 5), 2, 20)
	local samples = math.clamp(math.floor(requested.samples or 16), 16, 1024)
	local resolution = math.clamp(math.floor(requested.resolution or 256), 256, 1024)
	local cores = requested.physicalCores
	RT.bench = {
		detailed = true,
		counts = counts,
		idx = 1,
		run = 0,
		repeats = repeats,
		samples = samples,
		resolution = resolution,
		physicalCores = if type(cores) == "number" and cores > 0 then math.floor(cores) else nil,
		phase = "setup",
		results = {},
		currentRuns = {},
		cf = camera.CFrame,
		fov = camera.FieldOfView,
		viewport = camera.ViewportSize,
		sun = Lighting:GetSunDirection(),
	}
	RT.resetProgress()
end

function Renderer.CancelBenchmark()
	if RT.bench then
		RT.bench = nil
		RT.resetProgress()
	end
end

-- v9: { running = boolean, results = { { workers, seconds, speedup }, ... } } (the last finished benchmark)
function Renderer.GetBenchmark(): any
	local b = RT.bench
	return { running = b ~= nil, results = RT.lastBench }
end

-- v9: live numbers for a status line.
function Renderer.GetStats(): any
	local finished = if RT.jobFinishedAt >= 0 then RT.jobFinishedAt else os.clock()
	local samples = RT.minPasses()
	return {
		fps = RT.fpsSmooth,
		workers = #RT.actors,
		mode = RT.activeMode,
		engine = RT.activeEngine,
		width = RT.width,
		height = RT.height,
		block = if RT.rtMoving then RT.rtBlock else 1,
		pictureSeconds = RT.lastPictureSeconds,
		samples = samples,
		samplesPerSecond = samples / math.max(0.001, finished - RT.jobStartedAt),
		still = if RT.still then RT.still.phase else nil,
		benchmarking = RT.bench ~= nil,
		-- v14: nil while the denoiser is off
		denoise = if RT.dnState then table.clone(RT.dnState.stats) else nil,
		denoiseMsPerBand = if RT.dnState then RT.dnMs else nil,
	}
end

function RT.safeStep(dt: number)
	local ok, err = xpcall(RT.step, debug.traceback, dt)
	if not ok then
		RT.failToDefault("RayPartTracer renderer error, switching back to Default:\n" .. tostring(err))
	end
end

if RunService:IsClient() and Players.LocalPlayer then
	RunService.Heartbeat:Connect(RT.safeStep)
end

return Renderer
