--!strict
-- TYPES ONLY
-- ----------
-- No logic here. Every other module requires this file, so putting the types in
-- one place avoids circular requires (A requires B requires A), which Roblox
-- does not allow.

-- A PenetrationRule decides whether the ray may pass through something it hit.
--   Input : the RaycastResult of the hit.
--   Output: the Instance to pass through, or nil if the hit is solid.
-- IMPORTANT: the returned Instance must be the hit part itself or one of its
-- ancestors (for example the Model it belongs to). Returning a Model lets the
-- ray pass through the whole Model and count it as ONE penetration.
export type PenetrationRule = (result: RaycastResult) -> Instance?

-- Per-call options for Tracer.Trace. Every field is optional.
-- Anything you leave out falls back to the global Config (see Config.lua).
export type TraceOptions = {
	-- Max length of the ray in studs.
	-- Fallback: Config.maxDistance, then direction.Magnitude. Capped by Config.maxRange.
	maxDistance: number?,

	-- Max number of objects the ray may pass through.
	-- Fallback: Config.maxPenetrations, then unlimited if a rule exists, else 0.
	maxPenetrations: number?,

	-- Decides what can be penetrated. Fallback: Config.rule. No rule = nothing is penetrated.
	rule: PenetrationRule?,

	-- Your own filter settings (Include/Exclude, collision group, etc.).
	-- It is COPIED, never modified.
	raycastParams: RaycastParams?,
}

-- One straight piece of the ray's path.
export type Segment = {
	origin: Vector3, -- where this piece starts
	finish: Vector3, -- where it ends (hit position, or the max-distance point)
	hit: RaycastResult?, -- what the ray hit at `finish` (nil = hit nothing)
	penetrated: Instance?, -- set if the ray passed THROUGH the hit and continued
}

-- Everything you get back from a trace.
export type TraceResult = {
	segments: { Segment }, -- the whole path in order
	finalHit: RaycastResult?, -- the hit that STOPPED the ray (nil = it never stopped)
	totalDistance: number, -- combined length of all segments
	penetrated: { Instance }, -- every object passed through, in order
}

-- Per-call options for Visualizer.Draw. Missing fields fall back to Config.
export type VisualOptions = {
	color: Color3?,
	penetratedColor: Color3?,
	thickness: number?,
	duration: number?,
	material: Enum.Material?,
}

-- Options for the line-of-sight queries.
export type CanSeeOptions = {
	raycastParams: RaycastParams?, -- filter used for the check
	sampleCorners: boolean?, -- CanSeePart only: also test 8 points inside the part
}

-- Which renderer draws the screen (client only, see Renderer/init.lua):
--   "Default"     Roblox's own render engine (nothing extra runs)
--   "RayTracing"  software ray tracer
--   "PathTracing" software path tracer
export type RenderMode = "Default" | "RayTracing" | "PathTracing"

-- Render engine used by RayTracing / PathTracing.
export type RenderEngine = "Classic" | "Realtime"

-- v9: how the final brightness is squeezed into 0..1.
export type Tonemap = "Exp" | "ACES" | "Reinhard"
export type DenoiseMode = "SVGF" | "Light" | "Temporal" | "Accumulate"

-- RenderStill's final noise filter: "Edge" = the original 3x3 edge-preserving filter, "NLM" = non-local means.
export type StillDenoiseMode = "Edge" | "NLM"

-- v14: nested settings. Both groups are OFF by default.
--   SetConfig({ RenderSettings = { Denoise = { Enabled = true, EngineMode = "Bilateral" } } })
-- Only the fields you list change; the rest keep their value.
export type DenoiseEngine = "SpatialBlur" | "Bilateral"
export type DenoiseSettings = {
	Enabled: boolean, -- false = the pixel buffer goes to the picture untouched (no copy, no work)
	EngineMode: DenoiseEngine, -- "SpatialBlur" = 3x3 box blur; "Bilateral" = 3x3 blur weighted by the surface normal
	Strength: number, -- 0..1 how much of the blur is mixed in (1 = full blur)
	NormalPower: number, -- 1..64 Bilateral: weight = max(0, dot(n1, n2)) ^ power (bigger = sharper object edges)
	DepthSigma: number, -- 0..1 Bilateral (v14.1): weight *= exp(-(relative depth difference / sigma)^2); 0 = depth is not used
	SkipThreshold: number, -- 0..32 colour levels: a 3x3 area that varies less than this is left alone (early-out)
}
export type SmoothShadowSettings = {
	Enabled: boolean, -- false = the old single sun shadow ray (with renderSunSoftness)
	Samples: number, -- 1..64 shadow rays over the sun disc per sun shadow
	SunRadius: number, -- 0..0.5 radius of the sun disc as a tangent (bigger = wider penumbra)
}
export type ForegroundQuality = "Low" | "Medium" | "High" | "Max"
export type ForegroundLayerSettings = { -- v14.3
	Enabled: boolean, -- false = characters are traced like any other part (no cost)
	ShadowQuality: ForegroundQuality, -- Low 1 capsule blob | Medium 6 capsules | High 15 capsules | Max real rays on the body parts
	MaxDistance: number, -- 5..2000 studs; farther characters stay in the normal trace
	MaxCharacters: number, -- 1..16 the nearest characters that use the layer
	CastShadow: boolean, -- the character's shadow on the ground
	Bounce: boolean, -- ground colour lights the character, the character tints the ground near its feet
	ShadowStrength: number, -- 0..1 darkest the shadow gets
}
export type RenderSettings = {
	Denoise: DenoiseSettings,
	SmoothShadows: SmoothShadowSettings,
	ForegroundLayer: ForegroundLayerSettings,
}
export type DenoiseChanges = {
	Enabled: boolean?,
	EngineMode: DenoiseEngine?,
	Strength: number?,
	NormalPower: number?,
	DepthSigma: number?,
	SkipThreshold: number?,
}
export type SmoothShadowChanges = {
	Enabled: boolean?,
	Samples: number?,
	SunRadius: number?,
}
export type ForegroundLayerChanges = {
	Enabled: boolean?,
	ShadowQuality: ForegroundQuality?,
	MaxDistance: number?,
	MaxCharacters: number?,
	CastShadow: boolean?,
	Bounce: boolean?,
	ShadowStrength: number?,
}
export type RenderSettingsChanges = {
	Denoise: DenoiseChanges?,
	SmoothShadows: SmoothShadowChanges?,
	ForegroundLayer: ForegroundLayerChanges?,
}

-- The FULL set of global settings (always has a value for the required fields).
-- Read with GetConfig, change with SetConfig, see Config.lua for details.
export type Config = {
	-- Tracer
	maxRange: number, -- hard cap on ray length (studs)
	maxIterations: number, -- hard cap on loop passes (safety against bad rules)
	maxDistance: number?, -- default ray length when a call gives none
	maxPenetrations: number?, -- default penetration limit when a call gives none
	rule: PenetrationRule?, -- default rule when a call gives none

	-- Visualizer
	color: Color3,
	penetratedColor: Color3,
	thickness: number,
	duration: number,
	material: Enum.Material,
	folderName: string, -- Workspace folder that holds the beams
	maxPool: number, -- how many spare beam parts to keep for reuse

	-- Queries
	epsilon: number, -- distances below this count as "same spot"
	overshoot: number, -- extra ray length past a target to avoid edge misses
	cornerInset: number, -- 0.01..0.5, distance of the corner sample points from the centre as a fraction of the part size (0.5 = exactly the corner)

	-- Renderer
	renderMode: RenderMode, -- which renderer draws the screen
	renderSize: number, -- pixels along the longer side of the picture (the other side follows the window); at most 1024 is used
	renderBounces: number, -- ray tracing: reflection depth; path tracing: max bounces
	renderMaxSamples: number, -- path tracing: stop after this many samples per pixel
	renderBudgetMs: number, -- max milliseconds of render work per frame AND PER WORKER
	renderDistance: number, -- max length of every render ray (studs)
	renderExposure: number, -- brightness of the final picture
	renderShowInfo: boolean, -- show the small status text in the corner
	renderWorkers: number, -- how many parallel render threads (Actors) share the picture
	renderTextures: boolean, -- v8: draw Decal / Texture / SurfaceAppearance / mesh textures
	renderPbr: boolean, -- v13.8: PBR maps of SurfaceAppearance (needs renderTextures)
	renderPbrTextureSize: number, -- 32..1024
	renderPbrNormalStrength: number, -- 0..4
	renderPbrRoughnessScale: number, -- 0..3
	renderPbrTileStuds: number, -- studs per tile (triplanar projection)
	renderPbrTriplanarSharpness: number, -- 1..16
	renderPbrMip: boolean,
	renderPbrFlipGreen: boolean,
	renderPbrUltra: boolean, -- v13.8: Cook-Torrance GGX + whiteout TBN
	renderPbrAutoFallback: boolean, -- v13.8: drop Ultra PBR when the frame rate collapses (realtime engines)
	renderDenoiseLumaSigma: number, -- v13.8: 0.5..16 (smaller = sharper)
	renderDenoiseDepthStrict: number, -- v13.8: 0.25..8
	renderTextureSize: number, -- v8: longer side in pixels of the texture copies the workers keep (8..1024)
	renderTextureAuto: boolean, -- v13.3: true = the engine chooses the pause between texture scans; false = renderTextureRefresh is used
	renderTextureRefresh: number, -- v13.3: seconds between texture scans when renderTextureAuto is off
	renderIdleRefresh: number, -- v13: Classic ray tracing: seconds to wait before drawing the next picture while the camera stands still (0 = draw again at once, like v12)

	-- v9: Realtime engine
	renderEngine: RenderEngine, -- "Classic" or "Realtime"
	renderRefraction: boolean, -- Snell refraction for transparent glass, water and ice
	renderTargetFps: number, -- Realtime: wanted refresh rate of the whole picture while the camera moves (auto quality aims for it)
	renderAutoQuality: boolean, -- Realtime: choose the block size while moving automatically
	renderMoveBlock: number, -- Realtime: biggest block (1, 2 or 4 pixels) used while the camera moves
	renderMoveFineSteps: boolean, -- Realtime: auto quality also uses wide blocks (2x1, 4x2): each step costs half instead of a quarter
	renderMoveInterlace: boolean, -- Realtime: while moving, each refresh traces only every other row; the other rows keep the last refresh
	renderMotionBlend: number, -- Realtime path tracing: how much of the new sample replaces the old picture while moving (0.01..1)
	renderRTContinuous: boolean, -- Realtime: never stop refreshing (for moving scenes); path tracing keeps a short memory

	-- v9: light and colour (all modes)
	renderSunIntensity: number, -- multiplies the sun brightness
	renderSunSoftness: number, -- path tracing: soft shadow size (0 = hard)
	renderClockTime: number, -- time of day in hours (0 to 24) for the sun; -1 = use the game's own Lighting.ClockTime
	renderSunTint: boolean, -- warm sunrise / sunset colours when the sun is low
	renderAmbient: number, -- ray tracing: strength of the sky light
	renderSkyHorizon: Color3, -- sky colour at the horizon (linear light)
	renderSkyZenith: Color3, -- sky colour straight up (linear light)
	renderNeonEmission: number, -- brightness of Neon parts
	renderReflectivity: number, -- multiplies every reflectivity
	renderGlassTint: number, -- 0..1 how much transparent parts colour the light behind them
	renderShadows: boolean,
	renderReflections: boolean,
	renderTonemap: Tonemap,
	renderSaturation: number,
	renderContrast: number,
	renderVignette: number, -- 0..1 dark corners
	renderFireflyClamp: number, -- path tracing: largest value one sample may add (kills white dots)
	renderMaterialDetail: number, -- 0..1 pattern detail made from the Material (brick, wood, grass...) on surfaces without a readable texture
	renderMaterialScale: number, -- size of those patterns (2 = twice as big)
	renderSkybox: boolean, -- draw the Sky object's six images (only if all six can be read), else the gradient sky
	renderSkyboxBrightness: number, -- multiplies the skybox brightness (also the light it gives)
	renderSkyboxYaw: number, -- turns the skybox around the vertical axis (degrees)
	renderParticles: boolean, -- draw ParticleEmitters, Fire and Smoke as soft clouds
	renderParticleDensity: number, -- multiplies how thick those clouds are

	-- v11
	renderDenoise: boolean, -- v11: realtime path tracing: G-buffer + temporal reprojection + a-trous denoiser (runs in extra Actors)
	renderDenoiseMode: DenoiseMode, -- v11.1: SVGF (best quality, heaviest) / Light (1 cross filter pass) / Temporal (history only)
	renderDenoiseIters: number, -- v11: a-trous passes (3x3 taps, step 1,2,4..)
	renderDenoiseWorkers: number, -- v11: Actors that denoise / upscale / tone-map (each owns a stripe of the picture)
	renderTemporal: boolean, -- v11: reproject the previous frame (needs renderDenoise)
	renderTemporalAlpha: number, -- v11: smallest weight of the newest frame in the temporal history
	renderUpscale: number, -- v11: output is renderSize * this (edge aware upscale; needs renderDenoise)
	renderSharpen: number, -- v11: sharpen after upscaling
	renderBlueNoise: boolean, -- v11: blue noise + golden ratio sampling instead of white noise
	renderNeonNEE: boolean, -- v11: next event estimation (shadow rays) towards Neon parts
	renderNeonLights: number, -- v11: most Neon parts used as lights
	renderLights: boolean, -- v13.4: PointLight / SpotLight / SurfaceLight objects light the picture (needs the Neon light sampling, NEE)
	renderLightStrength: number, -- v13.4: multiplier for their Brightness
	renderLightCount: number, -- v13.4: most light objects used at once (the brightest / nearest)
	renderProbes: boolean, -- v11: irradiance probe grid (cheap bounced light)
	renderProbeSpacing: number, -- v11: studs between probes
	renderProbeRange: number, -- v11: half size of the probe grid around the camera (studs)
	renderProbeRays: number, -- v11: rays per probe per update
	renderProbeHysteresis: number, -- v11: how much of the old probe value is kept (higher = smoother, slower)
	renderProbeBudgetMs: number, -- v11: ms per frame per probe Actor
	renderProbeWorkers: number, -- v11: Actors that update probes
	renderFog: boolean, -- v11: height fog with sun scattering
	renderFogDensity: number, -- v11: fog thickness at the base height (per stud)
	renderFogBase: number, -- v11: world height where the fog has full density
	renderFogFalloff: number, -- v11: how fast fog thins out above the base height (per stud)
	renderFogColor: Color3, -- v11: fog colour
	renderFogSunScatter: number, -- v11: strength of the sun light scattered by the fog
	renderFogAnisotropy: number, -- v11: forward scattering (Henyey-Greenstein g)
	renderFogSteps: number, -- v11: 0 = analytic fog; >0 = marched with sun shadows and Neon glow (low resolution)
	renderFogMaxDistance: number, -- v11: fog is integrated at most this far
	renderFogGlow: number, -- v11: Neon glow inside marched fog

	-- v9: Still render (frozen camera, best quality)
	stillSize: number, -- pixels on the longer side
	stillSamples: number, -- samples per pixel
	stillBounces: number, -- light bounces
	stillBudgetMs: number, -- ms of work per frame and per worker while a still renders
	stillAperture: number, -- depth of field: lens radius in studs (0 = everything sharp)
	stillFocus: number, -- focus distance in studs (0 = focus on what is in the middle of the picture)
	stillBloom: number, -- glow around bright spots (0 = off)
	stillBloomThreshold: number, -- brightness above which things glow
	stillDenoise: number, -- 0..1 strength of the final noise filter (how much of the filtered picture is mixed in)
	stillDenoiseMode: StillDenoiseMode, -- "Edge" (fast 3x3) or "NLM" (non-local means, slow, cleaner)
	stillNlmSearch: number, -- NLM search window radius in pixels (1..8)
	stillNlmPatch: number, -- NLM patch radius in pixels (1..3)
	stillNlmH: number, -- NLM filter strength h (0.1..3) in units of the measured noise level; small = sharper, big = smoother
	stillShowCharacter: boolean, -- draw the player's own avatar in the still

	diagEnabled: boolean,
	diagSeed: number,
	diagInjectWorkerError: boolean,

	RenderSettings: RenderSettings, -- v14: Denoise + SmoothShadows (both default off)
}

-- What you pass to SetConfig: any subset of the settings above.
export type ConfigChanges = {
	maxRange: number?,
	maxIterations: number?,
	maxDistance: number?,
	maxPenetrations: number?,
	rule: PenetrationRule?,
	color: Color3?,
	penetratedColor: Color3?,
	thickness: number?,
	duration: number?,
	material: Enum.Material?,
	folderName: string?,
	maxPool: number?,
	epsilon: number?,
	overshoot: number?,
	cornerInset: number?,
	renderMode: RenderMode?,
	renderSize: number?,
	renderBounces: number?,
	renderMaxSamples: number?,
	renderBudgetMs: number?,
	renderDistance: number?,
	renderExposure: number?,
	renderShowInfo: boolean?,
	renderWorkers: number?,
	renderTextures: boolean?,
	renderPbr: boolean?, -- v13.8: PBR maps of SurfaceAppearance (needs renderTextures)
	renderPbrTextureSize: number?, -- 32..1024
	renderPbrNormalStrength: number?, -- 0..4
	renderPbrRoughnessScale: number?, -- 0..3
	renderPbrTileStuds: number?, -- studs per tile (triplanar projection)
	renderPbrTriplanarSharpness: number?, -- 1..16
	renderPbrMip: boolean?,
	renderPbrFlipGreen: boolean?,
	renderPbrUltra: boolean?,
	renderPbrAutoFallback: boolean?,
	renderDenoiseLumaSigma: number?, -- v13.8: 0.5..16 (smaller = sharper)
	renderDenoiseDepthStrict: number?, -- v13.8: 0.25..8
	renderTextureSize: number?,
	renderTextureAuto: boolean?,
	renderTextureRefresh: number?,
	renderIdleRefresh: number?,
	renderEngine: RenderEngine?,
	renderRefraction: boolean?,
	renderTargetFps: number?,
	renderAutoQuality: boolean?,
	renderMoveBlock: number?,
	renderMoveFineSteps: boolean?,
	renderMoveInterlace: boolean?,
	renderMotionBlend: number?,
	renderRTContinuous: boolean?,
	renderSunIntensity: number?,
	renderSunSoftness: number?,
	renderClockTime: number?,
	renderSunTint: boolean?,
	renderAmbient: number?,
	renderSkyHorizon: Color3?,
	renderSkyZenith: Color3?,
	renderNeonEmission: number?,
	renderReflectivity: number?,
	renderGlassTint: number?,
	renderShadows: boolean?,
	renderReflections: boolean?,
	renderTonemap: Tonemap?,
	renderSaturation: number?,
	renderContrast: number?,
	renderVignette: number?,
	renderFireflyClamp: number?,
	renderMaterialDetail: number?,
	renderMaterialScale: number?,
	renderSkybox: boolean?,
	renderSkyboxBrightness: number?,
	renderSkyboxYaw: number?,
	renderParticles: boolean?,
	renderParticleDensity: number?,
	renderDenoise: boolean?,
	renderDenoiseMode: DenoiseMode?,
	renderDenoiseIters: number?,
	renderDenoiseWorkers: number?,
	renderTemporal: boolean?,
	renderTemporalAlpha: number?,
	renderUpscale: number?,
	renderSharpen: number?,
	renderBlueNoise: boolean?,
	renderNeonNEE: boolean?,
	renderNeonLights: number?,
	renderLights: boolean?,
	renderLightStrength: number?,
	renderLightCount: number?,
	renderProbes: boolean?,
	renderProbeSpacing: number?,
	renderProbeRange: number?,
	renderProbeRays: number?,
	renderProbeHysteresis: number?,
	renderProbeBudgetMs: number?,
	renderProbeWorkers: number?,
	renderFog: boolean?,
	renderFogDensity: number?,
	renderFogBase: number?,
	renderFogFalloff: number?,
	renderFogColor: Color3?,
	renderFogSunScatter: number?,
	renderFogAnisotropy: number?,
	renderFogSteps: number?,
	renderFogMaxDistance: number?,
	renderFogGlow: number?,
	stillSize: number?,
	stillSamples: number?,
	stillBounces: number?,
	stillBudgetMs: number?,
	stillAperture: number?,
	stillFocus: number?,
	stillBloom: number?,
	stillBloomThreshold: number?,
	stillDenoise: number?,
	stillDenoiseMode: StillDenoiseMode?,
	stillNlmSearch: number?,
	stillNlmPatch: number?,
	stillNlmH: number?,
	stillShowCharacter: boolean?,
	diagEnabled: boolean?,
	diagSeed: number?,
	diagInjectWorkerError: boolean?,

	RenderSettings: RenderSettingsChanges?, -- v14
}

-- A ModuleScript must return something. Types need no value, so return {}.
return {}
