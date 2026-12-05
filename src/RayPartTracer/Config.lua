--!strict
-- CONFIG (global settings)
-- ------------------------
-- Holds the library's adjustable settings in one place.
--
-- PRECEDENCE (highest wins):
--     1. options passed in a single call   (e.g. Trace(..., { maxDistance = 50 }))
--     2. global settings set here          (via SetConfig)
--     3. built-in defaults below
--
-- Use SetConfig once at game start for your project-wide defaults, and per-call
-- options for one-off differences.
--
-- Invalid input is rejected with a clear error BEFORE anything is changed, so a
-- typo can never leave the config half-updated.

local Types = require(script.Parent.Types)

local Config = {}

-- Built-in defaults. Fields that are intentionally unset (maxDistance,
-- maxPenetrations, rule) are simply left out, meaning "no default".
local DEFAULTS: Types.Config = {
	-- Tracer
	maxRange = 15000,
	maxIterations = 64,

	-- Visualizer
	color = Color3.fromRGB(255, 220, 90), -- yellow
	penetratedColor = Color3.fromRGB(255, 120, 60), -- orange
	thickness = 0.06,
	duration = 0.12,
	material = Enum.Material.Neon,
	folderName = "RayTraceVisuals",
	maxPool = 64,

	-- Queries
	epsilon = 0.001,
	overshoot = 0.05,
	cornerInset = 0.45,

	-- Renderer
	renderMode = "Default", -- 1 = Roblox default engine
	renderSize = 160,
	renderBounces = 3,
	renderMaxSamples = 256,
	renderBudgetMs = 6,
	renderDistance = 2000,
	renderExposure = 1,
	renderShowInfo = true,
	renderWorkers = 8, -- parallel render threads (Actors); more helps only up to the number of CPU cores
	renderTextures = true, -- v8: draw Decal / Texture / SurfaceAppearance / mesh textures
	renderTextureSize = 128, -- v8: longer side (pixels) of the texture copies; memory = 4 bytes per pixel per image per worker
	renderTextureAuto = true, -- v13.3: true = the engine chooses the pause between texture scans (from the frame rate and the scan time)
	renderTextureRefresh = 3, -- v13.3: seconds between texture scans when renderTextureAuto is off (0.5..60; 3 = the v12 behaviour)
	renderIdleRefresh = 0.5, -- v13: Classic ray tracing: pause (seconds) between pictures while the camera stands still; 0 = draw again at once (v12 behaviour)

	-- v13.8: PBR maps (SurfaceAppearance on MeshParts: ColorMap / NormalMap / RoughnessMap / MetalnessMap). Off by default.
	renderPbr = false, -- needs renderTextures. Costs CPU: more texture reads per hit, mip chains in every worker
	renderPbrTextureSize = 256, -- longer side (px) of the PBR map copies; memory per worker = 4 bytes x pixels x 1.33 (mips) x maps
	renderPbrNormalStrength = 1, -- 0 = flat .. 4 = very bumpy
	renderPbrRoughnessScale = 1, -- multiplies the roughness maps
	renderPbrTileStuds = 8, -- studs per texture tile (a MeshPart has no usable UV in a raycast; the maps are projected triplanar). Attribute PbrTileStuds overrides it per part
	renderPbrTriplanarSharpness = 4, -- 1 = soft blend between the three projections .. 16 = hard edges
	renderPbrMip = true, -- pick a smaller copy of the map for far surfaces (less shimmer)
	renderPbrFlipGreen = false, -- true for DirectX style normal maps
	renderPbrUltra = false, -- v13.8: Cook-Torrance GGX sun highlight + whiteout TBN normal blend (one extra shadow ray per PBR hit)
	renderPbrAutoFallback = true, -- v13.8: realtime engines drop renderPbrUltra by themselves when the frame rate stays far below the target

	-- v13.8: denoiser tuning (SVGF / Light)
	renderDenoiseLumaSigma = 4, -- smaller = sharper but noisier, bigger = smoother (0.5..16)
	renderDenoiseDepthStrict = 1, -- bigger = less blur across depth edges (0.25..8)

	-- v9: Realtime engine
	renderEngine = "Classic", -- "Classic" | "Realtime"
	renderTargetFps = 30,
	renderAutoQuality = true,
	renderMoveBlock = 4,
	renderMoveFineSteps = false, -- auto quality may also use wide blocks (2x1, 4x2) between the square ones
	renderMoveInterlace = false, -- v14.7: while moving, each refresh traces only every other row (even rows, then odd rows)
	renderMotionBlend = 0.5,
	renderRTContinuous = false,

	renderRefraction = true, -- Snell refraction for transparent glass, water and ice

	-- v9: light and colour
	renderSunIntensity = 1,
	renderSunSoftness = 0.03,
	renderClockTime = -1, -- v14.7: time of day in hours (0 to 24) for the sun; -1 = use the game's own Lighting.ClockTime
	renderSunTint = false, -- v14.7: warm sunrise / sunset colours when the sun is low
	renderAmbient = 0.5,
	renderSkyHorizon = Color3.new(0.60, 0.75, 1.00),
	renderSkyZenith = Color3.new(0.18, 0.38, 0.85),
	renderNeonEmission = 4,
	renderReflectivity = 1,
	renderGlassTint = 0,
	renderShadows = true,
	renderReflections = true,
	renderTonemap = "Exp",
	renderSaturation = 1,
	renderContrast = 1,
	renderVignette = 0,
	renderFireflyClamp = 30,
	renderMaterialDetail = 0.6,
	renderMaterialScale = 1,
	renderSkybox = true,
	renderSkyboxBrightness = 1,
	renderSkyboxYaw = 0,
	renderParticles = true,
	renderParticleDensity = 1,

	-- v11
	renderDenoise = false,
	renderDenoiseMode = "SVGF",
	renderDenoiseIters = 3,
	renderDenoiseWorkers = 4,
	renderTemporal = true,
	renderTemporalAlpha = 0.1,
	renderUpscale = 1,
	renderSharpen = 0.2,
	renderBlueNoise = false,
	renderNeonNEE = false,
	renderNeonLights = 24,
	renderLights = true, -- v13.4: PointLight / SpotLight / SurfaceLight objects light the picture (when the Neon light sampling is on)
	renderLightStrength = 0.6, -- v13.4: multiplier for Light.Brightness (not calibrated against Roblox: adjust to taste)
	renderLightCount = 16, -- v13.4: most light objects used at once
	renderProbes = false,
	renderProbeSpacing = 6,
	renderProbeRange = 48,
	renderProbeRays = 2,
	renderProbeHysteresis = 0.95,
	renderProbeBudgetMs = 4,
	renderProbeWorkers = 2,
	renderFog = false,
	renderFogDensity = 0.01,
	renderFogBase = 0,
	renderFogFalloff = 0.03,
	renderFogColor = Color3.new(0.55, 0.6, 0.7),
	renderFogSunScatter = 1,
	renderFogAnisotropy = 0.5,
	renderFogSteps = 0,
	renderFogMaxDistance = 600,
	renderFogGlow = 1,

	-- v9: Still render
	stillSize = 1024,
	stillSamples = 256,
	stillBounces = 6,
	stillBudgetMs = 12,
	stillAperture = 0,
	stillFocus = 0,
	stillBloom = 0.15,
	stillBloomThreshold = 0.8,
	stillDenoise = 0.3,
	stillDenoiseMode = "Edge", -- final noise filter of RenderStill: "Edge" (3x3, fast) or "NLM" (non-local means, slow, much cleaner)
	stillNlmSearch = 3, -- NLM: search window radius in pixels (3 = 7x7 candidates)
	stillNlmPatch = 1, -- NLM: patch radius in pixels (1 = 3x3 patch)
	stillNlmH = 0.7, -- NLM: filter strength h in units of the noise level measured from the picture (small = sharper, big = smoother)
	stillShowCharacter = true,

	-- v9: settings window
	diagEnabled = false,
	diagSeed = 0,
	diagInjectWorkerError = false,

	-- v14: everything below is OFF by default (no cost when not used)
	RenderSettings = {
		Denoise = {
			Enabled = false,
			EngineMode = "SpatialBlur", -- "SpatialBlur" | "Bilateral"
			Strength = 1,
			NormalPower = 8,
			DepthSigma = 0.1, -- v14.1: Bilateral also compares depth (0 = off)
			SkipThreshold = 1,
		},
		SmoothShadows = {
			Enabled = false,
			Samples = 4,
			SunRadius = 0.05,
		},
		-- v14.3: player characters as their own screen layers (see Layers/ForegroundLayer.lua)
		ForegroundLayer = {
			Enabled = false,
			ShadowQuality = "Medium", -- "Low" | "Medium" | "High" | "Max"
			MaxDistance = 80, -- studs: farther characters stay in the normal trace
			MaxCharacters = 4, -- the nearest N characters use the layer
			CastShadow = true,
			Bounce = true, -- ground colour lights the character, the character tints the ground near its feet
			ShadowStrength = 0.55, -- 0..1 darkest the shadow gets
		},
	},
}

-- The live settings. Starts as a copy so DEFAULTS is never modified.
-- v14: a copy of DEFAULTS in which the nested RenderSettings table is also copied (so nobody can change the defaults
-- through the live table).
local function cloneRenderSettings(rs: Types.RenderSettings): Types.RenderSettings
	return {
		Denoise = table.clone(rs.Denoise),
		SmoothShadows = table.clone(rs.SmoothShadows),
		ForegroundLayer = table.clone(rs.ForegroundLayer), -- v14.3
	}
end

local function cloneDefaults(): Types.Config
	local copy = table.clone(DEFAULTS)
	copy.RenderSettings = cloneRenderSettings(DEFAULTS.RenderSettings)
	return copy
end

local current: Types.Config = cloneDefaults()

-- Expected Luau type of each setting (as returned by typeof()).
local EXPECTED_TYPE: { [string]: string } = {
	maxRange = "number",
	maxIterations = "number",
	maxDistance = "number",
	maxPenetrations = "number",
	rule = "function",
	color = "Color3",
	penetratedColor = "Color3",
	thickness = "number",
	duration = "number",
	material = "EnumItem",
	folderName = "string",
	maxPool = "number",
	epsilon = "number",
	overshoot = "number",
	cornerInset = "number",
	renderMode = "string",
	renderSize = "number",
	renderBounces = "number",
	renderMaxSamples = "number",
	renderBudgetMs = "number",
	renderDistance = "number",
	renderExposure = "number",
	renderShowInfo = "boolean",
	renderWorkers = "number",
	renderTextures = "boolean",
	renderTextureSize = "number",
	renderTextureAuto = "boolean",
	renderPbr = "boolean",
	renderPbrTextureSize = "number",
	renderPbrNormalStrength = "number",
	renderPbrRoughnessScale = "number",
	renderPbrTileStuds = "number",
	renderPbrTriplanarSharpness = "number",
	renderPbrMip = "boolean",
	renderPbrFlipGreen = "boolean",
	renderPbrUltra = "boolean",
	renderPbrAutoFallback = "boolean",
	renderDenoiseLumaSigma = "number",
	renderDenoiseDepthStrict = "number",
	renderTextureRefresh = "number",
	renderIdleRefresh = "number",
	renderEngine = "string",
	renderRefraction = "boolean",
	renderTargetFps = "number",
	renderAutoQuality = "boolean",
	renderMoveBlock = "number",
	renderMoveFineSteps = "boolean",
	renderMoveInterlace = "boolean",
	renderMotionBlend = "number",
	renderRTContinuous = "boolean",
	renderSunIntensity = "number",
	renderSunSoftness = "number",
	renderClockTime = "number",
	renderSunTint = "boolean",
	renderAmbient = "number",
	renderSkyHorizon = "Color3",
	renderSkyZenith = "Color3",
	renderNeonEmission = "number",
	renderReflectivity = "number",
	renderGlassTint = "number",
	renderShadows = "boolean",
	renderReflections = "boolean",
	renderTonemap = "string",
	renderSaturation = "number",
	renderContrast = "number",
	renderVignette = "number",
	renderFireflyClamp = "number",
	renderMaterialDetail = "number",
	renderMaterialScale = "number",
	renderSkybox = "boolean",
	renderSkyboxBrightness = "number",
	renderSkyboxYaw = "number",
	renderParticles = "boolean",
	renderParticleDensity = "number",
	renderDenoise = "boolean",
	renderDenoiseMode = "string",
	renderDenoiseIters = "number",
	renderDenoiseWorkers = "number",
	renderTemporal = "boolean",
	renderTemporalAlpha = "number",
	renderUpscale = "number",
	renderSharpen = "number",
	renderBlueNoise = "boolean",
	renderNeonNEE = "boolean",
	renderNeonLights = "number",
	renderLights = "boolean",
	renderLightStrength = "number",
	renderLightCount = "number",
	renderProbes = "boolean",
	renderProbeSpacing = "number",
	renderProbeRange = "number",
	renderProbeRays = "number",
	renderProbeHysteresis = "number",
	renderProbeBudgetMs = "number",
	renderProbeWorkers = "number",
	renderFog = "boolean",
	renderFogDensity = "number",
	renderFogBase = "number",
	renderFogFalloff = "number",
	renderFogColor = "Color3",
	renderFogSunScatter = "number",
	renderFogAnisotropy = "number",
	renderFogSteps = "number",
	renderFogMaxDistance = "number",
	renderFogGlow = "number",
	stillSize = "number",
	stillSamples = "number",
	stillBounces = "number",
	stillBudgetMs = "number",
	stillAperture = "number",
	stillFocus = "number",
	stillBloom = "number",
	stillBloomThreshold = "number",
	stillDenoise = "number",
	stillDenoiseMode = "string",
	stillNlmSearch = "number",
	stillNlmPatch = "number",
	stillNlmH = "number",
	stillShowCharacter = "boolean",
	diagEnabled = "boolean",
	diagSeed = "number",
	diagInjectWorkerError = "boolean",
	RenderSettings = "table", -- v14: nested { Denoise = {...}, SmoothShadows = {...}, ForegroundLayer = {...} }, checked by checkRenderSettings
}

-- Allowed numeric range of each number setting (inclusive). `max` is optional.
local RANGE: { [string]: { min: number, max: number? } } = {
	maxRange = { min = 1 },
	maxIterations = { min = 1 },
	maxDistance = { min = 0 },
	maxPenetrations = { min = 0 },
	thickness = { min = 0.001 },
	duration = { min = 0 },
	maxPool = { min = 0 },
	epsilon = { min = 0.000001 },
	overshoot = { min = 0 },
	cornerInset = { min = 0.01, max = 0.5 }, -- 0.5 = exactly the corner of the part
	renderSize = { min = 16 }, -- no upper limit here; the Renderer caps the picture at 1024 (EditableImage limit)
	renderBounces = { min = 0, max = 16 },
	renderMaxSamples = { min = 1 },
	renderBudgetMs = { min = 0.5, max = 60 },
	renderDistance = { min = 10 },
	renderExposure = { min = 0.01, max = 20 },
	renderWorkers = { min = 1, max = 64 }, -- parallel Actors; 4..16 is the useful range
	renderTextureSize = { min = 8, max = 1024 }, -- v8
	renderTextureRefresh = { min = 0.5, max = 60 }, -- v13.3
	renderPbrTextureSize = { min = 32, max = 1024 }, -- v13.8 (1024 = the EditableImage limit)
	renderPbrNormalStrength = { min = 0, max = 4 },
	renderPbrRoughnessScale = { min = 0, max = 3 },
	renderPbrTileStuds = { min = 0.25, max = 512 },
	renderPbrTriplanarSharpness = { min = 1, max = 16 },
	renderDenoiseLumaSigma = { min = 0.5, max = 16 },
	renderDenoiseDepthStrict = { min = 0.25, max = 8 },
	renderIdleRefresh = { min = 0, max = 30 }, -- v13
	renderTargetFps = { min = 1, max = 240 },
	renderMoveBlock = { min = 1, max = 4 }, -- 1, 2 or 4 are used (3 counts as 2)
	renderMotionBlend = { min = 0.01, max = 1 },
	renderSunIntensity = { min = 0, max = 50 },
	renderSunSoftness = { min = 0, max = 1 },
	renderClockTime = { min = -1, max = 24 },
	renderAmbient = { min = 0, max = 10 },
	renderNeonEmission = { min = 0, max = 100 },
	renderReflectivity = { min = 0, max = 10 },
	renderGlassTint = { min = 0, max = 1 },
	renderSaturation = { min = 0, max = 4 },
	renderContrast = { min = 0.25, max = 3 },
	renderVignette = { min = 0, max = 1 },
	renderFireflyClamp = { min = 1, max = 10000 },
	renderMaterialDetail = { min = 0, max = 1 },
	renderMaterialScale = { min = 0.1, max = 20 },
	renderSkyboxBrightness = { min = 0, max = 10 },
	renderSkyboxYaw = { min = -360, max = 360 },
	renderParticleDensity = { min = 0, max = 5 },
	renderDenoiseIters = { min = 1, max = 6 },
	renderDenoiseWorkers = { min = 1, max = 32 },
	renderTemporalAlpha = { min = 0.02, max = 1 },
	renderUpscale = { min = 1, max = 4 },
	renderSharpen = { min = 0, max = 1 },
	renderNeonLights = { min = 1, max = 256 },
	renderLightStrength = { min = 0, max = 20 }, -- v13.4
	renderLightCount = { min = 0, max = 128 }, -- v13.4
	renderProbeSpacing = { min = 1, max = 64 },
	renderProbeRange = { min = 8, max = 512 },
	renderProbeRays = { min = 1, max = 64 },
	renderProbeHysteresis = { min = 0.5, max = 0.995 },
	renderProbeBudgetMs = { min = 0.5, max = 60 },
	renderProbeWorkers = { min = 1, max = 16 },
	renderFogDensity = { min = 0, max = 1 },
	renderFogBase = { min = -100000, max = 100000 },
	renderFogFalloff = { min = 0, max = 1 },
	renderFogSunScatter = { min = 0, max = 10 },
	renderFogAnisotropy = { min = -0.9, max = 0.9 },
	renderFogSteps = { min = 0, max = 64 },
	renderFogMaxDistance = { min = 10, max = 20000 },
	renderFogGlow = { min = 0, max = 20 },
	stillSize = { min = 16 }, -- no upper limit here; the Renderer caps the picture at 1024
	stillSamples = { min = 1 },
	stillBounces = { min = 0, max = 32 },
	stillBudgetMs = { min = 0.5, max = 60 },
	stillAperture = { min = 0, max = 20 },
	stillFocus = { min = 0 },
	stillBloom = { min = 0, max = 5 },
	stillBloomThreshold = { min = 0, max = 100 },
	stillDenoise = { min = 0, max = 1 },
	stillNlmSearch = { min = 1, max = 8 },
	stillNlmPatch = { min = 1, max = 3 },
	stillNlmH = { min = 0.1, max = 3 },
	diagSeed = { min = 0, max = 2147483647 },
}

-- The only values renderMode accepts (a set, for fast lookup).
local RENDER_MODES: { [string]: boolean } = {
	Default = true,
	RayTracing = true,
	PathTracing = true,
}

-- v9: the other two choice settings.
local RENDER_ENGINES: { [string]: boolean } = {
	Classic = true,
	Realtime = true,
}
local TONEMAPS: { [string]: boolean } = {
	Exp = true,
	ACES = true,
	Reinhard = true,
}

-- v14: the allowed fields of RenderSettings: group -> field -> { type, min, max }.
local RS_SCHEMA: { [string]: { [string]: { t: string, min: number?, max: number? } } } = {
	Denoise = {
		Enabled = { t = "boolean" },
		EngineMode = { t = "string" },
		Strength = { t = "number", min = 0, max = 1 },
		NormalPower = { t = "number", min = 1, max = 64 },
		DepthSigma = { t = "number", min = 0, max = 1 },
		SkipThreshold = { t = "number", min = 0, max = 32 },
	},
	SmoothShadows = {
		Enabled = { t = "boolean" },
		Samples = { t = "number", min = 1, max = 64 },
		SunRadius = { t = "number", min = 0, max = 0.5 },
	},
	ForegroundLayer = { -- v14.3
		Enabled = { t = "boolean" },
		ShadowQuality = { t = "string" },
		MaxDistance = { t = "number", min = 5, max = 2000 },
		MaxCharacters = { t = "number", min = 1, max = 16 },
		CastShadow = { t = "boolean" },
		Bounce = { t = "boolean" },
		ShadowStrength = { t = "number", min = 0, max = 1 },
	},
}
local FOREGROUND_QUALITY: { [string]: boolean } = { Low = true, Medium = true, High = true, Max = true }
local DENOISE_ENGINES: { [string]: boolean } = { SpatialBlur = true, Bilateral = true }

-- Returns nil when the value is fine, otherwise the text of the problem (the caller raises it, so the error
-- points at the SetConfig call).
local function checkRenderSettings(value: any): string?
	for group, fields in value do
		local schema = RS_SCHEMA[group]
		if not schema then
			return ("unknown group 'RenderSettings.%s' (use Denoise, SmoothShadows or ForegroundLayer)"):format(tostring(group))
		end
		if typeof(fields) ~= "table" then
			return ("'RenderSettings.%s' must be a table, got %s"):format(group, typeof(fields))
		end
		for name, v in fields do
			local rule = schema[name]
			if not rule then
				return ("unknown setting 'RenderSettings.%s.%s'"):format(group, tostring(name))
			end
			if typeof(v) ~= rule.t then
				return ("'RenderSettings.%s.%s' must be a %s, got %s"):format(group, name, rule.t, typeof(v))
			end
			if rule.t == "number" then
				if v ~= v then
					return ("'RenderSettings.%s.%s' must not be NaN"):format(group, name)
				end
				if v < (rule.min :: number) or v > (rule.max :: number) then
					return ("'RenderSettings.%s.%s' must be between %s and %s, got %s"):format(group, name, tostring(rule.min), tostring(rule.max), tostring(v))
				end
			end
			if group == "ForegroundLayer" and name == "ShadowQuality" and not FOREGROUND_QUALITY[v] then
				return ('\'RenderSettings.ForegroundLayer.ShadowQuality\' must be "Low", "Medium", "High" or "Max", got %s'):format(tostring(v))
			end
			if group == "Denoise" and name == "EngineMode" and not DENOISE_ENGINES[v] then
				return ('\'RenderSettings.Denoise.EngineMode\' must be "SpatialBlur" or "Bilateral", got %s'):format(tostring(v))
			end
		end
	end
	return nil
end

-- A NEW RenderSettings table = the current one with `changes` laid over it (the old table is never edited, so
-- snapshots that other modules took with table.clone stay as they were).
local function mergeRenderSettings(base: Types.RenderSettings, changes: any): Types.RenderSettings
	local merged: any = cloneRenderSettings(base)
	for group, fields in changes do
		for name, v in fields do
			merged[group][name] = v
		end
	end
	return merged
end

-- Throws a readable error. Level 4 points at the code that called SetConfig.
local function fail(message: string, ...: any)
	error(("RayPartTracer config: " .. message):format(...), 4)
end

-- Checks ONE key/value pair. Throws if anything is wrong.
local function validate(key: any, value: any)
	local expected = EXPECTED_TYPE[key]
	if not expected then
		fail("unknown setting '%s'", tostring(key))
	end
	if typeof(value) ~= expected then
		fail("'%s' must be a %s, got %s", key, expected, typeof(value))
	end
	if key == "RenderSettings" then
		local problem = checkRenderSettings(value)
		if problem then
			fail("%s", problem)
		end
	end
	if key == "material" and value.EnumType ~= Enum.Material then
		fail("'material' must be an Enum.Material")
	end
	-- A string, but only one of the three known render modes.
	if key == "renderMode" and not RENDER_MODES[value] then
		fail('\'renderMode\' must be "Default", "RayTracing" or "PathTracing", got %s', tostring(value))
	end
	if key == "renderEngine" and not RENDER_ENGINES[value] then
		fail('\'renderEngine\' must be "Classic" or "Realtime", got %s', tostring(value))
	end
	if key == "renderDenoiseMode" and value ~= "SVGF" and value ~= "Light" and value ~= "Temporal" and value ~= "Accumulate" then
		fail('\'renderDenoiseMode\' must be "SVGF", "Light", "Temporal" or "Accumulate", got %s', tostring(value))
	end
	if key == "stillDenoiseMode" and value ~= "Edge" and value ~= "NLM" then
		fail('\'stillDenoiseMode\' must be "Edge" or "NLM", got %s', tostring(value))
	end
	if key == "renderTonemap" and not TONEMAPS[value] then
		fail('\'renderTonemap\' must be "Exp", "ACES" or "Reinhard", got %s', tostring(value))
	end
	if expected == "number" then
		-- NaN is the only number that is not equal to itself.
		if value ~= value then
			fail("'%s' must not be NaN", key)
		end
		local range = RANGE[key]
		if range and (value < range.min or (range.max ~= nil and value > range.max)) then
			if range.max then
				fail("'%s' must be between %s and %s, got %s", key, range.min, range.max, value)
			else
				fail("'%s' must be at least %s, got %s", key, range.min, value)
			end
		end
	end
end

-- Change one or more settings. Unlisted settings keep their current value.
--   RayPartTracer.SetConfig({ maxPenetrations = 3, thickness = 0.1 })
-- Validates everything first; if any value is bad nothing is changed.
function Config.Set(changes: Types.ConfigChanges)
	local entries = changes :: any
	if typeof(entries) ~= "table" then
		error(("RayPartTracer config: SetConfig expects a table such as { thickness = 0.1 }, got %s"):format(typeof(entries)), 2)
	end
	for key, value in entries do
		validate(key, value)
	end
	for key, value in entries do
		if key == "RenderSettings" then
			current.RenderSettings = mergeRenderSettings(current.RenderSettings, value) -- v14: merge, never replace
		else
			(current :: any)[key] = value
		end
	end
end

-- Returns a COPY of the current settings. Editing the copy changes nothing;
-- use Set to change settings.
function Config.Get(): Types.Config
	local copy = table.clone(current)
	copy.RenderSettings = cloneRenderSettings(current.RenderSettings) -- v14: the nested table is copied too
	return copy
end

-- Restore defaults.
--   Reset()             -> everything back to built-in defaults
--   Reset("thickness")  -> only that one setting
-- This is also the way to clear an optional setting such as `rule`, because
-- Set cannot assign nil.
function Config.Reset(key: string?)
	if key == nil then
		current = cloneDefaults()
		return
	end
	if not EXPECTED_TYPE[key] then
		-- Level 3 (not 4): this error is raised one call level closer to the caller than the ones from validate.
		error(("RayPartTracer config: unknown setting '%s'"):format(key), 3)
	end
	if key == "RenderSettings" then
		current.RenderSettings = cloneRenderSettings(DEFAULTS.RenderSettings)
		return
	end
	(current :: any)[key] = (DEFAULTS :: any)[key]
end

-- INTERNAL: the live table, no copy. Other modules in this library call it on
-- every operation (cheap). Do not modify the result.
function Config.Read(): Types.Config
	return current
end

return Config
