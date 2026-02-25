--[[
	DevRunner - Optional bootstrap for dev tools. Only runs when Config.DEV_MODE == true.
	Creates RemoteEvent in ReplicatedStorage; client LocalScript creates UI and fires RunDevTest.
	Server listens and runs FactoryAPITest.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(script.Parent.Parent.Config)
local FactoryAPI = require(script.Parent.Parent.FactoryAPI)
local FactoryAPITest = require(script.Parent.FactoryAPITest)
local DevEventLogger = require(script.Parent.DevEventLogger)

local DevRunner = {}

function DevRunner.run()
	if not Config.DEV_MODE then
		return
	end

	DevEventLogger.start()

	local runEvent = ReplicatedStorage:FindFirstChild("RunDevTest")
	if not runEvent or not runEvent:IsA("RemoteEvent") then
		runEvent = Instance.new("RemoteEvent")
		runEvent.Name = "RunDevTest"
		runEvent.Parent = ReplicatedStorage
	end
	if not runEvent.Parent then
		warn("[DevRunner] RunDevTest RemoteEvent could not be parented to ReplicatedStorage")
		return
	end

	runEvent.OnServerEvent:Connect(function(player, testName)
		print("[DevRunner] Received test request:", tostring(testName), "from", player.Name)
		if not testName or type(testName) ~= "string" then
			warn("[DevRunner] Invalid testName, ignoring")
			return
		end
		FactoryAPITest.runTest(testName)
	end)

	local clearItemsRE = ReplicatedStorage:FindFirstChild("ClearFactoryItems")
	if not clearItemsRE or not clearItemsRE:IsA("RemoteEvent") then
		clearItemsRE = Instance.new("RemoteEvent")
		clearItemsRE.Name = "ClearFactoryItems"
		clearItemsRE.Parent = ReplicatedStorage
	end
	clearItemsRE.OnServerEvent:Connect(function(player)
		warn("[Factory] Clear All Items utført av " .. tostring(player.Name) .. " – alle belter og maskiner tømt.")
		local r = FactoryAPI.clearAllItems()
		if not r or not r.success then
			warn("[Factory] clearAllItems feilet:", r and r.reason or "unknown")
		end
	end)

	print("[DevRunner] Dev test panel enabled (RunDevTest RemoteEvent ready)")
end

return DevRunner
