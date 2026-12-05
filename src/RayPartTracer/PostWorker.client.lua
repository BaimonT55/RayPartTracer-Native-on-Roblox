--!strict
-- POSTWORKER v11.1 (one denoise / fog / upscale thread; SVGF-class denoiser)
-- ----------------------------------------------------
-- A template, like RenderWorker: a LocalScript with Enabled = false that the Renderer clones into
-- Actors (together with TraceCore). Several post Actors share the picture: Actor i owns a stripe of
-- rows [y0, y1) and also keeps a halo of extra rows so that its filters never need pixels of
-- another Actor.
--
-- WHAT ONE REFRESH DOES (a "cycle", cut into slices of `budget` seconds per frame)
--   1. TEMPORAL  reproject the previous frame (bilinear, 4 taps each checked for depth / normal),
--                blend the light, and track the first and second moment of the luminance (= a
--                per-pixel VARIANCE estimate). Fireflies are clipped against the history.
--   2. ATROUS    `iters` passes of a 3x3 edge-avoiding filter with taps 1, 2, 4... pixels apart.
--                Weights stop at depth planes, normals, and luminance jumps measured against the
--                VARIANCE (noisy pixels blur a lot, clean pixels stay sharp). New pixels (little
--                history) get a spatial variance estimate. The variance is filtered with the
--                colour (sum w^2 var / (sum w)^2). The result of pass 1 is written back into the
--                history (like SVGF) so noise does not build up over time.
--   3. FOG       (only when fog is marched) march the fog on a 4x4 coarse grid with sun shadows
--                and Neon glow.
--   4. RESOLVE   light * demodulator (= throughput * albedo) gives the colour again, then fog.
--   5. OUT       edge-aware upscale (when Upscale > 1), vignette, tone map.
--   6. SHARPEN   (Upscale > 1 only)
--
-- MESSAGES
--   main -> post : "Setup" { job, w, h, scale, iters, temporal, alphaMin, sharpen, far, fogSteps, look,
--                            budgetMs, emitters, ignore, sunDir, cf, fov }
--                  "Cam"   { job, cf, fov, sunDir, moving, budgetMs, emitters?, ignore? }
--                  "Bands" { job, bands = { { firstRow, rowCount, string of 32-byte G records } } }
--   post -> main : BindableEvent "Result": { post = true, ready = true, worker }
--                  { post = true, worker, job, row, rows, data = RGBA string of the stripe }
--                  { post = true, worker, err }

local RunService = game:GetService("RunService")

local actor = script:GetActor()
if not actor then
	return
end
local myActor: Actor = actor

local container = myActor.Parent :: Instance
local Core = require(myActor:WaitForChild("TraceCore") :: ModuleScript) :: any
local resultEvent = container:WaitForChild("Result") :: BindableEvent

local postId = (myActor:GetAttribute("PostId") :: number?) or 0
local postCount = (myActor:GetAttribute("PostCount") :: number?) or 1

----------------------------------------------------------------------------
-- STATE
----------------------------------------------------------------------------
local jobId = -1
local ready = false -- a Setup has arrived
local W, H, S = 1, 1, 1 -- render size and upscale factor
local y0, y1, e0, e1, nExt = 0, 0, 0, 0, 0 -- stripe [y0, y1), extended [e0, e1)
local iters = 3
local denoiseMode = "SVGF"
local effIters = 3 -- number of spatial passes actually run (SVGF: iters, Light: 1, Temporal: 0)
local temporalOn = true
local alphaMin = 0.1
local lumaSigma = 4 -- v13.8: width of the luminance edge-stop (smaller = sharper, keeps more detail and noise)
local depthStrict = 1 -- v13.8: multiplies the depth edge-stop (bigger = stricter, less blur across depth edges)
local sharpen = 0
local far = 2000
local fogSteps = 0
local look: any = nil
local budget = 0.006
local moving = false

-- latest camera from the main thread
local msgCF = CFrame.identity
local msgFov = 70
local msgSun = Vector3.yAxis

-- camera of the running cycle, and of the cycle before it
local curPos, curRight, curUp, curLook = Vector3.zero, Vector3.xAxis, Vector3.yAxis, Vector3.zAxis
local curTan, curAspect = 1, 1
local prevPos, prevRight, prevUp, prevLook = Vector3.zero, Vector3.xAxis, Vector3.yAxis, Vector3.zAxis
local prevTan, prevAspect = 1, 1
local prevHas = false

-- buffers (all cover the extended rows, in picture row order)
local cur = buffer.create(0) -- incoming G records, 32 B/px
local frz = buffer.create(0) -- copy of `cur` taken when a cycle starts
local dirB = buffer.create(0) -- camera ray direction, 3 f32
local gbNew = buffer.create(0) -- nx, ny, nz, depth (4 f32) of this cycle
local gbPrev = buffer.create(0) -- ... of the cycle before
local histNew = buffer.create(0) -- temporal light rgb, count, moment1, moment2 (8 f32 = 32 B)
local va = buffer.create(0) -- variance ping-pong, 1 f32
local vb = buffer.create(0)
local tapJ: { number } = table.create(9, 0) -- scratch: tap pixel index / geometry weight of the 3x3 taps
local tapW: { number } = table.create(9, 0)
local histPrev = buffer.create(0)
local fa = buffer.create(0) -- filter ping-pong, 3 f32
local fb = buffer.create(0)
local colB = buffer.create(0) -- final linear colour of rows y0-1 .. y1, 3 f32
local tmB = buffer.create(0) -- tone-mapped hi-res stripe, RGBA
local outB = buffer.create(0) -- after sharpen
local fogGrid = buffer.create(0) -- 4 f32 per cell: inscatter rgb + depth
local gw, gRow0, gRows = 0, 0, 0
local fogReset = true

local dataSeq = 0 -- counts arrivals of new bands
local doneSeq = 0
local stage = 0 -- 0 idle
local cursor = 0
local iter = 1
local frameNo = 0

----------------------------------------------------------------------------
-- HELPERS
----------------------------------------------------------------------------
local function pixelDir(px: number, py: number): Vector3
	local u = (px / W * 2 - 1) * curTan * curAspect
	local v = (1 - py / H * 2) * curTan
	return (curLook + curRight * u + curUp * v).Unit
end

local function lum(r: number, g: number, b: number): number
	return 0.2126 * r + 0.7152 * g + 0.0722 * b
end

local function fail(message: string)
	resultEvent:Fire({ post = true, worker = postId, err = message })
end

----------------------------------------------------------------------------
-- SETUP
----------------------------------------------------------------------------
local function onSetup(msg: any)
	jobId = msg.job
	W, H, S = msg.w, msg.h, msg.scale
	iters = msg.iters
	denoiseMode = msg.mode or "SVGF"
	effIters = if denoiseMode == "SVGF" then iters elseif denoiseMode == "Light" then 1 else 0
	temporalOn = msg.temporal
	alphaMin = msg.alphaMin
	lumaSigma = msg.lumaSigma or 4
	depthStrict = msg.depthStrict or 1
	sharpen = msg.sharpen
	far = msg.far
	fogSteps = msg.fogSteps
	look = msg.look
	budget = msg.budgetMs / 1000
	moving = false

	-- my stripe and halo
	y0 = (H * postId) // postCount
	y1 = (H * (postId + 1)) // postCount
	local halo = if denoiseMode == "SVGF" then math.floor(2 ^ iters + 0.5) else 2
	e0 = math.max(0, y0 - halo)
	e1 = math.min(H, y1 + halo)
	nExt = e1 - e0

	local px = nExt * W
	local function make(old: buffer, bytes: number): buffer
		if buffer.len(old) == bytes then
			buffer.fill(old, 0, 0)
			return old
		end
		return buffer.create(bytes)
	end
	cur = make(cur, px * 32)
	frz = make(frz, px * 32)
	dirB = make(dirB, px * 12)
	gbNew = make(gbNew, px * 16)
	gbPrev = make(gbPrev, px * 16)
	histNew = make(histNew, px * 32)
	histPrev = make(histPrev, px * 32)
	va = make(va, px * 4)
	vb = make(vb, px * 4)
	fa = make(fa, px * 12)
	fb = make(fb, px * 12)
	colB = make(colB, (y1 - y0 + 2) * W * 12)
	local outPx = (y1 - y0) * S * W * S
	tmB = make(tmB, outPx * 4)
	outB = make(outB, outPx * 4)

	gw = (W + 3) // 4
	gRow0 = math.max(0, (y0 - 4) // 4)
	local gRow1 = math.min((H + 3) // 4 - 1, (y1 + 4) // 4)
	gRows = math.max(0, gRow1 - gRow0 + 1)
	fogGrid = make(fogGrid, gw * gRows * 16)
	fogReset = true

	prevHas = false
	stage = 0
	dataSeq = 0
	doneSeq = 0
	frameNo = 0

	msgCF, msgFov, msgSun = msg.cf, msg.fov, msg.sunDir
	Core.SetEmitters(msg.emitters or {})
	Core.SetEnvironment(look, msgSun)
	Core.SetIgnore(msg.ignore or {})
	ready = true
end

local function onCam(msg: any)
	if msg.job ~= jobId or not ready then
		return
	end
	budget = msg.budgetMs / 1000
	moving = msg.moving
	msgCF, msgFov, msgSun = msg.cf, msg.fov, msg.sunDir
	if msg.emitters then
		Core.SetEmitters(msg.emitters)
	end
	if msg.ignore then
		Core.SetIgnore(msg.ignore)
	end
	Core.SetEnvironment(look, msgSun)
end

local function onBands(msg: any)
	if msg.job ~= jobId or not ready then
		return
	end
	local rowBytes = W * 32
	for _, band in msg.bands do
		local first: number, count: number = band[1], band[2]
		-- keep only the rows inside my extended range
		local from = math.max(first, e0)
		local to = math.min(first + count, e1)
		if to > from then
			local data = buffer.fromstring(band[3])
			buffer.copy(cur, (from - e0) * rowBytes, data, (from - first) * rowBytes, (to - from) * rowBytes)
		end
	end
	dataSeq += 1
end

----------------------------------------------------------------------------
-- STAGE 1: TEMPORAL (bilinear reprojection, moments, firefly clip)
----------------------------------------------------------------------------
local function stageTemporal(deadline: number): boolean
	local skyDepth = far * 0.99
	for ri = cursor, nExt - 1 do
		local py = e0 + ri
		for x = 0, W - 1 do
			local i = ri * W + x
			local o = i * 32
			local lr = buffer.readf32(frz, o)
			local lg = buffer.readf32(frz, o + 4)
			local lb = buffer.readf32(frz, o + 8)
			local nx = buffer.readi8(frz, o + 24) / 127
			local ny = buffer.readi8(frz, o + 25) / 127
			local nz = buffer.readi8(frz, o + 26) / 127
			local depth = buffer.readf32(frz, o + 28)
			local dir = pixelDir(x + 0.5, py + 0.5)

			buffer.writef32(dirB, i * 12, dir.X)
			buffer.writef32(dirB, i * 12 + 4, dir.Y)
			buffer.writef32(dirB, i * 12 + 8, dir.Z)
			local g = i * 16
			buffer.writef32(gbNew, g, nx)
			buffer.writef32(gbNew, g + 4, ny)
			buffer.writef32(gbNew, g + 8, nz)
			buffer.writef32(gbNew, g + 12, depth)

			local hasN = nx ~= 0 or ny ~= 0 or nz ~= 0
			local count = 1
			local l = lum(lr, lg, lb)
			local rr, rg, rb = lr, lg, lb
			local m1, m2 = l, l * l
			if temporalOn and prevHas then
				local isSky = depth >= skyDepth
				local d: Vector3 = if isSky then dir else curPos + dir * depth - prevPos
				local zc = d:Dot(prevLook)
				if zc > 0.01 then
					local pu = d:Dot(prevRight) / (zc * prevTan * prevAspect)
					local pv = d:Dot(prevUp) / (zc * prevTan)
					local gx = (pu * 0.5 + 0.5) * W - 0.5
					local gy = (0.5 - pv * 0.5) * H - 0.5
					local bx, by = math.floor(gx), math.floor(gy)
					local tx, ty = gx - bx, gy - by
					local expect = if isSky then 0 else d.Magnitude
					local sr, sg, sb, sc, sm1, sm2, sw = 0, 0, 0, 0, 0, 0, 0
					for dy = 0, 1 do
						local qy = by + dy
						if qy >= e0 and qy < e1 then
							for dx = 0, 1 do
								local qx = bx + dx
								if qx >= 0 and qx < W then
									local j = (qy - e0) * W + qx
									local pg = j * 16
									local pd = buffer.readf32(gbPrev, pg + 12)
									local accept: boolean
									if isSky then
										accept = pd >= skyDepth
									else
										accept = math.abs(pd - expect) < 0.06 * expect + 0.05
										if accept and hasN then
											local dot = nx * buffer.readf32(gbPrev, pg) + ny * buffer.readf32(gbPrev, pg + 4) + nz * buffer.readf32(gbPrev, pg + 8)
											accept = dot > 0.8
										end
									end
									if accept then
										local w = (if dx == 1 then tx else 1 - tx) * (if dy == 1 then ty else 1 - ty)
										local ph = j * 32
										sr += buffer.readf32(histPrev, ph) * w
										sg += buffer.readf32(histPrev, ph + 4) * w
										sb += buffer.readf32(histPrev, ph + 8) * w
										sc += buffer.readf32(histPrev, ph + 12) * w
										sm1 += buffer.readf32(histPrev, ph + 16) * w
										sm2 += buffer.readf32(histPrev, ph + 20) * w
										sw += w
									end
								end
							end
						end
					end
					if sw > 0.2 then
						local inv = 1 / sw
						local hr, hg, hb, hc, hm1, hm2 = sr * inv, sg * inv, sb * inv, sc * inv, sm1 * inv, sm2 * inv
						-- firefly clip: a sample far above what the history allows is scaled down
						if hc >= 4 then
							local sigma = math.sqrt(math.max(hm2 - hm1 * hm1, 0))
							local limit = hm1 + 4 * sigma + 0.1 * hm1 + 0.05
							if l > limit then
								local s = limit / l
								lr, lg, lb = lr * s, lg * s, lb * s
								l = limit
							end
						end
						count = math.min(hc + 1, 64)
						local a = math.max(1 / count, alphaMin)
						rr = hr + (lr - hr) * a
						rg = hg + (lg - hg) * a
						rb = hb + (lb - hb) * a
						m1 = hm1 + (l - hm1) * a
						m2 = hm2 + (l * l - hm2) * a
					end
				end
			end
			local h = i * 32
			buffer.writef32(histNew, h, rr)
			buffer.writef32(histNew, h + 4, rg)
			buffer.writef32(histNew, h + 8, rb)
			buffer.writef32(histNew, h + 12, count)
			buffer.writef32(histNew, h + 16, m1)
			buffer.writef32(histNew, h + 20, m2)
			buffer.writef32(fa, i * 12, rr)
			buffer.writef32(fa, i * 12 + 4, rg)
			buffer.writef32(fa, i * 12 + 8, rb)
		end
		if os.clock() > deadline then
			cursor = ri + 1
			return false
		end
	end
	return true
end

----------------------------------------------------------------------------
-- STAGE 2: VARIANCE-GUIDED A-TROUS FILTER (one pass per call sequence; `iter` says which)
----------------------------------------------------------------------------
local stageFilterLight: (number) -> boolean

local function stageFilter(deadline: number): boolean
	local step = 2 ^ (iter - 1)
	local src = if iter % 2 == 1 then fa else fb
	local dst = if iter % 2 == 1 then fb else fa
	local vsrc = if iter % 2 == 1 then va else vb
	local vdst = if iter % 2 == 1 then vb else va
	local first = iter == 1
	for ri = cursor, nExt - 1 do
		for x = 0, W - 1 do
			local i = ri * W + x
			local o = i * 12
			local cr = buffer.readf32(src, o)
			local cg = buffer.readf32(src, o + 4)
			local cb = buffer.readf32(src, o + 8)
			local cl = lum(cr, cg, cb)
			local g = i * 16
			local pnx = buffer.readf32(gbNew, g)
			local pny = buffer.readf32(gbNew, g + 4)
			local pnz = buffer.readf32(gbNew, g + 8)
			local pdepth = buffer.readf32(gbNew, g + 12)
			local hasN = pnx ~= 0 or pny ~= 0 or pnz ~= 0
			local depthTol = depthStrict / (0.02 * pdepth + 0.03)
			local pdx = buffer.readf32(dirB, i * 12)
			local pdy = buffer.readf32(dirB, i * 12 + 4)
			local pdz = buffer.readf32(dirB, i * 12 + 8)
			local nd = pnx * pdx + pny * pdy + pnz * pdz

			-- pass A: geometry weights of the 9 taps (depth plane, normal, kernel)
			local k = 0
			local geoSum, geoL, geoL2 = 0, 0, 0
			for dy = -1, 1 do
				local qy = ri + dy * step
				local ky = 2 - math.abs(dy)
				for dx = -1, 1 do
					k += 1
					local qx = x + dx * step
					local w = 0
					local j = 0
					if qy >= 0 and qy < nExt and qx >= 0 and qx < W then
						j = qy * W + qx
						local qg = j * 16
						local qnx = buffer.readf32(gbNew, qg)
						local qny = buffer.readf32(gbNew, qg + 4)
						local qnz = buffer.readf32(gbNew, qg + 8)
						local qdepth = buffer.readf32(gbNew, qg + 12)
						local qHasN = qnx ~= 0 or qny ~= 0 or qnz ~= 0
						if qHasN == hasN then
							if hasN then
								local denom = pnx * buffer.readf32(dirB, j * 12) + pny * buffer.readf32(dirB, j * 12 + 4) + pnz * buffer.readf32(dirB, j * 12 + 8)
								local dot = pnx * qnx + pny * qny + pnz * qnz
								if math.abs(denom) >= 0.02 and dot > 0 then
									local expected = pdepth * nd / denom
									local d2 = dot * dot
									local d4 = d2 * d2
									local d8 = d4 * d4
									w = math.exp(-math.abs(qdepth - expected) * depthTol) * d8 * d8
								end
							else
								w = math.exp(-math.abs(qdepth - pdepth) * depthTol)
							end
						end
						w *= (2 - math.abs(dx)) * ky * 0.0625
					end
					tapJ[k] = j
					tapW[k] = w
					if w > 0 then
						local qo = j * 12
						local ql = lum(buffer.readf32(src, qo), buffer.readf32(src, qo + 4), buffer.readf32(src, qo + 8))
						geoSum += w
						geoL += ql * w
						geoL2 += ql * ql * w
					end
				end
			end

			-- variance of this pixel: temporal when there is history, else spatial (first pass only)
			local varP: number
			local hcount = buffer.readf32(histNew, i * 32 + 12)
			if first then
				if hcount >= 4 then
					local m1 = buffer.readf32(histNew, i * 32 + 16)
					varP = math.max(buffer.readf32(histNew, i * 32 + 20) - m1 * m1, 0)
				elseif geoSum > 1e-6 then
					local mean = geoL / geoSum
					varP = math.max(geoL2 / geoSum - mean * mean, 0)
				else
					varP = 0
				end
			else
				varP = buffer.readf32(vsrc, i * 4)
			end
			local invDen = 1 / (lumaSigma * math.sqrt(varP) + 0.03 * (cl + 0.05))

			-- pass B: weights with the luminance term, colour and variance sums
			local sr, sg, sb, sw, sv = 0, 0, 0, 0, 0
			for kk = 1, 9 do
				local w = tapW[kk]
				if w > 0 then
					local j = tapJ[kk]
					local qo = j * 12
					local qr = buffer.readf32(src, qo)
					local qgc = buffer.readf32(src, qo + 4)
					local qb = buffer.readf32(src, qo + 8)
					w *= math.exp(-math.abs(cl - lum(qr, qgc, qb)) * invDen)
					local qv: number
					if first then
						if buffer.readf32(histNew, j * 32 + 12) >= 4 then
							local qm1 = buffer.readf32(histNew, j * 32 + 16)
							qv = math.max(buffer.readf32(histNew, j * 32 + 20) - qm1 * qm1, 0)
						else
							qv = varP
						end
					else
						qv = buffer.readf32(vsrc, j * 4)
					end
					sr += qr * w
					sg += qgc * w
					sb += qb * w
					sw += w
					sv += qv * w * w
				end
			end
			local orr, org, orb, ov = cr, cg, cb, varP
			if sw > 1e-6 then
				orr, org, orb, ov = sr / sw, sg / sw, sb / sw, sv / (sw * sw)
			end
			buffer.writef32(dst, o, orr)
			buffer.writef32(dst, o + 4, org)
			buffer.writef32(dst, o + 8, orb)
			buffer.writef32(vdst, i * 4, ov)
			if first and temporalOn then
				-- the lightly filtered result becomes the history (less noise carried forward)
				local h = i * 32
				buffer.writef32(histNew, h, orr)
				buffer.writef32(histNew, h + 4, org)
				buffer.writef32(histNew, h + 8, orb)
			end
		end
		if os.clock() > deadline then
			cursor = ri + 1
			return false
		end
	end
	return true
end

----------------------------------------------------------------------------
-- STAGE 2 (mode "Light"): ONE cross-shaped filter pass, no variance
----------------------------------------------------------------------------
local CROSS_DX = { 0, -1, 1, 0, 0 }
local CROSS_DY = { 0, 0, 0, -1, 1 }
local CROSS_W = { 0.4, 0.15, 0.15, 0.15, 0.15 }

stageFilterLight = function(deadline: number): boolean
	for ri = cursor, nExt - 1 do
		for x = 0, W - 1 do
			local i = ri * W + x
			local o = i * 12
			local cr = buffer.readf32(fa, o)
			local cg = buffer.readf32(fa, o + 4)
			local cb = buffer.readf32(fa, o + 8)
			local cl = lum(cr, cg, cb)
			local g = i * 16
			local pnx = buffer.readf32(gbNew, g)
			local pny = buffer.readf32(gbNew, g + 4)
			local pnz = buffer.readf32(gbNew, g + 8)
			local pdepth = buffer.readf32(gbNew, g + 12)
			local hasN = pnx ~= 0 or pny ~= 0 or pnz ~= 0
			local count = buffer.readf32(histNew, i * 32 + 12)
			local invTol = 1 / ((cl + 0.1) * (0.35 + 2 / math.sqrt(count)))
			local depthTol = depthStrict / (0.02 * pdepth + 0.03)
			local nd = pnx * buffer.readf32(dirB, i * 12) + pny * buffer.readf32(dirB, i * 12 + 4) + pnz * buffer.readf32(dirB, i * 12 + 8)
			local sr, sg, sb, sw = 0, 0, 0, 0
			for k = 1, 5 do
				local qx = x + CROSS_DX[k]
				local qy = ri + CROSS_DY[k]
				if qx >= 0 and qx < W and qy >= 0 and qy < nExt then
					local j = qy * W + qx
					local qg = j * 16
					local qnx = buffer.readf32(gbNew, qg)
					local qny = buffer.readf32(gbNew, qg + 4)
					local qnz = buffer.readf32(gbNew, qg + 8)
					local qdepth = buffer.readf32(gbNew, qg + 12)
					local qHasN = qnx ~= 0 or qny ~= 0 or qnz ~= 0
					local w = 0
					if qHasN == hasN then
						if hasN then
							local denom = pnx * buffer.readf32(dirB, j * 12) + pny * buffer.readf32(dirB, j * 12 + 4) + pnz * buffer.readf32(dirB, j * 12 + 8)
							local dot = pnx * qnx + pny * qny + pnz * qnz
							if math.abs(denom) >= 0.02 and dot > 0 then
								local d2 = dot * dot
								local d4 = d2 * d2
								local d8 = d4 * d4
								w = math.exp(-math.abs(qdepth - pdepth * nd / denom) * depthTol) * d8 * d8
							end
						else
							w = math.exp(-math.abs(qdepth - pdepth) * depthTol)
						end
					end
					if w > 0 then
						local qo = j * 12
						local qr = buffer.readf32(fa, qo)
						local qgc = buffer.readf32(fa, qo + 4)
						local qb = buffer.readf32(fa, qo + 8)
						w *= CROSS_W[k] * math.exp(-math.abs(cl - lum(qr, qgc, qb)) * invTol)
						sr += qr * w
						sg += qgc * w
						sb += qb * w
						sw += w
					end
				end
			end
			local orr, org, orb = cr, cg, cb
			if sw > 1e-6 then
				orr, org, orb = sr / sw, sg / sw, sb / sw
			end
			buffer.writef32(fb, o, orr)
			buffer.writef32(fb, o + 4, org)
			buffer.writef32(fb, o + 8, orb)
			if temporalOn then
				local h = i * 32
				buffer.writef32(histNew, h, orr)
				buffer.writef32(histNew, h + 4, org)
				buffer.writef32(histNew, h + 8, orb)
			end
		end
		if os.clock() > deadline then
			cursor = ri + 1
			return false
		end
	end
	return true
end

----------------------------------------------------------------------------
-- STAGE 3: MARCHED FOG ON A COARSE GRID
----------------------------------------------------------------------------
local function stageFog(deadline: number): boolean
	if not (look.fog and fogSteps > 0) or gRows == 0 then
		return true
	end
	local alpha = if fogReset then 1 elseif moving then 0.5 else 0.15
	for gyi = cursor, gRows - 1 do
		local gy = gRow0 + gyi
		local py = math.min(H - 1, gy * 4 + 2)
		local rowInExt = math.clamp(py, e0, e1 - 1)
		for gx = 0, gw - 1 do
			local px = math.min(W - 1, gx * 4 + 2)
			local depth = buffer.readf32(gbNew, ((rowInExt - e0) * W + px) * 16 + 12)
			local tmax = math.min(depth, look.fogMax)
			local dir = pixelDir(px + 0.5, py + 0.5)
			local u = (frameNo * 0.6180339887 + gx * 0.7548776662 + gy * 0.5698402910) % 1
			local ins: Vector3 = Core.FogMarch(curPos, dir, tmax, fogSteps, u)
			local o = (gyi * gw + gx) * 16
			buffer.writef32(fogGrid, o, buffer.readf32(fogGrid, o) + (ins.X - buffer.readf32(fogGrid, o)) * alpha)
			buffer.writef32(fogGrid, o + 4, buffer.readf32(fogGrid, o + 4) + (ins.Y - buffer.readf32(fogGrid, o + 4)) * alpha)
			buffer.writef32(fogGrid, o + 8, buffer.readf32(fogGrid, o + 8) + (ins.Z - buffer.readf32(fogGrid, o + 8)) * alpha)
			buffer.writef32(fogGrid, o + 12, tmax)
		end
		if os.clock() > deadline then
			cursor = gyi + 1
			return false
		end
	end
	fogReset = false
	return true
end

-- depth-aware bilinear lookup of the marched fog light for pixel (x, y)
local function fogLight(x: number, y: number, pixelDepth: number): Vector3
	local fx = (x + 0.5) / 4 - 0.5
	local fy = (y + 0.5) / 4 - 0.5
	local gx0, gy0 = math.floor(fx), math.floor(fy)
	local tx, ty = fx - gx0, fy - gy0
	local tp = math.min(pixelDepth, look.fogMax)
	local tolInv = 1 / (0.1 * tp + 0.5)
	local r, g, b, wsum = 0, 0, 0, 0
	for dy = 0, 1 do
		local cy = math.clamp(gy0 + dy, gRow0, gRow0 + gRows - 1) - gRow0
		for dx = 0, 1 do
			local cx = math.clamp(gx0 + dx, 0, gw - 1)
			local o = (cy * gw + cx) * 16
			local w = (if dx == 1 then tx else 1 - tx) * (if dy == 1 then ty else 1 - ty)
			w = w * math.exp(-math.abs(buffer.readf32(fogGrid, o + 12) - tp) * tolInv) + 1e-4
			r += buffer.readf32(fogGrid, o) * w
			g += buffer.readf32(fogGrid, o + 4) * w
			b += buffer.readf32(fogGrid, o + 8) * w
			wsum += w
		end
	end
	return Vector3.new(r / wsum, g / wsum, b / wsum)
end

----------------------------------------------------------------------------
-- STAGE 4: RESOLVE (light * demodulator, fog) for rows y0-1 .. y1
----------------------------------------------------------------------------
local function stageResolve(deadline: number): boolean
	local first = math.max(0, y0 - 1)
	local last = math.min(H, y1 + 1) -- exclusive
	local result = if effIters % 2 == 1 then fb else fa
	local fogOn = look.fog
	local marched = fogOn and fogSteps > 0 and gRows > 0
	for py = first + cursor, last - 1 do
		local ri = py - e0
		for x = 0, W - 1 do
			local i = ri * W + x
			local o = i * 12
			local f = i * 32
			local r = buffer.readf32(result, o) * buffer.readf32(frz, f + 12)
			local g = buffer.readf32(result, o + 4) * buffer.readf32(frz, f + 16)
			local b = buffer.readf32(result, o + 8) * buffer.readf32(frz, f + 20)
			if fogOn then
				local depth = buffer.readf32(gbNew, i * 16 + 12)
				local dir = Vector3.new(buffer.readf32(dirB, i * 12), buffer.readf32(dirB, i * 12 + 4), buffer.readf32(dirB, i * 12 + 8))
				if marched then
					local t = Core.FogTransmittance(curPos, dir, depth)
					local ins: Vector3 = fogLight(x, py, depth)
					r = r * t + ins.X
					g = g * t + ins.Y
					b = b * t + ins.Z
				else
					local c: Vector3 = Core.FogApply(Vector3.new(r, g, b), curPos, dir, depth)
					r, g, b = c.X, c.Y, c.Z
				end
			end
			local c = ((py - first) * W + x) * 12
			buffer.writef32(colB, c, r)
			buffer.writef32(colB, c + 4, g)
			buffer.writef32(colB, c + 8, b)
		end
		if os.clock() > deadline then
			cursor = py - first + 1
			return false
		end
	end
	return true
end

----------------------------------------------------------------------------
-- STAGE 5: OUTPUT (edge-aware upscale, vignette, tone map)
----------------------------------------------------------------------------
local function stageOut(deadline: number): boolean
	local first = math.max(0, y0 - 1) -- first row stored in colB
	local lastRow = math.min(H, y1 + 1) - 1
	local wOut, hOut = W * S, H * S
	local rowBase = y0 * S
	local rows = (y1 - y0) * S
	local look_ = look
	for yy = cursor, rows - 1 do
		local Y = rowBase + yy
		for X = 0, wOut - 1 do
			local r, g, b = 0.0, 0.0, 0.0
			if S == 1 then
				local c = ((Y - first) * W + X) * 12
				r = buffer.readf32(colB, c)
				g = buffer.readf32(colB, c + 4)
				b = buffer.readf32(colB, c + 8)
			else
				local fx = (X + 0.5) / S - 0.5
				local fy = (Y + 0.5) / S - 0.5
				local ix, iy = math.floor(fx), math.floor(fy)
				local tx, ty = fx - ix, fy - iy
				-- the tap nearest to the output pixel is the reference for the edge weights
				local nearX = math.clamp(if tx >= 0.5 then ix + 1 else ix, 0, W - 1)
				local nearY = math.clamp(if ty >= 0.5 then iy + 1 else iy, first, lastRow)
				local ni = (nearY - e0) * W + nearX
				local nDepth = buffer.readf32(gbNew, ni * 16 + 12)
				local nnx = buffer.readf32(gbNew, ni * 16)
				local nny = buffer.readf32(gbNew, ni * 16 + 4)
				local nnz = buffer.readf32(gbNew, ni * 16 + 8)
				local nHas = nnx ~= 0 or nny ~= 0 or nnz ~= 0
				local depthInv = 1 / (0.03 * nDepth + 0.05)
				local sr, sg, sb, sw = 0, 0, 0, 0
				for dy = 0, 1 do
					local qy = math.clamp(iy + dy, first, lastRow)
					for dx = 0, 1 do
						local qx = math.clamp(ix + dx, 0, W - 1)
						local qi = (qy - e0) * W + qx
						local w = (if dx == 1 then tx else 1 - tx) * (if dy == 1 then ty else 1 - ty)
						local qg = qi * 16
						local qnx = buffer.readf32(gbNew, qg)
						local qny = buffer.readf32(gbNew, qg + 4)
						local qnz = buffer.readf32(gbNew, qg + 8)
						local qHas = qnx ~= 0 or qny ~= 0 or qnz ~= 0
						if qHas ~= nHas then
							w *= 0.001
						else
							w *= math.exp(-math.abs(buffer.readf32(gbNew, qg + 12) - nDepth) * depthInv)
							if nHas then
								local dot = math.max(0, nnx * qnx + nny * qny + nnz * qnz)
								local d2 = dot * dot
								w *= d2 * d2
							end
						end
						w += 1e-5
						local c = ((qy - first) * W + qx) * 12
						sr += buffer.readf32(colB, c) * w
						sg += buffer.readf32(colB, c + 4) * w
						sb += buffer.readf32(colB, c + 8) * w
						sw += w
					end
				end
				r, g, b = sr / sw, sg / sw, sb / sw
			end
			local br, bg, bb = Core.Finish(r, g, b, look_, Core.Vignette(look_, X, Y, wOut, hOut))
			buffer.writeu32(tmB, (yy * wOut + X) * 4, br + bg * 256 + bb * 65536 + 255 * 16777216)
		end
		if os.clock() > deadline then
			cursor = yy + 1
			return false
		end
	end
	return true
end

----------------------------------------------------------------------------
-- STAGE 6: SHARPEN (only when upscaled)
----------------------------------------------------------------------------
local function stageSharpen(deadline: number): boolean
	local wOut = W * S
	local rows = (y1 - y0) * S
	local amount = sharpen
	for yy = cursor, rows - 1 do
		local up = math.max(0, yy - 1)
		local down = math.min(rows - 1, yy + 1)
		for X = 0, wOut - 1 do
			local left = math.max(0, X - 1)
			local right = math.min(wOut - 1, X + 1)
			local c = buffer.readu32(tmB, (yy * wOut + X) * 4)
			local a = buffer.readu32(tmB, (up * wOut + X) * 4)
			local b = buffer.readu32(tmB, (down * wOut + X) * 4)
			local l = buffer.readu32(tmB, (yy * wOut + left) * 4)
			local r = buffer.readu32(tmB, (yy * wOut + right) * 4)
			local out = 255 * 16777216
			for shift = 0, 2 do
				local div = 256 ^ shift
				local cv = (c // div) % 256
				local avg = (((a // div) % 256) + ((b // div) % 256) + ((l // div) % 256) + ((r // div) % 256)) * 0.25
				local v = math.clamp(math.floor(cv + (cv - avg) * amount * 1.5 + 0.5), 0, 255)
				out += v * div
			end
			buffer.writeu32(outB, (yy * wOut + X) * 4, out)
		end
		if os.clock() > deadline then
			cursor = yy + 1
			return false
		end
	end
	return true
end

----------------------------------------------------------------------------
-- THE FRAME
----------------------------------------------------------------------------
local function finishCycle()
	local rows = (y1 - y0) * S
	local source = if sharpen > 0 and S > 1 then outB else tmB
	resultEvent:Fire({
		post = true,
		worker = postId,
		job = jobId,
		row = y0 * S,
		rows = rows,
		data = buffer.readstring(source, 0, rows * W * S * 4),
	})
	-- this cycle becomes the history of the next one
	gbNew, gbPrev = gbPrev, gbNew
	histNew, histPrev = histPrev, histNew
	prevPos, prevRight, prevUp, prevLook = curPos, curRight, curUp, curLook
	prevTan, prevAspect = curTan, curAspect
	prevHas = true
	stage = 0
end

local function frame()
	if not ready or look == nil then
		return
	end
	if stage == 0 then
		if dataSeq == doneSeq then
			return
		end
		doneSeq = dataSeq
		buffer.copy(frz, 0, cur, 0, buffer.len(cur))
		curPos, curRight, curUp, curLook = msgCF.Position, msgCF.RightVector, msgCF.UpVector, msgCF.LookVector
		curTan = math.tan(math.rad(msgFov) / 2)
		curAspect = W / H
		frameNo += 1
		stage, cursor, iter = 1, 0, 1
	end

	local deadline = os.clock() + budget
	while stage ~= 0 do
		if stage == 1 then
			if not stageTemporal(deadline) then
				return
			end
			if effIters == 0 then
				stage, cursor = 3, 0
			else
				stage, cursor, iter = 2, 0, 1
			end
		elseif stage == 2 then
			local finished = if denoiseMode == "Light" then stageFilterLight(deadline) else stageFilter(deadline)
			if not finished then
				return
			end
			if iter < effIters then
				iter += 1
				cursor = 0
			else
				stage, cursor = 3, 0
			end
		elseif stage == 3 then
			if not stageFog(deadline) then
				return
			end
			stage, cursor = 4, 0
		elseif stage == 4 then
			if not stageResolve(deadline) then
				return
			end
			stage, cursor = 5, 0
		elseif stage == 5 then
			if not stageOut(deadline) then
				return
			end
			if sharpen > 0 and S > 1 then
				stage, cursor = 6, 0
			else
				finishCycle()
			end
		elseif stage == 6 then
			if not stageSharpen(deadline) then
				return
			end
			finishCycle()
		end
	end
end

local function guarded(fn: (any) -> ()): (any) -> ()
	return function(arg: any)
		local ok, err = xpcall(fn, debug.traceback, arg)
		if not ok then
			ready = false
			stage = 0
			fail(tostring(err))
		end
	end
end

local safeFrame = guarded(frame)

myActor:BindToMessageParallel("Setup", guarded(onSetup))
myActor:BindToMessageParallel("Cam", guarded(onCam))
myActor:BindToMessageParallel("Bands", guarded(onBands))
RunService.Heartbeat:ConnectParallel(function()
	safeFrame(nil)
end)

resultEvent:Fire({ post = true, worker = postId, ready = true })
