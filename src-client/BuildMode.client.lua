--[[
	BuildMode.client.lua - Category-based prefab hotbar.
	B = build mode. Top row = category tabs, bottom row = prefabs in category.
	1-4 = group buttons (press repeatedly to cycle prefabs in that folder). 5 = delete/remove mode. R = rotate.
	Prefabs scanned from ReplicatedStorage.Prefabs (subfolders = categories).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local GuiService = game:GetService("GuiService")

local BUILD_KEY = Enum.KeyCode.B
local ROTATE_KEY = Enum.KeyCode.R
local DEMOLISH_MODE_KEY = Enum.KeyCode.Five
local CATEGORY_PREV_KEY = Enum.KeyCode.Q
local CATEGORY_NEXT_KEY = Enum.KeyCode.E
local GHOST_TRANSPARENCY = 0.5
local RAYCAST_DISTANCE = 500
local FALLBACK_DISTANCE = 50
local GRID_SIZE = 1
local HOLD_TO_REMOVE_SEC = 1
local R_TAP_MAX_SEC = 0.25

local player = Players.LocalPlayer
local camera = Workspace.CurrentCamera
local gui = player:WaitForChild("PlayerGui")
local buildModeActive = false
local ghost = nil
local currentPrefabName = nil
local currentCategory = nil
local lastPlacePosition = nil
local lastPlaceNormal = nil
local ghostOffsetY = nil
local ghostRotationY = 0
local rKeyPressedAt = 0
local removeModeActive = false

-- Dynamically scan Prefabs folder: { categoryName = { "prefab1", "prefab2", ... }, ... }
-- Each subfolder = category; each Model/BasePart inside = prefab. No hardcoded names.
local function scanPrefabRegistry()
	local prefabsRoot = ReplicatedStorage:FindFirstChild("Prefabs")
	if not prefabsRoot then return {} end
	local registry = {}
	local categoryNames = {}
	for _, folder in ipairs(prefabsRoot:GetChildren()) do
		if not folder:IsA("Folder") then continue end
		local name = folder.Name
		local list = {}
		for _, child in ipairs(folder:GetChildren()) do
			if child:IsA("Model") or child:IsA("BasePart") then
				table.insert(list, child.Name)
			end
		end
		if #list > 0 then
			registry[name] = list
			table.insert(categoryNames, name)
		end
	end
	table.sort(categoryNames)
	return registry, categoryNames
end

local prefabRegistry = {}
local categoryOrder = {}
local categoryPrefabIndex = {} -- per-category prefab index (1-based); used by refreshRegistry and cycleCategoryGroup

local function refreshRegistry()
	prefabRegistry, categoryOrder = scanPrefabRegistry()
	if #categoryOrder > 0 and not currentCategory then
		currentCategory = categoryOrder[1]
	end
	if currentCategory and prefabRegistry[currentCategory] and #prefabRegistry[currentCategory] > 0 then
		if not currentPrefabName then
			currentPrefabName = prefabRegistry[currentCategory][1]
			categoryPrefabIndex[currentCategory] = 1
		end
	end
end

-- Resolve prefab name to instance (search all categories)
local function findPrefabByName(prefabsRoot, name)
	if not prefabsRoot or not name then return nil end
	for _, catName in ipairs(categoryOrder) do
		local folder = prefabsRoot:FindFirstChild(catName)
		if folder then
			local t = folder:FindFirstChild(name)
			if t then return t end
		end
	end
	return nil
end

local function getDefaultPrefabName()
	refreshRegistry()
	if #categoryOrder == 0 then return nil end
	local firstCat = categoryOrder[1]
	local list = prefabRegistry[firstCat]
	return (list and list[1]) or nil
end

local function destroyGhost()
	if ghost then ghost:Destroy() ghost = nil end
end

-- Cycle to next prefab in group 1-4; sets currentCategory and currentPrefabName
local function cycleCategoryGroup(groupNumber)
	if groupNumber < 1 or groupNumber > #categoryOrder then return end
	local catName = categoryOrder[groupNumber]
	local list = prefabRegistry[catName]
	if not list or #list == 0 then return end
	currentCategory = catName
	local idx = (categoryPrefabIndex[catName] or 0) % #list + 1
	categoryPrefabIndex[catName] = idx
	currentPrefabName = list[idx]
	destroyGhost()
	ghostOffsetY = nil
end

-- Keys 1-4 = group 1-4 (key 5 = remove mode)
local GROUP_KEYS = {
	[Enum.KeyCode.One] = 1, [Enum.KeyCode.Two] = 2, [Enum.KeyCode.Three] = 3, [Enum.KeyCode.Four] = 4,
}

local function getPrefab(prefabName)
	prefabName = prefabName or currentPrefabName
	if not prefabName or type(prefabName) ~= "string" then return nil end
	local prefabsRoot = ReplicatedStorage:FindFirstChild("Prefabs")
	if not prefabsRoot then return nil end
	return findPrefabByName(prefabsRoot, prefabName)
end

local function makeGhost()
	local template = getPrefab()
	if not template then return nil end
	local clone = template:Clone()
	clone.Name = "BuildModeGhost"
	local function setGhostProps(inst)
		if inst:IsA("BasePart") then
			inst.Anchored = true
			inst.CanCollide = false
			inst.Transparency = GHOST_TRANSPARENCY
		end
	end
	if clone:IsA("Model") then
		for _, desc in ipairs(clone:GetDescendants()) do setGhostProps(desc) end
		clone.PrimaryPart = clone.PrimaryPart or clone:FindFirstChildWhichIsA("BasePart")
	elseif clone:IsA("BasePart") then
		setGhostProps(clone)
	end
	clone.Parent = Workspace
	return clone
end

local function setBuildMode(active: boolean)
	if buildModeActive == active then return end
	buildModeActive = active
	if active then
		refreshRegistry()
		if not currentCategory and #categoryOrder > 0 then currentCategory = categoryOrder[1] end
		if not currentPrefabName then currentPrefabName = getDefaultPrefabName() end
		ghostRotationY = 0
	else
		destroyGhost()
		ghostOffsetY = nil
		ghostRotationY = 0
	end
end

local function snapToGrid(v: number): number
	return math.floor(v / GRID_SIZE + 0.5) * GRID_SIZE
end

local function getGhostBottomOffset(model)
	if not model or not model:IsA("Model") then return 0 end
	local part = model:FindFirstChildWhichIsA("BasePart", true)
	if not part then
		warn("[BuildMode] getGhostBottomOffset: no BasePart found in model", model.Name or "?")
		return 0
	end
	return part.Size.Y * 0.5
end

local function updateGhostPosition()
	if not buildModeActive or not ghost then return end
	if not camera then return end
	local mouseLocation = UserInputService:GetMouseLocation()
	local inset = GuiService:GetGuiInset()
	local viewportX = mouseLocation.X - inset.X
	local viewportY = mouseLocation.Y - inset.Y
	local ray = camera:ViewportPointToRay(viewportX, viewportY)
	local raycastParams = RaycastParams.new()
	local filterList = { ghost }
	if player.Character then table.insert(filterList, player.Character) end
	raycastParams.FilterDescendantsInstances = filterList
	raycastParams.FilterType = Enum.RaycastFilterType.Blacklist
	local result = Workspace:Raycast(ray.Origin, ray.Direction * RAYCAST_DISTANCE, raycastParams)
	local hitPos = result and result.Position or (ray.Origin + ray.Direction * FALLBACK_DISTANCE)
	local normal = result and result.Normal or Vector3.new(0, 1, 0)
	local snapX = snapToGrid(hitPos.X)
	local snapZ = snapToGrid(hitPos.Z)
	local hitPosition = Vector3.new(snapX, hitPos.Y, snapZ)
	local bottomOffset = getGhostBottomOffset(ghost)
	local pivotPos = hitPosition + Vector3.new(0, bottomOffset, 0)
	if ghostOffsetY == nil then ghostOffsetY = bottomOffset end
	lastPlacePosition = hitPosition
	lastPlaceNormal = normal
	local rotY = math.rad(ghostRotationY)
	local cf = CFrame.new(pivotPos) * CFrame.Angles(0, rotY, 0)
	if ghost:IsA("Model") then ghost:PivotTo(cf)
	elseif ghost:IsA("BasePart") then ghost.CFrame = cf end
end

local function getPlaceMachineAtRemote()
	local rem = ReplicatedStorage:FindFirstChild("PlaceMachineAt")
	return (rem and rem:IsA("RemoteEvent")) and rem or nil
end

local function tryPlaceGhost()
	if not buildModeActive or not ghost or not currentPrefabName then return end
	local rem = getPlaceMachineAtRemote()
	if not rem then return end
	local pivot = ghost:IsA("Model") and ghost:GetPivot() or ghost.CFrame
	rem:FireServer(currentPrefabName, pivot)
end

-- Hotbar: one row of 4 group buttons (1–4). Press same key to cycle prefabs in that folder. Centered at bottom.
local screenGui = Instance.new("ScreenGui")
screenGui.Name = "BuildModeHotbar"
screenGui.ResetOnSpawn = false
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

local HOTBAR_WIDTH = 700
local HOTBAR_HEIGHT = 60
local hotbarFrame = Instance.new("Frame")
hotbarFrame.Name = "Hotbar"
hotbarFrame.Size = UDim2.new(0, HOTBAR_WIDTH, 0, HOTBAR_HEIGHT)
hotbarFrame.Position = UDim2.new(0.5, -HOTBAR_WIDTH / 2, 1, -HOTBAR_HEIGHT - 8)
hotbarFrame.AnchorPoint = Vector2.new(0, 0)
hotbarFrame.BackgroundColor3 = Color3.fromRGB(28, 28, 30)
hotbarFrame.BorderSizePixel = 0
hotbarFrame.Visible = false
hotbarFrame.Parent = screenGui

local hotbarPadding = Instance.new("UIPadding")
hotbarPadding.PaddingTop = UDim.new(0, 6)
hotbarPadding.PaddingLeft = UDim.new(0, 8)
hotbarPadding.PaddingRight = UDim.new(0, 8)
hotbarPadding.PaddingBottom = UDim.new(0, 6)
hotbarPadding.Parent = hotbarFrame

local groupRow = Instance.new("Frame")
groupRow.Name = "GroupRow"
groupRow.Size = UDim2.new(1, 0, 1, 0)
groupRow.Position = UDim2.new(0, 0, 0, 0)
groupRow.BackgroundTransparency = 1
groupRow.Parent = hotbarFrame

local groupList = Instance.new("UIListLayout")
groupList.FillDirection = Enum.FillDirection.Horizontal
groupList.Padding = UDim.new(0, 6)
groupList.VerticalAlignment = Enum.VerticalAlignment.Center
groupList.HorizontalAlignment = Enum.HorizontalAlignment.Center
groupList.Parent = groupRow

-- Bottom hint bar: [F6] Editor | [B] Build | [F7] Debug | [F8] Inspector (always visible when not in build mode)
local hintBar = Instance.new("Frame")
hintBar.Name = "HintBar"
hintBar.Size = UDim2.new(0, 0, 0, 36)
hintBar.AutomaticSize = Enum.AutomaticSize.X
hintBar.Position = UDim2.new(0.5, 0, 1, -46)
hintBar.AnchorPoint = Vector2.new(0.5, 0)
hintBar.BackgroundTransparency = 1
hintBar.BorderSizePixel = 0
hintBar.Visible = true
hintBar.Parent = screenGui

local hintLayout = Instance.new("UIListLayout")
hintLayout.FillDirection = Enum.FillDirection.Horizontal
hintLayout.Padding = UDim.new(0, 8)
hintLayout.SortOrder = Enum.SortOrder.LayoutOrder
hintLayout.VerticalAlignment = Enum.VerticalAlignment.Center
hintLayout.Parent = hintBar

local debugActive = false

local function createHintLabel(name, text, order, parent)
	local lbl = Instance.new("TextLabel")
	lbl.Name = name
	lbl.Size = UDim2.new(0, 0, 0, 34)
	lbl.AutomaticSize = Enum.AutomaticSize.X
	lbl.BackgroundColor3 = Color3.fromRGB(40, 50, 60)
	lbl.BackgroundTransparency = 0.2
	lbl.BorderSizePixel = 0
	lbl.Text = "   " .. text .. "   "
	lbl.TextColor3 = Color3.fromRGB(210, 210, 210)
	lbl.TextSize = 15
	lbl.Font = Enum.Font.SourceSansSemibold
	lbl.LayoutOrder = order
	lbl.Parent = parent
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = lbl
	return lbl
end

local snifferHint = createHintLabel("SnifferHint", "[F5] Filter", 0, hintBar)
local buildHint = createHintLabel("BuildHint", "[B] Build", 1, hintBar)
local editorHint = createHintLabel("EditorHint", "[F6] Editor", 2, hintBar)
local debugHint = createHintLabel("DebugHint", "[F7] Debug", 3, hintBar)
local inspectorHint = createHintLabel("InspectorHint", "[F8] Inspector", 4, hintBar)

-- Rotate hint: shown IN build mode (above hotbar)
local rotateHint = Instance.new("TextLabel")
rotateHint.Name = "RotateHint"
rotateHint.Size = UDim2.new(0, 0, 0, 34)
rotateHint.AutomaticSize = Enum.AutomaticSize.X
rotateHint.Position = UDim2.new(0.5, 0, 1, -HOTBAR_HEIGHT - 46)
rotateHint.AnchorPoint = Vector2.new(0.5, 0)
rotateHint.BackgroundColor3 = Color3.fromRGB(40, 50, 60)
rotateHint.BackgroundTransparency = 0.2
rotateHint.BorderSizePixel = 0
rotateHint.Text = "   [R] Rotate   "
rotateHint.TextColor3 = Color3.fromRGB(210, 210, 210)
rotateHint.TextSize = 15
rotateHint.Font = Enum.Font.SourceSansSemibold
rotateHint.Visible = false
rotateHint.Parent = screenGui

local rotateHintCorner = Instance.new("UICorner")
rotateHintCorner.CornerRadius = UDim.new(0, 6)
rotateHintCorner.Parent = rotateHint

-- Debug toggle RemoteEvent (server creates it; client waits)
local toggleDebugRE = ReplicatedStorage:WaitForChild("ToggleDebugVisuals", 10)

-- Verbose event filter toggle (F5)
local verboseActive = false
local verboseRE = ReplicatedStorage:WaitForChild("ToggleVerboseEvents", 10)

local function updateFilterHint()
	snifferHint.Text = verboseActive and "   [F5] Filter (all)   " or "   [F5] Filter   "
	snifferHint.BackgroundColor3 = verboseActive and Color3.fromRGB(80, 50, 80) or Color3.fromRGB(40, 50, 60)
end

local function updateDebugHint()
	debugHint.Text = debugActive and "   [F7] Debug (on)   " or "   [F7] Debug   "
	debugHint.BackgroundColor3 = debugActive and Color3.fromRGB(50, 80, 50) or Color3.fromRGB(40, 50, 60)
end
updateDebugHint() -- set initial state

screenGui.Parent = gui

local COLOR_BTN = Color3.fromRGB(50, 50, 55)
local COLOR_BTN_SELECTED = Color3.fromRGB(70, 110, 170)
local COLOR_DELETE_BTN = Color3.fromRGB(60, 45, 45)
local COLOR_DELETE_BTN_ACTIVE = Color3.fromRGB(140, 60, 60)

-- Display name overrides for category buttons
local categoryDisplayNames = {
	Conveyors = "Toggle Conveyors",
	Inventory = "Toggle Storage",
	Machines = "Toggle Machines",
	Routing = "Toggle Routing",
}

local function getGroupButtonLabel(groupNumber)
	local catName = categoryOrder[groupNumber]
	if not catName or not prefabRegistry[catName] then return tostring(groupNumber) .. " —" end
	local list = prefabRegistry[catName]
	local idx = categoryPrefabIndex[catName] or 1
	local prefabName = list[idx] or "—"
	local displayName = categoryDisplayNames[catName] or catName
	return tostring(groupNumber) .. " " .. displayName .. "\n" .. prefabName
end

local function buildGroupButtons()
	for _, c in ipairs(groupRow:GetChildren()) do
		if c:IsA("GuiObject") then c:Destroy() end
	end
	-- Buttons 1-4: build groups
	for i = 1, math.min(4, #categoryOrder) do
		local catName = categoryOrder[i]
		local btn = Instance.new("TextButton")
		btn.Name = "Group" .. i
		btn.Size = UDim2.new(0, 132, 0, 46)
		btn.BackgroundColor3 = (catName == currentCategory) and not removeModeActive and COLOR_BTN_SELECTED or COLOR_BTN
		btn.BorderSizePixel = 0
		btn.Text = getGroupButtonLabel(i)
		btn.TextColor3 = Color3.new(1, 1, 1)
		btn.TextSize = 12
		btn.TextWrapped = true
		btn.LayoutOrder = i
		btn.Parent = groupRow
		btn.MouseButton1Click:Connect(function()
			removeModeActive = false
			buildModeActive = true
			pointer.Visible = false
			cycleCategoryGroup(i)
			buildGroupButtons()
		end)
	end
	-- Button 5: Delete (always visible for info; click or press 5 to toggle)
	local deleteBtn = Instance.new("TextButton")
	deleteBtn.Name = "Group5"
	deleteBtn.Size = UDim2.new(0, 132, 0, 46)
	deleteBtn.BackgroundColor3 = removeModeActive and COLOR_DELETE_BTN_ACTIVE or COLOR_DELETE_BTN
	deleteBtn.BorderSizePixel = 0
	deleteBtn.Text = "5 Toggle Delete\n" .. (removeModeActive and "(on)" or "(off)")
	deleteBtn.TextColor3 = Color3.new(1, 1, 1)
	deleteBtn.TextSize = 12
	deleteBtn.TextWrapped = true
	deleteBtn.LayoutOrder = 5
	deleteBtn.Parent = groupRow
	deleteBtn.MouseButton1Click:Connect(function()
		removeModeActive = not removeModeActive
		if removeModeActive then
			buildModeActive = false
			destroyGhost()
		else
			buildModeActive = true
		end
		pointer.Visible = removeModeActive
		removeOverlay.Visible = false
		removeHoldStart = 0
		removeTargetId = nil
		buildGroupButtons()
	end)
end

local function updateKeyBar()
	hotbarFrame.Visible = buildModeActive or removeModeActive
	hintBar.Visible = not buildModeActive and not removeModeActive
	rotateHint.Visible = buildModeActive and not removeModeActive
	if hotbarFrame.Visible then
		refreshRegistry()
		buildGroupButtons()
	end
end

-- Hold-to-remove UI
local removeOverlay = Instance.new("Frame")
removeOverlay.Name = "RemoveOverlay"
removeOverlay.Size = UDim2.new(0, 220, 0, 60)
removeOverlay.Position = UDim2.new(0.5, -110, 0.5, -30)
removeOverlay.BackgroundColor3 = Color3.fromRGB(40, 40, 42)
removeOverlay.BorderSizePixel = 0
removeOverlay.Visible = false
removeOverlay.Parent = screenGui

local removeCorner = Instance.new("UICorner")
removeCorner.CornerRadius = UDim.new(0, 8)
removeCorner.Parent = removeOverlay

local removeLabel = Instance.new("TextLabel")
removeLabel.Size = UDim2.new(1, -16, 0, 22)
removeLabel.Position = UDim2.new(0, 8, 0, 4)
removeLabel.BackgroundTransparency = 1
removeLabel.Text = "Hold left click to remove"
removeLabel.TextColor3 = Color3.new(1, 0.9, 0.9)
removeLabel.TextSize = 14
removeLabel.Parent = removeOverlay

local removeBarBg = Instance.new("Frame")
removeBarBg.Size = UDim2.new(1, -16, 0, 12)
removeBarBg.Position = UDim2.new(0, 8, 0, 30)
removeBarBg.BackgroundColor3 = Color3.fromRGB(30, 30, 32)
removeBarBg.BorderSizePixel = 0
removeBarBg.Parent = removeOverlay

local removeBarFill = Instance.new("Frame")
removeBarFill.Name = "Fill"
removeBarFill.Size = UDim2.new(0, 0, 1, 0)
removeBarFill.Position = UDim2.new(0, 0, 0, 0)
removeBarFill.BackgroundColor3 = Color3.fromRGB(200, 80, 80)
removeBarFill.BorderSizePixel = 0
removeBarFill.Parent = removeBarBg

local removeBarCorner = Instance.new("UICorner")
removeBarCorner.CornerRadius = UDim.new(0, 4)
removeBarCorner.Parent = removeBarBg

-- Peker når fjerne-modus er på (tast 5)
local pointer = Instance.new("Frame")
pointer.Name = "DemolishPointer"
pointer.Size = UDim2.new(0, 24, 0, 24)
pointer.Position = UDim2.new(0, 0, 0, 0)
pointer.AnchorPoint = Vector2.new(0.5, 0.5)
pointer.BackgroundColor3 = Color3.fromRGB(220, 80, 80)
pointer.BorderSizePixel = 0
pointer.Visible = false
pointer.Parent = screenGui

local pointerCorner = Instance.new("UICorner")
pointerCorner.CornerRadius = UDim.new(1, 0)
pointerCorner.Parent = pointer

-- Raycast from mouse (same as ghost) to hit placed modules with InstanceId.
local function getRemoveTarget(): (Instance?, string?)
	if not camera then return nil, nil end
	local mouseLocation = UserInputService:GetMouseLocation()
	local inset = GuiService:GetGuiInset()
	local viewportX = mouseLocation.X - inset.X
	local viewportY = mouseLocation.Y - inset.Y
	local ray = camera:ViewportPointToRay(viewportX, viewportY)
	local raycastParams = RaycastParams.new()
	local filterList = {}
	if player.Character then table.insert(filterList, player.Character) end
	if ghost then table.insert(filterList, ghost) end
	raycastParams.FilterDescendantsInstances = filterList
	raycastParams.FilterType = Enum.RaycastFilterType.Blacklist
	local result = Workspace:Raycast(ray.Origin, ray.Direction * RAYCAST_DISTANCE, raycastParams)
	if not result or not result.Instance then return nil, nil end
	local current = result.Instance
	while current and current ~= Workspace do
		if (current:IsA("BasePart") or current:IsA("Model")) and current.Parent == Workspace then
			local id = current:GetAttribute("InstanceId")
			if id and type(id) == "string" and #id > 0 then
				return current, id
			end
			return nil, nil
		end
		current = current.Parent
	end
	return nil, nil
end

local removeHoldStart = 0
local removeTargetId = nil
local lastDeletedInstanceId = nil -- Skip showing bar for this id until mouse released (stops second bar after delete)
local removeRemote = ReplicatedStorage:FindFirstChild("RemovePlacedInstance")
if not removeRemote or not removeRemote:IsA("RemoteEvent") then
	removeRemote = nil
end

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if input.KeyCode == Enum.KeyCode.F5 then
		verboseActive = not verboseActive
		if verboseRE then verboseRE:FireServer(verboseActive) end
		updateFilterHint()
		return
	end
	if input.KeyCode == Enum.KeyCode.F7 then
		debugActive = not debugActive
		if toggleDebugRE then toggleDebugRE:FireServer(debugActive) end
		updateDebugHint()
		return
	end
	if input.KeyCode == BUILD_KEY then
		setBuildMode(not buildModeActive)
		if buildModeActive then removeModeActive = false end
		updateKeyBar()
		pointer.Visible = false
		return
	end
	if input.KeyCode == DEMOLISH_MODE_KEY then
		removeModeActive = not removeModeActive
		if removeModeActive then
			buildModeActive = false
			destroyGhost()
		else
			-- Exiting remove mode: return to build mode so 1-4 hotbar works again
			buildModeActive = true
		end
		pointer.Visible = removeModeActive
		removeOverlay.Visible = false
		removeHoldStart = 0
		removeTargetId = nil
		updateKeyBar()
		return
	end
	if input.KeyCode == ROTATE_KEY then
		rKeyPressedAt = tick()
		return
	end
	-- 1-4: cycle prefabs in that group (or exit delete mode and switch to that group)
	local groupNum = GROUP_KEYS[input.KeyCode]
	if groupNum then
		if removeModeActive then
			-- In delete mode: pressing 1-4 exits delete and selects that group
			removeModeActive = false
			buildModeActive = true
			pointer.Visible = false
			removeOverlay.Visible = false
			removeHoldStart = 0
			removeTargetId = nil
		end
		if buildModeActive then
			cycleCategoryGroup(groupNum)
			updateKeyBar()
		end
		return
	end
	-- Left click: place (only in build mode, not in remove mode)
	if not gameProcessed and input.UserInputType == Enum.UserInputType.MouseButton1 and buildModeActive and not removeModeActive then
		tryPlaceGhost()
	end
end)


UserInputService.InputEnded:Connect(function(input)
	if input.KeyCode == ROTATE_KEY then
		local holdDuration = tick() - rKeyPressedAt
		-- Short press = rotate ghost (only in build mode)
		if buildModeActive and holdDuration < R_TAP_MAX_SEC and holdDuration > 0 then
			ghostRotationY = (ghostRotationY + 90) % 360
		end
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		removeOverlay.Visible = false
		removeHoldStart = 0
		removeTargetId = nil
		lastDeletedInstanceId = nil
	end
end)

RunService.RenderStepped:Connect(function()
	if not buildModeActive then return end
	if not ghost then
		ghost = makeGhost()
	else
		updateGhostPosition()
	end
end)

-- Fjerne-modus: peker følger mus; hold venstreklikk på modul for å slette
RunService.RenderStepped:Connect(function()
	if removeModeActive then
		local mouseLocation = UserInputService:GetMouseLocation()
		local inset = GuiService:GetGuiInset()
		-- Koordinater relativt til spillview (trekk fra GuiInset) så prikken matcher musepeker
		pointer.Position = UDim2.new(0, mouseLocation.X - inset.X, 0, mouseLocation.Y - inset.Y)
	end
	if not removeModeActive then
		if removeOverlay.Visible then
			removeOverlay.Visible = false
			removeHoldStart = 0
			removeTargetId = nil
		end
		return
	end
	-- Hold venstreklikk for å fjerne modul under peker
	if not UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then
		removeOverlay.Visible = false
		removeHoldStart = 0
		removeTargetId = nil
		return
	end
	local target, id = getRemoveTarget()
	if not target or not id then
		removeOverlay.Visible = false
		removeHoldStart = 0
		removeTargetId = nil
		return
	end
	-- Don't show bar again for instance we just deleted (until mouse released)
	if id == lastDeletedInstanceId then
		removeOverlay.Visible = false
		return
	end
	if id ~= removeTargetId then
		removeTargetId = id
		removeHoldStart = tick()
	end
	local elapsed = tick() - removeHoldStart
	removeOverlay.Visible = true
	removeLabel.Text = "Removing... (" .. string.format("%.1f", math.max(0, HOLD_TO_REMOVE_SEC - elapsed)) .. "s)"
	local t = math.clamp(elapsed / HOLD_TO_REMOVE_SEC, 0, 1)
	removeBarFill.Size = UDim2.new(t, 0, 1, 0)
	if elapsed >= HOLD_TO_REMOVE_SEC then
		if not removeRemote then
			removeRemote = ReplicatedStorage:FindFirstChild("RemovePlacedInstance")
		end
		if removeRemote and removeRemote:IsA("RemoteEvent") then
			removeRemote:FireServer(id)
		end
		lastDeletedInstanceId = id
		removeOverlay.Visible = false
		removeHoldStart = 0
		removeTargetId = nil
	end
end)

player.CharacterRemoving:Connect(function()
	setBuildMode(false)
	removeModeActive = false
	pointer.Visible = false
	updateKeyBar()
end)
