--[[
	Factory Editor - READ-ONLY data viewer. Studio or Play.
	TAB 1: Item List. TAB 2: Recipe List. Shared createListRow() for both; recipe rows show inputs->outputs, tags, time.
	Only calls GetData (GetRuntimeItems/GetRuntimeRecipes). No editing, no Save.
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer
local gui = player:WaitForChild("PlayerGui")

local editorFolder = ReplicatedStorage:WaitForChild("FactoryEditor", 5)
if not editorFolder then return end
local getDataRF = editorFolder:WaitForChild("GetData", 5)
if not getDataRF or not getDataRF:IsA("RemoteFunction") then return end
-- READ_ONLY_MODE: Editing disabled intentionally. GUI only uses GetData.
-- local saveDataRF = editorFolder:WaitForChild("SaveData", 5)

local function copyArrayOfTables(src)
	if type(src) ~= "table" then return {} end
	local out = {}
	for i, v in ipairs(src) do
		out[i] = type(v) == "table" and table.clone(v) or v
	end
	return out
end

local function getData()
	return pcall(function()
		return getDataRF:InvokeServer()
	end)
end

-- READ_ONLY_MODE: Editing disabled intentionally. No save calls.
-- local function saveData(items, recipes)
-- 	return pcall(function()
-- 		return saveDataRF:InvokeServer({
-- 			items = copyArrayOfTables(type(items) == "table" and items or {}),
-- 			recipes = copyArrayOfTables(type(recipes) == "table" and recipes or {}),
-- 		})
-- 	end)
-- end

-- Build UI
local screenGui = Instance.new("ScreenGui")
screenGui.Name = "FactoryEditor"
screenGui.ResetOnSpawn = false
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

local main = Instance.new("Frame")
main.Name = "Main"
main.Size = UDim2.new(0, 600, 0, 450)
main.Position = UDim2.new(0.5, -300, 0.5, -225)
main.BackgroundColor3 = Color3.fromRGB(45, 45, 45)
main.BorderSizePixel = 0
main.Visible = false
main.Parent = screenGui

local uiCorner = Instance.new("UICorner")
uiCorner.CornerRadius = UDim.new(0, 8)
uiCorner.Parent = main

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -50, 0, 28)
title.Position = UDim2.new(0, 10, 0, 6)
title.BackgroundTransparency = 1
title.Text = "Factory Editor"
title.TextColor3 = Color3.new(1, 1, 1)
title.TextSize = 18
title.Font = Enum.Font.SourceSansSemibold
title.Parent = main

local tabList = Instance.new("Frame")
tabList.Name = "TabList"
tabList.Size = UDim2.new(1, -20, 0, 32)
tabList.Position = UDim2.new(0, 10, 0, 38)
tabList.BackgroundTransparency = 1
tabList.Parent = main

local tabItems = Instance.new("TextButton")
tabItems.Name = "ItemList"
tabItems.Size = UDim2.new(0, 90, 1, 0)
tabItems.Position = UDim2.new(0, 0, 0, 0)
tabItems.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
tabItems.BorderSizePixel = 0
tabItems.Text = "Item List"
tabItems.TextColor3 = Color3.new(1, 1, 1)
tabItems.TextSize = 14
tabItems.Parent = tabList

local tabRecipes = Instance.new("TextButton")
tabRecipes.Name = "RecipeList"
tabRecipes.Size = UDim2.new(0, 90, 1, 0)
tabRecipes.Position = UDim2.new(0, 96, 0, 0)
tabRecipes.BackgroundColor3 = Color3.fromRGB(50, 50, 50)
tabRecipes.BorderSizePixel = 0
tabRecipes.Text = "Recipe List"
tabRecipes.TextColor3 = Color3.new(0.8, 0.8, 0.8)
tabRecipes.TextSize = 14
tabRecipes.Parent = tabList

local content = Instance.new("Frame")
content.Name = "Content"
content.Size = UDim2.new(1, -20, 0, 370)
content.Position = UDim2.new(0, 10, 0, 76)
content.BackgroundTransparency = 1
content.Parent = main

local itemsLeft = Instance.new("Frame")
itemsLeft.Name = "ItemsLeft"
itemsLeft.Size = UDim2.new(0, 180, 1, 0)
itemsLeft.Position = UDim2.new(0, 0, 0, 0)
itemsLeft.BackgroundTransparency = 1
itemsLeft.Parent = content

-- READ_ONLY_MODE: Editing disabled intentionally. Add Item button hidden.
local addItemBtn = Instance.new("TextButton")
addItemBtn.Size = UDim2.new(1, -8, 0, 28)
addItemBtn.Position = UDim2.new(0, 0, 0, 0)
addItemBtn.BackgroundColor3 = Color3.fromRGB(50, 80, 50)
addItemBtn.Text = "+ Add Item"
addItemBtn.TextColor3 = Color3.new(1, 1, 1)
addItemBtn.TextSize = 12
addItemBtn.Visible = false
addItemBtn.Parent = itemsLeft

local itemsList = Instance.new("ScrollingFrame")
itemsList.Name = "ItemsList"
itemsList.Size = UDim2.new(1, 0, 1, 0)
itemsList.Position = UDim2.new(0, 0, 0, 0)
itemsList.BackgroundColor3 = Color3.fromRGB(35, 35, 35)
itemsList.BorderSizePixel = 0
itemsList.ScrollBarThickness = 6
itemsList.CanvasSize = UDim2.new(0, 0, 0, 0)
itemsList.Parent = itemsLeft

local itemsForm = Instance.new("Frame")
itemsForm.Name = "ItemsForm"
itemsForm.Size = UDim2.new(1, -200, 1, 0)
itemsForm.Position = UDim2.new(0, 190, 0, 0)
itemsForm.ClipsDescendants = false
itemsForm.BackgroundTransparency = 1
itemsForm.Visible = true
itemsForm.Parent = content

local recipesForm = Instance.new("Frame")
recipesForm.Name = "RecipesForm"
recipesForm.Size = UDim2.new(1, 0, 1, 0)
recipesForm.Position = UDim2.new(0, 0, 0, 0)
recipesForm.BackgroundTransparency = 1
recipesForm.Visible = false
recipesForm.Parent = content

local closeBtn = Instance.new("TextButton")
closeBtn.Name = "Close"
closeBtn.Size = UDim2.new(0, 36, 0, 28)
closeBtn.Position = UDim2.new(1, -42, 0, 6)
closeBtn.BackgroundColor3 = Color3.fromRGB(70, 50, 50)
closeBtn.BorderSizePixel = 0
closeBtn.Text = "X"
closeBtn.TextColor3 = Color3.new(1, 1, 1)
closeBtn.TextSize = 14
closeBtn.Font = Enum.Font.SourceSansSemibold
closeBtn.Parent = main
closeBtn.MouseButton1Click:Connect(function()
	main.Visible = false
end)

-- Popup for adding new item (TextButton so overlay can receive MouseButton1Click to close)
local popupOverlay = Instance.new("TextButton")
popupOverlay.Name = "AddItemPopup"
popupOverlay.Size = UDim2.new(1, 0, 1, 0)
popupOverlay.Position = UDim2.new(0, 0, 0, 0)
popupOverlay.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
popupOverlay.BackgroundTransparency = 0.5
popupOverlay.Text = ""
popupOverlay.AutoButtonColor = false
popupOverlay.Visible = false
popupOverlay.ZIndex = 10
popupOverlay.Parent = main

-- New item popup: title fixed at top (avoids layout timing); rest in UIListLayout below
local popupFrame = Instance.new("Frame")
popupFrame.Name = "PopupFrame"
popupFrame.AnchorPoint = Vector2.new(0.5, 0.5)
popupFrame.Size = UDim2.new(0, 280, 0, 180)
popupFrame.Position = UDim2.fromScale(0.5, 0.5)
popupFrame.BackgroundColor3 = Color3.fromRGB(50, 50, 50)
popupFrame.BorderSizePixel = 0
popupFrame.ZIndex = 11
popupFrame.Parent = popupOverlay

local popupTitle = Instance.new("TextLabel")
popupTitle.Size = UDim2.new(1, -20, 0, 28)
popupTitle.Position = UDim2.new(0, 10, 0, 8)
popupTitle.BackgroundTransparency = 1
popupTitle.Text = "New item"
popupTitle.TextColor3 = Color3.new(1, 1, 1)
popupTitle.TextSize = 16
popupTitle.Font = Enum.Font.SourceSansSemibold
popupTitle.TextXAlignment = Enum.TextXAlignment.Center
popupTitle.ZIndex = 12
popupTitle.Parent = popupFrame

local popupContent = Instance.new("Frame")
popupContent.Name = "PopupContent"
popupContent.Size = UDim2.new(1, -20, 0, 0)
popupContent.AutomaticSize = Enum.AutomaticSize.Y
popupContent.Position = UDim2.new(0, 10, 0, 44)
popupContent.BackgroundTransparency = 1
popupContent.ZIndex = 12
local popupListLayout = Instance.new("UIListLayout")
popupListLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
popupListLayout.VerticalAlignment = Enum.VerticalAlignment.Top
popupListLayout.Padding = UDim.new(0, 8)
popupListLayout.Parent = popupContent
popupContent.Parent = popupFrame

local popupIdBox = Instance.new("TextBox")
popupIdBox.Name = "IdBox"
popupIdBox.Size = UDim2.new(0, 260, 0, 28)
popupIdBox.AnchorPoint = Vector2.new(0, 0)
popupIdBox.Position = UDim2.new(0, 0, 0, 0)
popupIdBox.BackgroundColor3 = Color3.fromRGB(35, 35, 35)
popupIdBox.BorderSizePixel = 0
popupIdBox.PlaceholderText = "ID (e.g. IronOre)"
popupIdBox.Text = ""
popupIdBox.TextColor3 = Color3.new(1, 1, 1)
popupIdBox.TextSize = 12
popupIdBox.TextXAlignment = Enum.TextXAlignment.Center
popupIdBox.TextYAlignment = Enum.TextYAlignment.Center
popupIdBox.LayoutOrder = 0
popupIdBox.ZIndex = 12
popupIdBox.Parent = popupContent

local popupNameBox = Instance.new("TextBox")
popupNameBox.Name = "NameBox"
popupNameBox.Size = UDim2.new(0, 260, 0, 28)
popupNameBox.AnchorPoint = Vector2.new(0, 0)
popupNameBox.Position = UDim2.new(0, 0, 0, 0)
popupNameBox.BackgroundColor3 = Color3.fromRGB(35, 35, 35)
popupNameBox.BorderSizePixel = 0
popupNameBox.PlaceholderText = "Name (e.g. Iron Ore)"
popupNameBox.Text = ""
popupNameBox.TextColor3 = Color3.new(1, 1, 1)
popupNameBox.TextSize = 12
popupNameBox.TextXAlignment = Enum.TextXAlignment.Center
popupNameBox.TextYAlignment = Enum.TextYAlignment.Center
popupNameBox.LayoutOrder = 1
popupNameBox.ZIndex = 12
popupNameBox.Parent = popupContent

local popupButtonsContainer = Instance.new("Frame")
popupButtonsContainer.Name = "PopupButtons"
popupButtonsContainer.Size = UDim2.new(0, 260, 0, 28)
popupButtonsContainer.AnchorPoint = Vector2.new(0, 0)
popupButtonsContainer.Position = UDim2.new(0, 0, 0, 0)
popupButtonsContainer.BackgroundTransparency = 1
popupButtonsContainer.LayoutOrder = 2
popupButtonsContainer.ZIndex = 12
local buttonsListLayout = Instance.new("UIListLayout")
buttonsListLayout.FillDirection = Enum.FillDirection.Horizontal
buttonsListLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
buttonsListLayout.VerticalAlignment = Enum.VerticalAlignment.Center
buttonsListLayout.Padding = UDim.new(0, 8)
buttonsListLayout.Parent = popupButtonsContainer

local popupLagre = Instance.new("TextButton")
popupLagre.Size = UDim2.new(0, 80, 0, 28)
popupLagre.BackgroundColor3 = Color3.fromRGB(40, 100, 50)
popupLagre.BorderSizePixel = 0
popupLagre.Text = "Save"
popupLagre.TextColor3 = Color3.new(1, 1, 1)
popupLagre.TextSize = 12
popupLagre.ZIndex = 12
popupLagre.Parent = popupButtonsContainer

local popupAvbryt = Instance.new("TextButton")
popupAvbryt.Size = UDim2.new(0, 80, 0, 28)
popupAvbryt.BackgroundColor3 = Color3.fromRGB(70, 70, 70)
popupAvbryt.BorderSizePixel = 0
popupAvbryt.Text = "Cancel"
popupAvbryt.TextColor3 = Color3.new(1, 1, 1)
popupAvbryt.TextSize = 12
popupAvbryt.ZIndex = 12
popupAvbryt.Parent = popupButtonsContainer

popupButtonsContainer.Parent = popupContent

local popupCorner = Instance.new("UICorner")
popupCorner.CornerRadius = UDim.new(0, 8)
popupCorner.Parent = popupFrame

-- Confirm delete overlay ("Er du sikker?")
local confirmOverlay = Instance.new("TextButton")
confirmOverlay.Name = "ConfirmDeleteOverlay"
confirmOverlay.Size = UDim2.new(1, 0, 1, 0)
confirmOverlay.Position = UDim2.new(0, 0, 0, 0)
confirmOverlay.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
confirmOverlay.BackgroundTransparency = 0.5
confirmOverlay.Text = ""
confirmOverlay.AutoButtonColor = false
confirmOverlay.Visible = false
confirmOverlay.ZIndex = 14
confirmOverlay.Parent = main

local confirmFrame = Instance.new("Frame")
confirmFrame.Name = "ConfirmFrame"
confirmFrame.Size = UDim2.new(0, 260, 0, 120)
confirmFrame.Position = UDim2.new(0.5, -130, 0.5, -60)
confirmFrame.BackgroundColor3 = Color3.fromRGB(50, 50, 50)
confirmFrame.BorderSizePixel = 0
confirmFrame.ZIndex = 15
confirmFrame.Parent = confirmOverlay

local confirmFrameCorner = Instance.new("UICorner")
confirmFrameCorner.CornerRadius = UDim.new(0, 8)
confirmFrameCorner.Parent = confirmFrame

local confirmTitle = Instance.new("TextLabel")
confirmTitle.Size = UDim2.new(1, -20, 0, 36)
confirmTitle.Position = UDim2.new(0, 10, 0, 12)
confirmTitle.BackgroundTransparency = 1
confirmTitle.Text = "Are you sure?"
confirmTitle.TextColor3 = Color3.new(1, 1, 1)
confirmTitle.TextSize = 16
confirmTitle.Font = Enum.Font.SourceSansSemibold
confirmTitle.ZIndex = 16
confirmTitle.Parent = confirmFrame

local confirmJa = Instance.new("TextButton")
confirmJa.Size = UDim2.new(0, 90, 0, 28)
confirmJa.Position = UDim2.new(0, 35, 0, 58)  -- centered: (260 - 90*2 - 10) / 2 = 35
confirmJa.BackgroundColor3 = Color3.fromRGB(120, 50, 50)
confirmJa.BorderSizePixel = 0
confirmJa.Text = "Yes, delete"
confirmJa.TextColor3 = Color3.new(1, 1, 1)
confirmJa.TextSize = 12
confirmJa.ZIndex = 16
confirmJa.Parent = confirmFrame

local confirmAvbryt = Instance.new("TextButton")
confirmAvbryt.Size = UDim2.new(0, 90, 0, 28)
confirmAvbryt.Position = UDim2.new(0, 135, 0, 58)  -- 35 + 90 + 10
confirmAvbryt.BackgroundColor3 = Color3.fromRGB(70, 70, 70)
confirmAvbryt.BorderSizePixel = 0
confirmAvbryt.Text = "Cancel"
confirmAvbryt.TextColor3 = Color3.new(1, 1, 1)
confirmAvbryt.TextSize = 12
confirmAvbryt.ZIndex = 16
confirmAvbryt.Parent = confirmFrame

-- Optional "Saved" toast (non-blocking)
local savedToast = Instance.new("TextLabel")
savedToast.Name = "SavedToast"
savedToast.Size = UDim2.new(0, 80, 0, 28)
savedToast.Position = UDim2.new(0.5, -40, 0, 60)
savedToast.BackgroundColor3 = Color3.fromRGB(50, 80, 50)
savedToast.BorderSizePixel = 0
savedToast.Text = "Saved"
savedToast.TextColor3 = Color3.new(1, 1, 1)
savedToast.TextSize = 12
savedToast.Visible = false
savedToast.ZIndex = 20
savedToast.Parent = main

local savedToastCorner = Instance.new("UICorner")
savedToastCorner.CornerRadius = UDim.new(0, 6)
savedToastCorner.Parent = savedToast

screenGui.Parent = gui

-- Open-editor button (hidden; replaced by hint row in BuildMode)
local openBtn = Instance.new("TextButton")
openBtn.Name = "OpenEditor"
openBtn.Size = UDim2.new(0, 140, 0, 36)
openBtn.Position = UDim2.new(0, 10, 1, -46)
openBtn.AnchorPoint = Vector2.new(0, 1)
openBtn.BackgroundColor3 = Color3.fromRGB(50, 70, 90)
openBtn.BorderSizePixel = 0
openBtn.Text = "Factory Editor (F6)"
openBtn.TextColor3 = Color3.new(1, 1, 1)
openBtn.TextSize = 12
openBtn.Visible = false
openBtn.Parent = screenGui
openBtn.MouseButton1Click:Connect(function()
	main.Visible = not main.Visible
end)

-- State
local currentData = { items = {}, recipes = {} }
local selectedItemIndex = nil
local selectedRecipeIndex = nil
local pendingDeleteItemIndex = nil  -- set when "Delete item" clicked, used by confirm popup
local listLayout = Instance.new("UIListLayout")
listLayout.Name = "ItemsListLayout"
listLayout.Padding = UDim.new(0, 4)
listLayout.SortOrder = Enum.SortOrder.LayoutOrder
listLayout.VerticalAlignment = Enum.VerticalAlignment.Top
listLayout.Parent = itemsList

local function getItemDisplayName(itemId)
	for _, it in ipairs(currentData.items) do
		if it.id == itemId then return (it.name and it.name ~= "" and it.name) or it.id end
	end
	return itemId or "?"
end

-- Shared list row styling
local ROW_PADDING = 8
local ROW_FONT_SIZE_TITLE = 12
local ROW_FONT_SIZE_SECONDARY = 11
local ROW_BG = Color3.fromRGB(50, 50, 50)
local ROW_BG_SELECTED = Color3.fromRGB(70, 70, 90)

-- Format recipe for display: inputs/outputs as keys joined with " + ", tags, time
local function formatRecipeInputsOutputs(recipe)
	local function keysJoin(tbl)
		if not tbl or type(tbl) ~= "table" then return "" end
		local parts = {}
		for k in pairs(tbl) do table.insert(parts, getItemDisplayName(k)) end
		return table.concat(parts, " + ")
	end
	local inStr = keysJoin(recipe.inputs)
	local outStr = keysJoin(recipe.outputs)
	return (#inStr > 0 and inStr or "—") .. " -> " .. (#outStr > 0 and outStr or "—")
end
local function formatRecipeTags(recipe)
	if recipe.requiredTags and type(recipe.requiredTags) == "table" and #recipe.requiredTags > 0 then
		return table.concat(recipe.requiredTags, ", ")
	end
	return "-"
end
local function formatRecipeTime(recipe)
	return (recipe.craftTime and tostring(recipe.craftTime) or "0") .. "s"
end

-- Reusable list row: same container, padding, font, hover. type == "item" | "recipe"
local function createListRow(data, rowType)
	local isItem = (rowType == "item")
	local row = Instance.new("TextButton")
	row.Name = isItem and "ItemRow" or "RecipeRow"
	row.BackgroundColor3 = ROW_BG
	row.BorderSizePixel = 0
	row.Text = ""
	row.TextXAlignment = Enum.TextXAlignment.Left
	row.AutoButtonColor = true
	row.ClipsDescendants = false

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, ROW_PADDING)
	padding.PaddingBottom = UDim.new(0, ROW_PADDING)
	padding.PaddingLeft = UDim.new(0, ROW_PADDING)
	padding.PaddingRight = UDim.new(0, ROW_PADDING)
	padding.Parent = row

	if isItem then
		row.Size = UDim2.new(1, -8, 0, 28)
		local title = Instance.new("TextLabel")
		title.Size = UDim2.new(1, -4, 0, ROW_FONT_SIZE_TITLE + 2)
		title.Position = UDim2.new(0, 0, 0, 0)
		title.BackgroundTransparency = 1
		title.Text = (data.name and data.name ~= "") and data.name or data.id or "Item"
		title.TextColor3 = Color3.new(1, 1, 1)
		title.TextSize = ROW_FONT_SIZE_TITLE
		title.TextXAlignment = Enum.TextXAlignment.Left
		title.Parent = row
	else
		-- recipe: title, flow, tags, time (compact multi-line)
		row.Size = UDim2.new(1, -8, 0, 72)
		local y = 0
		local lineHeight = ROW_FONT_SIZE_TITLE + 4
		local title = Instance.new("TextLabel")
		title.Size = UDim2.new(1, -4, 0, lineHeight)
		title.Position = UDim2.new(0, 0, 0, y)
		title.BackgroundTransparency = 1
		title.Text = data.id or "Recipe"
		title.TextColor3 = Color3.new(1, 1, 1)
		title.TextSize = ROW_FONT_SIZE_TITLE
		title.Font = Enum.Font.SourceSansSemibold
		title.TextXAlignment = Enum.TextXAlignment.Left
		title.Parent = row
		y = y + lineHeight
		local flow = Instance.new("TextLabel")
		flow.Size = UDim2.new(1, -4, 0, ROW_FONT_SIZE_SECONDARY + 2)
		flow.Position = UDim2.new(0, 0, 0, y)
		flow.BackgroundTransparency = 1
		flow.Text = formatRecipeInputsOutputs(data)
		flow.TextColor3 = Color3.new(0.85, 0.85, 0.85)
		flow.TextSize = ROW_FONT_SIZE_SECONDARY
		flow.TextXAlignment = Enum.TextXAlignment.Left
		flow.Parent = row
		y = y + (ROW_FONT_SIZE_SECONDARY + 2)
		local tags = Instance.new("TextLabel")
		tags.Size = UDim2.new(1, -4, 0, ROW_FONT_SIZE_SECONDARY + 2)
		tags.Position = UDim2.new(0, 0, 0, y)
		tags.BackgroundTransparency = 1
		tags.Text = "Tags: " .. formatRecipeTags(data)
		tags.TextColor3 = Color3.new(0.7, 0.7, 0.7)
		tags.TextSize = ROW_FONT_SIZE_SECONDARY
		tags.TextXAlignment = Enum.TextXAlignment.Left
		tags.Parent = row
		y = y + (ROW_FONT_SIZE_SECONDARY + 2)
		local time = Instance.new("TextLabel")
		time.Size = UDim2.new(1, -4, 0, ROW_FONT_SIZE_SECONDARY + 2)
		time.Position = UDim2.new(0, 0, 0, y)
		time.BackgroundTransparency = 1
		time.Text = "Time: " .. formatRecipeTime(data)
		time.TextColor3 = Color3.new(0.7, 0.7, 0.7)
		time.TextSize = ROW_FONT_SIZE_SECONDARY
		time.TextXAlignment = Enum.TextXAlignment.Left
		time.Parent = row
	end
	return row
end

-- READ_ONLY_MODE: Editing disabled intentionally. No save calls.
local function doSave()
	-- (no-op)
end

local function rebuildItemsList()
	for _, c in ipairs(itemsList:GetChildren()) do
		if c:IsA("GuiObject") and c.Name ~= "ItemsListLayout" then c:Destroy() end
	end
	table.sort(currentData.items, function(a, b)
		local na = (a.name and a.name ~= "" and a.name or a.id or ""):lower()
		local nb = (b.name and b.name ~= "" and b.name or b.id or ""):lower()
		return na < nb
	end)
	for i, item in ipairs(currentData.items) do
		local row = createListRow(item, "item")
		row.LayoutOrder = i
		row.BackgroundColor3 = (i == selectedItemIndex) and ROW_BG_SELECTED or ROW_BG
		row.MouseButton1Click:Connect(function()
			selectedItemIndex = i
			rebuildItemsList()
		end)
		row.Parent = itemsList
	end
	itemsList.CanvasSize = UDim2.new(0, 0, 0, listLayout.AbsoluteContentSize.Y + 4)
end

-- Recipe slot format: array of up to 4 { item = itemId, amount = number }. Empty slot = nil.
local function recipeToInputSlots(recipe)
	local out = {}
	local idx = 1
	if recipe and recipe.inputs and type(recipe.inputs) == "table" then
		for itemId, count in pairs(recipe.inputs) do
			if type(itemId) == "string" and type(count) == "number" and count > 0 and idx <= 4 then
				out[idx] = { item = itemId, amount = count }
				idx = idx + 1
			end
		end
	end
	return out
end
local function recipeToOutputSlots(recipe)
	local out = {}
	local idx = 1
	if recipe and recipe.outputs and type(recipe.outputs) == "table" then
		for itemId, count in pairs(recipe.outputs) do
			if type(itemId) == "string" and type(count) == "number" and count > 0 and idx <= 4 then
				out[idx] = { item = itemId, amount = count }
				idx = idx + 1
			end
		end
	end
	return out
end
local function slotsToInputOutput(inputSlots, outputSlots)
	local inputs = {}
	local outputs = {}
	for i = 1, 4 do
		local s = inputSlots[i]
		if s and s.item and s.amount and s.amount > 0 then
			inputs[s.item] = (inputs[s.item] or 0) + s.amount
		end
		s = outputSlots[i]
		if s and s.item and s.amount and s.amount > 0 then
			outputs[s.item] = (outputs[s.item] or 0) + s.amount
		end
	end
	return inputs, outputs
end
-- Resolve typed slot text to item id (by id or name); return nil or { item = id, amount = n }
local function parseSlotText(text)
	text = type(text) == "string" and text:gsub("^%s+", ""):gsub("%s+$", "") or ""
	if text == "" then return nil end
	local amount = 1
	local base = text
	local basePart, numPart = text:match("^(.+)%s+x%s*(%d+)$")
	if basePart and numPart then
		base = basePart:gsub("^%s+", ""):gsub("%s+$", "")
		amount = tonumber(numPart) or 1
	else
		base = base:gsub("^%s+", ""):gsub("%s+$", "")
	end
	if base == "" then return nil end
	-- Resolve base to item id: exact id match first, then name match
	for _, it in ipairs(currentData.items) do
		if it.id == base or (it.name and it.name ~= "" and it.name == base) then
			return { item = it.id, amount = math.max(1, amount) }
		end
	end
	-- Unknown item: store as id anyway so user can fix later
	return { item = base, amount = math.max(1, amount) }
end

-- Read 8 slot TextBoxes into inputSlots, outputSlots arrays (for Save)
local function getSlotsFromSlotGuis()
	local inSlots, outSlots = {}, {}
	for i = 1, 4 do
		inSlots[i] = parseSlotText(recipeEditorInputSlotGuis[i] and recipeEditorInputSlotGuis[i].Text)
		outSlots[i] = parseSlotText(recipeEditorOutputSlotGuis[i] and recipeEditorOutputSlotGuis[i].Text)
	end
	return inSlots, outSlots
end

local recipeEditorOverlay = nil
local recipeEditorFrame = nil
local recipeEditorNameBox = nil
local recipeEditorCraftTimeBox = nil
local recipeEditorInputSlots = {}
local recipeEditorOutputSlots = {}
local recipeEditorInputSlotGuis = {}
local recipeEditorOutputSlotGuis = {}
local recipeEditorInputSlotCells = {}
local recipeEditorOutputSlotCells = {}
local recipeEditorDropdownHost = nil
local recipeEditorEditingIndex = nil
local recipeEditorCurrentPickerClose = nil -- close-funksjon for åpen item-picker (så vi lukker ved ny åpning eller klikk utenfor)
-- Constants for slot visibility (same as in the do-block: slotW, slotH, slotGap, labelH)
local RECIPE_SLOT_W, RECIPE_SLOT_H, RECIPE_SLOT_GAP, RECIPE_LABEL_H = 160, 28, 8, 20
local recipeDeleteConfirmOverlay = nil
local rebuildRecipesContent = nil -- forward ref so delete handler can call it
local showItemPickerForSlot = nil -- forward ref so slot picker buttons can call it

-- Build recipe editor popup (once)
do
	recipeEditorOverlay = Instance.new("TextButton")
	recipeEditorOverlay.Name = "RecipeEditorOverlay"
	recipeEditorOverlay.Size = UDim2.new(1, 0, 1, 0)
	recipeEditorOverlay.Position = UDim2.new(0, 0, 0, 0)
	recipeEditorOverlay.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	recipeEditorOverlay.BackgroundTransparency = 0.5
	recipeEditorOverlay.Text = ""
	recipeEditorOverlay.AutoButtonColor = false
	recipeEditorOverlay.Visible = false
	recipeEditorOverlay.ZIndex = 16
	recipeEditorOverlay.Parent = main

	-- Popup frame: centered, layout-driven (HeaderBar | ContentFrame | FooterBar)
	-- Høyden passer til innhold + footer (ingen tomrom under)
	local popupW, popupH = 460, 420
	recipeEditorFrame = Instance.new("Frame")
	recipeEditorFrame.Name = "PopupFrame"
	recipeEditorFrame.Size = UDim2.new(0, popupW, 0, popupH)
	recipeEditorFrame.Position = UDim2.new(0.5, 0, 0.5, 0)
	recipeEditorFrame.AnchorPoint = Vector2.new(0.5, 0.5)
	recipeEditorFrame.BackgroundColor3 = Color3.fromRGB(32, 32, 34)
	recipeEditorFrame.BorderSizePixel = 0
	recipeEditorFrame.ClipsDescendants = true
	recipeEditorFrame.ZIndex = 17
	recipeEditorFrame.Parent = recipeEditorOverlay

	local recCorner = Instance.new("UICorner")
	recCorner.CornerRadius = UDim.new(0, 10)
	recCorner.Parent = recipeEditorFrame

	local mainList = Instance.new("UIListLayout")
	mainList.SortOrder = Enum.SortOrder.LayoutOrder
	mainList.Padding = UDim.new(0, 0)
	mainList.VerticalAlignment = Enum.VerticalAlignment.Top
	mainList.HorizontalAlignment = Enum.HorizontalAlignment.Center
	mainList.Parent = recipeEditorFrame

	local mainPad = Instance.new("UIPadding")
	mainPad.PaddingLeft = UDim.new(0, 0)
	mainPad.PaddingRight = UDim.new(0, 0)
	mainPad.PaddingTop = UDim.new(0, 0)
	mainPad.PaddingBottom = UDim.new(0, 0)
	mainPad.Parent = recipeEditorFrame

	-- ----- CONTENT FRAME: recipe name row + INPUT COLUMN | CENTER (→) | OUTPUT COLUMN
	local contentFrame = Instance.new("Frame")
	contentFrame.Name = "ContentFrame"
	contentFrame.LayoutOrder = 1
	contentFrame.Size = UDim2.new(1, 0, 0, 368)
	contentFrame.BackgroundTransparency = 1
	contentFrame.ZIndex = 18
	contentFrame.Parent = recipeEditorFrame

	local contentPad = Instance.new("UIPadding")
	contentPad.PaddingLeft = UDim.new(0, 20)
	contentPad.PaddingRight = UDim.new(0, 20)
	contentPad.PaddingTop = UDim.new(0, 16)
	contentPad.PaddingBottom = UDim.new(0, 10)
	contentPad.Parent = contentFrame

	local contentVList = Instance.new("UIListLayout")
	contentVList.FillDirection = Enum.FillDirection.Vertical
	contentVList.VerticalAlignment = Enum.VerticalAlignment.Top
	contentVList.HorizontalAlignment = Enum.HorizontalAlignment.Center
	contentVList.Padding = UDim.new(0, 0)
	contentVList.SortOrder = Enum.SortOrder.LayoutOrder
	contentVList.Parent = contentFrame

	-- Recipe name + lukkekryss (samme linje som Factory Editor)
	local nameRow = Instance.new("Frame")
	nameRow.Name = "NameRow"
	nameRow.LayoutOrder = 0
	nameRow.Size = UDim2.new(1, 0, 0, 40)
	nameRow.BackgroundTransparency = 1
	nameRow.ZIndex = 18
	nameRow.Parent = contentFrame
	local nameRowLayout = Instance.new("UIListLayout")
	nameRowLayout.FillDirection = Enum.FillDirection.Horizontal
	nameRowLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	nameRowLayout.HorizontalAlignment = Enum.HorizontalAlignment.Left
	nameRowLayout.Padding = UDim.new(0, 10)
	nameRowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	nameRowLayout.Parent = nameRow
	local nameContainer = Instance.new("Frame")
	nameContainer.LayoutOrder = 1
	nameContainer.Size = UDim2.new(1, -46, 0, 28)
	nameContainer.BackgroundTransparency = 1
	nameContainer.ZIndex = 18
	nameContainer.Parent = nameRow
	recipeEditorNameBox = Instance.new("TextBox")
	recipeEditorNameBox.Size = UDim2.new(1, 0, 1, 0)
	recipeEditorNameBox.Position = UDim2.new(0, 0, 0, 0)
	recipeEditorNameBox.BackgroundColor3 = Color3.fromRGB(42, 42, 46)
	recipeEditorNameBox.BorderSizePixel = 0
	recipeEditorNameBox.Text = ""
	recipeEditorNameBox.PlaceholderText = "Recipe name"
	recipeEditorNameBox.PlaceholderColor3 = Color3.new(0.45, 0.45, 0.5)
	recipeEditorNameBox.TextColor3 = Color3.new(1, 1, 1)
	recipeEditorNameBox.TextSize = 14
	recipeEditorNameBox.TextXAlignment = Enum.TextXAlignment.Left
	recipeEditorNameBox.ZIndex = 19
	recipeEditorNameBox.Parent = nameContainer
	local nameCorner = Instance.new("UICorner")
	nameCorner.CornerRadius = UDim.new(0, 6)
	nameCorner.Parent = recipeEditorNameBox
	local namePad = Instance.new("UIPadding")
	namePad.PaddingLeft = UDim.new(0, 10)
	namePad.PaddingRight = UDim.new(0, 10)
	namePad.PaddingTop = UDim.new(0, 4)
	namePad.PaddingBottom = UDim.new(0, 4)
	namePad.Parent = recipeEditorNameBox
	local recipeCloseBtn = Instance.new("TextButton")
	recipeCloseBtn.Name = "Close"
	recipeCloseBtn.LayoutOrder = 2
	recipeCloseBtn.Size = UDim2.new(0, 36, 0, 28)
	recipeCloseBtn.BackgroundColor3 = Color3.fromRGB(70, 50, 50)
	recipeCloseBtn.BorderSizePixel = 0
	recipeCloseBtn.Text = "X"
	recipeCloseBtn.TextColor3 = Color3.new(1, 1, 1)
	recipeCloseBtn.TextSize = 14
	recipeCloseBtn.Font = Enum.Font.SourceSansSemibold
	recipeCloseBtn.ZIndex = 19
	recipeCloseBtn.Parent = nameRow
	recipeCloseBtn.MouseButton1Click:Connect(function()
		recipeEditorOverlay.Visible = false
	end)

	local slotW, slotH, slotGap, labelH = 160, 28, 8, 20

	local slotRow = Instance.new("Frame")
	slotRow.Name = "SlotRow"
	slotRow.LayoutOrder = 1
	slotRow.Size = UDim2.new(1, 0, 0, labelH + slotGap + slotH * 4 + slotGap * 3)
	slotRow.BackgroundTransparency = 1
	slotRow.ZIndex = 18
	slotRow.Parent = contentFrame

	local contentRow = Instance.new("UIListLayout")
	contentRow.FillDirection = Enum.FillDirection.Horizontal
	contentRow.VerticalAlignment = Enum.VerticalAlignment.Top
	contentRow.HorizontalAlignment = Enum.HorizontalAlignment.Center
	contentRow.Padding = UDim.new(0, 16)
	contentRow.SortOrder = Enum.SortOrder.LayoutOrder
	contentRow.Parent = slotRow

	-- Input column: "Inputs" heading + 4 dropdown slots (one field per slot, click opens list)
	local inputColumn = Instance.new("Frame")
	inputColumn.Name = "InputColumn"
	inputColumn.LayoutOrder = 1
	inputColumn.Size = UDim2.new(0, slotW, 0, labelH + slotGap + slotH * 4 + slotGap * 3)
	inputColumn.BackgroundTransparency = 1
	inputColumn.ZIndex = 18
	inputColumn.Parent = slotRow

	local inputList = Instance.new("UIListLayout")
	inputList.SortOrder = Enum.SortOrder.LayoutOrder
	inputList.Padding = UDim.new(0, slotGap)
	inputList.VerticalAlignment = Enum.VerticalAlignment.Top
	inputList.HorizontalAlignment = Enum.HorizontalAlignment.Right
	inputList.Parent = inputColumn

	local inputsHeading = Instance.new("TextLabel")
	inputsHeading.LayoutOrder = 1
	inputsHeading.Size = UDim2.new(0, slotW, 0, labelH)
	inputsHeading.BackgroundTransparency = 1
	inputsHeading.Text = "Inputs"
	inputsHeading.TextColor3 = Color3.new(0.6, 0.6, 0.65)
	inputsHeading.TextSize = 12
	inputsHeading.TextXAlignment = Enum.TextXAlignment.Center
	inputsHeading.ZIndex = 18
	inputsHeading.Parent = inputColumn

	for i = 1, 4 do
		local cell = Instance.new("Frame")
		cell.LayoutOrder = i + 1
		cell.Size = UDim2.new(0, slotW, 0, slotH)
		cell.BackgroundTransparency = 1
		cell.ZIndex = 18
		cell.Parent = inputColumn

		local btn = Instance.new("TextButton")
		btn.Size = UDim2.new(1, 0, 1, 0)
		btn.Position = UDim2.new(0, 0, 0, 0)
		btn.AnchorPoint = Vector2.new(0, 0)
		btn.BackgroundColor3 = Color3.fromRGB(42, 42, 46)
		btn.BorderSizePixel = 0
		btn.Text = "Select item…"
		btn.TextColor3 = Color3.new(0.5, 0.5, 0.55)
		btn.TextSize = 12
		btn.TextXAlignment = Enum.TextXAlignment.Right
		btn.ZIndex = 18
		btn.AutoButtonColor = true
		btn.Parent = cell
		local btnPad = Instance.new("UIPadding")
		btnPad.PaddingLeft = UDim.new(0, 8)
		btnPad.PaddingRight = UDim.new(0, 8)
		btnPad.PaddingTop = UDim.new(0, 4)
		btnPad.PaddingBottom = UDim.new(0, 4)
		btnPad.Parent = btn
		recipeEditorInputSlotGuis[i] = btn
		recipeEditorInputSlotCells[i] = cell
		btn.MouseButton1Click:Connect(function()
			showItemPickerForSlot(true, i, cell, btn)
		end)
	end

	-- Center: arrow only
	local centerColumn = Instance.new("Frame")
	centerColumn.Name = "CenterColumn"
	centerColumn.LayoutOrder = 2
	centerColumn.Size = UDim2.new(0, 48, 0, 40)
	centerColumn.BackgroundTransparency = 1
	centerColumn.ZIndex = 18
	centerColumn.Parent = slotRow

	local arrowLbl = Instance.new("TextLabel")
	arrowLbl.Size = UDim2.new(1, 0, 1, 0)
	arrowLbl.BackgroundTransparency = 1
	arrowLbl.Text = "→"
	arrowLbl.TextColor3 = Color3.fromRGB(100, 180, 255)
	arrowLbl.TextSize = 28
	arrowLbl.ZIndex = 18
	arrowLbl.Parent = centerColumn

	-- Output column: "Outputs" heading + 4 dropdown slots (one field per slot, click opens list)
	local outputColumn = Instance.new("Frame")
	outputColumn.Name = "OutputColumn"
	outputColumn.LayoutOrder = 3
	outputColumn.Size = UDim2.new(0, slotW, 0, labelH + slotGap + slotH * 4 + slotGap * 3)
	outputColumn.BackgroundTransparency = 1
	outputColumn.ZIndex = 18
	outputColumn.Parent = slotRow

	local outputList = Instance.new("UIListLayout")
	outputList.SortOrder = Enum.SortOrder.LayoutOrder
	outputList.Padding = UDim.new(0, slotGap)
	outputList.VerticalAlignment = Enum.VerticalAlignment.Top
	outputList.HorizontalAlignment = Enum.HorizontalAlignment.Left
	outputList.Parent = outputColumn

	local outputsHeading = Instance.new("TextLabel")
	outputsHeading.LayoutOrder = 1
	outputsHeading.Size = UDim2.new(0, slotW, 0, labelH)
	outputsHeading.BackgroundTransparency = 1
	outputsHeading.Text = "Outputs"
	outputsHeading.TextColor3 = Color3.new(0.6, 0.6, 0.65)
	outputsHeading.TextSize = 12
	outputsHeading.TextXAlignment = Enum.TextXAlignment.Center
	outputsHeading.ZIndex = 18
	outputsHeading.Parent = outputColumn

	for i = 1, 4 do
		local cell = Instance.new("Frame")
		cell.LayoutOrder = i + 1
		cell.Size = UDim2.new(0, slotW, 0, slotH)
		cell.BackgroundTransparency = 1
		cell.ZIndex = 18
		cell.Parent = outputColumn

		local btn = Instance.new("TextButton")
		btn.Size = UDim2.new(1, 0, 1, 0)
		btn.Position = UDim2.new(0, 0, 0, 0)
		btn.AnchorPoint = Vector2.new(0, 0)
		btn.BackgroundColor3 = Color3.fromRGB(42, 42, 46)
		btn.BorderSizePixel = 0
		btn.Text = "Select item…"
		btn.TextColor3 = Color3.new(0.5, 0.5, 0.55)
		btn.TextSize = 12
		btn.TextXAlignment = Enum.TextXAlignment.Left
		btn.ZIndex = 18
		btn.AutoButtonColor = true
		btn.Parent = cell
		local btnPad = Instance.new("UIPadding")
		btnPad.PaddingLeft = UDim.new(0, 8)
		btnPad.PaddingRight = UDim.new(0, 8)
		btnPad.PaddingTop = UDim.new(0, 4)
		btnPad.PaddingBottom = UDim.new(0, 4)
		btnPad.Parent = btn
		recipeEditorOutputSlotGuis[i] = btn
		recipeEditorOutputSlotCells[i] = cell
		btn.MouseButton1Click:Connect(function()
			showItemPickerForSlot(false, i, cell, btn)
		end)
	end

	-- Craft time row: centered below input/output area
	local craftRow = Instance.new("Frame")
	craftRow.Name = "CraftTimeRow"
	craftRow.LayoutOrder = 2
	craftRow.Size = UDim2.new(1, 0, 0, 36)
	craftRow.BackgroundTransparency = 1
	craftRow.ZIndex = 18
	craftRow.Parent = contentFrame

	local craftPad = Instance.new("UIPadding")
	craftPad.PaddingTop = UDim.new(0, 10)
	craftPad.PaddingBottom = UDim.new(0, 0)
	craftPad.Parent = craftRow

	local craftList = Instance.new("UIListLayout")
	craftList.FillDirection = Enum.FillDirection.Horizontal
	craftList.VerticalAlignment = Enum.VerticalAlignment.Center
	craftList.HorizontalAlignment = Enum.HorizontalAlignment.Center
	craftList.Padding = UDim.new(0, 10)
	craftList.SortOrder = Enum.SortOrder.LayoutOrder
	craftList.Parent = craftRow

	local craftTimeLbl = Instance.new("TextLabel")
	craftTimeLbl.LayoutOrder = 1
	craftTimeLbl.Size = UDim2.new(0, 90, 0, 28)
	craftTimeLbl.BackgroundTransparency = 1
	craftTimeLbl.Text = "Craft time (s)"
	craftTimeLbl.TextColor3 = Color3.new(0.6, 0.6, 0.65)
	craftTimeLbl.TextSize = 12
	craftTimeLbl.TextXAlignment = Enum.TextXAlignment.Left
	craftTimeLbl.ZIndex = 18
	craftTimeLbl.Parent = craftRow

	recipeEditorCraftTimeBox = Instance.new("TextBox")
	recipeEditorCraftTimeBox.LayoutOrder = 2
	recipeEditorCraftTimeBox.Size = UDim2.new(0, 64, 0, 28)
	recipeEditorCraftTimeBox.BackgroundColor3 = Color3.fromRGB(42, 42, 46)
	recipeEditorCraftTimeBox.BorderSizePixel = 0
	recipeEditorCraftTimeBox.Text = "1"
	recipeEditorCraftTimeBox.TextColor3 = Color3.new(1, 1, 1)
	recipeEditorCraftTimeBox.TextSize = 13
	recipeEditorCraftTimeBox.ZIndex = 18
	recipeEditorCraftTimeBox.Parent = craftRow
	local craftBoxCorner = Instance.new("UICorner")
	craftBoxCorner.CornerRadius = UDim.new(0, 6)
	craftBoxCorner.Parent = recipeEditorCraftTimeBox
	local craftBoxPad = Instance.new("UIPadding")
	craftBoxPad.PaddingLeft = UDim.new(0, 8)
	craftBoxPad.PaddingRight = UDim.new(0, 8)
	craftBoxPad.PaddingTop = UDim.new(0, 4)
	craftBoxPad.PaddingBottom = UDim.new(0, 4)
	craftBoxPad.Parent = recipeEditorCraftTimeBox

	-- ----- FOOTER BAR: [ Save ] [ Delete Recipe ] (closer to content)
	local footerBar = Instance.new("Frame")
	footerBar.Name = "FooterBar"
	footerBar.LayoutOrder = 2
	footerBar.Size = UDim2.new(1, 0, 0, 52)
	footerBar.BackgroundColor3 = Color3.fromRGB(28, 28, 30)
	footerBar.BorderSizePixel = 0
	footerBar.ZIndex = 18
	footerBar.Parent = recipeEditorFrame

	local footerPad = Instance.new("UIPadding")
	footerPad.PaddingLeft = UDim.new(0, 20)
	footerPad.PaddingRight = UDim.new(0, 20)
	footerPad.PaddingTop = UDim.new(0, 8)
	footerPad.PaddingBottom = UDim.new(0, 8)
	footerPad.Parent = footerBar

	local footerLayout = Instance.new("UIListLayout")
	footerLayout.FillDirection = Enum.FillDirection.Horizontal
	footerLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	footerLayout.HorizontalAlignment = Enum.HorizontalAlignment.Left
	footerLayout.Padding = UDim.new(0, 12)
	footerLayout.SortOrder = Enum.SortOrder.LayoutOrder
	footerLayout.Parent = footerBar

	local recSaveBtn = Instance.new("TextButton")
	recSaveBtn.LayoutOrder = 1
	recSaveBtn.Size = UDim2.new(0, 100, 0, 36)
	recSaveBtn.BackgroundColor3 = Color3.fromRGB(45, 120, 60)
	recSaveBtn.BorderSizePixel = 0
	recSaveBtn.Text = "Save"
	recSaveBtn.TextColor3 = Color3.new(1, 1, 1)
	recSaveBtn.TextSize = 14
	recSaveBtn.ZIndex = 19
	recSaveBtn.Parent = footerBar
	local saveCorner = Instance.new("UICorner")
	saveCorner.CornerRadius = UDim.new(0, 8)
	saveCorner.Parent = recSaveBtn

	local recDeleteBtn = Instance.new("TextButton")
	recDeleteBtn.LayoutOrder = 2
	recDeleteBtn.Size = UDim2.new(0, 130, 0, 36)
	recDeleteBtn.BackgroundColor3 = Color3.fromRGB(160, 55, 55)
	recDeleteBtn.BorderSizePixel = 0
	recDeleteBtn.Text = "Delete Recipe"
	recDeleteBtn.TextColor3 = Color3.new(1, 1, 1)
	recDeleteBtn.TextSize = 13
	recDeleteBtn.ZIndex = 19
	recDeleteBtn.Parent = footerBar
	local deleteCorner = Instance.new("UICorner")
	deleteCorner.CornerRadius = UDim.new(0, 8)
	deleteCorner.Parent = recDeleteBtn

	-- Container for dropdown overlay only (no UIListLayout); zero height so it doesn't affect layout
	recipeEditorDropdownHost = Instance.new("Frame")
	recipeEditorDropdownHost.Name = "DropdownOverlayHost"
	recipeEditorDropdownHost.LayoutOrder = 3
	recipeEditorDropdownHost.Size = UDim2.new(1, 0, 0, 0)
	recipeEditorDropdownHost.BackgroundTransparency = 1
	recipeEditorDropdownHost.ZIndex = 21
	recipeEditorDropdownHost.Parent = recipeEditorFrame

	-- Close overlay when clicking outside frame (overlay receives click)
	recipeEditorOverlay.MouseButton1Click:Connect(function()
		if not recipeEditorFrame:IsDescendantOf(game) then return end
		local pos = UserInputService:GetMouseLocation()
		local fr = recipeEditorFrame.AbsolutePosition
		local sz = recipeEditorFrame.AbsoluteSize
		if pos.X < fr.X or pos.X > fr.X + sz.X or pos.Y < fr.Y or pos.Y > fr.Y + sz.Y then
			recipeEditorOverlay.Visible = false
		end
	end)

	recSaveBtn.MouseButton1Click:Connect(function()
		local id = recipeEditorNameBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
		if id == "" then id = "NewRecipe" end
		local craftTime = tonumber(recipeEditorCraftTimeBox.Text) or 1
		local inputs, outputs = slotsToInputOutput(recipeEditorInputSlots, recipeEditorOutputSlots)
		if recipeEditorEditingIndex then
			local r = currentData.recipes[recipeEditorEditingIndex]
			r.id = id
			r.craftTime = craftTime
			r.inputs = inputs
			r.outputs = outputs
		else
			table.insert(currentData.recipes, { id = id, inputs = inputs, outputs = outputs, craftTime = craftTime })
		end
		recipeEditorOverlay.Visible = false
		rebuildRecipesContent()
		doSave()
	end)

	-- Delete recipe: overlay as sibling of popup (over entire popup), so layout inside popup is not affected – no ghost fields
	recipeDeleteConfirmOverlay = Instance.new("TextButton")
	recipeDeleteConfirmOverlay.Name = "RecipeDeleteConfirm"
	recipeDeleteConfirmOverlay.Size = UDim2.new(0, popupW, 0, popupH)
	recipeDeleteConfirmOverlay.Position = UDim2.new(0.5, 0, 0.5, 0)
	recipeDeleteConfirmOverlay.AnchorPoint = Vector2.new(0.5, 0.5)
	recipeDeleteConfirmOverlay.BackgroundColor3 = Color3.fromRGB(20, 20, 22)
	recipeDeleteConfirmOverlay.BackgroundTransparency = 0
	recipeDeleteConfirmOverlay.Text = ""
	recipeDeleteConfirmOverlay.AutoButtonColor = false
	recipeDeleteConfirmOverlay.Visible = false
	recipeDeleteConfirmOverlay.ZIndex = 18
	recipeDeleteConfirmOverlay.Parent = recipeEditorOverlay

	local recDelFrame = Instance.new("Frame")
	recDelFrame.Size = UDim2.new(0, 260, 0, 100)
	recDelFrame.Position = UDim2.new(0.5, -130, 0.5, -50)
	recDelFrame.BackgroundColor3 = Color3.fromRGB(50, 50, 50)
	recDelFrame.BorderSizePixel = 0
	recDelFrame.ZIndex = 51
	recDelFrame.Parent = recipeDeleteConfirmOverlay
	local recDelCorner = Instance.new("UICorner")
	recDelCorner.CornerRadius = UDim.new(0, 8)
	recDelCorner.Parent = recDelFrame
	local recDelTitle = Instance.new("TextLabel")
	recDelTitle.Size = UDim2.new(1, -20, 0, 32)
	recDelTitle.Position = UDim2.new(0, 10, 0, 8)
	recDelTitle.BackgroundTransparency = 1
	recDelTitle.Text = "Delete this recipe?"
	recDelTitle.TextColor3 = Color3.new(1, 1, 1)
	recDelTitle.TextSize = 14
	recDelTitle.ZIndex = 52
	recDelTitle.Parent = recDelFrame
	local recDelYes = Instance.new("TextButton")
	recDelYes.Size = UDim2.new(0, 80, 0, 28)
	recDelYes.Position = UDim2.new(0, 20, 0, 48)
	recDelYes.BackgroundColor3 = Color3.fromRGB(120, 50, 50)
	recDelYes.Text = "Yes"
	recDelYes.TextColor3 = Color3.new(1, 1, 1)
	recDelYes.TextSize = 12
	recDelYes.ZIndex = 52
	recDelYes.Parent = recDelFrame
	local recDelNo = Instance.new("TextButton")
	recDelNo.Size = UDim2.new(0, 80, 0, 28)
	recDelNo.Position = UDim2.new(0, 110, 0, 48)
	recDelNo.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
	recDelNo.Text = "Cancel"
	recDelNo.TextColor3 = Color3.new(1, 1, 1)
	recDelNo.TextSize = 12
	recDelNo.ZIndex = 52
	recDelNo.Parent = recDelFrame

	recDeleteBtn.MouseButton1Click:Connect(function()
		recipeDeleteConfirmOverlay.Visible = true
	end)
	recDelYes.MouseButton1Click:Connect(function()
		if recipeEditorEditingIndex then
			table.remove(currentData.recipes, recipeEditorEditingIndex)
			rebuildRecipesContent()
			doSave()
		end
		recipeDeleteConfirmOverlay.Visible = false
		recipeEditorOverlay.Visible = false
	end)
	recDelNo.MouseButton1Click:Connect(function()
		recipeDeleteConfirmOverlay.Visible = false
	end)
end

-- Antall synlige slots: 1 når tomt, øker med 1 for hvert fylt felt (maks 4)
local function getVisibleInputCount()
	local n = 0
	for i = 1, 4 do
		if recipeEditorInputSlots[i] then n = i else break end
	end
	return math.max(1, math.min(4, n + 1))
end
local function getVisibleOutputCount()
	local n = 0
	for i = 1, 4 do
		if recipeEditorOutputSlots[i] then n = i else break end
	end
	return math.max(1, math.min(4, n + 1))
end

local function slotColumnHeight(n)
	return RECIPE_LABEL_H + RECIPE_SLOT_GAP + n * RECIPE_SLOT_H + (n - 1) * RECIPE_SLOT_GAP
end

function refreshRecipeEditorSlots()
	local visibleInputs = getVisibleInputCount()
	local visibleOutputs = getVisibleOutputCount()

	for i = 1, 4 do
		recipeEditorInputSlotCells[i].Visible = (i <= visibleInputs)
		recipeEditorOutputSlotCells[i].Visible = (i <= visibleOutputs)
	end

	local inputColumn = recipeEditorInputSlotCells[1].Parent
	local outputColumn = recipeEditorOutputSlotCells[1].Parent
	local slotRow = inputColumn.Parent
	inputColumn.Size = UDim2.new(0, RECIPE_SLOT_W, 0, slotColumnHeight(visibleInputs))
	outputColumn.Size = UDim2.new(0, RECIPE_SLOT_W, 0, slotColumnHeight(visibleOutputs))
	slotRow.Size = UDim2.new(1, 0, 0, math.max(slotColumnHeight(visibleInputs), slotColumnHeight(visibleOutputs)))

	for i = 1, 4 do
		local s = recipeEditorInputSlots[i]
		local txt = s and (getItemDisplayName(s.item) .. (s.amount > 1 and (" x" .. s.amount) or "")) or "Select item…"
		recipeEditorInputSlotGuis[i].Text = txt
		recipeEditorInputSlotGuis[i].TextColor3 = s and Color3.new(1, 1, 1) or Color3.new(0.5, 0.5, 0.55)
		s = recipeEditorOutputSlots[i]
		txt = s and (getItemDisplayName(s.item) .. (s.amount > 1 and (" x" .. s.amount) or "")) or "Select item…"
		recipeEditorOutputSlotGuis[i].Text = txt
		recipeEditorOutputSlotGuis[i].TextColor3 = s and Color3.new(1, 1, 1) or Color3.new(0.5, 0.5, 0.55)
	end
end

-- Item-picker: dropdown parented to slot cell (no UIListLayout), positioned under field by Position only
local POPUP_H_PX = 420
showItemPickerForSlot = function(isInput, slotIndex, slotCell, slotButton)
	-- Close any already open picker (only one open at a time + close on "click outside")
	if recipeEditorCurrentPickerClose then
		recipeEditorCurrentPickerClose()
		recipeEditorCurrentPickerClose = nil
	end

	-- Raise layer so the dropdown sits above other fields, craft time and footer
	local column = slotCell.Parent
	local slotRow = column.Parent
	local contentFrame = slotRow.Parent
	local originalContentZ = contentFrame.ZIndex
	local originalRowZ = slotRow.ZIndex
	local originalColumnZ = column.ZIndex
	local originalCellZ = slotCell.ZIndex
	contentFrame.ZIndex = 30
	slotRow.ZIndex = 30
	column.ZIndex = 30
	slotCell.ZIndex = 30

	-- Overlay: full popup, parented to host (container with no UIListLayout, inside popup)
	local pickerOverlay = Instance.new("TextButton")
	pickerOverlay.Size = UDim2.new(1, 0, 0, POPUP_H_PX)
	pickerOverlay.Position = UDim2.new(0, 0, -POPUP_H_PX, 0)
	pickerOverlay.AnchorPoint = Vector2.new(0, 0)
	pickerOverlay.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	pickerOverlay.BackgroundTransparency = 0.4
	pickerOverlay.Text = ""
	pickerOverlay.ZIndex = 22
	pickerOverlay.AutoButtonColor = false
	pickerOverlay.Parent = recipeEditorDropdownHost

	local rowH = 28
	local maxDropH = 220

	-- Exclude items already selected in other slots (same column)
	local usedInOtherSlots = {}
	if isInput then
		for j = 1, 4 do
			if j ~= slotIndex and recipeEditorInputSlots[j] and recipeEditorInputSlots[j].item then
				usedInOtherSlots[recipeEditorInputSlots[j].item] = true
			end
		end
	else
		for j = 1, 4 do
			if j ~= slotIndex and recipeEditorOutputSlots[j] and recipeEditorOutputSlots[j].item then
				usedInOtherSlots[recipeEditorOutputSlots[j].item] = true
			end
		end
	end
	local sorted = {}
	for _, it in ipairs(currentData.items) do
		if not usedInOtherSlots[it.id] then
			sorted[#sorted + 1] = it
		end
	end
	table.sort(sorted, function(a, b)
		local na = (a.name and a.name ~= "" and a.name) or a.id or ""
		local nb = (b.name and b.name ~= "" and b.name) or b.id or ""
		return string.lower(na) < string.lower(nb)
	end)
	-- +1 rad for "No item"
	local dropH = math.min(maxDropH, (#sorted + 1) * (rowH + 2) + 12)

	-- Dropdown: parent to slot cell (no UIListLayout), directly under field by Position, expand downward
	local pickerFrame = Instance.new("Frame")
	pickerFrame.AnchorPoint = Vector2.new(0, 0)
	pickerFrame.Position = UDim2.new(0, 0, 1, 0)
	pickerFrame.Size = UDim2.new(1, 0, 0, dropH)
	pickerFrame.BackgroundColor3 = Color3.fromRGB(38, 38, 42)
	pickerFrame.BorderSizePixel = 0
	pickerFrame.ZIndex = 23
	pickerFrame.ClipsDescendants = true
	pickerFrame.Parent = slotCell
	local pickerCorner = Instance.new("UICorner")
	pickerCorner.CornerRadius = UDim.new(0, 8)
	pickerCorner.Parent = pickerFrame
	local pickerPad = Instance.new("UIPadding")
	pickerPad.PaddingTop = UDim.new(0, 6)
	pickerPad.PaddingBottom = UDim.new(0, 6)
	pickerPad.PaddingLeft = UDim.new(0, 6)
	pickerPad.PaddingRight = UDim.new(0, 6)
	pickerPad.Parent = pickerFrame

	local scroll = Instance.new("ScrollingFrame")
	scroll.Size = UDim2.new(1, 0, 1, 0)
	scroll.Position = UDim2.new(0, 0, 0, 0)
	scroll.BackgroundColor3 = Color3.fromRGB(38, 38, 42)
	scroll.BackgroundTransparency = 0
	scroll.ScrollBarThickness = 6
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.ZIndex = 23
	scroll.Parent = pickerFrame
	local list = Instance.new("UIListLayout")
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Padding = UDim.new(0, 2)
	list.Parent = scroll

	local inputBeganConn = nil

	local function closePicker()
		recipeEditorCurrentPickerClose = nil
		if inputBeganConn then
			inputBeganConn:Disconnect()
			inputBeganConn = nil
		end
		contentFrame.ZIndex = originalContentZ
		slotRow.ZIndex = originalRowZ
		column.ZIndex = originalColumnZ
		slotCell.ZIndex = originalCellZ
		if pickerOverlay.Parent then pickerOverlay:Destroy() end
		if pickerFrame.Parent then pickerFrame:Destroy() end
	end

	-- Click outside dropdown: close (InputBegan catches all clicks; check if outside pickerFrame)
	inputBeganConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
		if gameProcessed then return end
		if not pickerFrame.Parent then return end
		local pos = UserInputService:GetMouseLocation()
		local ap = pickerFrame.AbsolutePosition
		local asz = pickerFrame.AbsoluteSize
		if pos.X >= ap.X and pos.X <= ap.X + asz.X and pos.Y >= ap.Y and pos.Y <= ap.Y + asz.Y then
			return -- click inside dropdown, don't close
		end
		closePicker()
	end)

	-- Valg for å tømme sloten
	local emptyOpt = Instance.new("TextButton")
	emptyOpt.Size = UDim2.new(1, -8, 0, rowH)
	emptyOpt.BackgroundColor3 = Color3.fromRGB(55, 50, 45)
	emptyOpt.BorderSizePixel = 0
	emptyOpt.Text = "No item"
	emptyOpt.TextColor3 = Color3.new(0.7, 0.65, 0.6)
	emptyOpt.TextSize = 13
	emptyOpt.TextXAlignment = Enum.TextXAlignment.Left
	emptyOpt.LayoutOrder = 0
	emptyOpt.ZIndex = 24
	emptyOpt.AutoButtonColor = true
	emptyOpt.Parent = scroll
	local emptyPad = Instance.new("UIPadding")
	emptyPad.PaddingLeft = UDim.new(0, 10)
	emptyPad.PaddingRight = UDim.new(0, 10)
	emptyPad.PaddingTop = UDim.new(0, 6)
	emptyPad.PaddingBottom = UDim.new(0, 6)
	emptyPad.Parent = emptyOpt
	emptyOpt.MouseButton1Click:Connect(function()
		if isInput then
			recipeEditorInputSlots[slotIndex] = nil
		else
			recipeEditorOutputSlots[slotIndex] = nil
		end
		refreshRecipeEditorSlots()
		task.defer(closePicker)
	end)

	for order, item in ipairs(sorted) do
		local opt = Instance.new("TextButton")
		opt.Size = UDim2.new(1, -8, 0, rowH)
		opt.BackgroundColor3 = Color3.fromRGB(48, 48, 52)
		opt.BorderSizePixel = 0
		opt.Text = (item.name and item.name ~= "" and item.name) or item.id or "?"
		opt.TextColor3 = Color3.new(1, 1, 1)
		opt.TextSize = 13
		opt.TextXAlignment = Enum.TextXAlignment.Left
		opt.LayoutOrder = order
		opt.ZIndex = 24
		opt.AutoButtonColor = true
		opt.Parent = scroll
		local optPad = Instance.new("UIPadding")
		optPad.PaddingLeft = UDim.new(0, 10)
		optPad.PaddingRight = UDim.new(0, 10)
		optPad.PaddingTop = UDim.new(0, 6)
		optPad.PaddingBottom = UDim.new(0, 6)
		optPad.Parent = opt
		opt.MouseButton1Click:Connect(function()
			if isInput then
				recipeEditorInputSlots[slotIndex] = { item = item.id, amount = 1 }
			else
				recipeEditorOutputSlots[slotIndex] = { item = item.id, amount = 1 }
			end
			refreshRecipeEditorSlots()
			task.defer(closePicker)
		end)
	end

	recipeEditorCurrentPickerClose = closePicker
end

local function openRecipeEditor(recipeIndex)
	recipeEditorEditingIndex = recipeIndex
	local recipe = recipeIndex and currentData.recipes[recipeIndex] or nil
	recipeEditorNameBox.Text = recipe and (recipe.id or "") or "New Recipe"
	recipeEditorCraftTimeBox.Text = recipe and tostring(recipe.craftTime or 1) or "1"
	for i = 1, 4 do
		recipeEditorInputSlots[i] = nil
		recipeEditorOutputSlots[i] = nil
	end
	if recipe then
		local inSlots = recipeToInputSlots(recipe)
		local outSlots = recipeToOutputSlots(recipe)
		for i = 1, 4 do
			recipeEditorInputSlots[i] = inSlots[i]
			recipeEditorOutputSlots[i] = outSlots[i]
		end
	end
	recipeEditorOverlay.Visible = true
	refreshRecipeEditorSlots()
end

rebuildRecipesContent = function()
	for _, c in ipairs(recipesForm:GetChildren()) do c:Destroy() end

	local listLayoutRecipes = Instance.new("UIListLayout")
	listLayoutRecipes.Padding = UDim.new(0, 6)
	listLayoutRecipes.SortOrder = Enum.SortOrder.LayoutOrder
	listLayoutRecipes.VerticalAlignment = Enum.VerticalAlignment.Top
	listLayoutRecipes.Parent = recipesForm

	-- READ_ONLY_MODE: Editing disabled intentionally. Add Recipe button hidden.
	-- local addRecipeBtn = Instance.new("TextButton")
	-- addRecipeBtn.Name = "AddRecipe" ... addRecipeBtn.Text = "+ Add Recipe" ... addRecipeBtn.Parent = recipesForm
	-- addRecipeBtn.MouseButton1Click:Connect(function() ... openRecipeEditor(...) end)
	local addRecipeBtnPlaceholder = Instance.new("Frame")
	addRecipeBtnPlaceholder.Name = "AddRecipe"
	addRecipeBtnPlaceholder.LayoutOrder = 1
	addRecipeBtnPlaceholder.Size = UDim2.new(1, -8, 0, 0)
	addRecipeBtnPlaceholder.Visible = false
	addRecipeBtnPlaceholder.Parent = recipesForm

	local scrollRecipes = Instance.new("ScrollingFrame")
	scrollRecipes.Name = "RecipeScroll"
	scrollRecipes.Size = UDim2.new(1, 0, 1, 0)
	scrollRecipes.Position = UDim2.new(0, 0, 0, 0)
	scrollRecipes.BackgroundTransparency = 1
	scrollRecipes.ScrollBarThickness = 6
	scrollRecipes.CanvasSize = UDim2.new(0, 0, 0, 0)
	scrollRecipes.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scrollRecipes.LayoutOrder = 2
	scrollRecipes.Parent = recipesForm

	local scrollList = Instance.new("UIListLayout")
	scrollList.Padding = UDim.new(0, 4)
	scrollList.SortOrder = Enum.SortOrder.LayoutOrder
	scrollList.VerticalAlignment = Enum.VerticalAlignment.Top
	scrollList.Parent = scrollRecipes

	local sorted = {}
	for i, recipe in ipairs(currentData.recipes) do
		sorted[#sorted + 1] = { index = i, recipe = recipe }
	end
	table.sort(sorted, function(a, b)
		local na = (a.recipe.id and a.recipe.id ~= "" and a.recipe.id) or "Recipe"
		local nb = (b.recipe.id and b.recipe.id ~= "" and b.recipe.id) or "Recipe"
		return string.lower(na) < string.lower(nb)
	end)

	for order, entry in ipairs(sorted) do
		local recipe = entry.recipe
		local row = createListRow(recipe, "recipe")
		row.LayoutOrder = order
		row.Parent = scrollRecipes
	end
end

local function loadFromServer()
	local ok, data = getData()
	if ok and data then
		currentData.items = copyArrayOfTables(data.items or {})
		currentData.recipes = copyArrayOfTables(data.recipes or {})
		selectedItemIndex = nil
		selectedRecipeIndex = nil
		rebuildItemsList()
		rebuildRecipesContent()
	end
end

tabItems.MouseButton1Click:Connect(function()
	content:FindFirstChild("ItemsLeft").Visible = true
	content:FindFirstChild("ItemsForm").Visible = true
	recipesForm.Visible = false
	tabItems.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
	tabRecipes.BackgroundColor3 = Color3.fromRGB(50, 50, 50)
	tabRecipes.TextColor3 = Color3.new(0.8, 0.8, 0.8)
	tabItems.TextColor3 = Color3.new(1, 1, 1)
end)

tabRecipes.MouseButton1Click:Connect(function()
	content:FindFirstChild("ItemsLeft").Visible = false
	content:FindFirstChild("ItemsForm").Visible = false
	recipesForm.Visible = true
	tabRecipes.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
	tabItems.BackgroundColor3 = Color3.fromRGB(50, 50, 50)
	tabItems.TextColor3 = Color3.new(0.8, 0.8, 0.8)
	tabRecipes.TextColor3 = Color3.new(1, 1, 1)
end)

-- READ_ONLY_MODE: Editing disabled intentionally. No add-item popup.
-- addItemBtn.MouseButton1Click:Connect(function()
-- 	popupOverlay.Visible = true ...
-- end)

-- READ_ONLY_MODE: Editing disabled intentionally. No save/cancel from popup.
-- popupLagre.MouseButton1Click:Connect(function() ... doSave() end)
-- popupAvbryt.MouseButton1Click:Connect(function() popupOverlay.Visible = false end)

-- READ_ONLY_MODE: Editing disabled intentionally. No delete confirm.
-- confirmJa.MouseButton1Click:Connect(function() ... end)
-- confirmAvbryt.MouseButton1Click:Connect(function() ... end)
-- confirmOverlay.MouseButton1Click:Connect(function() ... end)
-- popupOverlay.MouseButton1Click:Connect(function() popupOverlay.Visible = false end)

-- READ_ONLY_MODE: Editing disabled intentionally. No tab focus in popup.
-- UserInputService.InputBegan:Connect(function(input, gameProcessed) ... end)

loadFromServer()

-- F6: toggle Factory Editor
UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed then return end
	if input.KeyCode == Enum.KeyCode.F6 then
		main.Visible = not main.Visible
	end
end)
