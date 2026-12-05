--!strict
-- VISUALIZER
-- ----------
-- Draws a TraceResult as glowing beams so you can SEE what the ray did.
-- Separate from the Tracer on purpose: you can leave it out in production, and
-- the Tracer works without it.
--
-- Performance: instead of creating and destroying a Part for every beam, it
-- keeps a small POOL of reusable parts. When a beam expires, the part goes
-- back to the pool and is reused for the next beam.
--
-- Note: drawing creates real Parts in Workspace.
--   * Parts created on the SERVER replicate to every client, so they ARE visible.
--     That is fine for testing, but drawing often from the server costs
--     network bandwidth.
--   * For production, call Draw on the CLIENT (it only needs the TraceResult).
--
-- Look (color, thickness, duration, material) comes from the per-call options,
-- falling back to the global Config.

local Workspace = game:GetService("Workspace")

local Types = require(script.Parent.Types)
local Config = require(script.Parent.Config)

local Visualizer = {}

-- Spare parts waiting to be reused.
local pool: { Part } = {}

-- Find (or create) a folder in Workspace to keep all beams tidy.
-- The name comes from Config.folderName. If you change it, new beams go to the
-- new folder; beams already drawn finish in the old one.
local function getFolder(name: string): Folder
	local existing = Workspace:FindFirstChild(name)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = name
	folder.Parent = Workspace
	return folder
end

-- Get a beam part: reuse one from the pool if possible, otherwise build one.
-- Only properties that never change are set here; look-related properties are
-- set on every Draw because the settings can change at any time.
local function acquire(): Part
	local part = table.remove(pool) -- takes the last item, or nil if empty
	if part then
		return part
	end
	local newPart = Instance.new("Part")
	newPart.Name = "RayTraceVisual"
	newPart.Anchored = true -- do not fall
	newPart.CanCollide = false -- do not block anyone
	newPart.CanTouch = false -- do not fire Touched events
	newPart.CanQuery = false -- IMPORTANT: raycasts must not hit our own beams
	newPart.CastShadow = false
	return newPart
end

-- Return a beam to the pool (or destroy it if the pool is already full).
-- This runs later via task.delay. By then something else (for example a script
-- that clears the beam folder) may have DESTROYED the part. A destroyed part has
-- a locked Parent, so assigning to it throws an error. pcall catches that; if it
-- fails we simply drop the part and do not pool it.
local function release(part: Part)
	local ok = pcall(function()
		part.Parent = nil -- take it out of the world
	end)
	if not ok then
		return -- part was already destroyed, nothing to recycle
	end
	if #pool >= Config.Read().maxPool then
		part:Destroy()
	else
		table.insert(pool, part)
	end
end

-- Draw every segment of a TraceResult.
function Visualizer.Draw(result: Types.TraceResult, options: Types.VisualOptions?)
	local opts: Types.VisualOptions = options or {}
	local cfg = Config.Read()

	-- Per-call value wins; otherwise use the global setting.
	local thickness = opts.thickness or cfg.thickness
	local duration = opts.duration or cfg.duration
	local color = opts.color or cfg.color
	local penetratedColor = opts.penetratedColor or cfg.penetratedColor
	local material = opts.material or cfg.material
	local folder = getFolder(cfg.folderName)

	for _, segment in result.segments do
		local offset = segment.finish - segment.origin
		local length = offset.Magnitude

		-- Skip zero-length segments (nothing to draw).
		if length > 0.001 then
			-- CFrame.lookAt needs an "up" direction that is not parallel to the
			-- look direction, otherwise the result is undefined. For a (nearly)
			-- vertical beam, use the X axis as "up" instead of Y.
			local up = if math.abs(offset.Unit.Y) > 0.999 then Vector3.xAxis else Vector3.yAxis

			local beam = acquire()
			-- Orange when the ray passed through something at the end of this
			-- piece, yellow otherwise (with the default colors).
			beam.Color = if segment.penetrated then penetratedColor else color
			beam.Material = material
			-- A thin box whose Z length equals the segment length.
			beam.Size = Vector3.new(thickness, thickness, length)
			-- Place it halfway between start and end, facing the end point.
			beam.CFrame = CFrame.lookAt(segment.origin + offset * 0.5, segment.finish, up)
			beam.Parent = folder
			-- After `duration` seconds, hand the part back to the pool.
			task.delay(duration, release, beam)
		end
	end
end

return Visualizer
