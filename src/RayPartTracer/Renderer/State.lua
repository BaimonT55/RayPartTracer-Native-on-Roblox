--!strict
-- RayPartTracer / Renderer / State
-- The ONE table (`RT`) that every part of the renderer shares: the state of the picture, the job, the workers, the textures ...
-- and the helper functions that more than one part needs. Each part adds its own functions to it. This file only creates the
-- table and gives every field its start value; it has no logic.

local RT: any = {}
local Workspace = game:GetService("Workspace")

----------------------------------------------------------------------------
-- STATE (module-level, because there is only ever one picture on screen)
----------------------------------------------------------------------------

RT.gui = nil -- ScreenGui?
RT.picture = nil -- ImageLabel?
RT.infoLabel = nil -- TextLabel?
RT.image = nil -- EditableImage?
-- One packed-frame fallback for diagnostics only; nil in ordinary rendering.
RT.diagFrameBuffer = nil -- buffer?

RT.width = 0
RT.height = 0
RT.dnState = nil -- v14: exists only while RenderSettings.Denoise.Enabled is true
RT.dnMs = 0 -- v14: smoothed milliseconds per band spent in the denoiser (GetStats)

RT.activeMode = "Default" -- string
RT.activeEngine = "Classic" -- string

-- A new job must be sent (mode/size/worker change, RestartRender, first start).
RT.needJob = true
RT.jobId = 0 -- results with another id are old and thrown away
RT.rowsDone = 0 -- rows received for the current job (ray tracing %)

-- Snapshot sent with the last job / camera message (to notice when something changed).
RT.passCF = CFrame.identity
RT.passFov = 70
RT.passViewport = Vector2.zero
RT.passBounces = 0
RT.passDistance = 0
RT.passMaxSamples = 1
RT.passBudget = 6
RT.passLookKey = ""
RT.passSun = Vector3.yAxis
RT.passEngine = "Classic"
RT.passDiagEnabled = false
RT.passDiagSeed = 0

-- v11: denoise pipeline, probes, Neon lights
RT.passPipeKey = ""
RT.wantPipeline = false -- set by step() for the job that is about to start
RT.wantPipeKey = ""
RT.pipelineActive = false -- the render workers send G records and the post Actors draw the picture
RT.postActors = {} -- { Actor }
RT.postReady = {} -- { [number]: boolean }
RT.postReadyCount = 0
RT.probeActors = {} -- { Actor }
RT.probeReady = {} -- { [number]: boolean }
RT.probeReadyCount = 0
RT.imgW, RT.imgH = 0, 0 -- size of the EditableImage (= render size * outScale)

RT.fg = require(script.Parent.Parent.Layers.ForegroundLayer) -- v14.3: player characters as screen layers

RT.outScale = 1
RT.postIters = 3
RT.postHalo = 8
RT.emitterList = {} -- { any }
RT.emitterVersion = 0
RT.emitterSentVersion = 0

RT.emitterBuiltAt = -math.huge

RT.lastCharacter = nil

-- Workers.
RT.workerFolder = nil -- Folder?

RT.actors = {} -- { Actor }
RT.workerReady = {} -- by slot (1-based)
RT.readyCount = 0
RT.workerDone = {} -- { [number]: boolean }
RT.doneCount = 0
RT.workerPasses = {} -- { [number]: number }
RT.diagTotals = { rays = 0, primaryRays = 0, shadowRaycasts = 0, bounceRays = 0, setupRays = 0, shadowRays = 0, passThrough = 0, misses = 0, fireflyClamped = 0, nonFinite = 0, hitsByMaterial = {}, workers = {}, heapKB = {} } -- any
RT.workersCreatedAt = 0

RT.diagFailureInjectionUsed = false
RT.lastWorkerErrorAt = -1e9

RT.terrain = Workspace.Terrain
RT.terrainColors = nil

-- v9 statistics (GetStats) and the realtime engine.
RT.fpsSmooth = 60
RT.jobStartedAt = 0
RT.jobFinishedAt = -1
RT.lastPictureSeconds = 0
RT.rtPassSeconds = {} -- worker slot -> seconds of its last full pass
RT.rtBlock = 4 -- block width used while the camera moves
RT.rtWide = false -- true: the block is only half as tall as it is wide (2x1, 4x2)

RT.rtMoving = false

-- v9 still render and benchmark (nil = not active). Both are plain tables, see their code.
RT.still = nil -- any
RT.bench = nil -- any
RT.lastBench = {}

RT.textureLib = nil -- the finished library (nil = none)
RT.textureVersion = 0 -- 0 = none; +1 for every finished build
RT.textureSentVersion = 0 -- the version the workers have (0 = nothing / empty)
RT.textureDirty = true -- the world may have changed: scan again
RT.textureDirtyAt = -math.huge
RT.textureBuiltAt = -math.huge

RT.textureLoading = false

RT.textureStats = { parts = 0, ok = 0, failed = 0, skipped = 0 }
RT.textureImageCache = {} -- uri -> { w, h, data, avg } or false
RT.textureFailLog = {} -- { string }

RT.textureInstanceIds = setmetatable({}, { __mode = "k" }) :: any
RT.textureInstanceCounter = 0

return RT
