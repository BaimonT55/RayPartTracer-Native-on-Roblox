--!strict
-- RENDERWORKER v11 (one parallel render thread; or one PROBE thread when the attribute Role = "Probe")
-- -----------------------------------------
-- The Renderer clones this script (and TraceCore) into several Actors. Each Actor is a
-- separate Lua VM that Roblox may run on a different CPU core, so N workers render N
-- pieces of the picture at the same time. ONE worker = single thread, the thing the
-- "1 thread vs many" benchmark compares against.
--
-- THIS SCRIPT IS A TEMPLATE. Keep it a LocalScript with Enabled = false, as a child of the
-- RayPartTracer module. The Renderer clones it into an Actor (under PlayerGui), sets
-- Enabled = true, and only then does it run.
--
-- WHO RENDERS WHAT
--   The picture is cut into bands of `bandRows` (4) rows. Band b belongs to worker
--   (b % workerCount). A worker only keeps memory for ITS rows:
--     pixels : 4 B/px  the tone-mapped picture it sends to the main thread
--     accum  : 16 B/px path tracing only: running AVERAGE r, g, b (floats) and the sample count n
--
-- MESSAGES
--   main -> worker : "Job"  new picture / changed settings (full description)
--                    "Cam"  v9, realtime engine only, EVERY frame: newest camera + moving flag
--                    "Dump" v9, still render: send the HDR average of all my pixels
--                    "Stop"
--   worker -> main : BindableEvent "Result" (a sibling of the Actors)
--     { worker, ready = true }
--     { worker, job, bands, passes, done, passSeconds }   finished rows (bands = {{firstRow, rowCount, bytesString}})
--     { worker, job, hdr = {{firstRow, rowCount, f32 string (12 B/px)}} }      answer to "Dump"
--     { worker, err = "..." }
--
-- v11
--   gmode (Job.gmode): path tracing for the denoiser. The worker keeps the running average of the
--   DEMODULATED light and sends 32-byte G records (light, demodulator, normal, depth) instead of
--   finished colours: result.fmt = "G". The main thread forwards them to the post Actors.
--   Role = "Probe": the Actor shoots rays from irradiance probes instead of rendering rows and
--   reports its slots with { probe = true, data = records }. Messages: "Probes" = records of others.
--
-- ENGINES (Job.engine)
--   "Classic"  v7/v8 behaviour: render a full pass, report, (path tracing: next pass adds a sample).
--   "Realtime" v9: the worker keeps cycling over its rows with the NEWEST camera.
--              While the camera moves (Cam.moving) it renders blocks of block x block pixels
--              (1, 2 or 4) and blends the new sample into the old picture (Cam.blend).
--              When the camera stops it restarts at full detail; path tracing then accumulates
--              samples up to maxSamples (or forever with `continuous`).

local RunService = game:GetService("RunService")

local actor = script:GetActor()
if not actor then
	return -- a template copy that is not inside an Actor: do nothing
end
local myActor: Actor = actor

local container = myActor.Parent :: Instance
local Core = require(myActor:WaitForChild("TraceCore") :: ModuleScript) :: any
local resultEvent = container:WaitForChild("Result") :: BindableEvent

local workerId = (myActor:GetAttribute("WorkerId") :: number?) or 0 -- 0-based
local workerCount = (myActor:GetAttribute("WorkerCount") :: number?) or 1
local role = (myActor:GetAttribute("Role") :: string?) or "Render"

Core.Seed(math.floor(os.clock() * 1e6) % 2147483647 + workerId * 7919)

----------------------------------------------------------------------------
-- STATE (private to this Actor; code in one Actor never runs at the same time
-- as other code of the same Actor, so no locks are needed)
----------------------------------------------------------------------------

local jobId = 0
local mode = "RayTracing"
local engine = "Classic"
local width = 0
local height = 0
local rows: { number } = {} -- the picture rows (0-based y) this worker owns
local pixels: buffer = buffer.create(0)
local accum: buffer = buffer.create(0)
local normals: buffer = buffer.create(0) -- v14: 4 B/px (int8 x, y, z, 255 = surface), only while the Bilateral denoiser is on
local nrmOn = false
local depths: buffer = buffer.create(0) -- v14.1: 4 B/px (f32 distance), only while the Bilateral denoiser uses depth
local depOn = false
local rowIndex = 1 -- index into `rows` of the row being rendered
local column = 0 -- next pixel in that row
local sentUpTo = 0 -- rows[1..sentUpTo] were already sent in this pass
local passes = 0 -- complete passes since the last restart
local running = false
local maxSamples = 1
local budget = 0.006 -- seconds per frame
local block = 1 -- realtime: block width in pixels right now
local blockH = 1 -- realtime: block height in pixels right now (half of `block` for the wide blocks 2x1 and 4x2)
local blend = 0.5 -- realtime: weight of a new sample while moving
local moving = false
local interlace = false -- v14.7: realtime, moving: each refresh traces only the rows of one field (renderMoveInterlace)
local fieldReady = false -- `pixels` holds a complete picture, so the rows that are skipped still show the last refresh
local field = 0 -- 0: trace the even rows (y % 2 == 0), 1: the odd rows; flips after every complete pass
local continuous = false
local passStart = os.clock()

local gmode = false
local bpp = 4 -- bytes per pixel in `pixels` (4 = RGBA, 32 = G record)
local lastCamPos = Vector3.zero
local probeCfg: any = nil
local probeCursor = 0
local probeTouched: { [number]: boolean } = {}
local probeLastSend = 0
local jobBounces = 0
local jobDistance = 0
local jobLook: any = nil
local jobDiagEnabled = false
local injectWorkerError = false

local function setupCore(cf: CFrame, fov: number, sun: Vector3, ignore: { Instance })
	lastCamPos = cf.Position
	Core.Setup({
		cf = cf,
		fov = fov,
		width = width,
		height = height,
		bounces = jobBounces,
		distance = jobDistance,
		sunDir = sun,
		ignore = ignore,
		look = jobLook,
	})
end

----------------------------------------------------------------------------
-- JOB: the main thread says "start from this camera"
----------------------------------------------------------------------------
local function onJob(job: any)
	jobId = job.id
	mode = job.mode
	engine = job.engine
	maxSamples = job.maxSamples
	budget = job.budgetMs / 1000
	blend = job.blend
	continuous = job.continuous
	moving = false
	interlace = false
	fieldReady = false -- new job: the pixels are empty, so the first pass traces every row
	field = 0
	block = 1
	blockH = 1
	jobBounces, jobDistance, jobLook = job.bounces, job.distance, job.look
	jobDiagEnabled = job.diagEnabled == true
	-- Diagnostic fault injection is ignored unless diagnostics are explicitly enabled.
	injectWorkerError = jobDiagEnabled and job.diagInjectWorkerError == true and workerId == 0
	Core.DiagEnable(job.diagEnabled == true)
	Core.DiagTake() -- begin each job with clean per-worker counters
	if job.diagSeed and job.diagSeed > 0 then
		Core.Seed((job.diagSeed + workerId) % 2147483647)
	elseif job.diagEnabled then
		Core.Seed(math.floor(os.clock() * 1e6) % 2147483647 + workerId * 7919)
	end

	Core.SetTerrainColors(job.terrain)
	-- the texture library is only in the first Job after it changed
	if job.textures then
		Core.SetTextures(job.textures)
	end
	-- v9: skybox (only when it changed) and particle clouds
	if job.sky ~= nil then
		Core.SetSky(job.sky)
	end
	Core.SetVolumes(job.volumes)
	if job.emitters ~= nil then
		Core.SetEmitters(job.emitters)
	end
	gmode = job.gmode == true and role == "Render"
	bpp = if gmode then 32 else 4
	if job.probe then
		local old = probeCfg
		Core.ProbeConfigure(job.probe.spacing, job.probe.nx, job.probe.ny, job.probe.nz)
		probeCfg = job.probe
		if not old or old.spacing ~= job.probe.spacing or old.nx ~= job.probe.nx or old.ny ~= job.probe.ny or old.nz ~= job.probe.nz then
			-- v14.4 FIX: the grid changed, so TraceCore made a new (maybe smaller) probe buffer. Slots touched on the old
			-- grid must not be read from it: ProbeRecord stopped with "buffer access out of bounds" and the worker failed.
			table.clear(probeTouched)
			probeCursor = 0
		end
	else
		probeCfg = nil
		table.clear(probeTouched)
	end

	if role == "Probe" then
		-- probe Actors own no rows
		rows = {}
		running = false
		setupCore(job.cf, job.fov, job.sunDir, job.ignore)
		return
	end

	local isPath = mode == "PathTracing"

	-- reset = false only happens for classic path tracing when a limit such as
	-- renderMaxSamples changed: keep the averages and carry on.
	if job.reset or not isPath then
		width, height = job.width, job.height
		rows = {}
		for y = 0, job.height - 1 do
			if (y // job.bandRows) % workerCount == workerId then
				table.insert(rows, y)
			end
		end
		local count = #rows * width
		if buffer.len(pixels) ~= count * bpp then
			pixels = buffer.create(count * bpp)
		end
		-- v14: normal buffer for the Bilateral denoiser (look.normals); gmode has its own normals in the G record
		nrmOn = job.look ~= nil and job.look.normals == true and not gmode
		local nrmBytes = if nrmOn then count * 4 else 0
		if buffer.len(normals) ~= nrmBytes then
			normals = buffer.create(nrmBytes)
		end
		-- v14.1: depth buffer (look.depth), same rules as the normals
		depOn = nrmOn and job.look.depth == true
		local depBytes = if depOn then count * 4 else 0
		if buffer.len(depths) ~= depBytes then
			depths = buffer.create(depBytes)
		end
		if isPath then
			if buffer.len(accum) ~= count * 16 then
				accum = buffer.create(count * 16)
			else
				buffer.fill(accum, 0, 0)
			end
		elseif buffer.len(accum) > 0 then
			accum = buffer.create(0)
		end
		rowIndex, column, sentUpTo, passes = 1, 0, 0, 0
		passStart = os.clock()
	end

	setupCore(job.cf, job.fov, job.sunDir, job.ignore)
	running = (not isPath) or passes < maxSamples
end

-- Realtime engine: the newest camera, sent every frame.
local function alignTo(b: number, bh: number)
	-- Blocks must start on a multiple of their size. Rows of one band are contiguous
	-- and the band starts at a multiple of 4, so stepping back inside the band is safe.
	if rowIndex <= #rows then
		rowIndex -= rows[rowIndex] % bh
	end
	column -= column % b
end

local function resetCounts()
	-- The old picture is out of date: it now counts as ONE sample.
	local count = buffer.len(accum) // 16
	for i = 0, count - 1 do
		local o = i * 16 + 12
		if buffer.readf32(accum, o) > 1 then
			buffer.writef32(accum, o, 1)
		end
	end
end

local function onCam(msg: any)
	if msg.job ~= jobId then
		return
	end
	budget = msg.budgetMs / 1000
	maxSamples = msg.maxSamples
	blend = msg.blend
	continuous = msg.continuous
	if msg.volumes then
		Core.SetVolumes(msg.volumes)
	end
	if msg.emitters then
		Core.SetEmitters(msg.emitters)
	end
	if role == "Probe" then
		setupCore(msg.cf, msg.fov, msg.sunDir, msg.ignore)
		return
	end
	local wasMoving = moving
	moving = msg.moving
	interlace = moving and msg.interlace == true and (engine == "Realtime")
	setupCore(msg.cf, msg.fov, msg.sunDir, msg.ignore)

	local isPath = mode == "PathTracing"
	if moving then
		local newBlock = math.max(1, math.min(4, math.floor(msg.block)))
		local newBlockH = math.max(1, math.min(newBlock, math.floor(msg.blockH or newBlock)))
		if newBlock ~= block or newBlockH ~= blockH then
			block = newBlock
			blockH = newBlockH
			alignTo(block, blockH)
		end
		if not wasMoving and isPath then
			resetCounts()
		end
		passes = 0
		running = true
	else
		block = 1
		blockH = 1
		if wasMoving then
			-- stopped: start a clean full-detail pass from the top
			rowIndex, column, sentUpTo, passes = 1, 0, 0, 0
			passStart = os.clock()
			running = true
		elseif not running and isPath and (continuous or passes < maxSamples) then
			running = true -- renderMaxSamples was raised
		end
	end
end

-- Still render: send the average colour (linear light, 3 floats) of every pixel of my rows.
local function onDump(msg: any)
	local bands: { { any } } = {}
	local total = #rows
	local i = 1
	while i <= total do
		local j = i
		while j < total and rows[j + 1] == rows[j] + 1 do
			j += 1
		end
		local n = j - i + 1
		local count = n * width
		local out = buffer.create(count * 12)
		for p = 0, count - 1 do
			local src = ((i - 1) * width + p) * 16
			buffer.writef32(out, p * 12, buffer.readf32(accum, src))
			buffer.writef32(out, p * 12 + 4, buffer.readf32(accum, src + 4))
			buffer.writef32(out, p * 12 + 8, buffer.readf32(accum, src + 8))
		end
		table.insert(bands, { rows[i], n, buffer.readstring(out, 0, count * 12) })
		i = j + 1
	end
	resultEvent:Fire({ worker = workerId, job = msg.job, hdr = bands })
end

local function onStop()
	running = false
	rows = {}
	pixels = buffer.create(0)
	accum = buffer.create(0)
	normals = buffer.create(0)
	nrmOn = false
	depths = buffer.create(0)
	depOn = false
end

----------------------------------------------------------------------------
-- Cut rows[first..last] into pieces of neighbouring picture rows and turn
-- each piece into a string for the main thread.
----------------------------------------------------------------------------
-- v14: one normal record (4 bytes) at pixel `index`: int8 x, y, z and 255 = "there is a surface" (0 = sky).
local function putNormal(index: number, n: Vector3)
	local o = index * 4
	if n.Magnitude > 0.5 then
		buffer.writei8(normals, o, math.clamp(math.floor(n.X * 127 + 0.5), -127, 127))
		buffer.writei8(normals, o + 1, math.clamp(math.floor(n.Y * 127 + 0.5), -127, 127))
		buffer.writei8(normals, o + 2, math.clamp(math.floor(n.Z * 127 + 0.5), -127, 127))
		buffer.writeu8(normals, o + 3, 255)
	else
		buffer.writeu32(normals, o, 0)
	end
end

-- v14.1: one depth value (f32) at pixel `index`; 0 = no surface
local function putDepth(index: number, d: number)
	buffer.writef32(depths, index * 4, d)
end

local function collect(first: number, last: number): { { any } }
	local bands: { { any } } = {}
	local i = first
	while i <= last do
		local j = i
		while j < last and rows[j + 1] == rows[j] + 1 do
			j += 1
		end
		local n = j - i + 1
		local nrmString: string? = nil
		if nrmOn then
			nrmString = buffer.readstring(normals, (i - 1) * width * 4, n * width * 4) -- v14: band[4]
		end
		local depString: string? = nil
		if depOn then
			depString = buffer.readstring(depths, (i - 1) * width * 4, n * width * 4) -- v14.1: band[5]
		end
		table.insert(bands, { rows[i], n, buffer.readstring(pixels, (i - 1) * width * bpp, n * width * bpp), nrmString, depString })
		i = j + 1
	end
	return bands
end

----------------------------------------------------------------------------
-- THE FRAME: render until the time budget is used up, then send what is ready
----------------------------------------------------------------------------
local probeFrame: () -> () -- forward declaration: defined in the PROBE ROLE section below

local function frame()
	if role == "Probe" then
		probeFrame()
		return
	end
	if injectWorkerError then
		injectWorkerError = false
		error("B15_INJECTED")
	end
	if not running then
		return
	end

	local total = #rows
	local isPath = mode == "PathTracing"
	local realtime = engine == "Realtime"

	-- More workers than bands: nothing to do for this one.
	if total == 0 then
		running = false
		resultEvent:Fire({ worker = workerId, job = jobId, bands = {}, passes = passes, done = true, passSeconds = 0 })
		return
	end

	local startClock = os.clock()
	local passEnded = false
	local counter = 0
	local b = block
	local lace = interlace and fieldReady
	local bh = if lace then 1 else blockH -- an interlaced pass works on single rows
	local every = if b == 1 then 8 else 2
	local fast = realtime and moving

	while true do
		local y = rows[rowIndex]
		if lace and column == 0 and (y + field) % 2 == 1 then
			-- the other field: this row keeps its pixels from the last refresh
			rowIndex += 1
			if rowIndex > total then
				passEnded = true
				break
			end
			continue
		end
		-- the rows of this block that I own (a block never crosses a band)
		local nRows = 1
		while nRows < bh and rows[rowIndex + nRows] == y + nRows do
			nRows += 1
		end
		local nCols = math.min(b, width - column)

		if isPath then
			local firstIndex = (rowIndex - 1) * width + column
			local sampleNumber = math.floor(buffer.readf32(accum, firstIndex * 16 + 12))
			local jx, jy = Core.PixelJitter(column, y, sampleNumber)
			local sx = column + jx * nCols
			local sy = y + jy * nRows
			local sample: Vector3
			local gd: Vector3, gn: Vector3, gdepth: number = Vector3.one, Vector3.zero, 0
			local pathNormal = Vector3.zero -- v14: surface normal of this sample (Bilateral denoiser)
			local pathDepth = 0 -- v14.1
			if gmode then
				sample = Core.PathSampleG(sx, sy, sampleNumber)
				gd, gn, gdepth = Core.GetG()
			else
				sample = Core.PathSample(sx, sy, sampleNumber)
				if nrmOn then
					pathNormal = Core.GetNormal()
					if depOn then
						pathDepth = Core.GetDepth()
					end
				end
			end
			for k = 0, nRows - 1 do
				local rowBase = (rowIndex - 1 + k) * width + column
				for i = 0, nCols - 1 do
					local index = rowBase + i
					local o = index * 16
					local n = buffer.readf32(accum, o + 12)
					local alpha: number
					local newN: number
					if fast then
						alpha = if n < 0.5 then 1 else blend
						newN = 1
					else
						alpha = 1 / (n + 1)
						if continuous and alpha < 0.08 then
							alpha = 0.08
						end
						newN = n + 1
					end
					local r = buffer.readf32(accum, o)
					local g = buffer.readf32(accum, o + 4)
					local bl = buffer.readf32(accum, o + 8)
					r += (sample.X - r) * alpha
					g += (sample.Y - g) * alpha
					bl += (sample.Z - bl) * alpha
					buffer.writef32(accum, o, r)
					buffer.writef32(accum, o + 4, g)
					buffer.writef32(accum, o + 8, bl)
					buffer.writef32(accum, o + 12, newN)
					if gmode then
						Core.WriteG(pixels, index, Vector3.new(r, g, bl), gd, gn, gdepth)
					else
						Core.WritePixel(pixels, index, Vector3.new(r, g, bl), column + i, y + k)
						if nrmOn then
							putNormal(index, pathNormal)
							if depOn then
								putDepth(index, pathDepth)
							end
						end
					end
				end
			end
		else
			local color: Vector3 = Core.TraceAt(column + nCols * 0.5, y + nRows * 0.5)
			local rtNormal = if nrmOn then Core.GetNormal() else Vector3.zero -- v14
			local rtDepth = if depOn then Core.GetDepth() else 0 -- v14.1
			for k = 0, nRows - 1 do
				local rowBase = (rowIndex - 1 + k) * width + column
				for i = 0, nCols - 1 do
					Core.WritePixel(pixels, rowBase + i, color, column + i, y + k)
					if nrmOn then
						putNormal(rowBase + i, rtNormal)
						if depOn then
							putDepth(rowBase + i, rtDepth)
						end
					end
				end
			end
		end

		column += nCols
		if column >= width then
			column = 0
			rowIndex += nRows
			if rowIndex > total then
				passEnded = true
				break
			end
		end

		counter += 1
		if counter % every == 0 and os.clock() - startClock >= budget then
			break
		end
	end

	-- Rows 1 .. completed are finished (the row at rowIndex may be half done).
	local completed = if passEnded then total else rowIndex - 1
	local bands = collect(sentUpTo + 1, completed)
	local done = false
	local passSeconds = 0

	if passEnded then
		local now = os.clock()
		passSeconds = now - passStart
		passStart = now
		passes += 1
		fieldReady = true -- every row has now been traced at least once
		field = 1 - field
		rowIndex, column, sentUpTo = 1, 0, 0
		if realtime then
			if not moving then
				if not isPath then
					running = false
					done = true
				elseif not continuous and passes >= maxSamples then
					running = false
					done = true
				end
			end
		elseif isPath then
			if passes >= maxSamples then
				running = false
				done = true
			end
		else
			running = false
			done = true
		end
	else
		sentUpTo = completed
	end

	if #bands > 0 or done or passEnded then
		local result = { worker = workerId, job = jobId, bands = bands, passes = passes, done = done, passSeconds = passSeconds, fmt = if gmode then "G" else nil }
		if jobDiagEnabled and passEnded then
			result.diag = Core.DiagTake()
			result.heapKB = collectgarbage("count")
		end
		resultEvent:Fire(result)
	end
end

----------------------------------------------------------------------------
-- PROBE ROLE: update irradiance probes round robin inside the time budget
----------------------------------------------------------------------------
local PROBE_SEND_INTERVAL = 0.25

function probeFrame()
	local cfg = probeCfg
	if not cfg or not jobLook then
		return
	end
	local nx, ny, nz = cfg.nx, cfg.ny, cfg.nz
	local slots = nx * ny * nz
	local sp = cfg.spacing
	local cx0 = math.floor(lastCamPos.X / sp) - nx // 2
	local cy0 = math.floor(lastCamPos.Y / sp) - ny // 2
	local cz0 = math.floor(lastCamPos.Z / sp) - nz // 2
	local started = os.clock()
	local visited = 0
	while visited < slots do
		visited += 1
		probeCursor = (probeCursor + 1) % slots
		local slot = probeCursor
		if slot % workerCount == workerId then
			local sx = slot % nx
			local sy = (slot // nx) % ny
			local sz = slot // (nx * ny)
			local cx = cx0 + (sx - cx0) % nx
			local cy = cy0 + (sy - cy0) % ny
			local cz = cz0 + (sz - cz0) % nz
			Core.ProbeUpdate(slot, cx, cy, cz, cfg.rays, cfg.hysteresis, cfg.rayLength)
			probeTouched[slot] = true
			if os.clock() - started >= cfg.budgetMs / 1000 then
				break
			end
		end
	end
	local now = os.clock()
	if now - probeLastSend >= PROBE_SEND_INTERVAL then
		probeLastSend = now
		local parts: { string } = {}
		for slot in probeTouched do
			table.insert(parts, Core.ProbeRecord(slot))
		end
		table.clear(probeTouched)
		if #parts > 0 then
			resultEvent:Fire({ worker = workerId, job = jobId, probe = true, data = table.concat(parts) })
		end
	end
end

-- Records of other probe Actors (all roles receive them).
local function onProbes(msg: any)
	Core.ProbeApply(msg.data)
end

-- An error must not repeat 60 times a second: report it once and stop.
local function guarded(fn: (any) -> ()): (any) -> ()
	return function(arg: any)
		local ok, err = xpcall(fn, debug.traceback, arg)
		if not ok then
			running = false
			local message = tostring(err)
			resultEvent:Fire({ worker = workerId, role = role, err = message, diagInjected = string.find(message, "B15_INJECTED", 1, true) ~= nil })
		end
	end
end

local safeFrame = guarded(frame)

----------------------------------------------------------------------------
-- START
----------------------------------------------------------------------------
myActor:BindToMessageParallel("Job", guarded(onJob))
myActor:BindToMessageParallel("Cam", guarded(onCam))
myActor:BindToMessageParallel("Dump", guarded(onDump))
myActor:BindToMessageParallel("Stop", guarded(onStop))
myActor:BindToMessageParallel("Probes", guarded(onProbes))
RunService.Heartbeat:ConnectParallel(function()
	safeFrame(nil)
end)

-- Tell the main thread that this worker is ready for jobs.
resultEvent:Fire({ worker = workerId, ready = true, role = role })
