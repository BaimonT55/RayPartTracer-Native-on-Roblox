--!nonstrict
-- v14.8 CHARACTER LIGHTING (main thread). DRAFT: never run in Studio, and not yet called from
-- Layers/ForegroundLayer.lua (see docs/CHARACTER_LIGHTING.md).
--
-- WHY: the characters of the Foreground layer are CLONES drawn by a ViewportFrame. That frame has one
-- directional light and one Ambient colour for ALL parts, so a character standing in a shadow, next to a
-- neon sign or on a red floor looks the same as one in open sun. The clones belong to us, so their part
-- colours can be changed every frame. This module measures the light at every part with a few Raycasts and
-- writes a modulated colour into the CLONE (never into the real part):
--
--   sun           1 ray per part towards the sun (small random jitter = soft edge after smoothing)
--   sky           random sphere rays: open sky above lights the part, geometry close by occludes it
--   bounce        the colour of the surface a sphere ray hits (red floor, green wall) tints the part
--   neon          the strongest Neon parts / Roblox lights near the character tint the part, with 1 ray for
--                 visibility, so a neon sign behind a wall does not colour the character
--   night key     after sunset the strongest visible emitter becomes the ViewportFrame's directional light
--                 (so the character gets a real neon-coloured light direction, not only a tint)
--
-- Everything is smoothed over time (SMOOTH), so one ray per frame per term is enough and the shadow edge
-- fades instead of flickering. The cost is bounded: RAYS_PER_CHAR per update, 20 updates per second.
--
-- Limits (known, by design): a part cannot get BRIGHTER than its own colour (Color3 is clamped to 1), so
-- the effect is "darker in shade, tinted by bounce and neon". The face decal does not follow the part
-- colour. Emitters are searched around each character with GetPartBoundsInRadius (400 parts at most).
-- The sun factor assumes an average N.L of 0.6 (see SUN_NDL).
--
-- API (called from Layers/ForegroundLayer.lua, FG.Update):
--   CL.Update(entries, order, params, sunDir, sunSoft, now, ambient, lightColor) -> nil | { dir, color }
--   CL.TimeOfDay(sunDir, sunTint, sunIntensity, outdoorAmbient) -> lightColor, ambient, daylight (night dark, dusk orange)
--   CL.Enabled (bool)  -- false = the clones get their real colours back and Update returns nil

local Workspace = game:GetService("Workspace")

local CL = {}

CL.Enabled = true
CL.ShadowDepth = 1 -- 0..1: how dark a part in full shadow gets (1 = Ambient only, 0 = no shadow at all)
CL.BounceStrength = 0.35 -- 0..1: how much of the surface colour a part picks up
CL.NeonStrength = 0.6 -- 0..2: how strongly emitters tint a part

local INVISIBLE = 0.98 -- same as the tracer: parts this transparent are not seen by the picture either
local LIGHT_EVERY = 1 / 20 -- seconds between light updates of one character
local SCAN_EVERY = 0.3 -- seconds between emitter searches of one character
local EMITTER_RADIUS = 45 -- studs
local MAX_EMITTERS = 6 -- the strongest N per character
local EMITTERS_PER_PART = 3 -- how many of them get a visibility ray per part
local MAX_PARTS_SCANNED = 400
local RAYS_PER_CHAR = 90 -- ray budget of ONE character per update
local SUN_RAY = 250 -- studs
local SPHERE_RAY = 10 -- studs
local SMOOTH = 0.3 -- how much of the new measurement is taken each time (0..1)
local SUN_NDL = 0.6 -- average N.L of a lit part, used to compare sun and ambient

local rng = Random.new()
local overlap = OverlapParams.new()
overlap.FilterType = Enum.RaycastFilterType.Exclude

----------------------------------------------------------------------------
-- helpers
----------------------------------------------------------------------------
local function lum(c: Color3): number
	return 0.2126 * c.R + 0.7152 * c.G + 0.0722 * c.B
end

local function randomSphere(): Vector3
	for _ = 1, 6 do
		local v = Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1))
		local m = v.Magnitude
		if m > 0.0001 and m <= 1 then
			return v / m
		end
	end
	return Vector3.yAxis
end

-- Raycast that steps through parts the traced picture does not show either (Transparency >= 0.98).
-- Returns the first VISIBLE RaycastResult, or nil. `dir` is a unit vector.
local function castVisible(origin: Vector3, dir: Vector3, length: number, params: RaycastParams)
	for _ = 1, 4 do
		local hit = Workspace:Raycast(origin, dir * length, params)
		if not hit then
			return nil
		end
		local inst = hit.Instance
		if inst:IsA("BasePart") and inst.Transparency >= INVISIBLE and not inst:IsA("Terrain") then
			local advance = hit.Distance + 0.02
			origin += dir * advance
			length -= advance
			if length <= 0 then
				return nil
			end
		else
			return hit
		end
	end
	return nil
end

local function hitColor(hit: RaycastResult): Color3
	local inst = hit.Instance
	if inst:IsA("Terrain") then
		local ok, c = pcall(function()
			return Workspace.Terrain:GetMaterialColor(hit.Material)
		end)
		if ok and c then
			return c
		end
		return Color3.fromRGB(128, 128, 128)
	end
	if inst:IsA("BasePart") then
		return inst.Color
	end
	return Color3.fromRGB(128, 128, 128)
end

----------------------------------------------------------------------------
-- per character state (stored on the ForegroundLayer entry as entry.light)
----------------------------------------------------------------------------
local function keyPartIndex(entry): number
	for i, p in entry.real do
		if p.Name == "UpperTorso" or p.Name == "Torso" then
			return i
		end
	end
	return 1
end

local function ensureState(entry)
	local st = entry.light
	if st then
		return st
	end
	local n = #entry.real
	st = {
		n = n,
		cursor = 0,
		scanAt = 0,
		lightAt = 0,
		emitters = {},
		sunV = table.create(n, 1),
		skyV = table.create(n, 1),
		brR = table.create(n, 0),
		brG = table.create(n, 0),
		brB = table.create(n, 0),
		neR = table.create(n, 0),
		neG = table.create(n, 0),
		neB = table.create(n, 0),
		last = table.create(n, false), -- the colour last written to each clone
		keyIdx = keyPartIndex(entry),
		keyE = nil, -- strongest VISIBLE emitter at the key part
		keyAtten = 0,
	}
	entry.light = st
	return st
end

-- Give the clones their real colours back and forget the state.
local function restore(entry)
	local st = entry.light
	if not st then
		return
	end
	for i = 1, #entry.cl do
		local c, r = entry.cl[i], entry.real[i]
		if c.Parent and r.Parent then
			c.Color = r.Color
		end
	end
	entry.light = nil
end

-- The strongest Neon parts and Roblox lights around the character, sorted by a simple score.
local function scanEmitters(entry, st)
	local root = entry.root
	if not (root and root.Parent) then
		return
	end
	local center = root.Position
	overlap.FilterDescendantsInstances = { entry.model }
	local parts = Workspace:GetPartBoundsInRadius(center, EMITTER_RADIUS, overlap)
	local found = {}
	local count = 0
	for _, part in parts do
		count += 1
		if count > MAX_PARTS_SCANNED then
			break
		end
		if part.Transparency < INVISIBLE then
			if part.Material == Enum.Material.Neon then
				local mag = part.Size.Magnitude
				found[#found + 1] = {
					part = part,
					pos = part.Position,
					color = part.Color,
					range = math.clamp(12 + mag, 12, 40),
					power = math.clamp(mag / 6, 0.3, 3),
				}
			end
		end
		if #part:GetChildren() > 0 then
			local light = part:FindFirstChildWhichIsA("Light")
			if light and light.Enabled and light.Brightness > 0 and light.Range > 0.5 then
				found[#found + 1] = {
					part = part,
					pos = part.Position,
					color = light.Color,
					range = light.Range,
					power = math.min(light.Brightness, 4) / 2,
				}
			end
		end
	end
	for _, e in found do
		local d = e.pos - center
		e.score = e.power * (lum(e.color) + 0.05) / (d:Dot(d) + 25)
	end
	table.sort(found, function(a, b)
		return a.score > b.score
	end)
	while #found > MAX_EMITTERS do
		table.remove(found)
	end
	st.emitters = found
end

-- Measure the light at part `i`. Returns how many rays it used.
local function updatePart(entry, st, i: number, sunDir: Vector3, sunSoft: number, params: RaycastParams): number
	local real = entry.real[i]
	if not real.Parent or real.Transparency >= INVISIBLE then
		return 0
	end
	local center = real.Position
	local rays = 0

	-- sun: 1 ray, jittered; at night (sun below the horizon) nothing is lit by the sun
	local sunTarget = 0
	if sunDir.Y > 0.02 then
		local dir = (sunDir + randomSphere() * sunSoft).Unit
		rays += 1
		sunTarget = if castVisible(center, dir, SUN_RAY, params) then 0 else 1
	end
	st.sunV[i] += (sunTarget - st.sunV[i]) * SMOOTH

	-- sky + bounce: 2 random directions
	local skyAcc, bR, bG, bB = 0, 0, 0, 0
	for _ = 1, 2 do
		local d = randomSphere()
		rays += 1
		local hit = castVisible(center, d, SPHERE_RAY, params)
		if hit then
			local c = hitColor(hit)
			local w = 1 - math.clamp(hit.Distance / SPHERE_RAY, 0, 1)
			bR += c.R * w
			bG += c.G * w
			bB += c.B * w
		else
			skyAcc += d.Y * 0.5 + 0.5 -- open air above counts more than open air below
		end
	end
	local skyTarget = math.clamp(skyAcc / 2 / 0.5, 0, 1) -- an open field averages 0.5, so 0.5 -> 1
	st.skyV[i] += (skyTarget - st.skyV[i]) * SMOOTH
	st.brR[i] += (bR / 2 - st.brR[i]) * SMOOTH
	st.brG[i] += (bG / 2 - st.brG[i]) * SMOOTH
	st.brB[i] += (bB / 2 - st.brB[i]) * SMOOTH

	-- emitters: the strongest few, 1 visibility ray each
	local nR, nG, nB = 0, 0, 0
	local bestAtten, bestE = 0, nil
	local emitters = st.emitters
	for k = 1, math.min(#emitters, EMITTERS_PER_PART) do
		local e = emitters[k]
		if e.part.Parent then
			local to = e.pos - center
			local dist = to.Magnitude
			if dist > 0.05 and dist < e.range then
				local atten = (1 - dist / e.range) ^ 2 * e.power
				rays += 1
				local hit = castVisible(center, to / dist, dist, params)
				-- blocked only by something that is NOT the emitter itself (a big neon box is hit on its surface)
				if hit and hit.Instance ~= e.part then
					atten = 0
				end
				if atten > 0 then
					nR += e.color.R * atten
					nG += e.color.G * atten
					nB += e.color.B * atten
					if atten > bestAtten then
						bestAtten, bestE = atten, e
					end
				end
			end
		end
	end
	local k = CL.NeonStrength
	st.neR[i] += (nR * k - st.neR[i]) * SMOOTH
	st.neG[i] += (nG * k - st.neG[i]) * SMOOTH
	st.neB[i] += (nB * k - st.neB[i]) * SMOOTH
	if i == st.keyIdx then
		st.keyE = bestE
		st.keyAtten += (math.min(bestAtten, 1) - st.keyAtten) * SMOOTH
	end
	return rays
end

-- Write the modulated colour into the CLONE of every part.
local function applyColors(entry, st, ambientLum: number, sunLum: number)
	local A = ambientLum
	local S = sunLum * SUN_NDL
	local denom = math.max(A + S, 0.001)
	for i = 1, st.n do
		local clone, real = entry.cl[i], entry.real[i]
		if clone.Parent and real.Parent and real.Transparency < INVISIBLE then
			local f = (A * st.skyV[i] + S * st.sunV[i]) / denom
			f = 1 - (1 - f) * CL.ShadowDepth
			local base = real.Color
			local bs = CL.BounceStrength
			local r = base.R * (f + bs * st.brR[i]) + st.neR[i]
			local g = base.G * (f + bs * st.brG[i]) + st.neG[i]
			local b = base.B * (f + bs * st.brB[i]) + st.neB[i]
			local c = Color3.new(math.clamp(r, 0, 1), math.clamp(g, 0, 1), math.clamp(b, 0, 1))
			if c ~= st.last[i] then
				st.last[i] = c
				clone.Color = c
			end
		end
	end
end

----------------------------------------------------------------------------
-- time of day (the same curves as TraceCore.applySun / skyColor, so the character matches the traced world)
----------------------------------------------------------------------------
local SUN_WARM = Color3.fromRGB(255, 244, 224)
local SUN_LOW_G, SUN_LOW_B = 0.52, 0.22 -- the low sun is orange (only with sunTint)
local AMB_LOW_G, AMB_LOW_B = 0.62, 0.38 -- the sky near the horizon is orange (only with sunTint)

-- sunDir: unit vector TOWARDS the sun. sunTint = RenderSettings renderSunTint. sunIntensity = renderSunIntensity.
-- Returns the colour of the directional light and the Ambient colour for the ViewportFrame:
--   high sun  warm white light, full ambient
--   low sun   the light fades out; with sunTint it also turns orange, and the ambient turns a little orange
--   night     no sun light, ambient at 4 % (the world's daylight floor)
function CL.TimeOfDay(sunDir: Vector3, sunTint: boolean, sunIntensity: number, outdoorAmbient: Color3): (Color3, Color3, number)
	local y = sunDir.Y
	local k = math.clamp(y * 5, 0, 1) * sunIntensity
	local low = 1 - math.clamp(y * 4, 0, 1)
	local gk, bk = 1, 1
	if sunTint then
		gk = 1 + (SUN_LOW_G - 1) * low
		bk = 1 + (SUN_LOW_B - 1) * low
	end
	local light = Color3.new(
		math.min(SUN_WARM.R * k, 1),
		math.min(SUN_WARM.G * k * gk, 1),
		math.min(SUN_WARM.B * k * bk, 1)
	)
	local daylight = math.clamp(y * 4 + 0.35, 0.04, 1)
	local ag, ab = 1, 1
	if sunTint then
		ag = 1 + (AMB_LOW_G - 1) * low * 0.6
		ab = 1 + (AMB_LOW_B - 1) * low * 0.6
	end
	local ambient = Color3.new(
		math.min(outdoorAmbient.R * daylight, 1),
		math.min(outdoorAmbient.G * daylight * ag, 1),
		math.min(outdoorAmbient.B * daylight * ab, 1)
	)
	return light, ambient, daylight -- daylight 0.04..1: scale any other ambient source (ground bounce) by it
end

----------------------------------------------------------------------------
-- public
----------------------------------------------------------------------------
-- entries / order: the tables of ForegroundLayer. params: the tracer's ray ignore RaycastParams (Exclude).
-- sunDir: unit vector TOWARDS the sun. sunSoft: tangent of the sun's angular radius.
-- ambient / lightColor: what the ViewportFrame currently uses (so shade can be compared with sun).
-- Returns nil, or { dir, color } = a directional light that should replace the sun in the ViewportFrame.
function CL.Update(entries, order, params, sunDir: Vector3, sunSoft: number, now: number, ambient: Color3, lightColor: Color3)
	if not CL.Enabled then
		for _, model in order do
			local entry = entries[model]
			if entry then
				restore(entry)
			end
		end
		return nil
	end
	local ambientLum, sunLum = lum(ambient), lum(lightColor)
	local override = nil
	for _, model in order do
		local entry = entries[model]
		if entry and #entry.real > 0 and #entry.real == #entry.cl then
			local st = ensureState(entry)
			if st.n ~= #entry.real then
				restore(entry) -- the part list changed (the layer rebuilds the entry, this is only a safety net)
				st = ensureState(entry)
			end
			if now >= st.scanAt then
				st.scanAt = now + SCAN_EVERY
				scanEmitters(entry, st)
			end
			if now >= st.lightAt then
				st.lightAt = now + LIGHT_EVERY
				local rays, steps = 0, 0
				while steps < st.n and rays < RAYS_PER_CHAR do
					st.cursor = st.cursor % st.n + 1
					rays += updatePart(entry, st, st.cursor, sunDir, sunSoft, params)
					steps += 1
				end
			end
			applyColors(entry, st, ambientLum, sunLum)
			-- night key light: the first character whose key part sees an emitter decides
			if not override and sunDir.Y <= 0.05 and st.keyE and st.keyAtten > 0.05 then
				local from = st.keyE.pos
				local at = entry.root.Position
				if (at - from).Magnitude > 0.05 then
					local k = math.clamp(st.keyAtten * 1.2, 0, 1) -- proportional: a far emitter gives a faint light, never a bright one
					local c = st.keyE.color
					override = { dir = (at - from).Unit, color = Color3.new(c.R * k, c.G * k, c.B * k) }
				end
			end
		end
	end
	return override
end

return CL
