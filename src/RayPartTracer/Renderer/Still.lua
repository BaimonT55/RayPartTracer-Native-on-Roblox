--!strict
-- RayPartTracer / Renderer / Still
-- Still render (RenderStill): freezes the camera, renders ONE picture, then denoise + bloom + colour grading.

local RT: any = require(script.Parent.State)
local Constants = require(script.Parent.Constants)
local Types = require(script.Parent.Parent.Types)
local TraceCore = require(script.Parent.Parent.TraceCore) :: any
local POST_SLICE_SECONDS = Constants.POST_SLICE_SECONDS
local STILL_TEXTURE_WAIT = Constants.STILL_TEXTURE_WAIT

----------------------------------------------------------------------------
-- STILL RENDER
----------------------------------------------------------------------------
-- RenderStill() freezes the camera and renders ONE picture:
--   start  -> wait for workers and textures, send a path tracing job (stillSamples samples)
--   render -> the workers add samples; the screen shows the tone-mapped preview
--   dump   -> the workers send the exact average colours (floats, linear light)
--   post   -> on this thread, in slices of POST_SLICE_SECONDS per frame: denoise, bloom,
--             tone map, colour grade, write to the image (a coroutine)
--   done   -> the picture stays until ExitStill()

----------------------------------------------------------------------------
-- NLM DENOISE (stillDenoiseMode = "NLM")
----------------------------------------------------------------------------
-- Non-local means for the finished still picture. For every pixel it looks at the pixels inside a search window
-- (radius stillNlmSearch) and compares the small PATCH around each of them (radius stillNlmPatch) with the patch
-- around the pixel itself. Pixels whose surroundings look alike get a big weight, so noise on a flat surface is
-- averaged away while an edge (whose patches do not match the other side) stays sharp.
--   * The patches are compared on the brightness only, squeezed with l / (1 + l) so bright and dark areas count
--     the same; the colour that is averaged is the full RGB of the picture (linear light).
--   * NOISE LEVEL sigma is measured from the picture itself (Immerkaer's estimate: a Laplacian-like mask over the
--     brightness, edges barely count), so stillNlmH means the same thing at 64 and at 4096 samples:
--         weight = exp(-max(meanSquaredPatchDifference - 2 * sigma^2, 0) / (h * sigma)^2)
--     The 2 * sigma^2 is what two patches of the same flat surface differ by from noise alone; taking it away is what
--     keeps edges sharp. h = 1 averages everything that differs by about the noise level.
--   * A pixel is skipped without comparing its patch when the centre pixels alone already differ so much that the
--     weight would be below exp(-9); the same stop is used while the patch is summed. Both are exact lower bounds,
--     so they only save time and never change the result.
--   * The pixel itself is counted with the biggest weight found among the others (1 when nothing matched), the usual
--     trick that stops the filter from erasing a lonely detail.
-- Cost per pixel is about (2 * search + 1)^2 * (2 * patch + 1)^2 reads: slow on purpose (it runs in the Still render
-- post step, in slices of POST_SLICE_SECONDS per frame). The default 3 / 1 is 441 reads per pixel.
local function nlmDenoise(st: any, cfg: Types.Config, src: buffer, out: buffer, exposure: number, tick: () -> ())
	local w: number, h: number = st.w, st.h
	local readf, writef = buffer.readf32, buffer.writef32
	local searchR = math.clamp(math.floor(cfg.stillNlmSearch + 0.5), 1, 8)
	local patchR = math.clamp(math.floor(cfg.stillNlmPatch + 0.5), 1, 3)
	local filterH = math.max(cfg.stillNlmH, 0.01)
	local strength = cfg.stillDenoise
	local side = patchR * 2 + 1
	local patchN = side * side
	local centreIndex = (patchN + 1) // 2

	-- Brightness copy with a border of patchR pixels (copied from the edge) so a patch never leaves the buffer.
	local pw, ph = w + 2 * patchR, h + 2 * patchR
	local lum = buffer.create(pw * ph * 4)
	for y = 0, ph - 1 do
		local sy = math.clamp(y - patchR, 0, h - 1)
		for x = 0, pw - 1 do
			local sx = math.clamp(x - patchR, 0, w - 1)
			local i = (sy * w + sx) * 12
			local l = (readf(src, i) * 0.2126 + readf(src, i + 4) * 0.7152 + readf(src, i + 8) * 0.0722) * exposure
			if l ~= l or l < 0 then
				l = 0
			elseif l > 1e6 then
				l = 1e6
			end
			writef(lum, (y * pw + x) * 4, l / (1 + l))
		end
		tick()
	end

	-- Noise level sigma (in the squeezed brightness). Floor 0.004 = about one 8-bit level, so a clean picture
	-- (many samples) cannot make the weights divide by zero.
	local sumAbs = 0
	for y = 1, h - 2 do
		local r0 = ((y - 1 + patchR) * pw + patchR) * 4
		local r1 = r0 + pw * 4
		local r2 = r1 + pw * 4
		for x = 1, w - 2 do
			local o = x * 4
			local v = readf(lum, r0 + o - 4) - 2 * readf(lum, r0 + o) + readf(lum, r0 + o + 4)
				- 2 * readf(lum, r1 + o - 4) + 4 * readf(lum, r1 + o) - 2 * readf(lum, r1 + o + 4)
				+ readf(lum, r2 + o - 4) - 2 * readf(lum, r2 + o) + readf(lum, r2 + o + 4)
			sumAbs += math.abs(v)
		end
		tick()
	end
	local sigma = 0.004
	if w > 2 and h > 2 then
		sigma = math.max(math.sqrt(math.pi / 2) / (6 * (w - 2) * (h - 2)) * sumAbs, 0.004)
	end
	local bias = 2 * sigma * sigma * patchN -- sum of squared differences of two noisy patches of one flat surface
	local scale = patchN * (filterH * sigma) ^ 2
	local k = 1 / scale
	local skipAbove = bias + 9 * scale -- a sum above this gives a weight below exp(-9)
	st.nlmSigma = sigma -- for the status text / diagnostics

	local centre: { number } = table.create(patchN, 0)
	for y = 0, h - 1 do
		local yFirst, yLast = math.max(y - searchR, 0), math.min(y + searchR, h - 1)
		for x = 0, w - 1 do
			-- the patch around this pixel (its top left corner is (x, y) in the bordered buffer)
			local n = 0
			for py = 0, side - 1 do
				local base = ((y + py) * pw + x) * 4
				for px = 0, side - 1 do
					n += 1
					centre[n] = readf(lum, base + px * 4)
				end
			end
			local centreLum = centre[centreIndex]

			local ci = (y * w + x) * 12
			local cr, cg, cb = readf(src, ci), readf(src, ci + 4), readf(src, ci + 8)
			local sr, sg, sb, sw = 0, 0, 0, 0
			local wmax = 0
			local xFirst, xLast = math.max(x - searchR, 0), math.min(x + searchR, w - 1)
			for cy = yFirst, yLast do
				for cx = xFirst, xLast do
					if cx ~= x or cy ~= y then
						local dl = readf(lum, ((cy + patchR) * pw + cx + patchR) * 4) - centreLum
						if dl * dl <= skipAbove then
							local acc = 0
							local m = 0
							for py = 0, side - 1 do
								local base = ((cy + py) * pw + cx) * 4
								for px = 0, side - 1 do
									m += 1
									local d = centre[m] - readf(lum, base + px * 4)
									acc += d * d
								end
								if acc > skipAbove then
									break
								end
							end
							if acc <= skipAbove then
								local excess = acc - bias
								if excess < 0 then
									excess = 0
								end
								local weight = math.exp(-excess * k)
								if weight > wmax then
									wmax = weight
								end
								local j = (cy * w + cx) * 12
								sr += readf(src, j) * weight
								sg += readf(src, j + 4) * weight
								sb += readf(src, j + 8) * weight
								sw += weight
							end
						end
					end
				end
			end
			if wmax <= 0 then
				wmax = 1
			end
			sr += cr * wmax
			sg += cg * wmax
			sb += cb * wmax
			sw += wmax
			local inv = 1 / sw
			writef(out, ci, cr + (sr * inv - cr) * strength)
			writef(out, ci + 4, cg + (sg * inv - cg) * strength)
			writef(out, ci + 8, cb + (sb * inv - cb) * strength)
		end
		st.postProgress = 0.4 * (y + 1) / h
		tick()
	end
end

function RT.runPost(st: any)
	local w: number, h: number = st.w, st.h
	local hdr: buffer = st.hdr
	local target = RT.image
	if not target then
		return
	end
	local cfg: Types.Config = st.cfg
	local look = st.look
	local exposure: number = look.exposure
	local readf, writef = buffer.readf32, buffer.writef32

	-- Give the main thread back to the game when the time slice of this frame is used up.
	local function tick()
		if os.clock() - st.sliceStart > POST_SLICE_SECONDS then
			coroutine.yield()
		end
	end

	-- 1. DENOISE: stillDenoiseMode "Edge" = edge-preserving 3x3 filter (neighbours that differ a lot in brightness
	--    count less); "NLM" = non-local means (nlmDenoise above), slower and much cleaner.
	local src = hdr
	local denoise = cfg.stillDenoise
	if denoise > 0 and cfg.stillDenoiseMode == "NLM" then
		local out = buffer.create(w * h * 12)
		nlmDenoise(st, cfg, src, out, exposure, tick)
		src = out
	elseif denoise > 0 then
		local out = buffer.create(w * h * 12)
		for y = 0, h - 1 do
			for x = 0, w - 1 do
				local i = (y * w + x) * 12
				local cr, cg, cb = readf(src, i), readf(src, i + 4), readf(src, i + 8)
				local cl = (cr * 0.2126 + cg * 0.7152 + cb * 0.0722) * exposure
				local sigma = 0.15 + cl * 0.35
				local sr, sg, sb, sw = cr, cg, cb, 1
				for dy = -1, 1 do
					local yy = y + dy
					if yy >= 0 and yy < h then
						for dx = -1, 1 do
							local xx = x + dx
							if (dx ~= 0 or dy ~= 0) and xx >= 0 and xx < w then
								local j = (yy * w + xx) * 12
								local nr, ng, nb = readf(src, j), readf(src, j + 4), readf(src, j + 8)
								local nl = (nr * 0.2126 + ng * 0.7152 + nb * 0.0722) * exposure
								local d = (nl - cl) / sigma
								local weight = 1 / (1 + d * d * d * d)
								sr += nr * weight
								sg += ng * weight
								sb += nb * weight
								sw += weight
							end
						end
					end
				end
				writef(out, i, cr + (sr / sw - cr) * denoise)
				writef(out, i + 4, cg + (sg / sw - cg) * denoise)
				writef(out, i + 8, cb + (sb / sw - cb) * denoise)
			end
			st.postProgress = 0.4 * (y + 1) / h
			tick()
		end
		src = out
	end

	-- 2. BLOOM: bright parts, shrunk 4x, blurred, added back.
	local bloomAmount = cfg.stillBloom
	local bloomLow: buffer? = nil
	local bw, bh = 0, 0
	if bloomAmount > 0 then
		local f = 4
		bw, bh = math.ceil(w / f), math.ceil(h / f)
		local low = buffer.create(bw * bh * 12)
		local threshold = cfg.stillBloomThreshold
		for by = 0, bh - 1 do
			for bx = 0, bw - 1 do
				local sr, sg, sb, count = 0, 0, 0, 0
				for dy = 0, f - 1 do
					local y = by * f + dy
					if y < h then
						for dx = 0, f - 1 do
							local x = bx * f + dx
							if x < w then
								local i = (y * w + x) * 12
								local r, g, b = readf(src, i) * exposure, readf(src, i + 4) * exposure, readf(src, i + 8) * exposure
								local l = r * 0.2126 + g * 0.7152 + b * 0.0722
								if l > threshold then
									local k = (l - threshold) / l
									sr += r * k
									sg += g * k
									sb += b * k
								end
								count += 1
							end
						end
					end
				end
				local o = (by * bw + bx) * 12
				writef(low, o, sr / count)
				writef(low, o + 4, sg / count)
				writef(low, o + 8, sb / count)
			end
			st.postProgress = 0.4 + 0.1 * (by + 1) / bh
			tick()
		end

		local tmp = buffer.create(bw * bh * 12)
		local function blur(from: buffer, to: buffer, horizontal: boolean)
			for y = 0, bh - 1 do
				for x = 0, bw - 1 do
					local sr, sg, sb, n = 0, 0, 0, 0
					for d = -3, 3 do
						local xx, yy = x, y
						if horizontal then
							xx = x + d
						else
							yy = y + d
						end
						if xx >= 0 and xx < bw and yy >= 0 and yy < bh then
							local i = (yy * bw + xx) * 12
							sr += readf(from, i)
							sg += readf(from, i + 4)
							sb += readf(from, i + 8)
							n += 1
						end
					end
					local o = (y * bw + x) * 12
					writef(to, o, sr / n)
					writef(to, o + 4, sg / n)
					writef(to, o + 8, sb / n)
				end
				tick()
			end
		end
		for _ = 1, 3 do
			blur(low, tmp, true)
			blur(tmp, low, false)
		end
		bloomLow = low
		st.postProgress = 0.6
	end

	-- 3. COLOUR: exposure, vignette, saturation, tone map, gamma, contrast. Written 4 rows at a time.
	local finishLook = table.clone(look)
	finishLook.exposure = 1
	local rowsPer = 4
	local y0 = 0
	while y0 < h do
		local n = math.min(rowsPer, h - y0)
		local data = buffer.create(w * n * 4)
		for k = 0, n - 1 do
			local y = y0 + k
			for x = 0, w - 1 do
				local i = (y * w + x) * 12
				local r, g, b = readf(src, i) * exposure, readf(src, i + 4) * exposure, readf(src, i + 8) * exposure
				local low = bloomLow
				if low then
					local fx = (x + 0.5) / 4 - 0.5
					local fy = (y + 0.5) / 4 - 0.5
					local xf, yf = math.floor(fx), math.floor(fy)
					local tx, ty = fx - xf, fy - yf
					local xa, xb = math.clamp(xf, 0, bw - 1), math.clamp(xf + 1, 0, bw - 1)
					local ya, yb = math.clamp(yf, 0, bh - 1), math.clamp(yf + 1, 0, bh - 1)
					local i00, i10 = (ya * bw + xa) * 12, (ya * bw + xb) * 12
					local i01, i11 = (yb * bw + xa) * 12, (yb * bw + xb) * 12
					local w00, w10, w01, w11 = (1 - tx) * (1 - ty), tx * (1 - ty), (1 - tx) * ty, tx * ty
					r += (readf(low, i00) * w00 + readf(low, i10) * w10 + readf(low, i01) * w01 + readf(low, i11) * w11) * bloomAmount
					g += (readf(low, i00 + 4) * w00 + readf(low, i10 + 4) * w10 + readf(low, i01 + 4) * w01 + readf(low, i11 + 4) * w11) * bloomAmount
					b += (readf(low, i00 + 8) * w00 + readf(low, i10 + 8) * w10 + readf(low, i01 + 8) * w01 + readf(low, i11 + 8) * w11) * bloomAmount
				end
				local rr, gg, bb = TraceCore.Finish(r, g, b, finishLook, TraceCore.Vignette(finishLook, x, y, w, h))
				buffer.writeu32(data, (k * w + x) * 4, rr + gg * 256 + bb * 65536 + 255 * 16777216)
			end
			tick()
		end
		target:WritePixelsBuffer(Vector2.new(0, y0), Vector2.new(w, n), data)
		y0 += n
		st.postProgress = 0.6 + 0.4 * y0 / h
	end
end

function RT.stillStep(cfg: Types.Config)
	local st = RT.still
	if not st then
		return
	end
	-- keep the camera frozen
	local camera = st.camera :: Camera
	camera.CameraType = Enum.CameraType.Scriptable
	camera.CFrame = st.cf

	local phase = st.phase

	if phase == "start" then
		local long = RT.effectiveSize(cfg, cfg.stillSize)
		local w, h = RT.pictureSize(long, st.viewport)
		if not RT.ensureView(w, h) then
			return -- the overlay could not be made; teardown already ended the still render
		end
		RT.driveTextures(cfg)
		RT.driveSky(cfg)
		RT.driveParticles(cfg, st.cf.Position)
		if not RT.ensureWorkers(math.floor(cfg.renderWorkers)) then
			RT.updateInfo(cfg, "Still")
			return
		end
		local waiting = (cfg.renderTextures and (RT.textureLoading or RT.textureDirty))
			or (cfg.renderSkybox and RT.skyLoading)
			or (cfg.renderParticles and not RT.particleScanned)
		if waiting and os.clock() - st.startedAt < STILL_TEXTURE_WAIT then
			RT.updateInfo(cfg, "Still")
			return
		end
		-- v14.5: choose and copy the characters BEFORE the job starts, so the workers leave them out of the trace
		-- (the real ones are drawn by the layers, see FrameLoop)
		if cfg.stillShowCharacter and cfg.RenderSettings.ForegroundLayer.Enabled and not RT.vrActive() then
			RT.fg.Freeze(true)
			RT.fg.Update(cfg, st.camera, RT.gui, RT.image, RT.imgW, RT.imgH, RT.buildIgnore(cfg, false))
		end
		local look, key = RT.buildLook(cfg, true)
		st.look, st.w, st.h = look, w, h
		RT.startJob(st.cf, st.fov, st.viewport, cfg, "PathTracing", true, {
			engine = "Classic",
			bounces = cfg.stillBounces,
			maxSamples = cfg.stillSamples,
			budgetMs = cfg.stillBudgetMs,
			look = look,
			lookKey = key,
			sun = RT.sunDirection(cfg),
			showCharacter = cfg.stillShowCharacter,
		})
		st.jobId = RT.jobId
		st.renderStart = os.clock()
		st.phase = "render"
	elseif phase == "render" then
		if not RT.workerFolder or RT.readyCount < #RT.actors then
			st.phase = "start" -- the workers were rebuilt: begin again
		elseif RT.doneCount >= #RT.actors or st.finishNow then
			st.samples = math.max(1, RT.minPasses())
			st.cfg = table.clone(cfg) -- the post-processing uses the settings of this moment
			st.hdr = buffer.create(st.w * st.h * 12)
			st.dumpCount = 0
			st.phase = "dump"
			for _, actor in RT.actors do
				actor:SendMessage("Dump", { job = RT.jobId })
			end
		end
	elseif phase == "dump" then
		if st.dumpCount >= #RT.actors then
			for _, actor in RT.actors do
				actor:SendMessage("Stop")
			end
			st.postProgress = 0
			st.sliceStart = os.clock()
			st.co = coroutine.create(function()
				RT.runPost(st)
			end)
			st.phase = "post"
		end
	elseif phase == "post" then
		st.sliceStart = os.clock()
		local ok, err = coroutine.resume(st.co)
		if not ok then
			warn("RayPartTracer: the final touch-up of the still failed, the preview stays on screen:\n" .. tostring(err))
		end
		if not ok or coroutine.status(st.co) == "dead" then
			st.hdr = nil
			st.co = nil
			st.elapsed = os.clock() - st.renderStart
			st.phase = "done"
		end
	end
	RT.updateInfo(cfg, "Still")
end

return RT
