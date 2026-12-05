--!strict
-- RayPartTracer / Renderer / SkyParticles
-- Skybox faces and particle emitters / volumes (main thread): reads the sky images and collects the clouds for the workers.

local RT: any = require(script.Parent.State)
local Constants = require(script.Parent.Constants)
local Workspace = game:GetService("Workspace")
local Lighting = game:GetService("Lighting")
local Types = require(script.Parent.Parent.Types)
local TraceCore = require(script.Parent.Parent.TraceCore) :: any
local TEXTURE_SLICE_SECONDS = Constants.TEXTURE_SLICE_SECONDS

----------------------------------------------------------------------------
-- SKYBOX AND PARTICLES (v9, main thread)
----------------------------------------------------------------------------
-- SKYBOX: the six images of Lighting's Sky object are read like texture images (so only images the
-- experience's owner may use work). If all six load, the workers draw them; otherwise the gradient sky stays.
-- PARTICLES: Roblox gives no access to single particles, so every enabled ParticleEmitter, Fire and Smoke
-- becomes one soft cloud (a sphere) made from its properties (rate, lifetime, speed, size, colour,
-- transparency, light emission). The 32 nearest clouds are sent to the workers, refreshed every 0.5 s.

local SKY_FACE_SIZE = 256 -- longest side kept per skybox face
local SKY_NAMES = { "Bk", "Dn", "Ft", "Lf", "Rt", "Up" }
local SKY_PROPERTY = { Bk = "SkyboxBk", Dn = "SkyboxDn", Ft = "SkyboxFt", Lf = "SkyboxLf", Rt = "SkyboxRt", Up = "SkyboxUp" }

local MAX_VOLUMES = 32
local VOLUME_INTERVAL = 0.5

RT.skyData = nil -- any
RT.skyVersion = 0
RT.skySentVersion = 0
local skyBuiltKey = "?"
RT.skyLoading = false
local skyBuildId = 0
local skyCheckedAt = 0
local skyWarned = false

local particleSet: { [Instance]: boolean } = {}
local particleWatch: { RBXScriptConnection } = {}
local particleScanning = false
RT.particleScanned = false
local particleScanId = 0
RT.volumeList = {} -- { any }
RT.volumeVersion = 0

RT.volumeBuiltAt = -math.huge

function RT.releaseSky()
	skyBuildId += 1
	RT.skyLoading = false
	RT.skyData = nil
	RT.skyVersion = 0
	skyBuiltKey = "?"
end

function RT.driveSky(cfg: Types.Config)
	if not cfg.renderSkybox then
		if skyBuiltKey ~= "off" then
			skyBuildId += 1
			RT.skyLoading = false
			RT.skyData = nil
			skyBuiltKey = "off"
			RT.skyVersion += 1
		end
		return
	end
	local now = os.clock()
	if RT.skyLoading or now - skyCheckedAt < 0.5 then
		return
	end
	skyCheckedAt = now

	local sky = Lighting:FindFirstChildOfClass("Sky")
	local uris: { string } = {}
	if sky then
		for _, name in SKY_NAMES do
			local uri = RT.readProperty(sky, SKY_PROPERTY[name])
			table.insert(uris, if type(uri) == "string" then uri else "")
		end
	end
	local key = if sky then table.concat(uris, "|") else "none"
	if key == skyBuiltKey then
		return
	end
	skyBuiltKey = key
	if not sky then
		RT.skyData = nil
		RT.skyVersion += 1
		return
	end

	RT.skyLoading = true
	local myBuild = skyBuildId
	task.spawn(function()
		local faces: { [string]: any } = {}
		local complete = true
		for index, name in SKY_NAMES do
			local uri = uris[index]
			local data: any = if uri ~= "" then RT.loadImage(uri, SKY_FACE_SIZE) else false
			if data then
				faces[name] = { w = data.w, h = data.h, data = data.data }
			else
				complete = false
			end
		end
		if myBuild ~= skyBuildId then
			return -- switched off or released meanwhile
		end
		RT.skyLoading = false
		RT.skyData = if complete then faces else nil
		RT.skyVersion += 1
		if not complete and not skyWarned then
			skyWarned = true
			warn(
				"RayPartTracer: the six images of the Sky could not all be read (EditableImage only reads images "
					.. "the experience's owner may use, and 'Allow Mesh & Image APIs' must be on), so the gradient sky is used."
			)
		end
	end)
end

function RT.isParticleClass(instance: Instance): boolean
	return instance:IsA("ParticleEmitter") or instance:IsA("Fire") or instance:IsA("Smoke")
end

function RT.releaseParticles()
	for _, connection in particleWatch do
		connection:Disconnect()
	end
	table.clear(particleWatch)
	particleScanId += 1
	particleScanning = false
	RT.particleScanned = false
	table.clear(particleSet)
	RT.volumeList = {}
	RT.volumeVersion = 0
end

function RT.sequenceMax(sequence: NumberSequence): number
	local m = 0
	for _, key in sequence.Keypoints do
		m = math.max(m, key.Value)
	end
	return m
end

function RT.sequenceAverage(sequence: NumberSequence): number
	local sum = 0
	for _, key in sequence.Keypoints do
		sum += key.Value
	end
	return sum / #sequence.Keypoints
end

function RT.rangeAverage(range: NumberRange): number
	return (range.Min + range.Max) * 0.5
end

function RT.colorAt(sequence: ColorSequence, t: number): Color3
	local best = sequence.Keypoints[1]
	for _, key in sequence.Keypoints do
		if math.abs(key.Time - t) < math.abs(best.Time - t) then
			best = key
		end
	end
	return best.Value
end

-- One soft cloud per emitter: { pos, radius, color (linear), opacity, glow }.
function RT.collectVolumes(cfg: Types.Config, camPos: Vector3): { any }
	local found: { any } = {}
	local density = cfg.renderParticleDensity
	local limit = cfg.renderDistance
	for instance in particleSet do
		local parent = instance.Parent
		local cf: CFrame? = nil
		if parent and instance:IsDescendantOf(Workspace) then
			if parent:IsA("Attachment") then
				cf = parent.WorldCFrame
			elseif parent:IsA("BasePart") then
				cf = parent.CFrame
			end
		end
		if cf then
			local volume: any = nil
			if instance:IsA("ParticleEmitter") then
				if instance.Enabled and instance.Rate > 0 then
					local life = math.max(0.05, RT.rangeAverage(instance.Lifetime))
					local speed = RT.rangeAverage(instance.Speed)
					local count = instance.Rate * life
					local direction = cf:VectorToWorldSpace(Vector3.FromNormalId(instance.EmissionDirection))
					volume = {
						pos = cf.Position + direction * (speed * life * 0.25),
						radius = math.clamp(RT.sequenceMax(instance.Size) * 0.8 + math.abs(speed) * life * 0.35, 0.5, 40),
						color = TraceCore.ToLinear(RT.colorAt(instance.Color, 0.3)),
						opacity = math.clamp(
							(1 - RT.sequenceAverage(instance.Transparency)) * (1 - math.exp(-count * 0.05)) * density,
							0,
							0.92
						),
						glow = math.clamp(instance.LightEmission, 0, 1),
					}
				end
			elseif instance:IsA("Fire") then
				if instance.Enabled then
					volume = {
						pos = cf.Position + Vector3.yAxis * (instance.Size * 0.4),
						radius = math.clamp(instance.Size * 0.5, 0.5, 20),
						color = TraceCore.ToLinear(instance.Color:Lerp(instance.SecondaryColor, 0.3)),
						opacity = math.clamp(0.8 * density, 0, 0.92),
						glow = 1,
					}
				end
			elseif instance:IsA("Smoke") then
				if instance.Enabled then
					volume = {
						pos = cf.Position + Vector3.yAxis * (instance.RiseVelocity * 0.3),
						radius = math.clamp(instance.Size * 0.6, 0.5, 20),
						color = TraceCore.ToLinear(instance.Color),
						opacity = math.clamp(instance.Opacity * 0.9 * density, 0, 0.92),
						glow = 0,
					}
				end
			end
			if volume then
				local dist = (volume.pos - camPos).Magnitude
				if dist - volume.radius < limit then
					volume.dist = dist
					table.insert(found, volume)
				end
			end
		end
	end
	table.sort(found, function(a: any, b: any)
		return a.dist < b.dist
	end)
	while #found > MAX_VOLUMES do
		table.remove(found)
	end
	return found
end

-- Every frame while a render mode is active: keep the list of emitters and the clouds up to date.
function RT.driveParticles(cfg: Types.Config, camPos: Vector3)
	if not cfg.renderParticles then
		if #particleWatch > 0 or particleScanning then
			RT.releaseParticles()
			RT.volumeVersion += 1
		end
		if #RT.volumeList > 0 then
			RT.volumeList = {}
			RT.volumeVersion += 1
		end
		return
	end

	if #particleWatch == 0 then
		table.insert(
			particleWatch,
			Workspace.DescendantAdded:Connect(function(instance: Instance)
				if RT.isParticleClass(instance) then
					particleSet[instance] = true
				end
			end)
		)
		table.insert(
			particleWatch,
			Workspace.DescendantRemoving:Connect(function(instance: Instance)
				particleSet[instance] = nil
			end)
		)
		particleScanning = true
		RT.particleScanned = false
		local myScan = particleScanId
		task.spawn(function()
			local clock = os.clock()
			for i, instance in Workspace:GetDescendants() do
				if i % 500 == 0 and os.clock() - clock > TEXTURE_SLICE_SECONDS then
					task.wait()
					clock = os.clock()
					if myScan ~= particleScanId then
						return
					end
				end
				if RT.isParticleClass(instance) then
					particleSet[instance] = true
				end
			end
			if myScan == particleScanId then
				particleScanning = false
				RT.particleScanned = true
			end
		end)
	end

	local now = os.clock()
	if now - RT.volumeBuiltAt >= VOLUME_INTERVAL then
		RT.volumeBuiltAt = now
		local list = RT.collectVolumes(cfg, camPos)
		if #list > 0 or #RT.volumeList > 0 then
			RT.volumeList = list
			RT.volumeVersion += 1
		end
	end
end

return RT
