--[[
	DevTestPanel - Minimal ScreenGui with buttons that trigger FactoryAPITest.
	DEV TOOL ONLY. Spawned at runtime only when Config.DEV_MODE == true.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DevTestPanel = {}

-- Ordered list: { label, testName }
local BUTTON_TESTS = {
	{ "Basic Flow Test", "basicFlow" },
	{ "Reset Factory", "resetFactory" },
	{ "V1 Brutal Test", "V1BrutalTest" },
	{ "Engine Validation Suite", "EngineValidationSuite" },
	{ "API Test Suite", "APITestSuite" },
	{ "Behaviour Test Suite", "BehaviourTestSuite" },
}

function DevTestPanel.create(player, runDevTestRemote)
	if not player or not player:FindFirstChild("PlayerGui") then return end
	if not runDevTestRemote or not runDevTestRemote:IsA("RemoteEvent") then return end

	local gui = Instance.new("ScreenGui")
	gui.Name = "DevTestPanel"
	gui.ResetOnSpawn = false

	local frame = Instance.new("Frame")
	frame.Name = "Frame"
	frame.Size = UDim2.new(0, 200, 0, 320)
	frame.Position = UDim2.new(0, 10, 0, 10)
	frame.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
	frame.BorderSizePixel = 1
	frame.Parent = gui

	local listLayout = Instance.new("UIListLayout")
	listLayout.Padding = UDim.new(0, 4)
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Parent = frame

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 8)
	padding.PaddingLeft = UDim.new(0, 8)
	padding.PaddingRight = UDim.new(0, 8)
	padding.PaddingBottom = UDim.new(0, 8)
	padding.Parent = frame

	for layoutOrder, pair in ipairs(BUTTON_TESTS) do
		local label, testName = pair[1], pair[2]
		local btn = Instance.new("TextButton")
		btn.Name = label:gsub("%s+", "")
		btn.Size = UDim2.new(1, -16, 0, 32)
		btn.LayoutOrder = layoutOrder
		btn.Text = label
		btn.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
		btn.TextColor3 = Color3.fromRGB(255, 255, 255)
		btn.BorderSizePixel = 0
		btn.Parent = frame
		btn.Activated:Connect(function()
			runDevTestRemote:FireServer(testName)
		end)
	end

	local ironBtn = Instance.new("TextButton")
	ironBtn.Name = "SpawnIronLineButton"
	ironBtn.Text = "Spawn Iron Line"
	ironBtn.Size = UDim2.new(0, 160, 0, 30)
	ironBtn.LayoutOrder = #BUTTON_TESTS + 1
	ironBtn.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
	ironBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	ironBtn.BorderSizePixel = 0
	ironBtn.Parent = frame
	ironBtn.MouseButton1Click:Connect(function()
		local remote = ReplicatedStorage:FindFirstChild("RunDevTest")
		if remote then
			remote:FireServer("SpawnIronLine")
		else
			warn("RunDevTest remote missing")
		end
	end)

	local dumpBtn = Instance.new("TextButton")
	dumpBtn.Name = "DumpSnapshot"
	dumpBtn.Text = "Dump Snapshot"
	dumpBtn.Size = UDim2.new(1, -16, 0, 32)
	dumpBtn.LayoutOrder = #BUTTON_TESTS + 2
	dumpBtn.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
	dumpBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	dumpBtn.BorderSizePixel = 0
	dumpBtn.Parent = frame
	dumpBtn.Activated:Connect(function()
		local remote = ReplicatedStorage:FindFirstChild("RequestSnapshotDump")
		if remote and remote:IsA("RemoteEvent") then
			remote:FireServer()
		end
	end)

	-- Clear All Items med "Are you sure?"-bekreftelse (klikk igjen innen 3 s)
	local clearItemsBtn = Instance.new("TextButton")
	clearItemsBtn.Name = "ClearAllItems"
	clearItemsBtn.Text = "Clear All Items"
	clearItemsBtn.Size = UDim2.new(1, -16, 0, 32)
	clearItemsBtn.LayoutOrder = #BUTTON_TESTS + 3
	clearItemsBtn.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
	clearItemsBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	clearItemsBtn.BorderSizePixel = 0
	clearItemsBtn.Parent = frame
	local clearConfirmTime = 0
	clearItemsBtn.Activated:Connect(function()
		local now = tick()
		if now - clearConfirmTime < 3 and clearConfirmTime > 0 then
			clearConfirmTime = 0
			clearItemsBtn.Text = "Clear All Items"
			local remote = ReplicatedStorage:FindFirstChild("ClearFactoryItems")
			if remote and remote:IsA("RemoteEvent") then
				remote:FireServer()
			else
				warn("[DevTestPanel] ClearFactoryItems RemoteEvent missing")
			end
		else
			clearConfirmTime = now
			clearItemsBtn.Text = "Sure? Click again"
			task.delay(3, function()
				if clearItemsBtn and clearItemsBtn.Parent and clearConfirmTime > 0 and tick() - clearConfirmTime >= 3 then
					clearItemsBtn.Text = "Clear All Items"
					clearConfirmTime = 0
				end
			end)
		end
	end)

	gui.Parent = player:FindFirstChild("PlayerGui")
end

return DevTestPanel
