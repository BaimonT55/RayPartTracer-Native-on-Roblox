--!nonstrict
-- v14.3 FOREGROUND LAYER (main thread). Everything about showing player characters on top of the traced
-- picture lives here, so the Renderer only needs a few lines.
--
-- WHY: the traced picture is a full-screen image, so the real characters are hidden behind it. Rays hit the
-- collision boxes of the parts, so a traced character is blocky, and a moving character smears into a
-- picture that is still accumulating samples. This module takes the characters OUT of the traced picture and
-- puts them back as three screen layers (bottom to top, all inside the same ScreenGui as the picture):
--
--   Picture   the traced world WITHOUT the characters         (Renderer, unchanged; ZIndex 1)
--   FgShadow  the characters' shadow + a little bounce light  (this module, an EditableImage; ZIndex 2)
--   PlayerLayer  a ViewportFrame that holds CLONES of the characters, so Roblox itself draws the real
--             meshes, clothes, face, hair and accessories                              (ZIndex 3)
--   FgFront   the traced pixels of everything that stands IN FRONT of a character, copied from the
--             picture, so a wall or a ball hides the character correctly              (ZIndex 4)
--
-- Shadow levels (RenderSettings.ForegroundLayer.ShadowQuality):
--   Low     1 capsule, shadow straight down (a soft blob at the feet)
--   Medium  6 capsules, shadow along the sun direction with a penumbra
--   High    15 capsules (R15: one per body part), same maths
--   Max     the capsules decide WHERE a shadow can be; real Raycasts against the character's own parts
--           (Include filter) decide its SHAPE
-- Capsules are only used for the shadow. What you SEE of the character is always the real model.
--
-- What it cannot do (known): other things that are not parts of a Player character (NPCs, vehicles) are
-- still traced as normal parts. The shadow is drawn as if on one plane (the ground under the character).
-- ViewportFrame lighting is only Ambient + one directional light, so a character is lit more simply than
-- the traced world. Clothes/face in a ViewportFrame clone: not verified inside Studio yet.

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local Lighting = game:GetService("Lighting")
local AssetService = game:GetService("AssetService")

local ShadowMath = require(script.Parent.ShadowMath)

local FG = {}

local LocalPlayer = Players.LocalPlayer

local SELECT_EVERY = 0.25 -- seconds between "which characters are in the layer" checks
local FRONT_EVERY = 1 / 15 -- seconds between occluder mask updates
local SHADOW_EVERY = 1 / 12 -- seconds between shadow updates
local INVISIBLE = 0.98 -- same as TraceCore: parts this transparent are not in the traced picture either
local EDGE_MARGIN = 2.5 -- studs: "in front of the character" needs this much clearance before the exact test is skipped
local FINE_CELL = 3 -- pixels of the occluder mask
local COARSE_FACTOR = 4 -- the cheap first pass looks at cells 4x bigger
local MAX_RAYS_PER_UPDATE = 5000
local MAX_SHADOW_CELLS = 4000
local GROUND_REACH = 60
local SHADOW_EXTENT = 30 -- studs: the shadow rectangle never grows past this
local BASE_SOFT = 0.06 -- studs of softness right at the contact point

local entries = {} -- [Model] = entry
local order = {} -- the models of `entries`, as an array (the order the Renderer's ignore list uses)
local version = 0 -- changes whenever the set of models changes
local pendingRestart = false -- the Renderer must start the picture again (the ignore list changed)
local layer = nil -- { gui, vp, cam, shadow, front, shadowImage, frontImage, w, h }
local clockSelect, clockFront, clockShadow = 0, 0, 0
local prevShadowRect, prevFrontRect = nil, nil
local warnedImage = false

----------------------------------------------------------------------------
-- small helpers
----------------------------------------------------------------------------

local function unionRect(a, b)
	if not a then
		return b
	end
	if not b then
		return a
	end
	local x0, y0 = math.min(a.x, b.x), math.min(a.y, b.y)
	local x1, y1 = math.max(a.x + a.w, b.x + b.w), math.max(a.y + a.h, b.y + b.h)
	return { x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
end

local function sameRect(a, b)
	return a ~= nil and b ~= nil and a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h
end

-- Viewport box (two corners, in viewport pixels) -> a rectangle of the EditableImage, clamped to it.
local function toImageRect(minx, miny, maxx, maxy, viewport, imgW, imgH, pad)
	local sx, sy = imgW / viewport.X, imgH / viewport.Y
	local x0 = math.max(0, math.floor(minx * sx) - pad)
	local y0 = math.max(0, math.floor(miny * sy) - pad)
	local x1 = math.min(imgW - 1, math.ceil(maxx * sx) + pad)
	local y1 = math.min(imgH - 1, math.ceil(maxy * sy) + pad)
	if x1 < x0 or y1 < y0 then
		return nil
	end
	return { x = x0, y = y0, w = x1 - x0 + 1, h = y1 - y0 + 1 }
end

-- Screen box of an oriented box. nil when any corner is behind the camera.
local function projectBox(camera, cf, size)
	local hx, hy, hz = size.X / 2, size.Y / 2, size.Z / 2
	local minx, miny, maxx, maxy = math.huge, math.huge, -math.huge, -math.huge
	for ix = -1, 1, 2 do
		for iy = -1, 1, 2 do
			for iz = -1, 1, 2 do
				local p = cf:PointToWorldSpace(Vector3.new(ix * hx, iy * hy, iz * hz))
				local v = camera:WorldToViewportPoint(p)
				if v.Z <= 0 then
					return nil
				end
				minx, miny = math.min(minx, v.X), math.min(miny, v.Y)
				maxx, maxy = math.max(maxx, v.X), math.max(maxy, v.Y)
			end
		end
	end
	return minx, miny, maxx, maxy
end

-- Raycast that steps through parts the traced picture does not show either (Transparency >= 0.98).
-- Returns the distance along `dir` (a unit vector) to the first VISIBLE hit, or nil.
local function castVisible(origin, dir, length, params)
	local travelled = 0
	for _ = 1, 4 do
		local hit = Workspace:Raycast(origin, dir * length, params)
		if not hit then
			return nil
		end
		local inst = hit.Instance
		if inst:IsA("BasePart") and inst.Transparency >= INVISIBLE and not inst:IsA("Terrain") then
			local advance = hit.Distance + 0.02
			origin += dir * advance
			length -= advance
			travelled += advance
			if length <= 0 then
				return nil
			end
		else
			return travelled + hit.Distance, hit
		end
	end
	return nil
end

----------------------------------------------------------------------------
-- capsules (the shadow shape)
----------------------------------------------------------------------------

local GROUPS = {
	R15 = {
		Low = { { "Head", "UpperTorso", "LowerTorso", "LeftUpperLeg", "LeftLowerLeg", "LeftFoot" } },
		Medium = {
			{ "Head" },
			{ "UpperTorso", "LowerTorso" },
			{ "LeftUpperArm", "LeftLowerArm", "LeftHand" },
			{ "RightUpperArm", "RightLowerArm", "RightHand" },
			{ "LeftUpperLeg", "LeftLowerLeg", "LeftFoot" },
			{ "RightUpperLeg", "RightLowerLeg", "RightFoot" },
		},
		High = {
			{ "Head" }, { "UpperTorso" }, { "LowerTorso" },
			{ "LeftUpperArm" }, { "LeftLowerArm" }, { "LeftHand" },
			{ "RightUpperArm" }, { "RightLowerArm" }, { "RightHand" },
			{ "LeftUpperLeg" }, { "LeftLowerLeg" }, { "LeftFoot" },
			{ "RightUpperLeg" }, { "RightLowerLeg" }, { "RightFoot" },
		},
	},
	R6 = {
		Low = { { "Head", "Torso", "Left Leg" } },
		Medium = { { "Head" }, { "Torso" }, { "Left Arm" }, { "Right Arm" }, { "Left Leg" }, { "Right Leg" } },
	},
}
GROUPS.R6.High = GROUPS.R6.Medium
GROUPS.R15.Max = GROUPS.R15.High
GROUPS.R6.Max = GROUPS.R6.High

-- half length of a part's box along a unit direction
local function halfAlong(part, dir)
	local cf, s = part.CFrame, part.Size
	return 0.5
		* (math.abs(dir:Dot(cf.RightVector)) * s.X + math.abs(dir:Dot(cf.UpVector)) * s.Y + math.abs(dir:Dot(cf.LookVector)) * s.Z)
end

-- One capsule around a chain of parts: returns ax, ay, az, bx, by, bz, r (or nil).
local function groupCapsule(parts)
	local n = #parts
	if n == 0 then
		return nil
	end
	local first, last = parts[1], parts[n]
	local a, b = first.Position, last.Position
	local dir, r
	if n == 1 then
		local s, cf = first.Size, first.CFrame
		if s.X >= s.Y and s.X >= s.Z then
			dir = cf.RightVector
		elseif s.Y >= s.Z then
			dir = cf.UpVector
		else
			dir = cf.LookVector
		end
		local half = math.max(s.X, s.Y, s.Z) / 2
		a, b = a - dir * half, a + dir * half
		-- radius: half the average of the two SMALLER sides
		local lo = math.min(s.X, s.Y, s.Z)
		local hi = math.max(s.X, s.Y, s.Z)
		local mid = s.X + s.Y + s.Z - lo - hi
		r = (lo + mid) / 4
	else
		local d = b - a
		local m = d.Magnitude
		dir = if m < 1e-3 then Vector3.yAxis else d / m
		a, b = a - dir * halfAlong(first, dir), b + dir * halfAlong(last, dir)
		r = 0
		for _, p in parts do
			local s = p.Size
			local lo = math.min(s.X, s.Y, s.Z)
			local hi = math.max(s.X, s.Y, s.Z)
			r = math.max(r, (s.X + s.Y + s.Z - lo - hi) / 2 * 0.85)
		end
	end
	-- the round ends add r: pull the end points in
	local pull = math.min(r, (b - a).Magnitude / 2)
	a, b = a + dir * pull, b - dir * pull
	return a.X, a.Y, a.Z, b.X, b.Y, b.Z, r
end

-- Fill entry.caps (flat array) for the quality; returns the number of capsules.
local function fitCapsules(entry, quality)
	local groups = entry.groups[quality]
	local caps = entry.caps
	local count = 0
	for _, parts in groups do
		local ax, ay, az, bx, by, bz, r = groupCapsule(parts)
		if ax then
			local o = count * 7
			caps[o + 1], caps[o + 2], caps[o + 3] = ax, ay, az
			caps[o + 4], caps[o + 5], caps[o + 6] = bx, by, bz
			caps[o + 7] = r
			count += 1
		end
	end
	return count
end

----------------------------------------------------------------------------
-- characters: clone, pair the parts, keep the pose in step
----------------------------------------------------------------------------

-- key ("Folder/Part#n") -> part, for every BasePart under `root`
local function collectParts(root)
	local map, seen = {}, {}
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			local names, p = {}, d
			while p and p ~= root do
				table.insert(names, 1, p.Name)
				p = p.Parent
			end
			local key = table.concat(names, "/")
			local n = (seen[key] or 0) + 1
			seen[key] = n
			map[key .. "#" .. n] = d
		end
	end
	return map
end

local function disconnectEntry(entry)
	for _, c in entry.conns do
		c:Disconnect()
	end
	table.clear(entry.conns)
end

local function removeEntry(model)
	local entry = entries[model]
	if not entry then
		return
	end
	disconnectEntry(entry)
	pcall(function()
		entry.copy:Destroy()
	end)
	entries[model] = nil
end

local function buildEntry(model)
	if not layer then
		return nil
	end
	local root = model:FindFirstChild("HumanoidRootPart")
	if not (root and root:IsA("BasePart")) then
		return nil
	end

	local ok, copy = pcall(function()
		model.Archivable = true -- a character can only be cloned while this is true
		for _, d in model:GetDescendants() do
			pcall(function()
				d.Archivable = true
			end)
		end
		return model:Clone()
	end)
	if not ok or not copy then
		return nil
	end

	-- nothing in the layer may run, ring, or draw a name tag
	for _, d in copy:GetDescendants() do
		if d:IsA("LuaSourceContainer") or d:IsA("BillboardGui") or d:IsA("SurfaceGui") or d:IsA("Sound") then
			d:Destroy()
		end
	end

	local realMap, cloneMap = collectParts(model), collectParts(copy)
	local real, cl = {}, {}
	for key, rp in realMap do
		local cp = cloneMap[key]
		if cp then
			cp.Anchored = true
			cp.CanCollide = false
			cp.CanQuery = false
			cp.CanTouch = false
			real[#real + 1] = rp
			cl[#cl + 1] = cp
		end
	end

	local rig = if model:FindFirstChild("UpperTorso") then "R15" else "R6"
	local groups = {}
	local colorR, colorG, colorB, colorN = 0, 0, 0, 0
	local includeParts = {}
	for quality, defs in GROUPS[rig] do
		local resolved = {}
		for _, names in defs do
			local parts = {}
			for _, name in names do
				local p = model:FindFirstChild(name)
				if p and p:IsA("BasePart") then
					parts[#parts + 1] = p
				end
			end
			if #parts > 0 then
				resolved[#resolved + 1] = parts
			end
		end
		groups[quality] = resolved
	end
	for _, parts in groups.Medium do
		for _, p in parts do
			colorR, colorG, colorB, colorN = colorR + p.Color.R, colorG + p.Color.G, colorB + p.Color.B, colorN + 1
			includeParts[#includeParts + 1] = p
		end
	end
	-- Max casts real rays against the whole body (not the invisible HumanoidRootPart box)
	local shadowTargets = {}
	for _, p in real do
		if p ~= root and p.Transparency < INVISIBLE then
			shadowTargets[#shadowTargets + 1] = p
		end
	end
	local include = RaycastParams.new()
	include.FilterType = Enum.RaycastFilterType.Include
	include.FilterDescendantsInstances = shadowTargets

	local hum = copy:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		hum.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	end
	copy.Parent = layer.vp

	local entry = {
		model = model,
		root = root,
		copy = copy,
		real = real,
		cl = cl,
		groups = groups,
		caps = table.create(7 * 16, 0),
		include = include,
		bounce = Vector3.new(colorR / math.max(colorN, 1), colorG / math.max(colorN, 1), colorB / math.max(colorN, 1)),
		groundColor = nil,
		conns = {},
		dirty = false,
		dirtyAt = 0,
	}
	local function markDirty()
		entry.dirty = true
		entry.dirtyAt = os.clock()
	end
	entry.conns[1] = model.DescendantAdded:Connect(markDirty)
	entry.conns[2] = model.DescendantRemoving:Connect(markDirty)
	return entry
end

local function syncEntry(entry)
	local real, cl = entry.real, entry.cl
	for i = 1, #real do
		local r, c = real[i], cl[i]
		c.CFrame = r.CFrame
		local t = r.Transparency
		if c.Transparency ~= t then
			c.Transparency = t
		end
		local m = r.LocalTransparencyModifier
		if c.LocalTransparencyModifier ~= m then
			c.LocalTransparencyModifier = m
		end
	end
end

local function rebuildOrder()
	order = {}
	for model in entries do
		order[#order + 1] = model
	end
	version += 1
	pendingRestart = true
end

-- Decide which characters are in the layer: players, nearest first, within MaxDistance (a character that is
-- already in stays until 15% farther, so one standing at the limit does not flicker in and out).
local function selectCharacters(settings, camPos)
	local cand = {}
	for _, plr in Players:GetPlayers() do
		local model = plr.Character
		if model and model:IsDescendantOf(Workspace) then
			local root = model:FindFirstChild("HumanoidRootPart")
			if root and root:IsA("BasePart") and model:FindFirstChildOfClass("Humanoid") and plr:HasAppearanceLoaded() then
				local dist = (root.Position - camPos).Magnitude
				local limit = settings.MaxDistance * (if entries[model] then 1.15 else 1)
				-- the own character is not shown when the camera is inside it (first person)
				if dist <= limit and not (plr == LocalPlayer and dist < 2) then
					cand[#cand + 1] = { model, dist }
				end
			end
		end
	end
	table.sort(cand, function(a, b)
		return a[2] < b[2]
	end)
	local want = {}
	for i = 1, math.min(#cand, settings.MaxCharacters) do
		want[cand[i][1]] = true
	end

	local changed = false
	for model in entries do
		if not want[model] then
			removeEntry(model)
			changed = true
		end
	end
	local now = os.clock()
	for model in want do
		local e = entries[model]
		if not e then
			local made = buildEntry(model)
			if made then
				entries[model] = made
				changed = true
			end
		elseif e.dirty and now - e.dirtyAt > 0.5 then
			-- something was added to or removed from the character (hat, tool, ...): clone it again
			removeEntry(model)
			entries[model] = buildEntry(model)
			if not entries[model] then
				changed = true
			end
		end
	end
	if changed then
		rebuildOrder()
	end
end

----------------------------------------------------------------------------
-- the screen objects
----------------------------------------------------------------------------

local function newLabel(name, z, parent)
	local l = Instance.new("ImageLabel")
	l.Name = name
	l.BackgroundTransparency = 1
	l.BorderSizePixel = 0
	l.Size = UDim2.fromScale(1, 1)
	l.Interactable = false
	l.ZIndex = z
	l.Parent = parent
	return l
end

local function newImage(w, h)
	local ok, img = pcall(function()
		return AssetService:CreateEditableImage({ Size = Vector2.new(w, h) })
	end)
	if not ok or not img then
		return nil
	end
	-- start fully transparent
	pcall(function()
		img:WritePixelsBuffer(Vector2.zero, Vector2.new(w, h), buffer.create(w * h * 4))
	end)
	return img
end

local function destroyLayer()
	local had = next(entries) ~= nil
	for model in entries do
		removeEntry(model)
	end
	entries, order = {}, {}
	if layer then
		pcall(function()
			layer.vp:Destroy()
			layer.shadow:Destroy()
			layer.front:Destroy()
		end)
		for _, key in { "shadowImage", "frontImage" } do
			local img = layer[key]
			if img then
				pcall(function()
					img:Destroy()
				end)
			end
		end
	end
	layer = nil
	prevShadowRect, prevFrontRect = nil, nil
	if had then
		version += 1
		pendingRestart = true
	end
end

local function ensureLayer(gui, w, h)
	if layer and (layer.gui ~= gui or layer.vp.Parent ~= gui) then
		destroyLayer()
	end
	if not layer then
		local shadow = newLabel("FgShadow", 2, gui)
		local vp = Instance.new("ViewportFrame")
		vp.Name = "PlayerLayer"
		vp.BackgroundTransparency = 1
		vp.BorderSizePixel = 0
		vp.Size = UDim2.fromScale(1, 1)
		vp.Interactable = false
		vp.ZIndex = 3
		local cam = Instance.new("Camera")
		cam.Parent = vp
		vp.CurrentCamera = cam
		vp.Parent = gui
		local front = newLabel("FgFront", 4, gui)
		local info = gui:FindFirstChild("Info")
		if info then
			info.ZIndex = 5 -- the info box stays on top of every layer
		end
		layer = { gui = gui, vp = vp, cam = cam, shadow = shadow, front = front, w = 0, h = 0 }
	end
	if layer.w ~= w or layer.h ~= h then
		for _, key in { "shadowImage", "frontImage" } do
			local old = layer[key]
			if old then
				old:Destroy()
				layer[key] = nil
			end
		end
		local s, f = newImage(w, h), newImage(w, h)
		if not (s and f) then
			if s then
				s:Destroy()
			end
			if f then
				f:Destroy()
			end
			if not warnedImage then
				warnedImage = true
				warn("RayPartTracer ForegroundLayer: cannot create the extra EditableImages, so the layer is off.")
			end
			return false
		end
		layer.shadowImage, layer.frontImage = s, f
		layer.shadow.ImageContent = Content.fromObject(s)
		layer.front.ImageContent = Content.fromObject(f)
		layer.w, layer.h = w, h
		prevShadowRect, prevFrontRect = nil, nil
	end
	return true
end

local function clearRect(img, rect)
	if rect then
		pcall(function()
			img:WritePixelsBuffer(Vector2.new(rect.x, rect.y), Vector2.new(rect.w, rect.h), buffer.create(rect.w * rect.h * 4))
		end)
	end
end

----------------------------------------------------------------------------
-- SHADOW layer
----------------------------------------------------------------------------

local function packRGBA(r, g, b, a)
	return math.floor(r * 255 + 0.5) + math.floor(g * 255 + 0.5) * 256 + math.floor(b * 255 + 0.5) * 65536 + math.floor(a * 255 + 0.5) * 16777216
end

local function updateShadow(settings, camera, viewport, imgW, imgH, bgParams, sunTan)
	local quality = settings.ShadowQuality
	local sun = Lighting:GetSunDirection()
	local jobs = {}
	local union = nil

	for _, model in order do
		local entry = entries[model]
		local rootPos = entry.root.Position
		local d, hit = castVisible(rootPos, Vector3.new(0, -1, 0), GROUND_REACH, bgParams)
		if d then
			local G, N = hit.Position, hit.Normal
			entry.groundColor = if hit.Instance:IsA("BasePart") and not hit.Instance:IsA("Terrain") then hit.Instance.Color else nil

			local count = fitCapsules(entry, quality)
			-- the direction TO the light. Low, a night sun and a grazing sun all fall back to "straight down".
			local S = sun
			if quality == "Low" or sun.Y < 0.08 or S:Dot(N) < 0.15 then
				S = N
			end
			local ref = if math.abs(N.Y) < 0.99 then Vector3.yAxis else Vector3.xAxis
			local T1 = N:Cross(ref).Unit
			local T2 = N:Cross(T1)

			-- the rectangle on the ground that can hold this character's shadow
			local umin, umax, vmin, vmax = -2.8, 2.8, -2.8, 2.8
			local denom = S:Dot(N)
			local caps = entry.caps
			for i = 0, count - 1 do
				local o = i * 7
				local r = caps[o + 7] + 1
				for k = 0, 1 do
					local q = Vector3.new(caps[o + 1 + k * 3], caps[o + 2 + k * 3], caps[o + 3 + k * 3])
					local t = (q - G):Dot(N) / denom
					local pp = q - S * t - G
					local u, v = pp:Dot(T1), pp:Dot(T2)
					umin, umax = math.min(umin, u - r), math.max(umax, u + r)
					vmin, vmax = math.min(vmin, v - r), math.max(vmax, v + r)
				end
			end
			umin, umax = math.max(umin, -SHADOW_EXTENT), math.min(umax, SHADOW_EXTENT)
			vmin, vmax = math.max(vmin, -SHADOW_EXTENT), math.min(vmax, SHADOW_EXTENT)

			local minx, miny, maxx, maxy = math.huge, math.huge, -math.huge, -math.huge
			local visible = true
			for _, u in { umin, umax } do
				for _, v in { vmin, vmax } do
					local p = camera:WorldToViewportPoint(G + T1 * u + T2 * v)
					if p.Z <= 0 then
						visible = false
					end
					minx, miny = math.min(minx, p.X), math.min(miny, p.Y)
					maxx, maxy = math.max(maxx, p.X), math.max(maxy, p.Y)
				end
			end
			if visible then
				local rect = toImageRect(minx, miny, maxx, maxy, viewport, imgW, imgH, 2)
				if rect then
					jobs[#jobs + 1] = { entry = entry, rect = rect, G = G, N = N, S = S, T1 = T1, count = count }
					union = unionRect(union, rect)
				end
			end
		end
	end

	-- the previous picture of the layer goes first (a new one drawn over it wins)
	if prevShadowRect and not sameRect(prevShadowRect, union) then
		clearRect(layer.shadowImage, prevShadowRect)
	end
	if not union then
		prevShadowRect = nil
		return
	end

	local W, H = union.w, union.h
	local out = buffer.create(W * H * 4)
	local sx, sy = viewport.X / imgW, viewport.Y / imgH
	local maxAlpha = settings.ShadowStrength
	local soft = if quality == "Low" then 0.4 else BASE_SOFT
	local useRays = quality == "Max"

	for _, job in jobs do
		local rect, G, N, S, T1 = job.rect, job.G, job.N, job.S, job.T1
		local entry = job.entry
		local caps, count = entry.caps, job.count
		local cells = (rect.w * rect.h)
		local c = math.max(2, math.ceil(math.sqrt(cells / MAX_SHADOW_CELLS)))
		local cw, ch = math.ceil(rect.w / c), math.ceil(rect.h / c)
		local bounce = entry.bounce
		local br, bg, bb = bounce.X, bounce.Y, bounce.Z
		local gx, gy, gz = G.X, G.Y, G.Z
		local nx, ny, nz = N.X, N.Y, N.Z
		local sxv, syv, szv = S.X, S.Y, S.Z
		local rayDirs
		if useRays then
			local T2 = N:Cross(T1)
			rayDirs = {
				S,
				(S + T1 * sunTan).Unit,
				(S - T1 * sunTan).Unit,
				(S + T2 * sunTan).Unit,
				(S - T2 * sunTan).Unit,
			}
		end

		for cy = 0, ch - 1 do
			local py = rect.y + cy * c + c * 0.5
			for cx = 0, cw - 1 do
				local px = rect.x + cx * c + c * 0.5
				local ray = camera:ViewportPointToRay(px * sx, py * sy)
				local o, dd = ray.Origin, ray.Direction
				local t = ShadowMath.RayPlane(o.X, o.Y, o.Z, dd.X, dd.Y, dd.Z, gx, gy, gz, nx, ny, nz)
				if t then
					local qx, qy, qz = o.X + dd.X * t, o.Y + dd.Y * t, o.Z + dd.Z * t
					local dx, dy, dz = qx - gx, qy - gy, qz - gz
					local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
					if dist <= SHADOW_EXTENT * 1.5 then
						local sa = ShadowMath.Alpha(qx, qy, qz, sxv, syv, szv, caps, count, sunTan, soft, 1)
						if useRays and sa > 0.01 then
							-- the capsules say "maybe": ask the real body parts (Include filter) from the same point
							local wide = ShadowMath.Alpha(qx, qy, qz, sxv, syv, szv, caps, count, sunTan, soft, 1.35)
							if wide > 0.01 then
								local origin = Vector3.new(qx + nx * 0.04, qy + ny * 0.04, qz + nz * 0.04)
								local hits = 0
								for _, rd in rayDirs do
									if Workspace:Raycast(origin, rd * 14, entry.include) then
										hits += 1
									end
								end
								sa = 0.65 * (hits / #rayDirs) + 0.35 * sa * (if hits > 0 then 1 else 0)
							else
								sa = 0
							end
						end
						sa *= maxAlpha
						local ba = 0
						if settings.Bounce then
							ba = ShadowMath.Spot(dist, 2.8) * 0.14
						end
						-- v14.5: the shadow is drawn on a flat ground plane, but a ball or a wall can stand between the
						-- camera and this ground point. If the real scene is closer than the ground point, it hides this cell.
						if (sa > 0.004 or ba > 0.004) and t > 1 and castVisible(o, dd, t - 0.35, bgParams) then
							sa, ba = 0, 0
						end
						if sa > 0.004 or ba > 0.004 then
							local r, g, b, a = ShadowMath.Mix(sa, ba, br, bg, bb)
							local packed = packRGBA(r, g, b, a)
							for yy = 0, c - 1 do
								local y = (rect.y - union.y) + cy * c + yy
								if y >= H or cy * c + yy >= rect.h then
									break
								end
								for xx = 0, c - 1 do
									local x = (rect.x - union.x) + cx * c + xx
									if cx * c + xx >= rect.w then
										break
									end
									local off = (y * W + x) * 4
									-- two characters: keep the stronger pixel
									if buffer.readu8(out, off + 3) < a * 255 then
										buffer.writeu32(out, off, packed)
									end
								end
							end
						end
					end
				end
			end
		end
	end

	layer.shadowImage:WritePixelsBuffer(Vector2.new(union.x, union.y), Vector2.new(W, H), out)
	prevShadowRect = union
end

----------------------------------------------------------------------------
-- FRONT layer: the traced pixels of everything that stands in front of a character
----------------------------------------------------------------------------

-- Is the surface seen along `dir` (unit, from the camera) closer than this character?
local function isOccluder(camPos, dir, dRoot, entry, bgParams)
	local d = castVisible(camPos, dir, dRoot + EDGE_MARGIN + 0.1, bgParams)
	if not d then
		return false
	end
	if d < dRoot - EDGE_MARGIN then
		return true
	end
	-- close to the character: compare with the character's own surface along the same ray
	local hit = Workspace:Raycast(camPos, dir * (dRoot + EDGE_MARGIN + 3), entry.include)
	if hit then
		return d < hit.Distance - 0.05
	end
	return d < dRoot
end

local function updateFront(camera, viewport, image, imgW, imgH, bgParams)
	local camPos = camera.CFrame.Position
	local items = {}
	local union = nil
	local rays = 0

	for _, model in order do
		local entry = entries[model]
		local cf, size = model:GetBoundingBox()
		local minx, miny, maxx, maxy = projectBox(camera, cf, size)
		if minx then
			local rect = toImageRect(minx, miny, maxx, maxy, viewport, imgW, imgH, 4)
			if rect then
				local dRoot = (entry.root.Position - camPos).Magnitude
				local cellsFine = (rect.w / FINE_CELL) * (rect.h / FINE_CELL)
				local f = FINE_CELL
				if cellsFine > MAX_RAYS_PER_UPDATE / 2 then
					f = math.ceil(FINE_CELL * math.sqrt(cellsFine / (MAX_RAYS_PER_UPDATE / 2)))
				end
				local C = f * COARSE_FACTOR
				local sx, sy = viewport.X / imgW, viewport.Y / imgH

				-- pass 1 (cheap): is anything at all in front of this character?
				local ccw, cch = math.ceil(rect.w / C), math.ceil(rect.h / C)
				local coarse = {}
				local any = false
				for cy = 0, cch - 1 do
					for cx = 0, ccw - 1 do
						local ray = camera:ViewportPointToRay((rect.x + cx * C + C * 0.5) * sx, (rect.y + cy * C + C * 0.5) * sy)
						rays += 1
						if isOccluder(camPos, ray.Direction, dRoot, entry, bgParams) then
							coarse[cy * ccw + cx] = true
							any = true
						end
					end
				end

				if any then
					-- pass 2 (fine): only around the coarse cells that found something
					local fw, fh = math.ceil(rect.w / f), math.ceil(rect.h / f)
					local mask = buffer.create(fw * fh)
					local marked = 0
					for fy = 0, fh - 1 do
						local cyy = (fy * f) // C
						for fx = 0, fw - 1 do
							local cxx = (fx * f) // C
							local near = false
							for oy = -1, 1 do
								for ox = -1, 1 do
									if coarse[(cyy + oy) * ccw + (cxx + ox)] and cxx + ox >= 0 and cxx + ox < ccw then
										near = true
									end
								end
							end
							if near and rays < MAX_RAYS_PER_UPDATE then
								local ray = camera:ViewportPointToRay((rect.x + fx * f + f * 0.5) * sx, (rect.y + fy * f + f * 0.5) * sy)
								rays += 1
								if isOccluder(camPos, ray.Direction, dRoot, entry, bgParams) then
									buffer.writeu8(mask, fy * fw + fx, 1)
									marked += 1
								end
							end
						end
					end
					if marked > 0 then
						items[#items + 1] = { rect = rect, mask = mask, fw = fw, fh = fh, f = f }
						union = unionRect(union, rect)
					end
				end
			end
		end
	end

	if prevFrontRect and not sameRect(prevFrontRect, union) then
		clearRect(layer.frontImage, prevFrontRect)
	end
	if not union then
		prevFrontRect = nil
		return
	end

	local W, H = union.w, union.h
	local ok, src = pcall(function()
		return image:ReadPixelsBuffer(Vector2.new(union.x, union.y), Vector2.new(W, H))
	end)
	if not ok then
		return
	end
	local out = buffer.create(W * H * 4)
	-- v14.5: the screen scales this image smoothly. Next to a copied (opaque) pixel an untouched pixel is
	-- "transparent BLACK", and the blend between the two is a thin dark line round every box. So the pixels just
	-- outside the copied cells get the picture's own colour with alpha 0: the blend is then the same colour, no line.
	local function bleed(px, py)
		if px >= 0 and px < W and py >= 0 and py < H then
			local off = (py * W + px) * 4
			if buffer.readu32(out, off) == 0 then
				buffer.writeu32(out, off, bit32.band(buffer.readu32(src, off), 0x00FFFFFF))
			end
		end
	end
	for _, item in items do
		local rect, mask, fw, fh, f = item.rect, item.mask, item.fw, item.fh, item.f
		for fy = 0, fh - 1 do
			for fx = 0, fw - 1 do
				if buffer.readu8(mask, fy * fw + fx) == 1 then
					local x0 = (rect.x - union.x) + fx * f
					local run = math.min(f, rect.w - fx * f)
					for yy = 0, f - 1 do
						local y = (rect.y - union.y) + fy * f + yy
						if fy * f + yy < rect.h and y < H then
							local off = (y * W + x0) * 4
							buffer.copy(out, off, src, off, run * 4)
						end
					end
					-- the ring of colour-only pixels round this cell (see bleed above)
					local hh = math.min(f, rect.h - fy * f)
					local y0 = (rect.y - union.y) + fy * f
					for xx = x0 - 1, x0 + run do
						bleed(xx, y0 - 1)
						bleed(xx, y0 + hh)
					end
					for yy = y0, y0 + hh - 1 do
						bleed(x0 - 1, yy)
						bleed(x0 + run, yy)
					end
				end
			end
		end
	end
	layer.frontImage:WritePixelsBuffer(Vector2.new(union.x, union.y), Vector2.new(W, H), out)
	prevFrontRect = union
end

----------------------------------------------------------------------------
-- PUBLIC
----------------------------------------------------------------------------

local frozen = false
local frozenSelected = false
local frozenCopied: { [any]: boolean } = {}

-- The models that are NOT traced (the Renderer adds them to its ray ignore list).
function FG.ActiveCharacters(): { Model }
	return order
end

-- Changes whenever ActiveCharacters changes (the Renderer's ignore-list cache looks at it).
function FG.Version(): number
	return version
end

-- v14.5: a still render shows the real characters too. Freeze(true) = "this is one picture": the characters are
-- chosen and copied once and keep their pose, the camera is the frozen camera of the still. Freeze(false) = live again.
function FG.Freeze(on: boolean)
	if on == frozen then
		return
	end
	frozen = on
	frozenSelected = false
	table.clear(frozenCopied)
	clockSelect = 0
end

-- Remove every screen object. Safe to call at any time.
function FG.Release()
	frozenSelected = false
	table.clear(frozenCopied)
	destroyLayer()
	local r = pendingRestart
	pendingRestart = false
	return r
end

local bgParamsCache = RaycastParams.new()
bgParamsCache.FilterType = Enum.RaycastFilterType.Exclude
local bgIgnoreCache = nil

-- Called by the Renderer every frame while a live render mode is on.
-- `ignore` = the same ray ignore list the tracer uses (own character, beams, and the models of this layer).
-- Returns true when the traced picture must be started again (the set of characters changed).
function FG.Update(cfg, camera, gui, image, imgW, imgH, ignore): boolean
	local settings = cfg.RenderSettings.ForegroundLayer
	if not settings.Enabled then
		return FG.Release()
	end
	if not (gui and image and imgW > 0 and imgH > 0) then
		return false
	end
	if not ensureLayer(gui, imgW, imgH) then
		return false
	end

	local now = os.clock()
	local camCF = camera.CFrame
	local viewport = camera.ViewportSize

	-- v14.5: in a still render (frozen) the characters are chosen once and copied once, so they stay in the pose
	-- they had when the picture was taken
	if now >= clockSelect and not (frozen and frozenSelected) then
		clockSelect = now + SELECT_EVERY
		selectCharacters(settings, camCF.Position)
		frozenSelected = true
	end

	for _, model in order do
		local entry = entries[model]
		if entry and not (frozen and frozenCopied[entry]) then
			syncEntry(entry)
			frozenCopied[entry] = true
		end
	end

	layer.cam.CFrame = camCF
	layer.cam.FieldOfView = camera.FieldOfView

	if ignore ~= bgIgnoreCache then
		bgIgnoreCache = ignore
		bgParamsCache.FilterDescendantsInstances = ignore
	end

	if #order > 0 then
		local sunTan = math.max(cfg.RenderSettings.SmoothShadows.SunRadius, 0.02)
		if now >= clockShadow then
			clockShadow = now + SHADOW_EVERY
			if settings.CastShadow then
				updateShadow(settings, camera, viewport, imgW, imgH, bgParamsCache, sunTan)
			elseif prevShadowRect then
				clearRect(layer.shadowImage, prevShadowRect)
				prevShadowRect = nil
			end
		end
		if now >= clockFront then
			clockFront = now + FRONT_EVERY
			updateFront(camera, viewport, image, imgW, imgH, bgParamsCache)
		end

		-- light of the ViewportFrame: the sun, and the colour of the ground under the first character as bounce
		local sun = Lighting:GetSunDirection()
		local vp = layer.vp
		vp.LightDirection = -sun
		vp.LightColor = if sun.Y > 0 then Color3.fromRGB(255, 244, 224) else Color3.fromRGB(70, 80, 120)
		local ambient = Lighting.OutdoorAmbient
		local first = entries[order[1]]
		if settings.Bounce and first and first.groundColor then
			ambient = ambient:Lerp(first.groundColor, 0.25)
		end
		vp.Ambient = ambient
	else
		-- nobody in the layer: make sure nothing is left on screen
		if prevShadowRect then
			clearRect(layer.shadowImage, prevShadowRect)
			prevShadowRect = nil
		end
		if prevFrontRect then
			clearRect(layer.frontImage, prevFrontRect)
			prevFrontRect = nil
		end
	end

	local restart = pendingRestart
	pendingRestart = false
	return restart
end

return FG
