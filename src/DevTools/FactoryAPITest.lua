--[[
	FactoryAPITest - Dev-only test scenarios that call FactoryAPI.
	No gameplay logic. Only triggers API for testing.
]]

local FactoryAPI = require(script.Parent.Parent.FactoryAPI)

local Tests = {}

function Tests.resetFactory()
	print("[FactoryAPITest] Resetting factory")
	local r = FactoryAPI.getNodeIds()
	if not r.success or not r.data then
		warn("[FactoryAPITest] resetFactory failed:", r and r.reason or "no node list")
		return
	end
	for _, id in ipairs(r.data) do
		FactoryAPI.removeNode(nil, id)
	end
	print("[FactoryAPITest] Factory cleared")
end

function Tests.basicFlow()
	print("[FactoryAPITest] Running basicFlow test (ConveyorStraight → Storage)")
	Tests.resetFactory()
	-- Allow a tick for node removal to complete before placing
	task.wait(0.2)

	-- Prefab name must match ReplicatedStorage.Prefabs (e.g. ConveyorStraight1, Storage)
	local convR = FactoryAPI.placeNode({ type = "ConveyorStraight1", position = Vector3.new(0, 0, 0) })
	local storR = FactoryAPI.placeNode({ type = "Storage", position = Vector3.new(4, 0, 0) })
	local conveyor = (convR.success and convR.data and convR.data.nodeId) or nil
	local storage = (storR.success and storR.data and storR.data.nodeId) or nil
	if not conveyor or not storage then
		if not conveyor then warn("[FactoryAPITest] basicFlow — Conveyor placement failed:", convR and convR.reason) end
		if not storage then warn("[FactoryAPITest] basicFlow — Storage placement failed:", storR and storR.reason) end
		return
	end

	FactoryAPI.injectItem(nil, conveyor, "IronOre")

	task.delay(2, function()
		local invR = FactoryAPI.getInventory(storage)
		local inv = (invR.success and invR.data) or {}
		if inv["IronOre"] == 1 then
			print("[FactoryAPITest] ✅ TEST PASS - Flow works")
		else
			warn("[FactoryAPITest] ❌ TEST FAIL - Flow failed. inv=", inv)
		end
	end)
end

local DevTest_IronLine = require(script.Parent.DevTest_IronLine)
local V1BrutalTest = require(script.Parent.V1BrutalTest)
local TestHarness = require(script.Parent.Parent.engine.TestHarness)
local APITestHarness = require(script.Parent.Parent.engine.APITestHarness)
local BehaviourTestHarness = require(script.Parent.Parent.engine.BehaviourTestHarness)
local DeterministicTestHarness = require(script.Parent.Parent.engine.DeterministicTestHarness)

function Tests.APITestSuite()
	APITestHarness.runAPITestSuite()
end

function Tests.BehaviourTestSuite()
	BehaviourTestHarness.runBehaviourSuite()
end

function Tests.SpawnIronLine()
	DevTest_IronLine.run()
end

function Tests.V1BrutalTest()
	V1BrutalTest.run()
end

function Tests.EngineValidationSuite()
	TestHarness.runEngineValidationSuite()
end

function Tests.DeterministicTest()
	DeterministicTestHarness.runDevTest()
end

function Tests.runTest(name)
	local fn = Tests[name]
	if type(fn) == "function" then
		fn()
	else
		print("[FactoryAPITest] unknown test:", tostring(name))
	end
end

return Tests
