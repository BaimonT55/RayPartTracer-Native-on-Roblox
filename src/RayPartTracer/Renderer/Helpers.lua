--!strict
-- RayPartTracer / Renderer / Helpers
-- Small helpers: terrain colours, picture size, camera change test, progress reset, the "look" key sent to the workers,
-- the ray ignore list, the PBR fallback.

local RT: any = require(script.Parent.State)
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local Lighting = game:GetService("Lighting")
local Types = require(script.Parent.Parent.Types)

-- Realtime is the only continuously refreshed engine.
function RT.isRealtimeFamily(engine: string): boolean
	return engine == "Realtime"
end

----------------------------------------------------------------------------
-- SMALL HELPERS
----------------------------------------------------------------------------

-- Linear light colour of every terrain material, by material name. Read once
-- here on the main thread and sent to the workers with every job.
function RT.getTerrainColors(): { [string]: Vector3 }
	local cached = RT.terrainColors
	if cached then
		return cached
	end
	local colors: { [string]: Vector3 } = {}
	for _, material in Enum.Material:GetEnumItems() do
		local ok, color = pcall(function()
			return RT.terrain:GetMaterialColor(material)
		end)
		if ok and typeof(color) == "Color3" then
			local c = color :: Color3
			colors[material.Name] = Vector3.new(c.R ^ 2.2, c.G ^ 2.2, c.B ^ 2.2)
		end
	end
	RT.terrainColors = colors
	return colors
end

-- Picture size: the LONGER side gets `long` pixels, the other follows the window shape.
function RT.pictureSize(long: number, viewport: Vector2): (number, number)
	if viewport.X >= viewport.Y then
		return long, math.max(1, math.floor(long * viewport.Y / viewport.X + 0.5))
	end
	return math.max(1, math.floor(long * viewport.X / viewport.Y + 0.5)), long
end

function RT.cameraChanged(cf: CFrame, fov: number, viewport: Vector2, sun: Vector3): boolean
	return (cf.Position - RT.passCF.Position).Magnitude > 0.001
		or cf.LookVector:Dot(RT.passCF.LookVector) < 0.999999
		or cf.UpVector:Dot(RT.passCF.UpVector) < 0.999999
		or fov ~= RT.passFov
		or viewport ~= RT.passViewport
		or sun:Dot(RT.passSun) < 0.9999
end

-- Throw the picture away: the next frame sends a fresh job to the workers.
function RT.resetProgress()
	RT.diagFrameBuffer = nil
	RT.needJob = true
	RT.rowsDone = 0
	table.clear(RT.workerDone)
	RT.doneCount = 0
	table.clear(RT.workerPasses)
	table.clear(RT.rtPassSeconds)
end

function RT.minPasses(): number
	local lowest = math.huge
	for slot = 1, #RT.actors do
		lowest = math.min(lowest, RT.workerPasses[slot] or 0)
	end
	if lowest == math.huge then
		return 0
	end
	return lowest
end

function RT.fmtTime(seconds: number): string
	local s = math.max(0, math.floor(seconds + 0.5))
	if s >= 60 then
		return ("%dm%02ds"):format(s // 60, s % 60)
	end
	return ("%ds"):format(s)
end

-- The numbers that decide how the picture LOOKS, as one table for the workers (TraceCore.Look),
-- plus a text key that changes whenever any of them changes (to notice it and restart).
local LOOK_KEYS = {
	"exposure", "sunIntensity", "sunSoftness", "ambient", "skyHorizon", "skyZenith", "neon",
	"reflectivity", "shadows", "reflections", "glassTint", "tonemap", "saturation", "contrast",
	"vignette", "firefly", "materialDetail", "materialScale", "skyboxBrightness", "skyboxYaw",
	"particles", "particleDensity", "aperture", "focus",
	"blue", "nee", "probes", "fog", "fogDensity", "fogBase", "fogFalloff", "fogColor", "fogSun", "fogG", "fogMax",
	"fogSteps", "fogGlow", "refraction",
	"pbr", "pbrNormal", "pbrRough", "pbrFlipG", "pbrSharp", "pbrMip", "pbrUltra", -- v13.8
	"smoothShadows", "smoothSamples", "sunRadius", "normals", -- v14
	"depth", -- v14.1
	"sunTint", -- v14.7
}

-- v13.8 fallback: in the realtime engines the Ultra PBR shading (extra shadow ray per hit) is dropped when the
-- smoothed frame rate stays below 60% of the target for 3 seconds. It stays off until the player changes
-- renderPbrUltra / renderPbr again (no flapping). Stills and the Classic engine are never demoted.
local pbrUltraDemoted = false
local pbrSlowSince = 0
RT.pbrUltraSeen = false
function RT.updatePbrFallback(cfg: Types.Config, isStill: boolean)
	local wanted = cfg.renderPbr and cfg.renderPbrUltra
	if wanted ~= RT.pbrUltraSeen then
		RT.pbrUltraSeen = wanted
		pbrUltraDemoted = false
		pbrSlowSince = 0
	end
	if not wanted or pbrUltraDemoted or isStill or not cfg.renderPbrAutoFallback or cfg.renderEngine == "Classic" then
		return
	end
	if RT.fpsSmooth < cfg.renderTargetFps * 0.6 then
		if pbrSlowSince == 0 then
			pbrSlowSince = os.clock()
		elseif os.clock() - pbrSlowSince > 3 then
			pbrUltraDemoted = true
			warn("RayPartTracer: frame rate is far below the target, Ultra PBR shading (GGX sun highlight) is switched off. Set renderPbrUltra again to retry.")
		end
	else
		pbrSlowSince = 0
	end
end

-- v14.7: the direction of the sun. With a time of day set in configuration (renderClockTime >= 0) the game's Lighting.ClockTime is moved to it first,
-- so the sun, the sky and everything that reads Lighting follow it.
function RT.sunDirection(cfg: Types.Config): Vector3
	local hours = cfg.renderClockTime
	if hours >= 0 and math.abs(Lighting.ClockTime - hours) > 1e-4 then
		Lighting.ClockTime = hours
	end
	return Lighting:GetSunDirection()
end

function RT.buildLook(cfg: Types.Config, isStill: boolean): (any, string)
	RT.updatePbrFallback(cfg, isStill)
	local h, z = cfg.renderSkyHorizon, cfg.renderSkyZenith
	local look: any = {
		exposure = cfg.renderExposure,
		sunIntensity = cfg.renderSunIntensity,
		sunSoftness = cfg.renderSunSoftness,
		sunTint = cfg.renderSunTint,
		ambient = cfg.renderAmbient,
		skyHorizon = Vector3.new(h.R, h.G, h.B),
		skyZenith = Vector3.new(z.R, z.G, z.B),
		neon = cfg.renderNeonEmission,
		reflectivity = cfg.renderReflectivity,
		shadows = cfg.renderShadows,
		reflections = cfg.renderReflections,
		glassTint = cfg.renderGlassTint,
		tonemap = cfg.renderTonemap,
		saturation = cfg.renderSaturation,
		contrast = cfg.renderContrast,
		vignette = cfg.renderVignette,
		firefly = cfg.renderFireflyClamp,
		materialDetail = cfg.renderMaterialDetail,
		materialScale = cfg.renderMaterialScale,
		skyboxBrightness = cfg.renderSkyboxBrightness,
		skyboxYaw = cfg.renderSkyboxYaw,
		particles = cfg.renderParticles,
		particleDensity = cfg.renderParticleDensity,
		aperture = if isStill then cfg.stillAperture else 0,
		focus = if isStill then cfg.stillFocus else 0,
		blue = cfg.renderBlueNoise,
		nee = cfg.renderNeonNEE,
		probes = cfg.renderProbes and not isStill,
		fog = cfg.renderFog,
		fogDensity = cfg.renderFogDensity,
		fogBase = cfg.renderFogBase,
		fogFalloff = cfg.renderFogFalloff,
		fogColor = Vector3.new(cfg.renderFogColor.R, cfg.renderFogColor.G, cfg.renderFogColor.B),
		fogSun = cfg.renderFogSunScatter,
		fogG = cfg.renderFogAnisotropy,
		fogMax = cfg.renderFogMaxDistance,
		fogSteps = cfg.renderFogSteps,
		fogGlow = cfg.renderFogGlow,
		refraction = cfg.renderRefraction,
		-- v13.8 PBR maps (need renderTextures: the maps travel in the texture library)
		pbr = cfg.renderPbr and cfg.renderTextures,
		pbrNormal = cfg.renderPbrNormalStrength,
		pbrRough = cfg.renderPbrRoughnessScale,
		pbrFlipG = cfg.renderPbrFlipGreen,
		pbrSharp = cfg.renderPbrTriplanarSharpness,
		pbrMip = cfg.renderPbrMip,
		pbrUltra = cfg.renderPbr and cfg.renderPbrUltra and not pbrUltraDemoted,
		-- v14: smooth shadows (off by default) and the normal buffer for the Bilateral denoiser (a still render does not
		-- use the live denoiser, so it never asks for normals)
		smoothShadows = cfg.RenderSettings.SmoothShadows.Enabled,
		smoothSamples = cfg.RenderSettings.SmoothShadows.Samples,
		sunRadius = cfg.RenderSettings.SmoothShadows.SunRadius,
		normals = not isStill and cfg.RenderSettings.Denoise.Enabled and cfg.RenderSettings.Denoise.EngineMode == "Bilateral",
		-- v14.1: the Bilateral denoiser also asks for a depth buffer when DepthSigma > 0
		depth = not isStill and cfg.RenderSettings.Denoise.Enabled and cfg.RenderSettings.Denoise.EngineMode == "Bilateral" and cfg.RenderSettings.Denoise.DepthSigma > 0,
	}
	local parts: { string } = {}
	for _, key in LOOK_KEYS do
		table.insert(parts, tostring(look[key]))
	end
	return look, table.concat(parts, "|")
end

-- Never let a ray hit the player's own body (unless a still wants it) or our debug beams.
function RT.buildIgnore(cfg: Types.Config, showCharacter: boolean): { Instance }
	local ignore: { Instance } = {}
	local character = Players.LocalPlayer.Character
	if character and not showCharacter then
		table.insert(ignore, character)
	end
	local beams = Workspace:FindFirstChild(cfg.folderName)
	if beams then
		table.insert(ignore, beams)
	end
	-- v14.3: the characters that are drawn by the foreground layer are left out of the traced picture
	if cfg.RenderSettings.ForegroundLayer.Enabled then
		for _, model in RT.fg.ActiveCharacters() do
			table.insert(ignore, model)
		end
	end
	return ignore
end

-- v13: the ignore list for the camera message that goes out EVERY frame in the realtime engines.
-- The very same table comes back while the player's character and the beam folder stay the same,
-- so no table is built per frame and the workers can see that the filter did not change.
RT.ignoreCache = nil
RT.ignoreCacheCharacter = nil
RT.ignoreCacheBeams = nil

function RT.cachedIgnore(cfg: Types.Config): { Instance }
	local character: Instance? = Players.LocalPlayer.Character
	local beams: Instance? = Workspace:FindFirstChild(cfg.folderName)
	local fgVersion = if cfg.RenderSettings.ForegroundLayer.Enabled then RT.fg.Version() else -1 -- v14.3
	local cached = RT.ignoreCache
	if cached and character == RT.ignoreCacheCharacter and beams == RT.ignoreCacheBeams and fgVersion == RT.ignoreCacheFg then
		return cached
	end
	local list = RT.buildIgnore(cfg, false)
	RT.ignoreCache, RT.ignoreCacheCharacter, RT.ignoreCacheBeams, RT.ignoreCacheFg = list, character, beams, fgVersion
	return list
end

return RT
