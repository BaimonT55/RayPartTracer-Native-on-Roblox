--!strict
-- RayPartTracer / Renderer / View
-- The picture on the screen (ScreenGui, ImageLabel, EditableImage) and the small info text in the corner.

local RT: any = require(script.Parent.State)
local Constants = require(script.Parent.Constants)
local Players = game:GetService("Players")
local AssetService = game:GetService("AssetService")
local Types = require(script.Parent.Parent.Types)
local Config = require(script.Parent.Parent.Config)
local BENCH_RUNS = Constants.BENCH_RUNS

----------------------------------------------------------------------------
-- PICTURE OUTPUT (screen objects)
----------------------------------------------------------------------------

function RT.createUi(playerGui: PlayerGui)
	local screen: any
	local vr = RT.vrActive()
	if vr then
		screen = RT.vrCreateScreen() -- v14.5: a floating window instead of a flat overlay
	else
		screen = Instance.new("ScreenGui")
		screen.Name = "RayPartTracerView"
		screen.IgnoreGuiInset = true -- cover the whole screen, including the top bar
		screen.DisplayOrder = -100 -- behind every normal UI, in front of the 3D world
	end
	RT.vrGui = vr
	screen.ResetOnSpawn = false -- keep it when the character respawns
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local view = Instance.new("ImageLabel")
	view.Name = "Picture"
	view.BackgroundColor3 = Color3.new(0, 0, 0)
	view.BorderSizePixel = 0
	view.Size = UDim2.fromScale(1, 1)
	view.Interactable = false -- clicks and taps go straight through
	view.Parent = screen

	local info = Instance.new("TextLabel")
	info.Name = "Info"
	info.AnchorPoint = Vector2.new(0, 1)
	info.Position = UDim2.new(0, 8, 1, -8) -- bottom-left corner
	info.AutomaticSize = Enum.AutomaticSize.XY
	info.Size = UDim2.fromOffset(0, 0)
	-- same dark look as the windows dark output frame with a black edge and rounded corners
	info.BackgroundColor3 = Color3.fromRGB(14, 15, 18)
	info.BackgroundTransparency = 0.25
	info.TextColor3 = Color3.fromRGB(232, 235, 242)
	info.TextSize = 14
	info.Font = Enum.Font.Code
	info.Interactable = false
	info.ZIndex = 2
	local infoCorner = Instance.new("UICorner")
	infoCorner.CornerRadius = UDim.new(0, 6)
	infoCorner.Parent = info
	local infoStroke = Instance.new("UIStroke")
	infoStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	infoStroke.Color = Color3.fromRGB(62, 64, 72)
	infoStroke.Thickness = 1.5
	infoStroke.Parent = info
	local infoPad = Instance.new("UIPadding")
	infoPad.PaddingLeft, infoPad.PaddingRight = UDim.new(0, 6), UDim.new(0, 6)
	infoPad.PaddingTop, infoPad.PaddingBottom = UDim.new(0, 3), UDim.new(0, 3)
	infoPad.Parent = info
	info.Parent = screen

	screen.Parent = playerGui
	RT.gui, RT.picture, RT.infoLabel = screen, view, info
end

-- Make sure the screen objects and an EditableImage of exactly w x h exist.
-- Returns false if that is not possible right now (the caller skips this frame).
-- When the picture size changes a new image is created and the progress restarts.
function RT.ensureView(w: number, h: number, scale: number?): boolean
	local sc = scale or 1
	local playerGui = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return false
	end

	local existing = RT.gui
	if existing and (RT.vrGui or false) ~= RT.vrActive() then
		RT.teardown() -- the headset was put on or taken off: build the other kind of screen
		existing = nil
	end
	if existing and not existing.Parent then
		RT.teardown()
	end
	if not RT.gui then
		RT.createUi(playerGui)
	end

	if RT.image and RT.width == w and RT.height == h and RT.imgW == w * sc then
		return true
	end

	local oldImage = RT.image
	if oldImage then
		oldImage:Destroy()
		RT.image = nil
	end

	local ok, created = pcall(function()
		return AssetService:CreateEditableImage({ Size = Vector2.new(w * sc, h * sc) })
	end)
	if not ok then
		warn(
			"RayPartTracer: cannot create an EditableImage, so the renderer is switched back to Default. "
				.. "Turn on File > Game Settings > Security > 'Allow Mesh & Image APIs' "
				.. "(needs a 13+ and ID verified account). "
				.. ("The picture size was %dx%d. Details: "):format(w, h)
				.. tostring(created)
		)
		RT.teardown()
		Config.Set({ renderMode = "Default" })
		return false
	end

	local newImage = created :: EditableImage
	local actual = newImage.Size
	if actual.X ~= w * sc or actual.Y ~= h * sc then
		warn(
			("RayPartTracer: Roblox made the EditableImage %dx%d instead of %dx%d, so the renderer is switched back to Default."):format(
				actual.X,
				actual.Y,
				w,
				h
			)
		)
		newImage:Destroy()
		RT.teardown()
		Config.Set({ renderMode = "Default" })
		return false
	end
	RT.image = newImage
	RT.width, RT.height = w, h
	RT.imgW, RT.imgH = w * sc, h * sc
	local view = RT.picture
	if view then
		view.ImageContent = Content.fromObject(newImage)
	end
	RT.resetProgress()
	return true
end

----------------------------------------------------------------------------
-- INFO TEXT (the small line in the corner)
----------------------------------------------------------------------------

function RT.infoText(cfg: Types.Config, mode: string): string
	local threads = #RT.actors
	if RT.readyCount < threads or threads == 0 then
		return "Starting render threads..."
	end
	local text: string
	local st = RT.still
	local b = RT.bench
	if st then
		local phase = st.phase
		if phase == "start" then
			text = "Still render: preparing..." .. RT.textureStatusText(cfg)
		elseif phase == "render" then
			local samples = RT.minPasses()
			local elapsed = os.clock() - st.renderStart
			local eta = if samples > 0 then elapsed / samples * math.max(0, RT.passMaxSamples - samples) else 0
			text = ("Still  %dx%d  %d / %d samples  %s  [%d threads]"):format(
				RT.width,
				RT.height,
				samples,
				RT.passMaxSamples,
				if samples > 0 then "ETA " .. RT.fmtTime(eta) else "starting...",
				threads
			)
		elseif phase == "dump" then
			text = "Still: collecting the picture..."
		elseif phase == "post" then
			text = ("Still: finishing (denoise, glow, colour)  %d%%"):format(math.floor((st.postProgress or 0) * 100))
		else
			text = ("Still done  %dx%d  %d samples  took %s  [%d threads]"):format(
				st.w,
				st.h,
				st.samples,
				RT.fmtTime(st.elapsed or 0),
				threads
			)
		end
	elseif b then
		local percent = math.min(100, math.floor(RT.rowsDone / math.max(1, RT.height) * 100))
		text = ("Benchmark  %d thread%s  run %d/%d  %d%%"):format(
			b.counts[b.idx] or 0,
			if b.counts[b.idx] == 1 then "" else "s",
			math.min(b.run + 1, BENCH_RUNS),
			BENCH_RUNS,
			percent
		)
	elseif RT.isRealtimeFamily(cfg.renderEngine) then
		text = ("%s %s  %dx%d  block %s  %.0f fps  [%d threads]"):format(
			"Realtime",
			if mode == "PathTracing" then "path" else "ray",
			RT.width,
			RT.height,
			if not RT.rtMoving then "1" elseif RT.rtWide then ("%dx%d"):format(RT.rtBlock, RT.rtBlock // 2) else tostring(RT.rtBlock),
			RT.fpsSmooth,
			threads
		)
		if mode == "PathTracing" and not RT.rtMoving then
			text ..= ("  %d / %d samples"):format(RT.minPasses(), cfg.renderMaxSamples)
		end
		if RT.pipelineActive then
			text ..= ("  | denoise %d pass, picture %dx%d, %d post threads"):format(RT.postIters, RT.imgW, RT.imgH, #RT.postActors)
		end
		if #RT.probeActors > 0 then
			text ..= ("  | probes %d threads"):format(#RT.probeActors)
		end
		if #RT.emitterList > 0 and (cfg.renderNeonNEE or cfg.renderFog) then
			text ..= ("  | %d lights"):format(#RT.emitterList) -- v13.4: Neon parts and light objects
		end
	elseif mode == "PathTracing" then
		-- The picture is as clean as its slowest worker.
		text = ("Path tracing  %dx%d  %d / %d samples  [%d threads]"):format(
			RT.width,
			RT.height,
			RT.minPasses(),
			cfg.renderMaxSamples,
			threads
		)
	else
		local percent = math.min(100, math.floor(RT.rowsDone / math.max(1, RT.height) * 100))
		text = ("Ray tracing  %dx%d  %d%%  [%d threads]"):format(RT.width, RT.height, percent, threads)
	end
	text ..= RT.textureStatusText(cfg)
	return text
end

function RT.updateInfo(cfg: Types.Config, mode: string)
	local label = RT.infoLabel
	if not label then
		return
	end
	label.Visible = cfg.renderShowInfo or RT.still ~= nil or RT.bench ~= nil
	if label.Visible then
		label.Text = RT.infoText(cfg, mode)
	end
end

return RT
