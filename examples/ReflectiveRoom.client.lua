--!strict
-- Example case: reflective room
-- Place this LocalScript in StarterPlayerScripts. The renderer draws the live view;
-- this script only sets configuration and creates a small scene.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local Lighting = game:GetService("Lighting")
local RPT = require(ReplicatedStorage:WaitForChild("RayPartTracer"))

local old = Workspace:FindFirstChild("RPT_ExampleScene")
if old then old:Destroy() end
local scene = Instance.new("Folder")
scene.Name = "RPT_ExampleScene"
scene.Parent = Workspace

local function part(name: string, size: Vector3, cf: CFrame, material: Enum.Material, color: Color3, reflectance: number?)
    local p = Instance.new("Part")
    p.Name = name
    p.Anchored = true
    p.Size = size
    p.CFrame = cf
    p.Material = material
    p.Color = color
    p.Reflectance = reflectance or 0
    p.Parent = scene
    return p
end

part("Floor", Vector3.new(36, 1, 36), CFrame.new(0, -0.5, 0), Enum.Material.SmoothPlastic, Color3.fromRGB(90, 96, 108))
part("BackWall", Vector3.new(36, 14, 1), CFrame.new(0, 6.5, -18), Enum.Material.Concrete, Color3.fromRGB(155, 160, 170))
part("LeftWall", Vector3.new(1, 14, 36), CFrame.new(-18, 6.5, 0), Enum.Material.Concrete, Color3.fromRGB(125, 135, 150))
part("MetalSphere", Vector3.new(6, 6, 6), CFrame.new(-5, 3, -3), Enum.Material.Metal, Color3.fromRGB(190, 195, 205), 0.35).Shape = Enum.PartType.Ball
part("GlossyPanel", Vector3.new(9, 0.25, 7), CFrame.new(6, 1.1, 2), Enum.Material.SmoothPlastic, Color3.fromRGB(35, 120, 190), 0.25)
part("NeonEmitter", Vector3.new(3, 0.3, 3), CFrame.new(4, 8, -10), Enum.Material.Neon, Color3.fromRGB(70, 170, 255))

Lighting.ClockTime = 16
RPT.SetConfig({
    renderMode = "PathTracing",
    renderEngine = "Realtime",
    renderSize = 240,
    renderBounces = 4,
    renderMaxSamples = 128,
    renderWorkers = 4,
    renderShadows = true,
    renderReflections = true,
    renderProbes = true,
    renderDenoise = true,
    renderDenoiseMode = "SVGF",
    renderBlueNoise = true,
    renderNeonNEE = true,
})
RPT.SetRenderMode("PathTracing")

-- Optional: take a still after positioning the camera.
-- RPT.RenderStill()
