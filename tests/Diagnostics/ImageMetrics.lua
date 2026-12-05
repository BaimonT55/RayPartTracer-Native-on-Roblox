--!strict
-- Offline frame metrics. The optional byte mask has one byte per pixel (0=exclude, 1=include).
-- Helpers allocate only their result mask; none are called from the render pixel loop.
local M = {}

local function luma(buf: buffer, offset: number): number
	return (0.2126 * buffer.readu8(buf, offset) + 0.7152 * buffer.readu8(buf, offset + 1) + 0.0722 * buffer.readu8(buf, offset + 2)) / 255
end

function M.MaskFromDifference(a: buffer, b: buffer, w: number, h: number, thresholdByte: number?, withinMask: buffer?): (buffer, number)
	local threshold = thresholdByte or 0
	local mask = buffer.create(w * h)
	local count = 0
	for pixel = 0, w * h - 1 do
		local offset = pixel * 4
		local changed = math.abs(buffer.readu8(a, offset) - buffer.readu8(b, offset)) > threshold
			or math.abs(buffer.readu8(a, offset + 1) - buffer.readu8(b, offset + 1)) > threshold
			or math.abs(buffer.readu8(a, offset + 2) - buffer.readu8(b, offset + 2)) > threshold
		if changed and (withinMask == nil or buffer.readu8(withinMask, pixel) ~= 0) then
			buffer.writeu8(mask, pixel, 1)
			count += 1
		end
	end
	return mask, count
end

function M.CountDarkened(darker: buffer, brighter: buffer, w: number, h: number, mask: buffer?, threshold: number): number
	local count = 0
	for pixel = 0, w * h - 1 do
		if (mask == nil or buffer.readu8(mask, pixel) ~= 0) and luma(brighter, pixel * 4) - luma(darker, pixel * 4) > threshold then
			count += 1
		end
	end
	return count
end

function M.MaskCount(mask: buffer, w: number, h: number): number
	local count = 0
	for i = 0, w * h - 1 do
		if buffer.readu8(mask, i) ~= 0 then count += 1 end
	end
	return count
end

function M.MeanLuma(buf: buffer, w: number, h: number, mask: buffer?): number?
	local sum, count = 0, 0
	for pixel = 0, w * h - 1 do
		if mask == nil or buffer.readu8(mask, pixel) ~= 0 then
			sum += luma(buf, pixel * 4)
			count += 1
		end
	end
	return if count > 0 then sum / count else nil
end

function M.LumaStdDev(buf: buffer, w: number, h: number, mask: buffer?): number?
	local mean = M.MeanLuma(buf, w, h, mask)
	if mean == nil then return nil end
	local sum, count = 0, 0
	for pixel = 0, w * h - 1 do
		if mask == nil or buffer.readu8(mask, pixel) ~= 0 then
			local delta = luma(buf, pixel * 4) - mean
			sum += delta * delta
			count += 1
		end
	end
	return math.sqrt(sum / count)
end

function M.BrightestPixel(buf: buffer, w: number, h: number, mask: buffer?): any
	local best, bx, by = -1, -1, -1
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local pixel = y * w + x
			if (mask == nil or buffer.readu8(mask, pixel) ~= 0) then
				local value = luma(buf, pixel * 4)
				if value > best then best, bx, by = value, x, y end
			end
		end
	end
	return if bx >= 0 then { x = bx, y = by, luma = best } else nil
end

function M.Compare(a: buffer, b: buffer, w: number, h: number, mask: buffer?): (number?, number?)
	local se, channels, pixels = 0, 0, 0
	for pixel = 0, w * h - 1 do
		if mask == nil or buffer.readu8(mask, pixel) ~= 0 then
			local offset = pixel * 4
			for channel = 0, 2 do
				local delta = (buffer.readu8(a, offset + channel) - buffer.readu8(b, offset + channel)) / 255
				se += delta * delta
				channels += 1
			end
			pixels += 1
		end
	end
	if pixels == 0 then return nil, nil end
	local rmse = math.sqrt(se / channels)
	return rmse, if rmse > 0 then -20 * math.log10(rmse) else math.huge
end

function M.Fireflies(buf: buffer, w: number, h: number, ratio: number, minLuma: number, mask: buffer?): number
	local count = 0
	for y = 1, h - 2 do
		for x = 1, w - 2 do
			local pixel = y * w + x
			local center = luma(buf, pixel * 4)
			if (mask == nil or buffer.readu8(mask, pixel) ~= 0) and center > minLuma then
				local sum = 0
				for dy = -1, 1 do
					for dx = -1, 1 do
						if dx ~= 0 or dy ~= 0 then sum += luma(buf, ((y + dy) * w + x + dx) * 4) end
					end
				end
				if center > (sum / 8) * ratio + 0.05 then count += 1 end
			end
		end
	end
	return count
end

function M.CountAboveLuma(buf: buffer, w: number, h: number, threshold: number, mask: buffer?): number
	local count = 0
	for pixel = 0, w * h - 1 do
		if (mask == nil or buffer.readu8(mask, pixel) ~= 0) and luma(buf, pixel * 4) > threshold then
			count += 1
		end
	end
	return count
end

return M
