--!strict
-- RayPartTracer / Renderer / Benchmark
-- Benchmark: the same picture with 1 worker and with N workers, to compare single- and multi-thread.

local RT: any = require(script.Parent.State)
local Constants = require(script.Parent.Constants)
local Types = require(script.Parent.Parent.Types)
local BENCH_SIZE = Constants.BENCH_SIZE
local BENCH_RUNS = Constants.BENCH_RUNS

----------------------------------------------------------------------------
-- BENCHMARK (1 thread vs many)
----------------------------------------------------------------------------
-- Renders the same ray traced picture (BENCH_SIZE pixels) from a frozen camera with each
-- thread count in turn and measures the time until every worker is done. Each count is run
-- BENCH_RUNS times; the faster run counts.

function RT.finishBench(b: any)
	local base = b.results[1].seconds
	for _, r in b.results do
		if r.workers == 1 then
			base = r.seconds
		end
	end
	for _, r in b.results do
		r.speedup = base / math.max(r.seconds, 1e-6)
		if b.detailed then
			r.efficiency = r.speedup / r.workers
			r.overPhysicalCores = if b.physicalCores then r.workers > b.physicalCores else nil
		end
	end
	RT.lastBench = b.results
	RT.bench = nil
	RT.resetProgress()
end

function RT.benchStep(cfg: Types.Config)
	local b = RT.bench
	if not b then
		return
	end
	local w, h
	if b.detailed then
		w, h = b.resolution, b.resolution
	else
		w, h = RT.pictureSize(BENCH_SIZE, b.viewport)
	end
	if not RT.ensureView(w, h) then
		return
	end
	RT.driveTextures(cfg)
	local count = b.counts[b.idx]
	if not RT.ensureWorkers(count) then
		RT.updateInfo(cfg, "RayTracing")
		return
	end
	if cfg.renderTextures and RT.textureLoading then
		RT.updateInfo(cfg, "RayTracing")
		return
	end

	if b.phase == "setup" then
		local look, key = RT.buildLook(cfg, false)
		local mode = if b.detailed then "PathTracing" else "RayTracing"
		RT.startJob(b.cf, b.fov, b.viewport, cfg, mode, true, {
			engine = "Classic",
			bounces = cfg.renderBounces,
			maxSamples = if b.detailed then b.samples else 1,
			budgetMs = cfg.renderBudgetMs,
			look = look,
			lookKey = key,
			sun = b.sun,
		})
		b.t0 = os.clock()
		b.phase = "run"
	elseif RT.doneCount >= #RT.actors then
		local seconds = os.clock() - b.t0
		b.phase = "setup"
		if b.detailed then
			local completedRun = b.run
			b.run += 1
			if completedRun == 0 then
				b.warmupSeconds = seconds -- deliberately excluded from the reported sample set
			else
				table.insert(b.currentRuns, seconds)
			end
			if b.run >= b.repeats + 1 then
				local sorted = table.clone(b.currentRuns)
			table.sort(sorted)
				local n = #sorted
				local median = if n % 2 == 1 then sorted[(n + 1) // 2] else (sorted[n // 2] + sorted[n // 2 + 1]) / 2
				table.insert(b.results, { workers = count, repeats = n, warmupSeconds = b.warmupSeconds, seconds = median, minSeconds = sorted[1], maxSeconds = sorted[n], repeatSeconds = b.currentRuns, allRunsAtLeast3Seconds = sorted[1] >= 3 })
				b.idx += 1
				b.run = 0
				b.currentRuns = {}
			else
				b.currentRunSeconds = seconds
			end
		else
			b.best = math.min(b.best or math.huge, seconds)
			b.run += 1
			if b.run >= BENCH_RUNS then
				table.insert(b.results, { workers = count, seconds = b.best })
				b.idx += 1
				b.run = 0
				b.best = nil
			end
		end
		if b.idx > #b.counts then
			RT.finishBench(b)
			return
		end
	end
	RT.updateInfo(cfg, "RayTracing")
end

return RT
