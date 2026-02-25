--[[
	DevTestPanelClient - LocalScript: creates dev test panel and fires RunDevTest to server.
	Only runs when RunDevTest exists in ReplicatedStorage (server sets when Config.DEV_MODE == true).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

-- Ordered list: { text = button label, name = testName } (must match server FactoryAPITest.runTest names)
local BUTTON_TESTS = {
	{ text = "Basic Flow Test", name = "basicFlow" },
	{ text = "Reset Factory", name = "resetFactory" },
	{ text = "V1 Brutal Test", name = "V1BrutalTest" },
	{ text = "Engine Validation Suite", name = "EngineValidationSuite" },
	{ text = "API Test Suite", name = "APITestSuite" },
	{ text = "Behaviour Test Suite", name = "BehaviourTestSuite" },
	{ text = "Deterministic Test", name = "DeterministicTest" },
	{ text = "Spawn Iron Line", name = "SpawnIronLine" },
}

local runEvent = ReplicatedStorage:WaitForChild("RunDevTest", 10)
if not runEvent or not runEvent:IsA("RemoteEvent") then
	warn("[DevPanel] RunDevTest not found (DEV_MODE off?). Panel not loaded.")
	return
end

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local gui = Instance.new("ScreenGui")
gui.Name = "DevTestPanel"
gui.ResetOnSpawn = false

local frame = Instance.new("Frame")
frame.Name = "Frame"
frame.Size = UDim2.new(0, 200, 0, 360)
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
	local label = pair.text
	local testName = pair.name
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
		runEvent:FireServer(testName)
	end)
end

local dumpResultRemote = ReplicatedStorage:FindFirstChild("SnapshotDumpResult")
local dumpBtn = Instance.new("TextButton")
dumpBtn.Name = "DumpSnapshot"
dumpBtn.Text = "Dump Snapshot"
dumpBtn.Size = UDim2.new(1, -16, 0, 32)
dumpBtn.LayoutOrder = #BUTTON_TESTS + 1
dumpBtn.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
dumpBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
dumpBtn.BorderSizePixel = 0
dumpBtn.Parent = frame
dumpBtn.Activated:Connect(function()
	local r = ReplicatedStorage:FindFirstChild("RequestSnapshotDump")
	if r and r:IsA("RemoteEvent") then
		r:FireServer()
	else
		warn("[DevPanel] RequestSnapshotDump not found")
	end
end)

-- Clear All Items (klikk to ganger innen 3 s for å bekrefte)
local clearItemsBtn = Instance.new("TextButton")
clearItemsBtn.Name = "ClearAllItems"
clearItemsBtn.Text = "Clear All Items"
clearItemsBtn.Size = UDim2.new(1, -16, 0, 32)
clearItemsBtn.LayoutOrder = #BUTTON_TESTS + 2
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
			warn("[DevPanel] ClearFactoryItems not found")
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

if dumpResultRemote and dumpResultRemote:IsA("RemoteEvent") then
	dumpResultRemote.OnClientEvent:Connect(function(message)
		print("[Snapshot] ", message)
		local feedback = frame:FindFirstChild("DumpSnapshotFeedback")
		if feedback then feedback:Destroy() end
		feedback = Instance.new("TextLabel")
		feedback.Name = "DumpSnapshotFeedback"
		feedback.Size = UDim2.new(1, -16, 0, 24)
		feedback.LayoutOrder = #BUTTON_TESTS + 3
		feedback.Text = message
		feedback.TextColor3 = Color3.fromRGB(180, 255, 180)
		feedback.BackgroundTransparency = 1
		feedback.TextSize = 12
		feedback.Parent = frame
		task.delay(4, function()
			if feedback and feedback.Parent then feedback:Destroy() end
		end)
	end)
end

gui.Parent = playerGui
