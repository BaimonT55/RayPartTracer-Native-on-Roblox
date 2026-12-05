--!strict
-- TRACECORE v13 (the maths of ONE pixel; runs inside the parallel workers)
-- v11 adds: blue noise sampling, Neon light sampling (NEE), irradiance probes, height fog,
--           and G-buffer samples (PathSampleG) for the realtime denoiser. See the v11 sections.
-- --------------------------------------------------------------------
-- It has NO gui, NO Config and NO EditableImage, so it is safe to run inside an Actor
-- (Parallel Luau). Every Actor requires its own copy, so the module-level state below is
-- private to one worker.
--
-- WHAT CHANGED IN v9
--   * All the "look" numbers that used to be constants (sun strength, sky colours, ambient,
--     neon, reflectivity, shadows on/off, tone map, saturation, contrast, vignette, firefly
--     clamp...) now arrive in Setup.look, so the player can change them.
--   * Depth of field for still pictures (thin lens, Look.aperture / Look.focus).
--   * Material patterns: surfaces WITHOUT a readable texture get detail made from their Material
--     (brick, cobblestone, wood, planks, marble, grass, rock, brushed / diamond / rusty metal, fabric,
--     speckled stone and sand), drawn in world space. Look.materialDetail / materialScale.
--   * Path tracing: transparent surfaces now also reflect (Fresnel) and can tint the light
--     behind them (Look.glassTint).
--   * Pixel coordinates are now FLOATS (PathSample(px, py), TraceAt(px, py)) so that the
--     realtime engine can render coarse blocks.
--   * Finish / Vignette are pure functions that the main thread also uses for the final
--     picture of a still render.
--
-- Order of use inside a worker:
--   Core.SetTerrainColors(t), Core.SetTextures(lib)   (when they arrive)
--   Core.Setup(snapshot)                              (job start, and every realtime frame)
--   Core.TraceAt / Core.PathSample + Core.WritePixel  (for each pixel or block)

local Workspace = game:GetService("Workspace")
local Pbr = require(script.Parent.Pbr) -- v13.8: SurfaceAppearance maps (albedo / normal / roughness / metalness)

local TraceCore = {}
local diag: any = { on = false, rays = 0, primaryRays = 0, shadowRaycasts = 0, bounceRays = 0, setupRays = 0, shadowRays = 0, passThrough = 0, misses = 0, fireflyClamped = 0, nonFinite = 0, hitsByMaterial = {} }
local function clearDiag()
	diag = { on = diag.on, rays = 0, primaryRays = 0, shadowRaycasts = 0, bounceRays = 0, setupRays = 0, shadowRays = 0, passThrough = 0, misses = 0, fireflyClamped = 0, nonFinite = 0, hitsByMaterial = {} }
end
function TraceCore.DiagEnable(on: boolean)
	diag.on = on
end

function TraceCore.DiagTake(): any
	local out = diag
	clearDiag()
	return out
end

-- Every number that decides how the picture LOOKS. Built by the Renderer from Config.
export type Look = {
	exposure: number,
	sunIntensity: number,
	sunSoftness: number,
	sunTint: boolean, -- v14.7: warm sunrise / sunset colours
	ambient: number,
	skyHorizon: Vector3,
	skyZenith: Vector3,
	neon: number,
	reflectivity: number,
	shadows: boolean,
	reflections: boolean,
	glassTint: number,
	tonemap: string,
	saturation: number,
	contrast: number,
	vignette: number,
	firefly: number,
	materialDetail: number, -- 0..1 strength of the Material patterns
	materialScale: number, -- size of the Material patterns
	skyboxBrightness: number, -- multiplies the skybox
	skyboxYaw: number, -- degrees
	particles: boolean, -- (only used by the main thread, part of the look key)
	particleDensity: number,
	aperture: number, -- lens radius in studs (0 = pinhole)
	focus: number, -- focus distance in studs (0 = auto)
	-- v11
	blue: boolean, -- blue noise sampling
	nee: boolean, -- sample Neon parts as lights
	probes: boolean, -- use the irradiance probe grid for bounced light
	fog: boolean,
	fogDensity: number,
	fogBase: number,
	fogFalloff: number,
	fogColor: Vector3,
	fogSun: number,
	fogG: number,
	fogMax: number,
	fogSteps: number,
	fogGlow: number,
	refraction: boolean, -- light bends when it enters / leaves glass, water and ice (v14.6: every engine and mode)
	-- v13.8 PBR (all optional: an older Look table still works)
	pbr: boolean?,
	pbrNormal: number?,
	pbrRough: number?,
	pbrFlipG: boolean?,
	pbrSharp: number?,
	pbrMip: boolean?,
	pbrUltra: boolean?, -- v13.8: Cook-Torrance GGX sun + whiteout TBN
	-- v14 (optional, default off)
	smoothShadows: boolean?, -- sun shadows from several rays over the sun disc (Pbr.SmoothShadow)
	smoothSamples: number?, -- shadow rays per sun shadow
	sunRadius: number?, -- radius of the sun disc as a tangent
	normals: boolean?, -- only read by RenderWorker: send the surface normal of every pixel (Bilateral denoise)
}

export type Setup = {
	cf: CFrame, -- camera CFrame
	fov: number, -- camera FieldOfView (vertical, degrees)
	width: number, -- picture size in pixels
	height: number,
	bounces: number,
	distance: number,
	sunDir: Vector3, -- unit vector pointing TOWARDS the sun
	ignore: { Instance }, -- own character, beam folder
	look: Look,
}

----------------------------------------------------------------------------
-- TUNING CONSTANTS
----------------------------------------------------------------------------

local EPS = 0.02
local INVISIBLE = 0.98
local SUN_COLOR = Vector3.new(3.0, 2.8, 2.4)
local GRAY = Vector3.new(0.5, 0.5, 0.5)

local MATERIAL_REFLECTIVITY: { [Enum.Material]: number } = {
	[Enum.Material.Glass] = 0.08,
	[Enum.Material.Metal] = 0.25,
	[Enum.Material.DiamondPlate] = 0.25,
	[Enum.Material.CorrodedMetal] = 0.12,
	[Enum.Material.Foil] = 0.5,
	[Enum.Material.Ice] = 0.1,
	[Enum.Material.Water] = 0.12,
}

local DEFAULT_LOOK: Look = {
	exposure = 1,
	sunIntensity = 1,
	sunSoftness = 0.03,
	sunTint = false,
	ambient = 0.5,
	skyHorizon = Vector3.new(0.60, 0.75, 1.00),
	skyZenith = Vector3.new(0.18, 0.38, 0.85),
	neon = 4,
	reflectivity = 1,
	shadows = true,
	reflections = true,
	glassTint = 0,
	tonemap = "Exp",
	saturation = 1,
	contrast = 1,
	vignette = 0,
	firefly = 30,
	materialDetail = 0.6,
	materialScale = 1,
	skyboxBrightness = 1,
	skyboxYaw = 0,
	particles = true,
	particleDensity = 1,
	aperture = 0,
	focus = 0,
	blue = false,
	nee = false,
	probes = false,
	fog = false,
	fogDensity = 0.01,
	fogBase = 0,
	fogFalloff = 0.03,
	fogColor = Vector3.new(0.3, 0.33, 0.4),
	fogSun = 1,
	fogG = 0.5,
	fogMax = 600,
	fogSteps = 0,
	fogGlow = 1,
	refraction = true,
	smoothShadows = false,
	smoothSamples = 4,
	sunRadius = 0.05,
	normals = false,
}

----------------------------------------------------------------------------
-- STATE (private to the Actor that requires this module)
----------------------------------------------------------------------------

local width = 1
local height = 1
local passBounces = 0
local passDistance = 0
local camPos = Vector3.zero
local camRight = Vector3.xAxis
local camUp = Vector3.yAxis
local camLook = Vector3.zAxis
local tanHalf = 1
local aspect = 1
local sunDir = Vector3.yAxis
local sunUp = false
local sunColorNow = Vector3.zero
local sunLow = 0 -- v14.7: 0 = high sun, 1 = sun on the horizon or below (only used with look.sunTint)
local daylight = 1
local look: Look = DEFAULT_LOOK
local reflectScale = 1
local lensRadius = 0
local applySun: (Vector3) -> ()
local focusDistance = 50

-- v9: skybox (six images, or nil = gradient sky) and particle clouds.
local skyFaces: { [string]: any }? = nil
local skyCos = 1
local skySin = 0
local skyboxSample: (Vector3) -> Vector3 = function(_: Vector3): Vector3
	return Vector3.zero
end
local volumes: { any } = {} -- { pos, radius, color, opacity, glow, dist }, sorted far to near in Setup
local primaryT = 0 -- length of the first ray segment of the last traced ray

local rng = Random.new()
local terrainColors: { [string]: Vector3 } = {} -- material name -> LINEAR colour

local params = RaycastParams.new()
params.FilterType = Enum.RaycastFilterType.Exclude
local overlap = OverlapParams.new()
overlap.FilterType = Enum.RaycastFilterType.Exclude

-- v13: the ignore list that `params` / `overlap` hold right now. Assigning FilterDescendantsInstances
-- needs task.synchronize() (a trip through the serial phase), and the realtime engines call Setup
-- every frame, so the assignment is skipped when the list is the same as before.
local appliedIgnore: { Instance } = {}
local ignoreApplied = false

local function sameInstances(a: { Instance }, b: { Instance }): boolean
	local n = #a
	if n ~= #b then
		return false
	end
	for i = 1, n do
		if a[i] ~= b[i] then
			return false
		end
	end
	return true
end

local function applyIgnore(list: { Instance })
	if ignoreApplied and sameInstances(appliedIgnore, list) then
		return
	end
	-- RaycastParams.FilterDescendantsInstances is unsafe to modify while this Actor is executing in
	-- parallel. Synchronize only for this assignment, then resume worker work.
	task.synchronize()
	params.FilterDescendantsInstances = list
	overlap.FilterDescendantsInstances = list
	task.desynchronize()
	appliedIgnore = table.clone(list)
	ignoreApplied = true
end

-- v11 state -----------------------------------------------------------------
local sunT = Vector3.xAxis -- two vectors perpendicular to sunDir (soft shadow disc)
local sunB = Vector3.zAxis
local useBlue = false
local neeOn = false
local probesOn = false
local gHas = false -- tracePath: did the path reach a diffuse surface?
local gD = Vector3.one -- demodulator = throughput * albedo at the first diffuse hit
local gN = Vector3.zero
local gDepth = 0
local gOutD, gOutN, gOutDepth = Vector3.one, Vector3.zero, 0
-- v14: smooth sun shadows and the normal of the last primary surface (for the Bilateral denoiser)
local smoothOn = false
local smoothN = 4
local smoothR = 0.05
local rtNormal = Vector3.zero -- ray tracing (Whitted): normal of the first hit of the last TraceAt
local lastWasPath = false

----------------------------------------------------------------------------
-- TEXTURE DATA (v8; private to this worker, filled by Core.SetTextures)
----------------------------------------------------------------------------
type ImageData = { w: number, h: number, buf: buffer }
type Layer = {
	img: ImageData,
	tint: Vector3, -- Decal.Color3 as linear light
	alpha: number, -- 1 - Decal.Transparency
	tiled: boolean, -- true for a Texture (tiles), false for a Decal (stretched over the face)
	su: number, -- studs per tile, horizontal (Texture only)
	sv: number, -- studs per tile, vertical (Texture only)
	ou: number, -- offset in studs, horizontal (Texture only)
	ov: number, -- offset in studs, vertical (Texture only)
}
type TexEntry = {
	ball: boolean?, -- v13.1: the part is a Ball (Part.Shape = Ball): its decals use the sphere mapping
	size: Vector3, -- Part.Size at the time the library was built
	color: Vector3?, -- mesh parts: average texture colour (linear); replaces the part colour
	faces: { [number]: { Layer } }?, -- block parts: layers per face (NormalId value), lowest ZIndex first
	pbr: Pbr.Entry?, -- v13.8: PBR maps of a SurfaceAppearance (triplanar)
}

local textureEntries: { [Instance]: TexEntry } = {}

-- v13.8 PBR state (private to this worker). surfaceInfo(hit, true, dist) fills pbrN / pbrRough /
-- pbrMetal for the hit it just looked at; the caller copies them at once (they are reset on every call).
local pbrOn = false
local ultraOn = false -- v13.8: Ultra PBR shading (path tracing hits only)
local pbrSettings: Pbr.Settings = { normal = 1, rough = 1, flipG = false, sharp = 4, pixel = 0.002, mip = true }
local pbrN: Vector3? = nil
local pbrRough: number? = nil
local pbrMetal: number? = nil

-- sRGB byte (0..255) -> linear light. Index = byte + 1. Same 2.2 power as toLinear.
local LINEAR: { number } = table.create(256, 0)
for i = 0, 255 do
	LINEAR[i + 1] = (i / 255) ^ 2.2
end



----------------------------------------------------------------------------
-- SMALL HELPERS
----------------------------------------------------------------------------

local function toLinear(color: Color3): Vector3
	return Vector3.new(color.R ^ 2.2, color.G ^ 2.2, color.B ^ 2.2)
end

local function skyColor(dir: Vector3): Vector3
	if skyFaces then
		return skyboxSample(dir)
	end
	local t = math.clamp(dir.Y, 0, 1)
	local color = look.skyHorizon:Lerp(look.skyZenith, math.sqrt(t)) * daylight
	if look.sunTint and sunLow > 0 then
		color *= Vector3.one:Lerp(Vector3.new(1.0, 0.62, 0.38), sunLow * (1 - t)) -- orange near the horizon
	end
	return color
end

local function sunGlow(dir: Vector3): Vector3
	if not sunUp then
		return Vector3.zero
	end
	local d = math.max(0, dir:Dot(sunDir))
	if d > 0.9997 then
		return sunColorNow * 8
	end
	return sunColorNow * (d ^ 128 * 0.25)
end

local castShadow: (Vector3, Vector3) -> RaycastResult?
-- Index of refraction for the supported transparent Roblox materials.
local materialIor: (Enum.Material) -> number

local function castScene(origin: Vector3, direction: Vector3, rayKind: string): RaycastResult?
	local length = direction.Magnitude
	if length < 0.0001 then
		return nil
	end
	local unit = direction / length
	local start = origin
	for _ = 1, 8 do
		if diag.on then
			diag.rays += 1
			if rayKind == "primary" then diag.primaryRays += 1
			elseif rayKind == "shadow" then diag.shadowRaycasts += 1
			elseif rayKind == "setup" then diag.setupRays += 1
			else diag.bounceRays += 1 end
		end
		local hit = Workspace:Raycast(start, unit * length, params)
		if not hit then
			return nil
		end
		local instance = hit.Instance
		if not (instance:IsA("BasePart") and instance.Transparency >= INVISIBLE) then
			return hit
		end
		length -= (hit.Position - start).Magnitude + EPS
		if diag.on then diag.passThrough += 1 end
		if length <= 0 then
			return nil
		end
		start = hit.Position + unit * EPS
	end
	if diag.on then diag.misses += 1 end
	return nil
end

castShadow = function(origin: Vector3, direction: Vector3): RaycastResult?
	if diag.on then diag.shadowRays += 1 end
	return castScene(origin, direction, "shadow")
end

-- v14: the same as a yes / no answer (true = blocked), the shape Pbr.SmoothShadow wants. Defined once so
-- no closure is created per shadow ray.
local function castBlocked(origin: Vector3, direction: Vector3): boolean
	return castShadow(origin, direction) ~= nil
end

----------------------------------------------------------------------------
-- v11: BLUE NOISE + GOLDEN RATIO SAMPLING
-- A 32x32 blue noise tile (void and cluster, built once per Actor the first time it is needed).
-- Every random decision of a path reads the tile at a pixel offset that differs per dimension and
-- adds a golden-ratio style increment per sample, so noise of neighbouring pixels is spread evenly
-- (easy for the denoiser) and every pixel converges faster than with white noise.
----------------------------------------------------------------------------
local BN = 32
local BN_DIMS = 40 -- dimensions per path that use the tile; later ones use the white generator
local blue: { number } = {}
local blueBuilt = false
local bnX, bnY, bnIdx, bnDim = 0, 0, 0, 0
local DIM_OX: { number } = {}
local DIM_OY: { number } = {}
local DIM_A: { number } = {}
do
	local primes = { 2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53, 59, 61, 67, 71 }
	for d = 1, BN_DIMS + 4 do
		DIM_OX[d] = (d * 13) % BN
		DIM_OY[d] = (d * 7 + d * d) % BN
		local p = primes[(d - 1) % #primes + 1] + math.floor((d - 1) / #primes)
		local s = math.sqrt(p)
		DIM_A[d] = s - math.floor(s)
	end
	DIM_A[1], DIM_A[2] = 0.7548776662466927, 0.5698402909980532 -- the R2 sequence
end

local function buildBlueNoise()
	local n = BN * BN
	local R, SIGMA = 5, 1.5
	local kernel: { number } = table.create(121, 0)
	for dy = -R, R do
		for dx = -R, R do
			kernel[(dy + R) * 11 + dx + R + 1] = math.exp(-(dx * dx + dy * dy) / (2 * SIGMA * SIGMA))
		end
	end
	local function addKernel(energy: { number }, i: number, sign: number)
		local x = (i - 1) % BN
		local y = (i - 1) // BN
		for dy = -R, R do
			local row = ((y + dy) % BN) * BN
			local kRow = (dy + R) * 11 + R + 1
			for dx = -R, R do
				local j = row + (x + dx) % BN + 1
				energy[j] += sign * kernel[kRow + dx]
			end
		end
	end
	local function tightest(energy: { number }, pattern: { number }): number
		local best, index = -math.huge, 1
		for i = 1, n do
			if pattern[i] == 1 and energy[i] > best then
				best, index = energy[i], i
			end
		end
		return index
	end
	local function largestVoid(energy: { number }, pattern: { number }): number
		local best, index = math.huge, 1
		for i = 1, n do
			if pattern[i] == 0 and energy[i] < best then
				best, index = energy[i], i
			end
		end
		return index
	end

	local gen = Random.new(12345)
	local pattern: { number } = table.create(n, 0)
	local ones = n // 10
	local placed = 0
	while placed < ones do
		local i = gen:NextInteger(1, n)
		if pattern[i] == 0 then
			pattern[i] = 1
			placed += 1
		end
	end
	local energy: { number } = table.create(n, 0)
	for i = 1, n do
		if pattern[i] == 1 then
			addKernel(energy, i, 1)
		end
	end
	-- relax the initial pattern
	for _ = 1, n do
		local a = tightest(energy, pattern)
		pattern[a] = 0
		addKernel(energy, a, -1)
		local b = largestVoid(energy, pattern)
		pattern[b] = 1
		addKernel(energy, b, 1)
		if a == b then
			break
		end
	end
	local rank: { number } = table.create(n, 0)
	-- phase 1: remove ones, highest energy first -> ranks ones-1 .. 0
	local p1 = table.clone(pattern)
	local e1 = table.clone(energy)
	for r = ones - 1, 0, -1 do
		local a = tightest(e1, p1)
		rank[a] = r
		p1[a] = 0
		addKernel(e1, a, -1)
	end
	-- phase 2 + 3: add ones into the largest voids -> ranks ones .. n-1
	local p2 = table.clone(pattern)
	local e2 = table.clone(energy)
	for r = ones, n - 1 do
		local b = largestVoid(e2, p2)
		rank[b] = r
		p2[b] = 1
		addKernel(e2, b, 1)
	end
	for i = 1, n do
		blue[i] = (rank[i] + 0.5) / n
	end
	blueBuilt = true
end

-- Next random number of the current path (0..1).
local function rnd(): number
	if useBlue and bnDim < BN_DIMS then
		bnDim += 1
		local d = bnDim
		local u = blue[((bnY + DIM_OY[d]) % BN) * BN + (bnX + DIM_OX[d]) % BN + 1] + bnIdx * DIM_A[d]
		return u - math.floor(u)
	end
	return rng:NextNumber()
end

----------------------------------------------------------------------------
-- v11: NEON LIGHTS (next event estimation)
-- The Renderer sends the Neon parts as boxes. At every diffuse hit one light is picked (weighted by
-- power / distance^2), a point on one of its visible faces is picked, and a shadow ray decides if it
-- is seen. Rays that hit a listed Neon part by chance no longer add its glow (it was already counted).
----------------------------------------------------------------------------
local emitters: { any } = {}
local emitterSet: { [Instance]: boolean } = {}
local neonWeights: { number } = table.create(128, 0)

function TraceCore.SetEmitters(list: any)
	local out: { any } = {}
	local set: { [Instance]: boolean } = {}
	for _, e in list or {} do
		if e.kind == "light" then
			-- v13.4: a Roblox light object (point / spot / surface light): a point with a range. No
			-- surface, so it is not put into `set` (no ray can hit it).
			local lightColor: Vector3 = e.color
			table.insert(out, {
				point = true,
				inst = e.inst,
				pos = e.pos,
				cf = CFrame.new(e.pos),
				color = lightColor,
				range = e.range,
				range2 = e.range * e.range,
				dir = e.dir, -- unit axis of a spot / surface light (nil for a point light)
				cosCone = e.cone, -- cosine of half the cone angle (nil for a point light)
				pad = e.pad or 0,
				area = 8, -- nominal "bulb" for the fog glow
				radius = 1,
				power = 0.2126 * lightColor.X + 0.7152 * lightColor.Y + 0.0722 * lightColor.Z + 0.001,
			})
			continue
		end
		local s: Vector3 = e.size
		local area = 2 * (s.Y * s.Z + s.X * s.Z + s.X * s.Y)
		local color: Vector3 = e.color
		table.insert(out, {
			inst = e.inst,
			cf = e.cf,
			pos = e.cf.Position,
			sx = s.X, sy = s.Y, sz = s.Z,
			ax = s.Y * s.Z, ay = s.X * s.Z, az = s.X * s.Y,
			area = area,
			radius = s.Magnitude * 0.5,
			color = color,
			power = area * (0.2126 * color.X + 0.7152 * color.Y + 0.0722 * color.Z + 0.01),
		})
		set[e.inst] = true
	end
	emitters = out
	emitterSet = set
end

-- Incident light (to be multiplied by the receiving albedo and the path throughput) from ONE
-- sampled Neon part at `position` with surface normal `normal`.
local function sampleNeon(position: Vector3, normal: Vector3): Vector3
	local count = #emitters
	if count == 0 then
		return Vector3.zero
	end
	local total = 0
	-- the Neon weights are scaled by look.neon / pi so that they are comparable with the weights of
	-- light objects (an estimate of the irradiance); one common factor does not change which light is picked
	local neonK = look.neon / math.pi
	for i = 1, count do
		local e = emitters[i]
		local d = e.pos - position
		local d2 = d:Dot(d)
		local w
		if e.point then
			local x = d2 / e.range2 -- (distance / range)^2
			w = if x >= 1 then 0 else e.power * (1 - x) * (1 - x)
		else
			w = e.power * neonK / (d2 + e.radius * e.radius + 1)
		end
		neonWeights[i] = w
		total += w
	end
	if total <= 0 then
		return Vector3.zero
	end
	local target = rnd() * total
	local acc = 0
	local pick = count
	for i = 1, count do
		acc += neonWeights[i]
		if target <= acc then
			pick = i
			break
		end
	end
	local e = emitters[pick]
	local pPick = neonWeights[pick] / total

	if e.point then
		-- v13.4: a light object. Irradiance = colour * cos(surface) * smooth range window * spot cone.
		local toLight: Vector3 = e.pos - position
		local dist2 = toLight:Dot(toLight)
		local dist = math.sqrt(dist2)
		if dist < 0.1 or dist2 >= e.range2 then
			return Vector3.zero
		end
		local wi = toLight / dist
		local cosS = normal:Dot(wi)
		if cosS <= 0 then
			return Vector3.zero
		end
		local spot = 1
		local axis: Vector3? = e.dir
		if axis then
			local cosA = -wi:Dot(axis) -- angle between the spot's axis and the way the light goes to the surface
			local cone: number = e.cosCone
			if cosA <= cone then
				return Vector3.zero
			end
			local t = math.clamp((cosA - cone) / (1 - cone + 1e-4), 0, 1)
			spot = t * t * (3 - 2 * t) -- smoothstep: soft edge of the cone
		end
		local vis = Vector3.one
		if look.shadows then
			-- stop the shadow ray before the part the light sits in (the lamp must not shadow its own light)
			local length = dist - 0.1 - e.pad
			if length > 0.05 then
				if castShadow(position + normal * EPS, wi * length) then
					return Vector3.zero
				end
			end
		end
		local x = dist2 / e.range2
		local window = (1 - x) * (1 - x)
		return e.color * vis * (cosS * window * spot / pPick)
	end

	local lp: Vector3 = e.cf:PointToObjectSpace(position)
	local hx, hy, hz = e.sx * 0.5, e.sy * 0.5, e.sz * 0.5
	local fx = if lp.X > hx then 1 elseif lp.X < -hx then -1 else 0
	local fy = if lp.Y > hy then 1 elseif lp.Y < -hy then -1 else 0
	local fz = if lp.Z > hz then 1 elseif lp.Z < -hz then -1 else 0
	if fx == 0 and fy == 0 and fz == 0 then
		return Vector3.zero -- inside the light
	end
	local aX = if fx ~= 0 then e.ax else 0
	local aY = if fy ~= 0 then e.ay else 0
	local aZ = if fz ~= 0 then e.az else 0
	local aTotal = aX + aY + aZ
	local pf = rnd() * aTotal
	local u1, u2 = rnd(), rnd()
	local samplePoint: Vector3
	local nLocal: Vector3
	if pf < aX then
		samplePoint = Vector3.new(fx * hx, (u1 - 0.5) * e.sy, (u2 - 0.5) * e.sz)
		nLocal = Vector3.new(fx, 0, 0)
	elseif pf < aX + aY then
		samplePoint = Vector3.new((u1 - 0.5) * e.sx, fy * hy, (u2 - 0.5) * e.sz)
		nLocal = Vector3.new(0, fy, 0)
	else
		samplePoint = Vector3.new((u1 - 0.5) * e.sx, (u2 - 0.5) * e.sy, fz * hz)
		nLocal = Vector3.new(0, 0, fz)
	end
	local worldPoint: Vector3 = e.cf:PointToWorldSpace(samplePoint)
	local nWorld: Vector3 = e.cf:VectorToWorldSpace(nLocal)
	local toLight = worldPoint - position
	local dist2 = toLight:Dot(toLight)
	local dist = math.sqrt(dist2)
	if dist < 0.1 then
		return Vector3.zero
	end
	local wi = toLight / dist
	local cosS = normal:Dot(wi)
	local cosL = -nWorld:Dot(wi)
	if cosS <= 0 or cosL <= 0 then
		return Vector3.zero
	end
	local vis = Vector3.one
	if look.shadows then
		if castShadow(position + normal * EPS, wi * (dist - 0.1)) then
			return Vector3.zero
		end
	end
	local scale = look.neon * cosS * cosL * aTotal / (dist2 * math.pi * pPick)
	return e.color * vis * scale
end

----------------------------------------------------------------------------
-- v11: IRRADIANCE PROBES
-- A grid of probes around the camera. Each probe keeps six colours (an "ambient cube": the average
-- light arriving from +x -x +y -y +z -z). Probe Actors shoot rays from the probes, shade the hits
-- (sun, Neon, and the probes themselves = more bounces) and blend them in over time. Render workers
-- only READ the grid: bounced light at a surface = trilinear blend of the 8 nearest probes.
-- Slots are addressed by cell index modulo the grid size, so the grid scrolls with the camera.
-- Record of one slot (23 floats): [slot, cellX, cellY, cellZ, valid, +x rgb, -x rgb, +y rgb, -y rgb, +z rgb, -z rgb]
----------------------------------------------------------------------------
local PS = 22 -- floats per slot in probeBuf (no slot index): cell xyz, valid, 18 colour floats
local probeBuf: buffer = buffer.create(0)
local probeSpacing = 6
local pnx, pny, pnz = 1, 1, 1

function TraceCore.ProbeConfigure(spacing: number, nx: number, ny: number, nz: number)
	if spacing == probeSpacing and nx == pnx and ny == pny and nz == pnz and buffer.len(probeBuf) > 0 then
		return
	end
	probeSpacing, pnx, pny, pnz = spacing, nx, ny, nz
	local slots = nx * ny * nz
	probeBuf = buffer.create(slots * PS * 4)
	for s = 0, slots - 1 do
		buffer.writef32(probeBuf, s * PS * 4, 1e9) -- "no cell yet"
	end
end

-- Merge records sent by a probe Actor (via the main thread).
function TraceCore.ProbeApply(data: string)
	local src = buffer.fromstring(data)
	local records = buffer.len(src) // ((PS + 1) * 4)
	local slots = pnx * pny * pnz
	for i = 0, records - 1 do
		local base = i * (PS + 1) * 4
		local slot = buffer.readf32(src, base)
		if slot >= 0 and slot < slots then
			buffer.copy(probeBuf, slot * PS * 4, src, base + 4, PS * 4)
		end
	end
end

local function probeIrradiance(position: Vector3, normal: Vector3): Vector3?
	if not probesOn then
		return nil
	end
	local sp = probeSpacing
	local p = position + normal * (sp * 0.25)
	local fx, fy, fz = p.X / sp - 0.5, p.Y / sp - 0.5, p.Z / sp - 0.5
	local ix, iy, iz = math.floor(fx), math.floor(fy), math.floor(fz)
	local tx, ty, tz = fx - ix, fy - iy, fz - iz
	local nX, nY, nZ = normal.X, normal.Y, normal.Z
	local ax, ay, az = nX * nX, nY * nY, nZ * nZ
	local ox = if nX >= 0 then 5 else 8 -- float offset of the +x / -x colour inside a slot
	local oy = if nY >= 0 then 11 else 14
	local oz = if nZ >= 0 then 17 else 20
	local r, g, b, wsum = 0, 0, 0, 0
	for c = 0, 7 do
		local dx, dy, dz = c % 2, (c // 2) % 2, c // 4
		local cx, cy, cz = ix + dx, iy + dy, iz + dz
		local slot = (cx % pnx) + pnx * ((cy % pny) + pny * (cz % pnz))
		local o = slot * PS * 4
		if
			buffer.readf32(probeBuf, o + 12) > 0.5
			and buffer.readf32(probeBuf, o) == cx
			and buffer.readf32(probeBuf, o + 4) == cy
			and buffer.readf32(probeBuf, o + 8) == cz
		then
			local w = (if dx == 1 then tx else 1 - tx) * (if dy == 1 then ty else 1 - ty) * (if dz == 1 then tz else 1 - tz)
			local to = Vector3.new((cx + 0.5) * sp, (cy + 0.5) * sp, (cz + 0.5) * sp) - position
			local len = to.Magnitude
			if len > 0.001 then
				local f = (to:Dot(normal) / len + 1) * 0.5
				w *= f * f + 0.05 -- probes behind the surface count less (less light leaking)
			end
			if w > 1e-4 then
				local ix4, iy4, iz4 = o + (ox - 1) * 4, o + (oy - 1) * 4, o + (oz - 1) * 4
				r += w * (ax * buffer.readf32(probeBuf, ix4) + ay * buffer.readf32(probeBuf, iy4) + az * buffer.readf32(probeBuf, iz4))
				g += w * (ax * buffer.readf32(probeBuf, ix4 + 4) + ay * buffer.readf32(probeBuf, iy4 + 4) + az * buffer.readf32(probeBuf, iz4 + 4))
				b += w * (ax * buffer.readf32(probeBuf, ix4 + 8) + ay * buffer.readf32(probeBuf, iy4 + 8) + az * buffer.readf32(probeBuf, iz4 + 8))
				wsum += w
			end
		end
	end
	if wsum < 0.02 then
		return nil -- no usable probe here: the caller traces a normal bounce
	end
	return Vector3.new(r / wsum, g / wsum, b / wsum)
end

----------------------------------------------------------------------------
-- v11: FOG (exponential height fog with sun scattering)
-- density(y) = fogDensity * exp(-fogFalloff * (y - fogBase)). The optical depth along a ray has a
-- closed form, so the fog needs no samples. Fog is applied to the first ray segment only.
----------------------------------------------------------------------------
local function fogOptical(origin: Vector3, dir: Vector3, t: number): number
	local tt = math.min(t, look.fogMax)
	local k = look.fogFalloff
	local a = math.clamp(k * (origin.Y - look.fogBase), -30, 30)
	local base = look.fogDensity * math.exp(-a)
	local kd = k * dir.Y
	if math.abs(kd * tt) < 1e-3 then
		return base * tt
	end
	return base * (1 - math.exp(math.min(50, -kd * tt))) / kd
end

local function fogPhase(cosTheta: number): number
	local g = look.fogG
	local denom = 1 + g * g - 2 * g * cosTheta
	return (1 - g * g) / (denom * math.sqrt(denom) + 1e-4)
end

local function fogApply(color: Vector3, origin: Vector3, dir: Vector3, t: number): Vector3
	if not look.fog then
		return color
	end
	local tau = fogOptical(origin, dir, t)
	local transmittance = math.exp(-tau)
	local ins = look.fogColor * (daylight * 0.8)
	if sunUp then
		ins += sunColorNow * (fogPhase(dir:Dot(sunDir)) * 0.1 * look.fogSun)
	end
	return color * transmittance + ins * (1 - transmittance)
end

----------------------------------------------------------------------------
-- TEXTURE LOOKUP (v8)
----------------------------------------------------------------------------

-- One texel as linear r, g, b and alpha 0..1. `wrap` repeats the image (Texture),
-- otherwise the coordinates are clamped to the edge (Decal).
local function texel(img: ImageData, x: number, y: number, wrap: boolean): (number, number, number, number)
	local w, h = img.w, img.h
	if wrap then
		x %= w
		y %= h
	else
		x = math.clamp(x, 0, w - 1)
		y = math.clamp(y, 0, h - 1)
	end
	local buf = img.buf
	local o = (y * w + x) * 4
	return LINEAR[buffer.readu8(buf, o) + 1],
		LINEAR[buffer.readu8(buf, o + 1) + 1],
		LINEAR[buffer.readu8(buf, o + 2) + 1],
		buffer.readu8(buf, o + 3) / 255
end

-- Bilinear sample at (u, v) in 0..1, v = 0 is the TOP row of the image.
local function sampleImage(img: ImageData, u: number, v: number, wrap: boolean): (number, number, number, number)
	local fx = u * img.w - 0.5
	local fy = v * img.h - 0.5
	local x0 = math.floor(fx)
	local y0 = math.floor(fy)
	local tx = fx - x0
	local ty = fy - y0
	local r00, g00, b00, a00 = texel(img, x0, y0, wrap)
	local r10, g10, b10, a10 = texel(img, x0 + 1, y0, wrap)
	local r01, g01, b01, a01 = texel(img, x0, y0 + 1, wrap)
	local r11, g11, b11, a11 = texel(img, x0 + 1, y0 + 1, wrap)
	local w00 = (1 - tx) * (1 - ty)
	local w10 = tx * (1 - ty)
	local w01 = (1 - tx) * ty
	local w11 = tx * ty
	return r00 * w00 + r10 * w10 + r01 * w01 + r11 * w11,
		g00 * w00 + g10 * w10 + g01 * w01 + g11 * w11,
		b00 * w00 + b10 * w10 + b01 * w01 + b11 * w11,
		a00 * w00 + a10 * w10 + a01 * w01 + a11 * w11
end

-- v13.1: blend the layers of one face over `result`. (u, v) = 0..1 with v = 0 at the TOP of the image;
-- w, h = the size of the face in studs (only a Texture, which tiles, needs them).
local function blendLayers(layers: { Layer }, u: number, v: number, w: number, h: number, result: Vector3): Vector3
	for _, layer in layers do
		local lu, lv = u, v
		local wrap = false
		if layer.tiled then
			lu = (u * w + layer.ou) / layer.su
			lv = (v * h + layer.ov) / layer.sv
			lu -= math.floor(lu)
			lv -= math.floor(lv)
			wrap = true
		end
		local r, g, b, a = sampleImage(layer.img, lu, lv, wrap)
		local k = a * layer.alpha
		if k > 0.001 then
			local tint = layer.tint
			result = result:Lerp(Vector3.new(r * tint.X, g * tint.Y, b * tint.Z), k)
		end
	end
	return result
end

-- v13.1: SPHERE UV for Ball parts. A Decal / Texture sits on one of the six faces (NormalId). On a
-- sphere it covers the HEMISPHERE around that face's axis (the outward normal must point towards the
-- face) and is laid out like a small world map: u follows the angle left/right of the face axis and v
-- the angle up/down, so the picture is undistorted in the middle and squeezed towards the rim, never
-- cut off at a cube edge. `a` = outward axis of the face, `r` = image right and `u` = image up, seen
-- from OUTSIDE (same orientation as the block faces). Top / Bottom are not checked in Studio either.
type SphereFrame = { a: Vector3, r: Vector3, u: Vector3 }
local SPHERE_FRAMES: { [number]: SphereFrame } = {
	[0] = { a = Vector3.xAxis, r = -Vector3.zAxis, u = Vector3.yAxis }, -- Right (+X)
	[1] = { a = Vector3.yAxis, r = Vector3.xAxis, u = -Vector3.zAxis }, -- Top (+Y)
	[2] = { a = Vector3.zAxis, r = Vector3.xAxis, u = Vector3.yAxis }, -- Back (+Z)
	[3] = { a = -Vector3.xAxis, r = Vector3.zAxis, u = Vector3.yAxis }, -- Left (-X)
	[4] = { a = -Vector3.yAxis, r = Vector3.xAxis, u = Vector3.zAxis }, -- Bottom (-Y)
	[5] = { a = -Vector3.zAxis, r = -Vector3.xAxis, u = Vector3.yAxis }, -- Front (-Z)
}

local function sphereAlbedo(entry: TexEntry, part: BasePart, hit: RaycastResult, base: Vector3): Vector3
	local faces = entry.faces
	if not faces then
		return base
	end
	local n = part.CFrame:VectorToObjectSpace(hit.Normal)
	-- arc length (studs) of the half circle a hemisphere spans: pi * radius. Used to tile a Texture.
	local arc = math.pi * 0.5 * entry.size.X
	local result = base
	for face = 0, 5 do -- fixed order: the result must not depend on table iteration order
		local layers = faces[face]
		local frame = SPHERE_FRAMES[face]
		if layers and frame then
			local along = n:Dot(frame.a)
			if along > 0 then
				local theta = math.atan2(n:Dot(frame.r), along) -- -90..+90 degrees, as radians
				local phi = math.asin(math.clamp(n:Dot(frame.u), -1, 1))
				result = blendLayers(layers, 0.5 + theta / math.pi, 0.5 - phi / math.pi, arc, arc, result)
			end
		end
	end
	return result
end

-- The colour of a surface point that has textures. `base` is the part's own
-- colour (linear light); Decal / Texture layers are blended over it.
--   * mesh parts (SurfaceAppearance, TextureID, SpecialMesh): the average colour
--     of the texture, because a raycast gives no UV coordinates on a mesh.
--   * block parts: the exact UV is computed from the hit position and the face.
-- Face numbers are Enum.NormalId values: Right 0, Top 1, Back 2, Left 3, Bottom 4, Front 5.
local function texturedAlbedo(entry: TexEntry, part: BasePart, hit: RaycastResult, base: Vector3): Vector3
	local meshColor = entry.color
	if meshColor then
		return meshColor
	end
	local faces = entry.faces
	if not faces then
		return base
	end
	if entry.ball then
		return sphereAlbedo(entry, part, hit, base) -- v13.1
	end

	local cf = part.CFrame
	local n = cf:VectorToObjectSpace(hit.Normal)
	local ax, ay, az = math.abs(n.X), math.abs(n.Y), math.abs(n.Z)
	local face: number
	if ax >= ay and ax >= az then
		face = if n.X > 0 then 0 else 3
	elseif ay >= az then
		face = if n.Y > 0 then 1 else 4
	else
		face = if n.Z > 0 then 2 else 5
	end
	local layers = faces[face]
	if not layers then
		return base
	end

	local p = cf:PointToObjectSpace(hit.Position)
	local size = entry.size
	local tx = math.clamp(p.X / size.X, -0.5, 0.5)
	local ty = math.clamp(p.Y / size.Y, -0.5, 0.5)
	local tz = math.clamp(p.Z / size.Z, -0.5, 0.5)

	-- u runs left to right and v top to bottom as seen from OUTSIDE the face.
	-- w, h = the size of the face in studs (needed to tile a Texture).
	local u: number, v: number, w: number, h: number
	if face == 5 then -- Front (-Z)
		u, v, w, h = 0.5 - tx, 0.5 - ty, size.X, size.Y
	elseif face == 2 then -- Back (+Z)
		u, v, w, h = 0.5 + tx, 0.5 - ty, size.X, size.Y
	elseif face == 0 then -- Right (+X)
		u, v, w, h = 0.5 - tz, 0.5 - ty, size.Z, size.Y
	elseif face == 3 then -- Left (-X)
		u, v, w, h = 0.5 + tz, 0.5 - ty, size.Z, size.Y
	elseif face == 1 then -- Top (+Y): image top towards the front (-Z). Not checked in Studio.
		u, v, w, h = 0.5 + tx, 0.5 + tz, size.X, size.Z
	else -- Bottom (-Y). Not checked in Studio.
		u, v, w, h = 0.5 + tx, 0.5 - tz, size.X, size.Z
	end

	return blendLayers(layers, u, v, w, h, base)
end

----------------------------------------------------------------------------
-- MATERIAL PATTERNS (v9)
-- Detail made from the part's Material, for surfaces that have no readable texture.
-- Drawn in WORLD space from the two axes that lie in the surface (the pattern does not move
-- with the part). They are patterns, not photos of the real surface.
----------------------------------------------------------------------------

local MORTAR = Vector3.new(0.35, 0.34, 0.32)
local RUST = Vector3.new(0.30, 0.12, 0.04)

local MATERIAL_PATTERN: { [Enum.Material]: string } = {
	[Enum.Material.Brick] = "brick",
	[Enum.Material.Cobblestone] = "cobble",
	[Enum.Material.Pavement] = "cobble",
	[Enum.Material.Concrete] = "speckle",
	[Enum.Material.Granite] = "speckle",
	[Enum.Material.Slate] = "speckle",
	[Enum.Material.Basalt] = "speckle",
	[Enum.Material.Sandstone] = "speckle",
	[Enum.Material.Limestone] = "speckle",
	[Enum.Material.Asphalt] = "speckle",
	[Enum.Material.Pebble] = "speckle",
	[Enum.Material.Salt] = "speckle",
	[Enum.Material.Snow] = "speckle",
	[Enum.Material.Sand] = "speckle",
	[Enum.Material.Ground] = "speckle",
	[Enum.Material.Mud] = "speckle",
	[Enum.Material.Rock] = "rock",
	[Enum.Material.Grass] = "grass",
	[Enum.Material.LeafyGrass] = "grass",
	[Enum.Material.Wood] = "wood",
	[Enum.Material.WoodPlanks] = "planks",
	[Enum.Material.Marble] = "marble",
	[Enum.Material.Metal] = "brushed",
	[Enum.Material.DiamondPlate] = "diamond",
	[Enum.Material.CorrodedMetal] = "rust",
	[Enum.Material.Fabric] = "fabric",
}
-- v12: patterns for the remaining materials. Looked up by name so a missing enum item cannot break anything.
for name, pattern in {
	Plaster = "speckle", Leather = "speckle", Glacier = "speckle", Cardboard = "fabric", Carpet = "fabric",
	ClayRoofTiles = "brick", RoofShingles = "brick", CrackedLava = "rock",
} :: { [string]: string } do
	local ok, item = pcall(function()
		return (Enum.Material :: any)[name]
	end)
	if ok and item then
		MATERIAL_PATTERN[item] = pattern
	end
end

local function hash2(x: number, y: number): number
	local s = math.sin(x * 127.1 + y * 311.7) * 43758.5453
	return s - math.floor(s)
end

local function vnoise(x: number, y: number): number
	local xi, yi = math.floor(x), math.floor(y)
	local xf, yf = x - xi, y - yi
	local u = xf * xf * (3 - 2 * xf)
	local v = yf * yf * (3 - 2 * yf)
	local a, b = hash2(xi, yi), hash2(xi + 1, yi)
	local c, d = hash2(xi, yi + 1), hash2(xi + 1, yi + 1)
	return a + (b - a) * u + (c - a) * v + (a - b - c + d) * u * v
end

-- Smooth noise, 0..1.
local function fbm(x: number, y: number): number
	return (vnoise(x, y) * 0.5 + vnoise(x * 2.03 + 17.3, y * 2.03 + 9.1) * 0.25 + vnoise(x * 4.1 + 3.7, y * 4.1 + 21.9) * 0.125)
		/ 0.875
end

local function proceduralAlbedo(material: Enum.Material, position: Vector3, normal: Vector3, albedo: Vector3): Vector3
	local pattern = MATERIAL_PATTERN[material]
	local strength = look.materialDetail
	if not pattern or strength <= 0 then
		return albedo
	end

	-- the two world axes that lie in the surface
	local ax, ay, az = math.abs(normal.X), math.abs(normal.Y), math.abs(normal.Z)
	local u: number, v: number
	if ay >= ax and ay >= az then
		u, v = position.X, position.Z
	elseif ax >= az then
		u, v = position.Z, position.Y
	else
		u, v = position.X, position.Y
	end
	local scale = look.materialScale
	u, v = u / scale, v / scale

	if pattern == "brick" then
		local row = math.floor(v / 1.5)
		local shifted = u + (row % 2) * 2
		if shifted % 4 < 0.15 or v % 1.5 < 0.15 then
			return albedo:Lerp(MORTAR, 0.7 * strength) -- mortar
		end
		local tint = 0.85 + hash2(math.floor(shifted / 4), row) * 0.3
		return albedo * (1 + (tint - 1) * strength)
	elseif pattern == "cobble" then
		local cu, cv = u / 2, v / 2
		local ci, cj = math.floor(cu), math.floor(cv)
		local fx, fy = cu - ci - 0.5, cv - cj - 0.5
		local edge = math.sqrt(fx * fx + fy * fy) * 2
		if edge > 0.95 then
			return albedo * (1 - 0.55 * strength) -- gap between stones
		end
		local tint = 0.8 + hash2(ci, cj) * 0.4
		return albedo * ((1 + (tint - 1) * strength) * (1 - 0.3 * strength * edge * edge))
	elseif pattern == "speckle" then
		local n = fbm(u * 0.8, v * 0.8)
		local grain = hash2(math.floor(u * 8), math.floor(v * 8))
		return albedo * (1 + ((n - 0.5) * 0.5 + (grain - 0.5) * 0.14) * strength)
	elseif pattern == "rock" then
		local n = fbm(u * 0.5, v * 0.5)
		local crack = hash2(math.floor(u * 3), math.floor(v * 3))
		return albedo * (1 + ((n - 0.5) * 0.9 + (crack - 0.5) * 0.2) * strength)
	elseif pattern == "grass" then
		local n = fbm(u * 1.3, v * 1.3)
		local blades = hash2(math.floor(u * 6), math.floor(v * 6))
		return albedo * (1 + ((n - 0.5) * 0.6 + (blades - 0.5) * 0.3) * strength)
	elseif pattern == "wood" then
		local grain = math.sin(v * 14 + fbm(u * 0.3, v * 0.8) * 8) * 0.5 + 0.5
		return albedo * (1 + (grain - 0.5) * 0.3 * strength)
	elseif pattern == "planks" then
		local plank = math.floor(v)
		if v % 1 < 0.05 then
			return albedo * (1 - 0.5 * strength) -- seam
		end
		local grain = math.sin(v * 18 + fbm(u * 0.25 + plank * 7.3, v * 2) * 7) * 0.5 + 0.5
		local tint = 0.88 + hash2(plank, 3) * 0.24
		return albedo * ((1 + (tint - 1) * strength) * (1 + (grain - 0.5) * 0.25 * strength))
	elseif pattern == "marble" then
		local vein = 1 - math.abs(math.sin(u * 0.7 + v * 0.4 + fbm(u * 0.5, v * 0.5) * 7))
		vein = vein ^ 5
		return albedo * (1 - 0.4 * vein * strength)
	elseif pattern == "brushed" then
		local streak = hash2(math.floor(u * 2), math.floor(v * 40))
		return albedo * (1 + (streak - 0.5) * 0.12 * strength)
	elseif pattern == "diamond" then
		local d = math.abs(u % 1 - 0.5) + math.abs(v % 1 - 0.5)
		return albedo * (1 + (if d < 0.35 then 0.15 else -0.12) * strength)
	elseif pattern == "rust" then
		local n = fbm(u * 0.9, v * 0.9)
		if n > 0.5 then
			return albedo:Lerp(RUST, math.min(1, (n - 0.5) * 2.4) * 0.8 * strength)
		end
		return albedo
	elseif pattern == "fabric" then
		local weave = (math.floor(u * 8) + math.floor(v * 8)) % 2
		return albedo * (1 + (weave - 0.5) * 0.12 * strength)
	end
	return albedo
end

----------------------------------------------------------------------------
-- SKYBOX AND PARTICLE CLOUDS (v9)
----------------------------------------------------------------------------

-- Skybox: the six images of the Sky object. Faces follow Roblox's face names:
-- Ft = -Z, Bk = +Z, Rt = +X, Lf = -X, Up = +Y, Dn = -Y. The orientation of each image has NOT been
-- checked in Studio; renderSkyboxYaw turns the whole box if it looks rotated.
skyboxSample = function(dir: Vector3): Vector3
	local faces = skyFaces :: { [string]: any }
	local x = dir.X * skyCos - dir.Z * skySin
	local y = dir.Y
	local z = dir.X * skySin + dir.Z * skyCos
	local ax, ay, az = math.abs(x), math.abs(y), math.abs(z)
	local name: string
	local u: number
	local v: number
	if ay >= ax and ay >= az then
		name = if y > 0 then "Up" else "Dn"
		u = 0.5 + x / ay * 0.5
		v = 0.5 + z / ay * 0.5
	elseif ax >= az then
		if x > 0 then
			name = "Rt"
			u = 0.5 + z / ax * 0.5
		else
			name = "Lf"
			u = 0.5 - z / ax * 0.5
		end
		v = 0.5 - y / ax * 0.5
	else
		if z < 0 then
			name = "Ft"
			u = 0.5 + x / az * 0.5
		else
			name = "Bk"
			u = 0.5 - x / az * 0.5
		end
		v = 0.5 - y / az * 0.5
	end
	local img = faces[name]
	if not img then
		return look.skyHorizon
	end
	local r, g, b = sampleImage(img, u, v, false)
	local k = look.skyboxBrightness
	return Vector3.new(r * k, g * k, b * k)
end

-- Particle clouds along one camera ray: soft spheres blended far to near. `maxT` is the length of the
-- ray up to the first surface (or the whole ray when it hits the sky).
local function applyVolumes(origin: Vector3, dir: Vector3, maxT: number, color: Vector3): Vector3
	local lit = 0.2 + daylight * 0.6 + (if sunUp then sunDir.Y * 0.5 else 0)
	local out = color
	for _, vol in volumes do
		local oc = origin - vol.pos
		local b = oc:Dot(dir)
		local c = oc:Dot(oc) - vol.radius * vol.radius
		local disc = b * b - c
		if disc > 0 then
			local root = math.sqrt(disc)
			local t0 = math.max(-b - root, 0)
			local t1 = math.min(-b + root, maxT)
			if t1 > t0 then
				local depth = (t1 - t0) / (2 * vol.radius)
				local a = vol.opacity * depth * math.sqrt(depth)
				local glow = vol.glow
				out = out * (1 - a * (1 - glow)) + vol.color * (a * (glow * 3 + (1 - glow) * lit))
			end
		end
	end
	return out
end

local function surfaceInfo(hit: RaycastResult, full: boolean?, dist: number?): (Vector3, number, number)
	pbrN, pbrRough, pbrMetal = nil, nil, nil
	local instance = hit.Instance
	local materialReflect = MATERIAL_REFLECTIVITY[hit.Material] or 0
	-- Terrain first (it is a BasePart too). The colour comes from the table the
	-- main thread sent, because Terrain:GetMaterialColor is not parallel-safe.
	if instance:IsA("Terrain") then
		local base = terrainColors[hit.Material.Name] or GRAY
		return proceduralAlbedo(hit.Material, hit.Position, hit.Normal, base), 0, materialReflect * reflectScale
	end
	if instance:IsA("BasePart") then
		local albedo = toLinear(instance.Color)
		local entry = textureEntries[instance]
		if entry then
			local pbr = entry.pbr
			if pbr and full and pbrOn then
				-- v13.8: triplanar PBR maps (only for the hits that really get lit, not for probe / gather rays)
				local a, n, r, m = Pbr.Shade(pbr, instance.CFrame, hit.Position, hit.Normal, dist or 0, pbrSettings, entry.color or albedo)
				albedo = a
				pbrN, pbrRough, pbrMetal = n, r, m
			else
				albedo = texturedAlbedo(entry, instance, hit, albedo)
			end
		else
			-- no readable texture: detail made from the Material
			albedo = proceduralAlbedo(hit.Material, hit.Position, hit.Normal, albedo)
		end
		return albedo, instance.Transparency, math.max(instance.Reflectance, materialReflect) * reflectScale
	end
	return GRAY, 0, 0
end

local function randomUnitVector(): Vector3
	for _ = 1, 8 do
		local v = Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1)) -- always white: rejection sampling
		local length = v.Magnitude
		if length > 0.0001 and length <= 1 then
			return v / length
		end
	end
	return Vector3.yAxis
end

local function cosineSample(normal: Vector3): Vector3
	local u1 = rnd()
	local u2 = rnd()
	local r = math.sqrt(u1)
	local phi = 2 * math.pi * u2
	local helper = if math.abs(normal.X) > 0.9 then Vector3.yAxis else Vector3.xAxis
	local tangent = normal:Cross(helper).Unit
	local bitangent = normal:Cross(tangent)
	return tangent * (r * math.cos(phi)) + bitangent * (r * math.sin(phi)) + normal * math.sqrt(math.max(0, 1 - u1))
end

-- Direction to a random point of the sun disc (soft shadows).
local function sunJitter(softness: number): Vector3
	if softness <= 0 then
		return sunDir
	end
	if not useBlue then
		return (sunDir + randomUnitVector() * softness).Unit
	end
	local r = math.sqrt(rnd()) * softness
	local phi = 2 * math.pi * rnd()
	return (sunDir + sunT * (r * math.cos(phi)) + sunB * (r * math.sin(phi))).Unit
end

----------------------------------------------------------------------------
-- MODE 2: RAY TRACING (Whitted style, deterministic)
----------------------------------------------------------------------------
local function traceRay(origin: Vector3, dir: Vector3, depth: number, maxDepth: number, maxDist: number): Vector3
	local hit = castScene(origin, dir * maxDist, if depth == 0 then "primary" else "bounce")
	if depth == 0 then
		primaryT = if hit then (hit.Position - origin).Magnitude else maxDist
		rtNormal = Vector3.zero -- v14: a miss has no surface
	end
	if not hit then
		return skyColor(dir) + sunGlow(dir)
	end

	local albedo, transparency, reflectivity = surfaceInfo(hit, pbrOn, (hit.Position - origin).Magnitude * (1 + depth * 2))
	-- v13.8 PBR: shading normal, metal reduces the diffuse colour and raises the reflection
	local wN, wMetal, wTint = pbrN, 0, albedo
	if wN ~= nil then
		wMetal = pbrMetal or 0
		albedo = wTint * (1 - wMetal)
		reflectivity = math.max(reflectivity, (0.04 + 0.86 * wMetal) * reflectScale)
	end
	if diag.on then
		local n = hit.Material.Name
		diag.hitsByMaterial[n] = (diag.hitsByMaterial[n] or 0) + 1
	end
	local normal = wN or hit.Normal
	local position = hit.Position
	if depth == 0 then
		rtNormal = normal -- v14
	end

	local color = albedo * skyColor(normal) * look.ambient
	if sunUp then
		local facing = normal:Dot(sunDir)
		if facing > 0 then
			-- v14: smooth shadows = the lit fraction of the sun disc (deterministic pattern in this mode)
			local vis = 1
			if look.shadows then
				if smoothOn then
					vis = Pbr.SmoothShadow(position + normal * EPS, sunDir, smoothR, smoothN, maxDist, castBlocked, nil, sunT, sunB)
				elseif castShadow(position + normal * EPS, sunDir * maxDist) then
					vis = 0
				end
			end
			if vis > 0 then
				color += albedo * sunColorNow * (facing * vis)
			end
		end
	end
	if hit.Material == Enum.Material.Neon then
		color += albedo * (look.neon * 0.4)
	end

	if reflectivity > 0.01 and depth < maxDepth then
		local cosTheta = math.max(0, -dir:Dot(normal))
		local fresnel = math.min(1, reflectivity + (1 - reflectivity) * (1 - cosTheta) ^ 5)
		local reflected = dir - 2 * dir:Dot(normal) * normal
		local reflectedColor = traceRay(position + normal * EPS, reflected, depth + 1, maxDepth, maxDist)
		if wMetal > 0 then
			reflectedColor = reflectedColor * Vector3.one:Lerp(wTint, wMetal) -- metals tint their reflections
		end
		color = color:Lerp(reflectedColor, fresnel)
	end

	if transparency > 0.02 and depth < maxDepth then
		-- Refraction (Snell's law): a ray that goes into a see-through part bends,
		-- and when it comes out on the far side (it hits the BACK of the part) it bends again and passes at once.
		local behindOrigin, behindDir = position + dir * EPS, dir
		local exiting = false
		local ior = if look.refraction then materialIor(hit.Material) else 1
		if ior > 1.0001 then
			local geoN = hit.Normal
			exiting = dir:Dot(geoN) > 0
			local sideN = if exiting then -geoN else geoN
			local cosI = -dir:Dot(sideN)
			local eta = if exiting then ior else 1 / ior
			local k = 1 - eta * eta * (1 - cosI * cosI)
			if k > 0 then
				behindDir = (dir * eta + sideN * (eta * cosI - math.sqrt(k))).Unit
				behindOrigin = position + behindDir * EPS
			else
				-- total internal reflection: the ray stays inside
				behindDir = dir + sideN * (2 * cosI)
				behindOrigin = position + sideN * EPS
			end
		end
		local behind = traceRay(behindOrigin, behindDir, depth + 1, maxDepth, maxDist)
		if look.glassTint > 0 and not exiting then
			behind = behind * Vector3.one:Lerp(albedo, look.glassTint) -- the part colours the light once, when it goes in
		end
		if exiting then
			color = behind
		else
			color = color:Lerp(behind, transparency)
		end
	end

	return color
end

----------------------------------------------------------------------------
-- MATERIAL REFRACTION
-- A small IOR lookup for transparent Roblox materials. Refraction is independent
-- of the lighting mode and is enabled through the general renderRefraction setting.
----------------------------------------------------------------------------
local MATERIAL_IOR: { [string]: number } = {
    Glass = 1.5,
    Water = 1.33,
    Ice = 1.31,
    Glacier = 1.31,
}

materialIor = function(material: Enum.Material): number
    return MATERIAL_IOR[material.Name] or 1
end

-- v14: how much of the sun reaches `origin` (a colour: white = free, black = blocked).
--   smooth shadows ON : the mean over several rays across the sun disc (Pbr.SmoothShadow),
--                       always aimed around sunDir (the caller must NOT jitter the direction as well)
--   smooth shadows OFF: the old single ray towards `toSun`
local function sunVisibility(origin: Vector3, toSun: Vector3, dist: number): Vector3
	if smoothOn then
		return Vector3.one * Pbr.SmoothShadow(origin, sunDir, smoothR, smoothN, dist, castBlocked, rnd, sunT, sunB)
	end
	if castShadow(origin, toSun * dist) then
		return Vector3.zero
	end
	return Vector3.one
end

----------------------------------------------------------------------------
-- MODE 3: PATH TRACING (Monte Carlo, one noisy sample per call)
----------------------------------------------------------------------------
local function tracePath(origin: Vector3, dir: Vector3, maxBounces: number, maxDist: number): Vector3
	local radiance = Vector3.zero
	local throughput = Vector3.one
	local seesSunDirectly = true
	local bounces = 0
	local guard = 0
	local rayOrigin = origin
	local rayDir = dir
	local softness = look.sunSoftness
	local travelled = 0
	gHas = false

	while bounces <= maxBounces and guard < maxBounces + 12 do
		guard += 1
		local hit = castScene(rayOrigin, rayDir * maxDist, if guard == 1 then "primary" else "bounce")
		if guard == 1 then
			primaryT = if hit then (hit.Position - rayOrigin).Magnitude else maxDist
		end

		if not hit then
			local sky = skyColor(rayDir)
			if seesSunDirectly then
				sky += sunGlow(rayDir)
			end
			radiance += throughput * sky
			break
		end
		travelled += (hit.Position - rayOrigin).Magnitude

		local albedo, transparency, reflectivity = surfaceInfo(hit, pbrOn, travelled)
		local tintColor = albedo
		-- v13.8 PBR: copy at once (surfaceInfo resets these on the next call)
		local sn: Vector3? = pbrN
		local pbrR, pbrM = pbrRough, pbrMetal
		if diag.on then
			local n = hit.Material.Name
			diag.hitsByMaterial[n] = (diag.hitsByMaterial[n] or 0) + 1
		end
		local normal = hit.Normal -- geometric normal: ray offsets, sidedness
		local position = hit.Position
		local pbrHit = sn ~= nil
		local shadeN: Vector3 = sn or normal -- shading normal (normal map); equals `normal` without PBR

		-- v13.8 PBR: roughness / metalness of the maps (also in the Classic and Realtime engines)
		local roughV, metalV = 0, 0
		if pbrHit then
			roughV = pbrR or 0.7
			metalV = pbrM or 0
			albedo = tintColor * (1 - metalV)
			reflectivity = math.max(reflectivity, (0.04 + 0.86 * metalV) * reflectScale)
		end

		-- Look up the index of refraction only for transparent hits.
		local ior = 1
		if transparency > 0.02 and look.refraction then
			ior = materialIor(hit.Material)
		end
		local refracts = look.refraction and ior > 1.0001
		-- A ray that hits the BACK of a surface is inside the part (glass block, water...).
		-- sideN is the normal on the side the ray comes from.
		local inside = refracts and rayDir:Dot(normal) > 0
		local sideN = if inside then -normal else normal

		local fresnel = 0
		if reflectivity > 0.01 then
			local cosTheta = math.max(0, -rayDir:Dot(sideN))
			fresnel = math.min(1, reflectivity + (1 - reflectivity) * (1 - cosTheta) ^ 5)
		end

		-- v13.8 Ultra: the sun's specular highlight is evaluated analytically (Cook-Torrance GGX) once per hit.
		-- The mirror ray below then does not count the sun disc again (seesSunDirectly = false for these hits).
		if ultraOn and pbrHit and sunUp and transparency <= 0.02 and not inside and shadeN:Dot(sunDir) > 0 and normal:Dot(sunDir) > 0 then
			local _, spec = Pbr.EvaluateUltra(tintColor, roughV, metalV, shadeN, -rayDir, sunDir, sunColorNow)
			if spec.X + spec.Y + spec.Z > 0.002 then
				local vis = Vector3.one
				if look.shadows then
					vis = sunVisibility(position + normal * EPS, sunDir, maxDist)
				end
				radiance += throughput * spec * vis
			end
		end

		if fresnel > 0 and rnd() < fresnel then
			-- mirror reflection (glass reflects too)
			local mirrorN = if pbrHit and not inside then shadeN else sideN -- v13.8: reflect in the bumped normal
			local mirrored = rayDir - 2 * rayDir:Dot(mirrorN) * mirrorN
			if mirrored:Dot(sideN) <= 0.02 then
				mirrored = rayDir - 2 * rayDir:Dot(sideN) * sideN -- bump pointed below the surface: plain mirror
			end
			rayDir = mirrored
			rayOrigin = position + sideN * EPS
			seesSunDirectly = not (ultraOn and pbrHit)
			if pbrHit then
				if roughV > 0.03 then
					-- glossy reflection: blur the mirror direction by the material roughness
					-- (PBR maps: alpha = roughness^2, the usual perceptual mapping)
					local blurAmount = if pbrHit then roughV * roughV * 1.2 else roughV * 0.6
					local blurred = rayDir + randomUnitVector() * blurAmount
					if blurred.Magnitude > 1e-4 then
						blurred = blurred.Unit
						if blurred:Dot(sideN) > 0.02 then
							rayDir = blurred
						end
					end
					seesSunDirectly = roughV < 0.25 and not (ultraOn and pbrHit)
				end
				if metalV > 0 then
					throughput *= Vector3.one:Lerp(tintColor, metalV) -- metals tint their reflections
				end
			end
		elseif transparency > 0.02 and (rnd() < transparency or (refracts and inside)) then
			-- the light goes through (optionally tinted by the glass)
			if refracts then
				-- Refraction (Snell's law). Entering: air -> material. Leaving: material -> air.
				local cosI = -rayDir:Dot(sideN)
				local eta = if inside then ior else 1 / ior
				local k = 1 - eta * eta * (1 - cosI * cosI)
				if k > 0 then
					rayDir = (rayDir * eta + sideN * (eta * cosI - math.sqrt(k))).Unit
					rayOrigin = position + rayDir * EPS
				else
					-- total internal reflection: the ray stays inside
					rayDir = rayDir + sideN * (2 * cosI)
					rayOrigin = position + sideN * EPS
					continue
				end
			else
				rayOrigin = position + rayDir * EPS
			end
			-- A refracting part colours the light once, when it goes in.
			if not (refracts and inside) then
				local tintAmount = look.glassTint
				if tintAmount > 0 then
					throughput *= Vector3.one:Lerp(tintColor, tintAmount)
				end
			end
			continue
		else
			if hit.Material == Enum.Material.Neon then
				-- a listed Neon part was already counted by next event estimation at the previous diffuse hit
				if not (neeOn and emitterSet[hit.Instance] and not seesSunDirectly) then
					radiance += throughput * albedo * look.neon
				end
				if not gHas then
					-- an emitter seen directly: demodulate by its colour, zero normal = "not a lit surface"
					gHas = true
					gD = throughput * Vector3.new(math.max(albedo.X, 0.02), math.max(albedo.Y, 0.02), math.max(albedo.Z, 0.02))
					gN = Vector3.zero
					gDepth = travelled
				end
				break
			end

			-- first diffuse surface: remember it for the denoiser (v11)
			if not gHas then
				gHas = true
				gD = throughput * Vector3.new(math.max(albedo.X, 0.02), math.max(albedo.Y, 0.02), math.max(albedo.Z, 0.02))
				gN = shadeN -- v13.8: the denoiser must not blur away the normal-map lighting
				gDepth = travelled
			end

			if sunUp then
				local toSun = if smoothOn then sunDir else sunJitter(softness) -- v14: smooth shadows replace the jitter
				local facing = shadeN:Dot(toSun)
				if facing > 0 and (not pbrHit or normal:Dot(toSun) > -0.1) then
					-- visibility of the sun: white when clear, black when blocked
					local vis = Vector3.one
					if look.shadows then
						vis = sunVisibility(position + normal * EPS, toSun, maxDist)
					end
					radiance += throughput * albedo * sunColorNow * vis * facing
				end
			end
			if neeOn then
				radiance += throughput * albedo * sampleNeon(position, shadeN)
			end
			if probesOn then
				local bounced = probeIrradiance(position, normal)
				if bounced then
					radiance += throughput * albedo * bounced
					break
				end
			end
			throughput *= albedo
			rayDir = cosineSample(shadeN)
			if pbrHit and rayDir:Dot(normal) <= 0.02 then
				rayDir = cosineSample(normal) -- the bumped hemisphere dipped below the surface
			end
			rayOrigin = position + normal * EPS
			seesSunDirectly = false

			if bounces >= 2 then
				local survive = math.clamp(math.max(throughput.X, throughput.Y, throughput.Z), 0.05, 0.95)
				if rnd() > survive then
					break
				end
				throughput /= survive
			end
		end
		bounces += 1
	end

	return radiance
end

----------------------------------------------------------------------------
-- PIXELS
----------------------------------------------------------------------------

-- Direction of the camera ray through pixel position (px, py). Floats: (0.5, 0.5) is
-- the centre of the top-left pixel.
local function pixelDirection(px: number, py: number): Vector3
	local u = (px / width * 2 - 1) * tanHalf * aspect
	local v = (1 - py / height * 2) * tanHalf
	return (camLook + camRight * u + camUp * v).Unit
end

-- 0..1 brightness factor of the dark corners. Pure function (the main thread uses it too).
local function vignetteFactor(lk: Look, x: number, y: number, w: number, h: number): number
	local amount = lk.vignette
	if amount <= 0 then
		return 1
	end
	local nx = (x + 0.5) / w * 2 - 1
	local ny = (y + 0.5) / h * 2 - 1
	return math.max(0, 1 - amount * (nx * nx + ny * ny) * 0.5)
end

local function curve(x: number, tonemap: string): number
	if tonemap == "ACES" then
		return math.clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0, 1)
	elseif tonemap == "Reinhard" then
		return x / (1 + x)
	end
	return 1 - math.exp(-x)
end

-- Linear light colour -> three bytes (0..255). Exposure, saturation, tone map, gamma, contrast.
-- Pure function (the main thread uses it for the final picture of a still render).
local function finish(r: number, g: number, b: number, lk: Look, vignette: number): (number, number, number)
	local e = lk.exposure * vignette
	r, g, b = math.max(r, 0) * e, math.max(g, 0) * e, math.max(b, 0) * e
	local sat = lk.saturation
	if sat ~= 1 then
		local luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
		r = math.max(0, luma + (r - luma) * sat)
		g = math.max(0, luma + (g - luma) * sat)
		b = math.max(0, luma + (b - luma) * sat)
	end
	local tonemap = lk.tonemap
	local inverse = 1 / 2.2
	r = curve(r, tonemap) ^ inverse
	g = curve(g, tonemap) ^ inverse
	b = curve(b, tonemap) ^ inverse
	local contrast = lk.contrast
	if contrast ~= 1 then
		r = math.clamp((r - 0.5) * contrast + 0.5, 0, 1)
		g = math.clamp((g - 0.5) * contrast + 0.5, 0, 1)
		b = math.clamp((b - 0.5) * contrast + 0.5, 0, 1)
	end
	return math.floor(math.clamp(r, 0, 1) * 255 + 0.5),
		math.floor(math.clamp(g, 0, 1) * 255 + 0.5),
		math.floor(math.clamp(b, 0, 1) * 255 + 0.5)
end

----------------------------------------------------------------------------
-- PUBLIC FUNCTIONS (used by RenderWorker and by the Renderer)
----------------------------------------------------------------------------

function TraceCore.Seed(seed: number)
	rng = Random.new(seed)
end

-- A random number 0..1 from this worker's generator (the worker jitters its samples with it).
function TraceCore.Jitter(): number
	return rng:NextNumber()
end

-- Colours of the terrain materials, material NAME -> linear colour.
function TraceCore.SetTerrainColors(colors: { [string]: Vector3 })
	terrainColors = colors
end

-- Sun direction -> all values derived from it.
applySun = function(sun: Vector3)
	sunDir = sun
	sunUp = sunDir.Y > 0.02
	sunColorNow = SUN_COLOR * (math.clamp(sunDir.Y * 5, 0, 1) * look.sunIntensity)
	sunLow = 1 - math.clamp(sunDir.Y * 4, 0, 1)
	if look.sunTint then
		sunColorNow *= Vector3.one:Lerp(Vector3.new(1.0, 0.52, 0.22), sunLow) -- the low sun is orange
	end
	daylight = math.clamp(sunDir.Y * 4 + 0.35, 0.04, 1)
	local helper = if math.abs(sunDir.X) > 0.9 then Vector3.yAxis else Vector3.xAxis
	sunT = sunDir:Cross(helper).Unit
	sunB = sunDir:Cross(sunT)
end

-- Take the snapshot of camera, sun, filter and look for the coming pass.
-- The realtime engine calls this every frame with the newest camera.
function TraceCore.Setup(s: Setup)
	width, height = s.width, s.height
	passBounces, passDistance = s.bounces, s.distance
	look = s.look
	reflectScale = if look.reflections then look.reflectivity else 0

	local cf = s.cf
	camPos = cf.Position
	camRight = cf.RightVector
	camUp = cf.UpVector
	camLook = cf.LookVector
	local yaw = math.rad(look.skyboxYaw)
	skyCos, skySin = math.cos(yaw), math.sin(yaw)
	if #volumes > 1 then
		for _, vol in volumes do
			vol.dist = (vol.pos - camPos).Magnitude
		end
		table.sort(volumes, function(a: any, b: any)
			return a.dist > b.dist -- far to near
		end)
	end
	tanHalf = math.tan(math.rad(s.fov) / 2) -- FieldOfView is the VERTICAL angle
	aspect = width / height

	applySun(s.sunDir)
	useBlue = look.blue
	if useBlue and not blueBuilt then
		buildBlueNoise()
	end
	neeOn = look.nee and #emitters > 0
	probesOn = look.probes and buffer.len(probeBuf) > 0

	-- v13.8 PBR
	pbrOn = look.pbr == true
	if pbrOn then
		pbrSettings.normal = look.pbrNormal or 1
		pbrSettings.rough = look.pbrRough or 1
		pbrSettings.flipG = look.pbrFlipG == true
		pbrSettings.sharp = look.pbrSharp or 4
		pbrSettings.mip = look.pbrMip ~= false
		pbrSettings.pixel = 2 * tanHalf / height
	end
	ultraOn = pbrOn and look.pbrUltra == true
	pbrSettings.ultra = ultraOn

	-- v14 smooth sun shadows (off unless the look asks for them)
	smoothOn = look.smoothShadows == true and look.shadows
	smoothN = math.max(1, math.floor(look.smoothSamples or 4))
	smoothR = look.sunRadius or 0.05

	applyIgnore(s.ignore) -- v13: only touches the filter (and synchronizes) when the list changed

	-- Depth of field (still renders only): lens radius and focus distance.
	lensRadius = look.aperture
	if lensRadius > 0 then
		if look.focus > 0 then
			focusDistance = look.focus
		else
			local hit = castScene(camPos, camLook * passDistance, "setup")
			focusDistance = if hit then (hit.Position - camPos).Magnitude else 60
		end
	end
end

-- Ray tracing: colour (linear light) at pixel position (px, py), floats.
function TraceCore.TraceAt(px: number, py: number): Vector3
	lastWasPath = false
	local direction = pixelDirection(px, py)
	primaryT = passDistance
	local color = traceRay(camPos, direction, 0, passBounces, passDistance)
	if #volumes > 0 then
		color = applyVolumes(camPos, direction, primaryT, color)
	end
	if look.fog then
		color = fogApply(color, camPos, direction, primaryT)
	end
	return color
end

-- Path tracing: ONE random sample (linear light) at pixel position (px, py), already
-- firefly-clamped. The caller chooses the position (and jitters it).
function TraceCore.PathSample(px: number, py: number, sampleIndex: number?): Vector3
	lastWasPath = true
	bnX, bnY, bnIdx, bnDim = math.floor(px), math.floor(py), sampleIndex or 0, 0
	local direction = pixelDirection(px, py)
	local origin = camPos
	if lensRadius > 0 then
		-- thin lens: every ray through the same point at the focus distance
		local focal = camPos + direction * (focusDistance / math.max(0.05, direction:Dot(camLook)))
		local radius = lensRadius * math.sqrt(rnd())
		local angle = 2 * math.pi * rnd()
		origin = camPos + camRight * (radius * math.cos(angle)) + camUp * (radius * math.sin(angle))
		direction = (focal - origin).Unit
	end
	primaryT = passDistance
	local sample = tracePath(origin, direction, passBounces, passDistance)
	if #volumes > 0 then
		sample = applyVolumes(origin, direction, primaryT, sample)
	end
	if look.fog then
		sample = fogApply(sample, origin, direction, primaryT)
	end
	local clamp = look.firefly
	if diag.on and (sample.X > clamp or sample.Y > clamp or sample.Z > clamp) then diag.fireflyClamped += 1 end
	return Vector3.new(math.min(sample.X, clamp), math.min(sample.Y, clamp), math.min(sample.Z, clamp))
end

-- Tone-map one colour and store it as RGBA (4 bytes) at pixel `index`. x, y = the pixel (for the vignette).
function TraceCore.WritePixel(target: buffer, index: number, color: Vector3, x: number, y: number)
	if diag.on and (color.X ~= color.X or color.Y ~= color.Y or color.Z ~= color.Z or color.Magnitude == math.huge) then diag.nonFinite += 1 end
	local r, g, b = finish(color.X, color.Y, color.Z, look, vignetteFactor(look, x, y, width, height))
	buffer.writeu32(target, index * 4, r + g * 256 + b * 65536 + 255 * 16777216)
end

-- v14: the unit surface normal seen by the LAST TraceAt / PathSample (zero = sky / no surface). Path tracing:
-- the first diffuse surface of the path (like the G-buffer). Used to send a normal buffer for the Bilateral denoiser.
function TraceCore.GetNormal(): Vector3
	if lastWasPath then
		return if gHas then gN else Vector3.zero
	end
	return rtNormal
end

-- v14.1: distance from the camera to the surface seen by the LAST TraceAt / PathSample (0 = sky / no surface).
-- Used to send a depth buffer for the Bilateral denoiser.
function TraceCore.GetDepth(): number
	if lastWasPath then
		return if gHas then gDepth else 0
	end
	return if rtNormal.Magnitude > 0.5 then primaryT else 0
end

-- v9: the six skybox images { Bk = {w, h, data}, ... } (data = RGBA bytes as a string), or an empty table = no skybox.
function TraceCore.SetSky(sky: any)
	if sky == nil or next(sky) == nil then
		skyFaces = nil
		return
	end
	local faces: { [string]: any } = {}
	for name, data in sky do
		faces[name] = { w = data.w, h = data.h, buf = buffer.fromstring(data.data) }
	end
	skyFaces = faces
end

-- v9: particle clouds { { pos, radius, color (linear), opacity, glow }, ... }
function TraceCore.SetVolumes(list: any)
	volumes = list or {}
end


-- v11 ------------------------------------------------------------------------------------------
-- ONE path sample for the denoiser: returns the DEMODULATED light L (radiance / D). The matching
-- G-buffer values of that sample are read with GetG(): D (throughput * albedo at the first diffuse
-- hit), the surface normal (zero = sky / emitter) and the distance along the camera ray.
-- Fog is NOT applied here (the post stage does it from the depth).
function TraceCore.PathSampleG(px: number, py: number, sampleIndex: number?): Vector3
	bnX, bnY, bnIdx, bnDim = math.floor(px), math.floor(py), sampleIndex or 0, 0
	local direction = pixelDirection(px, py)
	primaryT = passDistance
	local radiance = tracePath(camPos, direction, passBounces, passDistance)
	if #volumes > 0 then
		radiance = applyVolumes(camPos, direction, primaryT, radiance)
	end
	local clamp = look.firefly
	local m = math.max(radiance.X, radiance.Y, radiance.Z)
	if m > clamp then
		if diag.on then diag.fireflyClamped += 1 end
		radiance *= clamp / m
	end
	local d = if gHas then gD else Vector3.one
	d = Vector3.new(math.max(d.X, 0.001), math.max(d.Y, 0.001), math.max(d.Z, 0.001))
	gOutD = d
	gOutN = if gHas then gN else Vector3.zero
	gOutDepth = if gHas then gDepth else passDistance
	return Vector3.new(radiance.X / d.X, radiance.Y / d.Y, radiance.Z / d.Z)
end

function TraceCore.GetG(): (Vector3, Vector3, number)
	return gOutD, gOutN, gOutDepth
end

-- One G record = 32 bytes: L (3 f32), D (3 f32), normal (3 x int8 + pad), depth (f32).
TraceCore.G_STRIDE = 32
function TraceCore.WriteG(target: buffer, index: number, light: Vector3, d: Vector3, n: Vector3, depth: number)
	local o = index * 32
	buffer.writef32(target, o, light.X)
	buffer.writef32(target, o + 4, light.Y)
	buffer.writef32(target, o + 8, light.Z)
	buffer.writef32(target, o + 12, d.X)
	buffer.writef32(target, o + 16, d.Y)
	buffer.writef32(target, o + 20, d.Z)
	buffer.writei8(target, o + 24, math.floor(n.X * 127 + 0.5))
	buffer.writei8(target, o + 25, math.floor(n.Y * 127 + 0.5))
	buffer.writei8(target, o + 26, math.floor(n.Z * 127 + 0.5))
	buffer.writei8(target, o + 27, 0)
	buffer.writef32(target, o + 28, depth)
end

-- Sub-pixel jitter (0..1, 0..1) of a sample. Blue noise when enabled, otherwise white.
function TraceCore.PixelJitter(ix: number, iy: number, sampleIndex: number): (number, number)
	if useBlue and blueBuilt then
		local d1, d2 = BN_DIMS + 1, BN_DIMS + 2
		local u = blue[((iy + DIM_OY[d1]) % BN) * BN + (ix + DIM_OX[d1]) % BN + 1] + sampleIndex * DIM_A[1]
		local v = blue[((iy + DIM_OY[d2]) % BN) * BN + (ix + DIM_OX[d2]) % BN + 1] + sampleIndex * DIM_A[2]
		return u - math.floor(u), v - math.floor(v)
	end
	return rng:NextNumber(), rng:NextNumber()
end

-- Environment for code that only needs fog / sun (the post Actors): look + sun direction.
function TraceCore.SetEnvironment(lk: Look, sun: Vector3)
	look = lk
	applySun(sun)
end

-- Ignore list (for rays cast outside Setup, e.g. fog shadows in the post Actors).
function TraceCore.SetIgnore(list: { Instance })
	applyIgnore(list)
end

function TraceCore.CastShadow(origin: Vector3, direction: Vector3): RaycastResult?
	return castShadow(origin, direction)
end

-- Fog on a finished colour (linear light) along a ray of length t.
function TraceCore.FogApply(color: Vector3, origin: Vector3, dir: Vector3, t: number): Vector3
	return fogApply(color, origin, dir, t)
end

function TraceCore.FogTransmittance(origin: Vector3, dir: Vector3, t: number): number
	return math.exp(-fogOptical(origin, dir, t))
end

-- Fog scattering marched along a ray (sun with shadows, ambient, glow of the nearest Neon parts).
-- Returns the light that reaches `origin` (to be ADDED to color * transmittance). `u` = jitter 0..1.
function TraceCore.FogMarch(origin: Vector3, dir: Vector3, tmax: number, steps: number, u: number): Vector3
	local tt = math.min(tmax, look.fogMax)
	if tt <= 0.01 or steps < 1 then
		return Vector3.zero
	end
	local dt = tt / steps
	local ambient = look.fogColor * (daylight * 0.8)
	local phase = if sunUp then fogPhase(dir:Dot(sunDir)) * 0.1 * look.fogSun else 0
	local glowScale = look.neon * look.fogGlow
	local lights = math.min(4, #emitters)
	local sum = Vector3.zero
	for k = 1, steps do
		local s = (k - 1 + u) * dt
		local p = origin + dir * s
		local density = look.fogDensity * math.exp(-math.clamp(look.fogFalloff * (p.Y - look.fogBase), -30, 30))
		if density > 1e-6 then
			local trans = math.exp(-fogOptical(origin, dir, s))
			local light = ambient
			if sunUp and not castShadow(p, sunDir * 400) then
				light += sunColorNow * phase
			end
			if glowScale > 0 then
				for i = 1, lights do
					local e = emitters[i]
					local d = e.pos - p
					light += e.color * (glowScale * e.area * 0.5 / (12.57 * d:Dot(d) + 4))
				end
			end
			sum += light * (density * trans * dt)
		end
	end
	return sum
end

-- Is a probe position inside a solid part? (then its rays only see the inside of the part)
local overlapBroken = false
function TraceCore.InsideSolid(position: Vector3): boolean
	if overlapBroken then
		return false
	end
	local ok, parts = pcall(function()
		return Workspace:GetPartBoundsInRadius(position, 0.3, overlap)
	end)
	if not ok then
		overlapBroken = true
		return false
	end
	for _, part in parts :: { BasePart } do
		if part.Transparency < INVISIBLE and not part:IsA("Terrain") then
			return true
		end
	end
	return false
end

-- Shoot `rays` rays from probe slot `slot` (cell cx, cy, cz) and blend them into the slot.
local FACE_DIR = { Vector3.xAxis, -Vector3.xAxis, Vector3.yAxis, -Vector3.yAxis, Vector3.zAxis, -Vector3.zAxis }
function TraceCore.ProbeUpdate(slot: number, cx: number, cy: number, cz: number, rays: number, hysteresis: number, rayLength: number)
	local o = slot * PS * 4
	local sp = probeSpacing
	if buffer.readf32(probeBuf, o) ~= cx or buffer.readf32(probeBuf, o + 4) ~= cy or buffer.readf32(probeBuf, o + 8) ~= cz then
		buffer.fill(probeBuf, o, 0, PS * 4)
		buffer.writef32(probeBuf, o, cx)
		buffer.writef32(probeBuf, o + 4, cy)
		buffer.writef32(probeBuf, o + 8, cz)
	end
	local center = Vector3.new((cx + 0.5) * sp, (cy + 0.5) * sp, (cz + 0.5) * sp)
	if TraceCore.InsideSolid(center) then
		buffer.writef32(probeBuf, o + 12, 0)
		return
	end
	local fresh = buffer.readf32(probeBuf, o + 12) < 0.5
	local rate = 1 - hysteresis
	for _ = 1, rays do
		local dir = randomUnitVector()
		local hit = castScene(center, dir * rayLength, "probe")
		local light: Vector3
		if not hit then
			light = skyColor(dir)
		else
			local albedo = surfaceInfo(hit)
			if hit.Material == Enum.Material.Neon then
				light = albedo * look.neon
			else
				local n, pos = hit.Normal, hit.Position
				local incident = Vector3.zero
				if sunUp then
					local facing = n:Dot(sunDir)
					if facing > 0 and (not look.shadows or not castShadow(pos + n * EPS, sunDir * rayLength)) then
						incident += sunColorNow * facing
					end
				end
				if neeOn then
					incident += sampleNeon(pos, n)
				end
				local bounced = probeIrradiance(pos, n)
				if bounced then
					incident += bounced
				end
				light = albedo * incident
			end
		end
		light = Vector3.new(math.min(light.X, 20), math.min(light.Y, 20), math.min(light.Z, 20))
		for face = 1, 6 do
			local w = math.max(0, dir:Dot(FACE_DIR[face]))
			if w > 0 or fresh then
				local c = o + (4 + (face - 1) * 3) * 4
				local step = if fresh then 1 else math.min(1, rate * w * 4 / rays)
				buffer.writef32(probeBuf, c, buffer.readf32(probeBuf, c) + (light.X - buffer.readf32(probeBuf, c)) * step)
				buffer.writef32(probeBuf, c + 4, buffer.readf32(probeBuf, c + 4) + (light.Y - buffer.readf32(probeBuf, c + 4)) * step)
				buffer.writef32(probeBuf, c + 8, buffer.readf32(probeBuf, c + 8) + (light.Z - buffer.readf32(probeBuf, c + 8)) * step)
			end
		end
		fresh = false
	end
	buffer.writef32(probeBuf, o + 12, 1)
end

-- Copy of one slot as a record (23 floats, slot index first) for the main thread.
function TraceCore.ProbeRecord(slot: number): string
	if slot < 0 or (slot + 1) * PS * 4 > buffer.len(probeBuf) then
		return "" -- v14.4: a slot of an older, bigger grid (the grid changed since): nothing to report
	end
	local out = buffer.create((PS + 1) * 4)
	buffer.writef32(out, 0, slot)
	buffer.copy(out, 4, probeBuf, slot * PS * 4, PS * 4)
	return buffer.readstring(out, 0, (PS + 1) * 4)
end
TraceCore.PROBE_FLOATS = PS

TraceCore.Finish = finish
TraceCore.Vignette = vignetteFactor

-- v8: take the texture library the main thread built (see Renderer, section 7.18).
--   lib.images = { { w, h, data = string of RGBA bytes }, ... }
--   lib.parts  = { { inst, size, color = Vector3?, layers = { { face, img, tint, alpha,
--                    tiled, su, sv, ou, ov }, ... }? }, ... }   (layers: lowest ZIndex first)
-- The images are turned into buffers here, once per library.
function TraceCore.SetTextures(lib: any)
	local images: { [number]: ImageData } = {}
	for index, raw in lib.images do
		images[index] = { w = raw.w, h = raw.h, buf = buffer.fromstring(raw.data) }
	end

	local entries: { [Instance]: TexEntry } = {}
	local pbrMaps: { [number]: Pbr.Map } = {}
	for _, raw in lib.parts do
		local entry: TexEntry = { size = raw.size, color = raw.color, faces = nil, ball = raw.ball == true, pbr = nil }
		if raw.pbr then
			-- v13.8: the PBR maps get a mip chain (built once per library, shared by parts that use the same image)
			local pr = raw.pbr
			local function mapOf(index: number?): Pbr.Map?
				if not index then
					return nil
				end
				local built = pbrMaps[index]
				if not built then
					local img = images[index]
					if not img then
						return nil
					end
					built = Pbr.BuildMap(img.w, img.h, img.buf)
					pbrMaps[index] = built
				end
				return built
			end
			entry.pbr = { c = mapOf(pr.c), n = mapOf(pr.n), r = mapOf(pr.r), m = mapOf(pr.m), tint = pr.tint, tile = math.max(pr.tile, 0.01) }
		end
		if raw.layers then
			local faces: { [number]: { Layer } } = {}
			for _, l in raw.layers do
				local img = images[l.img]
				if img then
					local list = faces[l.face]
					if not list then
						list = {}
						faces[l.face] = list
					end
					table.insert(list, {
						img = img,
						tint = l.tint,
						alpha = l.alpha,
						tiled = l.tiled,
						su = l.su,
						sv = l.sv,
						ou = l.ou,
						ov = l.ov,
					})
				end
			end
			entry.faces = faces
		end
		entries[raw.inst] = entry
	end
	textureEntries = entries
end

-- Same conversion the main thread uses for terrain colours.
TraceCore.ToLinear = toLinear

return TraceCore
