--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local DiagConfig = require(script.Parent.DiagConfig)
local TestScene = require(script.Parent.TestScene)
local ImageMetrics = require(script.Parent.ImageMetrics)
local Probe = require(script.Parent.Probe)
local TextureStates = require(script.Parent.TextureStates)
local Reporter = require(script.Parent.Reporter)

local Runner = {}
local api = require(ReplicatedStorage:WaitForChild("RayPartTracer"))

local function waitForPicture(timeout: number): boolean
	local started = os.clock()
	while not api.IsPictureDone() and os.clock() - started < timeout do task.wait(0.1) end
	return api.IsPictureDone()
end

local function measureCell(material: string, geometry: string, mode: string, detail: number, reflectance: number?, sampleOverride: number?): any
	local originalConfig = api.GetConfig()
	local cell = TestScene.Place(material, geometry, reflectance)
	local samples = sampleOverride or (if mode == "PathTracing" then 64 else 1)
	api.SetConfig({ renderMode = mode, renderEngine = "Classic", renderSize = DiagConfig.resolution, renderMaxSamples = samples, renderMaterialDetail = detail, renderReflections = true, renderShadows = true, diagEnabled = true, diagSeed = DiagConfig.seed })
	api.RestartRender()
	local complete = waitForPicture(180)
	local frame = api.GetFrame()
	local row: any = { id = "B-Matrix", status = "NOT RUN", material = material, geometry = geometry, mode = mode, detail = detail, reflectance = reflectance, requestedSamples = samples, seed = DiagConfig.seed }
	if not (complete and frame) then
		cell:Destroy()
		api.SetConfig(originalConfig)
		api.SetConfig({ renderMode = "Default", diagEnabled = false, diagInjectWorkerError = false })
		return row
	end
	row.completedSamples = api.GetState().passes
	cell.Transparency = 1
	api.RestartRender()
	local baselineComplete = waitForPicture(180)
	local baseline = api.GetFrame()
	if baselineComplete and baseline and baseline.w == frame.w and baseline.h == frame.h then
		local mask, maskPixels = ImageMetrics.MaskFromDifference(frame.rgba, baseline.rgba, frame.w, frame.h, 2)
		row.maskPixels = maskPixels
		row.maskCoverage = maskPixels / (frame.w * frame.h)
		row.maskedMeanLuma = ImageMetrics.MeanLuma(frame.rgba, frame.w, frame.h, mask)
		row.maskedLumaStdDev = ImageMetrics.LumaStdDev(frame.rgba, frame.w, frame.h, mask)
		row.maskedBrightestPixel = ImageMetrics.BrightestPixel(frame.rgba, frame.w, frame.h, mask)
		row.maskedFireflies = ImageMetrics.Fireflies(frame.rgba, frame.w, frame.h, 4, 0.6, mask)
		row.maskBaseline = "same scene and camera with subject Transparency=1; RGB delta > 2 byte levels"
		row.status = "MEASURED"
	else
		row.maskStatus = "NOT RUN: hidden-object baseline did not complete or dimensions differed"
	end
	cell.Transparency = 0
	api.SetConfig({ renderReflections = false })
	api.RestartRender()
	local reflectionComplete = waitForPicture(180)
	local reflectionOff = api.GetFrame()
	if reflectionComplete and reflectionOff and reflectionOff.w == frame.w and reflectionOff.h == frame.h then
		local reflectionMask, reflectionPixels = ImageMetrics.MaskFromDifference(frame.rgba, reflectionOff.rgba, frame.w, frame.h, 2)
		row.reflectionChangedPixels = reflectionPixels
		row.reflectionCoverage = reflectionPixels / (frame.w * frame.h)
		row.reflectionMask = "renderReflections=true versus false; changed RGB pixels over 2 byte levels"
	else
		row.reflectionStatus = "NOT RUN: reflection-off render unavailable"
	end
	api.SetConfig({ renderReflections = true, renderShadows = false })
	api.RestartRender()
	local shadowComplete = waitForPicture(180)
	local shadowsOff = api.GetFrame()
	if shadowComplete and shadowsOff and shadowsOff.w == frame.w and shadowsOff.h == frame.h then
		local shadowMask, shadowPixels = ImageMetrics.MaskFromDifference(frame.rgba, shadowsOff.rgba, frame.w, frame.h, 2)
		row.shadowAreaPixels = shadowPixels
		row.shadowAreaCoverage = shadowPixels / (frame.w * frame.h)
		row.shadowMask = "renderShadows=true versus false; changed RGB pixels over 2 byte levels"
	else
		row.shadowStatus = "NOT RUN: shadows-off render unavailable"
	end
	row.frameMeanLuma = ImageMetrics.MeanLuma(frame.rgba, frame.w, frame.h)
	row.stats, row.diag = api.GetStats(), api.GetDiag()
	cell:Destroy()
	api.SetConfig(originalConfig)
	api.SetConfig({ renderMode = "Default", diagEnabled = false, diagInjectWorkerError = false })
	return row
end

function Runner.Run(options: any?): any
	options = options or {}
	local phases = options.phases or { "smoke", "matrix", "textures", "modes", "perf", "bugs" }
	local phaseSet: {[string]: boolean} = {}
	for _, phase in phases do phaseSet[phase] = true end
	local report: any = {
		generatedAt = DateTime.now():ToIsoDate(),
		environment = { studioVersion = "RECORD MANUALLY", cpuModel = "RECORD MANUALLY", physicalCores = "RECORD MANUALLY", ram = "RECORD MANUALLY", context = "RECORD Studio or published client MANUALLY", config = api.GetConfig(), seed = DiagConfig.seed },
		results = {},
	}
	if phaseSet.smoke then
		table.insert(report.results, { id = "T0", status = "NOT RUN", summary = "Run the unmodified v9 smoke pass first (both modes, panel, RenderStill, Benchmark); record every Output error." })
	end
	if phaseSet.matrix then
		TestScene.Build()
		local materials = options.materials or DiagConfig.materials
		local geometries = options.geometries or DiagConfig.geometries
		local modes = options.modes or DiagConfig.modes
		local details = options.details or DiagConfig.details
		local measuredRows = {}
		for _, mat in materials do for _, geo in geometries do for _, mode in modes do for _, detail in details do
			local row = measureCell(mat, geo, mode, detail)
			table.insert(report.results, row)
			table.insert(measuredRows, row)
			if mat == "Glass" then
				local glassRow = measureCell(mat, geo, mode, detail, 0.3)
				table.insert(report.results, glassRow)
				table.insert(measuredRows, glassRow)
			end
		end end end end
		if options.reduced256 == true then
			for _, mat in { "Plastic", "Metal", "Glass", "Neon", "Ice" } do
				for _, geo in { "Box", "Sphere" } do
					local row = measureCell(mat, geo, "PathTracing", 0, if mat == "Glass" then 0.3 else nil, 256)
					row.id = "B-Matrix-256"
					table.insert(report.results, row)
				end
			end
		end
		local paired = {}
		for _, row in measuredRows do
			if row.maskedMeanLuma then
				local key = table.concat({ row.material, row.geometry, tostring(row.detail), tostring(row.reflectance or 0) }, "|")
				paired[key] = paired[key] or {}
				paired[key][row.mode] = row.maskedMeanLuma
			end
		end
		for key, values in paired do
			if values.RayTracing and values.PathTracing then
				table.insert(report.results, { id = "B7-mask", status = "MEASURED", case = key, rtToPtRatio = if values.PathTracing > 0 then values.RayTracing / values.PathTracing else nil, acceptedRange = "0.8–1.25" })
			end
		end
		TestScene.Clear()
	end
	if phaseSet.textures then
		table.insert(report.results, { id = "T1-T3", status = "NOT RUN", summary = "Manual asset permission and image ownership required; see TextureStates.Instructions().", current = TextureStates.Snapshot(api) })
	end
	if phaseSet.modes then
		table.insert(report.results, { id = "T5-T9", status = "NOT RUN", summary = "Reference-frame convergence, texture transitions, bleeding/AO, and determinism need controlled Studio captures." })
	end
	if phaseSet.perf then
		local benchOk, benchError = pcall(function()
			api.BenchmarkDetailed({ workers = options.workerCounts or { 1, 2, 4, 8, 16 }, resolution = 256, samples = 32, repeats = 5, physicalCores = options.physicalCores })
		end)
		if benchOk then
			local started = os.clock()
			while api.GetBenchmark().running and os.clock() - started < 1200 do task.wait(0.5) end
			local benchmark = api.GetBenchmark()
			table.insert(report.results, { id = "T10", status = if benchmark.running then "NOT RUN" else "MEASURED", benchmark = benchmark, resolution = "256x256", samples = 32, warmupRunsDiscarded = 1, repeats = 5, physicalCores = options.physicalCores or "RECORD MANUALLY", summary = if benchmark.running then "Benchmark timed out before completion." else "Per-worker medians, minima, maxima and efficiencies; check allRunsAtLeast3Seconds before accepting." })
		else
			table.insert(report.results, { id = "T10", status = "NOT RUN", summary = tostring(benchError) })
		end
		local probeOk, probe = pcall(function() return Probe.Sample(30) end)
		table.insert(report.results, { id = "T13", status = if probeOk then "MEASURED" else "NOT RUN", probe = if probeOk then probe else nil, summary = if probeOk then "30-second main-thread probe; worker heap values are in GetDiag().heapKB." else tostring(probe) })
		for _, id in { "T11", "T12", "T14", "T15", "T16", "T17" } do
			table.insert(report.results, { id = id, status = "NOT RUN", summary = "Requires a configured sweep or manual Studio/MicroProfiler capture; see the work order." })
		end
	end
	if phaseSet.bugs then
		for n = 1, 15 do table.insert(report.results, { id = "B" .. n, status = "NOT RUN", summary = "Studio repro/evidence not collected." }) end
	end
	if phaseSet.smoke or phaseSet.matrix or phaseSet.textures or phaseSet.modes or phaseSet.perf or phaseSet.bugs then Reporter.Emit(report) end
	return report
end

Runner.MeasureCell = measureCell
Runner.Probe = Probe
Runner.TestScene = TestScene
Runner.ImageMetrics = ImageMetrics
Runner.TextureStates = TextureStates
return Runner
