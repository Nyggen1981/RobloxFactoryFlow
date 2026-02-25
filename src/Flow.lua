--[[
	Flow - ENGINE CORE. Factory Flow Engine. Server-authoritative, deterministic, rate-based.
	Source of truth: nodes, connections, inventories, state. No workspace/visual dependency.
	Flow.update(dt) - global tick, runs only active nodes when simulation not paused.

	-- FLOW ARCHITECTURE RULE (NON-NEGOTIABLE):
	-- Item movement is ALWAYS downstream pull-driven.
	-- Upstream nodes must NEVER push items.
	-- Only the receiver initiates transfer via requestItem/tryTakeItem.

	-- FACTORY RULE:
	-- Conveyors are STRICT FIFO pipes and ACTIVE pullers (fill from upstream in onUpdate; do not wait for downstream).
	-- Machines and storage are passive (only pull when they need input).
	-- No filtering, skipping or reordering allowed. Machines must reject wrong items instead.
]]

local Node = require(script.Parent.Node)
local ProcessorNode = require(script.Parent.ProcessorNode)
local TransportNode = require(script.Parent.TransportNode)
local RoutingNode = require(script.Parent.RoutingNode)
local SinkNode = require(script.Parent.SinkNode)
local NodeDefinitions = require(script.Parent.NodeDefinitions)

local Flow = {}
Flow.Debug = false
Flow._nodes = {}
Flow._simTime = 0
Flow._simulationPaused = false
Flow._eventBus = nil
Flow.Node = Node
Flow.ProcessorNode = ProcessorNode
Flow.TransportNode = TransportNode
Flow.RoutingNode = RoutingNode
Flow.SinkNode = SinkNode
-- Aliases for lagring/bygg-kompatibilitet
Flow.MachineNode = ProcessorNode
Flow.Conveyor = TransportNode
Flow.SplitterNode = RoutingNode
Flow.MergerNode = RoutingNode
Flow.Sink = SinkNode

function Flow.setSimulationPaused(paused: boolean)
	Flow._simulationPaused = paused == true
end

function Flow.setEventBus(eventBus)
	Flow._eventBus = eventBus
end

function Flow.registerNode(node)
	Flow._nodes[node.id] = node
	if Flow._eventBus then
		node._eventBus = Flow._eventBus
	end
	-- Guard: forbid push-based transfer; only pull (requestItem/tryTakeItem) allowed
	node._flowArchitectureGuard = "PULL_ONLY"
	return node
end

-- Unregister node by id (string) or by node object. Removes from graph and severs all _inputs/_outputs på andre noder.
function Flow.unregisterNode(nodeIdOrNode)
	local node = (type(nodeIdOrNode) == "string" and Flow._nodes[nodeIdOrNode]) or (nodeIdOrNode and nodeIdOrNode.id and nodeIdOrNode)
	if not node or not node.id then return end
	local id = node.id
	-- Gå gjennom alle noder og fjern koblinger som involverer denne noden (fullstendig opprydding)
	for _, otherNode in pairs(Flow._nodes) do
		if otherNode ~= node then
			Flow.disconnect(otherNode, node)
			Flow.disconnect(node, otherNode)
		end
	end
	Flow._nodes[id] = nil
	if Flow._eventBus and Flow._eventBus.emit then
		Flow._eventBus:emit("NodeUnregistered", { nodeId = id })
	end
end

-- Connect fromNode output to toNode input (one-way). Engine validates against NodeDefinitions.
-- filterSlot: optional number (Order attribute) used by RoutingNode to map output to correct FilterR/F/L slot.
-- Returns { success = boolean, reason = string }. No silent failures.
function Flow.connect(fromNode, toNode, filterSlot)
	if not fromNode or not toNode then
		return { success = false, reason = "missing node" }
	end
	local ok, reason = NodeDefinitions.canConnect(fromNode, toNode)
	if not ok then
		return { success = false, reason = reason or "validation failed" }
	end
	fromNode:addOutput(toNode, filterSlot)
	toNode:addInput(fromNode)
	return { success = true, reason = "ok" }
end

-- Disconnect fromNode -> toNode. Removes ALL matching edges in one pass (single call suffices; no duplicate edges left).
-- Returns { success = true } if at least one edge was removed; { success = false, reason = "..." } otherwise.
function Flow.disconnect(fromNode, toNode)
	if not fromNode or not toNode then
		return { success = false, reason = "missing node" }
	end
	local outputs = fromNode._outputs or {}
	local inputs = toNode._inputs or {}
	local removed = 0
	for i = #outputs, 1, -1 do
		if outputs[i] and outputs[i].node == toNode then
			table.remove(outputs, i)
			removed = removed + 1
		end
	end
	for i = #inputs, 1, -1 do
		if inputs[i] == fromNode then
			table.remove(inputs, i)
			removed = removed + 1
		end
	end
	if removed == 0 then
		return { success = false, reason = "connection not found" }
	end
	return { success = true, reason = "ok" }
end

-- Topological order: upstream before downstream so pull propagates in one pass.
local function getUpdateOrder()
	local order = {}
	local visited = {}
	local function visit(n)
		if visited[n] then return end
		visited[n] = true
		for _, out in ipairs(n._outputs or {}) do
			if out.node then visit(out.node) end
		end
		table.insert(order, n)
	end
	local nodeList = {}
	for _, node in pairs(Flow._nodes) do
		table.insert(nodeList, node)
	end
	table.sort(nodeList, function(a, b) return (a.id or "") < (b.id or "") end)
	for _, node in ipairs(nodeList) do
		visit(node)
	end
	-- Reverse so sources (no outputs or leaf in DFS) come first
	for i = 1, math.floor(#order / 2) do
		order[i], order[#order - i + 1] = order[#order - i + 1], order[i]
	end
	return order
end

-- Print which connections persist in the engine (once per run). Disabled to avoid log overflow.
function Flow._debugPrintConnectionCount()
	-- if Flow._debugPrintedConnections then return end
	-- Flow._debugPrintedConnections = true
	-- local list = {} local total = 0
	-- for id, node in pairs(Flow._nodes) do for _, out in ipairs(node._outputs or {}) do local toNode = out and out.node if toNode and toNode.id then total = total + 1 table.insert(list, id .. " -> " .. toNode.id) end end end
	-- print(string.format("[FLOW_DEBUG] Engine connection count: %d. IDs: %s", total, table.concat(list, " | ")))
end

function Flow.update(dt: number)
	if Flow._simulationPaused then return end
	Flow._simTime = Flow._simTime + dt
	for _, node in pairs(Flow._nodes) do
		if node.setSimTime then
			node:setSimTime(Flow._simTime)
		end
		node._flowDebug = Flow.Debug
	end
	-- Fase 1: prepareUpdate – noder kan flagge f.eks. «vil ha ledig plass» (sirkel: downstream vil ta)
	for _, node in pairs(Flow._nodes) do
		if node.prepareUpdate and type(node.prepareUpdate) == "function" then
			node:prepareUpdate(dt)
		end
	end
	-- Fase 2: vanlig onUpdate – vareflytting (bruker eventuelle flag fra fase 1)
	local order = getUpdateOrder()
	for _, node in ipairs(order) do
		if node:isActive() then
			node:update(dt)
		end
	end
end

function Flow.getSimTime(): number
	return Flow._simTime
end

function Flow.getNodes(): { [string]: any }
	return Flow._nodes
end

-- Full reset: remove all nodes, connections, and simulation state. Engine returns to empty.
function Flow.reset()
	-- Disconnect all nodes first (clear _inputs/_outputs)
	for _, node in pairs(Flow._nodes) do
		node._outputs = {}
		node._inputs = {}
	end
	Flow._nodes = {}
	Flow._simTime = 0
	Flow._simulationPaused = false
end

-- Fjerner traceId fra alle køer for å begrense minnebruk. Anrop hver 10. minutt.
function Flow.clearTraceIdReferences()
	for _, node in pairs(Flow._nodes) do
		if node._queue and type(node._queue) == "table" then
			for _, e in ipairs(node._queue) do
				if type(e) == "table" and e.traceId ~= nil then
					e.traceId = nil
				end
			end
		end
		if node._outputQueue and type(node._outputQueue) == "table" then
			for _, e in ipairs(node._outputQueue) do
				if type(e) == "table" and e.traceId ~= nil then
					e.traceId = nil
				end
			end
		end
	end
end

-- ALIAS_MAP: gamle NodeType-strenger → ny flowType for createNode (lagring/bygg skal ikke knekke).
local CREATE_ALIAS = {
	Machine = "ProcessorNode",
	Conveyor = "TransportNode",
	Storage = "StorageNode",
	Splitter = "RoutingNode",
	Merger = "RoutingNode",
	Sink = "SinkNode",
}

-- Create a node directly from flowType + options (no workspace dependency). Returns node or nil.
function Flow.createNode(flowType, options)
	options = options or {}
	flowType = CREATE_ALIAS[flowType] or flowType
	local node
	if flowType == "TransportNode" then
		node = TransportNode.new(options)
	elseif flowType == "ProcessorNode" then
		node = ProcessorNode.new(options)
	elseif flowType == "StorageNode" then
		options.isStorage = true
		node = ProcessorNode.new(options)
	elseif flowType == "RoutingNode" then
		node = RoutingNode.new()
	elseif flowType == "SinkNode" then
		node = SinkNode.new(options)
	else
		return nil
	end
	if not node then return nil end
	node.ownerId = options.ownerId
	Flow.registerNode(node)
	return node
end

return Flow
