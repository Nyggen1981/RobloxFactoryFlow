--[[
	DeterministicTestHarness - Testing layer for deterministic behaviour.
	Same action sequence run twice must produce identical semantic results.
	Does NOT modify engine or FactoryAPI; only adds recording/replay and comparison.
]]

local FactoryEngine = require(script.Parent.Parent.FactoryEngine)
local EventHub = require(script.Parent.Parent.EventHub)
local TestHarness = require(script.Parent.TestHarness)

local DeterministicTestHarness = {}

-- ---------------------------------------------------------------------------
-- 1) ActionRecorder
-- ---------------------------------------------------------------------------

local ActionRecorder = {}
ActionRecorder._actions = {}
ActionRecorder._tick = 0
ActionRecorder._enabled = false

function ActionRecorder.recordAction(fnName, args, opts)
	if not ActionRecorder._enabled then return end
	opts = opts or {}
	ActionRecorder._tick += 1
	local entry = {
		tick = ActionRecorder._tick,
		name = fnName,
		args = args and table.clone(args) or {},
	}
	if opts.resultNodeId ~= nil then
		entry.resultNodeId = opts.resultNodeId
	end
	table.insert(ActionRecorder._actions, entry)
end

function ActionRecorder.getActions()
	return ActionRecorder._actions
end

function ActionRecorder.clear()
	ActionRecorder._actions = {}
	ActionRecorder._tick = 0
end

function ActionRecorder.setEnabled(enabled)
	ActionRecorder._enabled = enabled
end

-- ---------------------------------------------------------------------------
-- 2) EventRecorder (semantic log only; no nodeId or GUID)
-- ---------------------------------------------------------------------------

local EventRecorder = {}
EventRecorder._eventLog = {}
EventRecorder._unsub = {}

local function semanticEntry(eventName, data)
	local entry = {
		event = eventName,
		item = nil,
		nodeType = nil,
		recipe = nil,
	}
	if type(data) == "table" then
		if data.itemId ~= nil then entry.item = data.itemId end
		if data.nodeType ~= nil then entry.nodeType = data.nodeType end
		if data.recipeId ~= nil then entry.recipe = data.recipeId end
	end
	return entry
end

function EventRecorder.start()
	EventRecorder._eventLog = {}
	local function push(eventName)
		return function(data)
			table.insert(EventRecorder._eventLog, semanticEntry(eventName, data))
		end
	end
	for _, name in ipairs({ "itemProduced", "nodeStateChanged", "flowConnected", "recipeSet" }) do
		EventHub.subscribe(name, push(name))
	end
end

function EventRecorder.stop()
	EventHub.clear()
end

function EventRecorder.getLog()
	return EventRecorder._eventLog
end

function EventRecorder.clear()
	EventRecorder._eventLog = {}
end

-- ---------------------------------------------------------------------------
-- 3) Compare two semantic event logs
-- ---------------------------------------------------------------------------

local function compareEventLogs(logA, logB)
	if #logA ~= #logB then
		return false, string.format("log length mismatch: %d vs %d", #logA, #logB)
	end
	for i = 1, #logA do
		local a, b = logA[i], logB[i]
		if a.event ~= b.event or a.item ~= b.item or a.nodeType ~= b.nodeType or a.recipe ~= b.recipe then
			return false, string.format("deterministic mismatch at event index %d", i)
		end
	end
	return true, "ok"
end

-- ---------------------------------------------------------------------------
-- 4) ReplayRunner: runDeterministicTest(seed, ticks)
-- ---------------------------------------------------------------------------

function DeterministicTestHarness.runDeterministicTest(seed, ticks)
	seed = seed or 12345
	ticks = ticks or 30

	-- A) Reset engine
	FactoryEngine.reset()
	EventHub.clear()

	-- B) Seed
	math.randomseed(seed)

	-- C) Enable recording and wrap FactoryEngine to record actions
	ActionRecorder.clear()
	ActionRecorder.setEnabled(true)
	EventRecorder.clear()
	EventRecorder.start()

	local realCreateNode = FactoryEngine.createNode
	local realConnect = FactoryEngine.connect
	local realDisconnect = FactoryEngine.disconnect
	local realSetRecipe = FactoryEngine.setRecipe

	FactoryEngine.createNode = function(flowType, options)
		local r = realCreateNode(flowType, options)
		if r.success and r.data and r.data.nodeId then
			ActionRecorder.recordAction("createNode", {
				flowType = flowType,
				options = options and table.clone(options) or {},
			}, { resultNodeId = r.data.nodeId })
		end
		return r
	end
	FactoryEngine.connect = function(fromNodeId, toNodeId, filterSlot)
		local r = realConnect(fromNodeId, toNodeId, filterSlot)
		if r and r.success then
			ActionRecorder.recordAction("connect", {
				fromNodeId = fromNodeId,
				toNodeId = toNodeId,
				filterSlot = filterSlot,
			})
		end
		return r
	end
	FactoryEngine.disconnect = function(fromNodeId, toNodeId)
		local r = realDisconnect(fromNodeId, toNodeId)
		if r and r.success then
			ActionRecorder.recordAction("disconnect", {
				fromNodeId = fromNodeId,
				toNodeId = toNodeId,
			})
		end
		return r
	end
	FactoryEngine.setRecipe = function(nodeId, recipeId)
		local r = realSetRecipe(nodeId, recipeId)
		if r and r.success then
			ActionRecorder.recordAction("setRecipe", {
				nodeId = nodeId,
				recipeId = recipeId,
			})
		end
		return r
	end

	-- D) Generate random factory (chaos generator)
	TestHarness.generateRandomFactory(seed)

	-- Unwrap
	FactoryEngine.createNode = realCreateNode
	FactoryEngine.connect = realConnect
	FactoryEngine.disconnect = realDisconnect
	FactoryEngine.setRecipe = realSetRecipe
	ActionRecorder.setEnabled(false)

	-- E) Simulate ticks
	FactoryEngine.start()
	for _ = 1, ticks do
		FactoryEngine.tick(0.1)
	end
	FactoryEngine.stop()

	-- F) Store logA
	local logA = EventRecorder.getLog()
	EventRecorder.stop()
	EventHub.clear()

	-- G) Reset engine
	FactoryEngine.reset()
	EventHub.clear()

	-- H) Replay recorded actions (same order)
	EventRecorder.clear()
	EventRecorder.start()
	local idMap = {} -- old nodeId -> new nodeId
	local actions = ActionRecorder.getActions()

	for _, act in ipairs(actions) do
		if act.name == "createNode" then
			local args = act.args
			local r = FactoryEngine.createNode(args.flowType, args.options)
			if r.success and r.data and r.data.nodeId and act.resultNodeId then
				idMap[act.resultNodeId] = r.data.nodeId
			end
		elseif act.name == "connect" then
			local fromId = idMap[act.args.fromNodeId]
			local toId = idMap[act.args.toNodeId]
			if fromId and toId then
				FactoryEngine.connect(fromId, toId, act.args.filterSlot)
			end
		elseif act.name == "disconnect" then
			local fromId = idMap[act.args.fromNodeId]
			local toId = idMap[act.args.toNodeId]
			if fromId and toId then
				FactoryEngine.disconnect(fromId, toId)
			end
		elseif act.name == "setRecipe" then
			local nodeId = idMap[act.args.nodeId]
			if nodeId then
				FactoryEngine.setRecipe(nodeId, act.args.recipeId)
			end
		end
	end

	-- I) Simulate same ticks
	FactoryEngine.start()
	for _ = 1, ticks do
		FactoryEngine.tick(0.1)
	end
	FactoryEngine.stop()

	-- J) Store logB
	local logB = EventRecorder.getLog()
	EventRecorder.stop()

	-- K) Compare
	local ok, message = compareEventLogs(logA, logB)
	return { ok = ok, message = message or "ok" }
end

-- ---------------------------------------------------------------------------
-- 5) Dev test entry: run and print [OK] / [FAIL]
-- ---------------------------------------------------------------------------

function DeterministicTestHarness.runDevTest()
	local seed = 12345
	local ticks = 30
	local result = DeterministicTestHarness.runDeterministicTest(seed, ticks)
	if result.ok then
		print("[OK] deterministic test")
	else
		print("[FAIL] " .. (result.message or "deterministic mismatch"))
	end
	return result.ok
end

return DeterministicTestHarness
