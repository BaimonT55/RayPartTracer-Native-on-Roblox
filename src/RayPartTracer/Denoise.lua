--!strict
-- DENOISE (v14): a small, optional 3x3 filter for the finished pixel buffer.
-- --------------------------------------------------------------------------
-- Pure maths on `buffer`s: no gui, no Config, no workspace. The Renderer owns one State while
-- RenderSettings.Denoise.Enabled is true and throws it away (nil) the moment it is false, so a disabled
-- denoiser costs nothing: the bands of the workers go straight to the picture as before.
--
-- TWO ENGINES (RenderSettings.Denoise.EngineMode, switchable at any time)
--   "SpatialBlur"  3x3 box blur. Cheapest. Blurs everything, edges included.
--   "Bilateral"    3x3 blur where every neighbour gets a weight from the SURFACE NORMAL:
--                      weight = max(0, dot(centreNormal, neighbourNormal)) ^ NormalPower
--                  Pixels on the same surface (same normal) are averaged, so a noisy soft shadow on a
--                  floor is smoothed, but a neighbour on another face (a wall, an object edge) gets a weight
--                  near 0, so the edge stays sharp. Sky / no-surface pixels only mix with each other.
--                  Needs a normal buffer from the workers (4 bytes per pixel: int8 x, y, z, and 255 = valid).
--                  v14.1: with DepthSigma > 0 the weight is also multiplied by
--                      exp(-(|depth1 - depth2| / max(depth1, 0.01) / DepthSigma)^2)
--                  so two parallel surfaces at different distances that share a normal (the old weak spot)
--                  are no longer blurred into each other. Needs a depth buffer too (4 bytes per pixel, f32);
--                  rows that arrive without depth are filtered with the normal weight only.
--
-- SPEED-UPS (the early-outs)
--   1. UNCHANGED ROWS  Store() compares an arriving band with the pixels already held. A row whose pixels
--                      (and normals) did not change is not marked dirty; Run() only recomputes a row when
--                      it or one of its two neighbour rows is dirty. A finished still picture that is
--                      drawn again costs one comparison pass and no filtering.
--   2. FLAT AREAS      If all 9 pixels of a 3x3 area are equal (or differ by at most SkipThreshold levels)
--                      the blur could not change anything: the centre pixel is copied, no sums, no weights.
--   3. MISSING ROWS    A row whose neighbour rows have not arrived yet (the workers deliver bands of 4 rows
--                      in any order) is copied raw and filtered as soon as the neighbour is there.
--
-- Pixel format: RGBA8, 4 bytes per pixel, rows top to bottom (the same as EditableImage:WritePixelsBuffer).

local Denoise = {}

export type Settings = {
	Enabled: boolean,
	EngineMode: string,
	Strength: number,
	NormalPower: number,
	DepthSigma: number?, -- v14.1: nil or 0 = depth is not used
	SkipThreshold: number,
}

export type Stats = {
	rowsFiltered: number, -- rows that were recomputed
	rowsSkipped: number, -- rows skipped because nothing around them changed
	rowsRaw: number, -- rows copied raw (neighbour rows missing)
	pixelsFlat: number, -- pixels skipped by the flat-area early-out
	pixelsBlurred: number, -- pixels that were really filtered
}

export type State = {
	w: number,
	h: number,
	job: number, -- the render job the rows belong to (the Renderer resets the state when it changes)
	src: buffer, -- raw pixels as the workers sent them
	nrm: buffer, -- normals, 4 bytes per pixel
	dep: buffer, -- v14.1: depth, f32 per pixel (0 = no surface)
	out: buffer, -- filtered pixels (what goes to the picture)
	haveRow: { boolean }, -- [y + 1]: the row has been stored
	haveNrm: { boolean }, -- [y + 1]: the row has a normal buffer
	haveDep: { boolean }, -- [y + 1]: the row has a depth buffer (v14.1)
	dirty: { boolean }, -- [y + 1]: the row changed since it was last filtered
	rowState: { number }, -- [y + 1]: 0 = nothing, 1 = raw copy, 2 = filtered
	key: string, -- the settings the rows were filtered with
	stats: Stats,
}

local function newStats(): Stats
	return { rowsFiltered = 0, rowsSkipped = 0, rowsRaw = 0, pixelsFlat = 0, pixelsBlurred = 0 }
end

function Denoise.NewState(w: number, h: number): State
	local haveRow: { boolean } = table.create(h, false)
	local haveNrm: { boolean } = table.create(h, false)
	local haveDep: { boolean } = table.create(h, false)
	local dirty: { boolean } = table.create(h, false)
	local rowState: { number } = table.create(h, 0)
	return {
		w = w,
		h = h,
		job = -1,
		src = buffer.create(w * h * 4),
		nrm = buffer.create(w * h * 4),
		dep = buffer.create(w * h * 4),
		out = buffer.create(w * h * 4),
		haveRow = haveRow,
		haveNrm = haveNrm,
		haveDep = haveDep,
		dirty = dirty,
		rowState = rowState,
		key = "",
		stats = newStats(),
	}
end

-- A new picture starts (camera moved, settings changed): forget which rows are valid. The buffers stay.
function Denoise.Reset(state: State)
	for y = 1, state.h do
		state.haveRow[y] = false
		state.haveNrm[y] = false
		state.haveDep[y] = false
		state.dirty[y] = false
		state.rowState[y] = 0
	end
end

-- Fill the state from a picture that already exists (used when the denoiser is switched on while a picture
-- is on screen). No normals: Bilateral waits for the workers to send them.
function Denoise.Seed(state: State, pixels: buffer)
	local bytes = state.w * state.h * 4
	if buffer.len(pixels) ~= bytes then
		return
	end
	buffer.copy(state.src, 0, pixels, 0, bytes)
	for y = 1, state.h do
		state.haveRow[y] = true
		state.haveNrm[y] = false
		state.haveDep[y] = false
		state.dirty[y] = true
		state.rowState[y] = 0
	end
end

-- Store `rows` rows starting at picture row y0. `pixels` = rows * w * 4 bytes, `normals` the same or nil.
-- Marks the rows that really changed as dirty (early-out 1).
function Denoise.Store(state: State, y0: number, rows: number, pixels: buffer, normals: buffer?, depth: buffer?)
	local w = state.w
	local rowBytes = w * 4
	if y0 < 0 or rows <= 0 or y0 + rows > state.h or buffer.len(pixels) ~= rows * rowBytes then
		return
	end
	local src, nrm = state.src, state.nrm
	local hasNormals = normals ~= nil and buffer.len(normals :: buffer) == rows * rowBytes
	local hasDepth = hasNormals and depth ~= nil and buffer.len(depth :: buffer) == rows * rowBytes
	local dep = state.dep
	for r = 0, rows - 1 do
		local y = y0 + r
		local srcOffset = y * rowBytes
		local inOffset = r * rowBytes
		local changed = not state.haveRow[y + 1]
		if hasNormals and not state.haveNrm[y + 1] then
			changed = true
		end
		if hasDepth and not state.haveDep[y + 1] then
			changed = true
		end
		if not changed then
			-- compare the arriving row with the stored one, stop at the first difference
			for x = 0, w - 1 do
				local o = x * 4
				if buffer.readu32(src, srcOffset + o) ~= buffer.readu32(pixels, inOffset + o) then
					changed = true
					break
				end
				if hasNormals and buffer.readu32(nrm, srcOffset + o) ~= buffer.readu32(normals :: buffer, inOffset + o) then
					changed = true
					break
				end
				if hasDepth and buffer.readu32(dep, srcOffset + o) ~= buffer.readu32(depth :: buffer, inOffset + o) then
					changed = true
					break
				end
			end
		end
		if changed then
			buffer.copy(src, srcOffset, pixels, inOffset, rowBytes)
			if hasNormals then
				buffer.copy(nrm, srcOffset, normals :: buffer, inOffset, rowBytes)
			end
			if hasDepth then
				buffer.copy(dep, srcOffset, depth :: buffer, inOffset, rowBytes)
			end
			state.dirty[y + 1] = true
		end
		state.haveRow[y + 1] = true
		state.haveNrm[y + 1] = hasNormals
		state.haveDep[y + 1] = hasDepth
	end
end

-- Rows that hold stored pixels, as { firstRow, count } runs (used to put the raw picture back when the
-- denoiser is switched off).
function Denoise.RawRuns(state: State): { { number } }
	local runs: { { number } } = {}
	local y = 0
	while y < state.h do
		if state.haveRow[y + 1] then
			local first = y
			while y < state.h and state.haveRow[y + 1] do
				y += 1
			end
			table.insert(runs, { first, y - first })
		else
			y += 1
		end
	end
	return runs
end

-- A copy of `rows` rows of a buffer starting at row y0 (the size WritePixelsBuffer wants).
function Denoise.Slice(source: buffer, w: number, y0: number, rows: number): buffer
	local bytes = rows * w * 4
	local copy = buffer.create(bytes)
	buffer.copy(copy, 0, source, y0 * w * 4, bytes)
	return copy
end

local function settingsKey(s: Settings): string
	return ("%s|%.3f|%.3f|%d|%.3f"):format(s.EngineMode, s.Strength, s.NormalPower, s.SkipThreshold, s.DepthSigma or 0)
end

-- Filter rows [y0, y1) (clamped to the picture). The Renderer calls it with the band that just arrived plus
-- one row on each side. Returns the rows to write to the picture as runs { { firstRow, count }, ... } taken
-- from state.out (only rows that hold data; a row that never arrived is not written, so it can not blank the picture).
-- When the settings changed since the last call, the whole picture is redone.
function Denoise.Run(state: State, s: Settings, y0: number, y1: number): { { number } }
	local w, h = state.w, state.h
	local key = settingsKey(s)
	if key ~= state.key then
		state.key = key
		for y = 1, h do
			state.rowState[y] = 0
			state.dirty[y] = state.haveRow[y]
		end
		y0, y1 = 0, h
	end
	y0 = math.max(0, y0)
	y1 = math.min(h, y1)
	local runs: { { number } } = {}
	if y1 <= y0 then
		return runs
	end

	local bilateral = s.EngineMode == "Bilateral"
	local strength = math.clamp(s.Strength, 0, 1)
	local power = math.max(1, s.NormalPower)
	local threshold = math.max(0, math.floor(s.SkipThreshold))
	local src, nrm, out = state.src, state.nrm, state.out
	local dep, haveDep = state.dep, state.haveDep
	local depthSigma = if bilateral then math.max(0, s.DepthSigma or 0) else 0
	local invSigma2 = if depthSigma > 0 then 1 / (depthSigma * depthSigma) else 0
	local haveRow, haveNrm, dirty, rowState = state.haveRow, state.haveNrm, state.dirty, state.rowState
	local stats = state.stats
	local rowBytes = w * 4

	for y = y0, y1 - 1 do
		local ya = if y > 0 then y - 1 else 0
		local yb = if y < h - 1 then y + 1 else h - 1
		local base = y * rowBytes

		-- all rows the 3x3 area touches must be there (and carry normals for Bilateral)
		local ready = haveRow[ya + 1] and haveRow[y + 1] and haveRow[yb + 1]
		if ready and bilateral then
			ready = haveNrm[ya + 1] and haveNrm[y + 1] and haveNrm[yb + 1]
		end

		if not ready then
			if haveRow[y + 1] then
				buffer.copy(out, base, src, base, rowBytes) -- early-out 3: show it raw for now
				rowState[y + 1] = 1
				stats.rowsRaw += 1
			end
		elseif rowState[y + 1] == 2 and not (dirty[ya + 1] or dirty[y + 1] or dirty[yb + 1]) then
			stats.rowsSkipped += 1 -- early-out 1: nothing around this row changed, `out` is still right
		else
			stats.rowsFiltered += 1
			local rowOffsets = { ya * rowBytes, base, yb * rowBytes }
			-- v14.1: depth is used only when all three rows carry it
			local depthOn = depthSigma > 0 and haveDep[ya + 1] and haveDep[y + 1] and haveDep[yb + 1]
			local flatCount, blurCount = 0, 0
			for x = 0, w - 1 do
				local xl = if x > 0 then x - 1 else 0
				local xr = if x < w - 1 then x + 1 else x
				local x0, x1, x2 = xl * 4, x * 4, xr * 4 -- column offsets (no table per pixel)
				local centre = buffer.readu32(src, base + x * 4)
				local cr = bit32.band(centre, 255)
				local cg = bit32.band(bit32.rshift(centre, 8), 255)
				local cb = bit32.band(bit32.rshift(centre, 16), 255)

				-- early-out 2: is the whole 3x3 area flat (equal, or within the threshold)?
				local flat = true
				for ri = 1, 3 do
					local ro = rowOffsets[ri]
					for ci = 1, 3 do
						local v = buffer.readu32(src, ro + (if ci == 1 then x0 elseif ci == 2 then x1 else x2))
						if v ~= centre then
							if threshold == 0 then
								flat = false
								break
							end
							local dr = math.abs(bit32.band(v, 255) - cr)
							local dg = math.abs(bit32.band(bit32.rshift(v, 8), 255) - cg)
							local db = math.abs(bit32.band(bit32.rshift(v, 16), 255) - cb)
							if dr > threshold or dg > threshold or db > threshold then
								flat = false
								break
							end
						end
					end
					if not flat then
						break
					end
				end

				if flat or strength <= 0 then
					buffer.writeu32(out, base + x * 4, centre)
					flatCount += 1
				else
					-- centre normal (Bilateral)
					local cnx, cny, cnz, cvalid = 0, 0, 0, 0
					local cdepth = 0
					if bilateral then
						local no = base + x * 4
						cnx = buffer.readi8(nrm, no) / 127
						cny = buffer.readi8(nrm, no + 1) / 127
						cnz = buffer.readi8(nrm, no + 2) / 127
						cvalid = buffer.readu8(nrm, no + 3)
						if depthOn then
							cdepth = buffer.readf32(dep, no)
						end
					end
					local sr, sg, sb, sw = 0, 0, 0, 0
					for ri = 1, 3 do
						local ro = rowOffsets[ri]
						for ci = 1, 3 do
							local o = ro + (if ci == 1 then x0 elseif ci == 2 then x1 else x2)
							local weight = 1
							if bilateral and not (ri == 2 and ci == 2) then
								local valid = buffer.readu8(nrm, o + 3)
								if valid == 0 or cvalid == 0 then
									-- sky / emitter pixels only mix with their own kind
									weight = if valid == cvalid then 1 else 0
								else
									local d = cnx * (buffer.readi8(nrm, o) / 127)
										+ cny * (buffer.readi8(nrm, o + 1) / 127)
										+ cnz * (buffer.readi8(nrm, o + 2) / 127)
									if d >= 0.999 then
										weight = 1
									elseif d <= 0 then
										weight = 0
									else
										weight = d ^ power
									end
									if depthOn and weight > 0 then
										local rel = math.abs(buffer.readf32(dep, o) - cdepth) / math.max(cdepth, 0.01)
										weight *= math.exp(-rel * rel * invSigma2)
									end
								end
							end
							if weight > 0 then
								local v = buffer.readu32(src, o)
								sr += bit32.band(v, 255) * weight
								sg += bit32.band(bit32.rshift(v, 8), 255) * weight
								sb += bit32.band(bit32.rshift(v, 16), 255) * weight
								sw += weight
							end
						end
					end
					-- the centre always counts with weight 1, so sw >= 1
					local r = cr + (sr / sw - cr) * strength
					local g = cg + (sg / sw - cg) * strength
					local b = cb + (sb / sw - cb) * strength
					local ri8 = math.clamp(math.floor(r + 0.5), 0, 255)
					local gi8 = math.clamp(math.floor(g + 0.5), 0, 255)
					local bi8 = math.clamp(math.floor(b + 0.5), 0, 255)
					buffer.writeu32(out, base + x * 4, ri8 + gi8 * 256 + bi8 * 65536 + 255 * 16777216)
					blurCount += 1
				end
			end
			stats.pixelsFlat += flatCount
			stats.pixelsBlurred += blurCount
			rowState[y + 1] = 2
		end
	end

	-- the rows of this range are now up to date
	local y = y0
	while y < y1 do
		dirty[y + 1] = false
		if haveRow[y + 1] then
			local first = y
			while y < y1 and haveRow[y + 1] do
				dirty[y + 1] = false
				y += 1
			end
			table.insert(runs, { first, y - first })
		else
			y += 1
		end
	end
	return runs
end

return Denoise
