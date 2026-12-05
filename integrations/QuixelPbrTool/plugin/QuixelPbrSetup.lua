-- QuixelPbrSetup (Studio plugin) for RayPartTracer v14.7
-- Select MeshParts (or a Model / Folder that contains them), type the uploaded image IDs, press "Apply".
-- It creates / updates a SurfaceAppearance on every MeshPart, sets CollisionFidelity and the attribute PbrTileStuds.
-- Install: save this file as  QuixelPbrSetup.lua  in your Studio Plugins folder (Studio > Plugins > Plugins Folder), restart Studio.
-- Not run in Studio when it was written: test on ONE MeshPart first (Ctrl+Z undoes the whole Apply).

local Selection = game:GetService("Selection")
local ChangeHistoryService = game:GetService("ChangeHistoryService")
local InsertService = game:GetService("InsertService")

local MAPS = { "ColorMap", "NormalMap", "RoughnessMap", "MetalnessMap" }

-- words accepted in the paste box (left side of "name = id")
local ALIASES = {
	colormap = "ColorMap", color = "ColorMap", albedo = "ColorMap", basecolor = "ColorMap", diffuse = "ColorMap",
	normalmap = "NormalMap", normal = "NormalMap",
	roughnessmap = "RoughnessMap", roughness = "RoughnessMap",
	metalnessmap = "MetalnessMap", metalness = "MetalnessMap", metallic = "MetalnessMap",
	tile = "Tile", tilestuds = "Tile", pbrtilestuds = "Tile",
}

local COLLISION = {
	Enum.CollisionFidelity.Default,
	Enum.CollisionFidelity.PreciseConvexDecomposition,
	Enum.CollisionFidelity.Hull,
	Enum.CollisionFidelity.Box,
}
local collisionIndex = 1

---------------------------------------------------------------- helpers

local function trim(text: string): string
	return string.match(text, "^%s*(.-)%s*$") or ""
end

-- "123", "rbxassetid://123", "http://www.roblox.com/asset/?id=123", "https://create.roblox.com/store/asset/123/Name"
-- returns (assetUrl) or (nil, nil) for empty text or (nil, errorText) for text without a number
local function parseId(text: string): (string?, string?)
	text = trim(text)
	if text == "" then
		return nil, nil
	end
	local digits = string.match(text, "^(%d+)$")
		or string.match(text, "rbxassetid://(%d+)")
		or string.match(text, "[?&]id=(%d+)")
		or string.match(text, "/asset/(%d+)")
		or string.match(text, "/store/asset/(%d+)")
	if not digits then
		return nil, "no asset ID in '" .. text .. "'"
	end
	return "rbxassetid://" .. digits, nil
end

local function collectMeshParts(): { MeshPart }
	local list: { MeshPart } = {}
	local seen: { [Instance]: boolean } = {}
	local function add(inst: Instance)
		if inst:IsA("MeshPart") and not seen[inst] then
			seen[inst] = true
			table.insert(list, inst)
		end
	end
	for _, inst in Selection:Get() do
		add(inst)
		for _, descendant in inst:GetDescendants() do
			add(descendant)
		end
	end
	return list
end

---------------------------------------------------------------- UI

local theme = settings().Studio.Theme
local function color(guide: Enum.StudioStyleGuideColor): Color3
	return theme:GetColor(guide)
end

local info = DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Right, false, false, 340, 560, 300, 380)
local widget = plugin:CreateDockWidgetPluginGui("QuixelPbrSetup", info)
widget.Title = "Quixel PBR Setup"

local toolbar = plugin:CreateToolbar("RayPartTracer")
local toggleButton = toolbar:CreateButton("QuixelPbrSetup", "Apply Quixel PBR maps to MeshParts", "", "Quixel PBR")
toggleButton.ClickableWhenViewportHidden = true
toggleButton.Click:Connect(function()
	widget.Enabled = not widget.Enabled
end)
widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	toggleButton:SetActive(widget.Enabled)
end)

local root = Instance.new("ScrollingFrame")
root.Size = UDim2.fromScale(1, 1)
root.BackgroundColor3 = color(Enum.StudioStyleGuideColor.MainBackground)
root.BorderSizePixel = 0
root.ScrollBarThickness = 8
root.AutomaticCanvasSize = Enum.AutomaticSize.Y
root.CanvasSize = UDim2.new()
root.Parent = widget

local layout = Instance.new("UIListLayout")
layout.Padding = UDim.new(0, 6)
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.Parent = root

local padding = Instance.new("UIPadding")
padding.PaddingLeft = UDim.new(0, 8)
padding.PaddingRight = UDim.new(0, 8)
padding.PaddingTop = UDim.new(0, 8)
padding.PaddingBottom = UDim.new(0, 8)
padding.Parent = root

local order = 0
local function nextOrder(): number
	order += 1
	return order
end

local function makeLabel(text: string, bold: boolean?): TextLabel
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.new(1, 0, 0, 0)
	label.AutomaticSize = Enum.AutomaticSize.Y
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextWrapped = true
	label.Font = if bold then Enum.Font.SourceSansBold else Enum.Font.SourceSans
	label.TextSize = 16
	label.TextColor3 = color(Enum.StudioStyleGuideColor.MainText)
	label.Text = text
	label.LayoutOrder = nextOrder()
	label.Parent = root
	return label
end

local function makeBox(placeholder: string, height: number?, multiline: boolean?): TextBox
	local box = Instance.new("TextBox")
	box.Size = UDim2.new(1, 0, 0, height or 26)
	box.BackgroundColor3 = color(Enum.StudioStyleGuideColor.InputFieldBackground)
	box.BorderColor3 = color(Enum.StudioStyleGuideColor.InputFieldBorder)
	box.TextColor3 = color(Enum.StudioStyleGuideColor.MainText)
	box.PlaceholderText = placeholder
	box.PlaceholderColor3 = color(Enum.StudioStyleGuideColor.DimmedText)
	box.Font = Enum.Font.SourceSans
	box.TextSize = 16
	box.TextXAlignment = Enum.TextXAlignment.Left
	box.TextYAlignment = if multiline then Enum.TextYAlignment.Top else Enum.TextYAlignment.Center
	box.ClearTextOnFocus = false
	box.MultiLine = multiline == true
	box.TextWrapped = multiline == true
	box.Text = ""
	box.LayoutOrder = nextOrder()
	box.Parent = root
	return box
end

local function makeButton(text: string, onClick: () -> ()): TextButton
	local button = Instance.new("TextButton")
	button.Size = UDim2.new(1, 0, 0, 30)
	button.BackgroundColor3 = color(Enum.StudioStyleGuideColor.Button)
	button.BorderColor3 = color(Enum.StudioStyleGuideColor.ButtonBorder)
	button.TextColor3 = color(Enum.StudioStyleGuideColor.ButtonText)
	button.Font = Enum.Font.SourceSansBold
	button.TextSize = 16
	button.Text = text
	button.LayoutOrder = nextOrder()
	button.Parent = root
	button.Activated:Connect(onClick)
	return button
end

makeLabel("Easy way: drag a Quixel folder onto QuixelDrop.bat, drag the .rbxmx it writes into Studio, select that folder + your MeshParts, press APPLY TEMPLATE (bottom).", true)
makeLabel("Manual way: select MeshParts, type the uploaded image IDs below (empty = leave as it is), press APPLY typed IDs.")

local fields: { [string]: TextBox } = {}
for _, key in MAPS do
	makeLabel(key)
	fields[key] = makeBox("asset ID, rbxassetid://... or link")
end

makeLabel("PbrTileStuds (studs per texture tile; empty = do not change)")
local tileBox = makeBox("e.g. 7")

local collisionButton: TextButton
collisionButton = makeButton("CollisionFidelity: " .. COLLISION[collisionIndex].Name .. "  (click to change)", function()
	collisionIndex = collisionIndex % #COLLISION + 1
	collisionButton.Text = "CollisionFidelity: " .. COLLISION[collisionIndex].Name .. "  (click to change)"
end)

local status = makeLabel("Ready.")

local function setStatus(text: string, isError: boolean?)
	status.Text = text
	status.TextColor3 = if isError then Color3.fromRGB(220, 80, 80) else color(Enum.StudioStyleGuideColor.MainText)
end

---------------------------------------------------------------- actions

local function applyToSelection()
	local parts = collectMeshParts()
	if #parts == 0 then
		setStatus("Select at least one MeshPart (or a Model that contains MeshParts) first.", true)
		return
	end

	local ids: { [string]: string } = {}
	for _, key in MAPS do
		local url, err = parseId(fields[key].Text)
		if err then
			setStatus(key .. ": " .. err, true)
			return
		end
		if url then
			ids[key] = url
		end
	end

	local tile: number? = nil
	local tileText = trim(tileBox.Text)
	if tileText ~= "" then
		tile = tonumber(tileText)
		if not tile or tile <= 0 then
			setStatus("PbrTileStuds must be a number above 0.", true)
			return
		end
	end

	ChangeHistoryService:SetWaypoint("Quixel PBR: before")
	local created, updated = 0, 0
	for _, part in parts do
		local appearance = part:FindFirstChildOfClass("SurfaceAppearance")
		if appearance then
			updated += 1
		else
			appearance = Instance.new("SurfaceAppearance")
			appearance.Parent = part
			created += 1
		end
		for key, url in ids do
			(appearance :: any)[key] = url
		end
		part.CollisionFidelity = COLLISION[collisionIndex]
		if tile then
			part:SetAttribute("PbrTileStuds", tile)
		end
	end
	ChangeHistoryService:SetWaypoint("Quixel PBR: after")

	local missing = {}
	for _, key in MAPS do
		if not ids[key] then
			table.insert(missing, key)
		end
	end
	local text = ("%d MeshPart: %d SurfaceAppearance created, %d updated."):format(#parts, created, updated)
	if #missing > 0 then
		text ..= "  Not set this time: " .. table.concat(missing, ", ") .. "."
	end
	text ..= "\nIn RayPartTracer turn on renderPbr (needs renderTextures) or use the Ultra preset, and Game Settings > Security > Allow Mesh & Image APIs."
	setStatus(text)
end

-- Template from QuixelDrop: a Folder "<asset>_PBR" (SurfaceAppearance + NumberValue PbrTileStuds, made from the .rbxmx the
-- program writes). Select it TOGETHER with the MeshParts (or Models) it should go to, then press the button.
local function applyTemplate()
	local template: SurfaceAppearance? = nil
	local tileValue: number? = nil
	local targets: { MeshPart } = {}
	local seen: { [Instance]: boolean } = {}
	local function addTarget(inst: Instance)
		if inst:IsA("MeshPart") and not seen[inst] then
			seen[inst] = true
			table.insert(targets, inst)
		end
	end
	for _, inst in Selection:Get() do
		local isTemplate = false
		if inst:IsA("SurfaceAppearance") then
			template = inst
			isTemplate = true
		elseif inst:IsA("Folder") and inst:FindFirstChildOfClass("SurfaceAppearance") and not inst:FindFirstChildWhichIsA("MeshPart", true) then
			template = inst:FindFirstChildOfClass("SurfaceAppearance")
			local number = inst:FindFirstChild("PbrTileStuds")
			if number and number:IsA("NumberValue") then
				tileValue = number.Value
			end
			isTemplate = true
		end
		if not isTemplate then
			addTarget(inst)
			for _, descendant in inst:GetDescendants() do
				addTarget(descendant)
			end
		end
	end
	if not template then
		setStatus("Select the '<asset>_PBR' folder (or a SurfaceAppearance) together with the MeshParts.", true)
		return
	end
	if #targets == 0 then
		setStatus("Also select the MeshParts (or Models) that should get this SurfaceAppearance.", true)
		return
	end
	local tileText = trim(tileBox.Text)
	if tileText ~= "" then
		tileValue = tonumber(tileText) or tileValue -- the box wins when it holds a number
	end

	ChangeHistoryService:SetWaypoint("Quixel PBR template: before")
	for _, part in targets do
		local old = part:FindFirstChildOfClass("SurfaceAppearance")
		if old then
			old:Destroy()
		end
		template:Clone().Parent = part
		part.CollisionFidelity = COLLISION[collisionIndex]
		if tileValue then
			part:SetAttribute("PbrTileStuds", tileValue)
		end
	end
	ChangeHistoryService:SetWaypoint("Quixel PBR template: after")
	setStatus(("Applied '%s' to %d MeshPart(s)%s."):format(template.Parent and template.Parent.Name or "SurfaceAppearance", #targets, if tileValue then (", PbrTileStuds = " .. tostring(tileValue)) else ""))
end

local function readFromSelection()
	for _, part in collectMeshParts() do
		local appearance = part:FindFirstChildOfClass("SurfaceAppearance")
		if appearance then
			for _, key in MAPS do
				fields[key].Text = (appearance :: any)[key]
			end
			local attr = part:GetAttribute("PbrTileStuds")
			tileBox.Text = if typeof(attr) == "number" then tostring(attr) else ""
			setStatus("Read the fields from " .. part:GetFullName() .. ".")
			return
		end
	end
	setStatus("No selected MeshPart has a SurfaceAppearance.", true)
end

---------------------------------------------------------------- auto import of the QuixelDrop file
-- QuixelDrop writes a Folder "<asset>_PBR" with a SurfaceAppearance, NumberValue PbrTileStuds and NumberValue ModelAssetId.
-- When such a folder is dropped into the Workspace this loads the uploaded model, puts the SurfaceAppearance on every
-- MeshPart, sets CollisionFidelity / PbrTileStuds and places the model in front of the camera.
local autoEnabled = true
local autoButton: TextButton
autoButton = makeButton("Auto-build dropped QuixelDrop files: ON  (click to change)", function()
	autoEnabled = not autoEnabled
	autoButton.Text = "Auto-build dropped QuixelDrop files: " .. (if autoEnabled then "ON" else "OFF") .. "  (click to change)"
end)
local scaleBox
makeLabel("Model scale after loading (1 = as uploaded; Quixel units may need e.g. 0.01 or 3.5)")
scaleBox = makeBox("1")

local function buildFromFolder(folder: Folder)
	if folder:GetAttribute("QuixelDone") then
		return
	end
	local template = folder:FindFirstChildOfClass("SurfaceAppearance")
	local idValue = folder:FindFirstChild("ModelAssetId")
	if not template or not (idValue and idValue:IsA("NumberValue")) then
		return -- a texture-only template: use APPLY TEMPLATE
	end
	folder:SetAttribute("QuixelDone", true)
	setStatus("Loading model " .. tostring(idValue.Value) .. " ...")

	local ok, loaded = pcall(function()
		return InsertService:LoadAsset(idValue.Value)
	end)
	if not ok or not loaded then
		folder:SetAttribute("QuixelDone", nil)
		setStatus("Could not load the model (" .. tostring(loaded) .. "). It may still be in moderation, or belongs to another account. Try again later: drag the file in again.", true)
		return
	end

	local tileNumber = folder:FindFirstChild("PbrTileStuds")
	local tile = if tileNumber and tileNumber:IsA("NumberValue") then tileNumber.Value else nil
	local scale = tonumber(trim(scaleBox.Text)) or 1

	ChangeHistoryService:SetWaypoint("Quixel PBR build: before")
	local model = loaded :: Model
	model.Name = (string.gsub(folder.Name, "_PBR$", ""))
	model.Parent = workspace
	local count = 0
	for _, descendant in model:GetDescendants() do
		if descendant:IsA("MeshPart") then
			local old = descendant:FindFirstChildOfClass("SurfaceAppearance")
			if old then
				old:Destroy()
			end
			template:Clone().Parent = descendant
			descendant.CollisionFidelity = COLLISION[collisionIndex]
			if tile then
				descendant:SetAttribute("PbrTileStuds", tile)
			end
			count += 1
		end
	end
	if scale > 0 and scale ~= 1 then
		pcall(function()
			model:ScaleTo(scale)
		end)
	end
	local camera = workspace.CurrentCamera
	if camera then
		pcall(function()
			model:MoveTo(camera.CFrame.Position + camera.CFrame.LookVector * 25)
		end)
	end
	ChangeHistoryService:SetWaypoint("Quixel PBR build: after")
	Selection:Set({ model })
	setStatus(("Built '%s': %d MeshPart(s) got the SurfaceAppearance%s. If it looks too big / small, change the scale box and drag the file in again."):format(
		model.Name, count, if tile then (", PbrTileStuds = " .. tostring(tile)) else ""))
end

workspace.DescendantAdded:Connect(function(inst)
	if autoEnabled and inst:IsA("Folder") and string.match(inst.Name, "_PBR$") then
		task.delay(0.5, function()
			if inst.Parent then
				buildFromFolder(inst)
			end
		end)
	end
end)

-- paste box: lines like "ColorMap=123", "Albedo 123", "tile = 7"
makeLabel("Or paste a block of lines (name = id) and press 'Fill fields':")
local pasteBox = makeBox("ColorMap=123456\nNormalMap=123457\nRoughnessMap=123458\nTile=7", 90, true)

local function fillFromPaste()
	local filled = 0
	for line in string.gmatch(pasteBox.Text, "[^\r\n]+") do
		local name, value = string.match(line, "^%s*([%a_]+)%s*[=:%s]%s*(.-)%s*$")
		local key = name and ALIASES[string.lower(name)]
		if key and value and value ~= "" then
			if key == "Tile" then
				tileBox.Text = value
			else
				fields[key].Text = value
			end
			filled += 1
		end
	end
	setStatus(if filled > 0 then ("Filled %d field(s)."):format(filled) else "No line understood. Use  name = id  per line.", filled == 0)
end

makeButton("Fill fields from pasted lines", fillFromPaste)
makeButton("Read from selected MeshPart", readFromSelection)
makeButton("APPLY TEMPLATE (folder from QuixelDrop + MeshParts)", applyTemplate)
makeButton("APPLY typed IDs to selection", applyToSelection)

---------------------------------------------------------------- v14.5: import from files, NO API key
-- QuixelDrop_NoKey.bat (python quixel_drop.py --plugin) writes a folder "<asset>_plugin" with the mesh (.obj), the maps
-- (.rgba = raw pixels) and a .txt with the tile size. This section lets you pick those files in Studio and builds the
-- model: it reads the .obj into an EditableMesh, the .rgba files into EditableImages, uploads them with
-- AssetService:CreateAssetAsync (beta: Studio > File > Beta Features > "CreateAssetAsync Luau API") and creates a MeshPart with
-- a SurfaceAppearance. NOT run in Studio when it was written: the API names come from the Roblox docs and may have changed.
-- If the upload is refused it still builds a local copy (not saved with the place) and says so.
local StudioService = game:GetService("StudioService")
local AssetService = game:GetService("AssetService")

local STR = {
	en = {
		help = "No API key: run QuixelDrop_NoKey.bat on a Quixel folder, then press the button and select ALL files inside the '<asset>_plugin' folder (the .obj, the .rgba maps, the .txt).",
		pick = "PICK FILES AND BUILD",
		flip = "Flip faces (if the model looks inside out): ",
		flipV = "Flip texture V (if the texture is upside down): ",
		upload = "Upload to Roblox (keeps it in the place): ",
		maxTris = "Max triangles in total (a bigger mesh is cut into parts of 15000)",
		lang = "Language: ",
		on = "ON",
		off = "OFF",
		noPrompt = "Could not open the file dialog: ",
		nothing = "No file was selected.",
		noObj = "There is no .obj in the selection. In Quixel Bridge set the mesh format to OBJ and run QuixelDrop_NoKey.bat again.",
		reading = "Reading the mesh ...",
		parsing = "Reading the mesh: %d lines ...",
		tooBig = "The mesh has more than %d triangles. Download a lower LOD in Quixel Bridge (or raise the limit above).",
		empty = "The .obj has no triangles.",
		building = "Building the EditableMesh: %d triangles ...",
		uploading = "Uploading %s ...",
		uploadFail = "Upload of %s failed (%s). Is the beta 'CreateAssetAsync Luau API' on? A local copy is used instead (not saved with the place).",
		meshFail = "Could not make the MeshPart: %s",
		built = "Built '%s': %d triangles, %d map(s)%s. Scale box: %s. Ctrl+Z undoes it.",
		uploadedNote = ", uploaded to Roblox",
		localNote = ", LOCAL ONLY",
		badImage = "%s is not a valid .rgba file (made by QuixelDrop_NoKey.bat).",
	},
	th = {
		help = "ไม่ใช้ API key: รัน QuixelDrop_NoKey.bat กับโฟลเดอร์ Quixel แล้วกดปุ่มนี้ เลือกไฟล์ทั้งหมดในโฟลเดอร์ '<asset>_plugin' (.obj, แผนที่ .rgba และ .txt)",
		pick = "เลือกไฟล์และสร้างโมเดล",
		flip = "กลับด้านหน้า (ถ้าโมเดลดูเหมือนกลับใน): ",
		flipV = "กลับแกน V ของเท็กซ์เจอร์ (ถ้าลายกลับหัว): ",
		upload = "อัปโหลดขึ้น Roblox (เก็บไว้ในเกม): ",
		maxTris = "จำนวนสามเหลี่ยมสูงสุดรวม (เมชใหญ่จะถูกแบ่งเป็นชิ้นละ 15000)",
		lang = "ภาษา: ",
		on = "เปิด",
		off = "ปิด",
		noPrompt = "เปิดหน้าต่างเลือกไฟล์ไม่ได้: ",
		nothing = "ไม่ได้เลือกไฟล์",
		noObj = "ในไฟล์ที่เลือกไม่มี .obj ใน Quixel Bridge ให้ตั้งรูปแบบเมชเป็น OBJ แล้วรัน QuixelDrop_NoKey.bat ใหม่",
		reading = "กำลังอ่านเมช ...",
		parsing = "กำลังอ่านเมช: %d บรรทัด ...",
		tooBig = "เมชมีสามเหลี่ยมเกิน %d ดาวน์โหลด LOD ที่ต่ำกว่าใน Quixel Bridge (หรือเพิ่มขีดจำกัดข้างบน)",
		empty = "ไฟล์ .obj ไม่มีสามเหลี่ยม",
		building = "กำลังสร้าง EditableMesh: %d สามเหลี่ยม ...",
		uploading = "กำลังอัปโหลด %s ...",
		uploadFail = "อัปโหลด %s ไม่สำเร็จ (%s) เปิดเบต้า 'CreateAssetAsync Luau API' แล้วหรือยัง ตอนนี้ใช้ฉบับในเครื่องแทน (ไม่ถูกบันทึกไปกับเกม)",
		meshFail = "สร้าง MeshPart ไม่ได้: %s",
		built = "สร้าง '%s' แล้ว: %d สามเหลี่ยม, %d แผนที่%s สเกล: %s กด Ctrl+Z เพื่อยกเลิก",
		uploadedNote = ", อัปโหลดขึ้น Roblox แล้ว",
		localNote = ", ใช้ได้เฉพาะในเครื่อง",
		badImage = "%s ไม่ใช่ไฟล์ .rgba ที่ถูกต้อง (สร้างจาก QuixelDrop_NoKey.bat)",
	},
}
local LANGS = { "en", "th" }
local langIndex = 1
do
	local saved = plugin:GetSetting("QuixelPbrLang")
	for i, code in LANGS do
		if code == saved then
			langIndex = i
		end
	end
end

local function L(key: string): string
	return STR[LANGS[langIndex]][key] or STR.en[key] or key
end

local refreshers: { () -> () } = {}
local topOrder = -1000
local function top(instance: any): any
	instance.LayoutOrder = topOrder -- these widgets go to the top of the panel
	topOrder += 1
	return instance
end

local flipFaces, flipV, doUpload = false, true, true
local maxTrisValue = 100000 -- TOTAL triangles of the model; it is cut into parts of CHUNK_TRIS each
local CHUNK_TRIS = 15000 -- one EditableMesh holds at most 20000 triangles / 60000 vertices (Roblox limit); 15000 triangles use at most 45000 vertices

local function makeToggle(key: string, initial: boolean, onChange: (boolean) -> ()): TextButton
	local state = initial
	local button: TextButton
	local function refresh()
		button.Text = L(key) .. (if state then L("on") else L("off"))
	end
	button = makeButton("", function()
		state = not state
		onChange(state)
		refresh()
	end)
	table.insert(refreshers, refresh)
	refresh()
	return top(button)
end

local function parseObj(text: string, scale: number, flipVCoord: boolean, flip: boolean, maxTris: number)
	local verts: { Vector3 } = {}
	local uvs: { Vector2 } = {}
	local normals: { Vector3 } = {}
	local tris: { number } = {} -- 9 numbers per triangle: v1,t1,n1, v2,t2,n2, v3,t3,n3 (0 = none)
	local triCount = 0
	local lineCount = 0
	for line in string.gmatch(text, "[^\r\n]+") do
		lineCount += 1
		if lineCount % 40000 == 0 then
			setStatus(string.format(L("parsing"), lineCount))
			task.wait()
		end
		local tag = string.sub(line, 1, 2)
		if tag == "v " then
			local x, y, z = string.match(line, "^v%s+(%S+)%s+(%S+)%s+(%S+)")
			local nx, ny, nz = tonumber(x), tonumber(y), tonumber(z)
			if nx and ny and nz then
				table.insert(verts, Vector3.new(nx * scale, ny * scale, nz * scale))
			end
		elseif tag == "vt" then
			local u, v = string.match(line, "^vt%s+(%S+)%s+(%S+)")
			local nu, nv = tonumber(u), tonumber(v)
			if nu and nv then
				table.insert(uvs, Vector2.new(nu, if flipVCoord then 1 - nv else nv))
			end
		elseif tag == "vn" then
			local x, y, z = string.match(line, "^vn%s+(%S+)%s+(%S+)%s+(%S+)")
			local nx, ny, nz = tonumber(x), tonumber(y), tonumber(z)
			if nx and ny and nz then
				table.insert(normals, Vector3.new(nx, ny, nz))
			end
		elseif tag == "f " then
			local refs: { { number } } = {}
			for token in string.gmatch(string.sub(line, 3), "%S+") do
				local a, b, c = string.match(token, "^(-?%d+)/?(-?%d*)/?(-?%d*)")
				local ia, ib, ic = tonumber(a), tonumber(b), tonumber(c)
				if ia then
					if ia < 0 then
						ia = #verts + ia + 1
					end
					if ib and ib < 0 then
						ib = #uvs + ib + 1
					end
					if ic and ic < 0 then
						ic = #normals + ic + 1
					end
					table.insert(refs, { ia, ib or 0, ic or 0 })
				end
			end
			for i = 2, #refs - 1 do -- a polygon becomes a fan of triangles
				local r1, r2, r3 = refs[1], refs[i], refs[i + 1]
				if flip then
					r2, r3 = r3, r2
				end
				for _, r in { r1, r2, r3 } do
					table.insert(tris, r[1])
					table.insert(tris, r[2])
					table.insert(tris, r[3])
				end
				triCount += 1
			end
			if triCount > maxTris then
				return nil, "tooBig"
			end
		end
	end
	return { verts = verts, uvs = uvs, normals = normals, tris = tris, count = triCount }
end

-- cuts the triangles into groups of at most chunkTris, always at the median of the longest side, so every group is a compact block
local function splitTriangles(data: any, chunkTris: number): { { number } }
	local all: { number } = {}
	for t = 0, data.count - 1 do
		all[t + 1] = t
	end
	if data.count <= chunkTris then
		return { all }
	end
	local verts, tris = data.verts, data.tris
	local centers: { Vector3 } = {} -- centers[t + 1] = middle of triangle t
	for t = 0, data.count - 1 do
		local o = t * 9
		local p1, p2, p3 = verts[tris[o + 1]], verts[tris[o + 4]], verts[tris[o + 7]]
		centers[t + 1] = if p1 and p2 and p3 then (p1 + p2 + p3) / 3 else Vector3.zero
	end
	local chunks: { { number } } = {}
	local function split(list: { number })
		if #list <= chunkTris then
			table.insert(chunks, list)
			return
		end
		local lo = Vector3.one * math.huge
		local hi = -lo
		for _, t in list do
			local p = centers[t + 1]
			lo = lo:Min(p)
			hi = hi:Max(p)
		end
		local extent = hi - lo
		local axis = "X"
		if extent.Y > (extent :: any)[axis] then
			axis = "Y"
		end
		if extent.Z > (extent :: any)[axis] then
			axis = "Z"
		end
		table.sort(list, function(x, y)
			return (centers[x + 1] :: any)[axis] < (centers[y + 1] :: any)[axis]
		end)
		local mid = #list // 2
		local left = table.move(list, 1, mid, 1, {})
		local right = table.move(list, mid + 1, #list, 1, {})
		task.wait()
		split(left)
		split(right)
	end
	split(all)
	return chunks
end

-- builds one EditableMesh from the triangles in `list` (0-based triangle numbers); returns it and the corners of its bounding box
local function buildEditableMesh(data: any, list: { number }): (any, Vector3, Vector3)
	local mesh = AssetService:CreateEditableMesh()
	local vid: { any } = {}
	local uid: { any } = {}
	local nid: { any } = {}
	local lo = Vector3.one * math.huge
	local hi = -lo
	local verts, uvs, normals, tris = data.verts, data.uvs, data.normals, data.tris
	local function vertex(i: number): any
		local id = vid[i]
		if id == nil then
			local position = verts[i]
			if position == nil then
				return nil
			end
			id = mesh:AddVertex(position)
			vid[i] = id
			lo = lo:Min(position)
			hi = hi:Max(position)
		end
		return id
	end
	local function uv(i: number): any
		local id = uid[i]
		if id == nil and i > 0 and uvs[i] ~= nil then
			id = mesh:AddUV(uvs[i])
			uid[i] = id
		end
		return id
	end
	local function normal(i: number): any
		local id = nid[i]
		if id == nil and i > 0 and normals[i] ~= nil then
			id = mesh:AddNormal(normals[i])
			nid[i] = id
		end
		return id
	end
	for n, t in list do
		local o = t * 9
		local v1, v2, v3 = vertex(tris[o + 1]), vertex(tris[o + 4]), vertex(tris[o + 7])
		if v1 and v2 and v3 then
			local face = mesh:AddTriangle(v1, v2, v3)
			local u1, u2, u3 = uv(tris[o + 2]), uv(tris[o + 5]), uv(tris[o + 8])
			if u1 and u2 and u3 then
				mesh:SetFaceUVs(face, { u1, u2, u3 })
			end
			local n1, n2, n3 = normal(tris[o + 3]), normal(tris[o + 6]), normal(tris[o + 9])
			if n1 and n2 and n3 then
				mesh:SetFaceNormals(face, { n1, n2, n3 })
			end
		end
		if n % 5000 == 0 then
			task.wait()
		end
	end
	return mesh, lo, hi
end

-- .rgba = 'RPT1', width (uint32), height (uint32), width*height*4 bytes (written by quixel_drop.py --plugin)
local function readRgba(file: any): any?
	local okRead, raw = pcall(function()
		return file:GetBinaryContents()
	end)
	if not okRead or type(raw) ~= "string" or #raw < 12 or string.sub(raw, 1, 4) ~= "RPT1" then
		return nil
	end
	local source = buffer.fromstring(raw)
	local width, height = buffer.readu32(source, 4), buffer.readu32(source, 8)
	if width < 1 or height < 1 or buffer.len(source) < 12 + width * height * 4 then
		return nil
	end
	local pixels = buffer.create(width * height * 4)
	buffer.copy(pixels, 0, source, 12, width * height * 4)
	local image = AssetService:CreateEditableImage({ Size = Vector2.new(width, height) })
	image:WritePixelsBuffer(Vector2.zero, Vector2.new(width, height), pixels)
	return image
end

-- uploads an EditableMesh / EditableImage. Returns the asset id, or nil and the reason.
local function uploadObject(object: any, assetType: EnumItem, name: string): (number?, string?)
	local ok, first, second = pcall(function()
		return AssetService:CreateAssetAsync(object, assetType, { Name = name, Description = "RayPartTracer Quixel import" })
	end)
	if not ok then
		return nil, tostring(first)
	end
	if typeof(first) == "EnumItem" then -- (result, assetId)
		if first == Enum.CreateAssetResult.Success and second then
			return tonumber(second), nil
		end
		return nil, tostring(first)
	end
	if type(first) == "number" then
		return first, nil
	end
	if type(first) == "table" then
		return tonumber((first :: any).AssetId or (first :: any).Id), nil
	end
	return nil, "unknown result " .. typeof(first)
end

local function importFromFiles()
	local okPrompt, picked = pcall(function()
		return StudioService:PromptImportFiles({ "obj", "rgba", "txt" })
	end)
	if not okPrompt then
		setStatus(L("noPrompt") .. tostring(picked), true)
		return
	end
	if typeof(picked) == "Instance" then
		picked = { picked }
	end
	if type(picked) ~= "table" or #picked == 0 then
		setStatus(L("nothing"))
		return
	end

	local objFile: any = nil
	local mapFiles: { [string]: any } = {}
	local tile: number? = nil
	for _, file in picked do
		local lower = string.lower(file.Name)
		if string.sub(lower, -4) == ".obj" then
			objFile = file
		elseif string.sub(lower, -5) == ".rgba" then
			for _, key in MAPS do
				if string.find(lower, string.lower(key), 1, true) then
					mapFiles[key] = file
				end
			end
		elseif string.sub(lower, -4) == ".txt" then
			local okText, text = pcall(function()
				return file:GetBinaryContents()
			end)
			if okText and type(text) == "string" then
				local value = string.match(text, "Tile=([%d%.]+)")
				tile = tonumber(value) or tile
			end
		end
	end
	if not objFile then
		setStatus(L("noObj"), true)
		return
	end
	local assetName = string.gsub(objFile.Name, "%.[Oo][Bb][Jj]$", "")
	local scale = tonumber(trim(scaleBox.Text)) or 1
	if scale <= 0 then
		scale = 1
	end

	setStatus(L("reading"))
	local okText, text = pcall(function()
		return objFile:GetBinaryContents()
	end)
	if not okText or type(text) ~= "string" then
		setStatus(tostring(text), true)
		return
	end
	local data, problem = parseObj(text, scale, flipV, flipFaces, maxTrisValue)
	if not data then
		setStatus(string.format(L("tooBig"), maxTrisValue), true)
		return
	end
	if data.count == 0 then
		setStatus(L("empty"), true)
		return
	end

	ChangeHistoryService:SetWaypoint("Quixel file import: before")
	local chunks = splitTriangles(data, CHUNK_TRIS)
	local meshes: { any } = {}
	local boundsMin: { Vector3 } = {}
	local boundsMax: { Vector3 } = {}
	for ci, list in chunks do
		local suffix = if #chunks > 1 then string.format(" (%d/%d)", ci, #chunks) else ""
		setStatus(string.format(L("building"), #list) .. suffix)
		local okMesh, mesh, lo, hi = pcall(buildEditableMesh, data, list)
		if not okMesh then
			setStatus(string.format(L("meshFail"), tostring(mesh)), true)
			return
		end
		meshes[ci], boundsMin[ci], boundsMax[ci] = mesh, lo, hi
	end
	local partsNote = if #meshes > 1 then string.format(", %d parts", #meshes) else ""
	local function partName(ci: number): string
		return if #meshes > 1 then string.format("%s_part%d", assetName, ci) else assetName
	end

	-- the maps
	local images: { [string]: any } = {}
	local mapCount = 0
	for key, file in mapFiles do
		local image = readRgba(file)
		if image then
			images[key] = image
			mapCount += 1
		else
			setStatus(string.format(L("badImage"), file.Name), true)
		end
	end

	-- upload (or keep local)
	local meshContents: { any } = {}
	local textureValues: { [string]: any } = {}
	local uploadedAll = false
	if doUpload then
		uploadedAll = true
		for ci, mesh in meshes do
			setStatus(string.format(L("uploading"), partName(ci) .. ".obj"))
			local meshId, meshReason = uploadObject(mesh, Enum.AssetType.Mesh, partName(ci))
			if meshId then
				meshContents[ci] = Content.fromUri("rbxassetid://" .. tostring(meshId))
			else
				uploadedAll = false
				setStatus(string.format(L("uploadFail"), partName(ci), tostring(meshReason)), true)
			end
		end
		for key, image in images do
			setStatus(string.format(L("uploading"), assetName .. "_" .. key))
			local imageId, imageReason = uploadObject(image, Enum.AssetType.Image, assetName .. "_" .. key)
			if imageId then
				textureValues[key] = "rbxassetid://" .. tostring(imageId)
			else
				uploadedAll = false
				setStatus(string.format(L("uploadFail"), key, tostring(imageReason)), true)
			end
		end
	end

	local function makeSurface(): any
		local surface = Instance.new("SurfaceAppearance")
		for key, image in images do
			local value = textureValues[key]
			if value then
				(surface :: any)[key] = value
			else
				pcall(function() -- local copy: the picture itself, not saved with the place
					(surface :: any)[key .. "Content"] = Content.fromObject(image)
				end)
			end
		end
		return surface
	end

	local model = Instance.new("Model")
	model.Name = assetName
	for ci, mesh in meshes do
		local content = meshContents[ci] or Content.fromObject(mesh)
		local okPart, part = pcall(function()
			return AssetService:CreateMeshPartAsync(content)
		end)
		if not okPart or not part then
			model:Destroy()
			setStatus(string.format(L("meshFail"), tostring(part)), true)
			return
		end
		part.Name = partName(ci)
		part.Anchored = true
		part.CollisionFidelity = COLLISION[collisionIndex]
		if tile then
			part:SetAttribute("PbrTileStuds", tile)
		end
		if #meshes > 1 then
			-- every part keeps its place in the whole model. Where the engine puts the mesh origin depends on PivotOffset:
			-- if it is set, the pivot is the mesh origin; if not, the part sits on the middle of its own bounding box.
			if part.PivotOffset.Position.Magnitude > 0.001 then
				part:PivotTo(CFrame.new(0, 0, 0))
			else
				part.Position = (boundsMin[ci] + boundsMax[ci]) / 2
			end
		end
		makeSurface().Parent = part
		part.Parent = model
	end
	model.Parent = workspace
	local camera = workspace.CurrentCamera
	if camera then
		pcall(function()
			model:MoveTo(camera.CFrame.Position + camera.CFrame.LookVector * 25)
		end)
	end
	ChangeHistoryService:SetWaypoint("Quixel file import: after")
	Selection:Set({ model })
	setStatus(
		string.format(
			L("built"),
			assetName,
			data.count,
			mapCount,
			(if doUpload and uploadedAll then L("uploadedNote") else L("localNote")) .. partsNote,
			tostring(scale)
		)
	)
end

do
	local help = top(makeLabel(L("help"), true))
	table.insert(refreshers, function()
		help.Text = L("help")
	end)
	local pickButton = top(makeButton(L("pick"), function()
		local ok, err = pcall(importFromFiles)
		if not ok then
			setStatus(tostring(err), true)
		end
	end))
	table.insert(refreshers, function()
		pickButton.Text = L("pick")
	end)
	-- the old status line is far down the panel: show the same message right under the button too
	local topStatus = top(makeLabel(""))
	local baseSetStatus = setStatus
	setStatus = function(text: string, isError: boolean?)
		baseSetStatus(text, isError)
		topStatus.Text = text
		topStatus.TextColor3 = if isError then Color3.fromRGB(220, 80, 80) else color(Enum.StudioStyleGuideColor.MainText)
	end
	makeToggle("upload", doUpload, function(value)
		doUpload = value
	end)
	makeToggle("flip", flipFaces, function(value)
		flipFaces = value
	end)
	makeToggle("flipV", flipV, function(value)
		flipV = value
	end)
	local trisLabel = top(makeLabel(L("maxTris")))
	table.insert(refreshers, function()
		trisLabel.Text = L("maxTris")
	end)
	local trisBox = top(makeBox("100000"))
	trisBox.Text = tostring(maxTrisValue)
	trisBox.FocusLost:Connect(function()
		maxTrisValue = math.max(100, math.floor(tonumber(trim(trisBox.Text)) or maxTrisValue))
		trisBox.Text = tostring(maxTrisValue)
	end)
	local langButton: TextButton
	langButton = top(makeButton("", function()
		langIndex = langIndex % #LANGS + 1
		plugin:SetSetting("QuixelPbrLang", LANGS[langIndex])
		for _, refresh in refreshers do
			refresh()
		end
	end))
	table.insert(refreshers, function()
		langButton.Text = L("lang") .. LANGS[langIndex]
	end)
	langButton.Text = L("lang") .. LANGS[langIndex]
end
