-- scenario.lua: drives the Renderer through its main flows (the fake workers live in common.lua).
local M, requirePath, loadCommon = ...
local emit, fmt = M.emit, M.fmt
local C = loadCommon()
local Renderer, Config = C.Renderer, C.Config
local frame, frames, step, api, snapshot, nudge, buildWorld = C.frame, C.frames, C.step, C.api, C.snapshot, C.nudge, C.buildWorld
local camera, STORE = M.camera, M.STORE
local workspace_ = M.workspace
-- ------------------------------------------------------------------------------------------------ the script
step("initial")
snapshot("initial")
frames(3)

step("path tracing, classic engine")
Config.Set({ renderMode = "PathTracing", renderSize = 48, renderWorkers = 2, renderIdleRefresh = 0.2, renderTextures = false })
frames(12)
snapshot("pt")
step("camera moves")
frames(6, 0.05, nudge)
snapshot("pt-moved")

step("world with textures, lights, sky, particles")
Config.Set({ renderTextures = true, renderPbr = true, renderNeonNEE = true, renderParticles = true })
M.BAD_IMAGES = { ["rbxassetid://222"] = true } -- one texture cannot be read
local world = buildWorld()
frames(60, 0.1)
snapshot("world")
M.BAD_IMAGES = nil
Renderer.RefreshTextures() -- retries the failed image
frames(40, 0.1)
snapshot("textures-refreshed")
step("part changes")
world.box.Color = Color3.fromRGB(10, 200, 10)
world.box.Parent = nil
world.box.Parent = workspace_
frames(20, 0.1)

step("realtime engine")
Config.Set({ renderMode = "RayTracing", renderEngine = "Realtime", renderTargetFps = 30 })
frames(25, 0.04, nudge)
snapshot("realtime")
Config.Set({ renderRTContinuous = true, renderMoveBlock = 2, renderPbrUltra = true })
frames(15, 0.04, nudge)
snapshot("realtime-continuous")

step("denoise of the pixel buffer")
Config.Set({ renderMode = "RayTracing", RenderSettings = { Denoise = { Enabled = true, EngineMode = "Bilateral" } } })
frames(15, 0.05, nudge)
snapshot("denoise-bilateral")
Config.Set({ RenderSettings = { Denoise = { EngineMode = "SpatialBlur" } } })
frames(10, 0.05, nudge)
Config.Set({ RenderSettings = { Denoise = { Enabled = false }, SmoothShadows = { Enabled = true } } })
frames(10, 0.05, nudge)
snapshot("denoise-off")

step("still render")
Config.Set({ renderSize = 40, stillSamples = 2, stillBudgetMs = 30 })
Renderer.RenderStill()
local phases = {}
for i = 1, 400 do
	frame(0.05)
	local ph = Renderer.GetStillPhase()
	if phases[#phases] ~= ph then phases[#phases + 1] = ph emit("still phase -> " .. tostring(ph)) end
	if ph == "render" and i > 20 then Renderer.FinishStill() end
	if ph == "done" then break end
end
snapshot("still")
Renderer.RenderStill() -- again, from done
for i = 1, 400 do
	frame(0.05)
	local ph = Renderer.GetStillPhase()
	if ph == "render" then Renderer.FinishStill() end
	if ph == "done" then break end
end
Renderer.ExitStill()
frames(8)
snapshot("still-exited")

step("benchmark")
Config.Set({ renderSize = 32 })
Renderer.Benchmark({ 1, 2 })
for i = 1, 600 do
	frame(0.05)
	local b = Renderer.GetBenchmark()
	if not b or b.done or b.finished then emit("benchmark ended at frame " .. i) break end
end
snapshot("benchmark")
Renderer.CancelBenchmark()
Renderer.BenchmarkDetailed({ workers = { 1, 2 }, repeats = 2, samples = 16, resolution = 256 })
frames(40, 0.05)
snapshot("benchmark-detailed")
Renderer.CancelBenchmark()
frames(5)

Config.Set({ renderSize = 40 })
frames(10)

step("worker errors")
C.failNext("error")
Renderer.Restart()
frames(12)
snapshot("after-one-error")
for i = 1, 4 do
	C.failNext("error")
	Renderer.Restart()
	frames(10)
end
snapshot("after-many-errors")
api("mode after errors", Renderer.GetMode())

step("restart and back to default")
Config.Set({ renderMode = "PathTracing", renderEngine = "Classic" })
frames(12)
Renderer.Restart()
frames(6)
api("GetFrame", Renderer.GetFrame())
Config.Set({ renderMode = "Default" })
frames(6)
snapshot("default-again")

emit("=== end")
emit("PIXEL_WRITES " .. M.PIXEL_WRITES .. " IMAGES " .. M.IMAGES)
