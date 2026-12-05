--!strict
-- RayPartTracer / Renderer / Results
-- Everything the workers send back (rows, G records, errors) and the optional denoise of the pixel buffer (RenderSettings.Denoise).

local RT: any = require(script.Parent.State)
local Constants = require(script.Parent.Constants)
local Types = require(script.Parent.Parent.Types)
local Config = require(script.Parent.Parent.Config)
local Denoise = require(script.Parent.Parent.Denoise) -- v14: optional 3x3 filter of the pixel buffer (RenderSettings.Denoise)
local WORKER_MAX_RETRIES = Constants.WORKER_MAX_RETRIES
local WORKER_RETRY_WINDOW = Constants.WORKER_RETRY_WINDOW

-- State that only this part uses (the other parts do not touch it).
local workerErrors = 0

-- Everything the workers send arrives here (on the main thread).
----------------------------------------------------------------------------
-- v14: DENOISE OF THE PIXEL BUFFER (RenderSettings.Denoise)
--   Enabled = false : dnState is nil and the bands go straight to the picture (the v13.9 path, no copy, no work).
--   Enabled = true  : every band is stored in dnState, the 3x3 filter (Denoise.lua) runs on the band plus one
--                     row on each side, and the filtered rows are written.
--   It can be switched at any moment: switching off puts the raw rows back, switching on starts from the
--   picture that is on screen (SpatialBlur) or waits for the normals (Bilateral: the look changes, so the
--   workers start a new picture that carries them).
-- Only the live view uses it. The SVGF pipeline (renderDenoise, G records) and the still render have their own
-- denoisers and are left alone.
----------------------------------------------------------------------------
function RT.denoiseRelease(target: EditableImage?)
	local st = RT.dnState
	if not st then
		return
	end
	RT.dnState = nil
	if target and st.w == RT.width and st.h == RT.height then
		for _, run in Denoise.RawRuns(st) do
			target:WritePixelsBuffer(Vector2.new(0, run[1]), Vector2.new(st.w, run[2]), Denoise.Slice(st.src, st.w, run[1], run[2]))
		end
	end
end

function RT.denoiseWrite(target: EditableImage, st: Denoise.State, runs: { { number } })
	for _, run in runs do
		target:WritePixelsBuffer(Vector2.new(0, run[1]), Vector2.new(st.w, run[2]), Denoise.Slice(st.out, st.w, run[1], run[2]))
	end
end

-- Make sure dnState exists and fits the picture. Called once per message while Enabled.
function RT.denoisePrepare(settings: Types.DenoiseSettings, target: EditableImage)
	local st = RT.dnState
	if st and (st.w ~= RT.width or st.h ~= RT.height) then
		RT.dnState = nil
		st = nil
	end
	if st then
		return
	end
	local fresh = Denoise.NewState(RT.width, RT.height)
	fresh.job = RT.jobId
	RT.dnState = fresh
	if settings.EngineMode ~= "Bilateral" then
		-- start from what is on the screen now, so a finished picture is filtered at once
		local ok, pixels = pcall(function()
			return target:ReadPixelsBuffer(Vector2.zero, Vector2.new(RT.width, RT.height))
		end)
		if ok and typeof(pixels) == "buffer" then
			Denoise.Seed(fresh, pixels :: buffer)
			RT.denoiseWrite(target, fresh, Denoise.Run(fresh, settings, 0, RT.height))
		end
	end
end

-- One band (rows y0 .. y0 + rows - 1) through the filter. nrmData = the normal string of the band (or nil).
function RT.denoiseBand(target: EditableImage, settings: Types.DenoiseSettings, job: number, y0: number, rows: number, data: buffer, nrmData: string?, depData: string?)
	local st = RT.dnState
	if not st then
		return
	end
	local started = os.clock()
	-- A new job does NOT clear the stored rows: src always holds the newest pixels of every row, and a row is
	-- filtered again whenever a row next to it changes, so the picture becomes right as the bands arrive. Keeping
	-- the rows is what lets the "unchanged row" early-out work when a still scene is drawn again and again.
	st.job = job
	Denoise.Store(st, y0, rows, data, if nrmData then buffer.fromstring(nrmData) else nil, if depData then buffer.fromstring(depData) else nil)
	RT.denoiseWrite(target, st, Denoise.Run(st, settings, y0 - 1, y0 + rows + 1))
	RT.dnMs = RT.dnMs * 0.95 + (os.clock() - started) * 1000 * 0.05
end

function RT.onResult(message: any)
	if message.err then
		local now = os.clock()
		if now - RT.lastWorkerErrorAt > WORKER_RETRY_WINDOW then
			workerErrors = 0
		end
		RT.lastWorkerErrorAt = now
		workerErrors += 1
		if workerErrors <= WORKER_MAX_RETRIES then
			warn(("RayPartTracer: a render worker failed, rebuilding the workers (%d/%d):\n%s"):format(workerErrors, WORKER_MAX_RETRIES, tostring(message.err)))
			RT.destroyWorkers() -- the next frame creates fresh ones
			RT.resetProgress()
			local st = RT.still
			if st and (st.phase == "render" or st.phase == "dump") then
				st.phase = "start"
			end
			local b = RT.bench
			if b then
				b.phase = "setup"
				b.run = 0
				b.best = nil
				if b.detailed then
					b.currentRuns = {}
					b.warmupSeconds = nil
				end
			end
			return
		end
		RT.failToDefault("RayPartTracer render worker error, switching back to Default:\n" .. tostring(message.err))
		return
	end

	local slot = (message.worker :: number) + 1

	if message.ready then
		if message.post then
			if not RT.postReady[slot] then
				RT.postReady[slot] = true
				RT.postReadyCount += 1
			end
		elseif message.role == "Probe" then
			if not RT.probeReady[slot] then
				RT.probeReady[slot] = true
				RT.probeReadyCount += 1
			end
		elseif not RT.workerReady[slot] then
			RT.workerReady[slot] = true
			RT.readyCount += 1
		end
		return
	end

	-- v11: probe records go to every other worker and probe Actor
	if message.probe then
		for _, worker in RT.actors do
			worker:SendMessage("Probes", { data = message.data })
		end
		for index, probe in RT.probeActors do
			if index ~= slot then
				probe:SendMessage("Probes", { data = message.data })
			end
		end
		return
	end

	-- v11: a finished stripe of the picture from a post Actor
	if message.post then
		local target = RT.image
		if target and message.job == RT.jobId and RT.imgW > 0 and message.rows * RT.imgW * 4 == #message.data then
			target:WritePixelsBuffer(Vector2.new(0, message.row), Vector2.new(RT.imgW, message.rows), buffer.fromstring(message.data))
		end
		return
	end

	-- v9: the answer to "Dump" (still render): the average colour of every pixel of the worker's rows.
	if message.hdr then
		local st = RT.still
		if st and st.phase == "dump" and message.job == st.jobId then
			for _, band in message.hdr do
				local data = buffer.fromstring(band[3])
				buffer.copy(st.hdr, band[1] * st.w * 12, data, 0, buffer.len(data))
			end
			st.dumpCount += 1
		end
		return
	end

	-- A result of an older job (camera moved, size changed...): ignore it.
	if message.job ~= RT.jobId then
		return
	end

	local target = RT.image
	if message.fmt == "G" then
		RT.routeBands(message) -- v11: G records are denoised by the post Actors
	else
		-- v14: the denoiser is looked up once per message; when it is off this is one table read and nothing else
		local denoiseSettings = Config.Read().RenderSettings.Denoise
		local denoiseOn = denoiseSettings.Enabled and target ~= nil
		if denoiseOn then
			RT.denoisePrepare(denoiseSettings, target :: EditableImage)
		elseif RT.dnState ~= nil then
			RT.denoiseRelease(target) -- switched off: bypass, and put the raw rows back
		end
		for _, band in message.bands do
			local data = buffer.fromstring(band[3])
			local captured = RT.diagFrameBuffer
			if captured and Config.Read().diagEnabled then
				buffer.copy(captured, band[1] * RT.width * 4, data, 0, buffer.len(data))
			end
			if target then
				if denoiseOn then
					RT.denoiseBand(target, denoiseSettings, message.job, band[1], band[2], data, band[4], band[5])
				else
					target:WritePixelsBuffer(Vector2.new(0, band[1]), Vector2.new(RT.width, band[2]), data)
				end
			end
			RT.rowsDone += band[2]
		end
	end

	RT.workerPasses[slot] = message.passes
	if Config.Read().diagEnabled and message.diag then
		for _, key in { "rays", "primaryRays", "shadowRaycasts", "bounceRays", "setupRays", "shadowRays", "passThrough", "misses", "fireflyClamped", "nonFinite" } do
			RT.diagTotals[key] += message.diag[key] or 0
		end
		for name, count in message.diag.hitsByMaterial or {} do RT.diagTotals.hitsByMaterial[name] = (RT.diagTotals.hitsByMaterial[name] or 0) + count end
		RT.diagTotals.workers[message.worker + 1] = message.diag
		RT.diagTotals.heapKB[message.worker + 1] = message.heapKB
	end
	if message.passSeconds and message.passSeconds > 0 then
		RT.rtPassSeconds[slot] = message.passSeconds
	end
	local done = message.done == true
	if done and not RT.workerDone[slot] then
		RT.workerDone[slot] = true
		RT.doneCount += 1
	elseif not done and RT.workerDone[slot] then
		RT.workerDone[slot] = nil
		RT.doneCount -= 1
	end
end

function RT.safeOnResult(message: any)
	local ok, err = xpcall(RT.onResult, debug.traceback, message)
	if not ok then
		RT.failToDefault("RayPartTracer renderer error, switching back to Default:\n" .. tostring(err))
	end
end

return RT
