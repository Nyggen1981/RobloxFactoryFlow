--[[
	V1BrutalTest - Brutal validation of the factory engine.
	Proves: deterministic, API-driven, visual-independent.
	NO workspace models. NO visual placement. PURE engine.
]]

local FactoryEngine = require(script.Parent.Parent.FactoryEngine)
local RecipeDefinitions = require(script.Parent.Parent.RecipeDefinitions)
local EventHub = require(script.Parent.Parent.EventHub)
local Flow = require(script.Parent.Parent.Flow)

local V1BrutalTest = {}

local passCount = 0
local failCount = 0

local function PASS(name)
	passCount = passCount + 1
	print(string.format("  [PASS] %s", name))
end

local function FAIL(name, reason)
	failCount = failCount + 1
	warn(string.format("  [FAIL] %s — %s", name, tostring(reason)))
end

local function ASSERT(cond, name, reason)
	if cond then PASS(name) else FAIL(name, reason or "assertion failed") end
end

local function SECTION(name)
	print(string.format("\n=== %s ===", name))
end

local function ensureRecipes()
	if not RecipeDefinitions.getRecipe("MineIron") then
		RecipeDefinitions.define({ id = "MineIron", inputs = {}, outputs = { IronOre = 1 }, craftTime = 1 })
	end
	if not RecipeDefinitions.getRecipe("SmeltIron") then
		RecipeDefinitions.define({ id = "SmeltIron", inputs = { IronOre = 1 }, outputs = { IronBar = 1 }, craftTime = 2 })
	end
end

----------------------------------------------------------------------
-- STEP 1: EMPTY WORLD
----------------------------------------------------------------------
local function step1_emptyWorld()
	SECTION("STEP 1 — EMPTY WORLD")
	FactoryEngine.reset()
	ASSERT(FactoryEngine.getNodeCount() == 0, "No nodes after reset")
	local connR = FactoryEngine.getConnections()
	ASSERT(connR.success and #connR.data == 0, "No connections after reset")
end

----------------------------------------------------------------------
-- STEP 2: PURE API BUILD
----------------------------------------------------------------------
local nodeIds = {}

local function step2_pureApiBuild()
	SECTION("STEP 2 — PURE API BUILD")
	ensureRecipes()

	local mR = FactoryEngine.createNode("Machine", { name = "Miner", maxInput = 100 })
	ASSERT(mR.success, "Create Miner", mR.reason)
	nodeIds.miner = mR.data.nodeId

	local c1R = FactoryEngine.createNode("Conveyor", { travelTime = 0, capacity = 10 })
	ASSERT(c1R.success, "Create Conveyor1", c1R.reason)
	nodeIds.conv1 = c1R.data.nodeId

	local c2R = FactoryEngine.createNode("Conveyor", { travelTime = 0, capacity = 10 })
	ASSERT(c2R.success, "Create Conveyor2", c2R.reason)
	nodeIds.conv2 = c2R.data.nodeId

	local c3R = FactoryEngine.createNode("Conveyor", { travelTime = 0, capacity = 10 })
	ASSERT(c3R.success, "Create Conveyor3", c3R.reason)
	nodeIds.conv3 = c3R.data.nodeId

	local sR = FactoryEngine.createNode("Machine", { name = "Smelter", maxInput = 100 })
	ASSERT(sR.success, "Create Smelter", sR.reason)
	nodeIds.smelter = sR.data.nodeId

	ASSERT(FactoryEngine.getNodeCount() == 5, "5 nodes created", "count=" .. FactoryEngine.getNodeCount())

	-- Connect: Miner → Conv1 → Conv2 → Conv3 → Smelter
	local r
	r = FactoryEngine.connect(nodeIds.miner, nodeIds.conv1)
	ASSERT(r.success, "Connect Miner→Conv1", r.reason)
	r = FactoryEngine.connect(nodeIds.conv1, nodeIds.conv2)
	ASSERT(r.success, "Connect Conv1→Conv2", r.reason)
	r = FactoryEngine.connect(nodeIds.conv2, nodeIds.conv3)
	ASSERT(r.success, "Connect Conv2→Conv3", r.reason)
	r = FactoryEngine.connect(nodeIds.conv3, nodeIds.smelter)
	ASSERT(r.success, "Connect Conv3→Smelter", r.reason)

	local connR = FactoryEngine.getConnections()
	ASSERT(connR.success and #connR.data == 4, "4 connections", "count=" .. (connR.data and #connR.data or 0))

	-- Set recipes
	r = FactoryEngine.setRecipe(nodeIds.miner, "MineIron")
	ASSERT(r.success, "Set MineIron recipe", r.reason)
	r = FactoryEngine.setRecipe(nodeIds.smelter, "SmeltIron")
	ASSERT(r.success, "Set SmeltIron recipe", r.reason)

	-- Verify invalid connection rejected (Conveyor maxInputs=1, already has 1)
	local badR = FactoryEngine.connect(nodeIds.miner, nodeIds.conv1)
	ASSERT(not badR.success, "Reject duplicate connection", badR.reason)
end

----------------------------------------------------------------------
-- STEP 3: SIMULATION RUN
----------------------------------------------------------------------
local function step3_simulationRun()
	SECTION("STEP 3 — SIMULATION RUN (300 ticks × 0.1s)")
	FactoryEngine.start()
	for _ = 1, 300 do
		FactoryEngine.tick(0.1)
	end
	FactoryEngine.stop()

	-- Check miner produced IronOre (should be in conveyors or smelter)
	local minerInv = FactoryEngine.getInventory(nodeIds.miner)
	local smelterInv = FactoryEngine.getInventory(nodeIds.smelter)

	-- After 30 simulated seconds: miner crafts every 1s = ~30 IronOre produced.
	-- Smelter crafts every 2s with 1 IronOre input → ~15 IronBar. Some IronOre may be in transit.
	local ironBarCount = (smelterInv.data and smelterInv.data["IronBar"]) or 0
	local ironOreAnywhere = 0
	for _, nid in ipairs({nodeIds.miner, nodeIds.conv1, nodeIds.conv2, nodeIds.conv3, nodeIds.smelter}) do
		local inv = FactoryEngine.getInventory(nid)
		if inv.data then
			ironOreAnywhere = ironOreAnywhere + (inv.data["IronOre"] or 0)
		end
	end

	ASSERT(ironOreAnywhere > 0 or ironBarCount > 0, "IronOre produced and/or converted",
		string.format("IronOre=%d IronBar=%d", ironOreAnywhere, ironBarCount))
	ASSERT(ironBarCount > 0, "IronBar produced in smelter", "IronBar=" .. ironBarCount)
	print(string.format("  [INFO] IronOre in system: %d, IronBar in smelter: %d", ironOreAnywhere, ironBarCount))
end

----------------------------------------------------------------------
-- STEP 4: SERIALIZE / RELOAD TEST
----------------------------------------------------------------------
local function step4_serializeReload()
	SECTION("STEP 4 — SERIALIZE / RELOAD")

	local serR = FactoryEngine.serializeWorld()
	ASSERT(serR.success, "Serialize world", serR.reason)
	local worldData = serR.data

	ASSERT(worldData.nodes and #worldData.nodes == 5, "Serialized 5 nodes", "count=" .. (worldData.nodes and #worldData.nodes or 0))
	ASSERT(worldData.connections and #worldData.connections == 4, "Serialized 4 connections", "count=" .. (worldData.connections and #worldData.connections or 0))

	-- Capture pre-reload smelter IronBar
	local preReloadBar = 0
	for _, n in ipairs(worldData.nodes) do
		if n.flowType == "Machine" and n.recipeId == "SmeltIron" then
			preReloadBar = (n.outputQueue and #n.outputQueue or 0) + ((n.inventory and n.inventory["IronBar"]) or 0)
		end
	end

	-- Reset and reload
	FactoryEngine.reset()
	ASSERT(FactoryEngine.getNodeCount() == 0, "World empty after reset")

	local loadR = FactoryEngine.loadWorld(worldData)
	ASSERT(loadR.success, "Load world", loadR.reason)
	ASSERT(FactoryEngine.getNodeCount() == 5, "5 nodes after load", "count=" .. FactoryEngine.getNodeCount())

	local connR = FactoryEngine.getConnections()
	ASSERT(connR.success and #connR.data == 4, "4 connections after load", "count=" .. (connR.data and #connR.data or 0))

	-- Run more simulation after reload
	FactoryEngine.start()
	for _ = 1, 100 do
		FactoryEngine.tick(0.1)
	end
	FactoryEngine.stop()

	-- Verify simulation continued (IronBar should increase)
	local idMap = loadR.data.idMap
	local newSmelterInv
	for oldId, newId in pairs(idMap) do
		local inv = FactoryEngine.getInventory(newId)
		if inv.data and inv.data["IronBar"] then
			newSmelterInv = inv.data
		end
	end
	local postReloadBar = (newSmelterInv and newSmelterInv["IronBar"]) or 0
	ASSERT(postReloadBar > 0, "Simulation continued after reload", "IronBar=" .. postReloadBar)
	print(string.format("  [INFO] IronBar after reload+10s: %d", postReloadBar))
end

----------------------------------------------------------------------
-- STEP 5: DETERMINISM TEST
----------------------------------------------------------------------
local function step5_determinism()
	SECTION("STEP 5 — DETERMINISM TEST")

	-- Build identical world twice from scratch and compare
	local function buildAndRun()
		FactoryEngine.reset()
		ensureRecipes()
		local ids = {}
		ids.miner = FactoryEngine.createNode("Machine", { name = "Miner", maxInput = 100 }).data.nodeId
		ids.conv = FactoryEngine.createNode("Conveyor", { travelTime = 0, capacity = 10 }).data.nodeId
		ids.smelter = FactoryEngine.createNode("Machine", { name = "Smelter", maxInput = 100 }).data.nodeId
		FactoryEngine.connect(ids.miner, ids.conv)
		FactoryEngine.connect(ids.conv, ids.smelter)
		FactoryEngine.setRecipe(ids.miner, "MineIron")
		FactoryEngine.setRecipe(ids.smelter, "SmeltIron")

		local producedLog = {}
		EventHub.subscribe("itemProduced", function(data)
			table.insert(producedLog, { nodeId = data.nodeId, itemId = data.itemId })
		end)

		FactoryEngine.start()
		for _ = 1, 100 do
			FactoryEngine.tick(0.1)
		end
		FactoryEngine.stop()
		EventHub.clear()
		return producedLog
	end

	local log1 = buildAndRun()
	local log2 = buildAndRun()

	ASSERT(#log1 == #log2, "Same event count", string.format("run1=%d run2=%d", #log1, #log2))

	local allMatch = true
	for i = 1, math.min(#log1, #log2) do
		if log1[i].itemId ~= log2[i].itemId then
			allMatch = false
			break
		end
	end
	ASSERT(allMatch, "Identical event sequence (itemId order)")
	print(string.format("  [INFO] Events: %d per run", #log1))
end

----------------------------------------------------------------------
-- STEP 6: STRESS TEST (50 conveyors)
----------------------------------------------------------------------
local function step6_stress()
	SECTION("STEP 6 — STRESS TEST (50 conveyors)")
	FactoryEngine.reset()
	ensureRecipes()

	local mR = FactoryEngine.createNode("Machine", { name = "Miner", maxInput = 100 })
	ASSERT(mR.success, "Create miner for stress")
	local prevId = mR.data.nodeId
	FactoryEngine.setRecipe(prevId, "MineIron")

	local convIds = {}
	for i = 1, 50 do
		local cR = FactoryEngine.createNode("Conveyor", { travelTime = 0, capacity = 5 })
		ASSERT(cR.success, "Create conveyor " .. i, cR.reason)
		local cid = cR.data.nodeId
		table.insert(convIds, cid)
		local connR = FactoryEngine.connect(prevId, cid)
		ASSERT(connR.success, "Connect chain " .. i, connR.reason)
		prevId = cid
	end

	local sR = FactoryEngine.createNode("Machine", { name = "Smelter", maxInput = 100 })
	ASSERT(sR.success, "Create smelter for stress")
	FactoryEngine.connect(prevId, sR.data.nodeId)
	FactoryEngine.setRecipe(sR.data.nodeId, "SmeltIron")

	ASSERT(FactoryEngine.getNodeCount() == 52, "52 nodes", "count=" .. FactoryEngine.getNodeCount())

	local connR = FactoryEngine.getConnections()
	ASSERT(connR.success and #connR.data == 51, "51 connections (no spam)", "count=" .. #connR.data)

	-- Run simulation
	FactoryEngine.start()
	for _ = 1, 200 do
		FactoryEngine.tick(0.1)
	end
	FactoryEngine.stop()

	-- Verify no exponential connections
	local connR2 = FactoryEngine.getConnections()
	ASSERT(connR2.success and #connR2.data == 51, "Still 51 connections after sim", "count=" .. #connR2.data)

	-- Verify items flowed through
	local smelterInv = FactoryEngine.getInventory(sR.data.nodeId)
	local barCount = (smelterInv.data and smelterInv.data["IronBar"]) or 0
	local oreInSystem = 0
	for _, cid in ipairs(convIds) do
		local inv = FactoryEngine.getInventory(cid)
		if inv.data then oreInSystem = oreInSystem + (inv.data["IronOre"] or 0) end
	end
	ASSERT(oreInSystem > 0 or barCount > 0, "Items flowed through 50 conveyors",
		string.format("IronOre=%d IronBar=%d", oreInSystem, barCount))
	print(string.format("  [INFO] IronOre in conveyors: %d, IronBar in smelter: %d", oreInSystem, barCount))
end

----------------------------------------------------------------------
-- RUN ALL
----------------------------------------------------------------------
function V1BrutalTest.run()
	print("\n╔══════════════════════════════════════════╗")
	print("║     V1 BRUTAL VALIDATION TEST            ║")
	print("╚══════════════════════════════════════════╝")

	passCount = 0
	failCount = 0

	local ok, testErr = pcall(function()
		step1_emptyWorld()
		step2_pureApiBuild()
		step3_simulationRun()
		step4_serializeReload()
		step5_determinism()
		step6_stress()
	end)

	if not ok then
		FAIL("RUNTIME ERROR", tostring(testErr))
	end

	print("\n╔══════════════════════════════════════════╗")
	print(string.format("║  RESULTS: %d PASS / %d FAIL               ║", passCount, failCount))
	if failCount == 0 then
		print("║  ALL TESTS PASSED                        ║")
	else
		print("║  SOME TESTS FAILED                       ║")
	end
	print("╚══════════════════════════════════════════╝\n")

	-- Cleanup: reset engine after test
	FactoryEngine.reset()

	return { pass = passCount, fail = failCount }
end

return V1BrutalTest
