--[[
	APITestHarness - API contract test suite for FactoryAPI.
	Tests all public API calls using engine state + API only. No visuals or workspace.
	Does not modify existing engine or API logic.
]]

local FactoryAPI = require(script.Parent.Parent.FactoryAPI)
local Flow = require(script.Parent.Parent.Flow)
local FactoryEngine = require(script.Parent.Parent.FactoryEngine)
local RecipeDefinitions = require(script.Parent.Parent.RecipeDefinitions)
local TestHarness = require(script.Parent.TestHarness)

local APITestHarness = {}

-- ---------------------------------------------------------------------------
-- 1) DISCOVER API FUNCTIONS
-- ---------------------------------------------------------------------------

local EXCLUDED_API_KEYS = {
	subscribe = true,
	on = true,
	setFlow = true,
	setSocketConnector = true,
	setPlaceNodeHandler = true,
	setRemoveNodeHandler = true,
}

function APITestHarness.getPublicAPIFunctions()
	local list = {}
	for key, value in pairs(FactoryAPI) do
		if type(key) == "string" and not key:match("^_") and type(value) == "function" and not EXCLUDED_API_KEYS[key] then
			table.insert(list, key)
		end
	end
	table.sort(list)
	return list
end

-- ---------------------------------------------------------------------------
-- 2) VALIDATION HELPERS
-- ---------------------------------------------------------------------------

function APITestHarness.validateEngineState()
	local errors = {}
	local nodes = Flow.getNodes()
	for nodeId, node in pairs(nodes) do
		if not node then
			table.insert(errors, "Engine node " .. tostring(nodeId) .. " is nil")
		end
	end
	return errors
end

function APITestHarness.validateSnapshotParity()
	return TestHarness.validateStateParity()
end

local _eventLog = {}

function APITestHarness.validateEventsFired(expectedEvents)
	-- expectedEvents: optional set of event names that must have been fired at least once
	local missing = {}
	if type(expectedEvents) == "table" then
		for name, _ in pairs(expectedEvents) do
			if not _eventLog[name] or _eventLog[name] < 1 then
				table.insert(missing, name)
			end
		end
	end
	return missing
end

function APITestHarness.clearEventLog()
	_eventLog = {}
end

function APITestHarness.captureEvents(names)
	APITestHarness.clearEventLog()
	for _, name in ipairs(names) do
		_eventLog[name] = 0
	end
	for name, _ in pairs(_eventLog) do
		FactoryAPI.subscribe(name, function()
			_eventLog[name] = (_eventLog[name] or 0) + 1
		end)
	end
end

-- ---------------------------------------------------------------------------
-- 3) TEST HELPERS (reset, assert response shape)
-- ---------------------------------------------------------------------------

function APITestHarness.resetWorld()
	FactoryEngine.reset()
end

local function assertResponse(r, context)
	if type(r) ~= "table" then
		return context .. ": response is not a table"
	end
	if r.success == nil then
		return context .. ": response missing .success"
	end
	return nil
end

-- ---------------------------------------------------------------------------
-- 4) EXPLICIT TEST CASES
-- ---------------------------------------------------------------------------

function APITestHarness.test_createNode()
	APITestHarness.resetWorld()
	local r = FactoryAPI.createNode("Machine", { maxInput = 100 })
	local err = assertResponse(r, "createNode")
	if err then return err end
	if not r.success then return "createNode failed: " .. tostring(r.reason) end
	if not r.data or not r.data.nodeId then
		return "createNode: no nodeId in response"
	end
	local nodeId = r.data.nodeId
	local nodes = Flow.getNodes()
	if not nodes[nodeId] then
		return "createNode: node " .. tostring(nodeId) .. " not in Flow.getNodes()"
	end
	local snap = FactoryAPI.getWorldSnapshot()
	if not snap.success or not snap.data or not snap.data.nodes then
		return "createNode: getWorldSnapshot failed after create"
	end
	local found = false
	for _, n in ipairs(snap.data.nodes) do
		if n.nodeId == nodeId then found = true break end
	end
	if not found then
		return "createNode: node " .. tostring(nodeId) .. " not in snapshot"
	end
	return nil
end

function APITestHarness.test_removeNode()
	APITestHarness.resetWorld()
	-- Install a minimal remove handler that only unregisters from Flow (no workspace)
	local FlowRef = Flow
	local savedHandler = FactoryAPI._removeNodeHandler
	FactoryAPI.setRemoveNodeHandler(function(nodeId)
		local node = FlowRef.getNodes()[nodeId]
		if node then FlowRef.unregisterNode(node) end
	end)

	local r = FactoryAPI.createNode("Conveyor", { capacity = 10, travelTime = 0 })
	if not r.success or not r.data or not r.data.nodeId then
		FactoryAPI.setRemoveNodeHandler(savedHandler)
		return "removeNode setup: createNode failed"
	end
	local nodeId = r.data.nodeId
	local rem = FactoryAPI.removeNode(nil, nodeId)
	FactoryAPI.setRemoveNodeHandler(savedHandler)

	local err = assertResponse(rem, "removeNode")
	if err then return err end
	if not rem.success then return "removeNode failed: " .. tostring(rem.reason) end
	if Flow.getNodes()[nodeId] then
		return "removeNode: node still in engine after remove"
	end
	local snap = FactoryAPI.getWorldSnapshot()
	if snap.success and snap.data and snap.data.nodes then
		for _, n in ipairs(snap.data.nodes) do
			if n.nodeId == nodeId then
				return "removeNode: node still in snapshot after remove"
			end
		end
	end
	return nil
end

function APITestHarness.test_connectNodes()
	APITestHarness.resetWorld()
	local a = FactoryAPI.createNode("Machine", { maxInput = 100 })
	local b = FactoryAPI.createNode("Conveyor", { capacity = 10, travelTime = 0 })
	if not a.success or not a.data or not a.data.nodeId then return "connect setup: create A failed" end
	if not b.success or not b.data or not b.data.nodeId then return "connect setup: create B failed" end
	local outId, inId = a.data.nodeId, b.data.nodeId
	local r = FactoryAPI.connectNodes(nil, outId, inId)
	local err = assertResponse(r, "connectNodes")
	if err then return err end
	if not r.success then return "connectNodes failed: " .. tostring(r.reason) end
	local connR = FactoryAPI.getConnections()
	if not connR.success or not connR.data then return "connectNodes: getConnections failed" end
	local found = false
	for _, c in ipairs(connR.data) do
		if c.fromNodeId == outId and c.toNodeId == inId then found = true break end
	end
	if not found then
		return "connectNodes: connection not in getConnections()"
	end
	-- Bidirectional: from has output to in, in has input from from
	local nodes = Flow.getNodes()
	local outNode, inNode = nodes[outId], nodes[inId]
	if not outNode or not inNode then return "connectNodes: nodes missing" end
	local outHasIn = false
	for _, o in ipairs(outNode._outputs or {}) do
		if o.node == inNode then outHasIn = true break end
	end
	if not outHasIn then return "connectNodes: output node has no output to input node" end
	local inHasOut = false
	for _, i in ipairs(inNode._inputs or {}) do
		if i == outNode then inHasOut = true break end
	end
	if not inHasOut then return "connectNodes: input node has no input from output node" end
	return nil
end

function APITestHarness.test_disconnectNodes()
	APITestHarness.resetWorld()
	local a = FactoryAPI.createNode("Machine", { maxInput = 100 })
	local b = FactoryAPI.createNode("Conveyor", { capacity = 10, travelTime = 0 })
	if not a.success or not a.data or not a.data.nodeId then return "disconnect setup: create A failed" end
	if not b.success or not b.data or not b.data.nodeId then return "disconnect setup: create B failed" end
	local outId, inId = a.data.nodeId, b.data.nodeId
	FactoryAPI.connectNodes(nil, outId, inId)
	local connectionId = outId .. "->" .. inId
	local r = FactoryAPI.disconnectNodes(nil, connectionId)
	local err = assertResponse(r, "disconnectNodes")
	if err then return err end
	if not r.success then return "disconnectNodes failed: " .. tostring(r.reason) end
	local connR = FactoryAPI.getConnections()
	if connR.success and connR.data then
		for _, c in ipairs(connR.data) do
			if c.connectionId == connectionId then
				return "disconnectNodes: connection still in getConnections()"
			end
		end
	end
	local nodes = Flow.getNodes()
	local outNode, inNode = nodes[outId], nodes[inId]
	if outNode then
		for _, o in ipairs(outNode._outputs or {}) do
			if o.node and o.node.id == inId then
				return "disconnectNodes: output node still has edge to input"
			end
		end
	end
	if inNode then
		for _, i in ipairs(inNode._inputs or {}) do
			if i and i.id == outId then
				return "disconnectNodes: input node still has edge from output"
			end
		end
	end
	return nil
end

function APITestHarness.test_setRecipe()
	APITestHarness.resetWorld()
	RecipeDefinitions.define({ id = "MineIron", inputs = {}, outputs = { IronOre = 1 }, craftTime = 1 })
	local r = FactoryAPI.createNode("Machine", { maxInput = 100 })
	if not r.success or not r.data or not r.data.nodeId then return "setRecipe setup: createNode failed" end
	local nodeId = r.data.nodeId
	local setR = FactoryAPI.setRecipe(nil, nodeId, "MineIron")
	local err = assertResponse(setR, "setRecipe")
	if err then return err end
	if not setR.success then return "setRecipe failed: " .. tostring(setR.reason) end
	local snap = FactoryAPI.getWorldSnapshot()
	if not snap.success or not snap.data or not snap.data.nodes then return "setRecipe: getWorldSnapshot failed" end
	for _, n in ipairs(snap.data.nodes) do
		if n.nodeId == nodeId then
			if n.recipeId ~= "MineIron" then
				return "setRecipe: snapshot recipeId=" .. tostring(n.recipeId) .. " expected MineIron"
			end
			return nil
		end
	end
	return "setRecipe: node not found in snapshot"
end

function APITestHarness.test_getWorldSnapshot()
	APITestHarness.resetWorld()
	FactoryAPI.createNode("Conveyor", { capacity = 5, travelTime = 0 })
	local r = FactoryAPI.getWorldSnapshot()
	local err = assertResponse(r, "getWorldSnapshot")
	if err then return err end
	if not r.success then return "getWorldSnapshot failed: " .. tostring(r.reason) end
	if not r.data then return "getWorldSnapshot: no data" end
	if type(r.data.nodes) ~= "table" then return "getWorldSnapshot: data.nodes not a table" end
	if type(r.data.connections) ~= "table" then return "getWorldSnapshot: data.connections not a table" end
	local engineCount = 0
	for _ in pairs(Flow.getNodes()) do engineCount = engineCount + 1 end
	if #r.data.nodes ~= engineCount then
		return string.format("getWorldSnapshot: node count mismatch snapshot=%d engine=%d", #r.data.nodes, engineCount)
	end
	return nil
end

-- Additional lightweight tests for other discovered APIs (return shape / no crash)
function APITestHarness.test_getNodeIds()
	APITestHarness.resetWorld()
	local r = FactoryAPI.getNodeIds()
	local err = assertResponse(r, "getNodeIds")
	if err then return err end
	if not r.data or type(r.data) ~= "table" then return "getNodeIds: data not array" end
	return nil
end

function APITestHarness.test_getAllNodes()
	APITestHarness.resetWorld()
	local r = FactoryAPI.getAllNodes()
	local err = assertResponse(r, "getAllNodes")
	if err then return err end
	if not r.data or type(r.data) ~= "table" then return "getAllNodes: data not array" end
	return nil
end

function APITestHarness.test_getConnections()
	APITestHarness.resetWorld()
	local r = FactoryAPI.getConnections()
	local err = assertResponse(r, "getConnections")
	if err then return err end
	if not r.data or type(r.data) ~= "table" then return "getConnections: data not array" end
	return nil
end

function APITestHarness.test_getNode()
	APITestHarness.resetWorld()
	local cr = FactoryAPI.createNode("Machine", { maxInput = 100 })
	if not cr.success or not cr.data or not cr.data.nodeId then return "getNode setup: create failed" end
	local r = FactoryAPI.getNode(cr.data.nodeId)
	local err = assertResponse(r, "getNode")
	if err then return err end
	if not r.success then return "getNode failed: " .. tostring(r.reason) end
	if not r.data or not r.data.id then return "getNode: data missing id" end
	return nil
end

function APITestHarness.test_getNodeState()
	APITestHarness.resetWorld()
	local cr = FactoryAPI.createNode("Machine", { maxInput = 100 })
	if not cr.success or not cr.data or not cr.data.nodeId then return "getNodeState setup: create failed" end
	local r = FactoryAPI.getNodeState(cr.data.nodeId)
	local err = assertResponse(r, "getNodeState")
	if err then return err end
	return nil
end

function APITestHarness.test_getInventory()
	APITestHarness.resetWorld()
	local cr = FactoryAPI.createNode("Machine", { maxInput = 100 })
	if not cr.success or not cr.data or not cr.data.nodeId then return "getInventory setup: create failed" end
	local r = FactoryAPI.getInventory(cr.data.nodeId)
	local err = assertResponse(r, "getInventory")
	if err then return err end
	if not r.data or type(r.data) ~= "table" then return "getInventory: data not table" end
	return nil
end

function APITestHarness.test_clearRecipe()
	APITestHarness.resetWorld()
	RecipeDefinitions.define({ id = "MineIron", inputs = {}, outputs = { IronOre = 1 }, craftTime = 1 })
	local cr = FactoryAPI.createNode("Machine", { maxInput = 100 })
	if not cr.success or not cr.data then return "clearRecipe setup: create failed" end
	FactoryAPI.setRecipe(nil, cr.data.nodeId, "MineIron")
	local r = FactoryAPI.clearRecipe(nil, cr.data.nodeId)
	local err = assertResponse(r, "clearRecipe")
	if err then return err end
	return nil
end

function APITestHarness.test_serializeWorld()
	APITestHarness.resetWorld()
	local r = FactoryAPI.serializeWorld()
	local err = assertResponse(r, "serializeWorld")
	if err then return err end
	return nil
end

function APITestHarness.test_loadWorld()
	APITestHarness.resetWorld()
	local r = FactoryAPI.loadWorld({ nodes = {}, connections = {} })
	local err = assertResponse(r, "loadWorld")
	if err then return err end
	return nil
end

-- ---------------------------------------------------------------------------
-- 5) TEST RUNNER
-- ---------------------------------------------------------------------------

local EXPLICIT_TESTS = {
	createNode = APITestHarness.test_createNode,
	removeNode = APITestHarness.test_removeNode,
	connectNodes = APITestHarness.test_connectNodes,
	disconnectNodes = APITestHarness.test_disconnectNodes,
	setRecipe = APITestHarness.test_setRecipe,
	getWorldSnapshot = APITestHarness.test_getWorldSnapshot,
	getNodeIds = APITestHarness.test_getNodeIds,
	getAllNodes = APITestHarness.test_getAllNodes,
	getConnections = APITestHarness.test_getConnections,
	getNode = APITestHarness.test_getNode,
	getNodeState = APITestHarness.test_getNodeState,
	getInventory = APITestHarness.test_getInventory,
	clearRecipe = APITestHarness.test_clearRecipe,
	serializeWorld = APITestHarness.test_serializeWorld,
	loadWorld = APITestHarness.test_loadWorld,
}

function APITestHarness.runAPITestSuite()
	print("\n========== API Contract Test Suite ==========")
	local apiList = APITestHarness.getPublicAPIFunctions()
	print("  Discovered " .. #apiList .. " public API functions (excluding subscribe, on, setup)")

	local passed = 0
	local failed = 0
	local failedReasons = {}

	for name, testFn in pairs(EXPLICIT_TESTS) do
		APITestHarness.resetWorld()
		local ok, errMsg = pcall(testFn)
		if ok and errMsg == nil then
			passed = passed + 1
			print("  [OK] " .. name)
		else
			failed = failed + 1
			local reason = (ok and errMsg) or tostring(errMsg)
			failedReasons[name] = reason
			print("  [FAIL] " .. name .. " - " .. reason)
		end
	end

	-- Report any discovered API that has no explicit test
	local tested = {}
	for n, _ in pairs(EXPLICIT_TESTS) do tested[n] = true end
	for _, key in ipairs(apiList) do
		if not tested[key] then
			print("  [SKIP] " .. key .. " (no test case)")
		end
	end

	local allPassed = (failed == 0)
	print(allPassed and "\n========== API Suite PASS ==========\n" or "\n========== API Suite FAIL ==========\n")
	return allPassed
end

return APITestHarness
