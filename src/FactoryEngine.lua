--[[
	FactoryEngine - V1 lifecycle controller. ENGINE CORE boundary.
	Single entry point for engine lifecycle: start, stop, reset, tick.
	Engine.tick(dt) is the ONLY place simulation advances.

	Build phase: beginBuild/endBuild prevents simulation during multi-node spawning.
	Pure-engine node creation: createNode(flowType, options) creates a node with no workspace dependency.
]]

local Flow = require(script.Parent.Flow)
local SocketConnector = require(script.Parent.SocketConnector)
local RecipeDefinitions = require(script.Parent.RecipeDefinitions)
local EventHub = require(script.Parent.EventHub)
local NodeDefinitions = require(script.Parent.NodeDefinitions)

local FactoryEngine = {}
FactoryEngine._running = false

-- start(): allow simulation to advance via tick(). Does NOT start any implicit loop.
function FactoryEngine.start()
	FactoryEngine._running = true
	Flow.setSimulationPaused(false)
end

-- stop(): pause simulation. tick() becomes a no-op until start() is called.
function FactoryEngine.stop()
	FactoryEngine._running = false
	Flow.setSimulationPaused(true)
end

-- reset(): full engine reset. Removes all nodes, connections, events. Returns to empty world.
function FactoryEngine.reset()
	FactoryEngine._running = false
	Flow.reset()
	SocketConnector._instanceToNode = {}
	SocketConnector._connectedPairs = {}
	SocketConnector._scanAccum = 0
	SocketConnector.isBuilding = false
	SocketConnector._diagConnectionsDone = false
end

-- tick(dt): advance simulation by dt seconds. Only works when running. This is the ONLY simulation entry point.
function FactoryEngine.tick(dt)
	if not FactoryEngine._running then return end
	Flow.update(dt)
end

-- Build phase: prevents simulation and connection scanning during multi-node spawning.
function FactoryEngine.beginBuild()
	SocketConnector.beginBuild()
end

function FactoryEngine.endBuild()
	SocketConnector.endBuild()
end

-- Pure-engine node creation: no workspace, no adapter. Returns { success, reason, data = { nodeId } }.
-- flowType: "ProcessorNode", "TransportNode", "RoutingNode", "StorageNode" (eller alias: Machine, Conveyor, Splitter, Merger, Storage)
-- options: same as node constructor (name, recipe, maxInput, capacity, travelTime, isStorage, etc.)
function FactoryEngine.createNode(flowType, options)
	if not flowType or type(flowType) ~= "string" then
		return { success = false, reason = "invalid flowType" }
	end
	local def = NodeDefinitions.get(flowType)
	if not def then
		return { success = false, reason = "unknown flowType: " .. tostring(flowType) }
	end
	local node = Flow.createNode(flowType, options or {})
	if not node then
		return { success = false, reason = "node creation failed" }
	end
	return { success = true, reason = "ok", data = { nodeId = node.id, node = node } }
end

-- Pure-engine connect: by node id. Returns { success, reason }.
function FactoryEngine.connect(fromNodeId, toNodeId, filterSlot)
	local nodes = Flow.getNodes()
	local fromNode = nodes[fromNodeId]
	local toNode = nodes[toNodeId]
	if not fromNode then return { success = false, reason = "from node not found" } end
	if not toNode then return { success = false, reason = "to node not found" } end
	return Flow.connect(fromNode, toNode, filterSlot)
end

-- Pure-engine disconnect: by node id. Returns { success, reason }.
function FactoryEngine.disconnect(fromNodeId, toNodeId)
	local nodes = Flow.getNodes()
	local fromNode = nodes[fromNodeId]
	local toNode = nodes[toNodeId]
	if not fromNode then return { success = false, reason = "from node not found" } end
	if not toNode then return { success = false, reason = "to node not found" } end
	return Flow.disconnect(fromNode, toNode)
end

-- Set recipe on a node by id.
function FactoryEngine.setRecipe(nodeId, recipeId)
	local node = Flow.getNodes()[nodeId]
	if not node then return { success = false, reason = "node not found" } end
	if not node.setRecipe then return { success = false, reason = "node does not support setRecipe" } end
	local recipe = nil
	if recipeId and recipeId ~= "" then
		recipe = RecipeDefinitions.getRecipe(tostring(recipeId))
		if not recipe then return { success = false, reason = "recipe not found: " .. tostring(recipeId) } end
	end
	node:setRecipe(recipe)
	return { success = true, reason = "ok" }
end

-- Get inventory of a node by id.
function FactoryEngine.getInventory(nodeId)
	local node = Flow.getNodes()[nodeId]
	if not node then return { success = false, reason = "node not found" } end
	local copy = {}
	if node._inventory then
		for itemId, count in pairs(node._inventory) do
			if count and count > 0 then copy[tostring(itemId)] = count end
		end
	end
	-- Also check conveyor queue
	if node._queue then
		for _, entry in ipairs(node._queue) do
			local id = entry.itemId or "?"
			copy[id] = (copy[id] or 0) + 1
		end
	end
	-- Also check output queue (ProcessorNode)
	if node._outputQueue then
		for _, entry in ipairs(node._outputQueue) do
			local id = (type(entry) == "table" and entry.itemId) or entry
			copy[id] = (copy[id] or 0) + 1
		end
	end
	return { success = true, reason = "ok", data = copy }
end

-- Get all connections as plain data.
function FactoryEngine.getConnections()
	local list = {}
	for id, node in pairs(Flow.getNodes()) do
		for _, out in ipairs(node._outputs or {}) do
			local toNode = out and out.node
			if toNode and toNode.id then
				table.insert(list, { fromNodeId = id, toNodeId = toNode.id })
			end
		end
	end
	return { success = true, reason = "ok", data = list }
end

-- Get node count.
function FactoryEngine.getNodeCount()
	local count = 0
	for _ in pairs(Flow.getNodes()) do count = count + 1 end
	return count
end

-- Serialize world: pure data, no workspace dependency. Returns { success, data }.
function FactoryEngine.serializeWorld()
	local nodes = {}
	for id, node in pairs(Flow.getNodes()) do
		local recipeId = nil
		if node._recipe and type(node._recipe) == "table" and node._recipe.id then
			recipeId = node._recipe.id
		end
		local inventory = {}
		if node._inventory then
			for itemId, count in pairs(node._inventory) do
				if count and count > 0 then inventory[itemId] = count end
			end
		end
		local queue = nil
		if node._queue then
			queue = {}
			for _, entry in ipairs(node._queue) do
				table.insert(queue, { itemId = entry.itemId, enterTime = entry.enterTime })
			end
		end
		local outputQueue = nil
		if node._outputQueue and #node._outputQueue > 0 then
			outputQueue = {}
			for _, entry in ipairs(node._outputQueue) do
				local id2 = (type(entry) == "table" and entry.itemId) or entry
				table.insert(outputQueue, { itemId = id2 })
			end
		end
		table.insert(nodes, {
			nodeId = id,
			flowType = node.flowType,
			recipeId = recipeId,
			inventory = inventory,
			ownerId = node.ownerId,
			options = {
				name = node._name,
				maxInput = node._maxInput,
				capacity = node._capacity,
				travelTime = node._travelTime,
				flowRate = node._flowRate,
				isStorage = node._isStorage,
			},
			queue = queue,
			outputQueue = outputQueue,
			crafting = node._crafting,
			timer = node._timer,
		})
	end
	-- Sort nodes deterministically by nodeId
	table.sort(nodes, function(a, b) return a.nodeId < b.nodeId end)
	local connections = {}
	for id, node in pairs(Flow.getNodes()) do
		for _, out in ipairs(node._outputs or {}) do
			local toNode = out and out.node
			if toNode and toNode.id then
				table.insert(connections, {
					fromNodeId = id,
					toNodeId = toNode.id,
					filterSlot = out.filterSlot,
				})
			end
		end
	end
	table.sort(connections, function(a, b)
		if a.fromNodeId ~= b.fromNodeId then return a.fromNodeId < b.fromNodeId end
		return a.toNodeId < b.toNodeId
	end)
	return {
		success = true,
		reason = "ok",
		data = {
			nodes = nodes,
			connections = connections,
			simTime = Flow.getSimTime(),
		},
	}
end

-- Load world from serialized data. Returns { success, reason, data = { idMap } }.
-- idMap maps old nodeId -> new nodeId (since IDs are regenerated).
function FactoryEngine.loadWorld(data)
	if type(data) ~= "table" or not data.nodes then
		return { success = false, reason = "invalid data" }
	end
	FactoryEngine.reset()
	local idMap = {} -- old nodeId -> new nodeId
	-- 1) Create all nodes
	for _, entry in ipairs(data.nodes) do
		local flowType = entry.flowType
		local options = entry.options or {}
		if entry.ownerId ~= nil then
			options.ownerId = entry.ownerId
		end
		local r = FactoryEngine.createNode(flowType, options)
		if not r.success then
			return { success = false, reason = "failed to create node " .. tostring(entry.nodeId) .. ": " .. (r.reason or "") }
		end
		local newId = r.data.nodeId
		local node = r.data.node
		idMap[entry.nodeId] = newId
		-- Restore recipe
		if entry.recipeId then
			FactoryEngine.setRecipe(newId, entry.recipeId)
		end
		-- Restore inventory
		if entry.inventory then
			for itemId, count in pairs(entry.inventory) do
				for _ = 1, count do
					node:addToInventory(itemId, 1)
				end
			end
		end
		-- Restore conveyor queue
		if entry.queue and node._queue then
			for _, qEntry in ipairs(entry.queue) do
				table.insert(node._queue, { itemId = qEntry.itemId, enterTime = qEntry.enterTime or 0 })
			end
		end
		-- Restore output queue
		if entry.outputQueue and node._outputQueue then
			for _, oEntry in ipairs(entry.outputQueue) do
				table.insert(node._outputQueue, { itemId = oEntry.itemId })
			end
		end
		-- Restore crafting state
		if entry.crafting then
			node._crafting = true
			node._timer = entry.timer or 0
		end
	end
	-- 2) Recreate connections using idMap
	for _, conn in ipairs(data.connections or {}) do
		local newFrom = idMap[conn.fromNodeId]
		local newTo = idMap[conn.toNodeId]
		if newFrom and newTo then
			FactoryEngine.connect(newFrom, newTo, conn.filterSlot)
		end
	end
	-- 3) Restore simTime
	if type(data.simTime) == "number" then
		Flow._simTime = data.simTime
	end
	return { success = true, reason = "ok", data = { idMap = idMap } }
end

return FactoryEngine
