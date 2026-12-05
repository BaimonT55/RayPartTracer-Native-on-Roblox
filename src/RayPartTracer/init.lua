--!strict
-- PUBLIC API
-- ----------
-- This is the only module other scripts should require. It does no work itself;
-- it just collects the useful pieces from the other modules into one table.
-- Keeping this thin means you can reorganize the internals without breaking
-- any code that uses the library.

local Types = require(script.Types)
local Config = require(script.Config)
local Tracer = require(script.Tracer)
local Visualizer = require(script.Visualizer)
local Queries = require(script.Queries)
local PenetrationRule = require(script.PenetrationRule)
local Renderer = require(script.Renderer)

-- v13: the library version, so scripts and bug reports can say which build they use.
local VERSION = "15.0.0"

-- Re-export the types so users can write:
--   local result: RayPartTracer.TraceResult = RayPartTracer.Trace(...)
export type PenetrationRule = Types.PenetrationRule
export type TraceOptions = Types.TraceOptions
export type Segment = Types.Segment
export type TraceResult = Types.TraceResult
export type VisualOptions = Types.VisualOptions
export type CanSeeOptions = Types.CanSeeOptions
export type Config = Types.Config
export type ConfigChanges = Types.ConfigChanges
export type RenderMode = Types.RenderMode
export type RenderEngine = Types.RenderEngine
export type Tonemap = Types.Tonemap
export type DenoiseMode = Types.DenoiseMode -- v13: was defined in Types but not re-exported
export type DenoiseEngine = Types.DenoiseEngine -- v14
export type DenoiseSettings = Types.DenoiseSettings
export type SmoothShadowSettings = Types.SmoothShadowSettings
export type ForegroundLayerSettings = Types.ForegroundLayerSettings -- v14.3
export type RenderSettings = Types.RenderSettings

-- Convenience: trace AND draw in one call. Handy while debugging.
-- Defined as a local function first so it can be placed inside the returned
-- table (adding fields to a table afterwards is awkward under --!strict).
-- The library intentionally creates no control UI. Rendering output remains in Renderer/View.lua.

-- v14: short forms of SetConfig({ RenderSettings = { Denoise = ... } }). Both can be called at any time, also
-- while a picture is being drawn.
--   RPT.SetDenoise({ Enabled = true, EngineMode = "Bilateral" })
--   RPT.SetSmoothShadows({ Enabled = true, Samples = 8, SunRadius = 0.08 })
local function setDenoise(changes: Types.DenoiseChanges)
	Config.Set({ RenderSettings = { Denoise = changes } })
end

local function setSmoothShadows(changes: Types.SmoothShadowChanges)
	Config.Set({ RenderSettings = { SmoothShadows = changes } })
end

-- v14.3: player characters as screen layers (real model + shadow + things in front), default OFF.
--   RPT.SetForegroundLayer({ Enabled = true, ShadowQuality = "Max", MaxDistance = 60 })
local function setForegroundLayer(changes: Types.ForegroundLayerChanges)
	Config.Set({ RenderSettings = { ForegroundLayer = changes } })
end

local function traceAndDraw(
	origin: Vector3,
	direction: Vector3,
	options: Types.TraceOptions?,
	visual: Types.VisualOptions?
): Types.TraceResult
	local result = Tracer.Trace(origin, direction, options)
	Visualizer.Draw(result, visual)
	return result
end

return {
	Version = VERSION,
	GetVersion = function(): string -- v13: same as Version, as a function
		return VERSION
	end,

	Trace = Tracer.Trace, -- fire a ray, get a TraceResult
	TraceAndDraw = traceAndDraw, -- Trace + Draw
	Draw = Visualizer.Draw, -- draw an existing TraceResult
	CanSeePart = Queries.CanSeePart, -- line-of-sight to a part
	CanSeePoint = Queries.CanSeePoint, -- line-of-sight to a position
	Rules = PenetrationRule, -- ready-made penetration rules

	SetDenoise = setDenoise, -- v14: pixel denoiser: Enabled, EngineMode "SpatialBlur" | "Bilateral" (default OFF)
	SetSmoothShadows = setSmoothShadows, -- v14: soft sun shadows from several rays: Enabled, Samples, SunRadius (default OFF)
	SetForegroundLayer = setForegroundLayer, -- v14.3: characters as layers: Enabled, ShadowQuality "Low"|"Medium"|"High"|"Max", MaxDistance, MaxCharacters, CastShadow, Bounce, ShadowStrength (default OFF)
	SetConfig = Config.Set, -- change global settings
	GetConfig = Config.Get, -- read a copy of the global settings
	ResetConfig = Config.Reset, -- restore defaults (all, or one key)

	SetRenderMode = Renderer.SetMode, -- "Default" | "RayTracing" | "PathTracing" (client only)
	GetRenderMode = Renderer.GetMode, -- the render mode that is selected now
	RestartRender = Renderer.Restart, -- throw the picture away and start again
	Restart = Renderer.Restart, -- short compatibility alias for diagnostics and scripts
	RefreshTextures = Renderer.RefreshTextures, -- v8: scan for textures again, retry failed images (client only)

	-- v9
	RenderStill = Renderer.RenderStill, -- freeze the camera, render one best-quality picture (client only)
	FinishStill = Renderer.FinishStill, -- stop collecting samples, finish the still now
	ExitStill = Renderer.ExitStill, -- leave the still, camera back to normal
	GetStillPhase = Renderer.GetStillPhase, -- nil | "start" | "render" | "dump" | "post" | "done"
	Benchmark = Renderer.Benchmark, -- compare thread counts, e.g. Benchmark({1, 8}) (client only)
	BenchmarkDetailed = Renderer.BenchmarkDetailed, -- opt-in 256x256 / fixed-spp repeat-median benchmark
	CancelBenchmark = Renderer.CancelBenchmark,
	GetBenchmark = Renderer.GetBenchmark, -- { running, results = { {workers, seconds, speedup} } }
	GetStats = Renderer.GetStats, -- fps, threads, block size, picture time, samples per second...
	IsPictureDone = Renderer.IsPictureDone,
	GetFrame = Renderer.GetFrame,
	GetState = Renderer.GetState,
	GetDiag = Renderer.GetDiag,
}
