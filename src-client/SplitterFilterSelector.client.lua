--[[
	SplitterFilterSelector - When player interacts with a splitter (ProximityPrompt),
	opens a modal to configure each output slot (R/F/L) to filter by item, Any, or None.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local player = Players.LocalPlayer
local gui = player:WaitForChild("PlayerGui")

local openSplitterFilterGUI = ReplicatedStorage:WaitForChild("OpenSplitterFilterGUI", 10)
local getSplitterOutputInfoRF = ReplicatedStorage:WaitForChild("GetSplitterOutputInfo", 10)
local setSplitterFiltersRE = ReplicatedStorage:WaitForChild("SetSplitterFilters", 10)
if not openSplitterFilterGUI or not getSplitterOutputInfoRF or not setSplitterFiltersRE then return end

local COLOR_BG = Color3.fromRGB(40, 40, 42)
local COLOR_SLOT_BG = Color3.fromRGB(32, 32, 34)
local COLOR_APPLY = Color3.fromRGB(40, 100, 60)
local COLOR_CLOSE = Color3.fromRGB(60, 60, 60)
local COLOR_NONE = Color3.fromRGB(80, 40, 40)
local COLOR_ANY = Color3.fromRGB(40, 60, 100)
local COLOR_ITEM = Color3.fromRGB(50, 50, 55)
local COLOR_SELECTED = Color3.fromRGB(70, 110, 170)
local COLOR_WHITE = Color3.new(1, 1, 1)
local COLOR_DIM = Color3.fromRGB(180, 180, 180)

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "SplitterFilterSelector"
screenGui.ResetOnSpawn = false
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

local main = Instance.new("Frame")
main.Name = "Main"
main.Size = UDim2.new(0, 340, 0, 420)
main.Position = UDim2.new(0.5, 0, 0.5, 0)
main.AnchorPoint = Vector2.new(0.5, 0.5)
main.BackgroundColor3 = COLOR_BG
main.BorderSizePixel = 0
main.Visible = false
main.Parent = screenGui

local mainCorner = Instance.new("UICorner")
mainCorner.CornerRadius = UDim.new(0, 8)
mainCorner.Parent = main

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -20, 0, 32)
title.Position = UDim2.new(0, 10, 0, 8)
title.BackgroundTransparency = 1
title.Text = "Configure Splitter Outputs"
title.TextColor3 = COLOR_WHITE
title.TextSize = 16
title.Font = Enum.Font.SourceSansSemibold
title.Parent = main

local slotsContainer = Instance.new("Frame")
slotsContainer.Name = "Slots"
slotsContainer.Size = UDim2.new(1, -20, 0, 280)
slotsContainer.Position = UDim2.new(0, 10, 0, 44)
slotsContainer.BackgroundTransparency = 1
slotsContainer.Parent = main

local slotsLayout = Instance.new("UIListLayout")
slotsLayout.Padding = UDim.new(0, 6)
slotsLayout.SortOrder = Enum.SortOrder.LayoutOrder
slotsLayout.Parent = slotsContainer

local buttonRow = Instance.new("Frame")
buttonRow.Name = "ButtonRow"
buttonRow.Size = UDim2.new(1, -20, 0, 36)
buttonRow.Position = UDim2.new(0, 10, 1, -46)
buttonRow.BackgroundTransparency = 1
buttonRow.Parent = main

local applyBtn = Instance.new("TextButton")
applyBtn.Name = "Apply"
applyBtn.Size = UDim2.new(0.5, -4, 1, 0)
applyBtn.Position = UDim2.new(0, 0, 0, 0)
applyBtn.BackgroundColor3 = COLOR_APPLY
applyBtn.BorderSizePixel = 0
applyBtn.Text = "Apply"
applyBtn.TextColor3 = COLOR_WHITE
applyBtn.TextSize = 14
applyBtn.Font = Enum.Font.SourceSansSemibold
applyBtn.Parent = buttonRow

local applyCorner = Instance.new("UICorner")
applyCorner.CornerRadius = UDim.new(0, 4)
applyCorner.Parent = applyBtn

local closeBtn = Instance.new("TextButton")
closeBtn.Name = "Close"
closeBtn.Size = UDim2.new(0.5, -4, 1, 0)
closeBtn.Position = UDim2.new(0.5, 4, 0, 0)
closeBtn.BackgroundColor3 = COLOR_CLOSE
closeBtn.BorderSizePixel = 0
closeBtn.Text = "Close"
closeBtn.TextColor3 = COLOR_WHITE
closeBtn.TextSize = 14
closeBtn.Parent = buttonRow

local closeCorner = Instance.new("UICorner")
closeCorner.CornerRadius = UDim.new(0, 4)
closeCorner.Parent = closeBtn

screenGui.Parent = gui

local pendingFilters = {}
local activeDropdown = nil

local function getFilterDisplayText(filterValue)
	if filterValue == nil or filterValue == "" then return "Any" end
	if filterValue == "ANY" then return "Any" end
	if filterValue == "NONE" then return "None" end
	return filterValue
end

local function getFilterColor(filterValue)
	if filterValue == nil or filterValue == "" or filterValue == "ANY" then return COLOR_ANY end
	if filterValue == "NONE" then return COLOR_NONE end
	return COLOR_SELECTED
end

local function closeDropdown()
	if activeDropdown then
		activeDropdown:Destroy()
		activeDropdown = nil
	end
end

local function close()
	closeDropdown()
	main.Visible = false
end

closeBtn.MouseButton1Click:Connect(close)

local function buildSlotRow(parent, slotData, items, layoutOrder)
	local row = Instance.new("Frame")
	row.Name = "Slot_" .. slotData.slotName
	row.Size = UDim2.new(1, 0, 0, 86)
	row.BackgroundColor3 = COLOR_SLOT_BG
	row.BorderSizePixel = 0
	row.LayoutOrder = layoutOrder
	row.Parent = parent

	local rowCorner = Instance.new("UICorner")
	rowCorner.CornerRadius = UDim.new(0, 6)
	rowCorner.Parent = row

	local slotLabel = Instance.new("TextLabel")
	slotLabel.Size = UDim2.new(1, -16, 0, 20)
	slotLabel.Position = UDim2.new(0, 8, 0, 6)
	slotLabel.BackgroundTransparency = 1
	slotLabel.Text = slotData.displayName or slotData.slotName
	slotLabel.TextColor3 = COLOR_WHITE
	slotLabel.TextSize = 14
	slotLabel.Font = Enum.Font.SourceSansSemibold
	slotLabel.TextXAlignment = Enum.TextXAlignment.Left
	slotLabel.Parent = row

	local connLabel = Instance.new("TextLabel")
	connLabel.Size = UDim2.new(1, -16, 0, 14)
	connLabel.Position = UDim2.new(0, 8, 0, 26)
	connLabel.BackgroundTransparency = 1
	connLabel.TextColor3 = COLOR_DIM
	connLabel.TextSize = 11
	connLabel.Font = Enum.Font.SourceSans
	connLabel.TextXAlignment = Enum.TextXAlignment.Left
	connLabel.Parent = row
	if slotData.connectedNodeId then
		connLabel.Text = "Connected: " .. tostring(slotData.connectedNodeId)
	else
		connLabel.Text = "Not connected"
	end

	local currentFilter = slotData.currentFilter
	pendingFilters[slotData.slotName] = currentFilter

	local filterBtn = Instance.new("TextButton")
	filterBtn.Name = "FilterBtn"
	filterBtn.Size = UDim2.new(1, -16, 0, 32)
	filterBtn.Position = UDim2.new(0, 8, 0, 46)
	filterBtn.BackgroundColor3 = getFilterColor(currentFilter)
	filterBtn.BorderSizePixel = 0
	filterBtn.Text = getFilterDisplayText(currentFilter)
	filterBtn.TextColor3 = COLOR_WHITE
	filterBtn.TextSize = 13
	filterBtn.Font = Enum.Font.SourceSans
	filterBtn.Parent = row

	local filterBtnCorner = Instance.new("UICorner")
	filterBtnCorner.CornerRadius = UDim.new(0, 4)
	filterBtnCorner.Parent = filterBtn

	filterBtn.MouseButton1Click:Connect(function()
		closeDropdown()

		local dropdown = Instance.new("Frame")
		dropdown.Name = "Dropdown"
		dropdown.BackgroundColor3 = COLOR_BG
		dropdown.BorderSizePixel = 0
		dropdown.ZIndex = 10
		dropdown.Parent = main

		local dropCorner = Instance.new("UICorner")
		dropCorner.CornerRadius = UDim.new(0, 6)
		dropCorner.Parent = dropdown

		local scroll = Instance.new("ScrollingFrame")
		scroll.Name = "Scroll"
		scroll.Size = UDim2.new(1, -8, 1, -8)
		scroll.Position = UDim2.new(0, 4, 0, 4)
		scroll.BackgroundTransparency = 1
		scroll.ScrollBarThickness = 5
		scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
		scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
		scroll.ZIndex = 11
		scroll.Parent = dropdown

		local scrollLayout = Instance.new("UIListLayout")
		scrollLayout.Padding = UDim.new(0, 2)
		scrollLayout.SortOrder = Enum.SortOrder.LayoutOrder
		scrollLayout.Parent = scroll

		local function selectFilter(value)
			pendingFilters[slotData.slotName] = value
			filterBtn.Text = getFilterDisplayText(value)
			filterBtn.BackgroundColor3 = getFilterColor(value)
			closeDropdown()
		end

		local function makeOption(text, value, color, order)
			local btn = Instance.new("TextButton")
			btn.Size = UDim2.new(1, 0, 0, 28)
			btn.BackgroundColor3 = color
			btn.BorderSizePixel = 0
			btn.Text = text
			btn.TextColor3 = COLOR_WHITE
			btn.TextSize = 12
			btn.Font = Enum.Font.SourceSans
			btn.TextXAlignment = Enum.TextXAlignment.Left
			btn.LayoutOrder = order
			btn.ZIndex = 12
			btn.Parent = scroll

			local optCorner = Instance.new("UICorner")
			optCorner.CornerRadius = UDim.new(0, 3)
			optCorner.Parent = btn

			local optPad = Instance.new("UIPadding")
			optPad.PaddingLeft = UDim.new(0, 8)
			optPad.Parent = btn

			if pendingFilters[slotData.slotName] == value then
				btn.BackgroundColor3 = COLOR_SELECTED
			end

			btn.MouseButton1Click:Connect(function()
				selectFilter(value)
			end)
		end

		makeOption("Any (all items)", "ANY", COLOR_ANY, 0)
		makeOption("None (block)", "NONE", COLOR_NONE, 1)

		for i, item in ipairs(items) do
			makeOption(item.name or item.id, item.id, COLOR_ITEM, i + 1)
		end

		local totalOptions = 2 + #items
		local maxVisible = math.min(totalOptions, 8)
		local dropHeight = maxVisible * 30 + 12

		local rowAbsPos = row.AbsolutePosition
		local mainAbsPos = main.AbsolutePosition
		local relY = rowAbsPos.Y - mainAbsPos.Y + 86
		local availableBelow = main.AbsoluteSize.Y - relY - 8

		if availableBelow < dropHeight then
			local relYAbove = rowAbsPos.Y - mainAbsPos.Y - dropHeight
			if relYAbove >= 0 then
				dropdown.Position = UDim2.new(0, 10, 0, relYAbove)
			else
				dropdown.Position = UDim2.new(0, 10, 0, relY)
				dropHeight = math.max(availableBelow, 90)
			end
		else
			dropdown.Position = UDim2.new(0, 10, 0, relY)
		end
		dropdown.Size = UDim2.new(1, -20, 0, dropHeight)

		activeDropdown = dropdown
	end)
end

applyBtn.MouseButton1Click:Connect(function()
	setSplitterFiltersRE:FireServer(pendingFilters)
	close()
end)

openSplitterFilterGUI.OnClientEvent:Connect(function()
	closeDropdown()
	main.Visible = true
	pendingFilters = {}

	for _, c in ipairs(slotsContainer:GetChildren()) do
		if c:IsA("GuiObject") then c:Destroy() end
	end

	local ok, result = pcall(function()
		return getSplitterOutputInfoRF:InvokeServer()
	end)
	if not ok or type(result) ~= "table" then
		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -8, 0, 24)
		lbl.BackgroundTransparency = 1
		lbl.Text = "Error loading splitter info"
		lbl.TextColor3 = COLOR_DIM
		lbl.TextSize = 12
		lbl.Parent = slotsContainer
		return
	end

	local outputs = result.outputs or {}
	local items = result.items or {}

	for i, slotData in ipairs(outputs) do
		buildSlotRow(slotsContainer, slotData, items, i)
	end
end)
