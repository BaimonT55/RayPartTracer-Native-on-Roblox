--!strict
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")
local TestScene = {}
local folder: Folder? = nil
local previous = { clockTime = Lighting.ClockTime, latitude = Lighting.GeographicLatitude, atmosphere = Lighting:FindFirstChildOfClass("Atmosphere") }

function TestScene.Build(): Folder
	TestScene.Clear()
	folder = Instance.new("Folder")
	folder.Name = "RayPartTracer_Diagnostics"
	folder.Parent = Workspace
	Lighting.ClockTime = 14
	Lighting.GeographicLatitude = 0
	local atmosphere = Lighting:FindFirstChildOfClass("Atmosphere")
	if atmosphere then atmosphere.Parent = nil end
	local floor = Instance.new("Part")
	floor.Name, floor.Size, floor.Position = "DiagnosticFloor", Vector3.new(40, 1, 40), Vector3.new(0, -2.5, 0)
	floor.Anchored, floor.CanCollide, floor.Material, floor.Color = true, false, Enum.Material.Plastic, Color3.fromRGB(128, 128, 128)
	floor.Parent = folder
	return folder
end

function TestScene.Place(materialName: string, geometry: string, reflectance: number?): BasePart
	local root = folder or TestScene.Build()
	local part = Instance.new("Part")
	part.Name = materialName .. "_" .. geometry
	part.Size = Vector3.new(4, 4, 4)
	part.Position = Vector3.new(0, 0, 0)
	part.Anchored, part.CanCollide = true, false
	part.Material = (Enum.Material :: any)[materialName]
	if materialName == "Glass" then part.Reflectance = reflectance or 0 end
	part.Color = Color3.fromRGB(180, 180, 180)
	if geometry == "Sphere" then part.Shape = Enum.PartType.Ball end
	part.Parent = root
	local camera = Workspace.CurrentCamera
	if camera then
		camera.CameraType = Enum.CameraType.Scriptable
		camera.FieldOfView = 50
		camera.CFrame = CFrame.lookAt(Vector3.new(0, 1.1, 10), Vector3.new(0, 0, 0))
	end
	return part
end

function TestScene.Clear(cell: Instance?)
	if cell then cell:Destroy() end
	if not cell and folder then folder:Destroy() folder = nil end
	Lighting.ClockTime = previous.clockTime
	Lighting.GeographicLatitude = previous.latitude
	if previous.atmosphere and previous.atmosphere.Parent == nil then previous.atmosphere.Parent = Lighting end
	local camera = Workspace.CurrentCamera
	if camera then camera.CameraType = Enum.CameraType.Custom end
end

function TestScene.CameraFor(_: BasePart): CFrame
	return CFrame.lookAt(Vector3.new(0, 1.1, 10), Vector3.new(0, 0, 0))
end

return TestScene
