-- live2.lua: a tiny scene (ground + box, no particles) to look at the sky
local M, requirePath, loadCommon = ...
local emit, fmt = M.emit, M.fmt
local C = loadCommon()
local Renderer, Config = C.Renderer, C.Config
local STORE = M.STORE
M.LIVE = true
M.KEEP_PIXELS = true
M.CLOCK_TICK = 0.00005
M.ACTOR_START = function(actor)
	for _, child in ipairs(actor:GetChildren()) do
		if child:IsA("LocalScript") and child.Enabled then M.runScript(child) end
	end
end
local function currentImage()
	for _, d in ipairs(M.playerGui:GetDescendants()) do
		if d.ClassName == "ImageLabel" and d.ImageContent and d.ImageContent.Object then return d.ImageContent.Object end
	end
end
local function dump(tag)
	local img = currentImage()
	local s = STORE[img]
	local px = s.pixels
	local parts = {}
	for i = 0, buffer.len(px) - 1 do parts[#parts + 1] = string.format("%02x", buffer.readu8(px, i)) end
	-- top row, first / middle / last pixel
	local w = s.props.Size.X
	local function pix(x, y) local o = (y * w + x) * 4 return buffer.readu8(px, o), buffer.readu8(px, o + 1), buffer.readu8(px, o + 2), buffer.readu8(px, o + 3) end
	emit(string.format("TOP ROW %s: left=%s mid=%s right=%s", tag, table.concat({ pix(0, 0) }, ","), table.concat({ pix(math.floor(w / 2), 0) }, ","), table.concat({ pix(w - 1, 0) }, ",")))
	print("IMG|" .. tag .. "|" .. w .. "|" .. s.props.Size.Y .. "|" .. table.concat(parts))
end
local ground = M.part("Ground", "Part", { Size = Vector3.new(200, 2, 200), CFrame = CFrame.new(0, -1, 0), Color = Color3.fromRGB(90, 140, 80), Material = Enum.Material.Grass })
ground.Parent = M.workspace
local box = M.part("Box", "Part", { Size = Vector3.new(4, 4, 4), CFrame = CFrame.new(0, 2, 0), Color = Color3.fromRGB(200, 40, 40) })
box.Parent = M.workspace
M.camera.CFrame = CFrame.new(Vector3.new(14, 9, 22), Vector3.new(0, 2, 0))
Config.Set({ renderSize = 40, renderWorkers = 2, renderTextures = false, renderIdleRefresh = 0, renderMode = "RayTracing", renderEngine = "Classic" })
C.frames(120, 0.05)
dump("simple-whitted")
Config.Set({ renderMode = "PathTracing" })
C.frames(200, 0.05)
dump("simple-path")
