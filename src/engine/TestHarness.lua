--[[
	TestHarness - Full automated validation framework for the factory engine.
	Deterministic, API-driven. No visuals. Only engine data and API.
]]

local Flow = require(script.Parent.Parent.Flow)
local FactoryEngine = require(script.Parent.Parent.FactoryEngine)
local FactoryAPI = require(script.Parent.Parent.FactoryAPI)
local RecipeDefinitions = require(script.Parent.Parent.RecipeDefinitions)
local EventHub = require(script.Parent.Parent.EventHub)
local NodeDefinitions = require(script.Parent.Parent.NodeDefinitions)

local TestHarness = {}

-- ---------------------------------------------------------------------------
-- 1) CENTRAL INVARIANT VALIDATOR
-- ---------------------------------------------------------------------------

local function getNodeCapacity(node)
	if node._capacity then return node._capacity end
	if node._maxInput then return node._maxInput end
	return 1000
end

local function getItemCountAtNode(node)
	local n = 0
	if node._inventory then
		for _, c in pairs(node._inventory) do n = n + (c or 0) end
	end
	if node._queue then
		n = n + #node._queue
	end
	if node._outputQueue then
		n = n + #node._outputQueue
	end
	return n
end

function TestHarness.validateWorldState()
	local errors = {}
	local nodes = Flow.getNodes()
	local nodeIds = {}
	for id, _ in pairs(nodes) do nodeIds[id] = true end

	for nodeId, node in pairs(nodes) do
		if not node then
			table.insert(errors, "Node " .. tostring(nodeId) .. " is nil")
			continue
		end
		-- Every connection references valid nodes
		for _, inp in ipairs(node._inputs or {}) do
			if not inp or not inp.id then
				table.insert(errors, "Node " .. nodeId .. " has nil input reference")
			elseif not nodeIds[inp.id] then
				table.insert(errors, "Node " .. nodeId .. " input " .. inp.id .. " not in graph")
			elseif inp == node then
				table.insert(errors, "Node " .. nodeId .. " self-connection (input)")
			end
		end
		for _, out in ipairs(node._outputs or {}) do
			local toNode = out and out.node
			if not toNode or not toNode.id then
				table.insert(errors, "Node " .. nodeId .. " has nil output reference")
			elseif not nodeIds[toNode.id] then
				table.insert(errors, "Node " .. nodeId .. " output " .. toNode.id .. " not in graph")
			elseif toNode == node then
				table.insert(errors, "Node " .. nodeId .. " self-connection (output)")
			end
		end
		-- Node inventory/queue never exceeds capacity
		local cap = getNodeCapacity(node)
		local count = getItemCountAtNode(node)
		if count > cap then
			table.insert(errors, string.format("Node %s over capacity: %d > %d", nodeId, count, cap))
		end
	end

	-- Bidirectional consistency: if A has B in _outputs, B must have A in _inputs
	for nodeId, node in pairs(nodes) do
		for _, out in ipairs(node._outputs or {}) do
			local toNode = out and out.node
			if toNode and toNode.id then
				local found = false
				for _, inp in ipairs(toNode._inputs or {}) do
					if inp == node then found = true break end
				end
				if not found then
					table.insert(errors, "Connection mismatch: " .. nodeId .. " -> " .. toNode.id .. " not in target _inputs")
				end
			end
		end
	end

	return errors
end

-- ---------------------------------------------------------------------------
-- 1b) STATE PARITY VALIDATION (engine vs API snapshot)
-- ---------------------------------------------------------------------------

-- Must match FactoryAPI getNodeInventoryView: _inventory + _outputQueue (snapshot/API count both).
local function engineInventorySize(node)
	local n = 0
	if node._inventory and type(node._inventory) == "table" then
		for _, c in pairs(node._inventory) do n = n + (c or 0) end
	end
	if node._outputQueue and type(node._outputQueue) == "table" then
		n = n + #node._outputQueue
	end
	return n
end

local function engineRecipeId(node)
	if node._recipe and type(node._recipe) == "table" and node._recipe.id then
		return node._recipe.id
	end
	return nil
end

function TestHarness.validateStateParity()
	local errors = {}
	local snap = FactoryAPI.getWorldSnapshot()
	if not snap.success or not snap.data then
		table.insert(errors, "getWorldSnapshot failed: " .. tostring(snap.reason))
		return errors
	end

	local nodes = snap.data.nodes or {}
	local connections = snap.data.connections or {}
	local engineNodes = Flow.getNodes()

	-- A) Node count must match
	local engineCount = 0
	for _ in pairs(engineNodes) do engineCount = engineCount + 1 end
	local snapshotCount = #nodes
	if engineCount ~= snapshotCount then
		table.insert(errors, string.format("Node count mismatch: engine=%d snapshot=%d", engineCount, snapshotCount))
	end

	-- B) Connection count must match
	local engineConnCount = 0
	for _, node in pairs(engineNodes) do
		engineConnCount = engineConnCount + #(node._outputs or {})
	end
	local snapshotConnCount = #connections
	if engineConnCount ~= snapshotConnCount then
		table.insert(errors, string.format("Connection count mismatch: engine=%d snapshot=%d", engineConnCount, snapshotConnCount))
	end

	-- Snapshot lookup by nodeId
	local snapshotByNodeId = {}
	for _, entry in ipairs(nodes) do
		if entry and entry.nodeId then
			snapshotByNodeId[entry.nodeId] = entry
		end
	end

	-- Snapshot connections by fromNodeId -> set of toNodeId
	local snapshotOutputsByNodeId = {}
	for _, c in ipairs(connections) do
		if c and c.fromNodeId and c.toNodeId then
			if not snapshotOutputsByNodeId[c.fromNodeId] then
				snapshotOutputsByNodeId[c.fromNodeId] = {}
			end
			snapshotOutputsByNodeId[c.fromNodeId][c.toNodeId] = true
		end
	end

	-- C) For every engine node: exists in snapshot, type, inventory size, recipe
	for nodeId, node in pairs(engineNodes) do
		local snapNode = snapshotByNodeId[nodeId]
		if not snapNode then
			table.insert(errors, string.format("Node %s exists in engine but not in snapshot", tostring(nodeId)))
			continue
		end

		local engineType = node.flowType or "Unknown"
		local snapType = snapNode.nodeType or "Unknown"
		if engineType ~= snapType then
			table.insert(errors, string.format("Node %s type mismatch: engine=%s snapshot=%s", tostring(nodeId), tostring(engineType), tostring(snapType)))
		end

		local engineInvSize = engineInventorySize(node)
		local snapInvSize = 0
		if snapNode.inventory and type(snapNode.inventory) == "table" then
			for _, c in pairs(snapNode.inventory) do snapInvSize = snapInvSize + (c or 0) end
		end
		if engineInvSize ~= snapInvSize then
			table.insert(errors, string.format("Node %s inventory size mismatch: engine=%d snapshot=%d", tostring(nodeId), engineInvSize, snapInvSize))
		end

		local engineRecipe = engineRecipeId(node)
		local snapRecipe = snapNode.recipeId
		if (engineRecipe or snapRecipe) and engineRecipe ~= snapRecipe then
			table.insert(errors, string.format("Node %s recipe mismatch: engine=%s snapshot=%s", tostring(nodeId), tostring(engineRecipe), tostring(snapRecipe)))
		end
	end

	-- D) Connection graph parity: for each engine node, engine outputs == snapshot outputs
	for nodeId, node in pairs(engineNodes) do
		local engineOutputIds = {}
		for _, out in ipairs(node._outputs or {}) do
			local toNode = out and out.node
			if toNode and toNode.id then
				engineOutputIds[toNode.id] = true
			end
		end
		local snapOutputs = snapshotOutputsByNodeId[nodeId] or {}
		for toId, _ in pairs(engineOutputIds) do
			if not snapOutputs[toId] then
				table.insert(errors, string.format("Connection parity: node %s has output to %s in engine but not in snapshot", tostring(nodeId), tostring(toId)))
			end
		end
		for toId, _ in pairs(snapOutputs) do
			if not engineOutputIds[toId] then
				table.insert(errors, string.format("Connection parity: node %s has output to %s in snapshot but not in engine", tostring(nodeId), tostring(toId)))
			end
		end
	end

	-- Snapshot-only nodeIds (should be none if counts matched, but report anyway)
	for _, entry in ipairs(nodes) do
		if entry and entry.nodeId and not engineNodes[entry.nodeId] then
			table.insert(errors, string.format("Node %s exists in snapshot but not in engine", tostring(entry.nodeId)))
		end
	end

	if #errors > 0 then
		for i, msg in ipairs(errors) do
			print(string.format("[StateParity] Mismatch %d: %s", i, msg))
		end
	end

	return errors
end

-- ---------------------------------------------------------------------------
-- 2) RANDOM WORLD GENERATOR
-- ---------------------------------------------------------------------------

function TestHarness.generateRandomFactory(seed)
	math.randomseed(seed)
	FactoryEngine.reset()
	local recipes = RecipeDefinitions.getAllRecipes and RecipeDefinitions.getAllRecipes() or {}
	local recipeIds = {}
	for _, r in ipairs(recipes) do
		if r and r.id then table.insert(recipeIds, r.id) end
	end
	if #recipeIds == 0 then
		RecipeDefinitions.define({ id = "MineIron", inputs = {}, outputs = { IronOre = 1 }, craftTime = 1 })
		RecipeDefinitions.define({ id = "SmeltIron", inputs = { IronOre = 1 }, outputs = { IronBar = 1 }, craftTime = 2 })
		recipeIds = { "MineIron", "SmeltIron" }
	end

	local types = { "Machine", "Conveyor", "Machine", "Conveyor", "Storage" }
	local nodeIds = {}
	local nNodes = 4 + math.random(8)
	for i = 1, nNodes do
		local flowType = types[math.random(#types)]
		local options = { name = "N" .. i, maxInput = 100, capacity = 20, travelTime = 0 }
		local r = FactoryEngine.createNode(flowType, options)
		if r.success and r.data and r.data.nodeId then
			table.insert(nodeIds, r.data.nodeId)
			if flowType == "Machine" or flowType == "Storage" then
				if flowType == "Machine" and #recipeIds > 0 then
					FactoryEngine.setRecipe(r.data.nodeId, recipeIds[math.random(#recipeIds)])
				end
			end
		end
	end

	-- Random connections respecting socket rules
	local nConnections = math.min(#nodeIds * 2, math.random(4, 12))
	local made = {}
	for _ = 1, nConnections do
		local fromIdx = math.random(#nodeIds)
		local toIdx = math.random(#nodeIds)
		if fromIdx ~= toIdx then
			local fromId = nodeIds[fromIdx]
			local toId = nodeIds[toIdx]
			local key = fromId .. "->" .. toId
			if not made[key] then
				made[key] = true
				FactoryEngine.connect(fromId, toId)
			end
		end
	end

	return nodeIds
end

-- ---------------------------------------------------------------------------
-- 3) CHAOS SIMULATION
-- ---------------------------------------------------------------------------

function TestHarness.runChaosTest(iterations, ticksPerRun)
	iterations = iterations or 20
	ticksPerRun = ticksPerRun or 50
	local pass = 0
	local fail = 0
	for i = 1, iterations do
		TestHarness.generateRandomFactory(i * 1000 + 1)
		FactoryEngine.start()
		local ok = true
		for t = 1, ticksPerRun do
			FactoryEngine.tick(0.1)
			if t % 10 == 0 then
				local errs = TestHarness.validateWorldState()
				if #errs > 0 then
					ok = false
					warn("[ChaosTest] Run ", i, " tick ", t, " invariant failed:", errs[1])
					break
				end
				local parityErrs = TestHarness.validateStateParity()
				if #parityErrs > 0 then
					ok = false
					warn("[ChaosTest] Run ", i, " tick ", t, " state parity failed:", parityErrs[1])
					break
				end
			end
		end
		FactoryEngine.stop()
		if ok then pass = pass + 1 else fail = fail + 1 end
	end
	return { pass = pass, fail = fail }
end

-- ---------------------------------------------------------------------------
-- 4) DETERMINISM REPLAY
-- ---------------------------------------------------------------------------

-- Hash event for determinism: use type + semantic fields only (ignore nodeId so replay with new GUIDs still matches).
local function hashEvent(name, data)
	local s = name .. ":"
	if type(data) == "table" then
		local parts = {}
		for k, v in pairs(data) do
			if k == "nodeId" then continue end
			if k == "fromNode" or k == "toNode" then continue end
			parts[#parts + 1] = tostring(k) .. "=" .. tostring(v)
		end
		table.sort(parts)
		s = s .. table.concat(parts, "|")
	else
		s = s .. tostring(data)
	end
	return s
end

function TestHarness.recordAndReplay(seed)
	-- Record phase
	FactoryEngine.reset()
	EventHub.clear()
	local eventLog = {}
	EventHub.subscribe("itemProduced", function(d) table.insert(eventLog, hashEvent("itemProduced", d)) end)
	EventHub.subscribe("recipeSet", function(d) table.insert(eventLog, hashEvent("recipeSet", d)) end)

	math.randomseed(seed)
	local nodeIds = {}
	for i = 1, 5 do
		local r = FactoryEngine.createNode("Machine", { maxInput = 100 })
		if r.success then table.insert(nodeIds, r.data.nodeId) end
	end
	for i = 1, 3 do
		local r = FactoryEngine.createNode("Conveyor", { capacity = 10, travelTime = 0 })
		if r.success then table.insert(nodeIds, r.data.nodeId) end
	end
	FactoryEngine.setRecipe(nodeIds[1], "MineIron")
	if #nodeIds >= 4 then FactoryEngine.connect(nodeIds[1], nodeIds[#nodeIds - 2]) end
	if #nodeIds >= 5 then FactoryEngine.connect(nodeIds[#nodeIds - 2], nodeIds[#nodeIds - 1]) end
	if #nodeIds >= 6 then FactoryEngine.connect(nodeIds[#nodeIds - 1], nodeIds[#nodeIds]) end
	FactoryEngine.start()
	for _ = 1, 30 do FactoryEngine.tick(0.1) end
	FactoryEngine.stop()
	local logA = table.concat(eventLog, "\n")

	-- Replay phase (same seed, same sequence)
	FactoryEngine.reset()
	EventHub.clear()
	eventLog = {}
	EventHub.subscribe("itemProduced", function(d) table.insert(eventLog, hashEvent("itemProduced", d)) end)
	EventHub.subscribe("recipeSet", function(d) table.insert(eventLog, hashEvent("recipeSet", d)) end)

	math.randomseed(seed)
	nodeIds = {}
	for i = 1, 5 do
		local r = FactoryEngine.createNode("Machine", { maxInput = 100 })
		if r.success then table.insert(nodeIds, r.data.nodeId) end
	end
	for i = 1, 3 do
		local r = FactoryEngine.createNode("Conveyor", { capacity = 10, travelTime = 0 })
		if r.success then table.insert(nodeIds, r.data.nodeId) end
	end
	FactoryEngine.setRecipe(nodeIds[1], "MineIron")
	if #nodeIds >= 4 then FactoryEngine.connect(nodeIds[1], nodeIds[#nodeIds - 2]) end
	if #nodeIds >= 5 then FactoryEngine.connect(nodeIds[#nodeIds - 2], nodeIds[#nodeIds - 1]) end
	if #nodeIds >= 6 then FactoryEngine.connect(nodeIds[#nodeIds - 1], nodeIds[#nodeIds]) end
	FactoryEngine.start()
	for _ = 1, 30 do FactoryEngine.tick(0.1) end
	FactoryEngine.stop()
	local logB = table.concat(eventLog, "\n")

	return logA == logB, logA == logB and "ok" or "event log mismatch"
end

-- ---------------------------------------------------------------------------
-- 5) SOAK TEST
-- ---------------------------------------------------------------------------

function TestHarness.runLongSimulation(ticks)
	ticks = ticks or 500
	FactoryEngine.reset()
	RecipeDefinitions.define({ id = "MineIron", inputs = {}, outputs = { IronOre = 1 }, craftTime = 1 })
	RecipeDefinitions.define({ id = "SmeltIron", inputs = { IronOre = 1 }, outputs = { IronBar = 1 }, craftTime = 2 })
	local m = FactoryEngine.createNode("Machine", { maxInput = 100 })
	local c1 = FactoryEngine.createNode("Conveyor", { capacity = 10, travelTime = 0 })
	local c2 = FactoryEngine.createNode("Conveyor", { capacity = 10, travelTime = 0 })
	local s = FactoryEngine.createNode("Machine", { maxInput = 100 })
	FactoryEngine.setRecipe(m.data.nodeId, "MineIron")
	FactoryEngine.setRecipe(s.data.nodeId, "SmeltIron")
	FactoryEngine.connect(m.data.nodeId, c1.data.nodeId)
	FactoryEngine.connect(c1.data.nodeId, c2.data.nodeId)
	FactoryEngine.connect(c2.data.nodeId, s.data.nodeId)

	local connR = FactoryEngine.getConnections()
	local initialConns = connR.success and #connR.data or 0
	local initialNodes = FactoryEngine.getNodeCount()
	local totalItems = 0
	local function countItems()
		local n = 0
		for id, _ in pairs(Flow.getNodes()) do
			local inv = FactoryEngine.getInventory(id)
			if inv.data then for _, c in pairs(inv.data) do n = n + c end end
		end
		return n
	end
	local initialItems = countItems()

	FactoryEngine.start()
	for t = 1, ticks do
		FactoryEngine.tick(0.1)
		if t % 20 == 0 then
			local parityErrs = TestHarness.validateStateParity()
			if #parityErrs > 0 then
				FactoryEngine.stop()
				return false, {
					nodeCount = FactoryEngine.getNodeCount(),
					connectionCount = 0,
					itemCount = 0,
					stable = false,
					parityFailedAtTick = t,
					parityErrors = parityErrs,
				}
			end
		end
	end
	FactoryEngine.stop()

	local endNodes = FactoryEngine.getNodeCount()
	connR = FactoryEngine.getConnections()
	local endConns = connR.success and #connR.data or 0
	local endItems = countItems()

	local ok = (endNodes == initialNodes and endConns == initialConns)
	return ok, {
		nodeCount = endNodes,
		connectionCount = endConns,
		itemCount = endItems,
		stable = ok,
	}
end

-- ---------------------------------------------------------------------------
-- 6) SNAPSHOT STRESS TEST (snapshot every tick + parity)
-- ---------------------------------------------------------------------------

function TestHarness.runSnapshotStressTest(ticks)
	ticks = ticks or 100
	TestHarness.generateRandomFactory(7777)
	FactoryEngine.start()
	local failTick = nil
	local parityErrors = {}
	for t = 1, ticks do
		FactoryEngine.tick(0.1)
		local snap = FactoryAPI.getWorldSnapshot()
		if not snap.success then
			failTick = t
			parityErrors = { "getWorldSnapshot failed: " .. tostring(snap.reason) }
			break
		end
		local errs = TestHarness.validateStateParity()
		if #errs > 0 then
			failTick = t
			parityErrors = errs
			break
		end
	end
	FactoryEngine.stop()
	local ok = (failTick == nil)
	return ok, ok and { ticksRun = ticks } or { failTick = failTick, parityErrors = parityErrors }
end

-- ---------------------------------------------------------------------------
-- ENGINE VALIDATION SUITE
-- ---------------------------------------------------------------------------

function TestHarness.runEngineValidationSuite()
	print("\n========== Engine Validation Suite ==========")
	local results = { invariant = false, parity = false, chaos = false, replay = false, soak = false, snapshotStress = false }

	-- Invariant check (empty world)
	FactoryEngine.reset()
	local errs = TestHarness.validateWorldState()
	results.invariant = (#errs == 0)
	if not results.invariant then
		warn("[Suite] Invariant (empty):", errs[1])
	else
		print("  [OK] Invariant check (empty world)")
	end

	-- Invariant check (small world)
	TestHarness.generateRandomFactory(12345)
	errs = TestHarness.validateWorldState()
	if #errs > 0 then
		warn("[Suite] Invariant (random world):", errs[1])
	else
		results.invariant = true
		print("  [OK] Invariant check (random world)")
	end

	-- State parity validation (engine vs API snapshot)
	local parityErrs = TestHarness.validateStateParity()
	results.parity = (#parityErrs == 0)
	if not results.parity then
		warn("[Suite] State parity:", parityErrs[1])
	else
		print("  [OK] State parity validation")
	end

	-- Chaos test
	local chaos = TestHarness.runChaosTest(10, 30)
	results.chaos = (chaos.fail == 0)
	print(string.format("  [%s] Chaos test: %d pass, %d fail", results.chaos and "OK" or "FAIL", chaos.pass, chaos.fail))

	-- Replay (determinism)
	local replayOk, replayMsg = TestHarness.recordAndReplay(999)
	results.replay = replayOk
	print(string.format("  [%s] Determinism replay: %s", results.replay and "OK" or "FAIL", replayMsg))

	-- Soak
	local soakOk, soakData = TestHarness.runLongSimulation(200)
	results.soak = soakOk
	print(string.format("  [%s] Soak test: nodes=%d conns=%d items=%d stable=%s",
		results.soak and "OK" or "FAIL", soakData.nodeCount, soakData.connectionCount, soakData.itemCount, tostring(soakData.stable)))

	-- Snapshot stress (snapshot every tick + parity)
	local stressOk, stressData = TestHarness.runSnapshotStressTest(80)
	results.snapshotStress = stressOk
	if stressOk then
		print(string.format("  [OK] Snapshot stress test: %d ticks", stressData.ticksRun))
	else
		warn("[Suite] Snapshot stress failed at tick", stressData.failTick or "?", stressData.parityErrors and stressData.parityErrors[1])
		print("  [FAIL] Snapshot stress test")
	end

	FactoryEngine.reset()
	local allPass = results.invariant and results.parity and results.chaos and results.replay and results.soak and results.snapshotStress
	print(allPass and "\n========== PASS ==========\n" or "\n========== FAIL ==========\n")
	return allPass
end

return TestHarness
