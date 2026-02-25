--[[
	MachineRecipeSelector - When player interacts with a machine (ProximityPrompt),
	opens a list of compatible recipes (filtered by machine MaxInputs/MaxOutputs).
	On select, sends recipe to server; server validates and sets CurrentRecipe.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local player = Players.LocalPlayer
local gui = player:WaitForChild("PlayerGui")

local openMachineRecipeGUI = ReplicatedStorage:WaitForChild("OpenMachineRecipeGUI", 10)
local getCompatibleRF = ReplicatedStorage:WaitForChild("GetCompatibleRecipesForMachine", 10)
local setMachineRecipeRE = ReplicatedStorage:WaitForChild("SetMachineRecipe", 10)
if not openMachineRecipeGUI or not getCompatibleRF or not setMachineRecipeRE then return end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "MachineRecipeSelector"
screenGui.ResetOnSpawn = false
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

local main = Instance.new("Frame")
main.Name = "Main"
main.Size = UDim2.new(0, 280, 0, 320)
main.Position = UDim2.new(0.5, -140, 0.5, -160)
main.BackgroundColor3 = Color3.fromRGB(40, 40, 42)
main.BorderSizePixel = 0
main.Visible = false
main.Parent = screenGui

local corner = Instance.new("UICorner")
corner.CornerRadius = UDim.new(0, 8)
corner.Parent = main

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -20, 0, 32)
title.Position = UDim2.new(0, 10, 0, 8)
title.BackgroundTransparency = 1
title.Text = "Select Recipe"
title.TextColor3 = Color3.new(1, 1, 1)
title.TextSize = 16
title.Font = Enum.Font.SourceSansSemibold
title.Parent = main

local listScroll = Instance.new("ScrollingFrame")
listScroll.Name = "List"
listScroll.Size = UDim2.new(1, -20, 1, -48)
listScroll.Position = UDim2.new(0, 10, 0, 44)
listScroll.BackgroundColor3 = Color3.fromRGB(32, 32, 34)
listScroll.BorderSizePixel = 0
listScroll.ScrollBarThickness = 6
listScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
listScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
listScroll.Parent = main

local listLayout = Instance.new("UIListLayout")
listLayout.Padding = UDim.new(0, 4)
listLayout.SortOrder = Enum.SortOrder.LayoutOrder
listLayout.Parent = listScroll

local closeBtn = Instance.new("TextButton")
closeBtn.Size = UDim2.new(0, 80, 0, 28)
closeBtn.Position = UDim2.new(1, -90, 1, -36)
closeBtn.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
closeBtn.BorderSizePixel = 0
closeBtn.Text = "Close"
closeBtn.TextColor3 = Color3.new(1, 1, 1)
closeBtn.TextSize = 12
closeBtn.Parent = main

screenGui.Parent = gui

local function close()
	main.Visible = false
end

closeBtn.MouseButton1Click:Connect(close)

openMachineRecipeGUI.OnClientEvent:Connect(function()
	main.Visible = true
	for _, c in ipairs(listScroll:GetChildren()) do
		if c:IsA("GuiObject") then c:Destroy() end
	end
	local ok, list = pcall(function()
		return getCompatibleRF:InvokeServer()
	end)
	if not ok or type(list) ~= "table" then
		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -8, 0, 24)
		lbl.BackgroundTransparency = 1
		lbl.Text = "No recipes or error"
		lbl.TextColor3 = Color3.new(0.7, 0.7, 0.7)
		lbl.TextSize = 12
		lbl.Parent = listScroll
		return
	end
	-- "None" option: clear current recipe
	local noneBtn = Instance.new("TextButton")
	noneBtn.Size = UDim2.new(1, -8, 0, 32)
	noneBtn.BackgroundColor3 = Color3.fromRGB(80, 40, 40)
	noneBtn.BorderSizePixel = 0
	noneBtn.Text = "None (clear recipe)"
	noneBtn.TextColor3 = Color3.fromRGB(255, 180, 180)
	noneBtn.TextSize = 13
	noneBtn.TextXAlignment = Enum.TextXAlignment.Left
	noneBtn.LayoutOrder = 0
	noneBtn.Parent = listScroll
	noneBtn.MouseButton1Click:Connect(function()
		setMachineRecipeRE:FireServer("NONE")
		close()
	end)

	for i, entry in ipairs(list) do
		local id = entry.id or entry.name or ("Recipe " .. i)
		local btn = Instance.new("TextButton")
		btn.Size = UDim2.new(1, -8, 0, 32)
		btn.BackgroundColor3 = Color3.fromRGB(50, 50, 55)
		btn.BorderSizePixel = 0
		btn.Text = entry.name or id
		btn.TextColor3 = Color3.new(1, 1, 1)
		btn.TextSize = 13
		btn.TextXAlignment = Enum.TextXAlignment.Left
		btn.LayoutOrder = i
		btn.Parent = listScroll
		btn.MouseButton1Click:Connect(function()
			setMachineRecipeRE:FireServer(id)
			close()
		end)
	end
end)
