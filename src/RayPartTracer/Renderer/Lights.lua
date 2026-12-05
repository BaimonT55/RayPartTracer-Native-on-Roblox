--!strict
-- RayPartTracer / Renderer / Lights
-- Neon parts and Roblox light objects, the probe layout, and the routing of G records to the post / probe Actors.

local RT: any = require(script.Parent.State)
local Constants = require(script.Parent.Constants)
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local Types = require(script.Parent.Parent.Types)
local TraceCore = require(script.Parent.Parent.TraceCore) :: any
local TEXTURE_SLICE_SECONDS = Constants.TEXTURE_SLICE_SECONDS

-- State that only this part uses (the other parts do not touch it).
local emitterSig = ""
local neonSet: { [BasePart]: boolean } = {}
local lightSet: { [Light]: boolean } = {} -- v13.4: PointLight / SpotLight / SurfaceLight objects
local neonWatch: { RBXScriptConnection } = {}
local neonScanId = 0
local neonScanAt = -math.huge
local EMITTER_INTERVAL = 1
local NEON_RESCAN_INTERVAL = 15

----------------------------------------------------------------------------
-- v11: NEON LIGHTS, PROBE LAYOUT, ROUTING OF G RECORDS
----------------------------------------------------------------------------

-- Neon parts are needed for next event estimation and for the glow of marched fog.
function RT.neonWanted(cfg: Types.Config): boolean
	return cfg.renderNeonNEE or (cfg.renderFog and cfg.renderFogSteps > 0 and cfg.renderFogGlow > 0)
end

function RT.probesWanted(cfg: Types.Config, mode: string): boolean
	return cfg.renderProbes and mode == "PathTracing"
end

-- Probe grid: spacing, cells per axis (16 x 8 x 16 at most = 2048 probes), rays and time budget.
function RT.probeParams(cfg: Types.Config): any
	local spacing = cfg.renderProbeSpacing
	-- Probe-grid dimensions are capped at 16 x 8 x 16 cells.
	local nx = math.clamp(math.floor(2 * cfg.renderProbeRange / spacing + 0.5), 4, 16)
	local ny = math.clamp(math.floor(cfg.renderProbeRange / spacing + 0.5), 3, 8)
	return {
		spacing = spacing,
		nx = nx,
		ny = ny,
		nz = nx,
		rays = math.floor(cfg.renderProbeRays),
		hysteresis = cfg.renderProbeHysteresis,
		rayLength = math.min(cfg.renderDistance, 300),
		budgetMs = cfg.renderProbeBudgetMs,
	}
end

-- A text that changes when any pipeline / probe / Neon setting changes (to restart the job).
function RT.pipeKeyFor(cfg: Types.Config, pipeline: boolean): string
	return table.concat({
		tostring(pipeline), cfg.renderDenoiseMode, cfg.renderDenoiseIters, tostring(cfg.renderTemporal), cfg.renderTemporalAlpha,
		cfg.renderUpscale, cfg.renderSharpen, cfg.renderDenoiseWorkers, cfg.renderNeonLights,
		cfg.renderProbeSpacing, cfg.renderProbeRange, cfg.renderProbeRays, cfg.renderProbeHysteresis,
		cfg.renderProbeBudgetMs, cfg.renderProbeWorkers, cfg.renderMotionBlend,
		cfg.renderDenoiseLumaSigma, cfg.renderDenoiseDepthStrict, -- v13.8
	}, "|")
end

function RT.isNeonPart(instance: Instance): boolean
	return instance:IsA("BasePart") and (instance :: BasePart).Material == Enum.Material.Neon
end

-- v13.4: PointLight, SpotLight and SurfaceLight all inherit from Light.
function RT.isLightObject(instance: Instance): boolean
	return instance:IsA("Light")
end

function RT.releaseNeon()
	for _, connection in neonWatch do
		connection:Disconnect()
	end
	table.clear(neonWatch)
	table.clear(neonSet)
	table.clear(lightSet)
	neonScanId += 1
	if #RT.emitterList > 0 then
		RT.emitterList = {}
		emitterSig = ""
		RT.emitterVersion += 1
	end
end

function RT.scanNeon()
	neonScanId += 1
	local myScan = neonScanId
	task.spawn(function()
		local clock = os.clock()
		for i, instance in Workspace:GetDescendants() do
			if i % 500 == 0 and os.clock() - clock > TEXTURE_SLICE_SECONDS then
				task.wait()
				clock = os.clock()
				if myScan ~= neonScanId then
					return
				end
			end
			if RT.isNeonPart(instance) then
				neonSet[instance :: BasePart] = true
			elseif RT.isLightObject(instance) then
				lightSet[instance :: Light] = true
			end
		end
	end)
end

-- The brightest / nearest Neon parts as boxes { inst, cf, size, color (linear), score }.
function RT.collectEmitters(cfg: Types.Config, camPos: Vector3): { any }
	local character = Players.LocalPlayer.Character
	local found: { any } = {}
	local visited = 0
	for part in neonSet do
		visited += 1
		if visited > 4000 then
			break
		end
		if
			part.Parent
			and part.Material == Enum.Material.Neon
			and part.Transparency < 0.98
			and part:IsDescendantOf(Workspace)
			and not (character and part:IsDescendantOf(character))
		then
			local size = part.Size
			local color = TraceCore.ToLinear(part.Color)
			local d = part.Position - camPos
			local area = 2 * (size.Y * size.Z + size.X * size.Z + size.X * size.Y)
			local score = area * (0.2126 * color.X + 0.7152 * color.Y + 0.0722 * color.Z + 0.01) / (d:Dot(d) + 25)
			table.insert(found, { inst = part, cf = part.CFrame, size = size, color = color, score = score })
		end
	end
	table.sort(found, function(a: any, b: any)
		return a.score > b.score
	end)
	while #found > cfg.renderNeonLights do
		table.remove(found)
	end

	-- v13.4: Roblox light objects (point-like emitters). They only light the picture through the
	-- Neon light sampling (NEE): a light has no surface a ray could hit.
	if cfg.renderLights and cfg.renderLightCount > 0 then
		local lights: { any } = {}
		local seen = 0
		for light in lightSet do
			seen += 1
			if seen > 2000 then
				break
			end
			if light.Enabled and light.Brightness > 0 and light.Range > 0.5 and light:IsDescendantOf(Workspace) then
				local parent: any = light.Parent
				local part: BasePart? = nil
				local frame: CFrame? = nil
				if parent and parent:IsA("BasePart") then
					part = parent
					frame = parent.CFrame
				elseif parent and parent:IsA("Attachment") then
					frame = parent.WorldCFrame
					local owner: any = parent.Parent
					if owner and owner:IsA("BasePart") then
						part = owner
					end
				end
				if frame and not (character and light:IsDescendantOf(character)) then
					local pos = frame.Position
					local linear = TraceCore.ToLinear(light.Color) * (light.Brightness * cfg.renderLightStrength)
					local dir: Vector3? = nil
					local cone: number? = nil
					if light:IsA("SpotLight") or light:IsA("SurfaceLight") then
						-- Spot and Surface lights shine out of one face of their part, inside a cone
						dir = frame:VectorToWorldSpace(Vector3.FromNormalId((light :: any).Face))
						cone = math.cos(math.rad(math.clamp((light :: any).Angle, 1, 180) * 0.5))
					end
					local d = pos - camPos
					local luma = 0.2126 * linear.X + 0.7152 * linear.Y + 0.0722 * linear.Z
					-- same scale as the Neon score, with a nominal 8 sq studs of "bulb"
					local score = 8 * (luma + 0.01) / (d:Dot(d) + 25)
					table.insert(lights, {
						kind = "light", inst = light, pos = pos, color = linear, range = light.Range,
						dir = dir, cone = cone,
						pad = if part then math.min(part.Size.Magnitude * 0.5, 6) else 0, -- the lamp part must not shadow its own light
						score = score,
					})
				end
			end
		end
		table.sort(lights, function(a: any, b: any)
			return a.score > b.score
		end)
		while #lights > cfg.renderLightCount do
			table.remove(lights)
		end
		for _, entry in lights do
			table.insert(found, entry)
		end
		-- one list, the strongest first (the fog glow uses the first few)
		table.sort(found, function(a: any, b: any)
			return a.score > b.score
		end)
	end
	return found
end

-- Every frame while a render mode is active: keep the list of Neon lights up to date.
function RT.driveEmitters(cfg: Types.Config, camPos: Vector3)
	if not RT.neonWanted(cfg) then
		if #neonWatch > 0 or #RT.emitterList > 0 then
			RT.releaseNeon()
		end
		return
	end
	local now = os.clock()
	if #neonWatch == 0 then
		table.insert(
			neonWatch,
			Workspace.DescendantAdded:Connect(function(instance: Instance)
				if RT.isNeonPart(instance) then
					neonSet[instance :: BasePart] = true
				elseif RT.isLightObject(instance) then
					lightSet[instance :: Light] = true
				end
			end)
		)
		table.insert(
			neonWatch,
			Workspace.DescendantRemoving:Connect(function(instance: Instance)
				neonSet[instance :: BasePart] = nil
				lightSet[instance :: Light] = nil
			end)
		)
		neonScanAt = now
		RT.scanNeon()
	elseif now - neonScanAt >= NEON_RESCAN_INTERVAL then
		neonScanAt = now
		RT.scanNeon()
	end
	if now - RT.emitterBuiltAt >= EMITTER_INTERVAL then
		RT.emitterBuiltAt = now
		local list = RT.collectEmitters(cfg, camPos)
		local parts: { string } = {}
		for _, e in list do
			local p: Vector3 = if e.kind == "light" then e.pos else e.cf.Position
			table.insert(parts, ("%d,%d,%d,%d;"):format(p.X * 10, p.Y * 10, p.Z * 10, e.color.X * 100 + e.color.Y * 1000 + (if e.range then e.range * 7 else 0)))
		end
		local sig = #list .. ":" .. table.concat(parts)
		RT.emitterList = list
		if sig ~= emitterSig then
			emitterSig = sig
			RT.emitterVersion += 1
		end
	end
end

-- A band of G records from a render worker goes to every post Actor whose rows it touches.
function RT.routeBands(message: any)
	local count = #RT.postActors
	if count == 0 then
		return
	end
	local halo = RT.postHalo
	for index, postActor in RT.postActors do
		local p = index - 1
		local y0 = (RT.height * p) // count
		local y1 = (RT.height * (p + 1)) // count
		local e0, e1 = math.max(0, y0 - halo), math.min(RT.height, y1 + halo)
		local list: { any }? = nil
		for _, band in message.bands do
			if band[1] + band[2] > e0 and band[1] < e1 then
				if not list then
					list = {}
				end
				table.insert(list :: { any }, band)
			end
		end
		if list then
			postActor:SendMessage("Bands", { job = message.job, bands = list })
		end
	end
	for _, band in message.bands do
		RT.rowsDone += band[2]
	end
end

return RT
