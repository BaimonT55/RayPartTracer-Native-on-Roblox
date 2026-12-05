--!strict
-- RayPartTracer / Renderer / Textures
-- Decal / Texture / SurfaceAppearance library (main thread): reads the images, shrinks them, and builds the library the workers use.

local RT: any = require(script.Parent.State)
local Constants = require(script.Parent.Constants)
local Workspace = game:GetService("Workspace")
local AssetService = game:GetService("AssetService")
local Types = require(script.Parent.Parent.Types)
local TEXTURE_MAX_IMAGES = Constants.TEXTURE_MAX_IMAGES
local PBR_EXTRA_IMAGES = Constants.PBR_EXTRA_IMAGES
local TEXTURE_SLICE_SECONDS = Constants.TEXTURE_SLICE_SECONDS
local TEXTURE_QUIET_SECONDS = Constants.TEXTURE_QUIET_SECONDS
local TEXTURE_MIN_INTERVAL = Constants.TEXTURE_MIN_INTERVAL
local TEXTURE_MAX_INTERVAL = Constants.TEXTURE_MAX_INTERVAL
local TEXTURE_FAST_INTERVAL = Constants.TEXTURE_FAST_INTERVAL

-- State that only this part uses (the other parts do not touch it).
local textureBuiltSize = 0 -- renderTextureSize the cache and library were built for
local textureBuiltPbrKey = "" -- v13.8: PBR on/off + tile size the library was built for
local textureBuildId = 0 -- a build whose id is old throws its result away
local textureWarnedFailures = 0
local textureWatch: { RBXScriptConnection } = {}
local textureLibSignature = "" -- fingerprint of the library the workers have
local textureBuildSeconds = 0 -- how long the last build took (0 = it had to download images, so it says nothing)
local textureFreshLoads = 0 -- number of images that were really downloaded so far

----------------------------------------------------------------------------
-- TEXTURES (v8, main thread). Section 7.18 of the documentation.
----------------------------------------------------------------------------

local function toLinear(color: Color3): Vector3
	return Vector3.new(color.R ^ 2.2, color.G ^ 2.2, color.B ^ 2.2)
end

-- Read a property without ever throwing (a property can be missing or restricted).
function RT.readProperty(instance: Instance, name: string): any
	local ok, value = pcall(function()
		return (instance :: any)[name]
	end)
	if ok then
		return value
	end
	return nil
end

-- "rbxassetid://123", "http://www.roblox.com/asset/?id=123" or any other uri.
function RT.contentFor(uri: string): Content
	local id = tonumber(string.match(uri, "^rbxassetid://(%d+)")) or tonumber(string.match(uri, "[?&]id=(%d+)"))
	if id then
		return Content.fromAssetId(id)
	end
	return Content.fromUri(uri)
end

-- Read one image and shrink it (box filter) so that its longer side is at most
-- `cap` pixels. Returns { w, h, data (RGBA bytes as a string), avg (average colour,
-- linear, weighted by alpha) } or false when the image cannot be read. Cached.
-- Yields (the asset has to be downloaded), so call it only from a spawned thread.
function RT.loadImage(uri: string, cap: number): any
	local cached = RT.textureImageCache[uri]
	if cached ~= nil then
		return cached
	end

	textureFreshLoads += 1 -- v13.1
	local ok, result = pcall(function()
		local source = AssetService:CreateEditableImageAsync(RT.contentFor(uri))
		local size = source.Size
		local sw, sh = math.floor(size.X), math.floor(size.Y)
		local pixels = source:ReadPixelsBuffer(Vector2.zero, size)
		source:Destroy()

		local factor = math.max(1, math.ceil(math.max(sw, sh) / cap))
		local dw = math.max(1, math.ceil(sw / factor))
		local dh = math.max(1, math.ceil(sh / factor))
		local out = buffer.create(dw * dh * 4)
		local sumR, sumG, sumB, sumA = 0, 0, 0, 0
		local clock = os.clock()

		for dy = 0, dh - 1 do
			local y0 = dy * factor
			local y1 = math.min(y0 + factor, sh) - 1
			for dx = 0, dw - 1 do
				local x0 = dx * factor
				local x1 = math.min(x0 + factor, sw) - 1
				local r, g, b, a, n = 0, 0, 0, 0, 0
				for y = y0, y1 do
					local rowStart = y * sw
					for x = x0, x1 do
						local o = (rowStart + x) * 4
						r += buffer.readu8(pixels, o)
						g += buffer.readu8(pixels, o + 1)
						b += buffer.readu8(pixels, o + 2)
						a += buffer.readu8(pixels, o + 3)
						n += 1
					end
				end
				r, g, b, a = r / n, g / n, b / n, a / n
				local o2 = (dy * dw + dx) * 4
				buffer.writeu8(out, o2, math.floor(r + 0.5))
				buffer.writeu8(out, o2 + 1, math.floor(g + 0.5))
				buffer.writeu8(out, o2 + 2, math.floor(b + 0.5))
				buffer.writeu8(out, o2 + 3, math.floor(a + 0.5))
				local weight = a / 255
				sumR += (r / 255) ^ 2.2 * weight
				sumG += (g / 255) ^ 2.2 * weight
				sumB += (b / 255) ^ 2.2 * weight
				sumA += weight
			end
			if os.clock() - clock > TEXTURE_SLICE_SECONDS then
				task.wait()
				clock = os.clock()
			end
		end

		local avg = if sumA > 0.0001 then Vector3.new(sumR, sumG, sumB) / sumA else Vector3.new(0.5, 0.5, 0.5)
		return { w = dw, h = dh, data = buffer.readstring(out, 0, dw * dh * 4), avg = avg }
	end)

	if ok then
		RT.textureImageCache[uri] = result
		return result
	end
	RT.textureImageCache[uri] = false
	table.insert(RT.textureFailLog, uri .. "  ->  " .. tostring(result))
	return false
end

-- v13.1: a small stable number for an instance (used by the library fingerprint).
function RT.textureIdOf(instance: Instance): number
	local id = RT.textureInstanceIds[instance]
	if not id then
		RT.textureInstanceCounter += 1
		id = RT.textureInstanceCounter
		RT.textureInstanceIds[instance] = id
	end
	return id
end

-- Scan Workspace and build the library. Runs in its own thread (it yields).
-- Returns the library and the statistics; it does not touch the module state
-- except the image cache.
function RT.buildTextureLibrary(cap: number, pbr: { on: boolean, tile: number }): (any, any, string)
	if cap ~= textureBuiltSize then
		table.clear(RT.textureImageCache)
		textureBuiltSize = cap
	end
	table.clear(RT.textureFailLog)

	local images: { any } = {} -- the library's image list
	local imageUris: { string } = {} -- v13.1: the uri of every image in `images` (for the fingerprint)
	local imageIndex: { [string]: number } = {} -- uri -> index in `images`
	local parts: { any } = {}
	local byPart: { [Instance]: any } = {}
	local seen: { [string]: any } = {} -- uri -> loaded image or false, counted once
	local ok, failed, skipped = 0, 0, 0

	local function resolve(uri: string): any
		local known = seen[uri]
		if known == nil then
			known = RT.loadImage(uri, cap)
			seen[uri] = known
			if known then
				ok += 1
			else
				failed += 1
			end
		end
		return known
	end

	-- Decal images need their pixels in the library; mesh textures only an average.
	local function libraryIndex(uri: string, data: any): number?
		local index = imageIndex[uri]
		if index then
			return index
		end
		if #images >= TEXTURE_MAX_IMAGES + (if pbr.on then PBR_EXTRA_IMAGES else 0) then
			skipped += 1
			return nil
		end
		table.insert(images, { w = data.w, h = data.h, data = data.data })
		imageUris[#images] = uri
		imageIndex[uri] = #images
		return #images
	end

	-- v13.8: a PBR map property (a uri string) -> index in the library, or nil
	local function mapIndex(uri: any): number?
		if type(uri) == "string" and uri ~= "" then
			local data = resolve(uri)
			if data then
				return libraryIndex(uri, data)
			end
		end
		return nil
	end

	local function getEntry(part: any): any
		local entry = byPart[part]
		if not entry then
			local isBall = part:IsA("Part") and part.Shape == Enum.PartType.Ball -- v13.1
			entry = { inst = part, size = part.Size, layers = nil, color = nil, ball = isBall }
			byPart[part] = entry
			table.insert(parts, entry)
		end
		return entry
	end

	local descendants = Workspace:GetDescendants()
	local clock = os.clock()
	for i, instance in descendants do
		if i % 200 == 0 and os.clock() - clock > TEXTURE_SLICE_SECONDS then
			task.wait()
			clock = os.clock()
		end

		if instance:IsA("Decal") then
			-- Decal and Texture (a Texture is a Decal that tiles). Block parts and (v13.1) Ball parts.
			local part: any = instance.Parent
			if part and part:IsA("Part") and (part.Shape == Enum.PartType.Block or part.Shape == Enum.PartType.Ball) then
				local uri = RT.readProperty(instance, "Texture")
				local transparency = RT.readProperty(instance, "Transparency")
				local face = RT.readProperty(instance, "Face")
				if
					type(uri) == "string"
					and uri ~= ""
					and type(transparency) == "number"
					and transparency < 0.999
					and typeof(face) == "EnumItem"
				then
					local data = resolve(uri)
					local index = if data then libraryIndex(uri, data) else nil
					if index then
						local tint = RT.readProperty(instance, "Color3")
						local zIndex = RT.readProperty(instance, "ZIndex")
						local layer = {
							face = (face :: EnumItem).Value,
							img = index,
							tint = if typeof(tint) == "Color3" then toLinear(tint) else Vector3.one,
							alpha = 1 - math.clamp(transparency, 0, 1),
							z = if type(zIndex) == "number" then zIndex else 1,
							tiled = false,
							su = 1,
							sv = 1,
							ou = 0,
							ov = 0,
						}
						if instance:IsA("Texture") then
							local su = RT.readProperty(instance, "StudsPerTileU")
							local sv = RT.readProperty(instance, "StudsPerTileV")
							local ou = RT.readProperty(instance, "OffsetStudsU")
							local ov = RT.readProperty(instance, "OffsetStudsV")
							layer.tiled = true
							layer.su = if type(su) == "number" then math.max(su, 0.01) else 2
							layer.sv = if type(sv) == "number" then math.max(sv, 0.01) else 2
							layer.ou = if type(ou) == "number" then ou else 0
							layer.ov = if type(ov) == "number" then ov else 0
						end
						local entry = getEntry(part)
						if not entry.layers then
							entry.layers = {}
						end
						table.insert(entry.layers, layer)
					end
				end
			end
		elseif instance:IsA("SurfaceAppearance") then
			local part: any = instance.Parent
			if part and part:IsA("MeshPart") then
				local uri = RT.readProperty(instance, "ColorMap")
				if type(uri) == "string" and uri ~= "" then
					local data = resolve(uri)
					if data then
						local tint = RT.readProperty(instance, "Color")
						getEntry(part).color = if typeof(tint) == "Color3" then data.avg * toLinear(tint) else data.avg
					end
				end
				if pbr.on then
					-- v13.8: the four PBR maps. The tile size (studs) can be set per part / per SurfaceAppearance
					-- with the attribute PbrTileStuds; otherwise renderPbrTileStuds is used.
					local tint = RT.readProperty(instance, "Color")
					local tile = instance:GetAttribute("PbrTileStuds")
					if type(tile) ~= "number" then
						tile = part:GetAttribute("PbrTileStuds")
					end
					local pe = {
						c = mapIndex(RT.readProperty(instance, "ColorMap")),
						n = mapIndex(RT.readProperty(instance, "NormalMap")),
						r = mapIndex(RT.readProperty(instance, "RoughnessMap")),
						m = mapIndex(RT.readProperty(instance, "MetalnessMap")),
						tint = if typeof(tint) == "Color3" then toLinear(tint) else Vector3.one,
						tile = if type(tile) == "number" and tile > 0 then tile else pbr.tile,
					}
					if pe.c or pe.n or pe.r or pe.m then
						getEntry(part).pbr = pe
					end
				end
			end
		elseif instance:IsA("MeshPart") then
			if not instance:FindFirstChildOfClass("SurfaceAppearance") then
				local uri = RT.readProperty(instance, "TextureID")
				if type(uri) == "string" and uri ~= "" then
					local data = resolve(uri)
					if data then
						getEntry(instance).color = data.avg
					end
				end
			end
		elseif instance:IsA("SpecialMesh") then
			local part: any = instance.Parent
			if part and part:IsA("BasePart") then
				local uri = RT.readProperty(instance, "TextureId")
				if type(uri) == "string" and uri ~= "" then
					local data = resolve(uri)
					if data then
						getEntry(part).color = data.avg
					end
				end
			end
		end
	end

	-- Lowest ZIndex first, so the layers can simply be blended one after the other.
	for _, entry in parts do
		local layers = entry.layers
		if layers then
			table.sort(layers, function(a, b)
				return a.z < b.z
			end)
		end
	end

	-- v13.1: a fingerprint of everything the workers would receive. A rebuild that finds exactly the
	-- same library does not send it again (and does not restart the picture).
	local pieces: { string } = {}
	for index, image in images do
		table.insert(pieces, ("I%d|%s|%d|%d|%d"):format(index, imageUris[index] or "?", image.w, image.h, #image.data))
	end
	for i, entry in parts do
		local color = entry.color
		table.insert(pieces, ("P%d|%s|%s|%s"):format(RT.textureIdOf(entry.inst), tostring(entry.size), if color then tostring(color) else "-", if entry.ball then "ball" else "-"))
		local pe = entry.pbr
		if pe then
			table.insert(pieces, ("B%d|%s|%s|%s|%s|%.3f|%s"):format(RT.textureIdOf(entry.inst), tostring(pe.c), tostring(pe.n), tostring(pe.r), tostring(pe.m), pe.tile, tostring(pe.tint)))
		end
		local layers = entry.layers
		if layers then
			for _, layer in layers do
				table.insert(pieces, ("L%d|%d|%.4f|%s|%s|%.4f|%.4f|%.4f|%.4f|%s"):format(
					layer.face, layer.img, layer.alpha, tostring(layer.tint), tostring(layer.tiled),
					layer.su, layer.sv, layer.ou, layer.ov, tostring(layer.z)
				))
			end
		end
		if i % 300 == 0 and os.clock() - clock > TEXTURE_SLICE_SECONDS then
			task.wait()
			clock = os.clock()
		end
	end

	return { images = images, parts = parts }, { parts = #parts, ok = ok, failed = failed, skipped = skipped }, table.concat(pieces, "\n")
end

function RT.disconnectTextureWatch()
	for _, connection in textureWatch do
		connection:Disconnect()
	end
	table.clear(textureWatch)
end

-- Notice Decals / SurfaceAppearances / textured meshes that appear or disappear.
function RT.connectTextureWatch()
	if #textureWatch > 0 then
		return
	end
	local function onChange(instance: Instance)
		local relevant = instance:IsA("Decal") or instance:IsA("SurfaceAppearance") or instance:IsA("SpecialMesh")
		if not relevant and instance:IsA("MeshPart") then
			local id = RT.readProperty(instance, "TextureID")
			relevant = type(id) == "string" and id ~= ""
		end
		if relevant then
			RT.textureDirty = true
			RT.textureDirtyAt = os.clock()
		end
	end
	table.insert(textureWatch, Workspace.DescendantAdded:Connect(onChange))
	table.insert(textureWatch, Workspace.DescendantRemoving:Connect(onChange))
end

-- Forget everything about textures and free the memory (mode "Default", or
-- renderTextures switched off). A build that is still running is thrown away.
function RT.releaseTextures()
	RT.disconnectTextureWatch()
	textureBuildId += 1
	RT.textureLoading = false
	RT.textureLib = nil
	RT.textureVersion = 0
	textureLibSignature = "" -- v13.1
	textureBuildSeconds = 0
	RT.textureDirty = true
	RT.textureDirtyAt = -math.huge
	RT.textureBuiltAt = -math.huge
	textureBuiltSize = 0
	textureBuiltPbrKey = ""
	RT.textureStats = { parts = 0, ok = 0, failed = 0, skipped = 0 }
	textureWarnedFailures = 0
	table.clear(RT.textureImageCache)
	table.clear(RT.textureFailLog)
end

-- v13.8: the copies are as big as the biggest of the two sizes while PBR is on.
function RT.textureCapFor(cfg: Types.Config): number
	local cap = math.floor(cfg.renderTextureSize)
	if cfg.renderPbr then
		cap = math.max(cap, math.floor(cfg.renderPbrTextureSize))
	end
	return cap
end

function RT.pbrKeyOf(cfg: Types.Config): string
	return if cfg.renderPbr then ("on|%.3f"):format(cfg.renderPbrTileStuds) else "off"
end

function RT.startTextureBuild(cfg: Types.Config)
	RT.textureLoading = true
	RT.textureDirty = false
	local myBuild = textureBuildId
	local cap = RT.textureCapFor(cfg)
	textureBuiltPbrKey = RT.pbrKeyOf(cfg)
	local startedAt = os.clock()
	local loadsBefore = textureFreshLoads
	task.spawn(function()
		local ok, lib, stats, signature = pcall(RT.buildTextureLibrary, cap, { on = cfg.renderPbr, tile = cfg.renderPbrTileStuds })
		if myBuild ~= textureBuildId then
			return -- released while building: the result is not wanted any more
		end
		RT.textureLoading = false
		RT.textureBuiltAt = os.clock()
		if not ok then
			warn("RayPartTracer: scanning the textures failed, textures are skipped:\n" .. tostring(lib))
			return
		end

		-- v13.1: a build that downloaded images was slow because of the network, which says nothing
		-- about how heavy the scan is; only a pure scan sets the pause before the next build.
		textureBuildSeconds = if textureFreshLoads == loadsBefore then RT.textureBuiltAt - startedAt else 0

		RT.textureStats = stats
		if RT.textureLib == nil or signature ~= textureLibSignature then
			RT.textureLib = lib
			textureLibSignature = signature
			RT.textureVersion += 1 -- the next frame sends the library to the workers
		end
		-- (same fingerprint = nothing changed for the workers: no new version, no picture restart)

		if stats.failed > 0 and stats.failed ~= textureWarnedFailures then
			local lines: { string } = {}
			for i = 1, math.min(3, #RT.textureFailLog) do
				table.insert(lines, "  " .. RT.textureFailLog[i])
			end
			warn(
				("RayPartTracer: %d texture image(s) could not be read; those surfaces keep the part colour. "):format(stats.failed)
					.. "EditableImage can only read images the experience's owner is allowed to use, and "
					.. "'Allow Mesh & Image APIs' must be on. First problems:\n"
					.. table.concat(lines, "\n")
			)
		end
		textureWarnedFailures = stats.failed
		if stats.skipped > 0 then
			warn(
				("RayPartTracer: more than %d different decal images; %d decal(s) are drawn without their texture."):format(
					TEXTURE_MAX_IMAGES,
					stats.skipped
				)
			)
		end
	end)
end

-- v13.2: seconds that must pass between the end of one scan and the start of the next.
-- v13.3: the player can switch the automatic choice off (renderTextureAuto): then renderTextureRefresh is used as it is.
function RT.textureInterval(cfg: Types.Config): number
	if not cfg.renderTextureAuto then
		return cfg.renderTextureRefresh
	end
	local roomy = RT.fpsSmooth >= 45
	local duty = if roomy then 2 elseif RT.fpsSmooth >= 25 then 4 else 8
	local least = if roomy then TEXTURE_FAST_INTERVAL else TEXTURE_MIN_INTERVAL
	return math.min(TEXTURE_MAX_INTERVAL, math.max(least, textureBuildSeconds * duty))
end

-- Called every frame while a render mode is active: start a (re)build when needed.
function RT.driveTextures(cfg: Types.Config)
	if not cfg.renderTextures then
		if RT.textureLib ~= nil or #textureWatch > 0 or RT.textureLoading then
			RT.releaseTextures()
		end
		return
	end
	RT.connectTextureWatch()
	if RT.textureCapFor(cfg) ~= textureBuiltSize or RT.pbrKeyOf(cfg) ~= textureBuiltPbrKey then
		RT.textureDirty = true
		RT.textureDirtyAt = -math.huge
		RT.textureBuiltAt = -math.huge
	end
	local now = os.clock()
	if
		RT.textureDirty
		and not RT.textureLoading
		and now - RT.textureDirtyAt >= TEXTURE_QUIET_SECONDS
		and now - RT.textureBuiltAt >= RT.textureInterval(cfg)
	then
		RT.startTextureBuild(cfg)
	end
end

function RT.textureStatusText(cfg: Types.Config): string
	if not cfg.renderTextures then
		return ""
	end
	if RT.textureLoading then
		return "  [textures: loading...]"
	end
	local s = RT.textureStats
	if s.parts == 0 and s.failed == 0 then
		return ""
	end
	return ("  [textures: %d parts, %d images ok, %d failed]"):format(s.parts, s.ok, s.failed)
end

return RT
