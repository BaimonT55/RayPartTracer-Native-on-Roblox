--!strict
-- v14 SELF TEST. Nothing in the library requires this file: it only runs when you call it.
-- It checks the pure maths of the new Smooth Shadows (Pbr.lua) and the two Denoise engines (Denoise.lua),
-- plus the defaults and checks of RenderSettings in Config. No render, no workspace needed.
--
-- Studio command bar (or any script):
--   require(game.ReplicatedStorage.RayPartTracerDiagnostics.Smooth14SelfTest).Run()   -- dev.project.json only
-- Returns { passed = n, failed = n, lines = { string } } and prints one line per check. Every line should say PASS.

local Library = game:GetService("ReplicatedStorage"):WaitForChild("RayPartTracer")
local Pbr = require(Library:WaitForChild("Pbr") :: ModuleScript) :: any
local Denoise = require(Library:WaitForChild("Denoise") :: ModuleScript) :: any
local Config = require(Library:WaitForChild("Config") :: ModuleScript) :: any

local SelfTest = {}

-- A w x h RGBA8 buffer and a matching normal buffer, filled by fn(x, y) -> (value 0..255, Vector3 normal or nil).
local function makeImage(w: number, h: number, fn: (number, number) -> (number, Vector3?)): (buffer, buffer)
	local pixels = buffer.create(w * h * 4)
	local normals = buffer.create(w * h * 4)
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local v, n = fn(x, y)
			local o = (y * w + x) * 4
			buffer.writeu8(pixels, o, v)
			buffer.writeu8(pixels, o + 1, v)
			buffer.writeu8(pixels, o + 2, v)
			buffer.writeu8(pixels, o + 3, 255)
			if n then
				buffer.writei8(normals, o, math.floor(n.X * 127 + 0.5))
				buffer.writei8(normals, o + 1, math.floor(n.Y * 127 + 0.5))
				buffer.writei8(normals, o + 2, math.floor(n.Z * 127 + 0.5))
				buffer.writeu8(normals, o + 3, 255)
			end
		end
	end
	return pixels, normals
end

local function red(state: Denoise.State, x: number, y: number): number
	return buffer.readu8(state.out, (y * state.w + x) * 4)
end

local function settings(mode: string, strength: number?, threshold: number?, depthSigma: number?): Denoise.Settings
	return { Enabled = true, EngineMode = mode, Strength = strength or 1, NormalPower = 8, SkipThreshold = threshold or 0, DepthSigma = depthSigma }
end

-- v14.1: a w x h depth buffer (f32 per pixel) filled by fn(x, y) -> distance
local function makeDepth(w: number, h: number, fn: (number, number) -> number): buffer
	local depth = buffer.create(w * h * 4)
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			buffer.writef32(depth, (y * w + x) * 4, fn(x, y))
		end
	end
	return depth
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
		print("[Smooth14SelfTest] " .. line)
	end

	----------------------------------------------------------------------------
	-- SMOOTH SHADOWS (Pbr.lua)
	----------------------------------------------------------------------------
	local okBasis = true
	for _, sun in { Vector3.yAxis, Vector3.xAxis, Vector3.new(0.95, 0.3, 0.1).Unit, Vector3.new(-0.2, 0.7, 0.6).Unit } do
		local T, B = Pbr.SunBasis(sun)
		if math.abs(T.Magnitude - 1) > 1e-4 or math.abs(B.Magnitude - 1) > 1e-4 or math.abs(T:Dot(sun)) > 1e-4 or math.abs(B:Dot(sun)) > 1e-4 or math.abs(T:Dot(B)) > 1e-4 then
			okBasis = false
		end
	end
	check("SunBasis: two unit vectors perpendicular to the sun and to each other", okBasis)

	local inside, inner, total = true, 0, 0
	for i = 0, 63 do
		for j = 0, 63 do
			local x, y = Pbr.ConcentricDisk((i + 0.5) / 64, (j + 0.5) / 64)
			local r = math.sqrt(x * x + y * y)
			if r > 1 + 1e-6 then
				inside = false
			end
			if r < 0.5 then
				inner += 1
			end
			total += 1
		end
	end
	local cx, cy = Pbr.ConcentricDisk(0.5, 0.5)
	check("ConcentricDisk: every point is inside the unit disc, the middle maps to the middle", inside and cx == 0 and cy == 0)
	check("ConcentricDisk: equal area (a quarter of the points inside radius 0.5)", math.abs(inner / total - 0.25) < 0.03, ("%.3f"):format(inner / total))

	local sun = Vector3.new(0.3, 0.8, 0.2).Unit
	local origin = Vector3.zero
	local T, B = Pbr.SunBasis(sun)
	local free = Pbr.SmoothShadow(origin, sun, 0.1, 8, 100, function(): boolean return false end, nil)
	local blocked = Pbr.SmoothShadow(origin, sun, 0.1, 8, 100, function(): boolean return true end, nil)
	check("SmoothShadow: nothing in the way gives 1.0, everything blocked gives 0.0", free == 1 and blocked == 0, ("%.2f / %.2f"):format(free, blocked))
	local half = Pbr.SmoothShadow(origin, sun, 0.1, 64, 100, function(_: Vector3, v: Vector3): boolean
		return v:Dot(T) > 0
	end, nil, T, B)
	check("SmoothShadow: an edge across half the sun disc gives about 0.5", math.abs(half - 0.5) < 0.12, ("%.3f"):format(half))
	local rnd = Random.new(7)
	local halfRandom = Pbr.SmoothShadow(origin, sun, 0.1, 64, 100, function(_: Vector3, v: Vector3): boolean
		return v:Dot(T) > 0
	end, function(): number
		return rnd:NextNumber()
	end)
	check("SmoothShadow: also about 0.5 with a random generator", math.abs(halfRandom - 0.5) < 0.2, ("%.3f"):format(halfRandom))
	local rgb = Pbr.SmoothShadowRGB(origin, sun, 0.1, 8, 100, function(): Vector3 return Vector3.new(1, 0.5, 0) end, nil)
	check("SmoothShadowRGB: the mean of the tinted light", (rgb - Vector3.new(1, 0.5, 0)).Magnitude < 1e-6)
	local zeroRadiusCalls = 0
	Pbr.SmoothShadow(origin, sun, 0, 16, 100, function(): boolean
		zeroRadiusCalls += 1
		return false
	end, nil)
	check("SmoothShadow: a point sun (radius 0) uses one ray, not 16", zeroRadiusCalls == 1, tostring(zeroRadiusCalls))

	----------------------------------------------------------------------------
	-- DENOISE (Denoise.lua)
	----------------------------------------------------------------------------
	-- flat picture stays flat, and the early-out says so
	do
		local pixels, normals = makeImage(8, 6, function() return 90, Vector3.yAxis end)
		local st = Denoise.NewState(8, 6)
		Denoise.Store(st, 0, 6, pixels, normals)
		Denoise.Run(st, settings("SpatialBlur"), 0, 6)
		local same = true
		for y = 0, 5 do
			for x = 0, 7 do
				if red(st, x, y) ~= 90 then
					same = false
				end
			end
		end
		check("SpatialBlur: a flat picture is unchanged", same)
		check("flat early-out: every pixel was skipped, none blurred", st.stats.pixelsFlat == 48 and st.stats.pixelsBlurred == 0, ("flat %d blurred %d"):format(st.stats.pixelsFlat, st.stats.pixelsBlurred))
	end

	-- SpatialBlur = box blur: one bright pixel spreads to 255 / 9 over its 3x3 area
	do
		local pixels = makeImage(7, 7, function(x: number, y: number) return if x == 3 and y == 3 then 252 else 0, nil end)
		local st = Denoise.NewState(7, 7)
		Denoise.Store(st, 0, 7, pixels, nil)
		Denoise.Run(st, settings("SpatialBlur"), 0, 7)
		check("SpatialBlur: the bright pixel becomes 252 / 9 = 28", red(st, 3, 3) == 28, tostring(red(st, 3, 3)))
		check("SpatialBlur: its 8 neighbours get 28, pixels 2 away stay 0", red(st, 2, 2) == 28 and red(st, 4, 4) == 28 and red(st, 1, 3) == 0 and red(st, 5, 5) == 0)
	end

	-- Strength 0.5 mixes half of the blur
	do
		local pixels = makeImage(7, 7, function(x: number, y: number) return if x == 3 and y == 3 then 252 else 0, nil end)
		local st = Denoise.NewState(7, 7)
		Denoise.Store(st, 0, 7, pixels, nil)
		Denoise.Run(st, settings("SpatialBlur", 0.5), 0, 7)
		check("Strength 0.5: halfway between the pixel (252) and the blur (28) = 140", red(st, 3, 3) == 140, tostring(red(st, 3, 3)))
	end

	-- Bilateral keeps the edge between two surfaces with different normals; SpatialBlur does not
	do
		local function edge(x: number): (number, Vector3?)
			if x < 4 then
				return 200, Vector3.yAxis
			end
			return 0, Vector3.xAxis
		end
		local pixels, normals = makeImage(8, 6, function(x: number) return edge(x) end)
		local spatial = Denoise.NewState(8, 6)
		Denoise.Store(spatial, 0, 6, pixels, normals)
		Denoise.Run(spatial, settings("SpatialBlur"), 0, 6)
		local bilateral = Denoise.NewState(8, 6)
		Denoise.Store(bilateral, 0, 6, pixels, normals)
		Denoise.Run(bilateral, settings("Bilateral"), 0, 6)
		check("SpatialBlur blurs across the edge (pixel next to it < 200)", red(spatial, 3, 3) < 200, tostring(red(spatial, 3, 3)))
		check("Bilateral keeps the edge sharp (200 and 0 stay)", red(bilateral, 3, 3) == 200 and red(bilateral, 4, 3) == 0, ("%d / %d"):format(red(bilateral, 3, 3), red(bilateral, 4, 3)))
	end

	-- Bilateral smooths noise on ONE surface (same normal everywhere)
	do
		local pixels, normals = makeImage(8, 6, function(x: number, y: number) return if (x + y) % 2 == 0 then 200 else 100, Vector3.yAxis end)
		local st = Denoise.NewState(8, 6)
		Denoise.Store(st, 0, 6, pixels, normals)
		Denoise.Run(st, settings("Bilateral"), 0, 6)
		local v = red(st, 3, 3)
		check("Bilateral: a checker pattern on one surface is smoothed towards the mean", v > 120 and v < 180, tostring(v))
	end

	-- unchanged rows are skipped the second time
	do
		local pixels, normals = makeImage(8, 6, function(x: number, y: number) return (x * 31 + y * 17) % 256, Vector3.yAxis end)
		local st = Denoise.NewState(8, 6)
		local s = settings("SpatialBlur")
		Denoise.Store(st, 0, 6, pixels, normals)
		Denoise.Run(st, s, 0, 6)
		local filteredBefore = st.stats.rowsFiltered
		Denoise.Store(st, 0, 6, pixels, normals) -- the very same picture again
		Denoise.Run(st, s, 0, 6)
		check("early-out: the same picture again filters no row", st.stats.rowsFiltered == filteredBefore and st.stats.rowsSkipped >= 6, ("filtered %d skipped %d"):format(st.stats.rowsFiltered, st.stats.rowsSkipped))
		local changed = makeImage(8, 6, function(x: number, y: number) return if y == 3 then 255 else (x * 31 + y * 17) % 256, Vector3.yAxis end)
		Denoise.Store(st, 3, 1, Denoise.Slice(changed, 8, 3, 1), nil)
		local runs = Denoise.Run(st, s, 2, 5)
		check("early-out: one changed row makes only itself and its two neighbours run again", st.stats.rowsFiltered == filteredBefore + 3 and #runs >= 1, ("filtered %d"):format(st.stats.rowsFiltered - filteredBefore))
	end

	-- a row whose neighbours have not arrived is shown raw, then filtered once they are there
	do
		local pixels = makeImage(8, 6, function(x: number, y: number) return if x == 3 and y == 2 then 252 else 0, nil end)
		local st = Denoise.NewState(8, 6)
		local s = settings("SpatialBlur")
		Denoise.Store(st, 2, 1, Denoise.Slice(pixels, 8, 2, 1), nil)
		local runs = Denoise.Run(st, s, 1, 4)
		check("missing neighbour rows: only the row that has data is written, and raw", #runs == 1 and runs[1][1] == 2 and runs[1][2] == 1 and red(st, 3, 2) == 252)
		Denoise.Store(st, 1, 1, Denoise.Slice(pixels, 8, 1, 1), nil)
		Denoise.Store(st, 3, 1, Denoise.Slice(pixels, 8, 3, 1), nil)
		Denoise.Run(st, s, 0, 5)
		check("...and filtered when the neighbours arrive", red(st, 3, 2) == 28, tostring(red(st, 3, 2)))
	end

	-- switching the engine redoes the whole picture
	do
		local pixels, normals = makeImage(8, 6, function(x: number) return if x < 4 then 200 else 0, if x < 4 then Vector3.yAxis else Vector3.xAxis end)
		local st = Denoise.NewState(8, 6)
		Denoise.Store(st, 0, 6, pixels, normals)
		Denoise.Run(st, settings("SpatialBlur"), 0, 6)
		local before = red(st, 3, 3)
		Denoise.Run(st, settings("Bilateral"), 0, 0) -- an empty range: a changed setting still redoes everything
		check("EngineMode switched at run time: SpatialBlur -> Bilateral changes the result", before < 200 and red(st, 3, 3) == 200, ("%d -> %d"):format(before, red(st, 3, 3)))
	end


	----------------------------------------------------------------------------
	-- v14.1: DEPTH in the Bilateral weight
	----------------------------------------------------------------------------
	-- two parallel surfaces (same normal, different distance): the normal alone blurs them, depth keeps the edge
	do
		local pixels, normals = makeImage(8, 6, function(x: number) return if x < 4 then 200 else 0, Vector3.yAxis end)
		local depth = makeDepth(8, 6, function(x: number) return if x < 4 then 5 else 20 end)
		local normalOnly = Denoise.NewState(8, 6)
		Denoise.Store(normalOnly, 0, 6, pixels, normals)
		Denoise.Run(normalOnly, settings("Bilateral"), 0, 6)
		local withDepth = Denoise.NewState(8, 6)
		Denoise.Store(withDepth, 0, 6, pixels, normals, depth)
		Denoise.Run(withDepth, settings("Bilateral", nil, nil, 0.1), 0, 6)
		check("Bilateral without depth blurs two parallel surfaces into each other (the old weak spot)", red(normalOnly, 3, 3) < 200, tostring(red(normalOnly, 3, 3)))
		check("Bilateral with depth keeps the edge between a near and a far surface (200 and 0 stay)", red(withDepth, 3, 3) == 200 and red(withDepth, 4, 3) == 0, ("%d / %d"):format(red(withDepth, 3, 3), red(withDepth, 4, 3)))
	end

	-- the same surface with a small depth change (1 percent) is still smoothed like before
	do
		local pixels, normals = makeImage(8, 6, function(x: number, y: number) return if (x + y) % 2 == 0 then 200 else 100, Vector3.yAxis end)
		local depth = makeDepth(8, 6, function(x: number) return 10 + 0.1 * x end)
		local a = Denoise.NewState(8, 6)
		Denoise.Store(a, 0, 6, pixels, normals)
		Denoise.Run(a, settings("Bilateral"), 0, 6)
		local b = Denoise.NewState(8, 6)
		Denoise.Store(b, 0, 6, pixels, normals, depth)
		Denoise.Run(b, settings("Bilateral", nil, nil, 0.1), 0, 6)
		check("smooth depth on one surface: result stays within 4 levels of the normal-only result", math.abs(red(a, 3, 3) - red(b, 3, 3)) <= 4, ("%d vs %d"):format(red(a, 3, 3), red(b, 3, 3)))
	end

	-- rows that arrive WITHOUT depth are filtered with the normal weight only (no waiting, no error)
	do
		local pixels, normals = makeImage(8, 6, function(x: number) return if x < 4 then 200 else 0, Vector3.yAxis end)
		local st = Denoise.NewState(8, 6)
		Denoise.Store(st, 0, 6, pixels, normals)
		Denoise.Run(st, settings("Bilateral", nil, nil, 0.1), 0, 6)
		check("DepthSigma > 0 but no depth buffer sent: falls back to normal-only filtering", red(st, 3, 3) < 200 and st.stats.rowsRaw == 0, tostring(red(st, 3, 3)))
	end

	-- depth arriving later (after the pixels) is picked up: the rows are filtered again
	do
		local pixels, normals = makeImage(8, 6, function(x: number) return if x < 4 then 200 else 0, Vector3.yAxis end)
		local depth = makeDepth(8, 6, function(x: number) return if x < 4 then 5 else 20 end)
		local st = Denoise.NewState(8, 6)
		Denoise.Store(st, 0, 6, pixels, normals)
		Denoise.Run(st, settings("Bilateral", nil, nil, 0.1), 0, 6)
		local before = red(st, 3, 3)
		Denoise.Store(st, 0, 6, pixels, normals, depth)
		Denoise.Run(st, settings("Bilateral", nil, nil, 0.1), 0, 6)
		check("depth that arrives later changes the result (rows marked dirty again)", before < 200 and red(st, 3, 3) == 200, ("%d -> %d"):format(before, red(st, 3, 3)))
	end

	-- changing DepthSigma redoes the whole picture
	do
		local pixels, normals = makeImage(8, 6, function(x: number) return if x < 4 then 200 else 0, Vector3.yAxis end)
		local depth = makeDepth(8, 6, function(x: number) return if x < 4 then 5 else 20 end)
		local st = Denoise.NewState(8, 6)
		Denoise.Store(st, 0, 6, pixels, normals, depth)
		Denoise.Run(st, settings("Bilateral", nil, nil, 0), 0, 6)
		local off = red(st, 3, 3)
		Denoise.Run(st, settings("Bilateral", nil, nil, 0.1), 0, 0)
		check("DepthSigma 0 -> 0.1 at run time: the edge becomes sharp", off < 200 and red(st, 3, 3) == 200, ("%d -> %d"):format(off, red(st, 3, 3)))
	end

	----------------------------------------------------------------------------
	-- CONFIG: RenderSettings
	----------------------------------------------------------------------------
	local saved = Config.Get().RenderSettings
	Config.Reset("RenderSettings")
	local rs = Config.Get().RenderSettings
	check("defaults: Denoise is OFF and SmoothShadows is OFF", rs.Denoise.Enabled == false and rs.SmoothShadows.Enabled == false)
	check("defaults: Denoise engine is SpatialBlur", rs.Denoise.EngineMode == "SpatialBlur")
	check("defaults: DepthSigma is 0.1 (v14.1)", rs.Denoise.DepthSigma == 0.1, tostring(rs.Denoise.DepthSigma))
	local okBadDepth = pcall(function()
		Config.Set({ RenderSettings = { Denoise = { DepthSigma = 5 } } })
	end)
	check("DepthSigma out of range (5) is rejected", not okBadDepth)
	Config.Set({ RenderSettings = { Denoise = { Enabled = true } } })
	local after = Config.Get().RenderSettings
	check("SetConfig merges: Enabled changed, the other fields kept", after.Denoise.Enabled == true and after.Denoise.EngineMode == "SpatialBlur" and after.SmoothShadows.Enabled == false)
	local okBad1 = pcall(function()
		Config.Set({ RenderSettings = { Denoise = { EngineMode = "Gaussian" :: any } } })
	end)
	local okBad2 = pcall(function()
		Config.Set({ RenderSettings = { SmoothShadows = { Samples = 1000 } } })
	end)
	local okBad3 = pcall(function()
		Config.Set({ RenderSettings = { Nope = {} } :: any })
	end)
	check("SetConfig rejects a wrong engine, a samples value out of range and an unknown group", not okBad1 and not okBad2 and not okBad3)
	check("a rejected change left the settings as they were", Config.Get().RenderSettings.Denoise.EngineMode == "SpatialBlur" and Config.Get().RenderSettings.SmoothShadows.Samples == 4)
	local copy = Config.Get()
	copy.RenderSettings.Denoise.Enabled = false
	check("GetConfig returns a copy (editing it does not change the live settings)", Config.Get().RenderSettings.Denoise.Enabled == true)
	Config.Reset("RenderSettings")
	check("Reset puts the defaults back", Config.Get().RenderSettings.Denoise.Enabled == false)
	Config.Set({ RenderSettings = saved }) -- leave the settings as the caller had them

	local summary = ("%d passed, %d failed"):format(passed, failed)
	print("[Smooth14SelfTest] " .. summary)
	table.insert(lines, summary)
	return { passed = passed, failed = failed, lines = lines }
end

return SelfTest
