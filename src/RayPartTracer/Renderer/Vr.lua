--!strict
-- RayPartTracer / Renderer / Vr  (v14.5)
-- VR support, mono and with a narrow view. When a headset is on, the picture is NOT drawn as a flat full-screen overlay.
-- It is drawn on a floating "window" (a see-through Part with a SurfaceGui) that hangs where the head was when the
-- picture was rendered. The window is fixed in the world (not glued to the head), so when you turn your head you see the
-- window's edge instead of a laggy picture that swims with you. That is much kinder to the stomach at low fps.
-- Both eyes see the same picture (mono). Real stereo would need two renders, which halves the speed.

local RT: any = require(script.Parent.State)
local VRService = game:GetService("VRService")
local Workspace = game:GetService("Workspace")

-- Change these to taste.
local VR = {
	fov = 50, -- vertical degrees the picture covers (the "narrow view"); 16:9 gives about 80 degrees across
	distance = 8, -- studs from the head to the window (multiplied by camera.HeadScale)
	canvas = Vector2.new(1280, 720), -- shape of the window (only the ratio matters for the render size)
	-- TEST WITHOUT A HEADSET (for example on a Mac, where Studio has no VR): set this to true and press Play. The
	-- floating window is used on the normal screen, so you can check the size, the direction (not mirrored, facing you)
	-- and that it stays where the picture was drawn when you turn the camera. Set it back to false before publishing.
	forceActive = false,
}
RT.vr = VR

local quad: Part? = nil

function RT.vrActive(): boolean
	return VRService.VREnabled or VR.forceActive
end

-- Where the head really is: camera:GetRenderCFrame() includes the headset tracking.
function RT.vrCamera(camera: Camera): (CFrame, number)
	local ok, cf = pcall(function()
		return camera:GetRenderCFrame()
	end)
	return if ok then cf else camera.CFrame, VR.fov
end

-- Makes the window Part and the SurfaceGui that replaces the ScreenGui.
function RT.vrCreateScreen(): SurfaceGui
	RT.vrDestroy()
	local part = Instance.new("Part")
	part.Name = "RayPartTracerVrWindow"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false -- the tracer must never hit its own window
	part.CanTouch = false
	part.CastShadow = false
	part.Transparency = 1
	part.Size = Vector3.new(16, 9, 0.05)
	part.Parent = Workspace.CurrentCamera or Workspace
	quad = part

	local sg = Instance.new("SurfaceGui")
	sg.Name = "RayPartTracerView"
	sg.Adornee = part
	sg.Face = Enum.NormalId.Front
	sg.SizingMode = Enum.SurfaceGuiSizingMode.FixedSize
	sg.CanvasSize = VR.canvas
	sg.AlwaysOnTop = true -- walls between you and the window must not hide it
	sg.LightInfluence = 0
	sg.Brightness = 1
	return sg
end

-- Hang the window in front of the head pose the picture was rendered from.
function RT.vrPlace(cf: CFrame, headScale: number)
	local part = quad
	if not part or not part.Parent then
		return
	end
	local d = VR.distance * math.max(headScale, 0.01)
	local h = 2 * d * math.tan(math.rad(VR.fov) / 2)
	local w = h * VR.canvas.X / VR.canvas.Y
	part.Size = Vector3.new(w, h, 0.05)
	-- The Front face looks along -Z of the part, so turn it 180 degrees to face the viewer.
	part.CFrame = cf * CFrame.new(0, 0, -d) * CFrame.Angles(0, math.pi, 0)
end

function RT.vrDestroy()
	if quad then
		quad:Destroy()
		quad = nil
	end
end

return RT
