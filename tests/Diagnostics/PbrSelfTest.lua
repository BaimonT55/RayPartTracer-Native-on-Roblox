--!strict
-- PBR SELF TEST (v13.8.x). Nothing in the library requires this file: it only runs when you call it.
-- It checks the pure maths of Pbr.lua with synthetic maps, so you can see in a few milliseconds
-- whether the PBR code behaves, without a SurfaceAppearance, textures or a render.
--
-- Studio command bar (or any script):
--   require(game.ReplicatedStorage.RayPartTracerDiagnostics.PbrSelfTest).Run()   -- dev.project.json only
-- Returns { passed = n, failed = n, lines = { string } } and prints one line per check.

local Library = game:GetService("ReplicatedStorage"):WaitForChild("RayPartTracer")
local Pbr = require(Library:WaitForChild("Pbr") :: ModuleScript) :: any

local SelfTest = {}

local function isFinite(x: number): boolean
	return x == x and x > -math.huge and x < math.huge
end

local function vecFinite(v: Vector3): boolean
	return isFinite(v.X) and isFinite(v.Y) and isFinite(v.Z)
end

-- A w x h RGBA8 buffer filled with one colour (0..255 per channel).
local function constantImage(w: number, h: number, r: number, g: number, b: number): buffer
	local buf = buffer.create(w * h * 4)
	for i = 0, w * h - 1 do
		buffer.writeu8(buf, i * 4, r)
		buffer.writeu8(buf, i * 4 + 1, g)
		buffer.writeu8(buf, i * 4 + 2, b)
		buffer.writeu8(buf, i * 4 + 3, 255)
	end
	return buf
end

local function settings(ultra: boolean, flipG: boolean?): Pbr.Settings
	return {
		normal = 1,
		rough = 1,
		flipG = flipG == true,
		sharp = 4,
		pixel = 0.002,
		mip = true,
		ultra = ultra,
	}
end

function SelfTest.Run()
	local passed, failed = 0, 0
	local lines: { string } = {}

	local function check(name: string, ok: boolean, detail: string?)
		if ok then
			passed += 1
		else
			failed += 1
		end
		local line = (if ok then "PASS  " else "FAIL  ") .. name .. (if detail then "  (" .. detail .. ")" else "")
		table.insert(lines, line)
		print("[PbrSelfTest] " .. line)
	end

	-- 1. Mip chain: sizes halve down to 1x1 and a constant image stays constant.
	local base = constantImage(8, 4, 100, 150, 200)
	local map = Pbr.BuildMap(8, 4, base)
	check("mip count (8x4 -> 4 levels)", #map.mips == 4, "got " .. #map.mips)
	local last = map.mips[#map.mips]
	check("last mip is 1x1", last.w == 1 and last.h == 1)
	check(
		"constant image stays constant in the last mip",
		buffer.readu8(last.buf, 0) == 100 and buffer.readu8(last.buf, 1) == 150 and buffer.readu8(last.buf, 2) == 200
	)

	-- 2. A flat normal map (128,128,255) must not change the surface normal, in both blend modes,
	--    on an axis aligned part and on a rotated one.
	local flat = Pbr.BuildMap(4, 4, constantImage(4, 4, 128, 128, 255))
	local gray = Pbr.BuildMap(4, 4, constantImage(4, 4, 128, 128, 128))
	local rough = Pbr.BuildMap(4, 4, constantImage(4, 4, 64, 64, 64))
	local metal = Pbr.BuildMap(4, 4, constantImage(4, 4, 255, 255, 255))
	local tint = Vector3.new(1, 0.5, 0.25)
	local entry: Pbr.Entry = { c = gray, n = flat, r = rough, m = metal, tint = tint, tile = 4 }
	local frames = { CFrame.new(), CFrame.Angles(0.3, 0.7, -0.4) + Vector3.new(10, 2, -5) }
	local rng = Random.new(1)
	for _, ultra in { false, true } do
		for fi, cf in frames do
			local worst = 1
			local allFinite = true
			for i = 1, 200 do
				local n = Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1))
				if n.Magnitude < 0.1 then
					n = Vector3.yAxis
				end
				n = n.Unit
				local pos = cf.Position + Vector3.new(rng:NextNumber(-8, 8), rng:NextNumber(-8, 8), rng:NextNumber(-8, 8))
				local _albedo, shadingN, _r, _m = Pbr.Shade(entry, cf, pos, cf:VectorToWorldSpace(n), 30, settings(ultra), Vector3.one)
				if not vecFinite(shadingN) then
					allFinite = false
				else
					worst = math.min(worst, shadingN:Dot(cf:VectorToWorldSpace(n)))
				end
			end
			local label = (if ultra then "ultra" else "cheap") .. " blend, frame " .. fi
			check("flat normal map keeps the normal (" .. label .. ")", allFinite and worst > 0.999, ("worst dot %.5f"):format(worst))
		end
	end

	-- 3. Constant maps give the constant values back.
	local albedo, _, rOut, mOut = Pbr.Shade(entry, CFrame.new(), Vector3.new(1, 2, 3), Vector3.yAxis, 5, settings(false), Vector3.one)
	local expectedGrey = (128 / 255) ^ 2.2
	check(
		"albedo = (128/255)^2.2 * tint",
		math.abs(albedo.X - expectedGrey * tint.X) < 1e-3
			and math.abs(albedo.Y - expectedGrey * tint.Y) < 1e-3
			and math.abs(albedo.Z - expectedGrey * tint.Z) < 1e-3,
		tostring(albedo)
	)
	check("roughness map 64 -> about 0.25", rOut ~= nil and math.abs((rOut :: number) - 64 / 255) < 1e-3, tostring(rOut))
	check("metalness map 255 -> 1", mOut ~= nil and math.abs((mOut :: number) - 1) < 1e-3, tostring(mOut))

	-- 4. A part without maps falls back to the plain colour and reports no roughness / metalness.
	local bare: Pbr.Entry = { tint = Vector3.one, tile = 4 }
	local fa, fn, fr, fm = Pbr.Shade(bare, CFrame.new(), Vector3.zero, Vector3.yAxis, 5, settings(true), Vector3.new(0.2, 0.3, 0.4))
	check(
		"no maps: fallback colour, same normal, nil rough / metal",
		(fa - Vector3.new(0.2, 0.3, 0.4)).Magnitude < 1e-6 and (fn - Vector3.yAxis).Magnitude < 1e-6 and fr == nil and fm == nil
	)

	-- 5. Cook-Torrance sanity.
	local N = Vector3.yAxis
	local V = Vector3.new(0, 1, 1).Unit
	local L = Vector3.new(0, 1, -1).Unit
	local white = Vector3.one
	local d1, s1 = Pbr.EvaluateUltra(Vector3.new(0.8, 0.5, 0.2), 0.5, 0, N, V, L, white)
	check("EvaluateUltra finite and >= 0 (dielectric)", vecFinite(d1) and vecFinite(s1) and d1.X >= 0 and s1.X >= 0)
	local d2, s2 = Pbr.EvaluateUltra(Vector3.new(0.8, 0.5, 0.2), 0.5, 1, N, V, L, white)
	check("full metal has almost no diffuse and a coloured highlight", d2.Magnitude < 0.2 * d1.Magnitude and s2.X > s2.Z, ("diffuse %.3f vs %.3f"):format(d2.Magnitude, d1.Magnitude))
	local d3, s3 = Pbr.EvaluateUltra(Vector3.one, 0.5, 0, N, V, Vector3.new(0, -1, 0), white)
	check("light below the surface gives zero", d3 == Vector3.zero and s3 == Vector3.zero)
	local d4, s4 = Pbr.EvaluateUltra(Vector3.one, 0.02, 0.5, N, N, N, white)
	check("mirror direction with tiny roughness stays finite", vecFinite(d4) and vecFinite(s4))

	local summary = ("%d passed, %d failed"):format(passed, failed)
	print("[PbrSelfTest] " .. summary)
	table.insert(lines, summary)
	return { passed = passed, failed = failed, lines = lines }
end

return SelfTest
