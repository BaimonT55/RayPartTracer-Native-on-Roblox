--!strict
-- v14.3 (ForegroundLayer): the pure maths of the character shadow. Plain numbers only (no Vector3, no
-- Instances), so it also runs under the plain Luau CLI (tools/run_selftests.py).
--
-- A character is approximated by capsules (a line segment A-B with a radius r). Capsules are stored in a
-- flat array, 7 numbers each: ax, ay, az, bx, by, bz, r.
--
-- The shadow of a capsule on a surface point P is found with ONE question: "does the ray from P towards
-- the sun pass near the capsule?" The closest distance between the ray and the segment decides how dark
-- P is. The sun is not a point, so the allowed distance grows with the distance travelled
-- (penumbra = base + travelled * sunTan). That gives soft shadows that are sharp at the feet and wide far away.

local ShadowMath = {}

local EPS = 1e-9

local function clamp(x: number, lo: number, hi: number): number
	if x < lo then
		return lo
	end
	if x > hi then
		return hi
	end
	return x
end

-- Closest approach between the ray R(s) = P + s*S (s >= 0, S must be a unit vector) and the segment
-- A + u*(B-A), u in 0..1. Returns distance, s, u.
function ShadowMath.RaySegmentDistance(
	px: number, py: number, pz: number,
	sx: number, sy: number, sz: number,
	ax: number, ay: number, az: number,
	bx: number, by: number, bz: number
): (number, number, number)
	local d2x, d2y, d2z = bx - ax, by - ay, bz - az
	local rx, ry, rz = px - ax, py - ay, pz - az
	local e = d2x * d2x + d2y * d2y + d2z * d2z
	local c = sx * rx + sy * ry + sz * rz -- d1 . r   (d1 = S, a = d1 . d1 = 1)
	local s, u

	if e <= EPS then
		-- the segment is a point
		u = 0
		s = math.max(-c, 0)
	else
		local f = d2x * rx + d2y * ry + d2z * rz
		local b = sx * d2x + sy * d2y + sz * d2z
		local denom = e - b * b -- a*e - b*b with a = 1
		if denom > EPS then
			s = math.max((b * f - c * e) / denom, 0)
		else
			s = 0 -- parallel: any s is as good, start at P
		end
		u = (b * s + f) / e
		if u < 0 then
			u = 0
			s = math.max(-c, 0)
		elseif u > 1 then
			u = 1
			s = math.max(b - c, 0)
		end
	end

	local qx, qy, qz = px + sx * s, py + sy * s, pz + sz * s
	local tx, ty, tz = ax + d2x * u, ay + d2y * u, az + d2z * u
	local dx, dy, dz = qx - tx, qy - ty, qz - tz
	return math.sqrt(dx * dx + dy * dy + dz * dz), s, u
end

-- 1 when `dist` is well inside the radius, 0 when it is well outside, smooth in between.
-- `soft` is the half width of the transition (it may be bigger than the radius: a thin capsule
-- far from the surface then never gets fully dark, like a real thin object).
function ShadowMath.Coverage(dist: number, radius: number, soft: number): number
	local half = math.max(soft, 1e-4)
	local lo, hi = radius - half, radius + half
	local t = clamp((dist - lo) / (hi - lo), 0, 1)
	return 1 - t * t * (3 - 2 * t)
end

-- Darkness (0..1) at the surface point P for sun direction S (unit, pointing TO the sun).
-- caps / count: flat capsule array (7 numbers per capsule). grow: multiplies every radius (the Max
-- level uses 1.35 to ask "might this point be in shadow?" before it casts real rays).
function ShadowMath.Alpha(
	px: number, py: number, pz: number,
	sx: number, sy: number, sz: number,
	caps: { number }, count: number,
	sunTan: number, baseSoft: number, grow: number
): number
	local open = 1 -- product of (1 - coverage): the chance that the sun is not blocked
	for i = 0, count - 1 do
		local o = i * 7
		local dist, s = ShadowMath.RaySegmentDistance(
			px, py, pz, sx, sy, sz,
			caps[o + 1], caps[o + 2], caps[o + 3],
			caps[o + 4], caps[o + 5], caps[o + 6]
		)
		local cover = ShadowMath.Coverage(dist, caps[o + 7] * grow, baseSoft + s * sunTan)
		open *= (1 - cover)
		if open < 0.002 then
			return 1
		end
	end
	return 1 - open
end

-- Where does the ray O + t*D meet the plane through G with normal N? nil when it never does in front.
function ShadowMath.RayPlane(
	ox: number, oy: number, oz: number,
	dx: number, dy: number, dz: number,
	gx: number, gy: number, gz: number,
	nx: number, ny: number, nz: number
): number?
	local denom = dx * nx + dy * ny + dz * nz
	if math.abs(denom) < 1e-6 then
		return nil
	end
	local t = ((gx - ox) * nx + (gy - oy) * ny + (gz - oz) * nz) / denom
	if t <= 0 then
		return nil
	end
	return t
end

-- A soft round spot (the light a character bounces onto the ground near its feet): 1 at the centre,
-- 0 at `radius`, smooth.
function ShadowMath.Spot(dist: number, radius: number): number
	if dist >= radius then
		return 0
	end
	local t = 1 - dist / radius
	return t * t * (3 - 2 * t)
end

-- Straight alpha-over of "black shadow" (alpha sa) and "bounce colour" (alpha ba, colour br,bg,bb 0..1).
-- The shadow lies on top of the bounce light. Returns r, g, b (0..1, not premultiplied), a.
function ShadowMath.Mix(sa: number, ba: number, br: number, bg: number, bb: number): (number, number, number, number)
	local outA = sa + ba * (1 - sa)
	if outA <= 1e-5 then
		return 0, 0, 0, 0
	end
	local w = ba * (1 - sa) / outA -- how much of the result is bounce colour (the shadow is black)
	return br * w, bg * w, bb * w, outA
end

return ShadowMath
