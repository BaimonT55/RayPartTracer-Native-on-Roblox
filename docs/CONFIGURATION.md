# Settings reference

Reference for the current `src/RayPartTracer/Config.lua` defaults. The source code remains authoritative if a value changes. Change a setting with `RPT.SetConfig({ name = value })`. A value passed in one call wins over `SetConfig`, which wins over the default. Invalid values are rejected before anything changes.


## Tracer

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `maxRange` | `15000` | >= 1 |  |
| `maxIterations` | `64` | >= 1 |  |

## Visualizer

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `color` | `Color3.fromRGB(255, 220, 90)` |  | yellow |
| `penetratedColor` | `Color3.fromRGB(255, 120, 60)` |  | orange |
| `thickness` | `0.06` | >= 0.001 |  |
| `duration` | `0.12` | >= 0 |  |
| `material` | `Enum.Material.Neon` |  |  |
| `folderName` | `"RayTraceVisuals"` |  |  |
| `maxPool` | `64` | >= 0 |  |

## Queries

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `epsilon` | `0.001` | >= 0.000001 |  |
| `overshoot` | `0.05` | >= 0 |  |
| `cornerInset` | `0.45` | 0.01 .. 0.5 |  |

## Renderer

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `renderMode` | `"Default"` |  | 1 = Roblox default engine |
| `renderSize` | `160` | >= 16 | Pixels along the longer side of the output image; the other side follows the viewport aspect ratio. The renderer caps the effective image size at 1024 pixels. |
| `renderBounces` | `3` | 0 .. 16 |  |
| `renderMaxSamples` | `256` | >= 1 |  |
| `renderBudgetMs` | `6` | 0.5 .. 60 |  |
| `renderDistance` | `2000` | >= 10 |  |
| `renderExposure` | `1` | 0.01 .. 20 |  |
| `renderShowInfo` | `true` |  |  |
| `renderWorkers` | `8` | 1 .. 64 | parallel render threads (Actors); more helps only up to the number of CPU cores |
| `renderTextures` | `true` |  | v8: draw Decal / Texture / SurfaceAppearance / mesh textures |
| `renderTextureSize` | `128` | 8 .. 1024 | v8: longer side (pixels) of the texture copies; memory = 4 bytes per pixel per image per worker |
| `renderTextureAuto` | `true` |  | v13.3: true = the engine chooses the pause between texture scans (from the frame rate and the scan time) |
| `renderTextureRefresh` | `3` | 0.5 .. 60 | v13.3: seconds between texture scans when renderTextureAuto is off (0.5..60; 3 = the v12 behaviour) |
| `renderIdleRefresh` | `0.5` | 0 .. 30 | v13: Classic ray tracing: pause (seconds) between pictures while the camera stands still; 0 = draw again at once (v12 behaviour) |

## v13.8: PBR maps (SurfaceAppearance on MeshParts: ColorMap / NormalMap / RoughnessMap / MetalnessMap). Off by default.

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `renderPbr` | `false` |  | needs renderTextures. Costs CPU: more texture reads per hit, mip chains in every worker |
| `renderPbrTextureSize` | `256` | 32 .. 1024 | longer side (px) of the PBR map copies; memory per worker = 4 bytes x pixels x 1.33 (mips) x maps |
| `renderPbrNormalStrength` | `1` | 0 .. 4 | 0 = flat .. 4 = very bumpy |
| `renderPbrRoughnessScale` | `1` | 0 .. 3 | multiplies the roughness maps |
| `renderPbrTileStuds` | `8` | 0.25 .. 512 | studs per texture tile (a MeshPart has no usable UV in a raycast; the maps are projected triplanar). Attribute PbrTileStuds overrides it per part |
| `renderPbrTriplanarSharpness` | `4` | 1 .. 16 | 1 = soft blend between the three projections .. 16 = hard edges |
| `renderPbrMip` | `true` |  | pick a smaller copy of the map for far surfaces (less shimmer) |
| `renderPbrFlipGreen` | `false` |  | true for DirectX style normal maps |
| `renderPbrUltra` | `false` |  | v13.8: Cook-Torrance GGX sun highlight + whiteout TBN normal blend (one extra shadow ray per PBR hit) |
| `renderPbrAutoFallback` | `true` |  | v13.8: realtime engines drop renderPbrUltra by themselves when the frame rate stays far below the target |

## v13.8: denoiser tuning (SVGF / Light)

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `renderDenoiseLumaSigma` | `4` | 0.5 .. 16 | smaller = sharper but noisier, bigger = smoother (0.5..16) |
| `renderDenoiseDepthStrict` | `1` | 0.25 .. 8 | bigger = less blur across depth edges (0.25..8) |

## v9: Realtime engine

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `renderEngine` | `"Classic"` |  | `"Classic"` or `"Realtime"` |
| `renderTargetFps` | `30` | 1 .. 240 |  |
| `renderAutoQuality` | `true` |  |  |
| `renderMoveBlock` | `4` | 1 .. 4 |  |
| `renderMoveFineSteps` | `false` |  | auto quality may also use wide blocks (2x1, 4x2) between the square ones |
| `renderMoveInterlace` | `false` |  | v14.7: while moving, each refresh traces only every other row (even rows, then odd rows) |
| `renderMotionBlend` | `0.5` | 0.01 .. 1 |  |
| `renderRTContinuous` | `false` |  |  |


## Lighting and colour

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `renderSunIntensity` | `1` | 0 .. 50 |  |
| `renderSunSoftness` | `0.03` | 0 .. 1 |  |
| `renderClockTime` | `-1` | -1 .. 24 | v14.7: time of day in hours (0 to 24) for the sun; -1 = use the game's own Lighting.ClockTime |
| `renderSunTint` | `false` |  | v14.7: warm sunrise / sunset colours when the sun is low |
| `renderAmbient` | `0.5` | 0 .. 10 |  |
| `renderSkyHorizon` | `Color3.new(0.60, 0.75, 1.00)` |  |  |
| `renderSkyZenith` | `Color3.new(0.18, 0.38, 0.85)` |  |  |
| `renderNeonEmission` | `4` | 0 .. 100 |  |
| `renderReflectivity` | `1` | 0 .. 10 |  |
| `renderGlassTint` | `0` | 0 .. 1 | tint applied to light passing through transparent surfaces |
| `renderRefraction` | `true` | boolean | Snell-law refraction for Glass, Water, Ice, and Glacier material IORs |
| `renderShadows` | `true` |  |  |
| `renderReflections` | `true` |  |  |
| `renderTonemap` | `"Exp"` |  |  |
| `renderSaturation` | `1` | 0 .. 4 |  |
| `renderContrast` | `1` | 0.25 .. 3 |  |
| `renderVignette` | `0` | 0 .. 1 |  |
| `renderFireflyClamp` | `30` | 1 .. 10000 |  |
| `renderMaterialDetail` | `0.6` | 0 .. 1 |  |
| `renderMaterialScale` | `1` | 0.1 .. 20 |  |
| `renderSkybox` | `true` |  |  |
| `renderSkyboxBrightness` | `1` | 0 .. 10 |  |
| `renderSkyboxYaw` | `0` | -360 .. 360 |  |
| `renderParticles` | `true` |  | render Roblox particle effects in the traced image |
| `renderParticleDensity` | `1` | 0 .. 5 | density multiplier for particle sampling |

## v11

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `renderDenoise` | `false` |  |  |
| `renderDenoiseMode` | `"SVGF"` |  |  |
| `renderDenoiseIters` | `3` | 1 .. 6 |  |
| `renderDenoiseWorkers` | `4` | 1 .. 32 |  |
| `renderTemporal` | `true` |  |  |
| `renderTemporalAlpha` | `0.1` | 0.02 .. 1 |  |
| `renderUpscale` | `1` | 1 .. 4 |  |
| `renderSharpen` | `0.2` | 0 .. 1 |  |
| `renderBlueNoise` | `false` |  |  |
| `renderNeonNEE` | `false` |  |  |
| `renderNeonLights` | `24` | 1 .. 256 |  |
| `renderLights` | `true` |  | v13.4: PointLight / SpotLight / SurfaceLight objects light the picture (when the Neon light sampling is on) |
| `renderLightStrength` | `0.6` | 0 .. 20 | v13.4: multiplier for Light.Brightness (not calibrated against Roblox: adjust to taste) |
| `renderLightCount` | `16` | 0 .. 128 | v13.4: most light objects used at once |
| `renderProbes` | `false` |  |  |
| `renderProbeSpacing` | `6` | 1 .. 64 |  |
| `renderProbeRange` | `48` | 8 .. 512 |  |
| `renderProbeRays` | `2` | 1 .. 64 |  |
| `renderProbeHysteresis` | `0.95` | 0.5 .. 0.995 |  |
| `renderProbeBudgetMs` | `4` | 0.5 .. 60 |  |
| `renderProbeWorkers` | `2` | 1 .. 16 |  |
| `renderFog` | `false` |  |  |
| `renderFogDensity` | `0.01` | 0 .. 1 |  |
| `renderFogBase` | `0` | -100000 .. 100000 |  |
| `renderFogFalloff` | `0.03` | 0 .. 1 |  |
| `renderFogColor` | `Color3.new(0.55, 0.6, 0.7)` |  |  |
| `renderFogSunScatter` | `1` | 0 .. 10 |  |
| `renderFogAnisotropy` | `0.5` | -0.9 .. 0.9 |  |
| `renderFogSteps` | `0` | 0 .. 64 |  |
| `renderFogMaxDistance` | `600` | 10 .. 20000 |  |
| `renderFogGlow` | `1` | 0 .. 20 |  |

## v9: Still render

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `stillSize` | `1024` | >= 16 |  |
| `stillSamples` | `256` | >= 1 |  |
| `stillBounces` | `6` | 0 .. 32 |  |
| `stillBudgetMs` | `12` | 0.5 .. 60 |  |
| `stillAperture` | `0` | 0 .. 20 |  |
| `stillFocus` | `0` | >= 0 |  |
| `stillBloom` | `0.15` | 0 .. 5 |  |
| `stillBloomThreshold` | `0.8` | 0 .. 100 |  |
| `stillDenoise` | `0.3` | 0 .. 1 |  |
| `stillDenoiseMode` | `"Edge"` |  | final noise filter of RenderStill: "Edge" (3x3, fast) or "NLM" (non-local means, slow, much cleaner) |
| `stillNlmSearch` | `3` | 1 .. 8 | NLM: search window radius in pixels (3 = 7x7 candidates) |
| `stillNlmPatch` | `1` | 1 .. 3 | NLM: patch radius in pixels (1 = 3x3 patch) |
| `stillNlmH` | `0.7` | 0.1 .. 3 | NLM: filter strength h in units of the noise level measured from the picture (small = sharper, big = smoother) |
| `stillShowCharacter` | `true` |  |  |

## Diagnostics

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `diagEnabled` | `false` |  |  |
| `diagSeed` | `0` | 0 .. 2147483647 |  |
| `diagInjectWorkerError` | `false` |  |  |

## v14: everything below is OFF by default (no cost when not used)

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `Denoise` | `{` |  |  |
| `Enabled` | `false` |  |  |
| `EngineMode` | `"SpatialBlur"` |  | "SpatialBlur" \| "Bilateral" |
| `Strength` | `1` |  |  |
| `NormalPower` | `8` |  |  |
| `DepthSigma` | `0.1` |  | v14.1: Bilateral also compares depth (0 = off) |
| `SkipThreshold` | `1` |  |  |
| `SmoothShadows` | `{` |  |  |
| `Enabled` | `false` |  |  |
| `Samples` | `4` |  |  |
| `SunRadius` | `0.05` |  |  |

## v14.3: player characters as their own screen layers (see Layers/ForegroundLayer.lua)

| Setting | Default | Range | Meaning |
|---|---|---|---|
| `ForegroundLayer` | `{` |  |  |
| `Enabled` | `false` |  |  |
| `ShadowQuality` | `"Medium"` |  | "Low" \| "Medium" \| "High" \| "Max" |
| `MaxDistance` | `80` |  | studs: farther characters stay in the normal trace |
| `MaxCharacters` | `4` |  | the nearest N characters use the layer |
| `CastShadow` | `true` |  |  |
| `Bounce` | `true` |  | ground colour lights the character, the character tints the ground near its feet |
| `ShadowStrength` | `0.55` |  | 0..1 darkest the shadow gets |

## RenderSettings (nested, all OFF by default)

Set with `RPT.SetConfig({ RenderSettings = { Group = { Field = value } } })`. Unknown groups or fields are rejected.

| Group.Field | Default | Range | Meaning |
|---|---|---|---|
| `Denoise.Enabled` | `false` | boolean | 3x3 filter on the finished pixel buffer (costs nothing when off) |
| `Denoise.EngineMode` | `"SpatialBlur"` | `"SpatialBlur"` or `"Bilateral"` | box blur, or blur weighted by surface normal (and depth) |
| `Denoise.Strength` | `1` | 0 .. 1 | how much of the filtered picture is mixed in |
| `Denoise.NormalPower` | `8` | 1 .. 64 | exponent of the normal weight `max(0, N1.N2)^p` |
| `Denoise.DepthSigma` | `0.1` | 0 .. 1 | Bilateral also compares depth (0 = off) |
| `Denoise.SkipThreshold` | `1` | 0 .. 32 | a 3x3 area whose pixels differ by at most this many levels is copied unfiltered |
| `SmoothShadows.Enabled` | `false` | boolean | soft sun shadows by sampling the sun disc |
| `SmoothShadows.Samples` | `4` | 1 .. 64 | shadow rays per hit |
| `SmoothShadows.SunRadius` | `0.05` | 0 .. 0.5 | tangent of the sun disc radius (0.05 = about 2.9 degrees) |
| `ForegroundLayer.Enabled` | `false` | boolean | player characters drawn as their own screen layers |
| `ForegroundLayer.ShadowQuality` | `"Medium"` | Low / Medium / High / Max | 1 / 6 / 15 capsules, Max adds real raycasts for the shape |
| `ForegroundLayer.MaxDistance` | `80` | 5 .. 2000 | studs; farther characters stay in the normal trace |
| `ForegroundLayer.MaxCharacters` | `4` | 1 .. 16 | the nearest N characters use the layer |
| `ForegroundLayer.CastShadow` | `true` | boolean | draw the character shadow |
| `ForegroundLayer.Bounce` | `true` | boolean | ground colour lights the character, the character tints the ground near its feet |
| `ForegroundLayer.ShadowStrength` | `0.55` | 0 .. 1 | darkest the shadow gets |
