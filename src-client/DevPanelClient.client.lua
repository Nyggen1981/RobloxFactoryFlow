--[[
	DevPanelClient - LocalScript in StarterPlayerScripts.
	Creates dev panel UI and buttons client-side. Fires RunDevTest to server.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local player = game.Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

-- Ensure DevPanel and Frame exist (create if missing so WaitForChild succeeds)
local gui = playerGui:FindFirstChild("DevPanel")
if not gui then
	gui = Instance.new("ScreenGui")
	gui.Name = "DevPanel"
	gui.ResetOnSpawn = false
	local frame = Instance.new("Frame")
	frame.Name = "Frame"
	frame.Size = UDim2.new(0, 200, 0, 280)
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
	gui.Parent = playerGui
end

gui = playerGui:WaitForChild("DevPanel")
local frame = gui:WaitForChild("Frame")

-- RunDevTest remote (server creates when DEV_MODE). Wait briefly so server has time to create it.
local remote = ReplicatedStorage:WaitForChild("RunDevTest", 5)
if not remote or not remote:IsA("RemoteEvent") then
	warn("[DevPanel] RunDevTest remote missing (DEV_MODE off?). Buttons may not work.")
end

-- Ordered list: { label, testName }
local BUTTON_TESTS = {
	{ "Basic Flow Test", "basicFlow" },
	{ "Reset Factory", "resetFactory" },
	{ "V1 Brutal Test", "V1BrutalTest" },
	{ "Engine Validation Suite", "EngineValidationSuite" },
	{ "API Test Suite", "APITestSuite" },
	{ "Behaviour Test Suite", "BehaviourTestSuite" },
}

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
		if remote then
			remote:FireServer(testName)
		else
			warn("RunDevTest remote missing")
		end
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
	local r = ReplicatedStorage:FindFirstChild("RunDevTest")
	if r then
		r:FireServer("SpawnIronLine")
	else
		warn("RunDevTest remote missing")
	end
end)

local dumpResultRemote = ReplicatedStorage:FindFirstChild("SnapshotDumpResult")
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
	local r = ReplicatedStorage:FindFirstChild("RequestSnapshotDump")
	if r and r:IsA("RemoteEvent") then
		r:FireServer()
	else
		warn("[DevPanel] RequestSnapshotDump not found")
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
