--!nonstrict
-- v14.3 SELF TEST of the foreground layer. Nothing in the library requires this file.
-- It checks the pure maths of the character shadow (Layers/ShadowMath.lua) and the new RenderSettings.ForegroundLayer
-- (defaults, limits). It does NOT test the screen layers themselves: those need a running game
-- (ViewportFrame, EditableImage, Raycast), see the README section "Foreground layer".
--
-- Studio command bar:
--   require(game.ReplicatedStorage.RayPartTracerDiagnostics.ForegroundLayerSelfTest).Run()   -- dev.project.json only
-- Returns { passed = n, failed = n, lines = { string } } and prints one line per check. Every line should say PASS.

local Library = game:GetService("ReplicatedStorage"):WaitForChild("RayPartTracer")
local ShadowMath = require(Library:WaitForChild("Layers"):WaitForChild("ShadowMath"))
local Config = require(Library:WaitForChild("Config"))

local SelfTest = {}

function SelfTest.Run()
	local passed, failed = 0, 0
	local lines = {}

	local function check(name, ok, detail)
		if ok then
			passed += 1
		else
			failed += 1
		end
		local line = (if ok then "PASS  " else "FAIL  ") .. name .. (if detail then "  (" .. detail .. ")" else "")
		table.insert(lines, line)
		print("[ForegroundLayerSelfTest] " .. line)
	end

	local function near(a, b, eps)
		return math.abs(a - b) <= (eps or 1e-6)
	end

	----------------------------------------------------------------------------
	-- ray / segment distance
	----------------------------------------------------------------------------
	-- ray along +x from the origin, a vertical segment at x = 5, z = 2
	local d, s, u = ShadowMath.RaySegmentDistance(0, 0, 0, 1, 0, 0, 5, -1, 2, 5, 1, 2)
	check("ray/segment: a ray passing 2 away from a segment gives 2", near(d, 2) and near(s, 5) and near(u, 0.5), ("d=%.3f s=%.3f u=%.3f"):format(d, s, u))

	d = ShadowMath.RaySegmentDistance(0, 0, 0, -1, 0, 0, 5, -1, 2, 5, 1, 2)
	check("ray/segment: a ray pointing AWAY from the segment measures from its start (sqrt(29))", near(d, math.sqrt(29), 1e-5), ("%.4f"):format(d))

	d = ShadowMath.RaySegmentDistance(0, 0, 0, 1, 0, 0, 3, 4, 0, 3, 4, 0)
	check("ray/segment: a segment that is a single point", near(d, 4), ("%.4f"):format(d))

	d = ShadowMath.RaySegmentDistance(0, 0, 0, 1, 0, 0, 2, 3, 0, 8, 3, 0)
	check("ray/segment: parallel ray and segment keep their distance", near(d, 3), ("%.4f"):format(d))

	d, s, u = ShadowMath.RaySegmentDistance(0, 0, 0, 1, 0, 0, 5, 10, 0, 5, 20, 0)
	check("ray/segment: the end of the segment is used when the closest point is beyond it", near(d, 10) and near(u, 0), ("d=%.3f u=%.3f"):format(d, u))

	----------------------------------------------------------------------------
	-- coverage and alpha
	----------------------------------------------------------------------------
	check("coverage: inside the radius is 1, far outside is 0, the radius itself about 0.5",
		ShadowMath.Coverage(0, 1, 0.1) == 1 and ShadowMath.Coverage(5, 1, 0.1) == 0 and near(ShadowMath.Coverage(1, 1, 0.1), 0.5, 1e-6))

	-- sun straight above (0,1,0); one horizontal capsule 3 studs above the ground, radius 0.5, along x
	local caps = { -1, 3, 0, 1, 3, 0, 0.5 }
	local under = ShadowMath.Alpha(0, 0, 0, 0, 1, 0, caps, 1, 0.05, 0.06, 1)
	local aside = ShadowMath.Alpha(0, 0, 4, 0, 1, 0, caps, 1, 0.05, 0.06, 1)
	check("alpha: dark right below a capsule, clear 4 studs beside it", under > 0.95 and aside < 0.01, ("%.3f / %.3f"):format(under, aside))

	-- penumbra: the same thin capsule 1 stud and 10 studs above the point. The far one is softer (never fully dark).
	local thin1 = ShadowMath.Alpha(0, 0, 0, 0, 1, 0, { -1, 1, 0, 1, 1, 0, 0.2 }, 1, 0.05, 0.06, 1)
	local thin10 = ShadowMath.Alpha(0, 0, 0, 0, 1, 0, { -1, 10, 0, 1, 10, 0, 0.2 }, 1, 0.05, 0.06, 1)
	check("alpha: the shadow of a thin capsule gets softer (lighter) the farther away it is", thin1 > thin10 and thin1 > 0.9, ("%.3f vs %.3f"):format(thin1, thin10))

	local grown = ShadowMath.Alpha(0, 0, 0.7, 0, 1, 0, caps, 1, 0.05, 0.06, 1)
	local grown135 = ShadowMath.Alpha(0, 0, 0.7, 0, 1, 0, caps, 1, 0.05, 0.06, 1.35)
	check("alpha: a bigger `grow` never makes the shadow smaller (the Max level uses it as a pre-test)", grown135 >= grown and grown135 > 0.3, ("%.3f -> %.3f"):format(grown, grown135))

	-- two capsules together cast MORE shadow than one (the point is next to both, in their penumbra)
	local two = ShadowMath.Alpha(0, 0, 0.3, 0, 1, 0, { -1, 3, 0, 1, 3, 0, 0.3, -1, 2, 0, 1, 2, 0, 0.3 }, 2, 0.05, 0.06, 1)
	local one = ShadowMath.Alpha(0, 0, 0.3, 0, 1, 0, { -1, 3, 0, 1, 3, 0, 0.3 }, 1, 0.05, 0.06, 1)
	check("alpha: two capsules cast clearly more shadow than one", two > one + 0.1, ("%.3f > %.3f"):format(two, one))

	----------------------------------------------------------------------------
	-- plane, spot, mix
	----------------------------------------------------------------------------
	local t = ShadowMath.RayPlane(0, 5, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0)
	check("ray/plane: a ray going down from height 5 meets the ground after 5", t ~= nil and near(t, 5))
	check("ray/plane: a parallel ray and a plane BEHIND the ray give nothing",
		ShadowMath.RayPlane(0, 5, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0) == nil and ShadowMath.RayPlane(0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0) == nil)

	check("spot: 1 in the middle, 0 at the radius and beyond", ShadowMath.Spot(0, 2) == 1 and ShadowMath.Spot(2, 2) == 0 and ShadowMath.Spot(5, 2) == 0)

	local r, g, b, a = ShadowMath.Mix(1, 0.5, 1, 0.5, 0.2)
	check("mix: a full shadow is opaque black, whatever the bounce colour", a == 1 and r == 0 and g == 0 and b == 0)
	r, g, b, a = ShadowMath.Mix(0, 0.5, 1, 0.5, 0.2)
	check("mix: no shadow leaves the bounce colour with its own alpha", near(a, 0.5) and near(r, 1) and near(g, 0.5) and near(b, 0.2))
	r, g, b, a = ShadowMath.Mix(0, 0, 1, 1, 1)
	check("mix: nothing at all is fully transparent", a == 0)

	----------------------------------------------------------------------------
	-- settings
	----------------------------------------------------------------------------
	local saved = Config.Get().RenderSettings
	Config.Reset("RenderSettings")
	local fg = Config.Get().RenderSettings.ForegroundLayer
	check("defaults: the layer is OFF, Medium quality", fg.Enabled == false and fg.ShadowQuality == "Medium" and fg.MaxCharacters == 4)

	Config.Set({ RenderSettings = { ForegroundLayer = { Enabled = true, ShadowQuality = "Max", MaxDistance = 60 } } })
	fg = Config.Get().RenderSettings.ForegroundLayer
	check("SetConfig changes only the listed fields", fg.Enabled == true and fg.ShadowQuality == "Max" and fg.MaxDistance == 60 and fg.MaxCharacters == 4)

	local bad1 = pcall(function()
		Config.Set({ RenderSettings = { ForegroundLayer = { ShadowQuality = "Ultra" } } })
	end)
	local bad2 = pcall(function()
		Config.Set({ RenderSettings = { ForegroundLayer = { MaxCharacters = 0 } } })
	end)
	local bad3 = pcall(function()
		Config.Set({ RenderSettings = { ForegroundLayer = { Shadows = true } } })
	end)
	check("SetConfig rejects an unknown quality, a value out of range and an unknown field", not bad1 and not bad2 and not bad3)
	check("a rejected change left the settings as they were", Config.Get().RenderSettings.ForegroundLayer.ShadowQuality == "Max")

	Config.Reset("RenderSettings")
	check("Reset puts the defaults back", Config.Get().RenderSettings.ForegroundLayer.Enabled == false)
	Config.Set({ RenderSettings = saved }) -- leave the settings as the caller had them

	local summary = ("%d passed, %d failed"):format(passed, failed)
	print("[ForegroundLayerSelfTest] " .. summary)
	table.insert(lines, summary)
	return { passed = passed, failed = failed, lines = lines }
end

return SelfTest
