--!strict
-- PBR (v13.8): Albedo / Normal / Roughness / Metalness maps for SurfaceAppearance MeshParts.
-- ----------------------------------------------------------------------------------------
-- Pure maths, no gui, no Config: it runs inside the render Actors (required by TraceCore).
--
-- WHY TRIPLANAR: a Roblox raycast gives NO uv coordinates on a MeshPart, so the real mesh UV can
-- not be read per hit. The maps are therefore projected from the three object-space axes
-- (triplanar) and blended by the surface normal. This is exact for flat and boxy Quixel-style
-- surfaces (floors, walls, tiles) and an approximation on organic meshes. The tile size in studs
-- is a setting (renderPbrTileStuds) or the attribute "PbrTileStuds" on the MeshPart /
-- SurfaceAppearance.
--
-- Colour maps are decoded with the same 2.2 power as the rest of the library. Normal, roughness
-- and metalness maps are DATA: they are read as raw 0..1 values (no gamma).
-- Mip levels (box filter) are built once per library; the level is chosen from the hit distance
-- so far-away tiles do not shimmer.

local Pbr = {}

export type Mip = { w: number, h: number, buf: buffer }
export type Map = { mips: { Mip } }
export type Entry = {
	c: Map?, -- colour (albedo)
	n: Map?, -- normal (tangent space)
	r: Map?, -- roughness (red channel)
	m: Map?, -- metalness (red channel)
	tint: Vector3, -- SurfaceAppearance.Color, linear
	tile: number, -- studs per tile
}
export type Settings = {
	normal: number, -- normal map strength
	rough: number, -- multiplies the roughness map
	flipG: boolean, -- true for DirectX style normal maps (green points down)
	sharp: number, -- triplanar blend sharpness
	pixel: number, -- studs of footprint per pixel per stud of distance (2 * tan(fov/2) / height)
	mip: boolean,
	ultra: boolean?, -- whiteout TBN blend of the normal map (Ultra); false = the cheap UDN blend
}

local LINEAR: { number } = table.create(256, 0)
for i = 0, 255 do
	LINEAR[i + 1] = (i / 255) ^ 2.2
end

local INV255 = 1 / 255

-- Builds the mip chain of one image (RGBA bytes in a buffer). Level 0 is the image itself.
function Pbr.BuildMap(w: number, h: number, base: buffer): Map
	local mips: { Mip } = { { w = w, h = h, buf = base } }
	local cw, ch, cbuf = w, h, base
	while cw > 1 or ch > 1 do
		local nw, nh = math.max(1, cw // 2), math.max(1, ch // 2)
		local out = buffer.create(nw * nh * 4)
		for y = 0, nh - 1 do
			local y0 = math.min(y * 2, ch - 1)
			local y1 = math.min(y * 2 + 1, ch - 1)
			for x = 0, nw - 1 do
				local x0 = math.min(x * 2, cw - 1)
				local x1 = math.min(x * 2 + 1, cw - 1)
				local o00 = (y0 * cw + x0) * 4
				local o10 = (y0 * cw + x1) * 4
				local o01 = (y1 * cw + x0) * 4
				local o11 = (y1 * cw + x1) * 4
				local o = (y * nw + x) * 4
				for c = 0, 3 do
					local sum = buffer.readu8(cbuf, o00 + c) + buffer.readu8(cbuf, o10 + c)
						+ buffer.readu8(cbuf, o01 + c) + buffer.readu8(cbuf, o11 + c)
					buffer.writeu8(out, o + c, (sum + 2) // 4)
				end
			end
		end
		table.insert(mips, { w = nw, h = nh, buf = out })
		cw, ch, cbuf = nw, nh, out
	end
	return { mips = mips }
end

local function pickMip(map: Map, lod: number): Mip
	local mips = map.mips
	local i = math.clamp(math.floor(lod + 0.5), 0, #mips - 1) + 1
	return mips[i]
end

-- Bilinear, repeating. (u, v) any real; v grows DOWN the image. Returns raw 0..1 (data maps).
local function bilerpRaw(m: Mip, u: number, v: number): (number, number, number)
	local w, h = m.w, m.h
	local fx = (u - math.floor(u)) * w - 0.5
	local fy = (v - math.floor(v)) * h - 0.5
	local x0, y0 = math.floor(fx), math.floor(fy)
	local tx, ty = fx - x0, fy - y0
	local x1, y1 = (x0 + 1) % w, (y0 + 1) % h
	x0 %= w
	y0 %= h
	local buf = m.buf
	local o00, o10 = (y0 * w + x0) * 4, (y0 * w + x1) * 4
	local o01, o11 = (y1 * w + x0) * 4, (y1 * w + x1) * 4
	local w00, w10 = (1 - tx) * (1 - ty), tx * (1 - ty)
	local w01, w11 = (1 - tx) * ty, tx * ty
	local r = buffer.readu8(buf, o00) * w00 + buffer.readu8(buf, o10) * w10 + buffer.readu8(buf, o01) * w01 + buffer.readu8(buf, o11) * w11
	local g = buffer.readu8(buf, o00 + 1) * w00 + buffer.readu8(buf, o10 + 1) * w10 + buffer.readu8(buf, o01 + 1) * w01 + buffer.readu8(buf, o11 + 1) * w11
	local b = buffer.readu8(buf, o00 + 2) * w00 + buffer.readu8(buf, o10 + 2) * w10 + buffer.readu8(buf, o01 + 2) * w01 + buffer.readu8(buf, o11 + 2) * w11
	return r * INV255, g * INV255, b * INV255
end

-- Same, but every texel is turned into linear light BEFORE it is blended (colour maps).
local function bilerpColor(m: Mip, u: number, v: number): (number, number, number)
	local w, h = m.w, m.h
	local fx = (u - math.floor(u)) * w - 0.5
	local fy = (v - math.floor(v)) * h - 0.5
	local x0, y0 = math.floor(fx), math.floor(fy)
	local tx, ty = fx - x0, fy - y0
	local x1, y1 = (x0 + 1) % w, (y0 + 1) % h
	x0 %= w
	y0 %= h
	local buf = m.buf
	local o00, o10 = (y0 * w + x0) * 4, (y0 * w + x1) * 4
	local o01, o11 = (y1 * w + x0) * 4, (y1 * w + x1) * 4
	local w00, w10 = (1 - tx) * (1 - ty), tx * (1 - ty)
	local w01, w11 = (1 - tx) * ty, tx * ty
	local r = LINEAR[buffer.readu8(buf, o00) + 1] * w00 + LINEAR[buffer.readu8(buf, o10) + 1] * w10
		+ LINEAR[buffer.readu8(buf, o01) + 1] * w01 + LINEAR[buffer.readu8(buf, o11) + 1] * w11
	local g = LINEAR[buffer.readu8(buf, o00 + 1) + 1] * w00 + LINEAR[buffer.readu8(buf, o10 + 1) + 1] * w10
		+ LINEAR[buffer.readu8(buf, o01 + 1) + 1] * w01 + LINEAR[buffer.readu8(buf, o11 + 1) + 1] * w11
	local b = LINEAR[buffer.readu8(buf, o00 + 2) + 1] * w00 + LINEAR[buffer.readu8(buf, o10 + 2) + 1] * w10
		+ LINEAR[buffer.readu8(buf, o01 + 2) + 1] * w01 + LINEAR[buffer.readu8(buf, o11 + 2) + 1] * w11
	return r, g, b
end

-- Object-space tangent frames of the three projections. u = position along T / tile,
-- v = -position along B / tile (so a green value that points UP in the image moves along +B).
local AX_T = { Vector3.zAxis, Vector3.xAxis, Vector3.xAxis } -- projection along X, Y, Z
local AX_B = { Vector3.yAxis, Vector3.zAxis, Vector3.yAxis }
local AX_A = { Vector3.xAxis, Vector3.yAxis, Vector3.zAxis } -- the axis each projection looks along

local WEIGHT_MIN = 0.04

-- One surface point. cf = the part's CFrame; (pos, normal) = the hit in world space; dist = the
-- distance the light travelled up to this hit (chooses the mip level).
-- Returns: linear albedo, shading normal (world), roughness?, metalness? (nil = the part has no such map).
function Pbr.Shade(e: Entry, cf: CFrame, pos: Vector3, normal: Vector3, dist: number, s: Settings, fallback: Vector3): (Vector3, Vector3, number?, number?)
	local p = cf:PointToObjectSpace(pos)
	local n = cf:VectorToObjectSpace(normal)
	local sharp = s.sharp
	local wx, wy, wz = math.abs(n.X) ^ sharp, math.abs(n.Y) ^ sharp, math.abs(n.Z) ^ sharp
	local total = wx + wy + wz
	if total < 1e-9 then
		return fallback, normal, nil, nil
	end
	wx /= total
	wy /= total
	wz /= total
	if wx < WEIGHT_MIN then wx = 0 end
	if wy < WEIGHT_MIN then wy = 0 end
	if wz < WEIGHT_MIN then wz = 0 end
	total = wx + wy + wz
	wx /= total
	wy /= total
	wz /= total

	local invTile = 1 / e.tile
	local lod = 0
	if s.mip then
		local ref = e.c or e.n or e.r or e.m
		if ref then
			local texels = dist * s.pixel * invTile * ref.mips[1].w
			if texels > 1 then
				lod = math.log(texels, 2)
			end
		end
	end

	local cMip = if e.c then pickMip(e.c, lod) else nil
	local nMip = if e.n then pickMip(e.n, lod) else nil
	local rMip = if e.r then pickMip(e.r, lod) else nil
	local mMip = if e.m then pickMip(e.m, lod) else nil
	local greenSign = if s.flipG then -1 else 1

	local ar, ag, ab = 0, 0, 0
	local rough, metal = 0, 0
	local px, py, pz = 0, 0, 0 -- summed normal perturbation (object space)

	for axis = 1, 3 do
		local w = if axis == 1 then wx elseif axis == 2 then wy else wz
		if w > 0 then
			local T, B = AX_T[axis], AX_B[axis]
			local u = (p.X * T.X + p.Y * T.Y + p.Z * T.Z) * invTile
			local v = -(p.X * B.X + p.Y * B.Y + p.Z * B.Z) * invTile
			if cMip then
				local r, g, b = bilerpColor(cMip, u, v)
				ar += r * w
				ag += g * w
				ab += b * w
			end
			if nMip then
				local r, g = bilerpRaw(nMip, u, v)
				if s.ultra then
					-- Ultra: whiteout blend with a real tangent frame (T, B, A). The map normal is built in
					-- that frame, the surface normal is added to its xy and scales its z (Ben Golus' triplanar
					-- whiteout), then the three results are blended. Correct on faces that are not axis aligned.
					local tx0, ty0 = r * 2 - 1, (g * 2 - 1) * greenSign
					local tz0 = math.sqrt(math.max(1 - tx0 * tx0 - ty0 * ty0, 0.01)) -- rebuilt: 2-channel maps work too
					local a = AX_A[axis]
					local nA = n.X * a.X + n.Y * a.Y + n.Z * a.Z
					local sgn = if nA >= 0 then 1 else -1
					local sx = tx0 * s.normal + (n.X * T.X + n.Y * T.Y + n.Z * T.Z)
					local sy = ty0 * s.normal + (n.X * B.X + n.Y * B.Y + n.Z * B.Z)
					local sz = tz0 * math.abs(nA) * sgn
					px += (T.X * sx + B.X * sy + a.X * sz) * w
					py += (T.Y * sx + B.Y * sy + a.Y * sz) * w
					pz += (T.Z * sx + B.Z * sy + a.Z * sz) * w
				else
					local tx = (r * 2 - 1) * w
					local ty = (g * 2 - 1) * greenSign * w
					px += T.X * tx + B.X * ty
					py += T.Y * tx + B.Y * ty
					pz += T.Z * tx + B.Z * ty
				end
			end
			if rMip then
				local r = bilerpRaw(rMip, u, v)
				rough += r * w
			end
			if mMip then
				local r = bilerpRaw(mMip, u, v)
				metal += r * w
			end
		end
	end

	local albedo = if cMip then Vector3.new(ar, ag, ab) * e.tint else fallback * e.tint
	local shadingN = normal
	if nMip then
		local strength = s.normal
		local no = if s.ultra then Vector3.new(px, py, pz) else Vector3.new(n.X + px * strength, n.Y + py * strength, n.Z + pz * strength)
		if no.Magnitude > 1e-4 then
			no = no.Unit
			if no:Dot(n) < 0.2 then
				no = (no + n * 0.8).Unit -- never let the bump face away from the real surface
			end
			shadingN = cf:VectorToWorldSpace(no)
		end
	end
	local roughOut: number? = if rMip then math.clamp(rough * s.rough, 0.02, 1) else nil
	local metalOut: number? = if mMip then math.clamp(metal, 0, 1) else nil
	return albedo, shadingN, roughOut, metalOut
end

-- Cook-Torrance (GGX distribution, Smith-Schlick geometry, Schlick Fresnel) for ONE light direction.
--   base  = base colour (linear, NOT reduced by metalness)     rough / metal = 0..1
--   N = shading normal, V = unit vector TO the viewer, L = unit vector TO the light, light = light colour
-- Returns (diffuse, specular) already multiplied by N.L and the light colour. The library's other
-- lighting has no 1/pi in its Lambert term, so the specular carries one pi to stay in the same units.
function Pbr.EvaluateUltra(base: Vector3, rough: number, metal: number, N: Vector3, V: Vector3, L: Vector3, light: Vector3): (Vector3, Vector3)
	local nl = N:Dot(L)
	local nv = math.max(N:Dot(V), 1e-3)
	if nl <= 0 then
		return Vector3.zero, Vector3.zero
	end
	local H = (V + L)
	if H.Magnitude < 1e-5 then
		return Vector3.zero, Vector3.zero
	end
	H = H.Unit
	local nh = math.max(N:Dot(H), 0)
	local vh = math.max(V:Dot(H), 0)
	local r = math.clamp(rough, 0.05, 1)
	local a = r * r
	local a2 = a * a
	local d = nh * nh * (a2 - 1) + 1
	local D = a2 / (math.pi * d * d)
	local k = a * 0.5
	local G = (nl / (nl * (1 - k) + k)) * (nv / (nv * (1 - k) + k))
	local f0 = Vector3.new(0.04, 0.04, 0.04):Lerp(base, metal)
	local fw = (1 - vh) ^ 5
	local F = f0 + (Vector3.one - f0) * fw
	local spec = F * (D * G / (4 * nv * nl)) * (math.pi * nl)
	local kd = (Vector3.one - F) * (1 - metal)
	return base * kd * nl * light, spec * light
end

-- ----------------------------------------------------------------------------------------
-- v14: SMOOTH SHADOWS (shadow jittering over the sun disc)
-- ----------------------------------------------------------------------------------------
-- The sun is not a point: its disc has a size, so the edge of a shadow is a soft gradient (the
-- penumbra). Here the disc is sampled with CONCENTRIC DISK SAMPLING (Shirley-Chiu): a square of
-- random numbers becomes a disc of equal-area cells (no clumping at the centre, unlike the naive
-- "radius = random, angle = random"). Each sample is one shadow ray; the fraction of rays that are
-- not blocked is the shadow attenuation factor (0 = fully in shadow, 1 = fully lit).
--
-- Pure maths: the ray itself is cast by a callback, so this module needs no workspace.
--   sunRadius = radius of the sun disc as a tangent (0.05 = about 2.9 degrees; the real sun is 0.0047).

-- Two unit vectors perpendicular to the sun direction (and to each other): the base of the sun disc.
function Pbr.SunBasis(sunDir: Vector3): (Vector3, Vector3)
	local helper = if math.abs(sunDir.X) > 0.9 then Vector3.yAxis else Vector3.xAxis
	local tangent = sunDir:Cross(helper).Unit
	local bitangent = sunDir:Cross(tangent)
	return tangent, bitangent
end

-- Shirley-Chiu: (u1, u2) in 0..1 -> a point (x, y) of the unit disc, area preserving.
function Pbr.ConcentricDisk(u1: number, u2: number): (number, number)
	local a = 2 * u1 - 1
	local b = 2 * u2 - 1
	if a == 0 and b == 0 then
		return 0, 0
	end
	local r: number = 0
	local phi: number = 0
	if math.abs(a) > math.abs(b) then
		r = a
		phi = (math.pi / 4) * (b / a)
	else
		r = b
		phi = math.pi / 2 - (math.pi / 4) * (a / b)
	end
	return r * math.cos(phi), r * math.sin(phi)
end

local GOLDEN = 0.6180339887498949

-- The direction of shadow ray number i of n (stratified: i picks a strip of the first random number).
-- rand = nil gives a deterministic pattern (golden ratio), used by the ray tracing (Whitted) mode.
local function sunSampleDir(sunDir: Vector3, T: Vector3, B: Vector3, radius: number, i: number, n: number, rand: (() -> number)?): Vector3
	local u1: number = 0
	local u2: number = 0
	if rand then
		u1 = (i + rand()) / n
		u2 = rand()
	else
		u1 = (i + 0.5) / n
		u2 = (i * GOLDEN + 0.5) % 1
	end
	local dx, dy = Pbr.ConcentricDisk(u1, u2)
	return (sunDir + T * (dx * radius) + B * (dy * radius)).Unit
end

-- Fraction of the sun disc that is visible from `origin`: 0.0 (all samples blocked) .. 1.0 (none blocked).
--   cast(origin, vector) -> true when something blocks the segment origin -> origin + vector
--   samples = number of shadow rays (the loop count from the settings), distance = length of each ray
function Pbr.SmoothShadow(origin: Vector3, sunDir: Vector3, sunRadius: number, samples: number, distance: number, cast: (Vector3, Vector3) -> boolean, rand: (() -> number)?, T: Vector3?, B: Vector3?): number
	local n = math.max(1, math.floor(samples))
	if sunRadius <= 0 and n > 1 then
		n = 1 -- a point sun: every ray is the same ray
	end
	local t, b = T, B
	if t == nil or b == nil then
		t, b = Pbr.SunBasis(sunDir)
	end
	local lit = 0
	for i = 0, n - 1 do
		local dir = sunSampleDir(sunDir, t :: Vector3, b :: Vector3, sunRadius, i, n, rand)
		if not cast(origin, dir * distance) then
			lit += 1
		end
	end
	return lit / n
end

-- Mean RGB contribution across the sampled sun disc. The callback returns the colour that
-- reaches the point along each sampled direction (zero when blocked).
function Pbr.SmoothShadowRGB(origin: Vector3, sunDir: Vector3, sunRadius: number, samples: number, distance: number, cast: (Vector3, Vector3) -> Vector3, rand: (() -> number)?, T: Vector3?, B: Vector3?): Vector3
	local n = math.max(1, math.floor(samples))
	if sunRadius <= 0 and n > 1 then
		n = 1 -- a point sun: every ray is the same ray
	end
	local t, b = T, B
	if t == nil or b == nil then
		t, b = Pbr.SunBasis(sunDir)
	end
	local sum = Vector3.zero
	for i = 0, n - 1 do
		local dir = sunSampleDir(sunDir, t :: Vector3, b :: Vector3, sunRadius, i, n, rand)
		sum += cast(origin, dir * distance)
	end
	return sum / n
end

return Pbr
