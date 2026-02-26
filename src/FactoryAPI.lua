--[[
	FactoryAPI - Production V1. Engine-authoritative control interface.
	API controls simulation only: nodes, connections, recipes, attributes, inventory, state.
	Workspace/models are NOT API objects; adapters handle spatial mapping.
	Every call returns { success = boolean, reason = string, data = optional }.
]]

local EventHub = require(script.Parent.EventHub)
local NodeAdapter = require(script.Parent.NodeAdapter)
local RecipeDefinitions = require(script.Parent.RecipeDefinitions)
local NodeDefinitions = require(script.Parent.NodeDefinitions)

local FactoryAPI = {}
FactoryAPI.version = "1.0"
FactoryAPI._flow = nil
FactoryAPI._socketConnector = nil
FactoryAPI._placeNodeHandler = nil
FactoryAPI._removeNodeHandler = nil
FactoryAPI._lastAction = {} -- [userId] = tick() for rate limiting
FactoryAPI._snapshotCache = { data = nil, time = 0 }
FactoryAPI._positionRegistry = {} -- "X_Y_Z" -> nodeId
FactoryAPI._collisionCheckEnabled = false -- starts disabled; enabled after startup

local RATE_LIMIT_SEC = 0.05
local GRID_SIZE = 1
local SNAPSHOT_CACHE_TTL = 0.5
local MAX_ATTRIBUTES = 50
local MAX_STRING_LEN = 128
-- Snapshot: kun aktive varer i kø/lager; begrens antall for å unngå krasj ved stor fabrikk.
local MAX_QUEUE_ENTRIES_PER_NODE = 2000
local MAX_OUTPUT_QUEUE_ENTRIES_PER_NODE = 500

local function ok(data) return { success = true, reason = "ok", data = data } end
local function err(reason) return { success = false, reason = reason or "unknown" } end

local function apiIn(fnName, detail)
	print("[API IN]  " .. fnName .. (detail and (" | " .. detail) or ""))
end
local function apiOut(fnName, result)
	if result.success then
		local extra = ""
		if result.data then
			if type(result.data) == "table" and result.data.nodeId then
				extra = " | NodeId: " .. tostring(result.data.nodeId)
			elseif type(result.data) == "table" and result.data.nodeIds then
				extra = " | Count: " .. tostring(#result.data.nodeIds)
			end
		end
		print("[API OUT] " .. fnName .. " | Success: true" .. extra)
	else
		print("[API OUT] " .. fnName .. " | Success: false | Reason: " .. tostring(result.reason))
	end
end

-- Validate nodeId is a non-empty string. Node IDs come only from instance Name or InstanceId (e.g. Demo_X_Y_Z, Node_X_Y_Z); never GUIDs.
local MAX_NODE_ID_LEN = 512
local function validateNodeId(nodeId)
	return type(nodeId) == "string" and #nodeId > 0 and #nodeId <= MAX_NODE_ID_LEN
end

-- Validate attributes table: max 50 entries, keys and string values max 128 chars.
local function validateAttributesTable(attrs)
	if type(attrs) ~= "table" then return false, "attributes must be table" end
	local count = 0
	for k, v in pairs(attrs) do
		count += 1
		if count > MAX_ATTRIBUTES then return false, "too many attributes (max " .. tostring(MAX_ATTRIBUTES) .. ")" end
		if type(k) ~= "string" or #k == 0 then return false, "attribute key must be non-empty string" end
		if #k > MAX_STRING_LEN then return false, "attribute key too long (max " .. tostring(MAX_STRING_LEN) .. ")" end
		local vStr = type(v) == "string" and v or tostring(v)
		if #vStr > MAX_STRING_LEN then return false, "attribute value too long (max " .. tostring(MAX_STRING_LEN) .. ")" end
	end
	return true
end

-- Run thunk in pcall; on error return err("InternalNodeError: " .. message). Returns nil on success.
local function pcallErr(thunk)
	local ok_p, errMsg = pcall(thunk)
	if not ok_p then
		return err("InternalNodeError: " .. tostring(errMsg))
	end
	return nil
end

-- ValidationService: spatial collision detection via snapped-position registry.
local function snapToGrid(v)
	return math.floor(v / GRID_SIZE + 0.5) * GRID_SIZE
end

local function positionKey(pos)
	return snapToGrid(pos.X) .. "_" .. snapToGrid(pos.Y) .. "_" .. snapToGrid(pos.Z)
end

local function extractPosition(posOrCF)
	if typeof(posOrCF) == "CFrame" then return posOrCF.Position end
	return posOrCF
end

-- Returns (isBlocked: bool, occupantNodeId: string?).
-- selfNodeId: if provided, the same nodeId is allowed to re-register (not a collision).
local function isPositionOccupied(pos, selfNodeId)
	if not FactoryAPI._collisionCheckEnabled then return false, nil end
	local key = positionKey(pos)
	local occupant = FactoryAPI._positionRegistry[key]
	if occupant == nil then return false, nil end
	if selfNodeId and occupant == selfNodeId then return false, nil end
	print("[ValidationService] PositionOccupied at " .. key .. " by " .. tostring(occupant))
	return true, occupant
end

local function registerPosition(pos, nodeId)
	FactoryAPI._positionRegistry[positionKey(pos)] = nodeId
end

local function unregisterPosition(pos)
	FactoryAPI._positionRegistry[positionKey(pos)] = nil
end

local function unregisterPositionByNodeId(nodeId)
	for key, id in pairs(FactoryAPI._positionRegistry) do
		if id == nodeId then
			FactoryAPI._positionRegistry[key] = nil
			return
		end
	end
end

function FactoryAPI.enableCollisionCheck()
	FactoryAPI._collisionCheckEnabled = true
	local count = 0
	for _ in pairs(FactoryAPI._positionRegistry) do count += 1 end
	print("[ValidationService] Collision check ENABLED | Registry: " .. count .. " positions")
end

-- Invalidate snapshot cache so next getWorldSnapshot recomputes. Does NOT modify the flow graph; the graph is updated only by Flow.connect (e.g. from SocketConnector or FactoryAPI.connectNodes).
local function invalidateSnapshotCache()
	FactoryAPI._snapshotCache.data = nil
	FactoryAPI._snapshotCache.time = 0
end

-- Optional: when player is nil, skip ownership and rate limit (tests / server-internal).
local function checkRateLimit(player)
	if not player then return true end
	local userId = player.UserId
	local last = FactoryAPI._lastAction[userId]
	local now = tick()
	if last and (now - last) < RATE_LIMIT_SEC then
		return false
	end
	FactoryAPI._lastAction[userId] = now
	return true
end

local function requireOwnership(player, nodeId, actionName)
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return nil, err("flow not set") end
	local node = flow.getNodes()[nodeId]
	if not node then
		return nil, err("NodeNotFound")
	end
	-- When ownerId is set, only that owner may perform the action
	if player and node.ownerId ~= nil and node.ownerId ~= player.UserId then
		warn("[SECURITY]", actionName, player.UserId, nodeId)
		return nil, err("NotOwner")
	end
	return node, nil
end

-- Build API inventory view: _inventory + _outputQueue (Machine produces into _outputQueue, not _inventory).
local function getNodeInventoryView(node)
	local out = {}
	if node._inventory and type(node._inventory) == "table" then
		for itemId, count in pairs(node._inventory) do
			if count and count > 0 then
				out[tostring(itemId)] = count
			end
		end
	end
	if node._outputQueue and type(node._outputQueue) == "table" then
		for _, entry in ipairs(node._outputQueue) do
			local id = (type(entry) == "table" and entry.itemId) or entry
			if id then
				id = tostring(id)
				out[id] = (out[id] or 0) + 1
			end
		end
	end
	return out
end

function FactoryAPI.setFlow(flow)
	FactoryAPI._flow = flow
end

function FactoryAPI.setSocketConnector(socketConnector)
	FactoryAPI._socketConnector = socketConnector
end

function FactoryAPI.setPlaceNodeHandler(handler)
	FactoryAPI._placeNodeHandler = handler
end

-- Sync position registry from existing flow nodes (call after demo/bootstrap startup).
function FactoryAPI.syncPositionRegistry()
	local flow = FactoryAPI._flow
	local sc = FactoryAPI._socketConnector
	if not flow or not flow.getNodes then return end
	FactoryAPI._positionRegistry = {}
	for nodeId, node in pairs(flow.getNodes()) do
		local pos = nil
		if sc and sc.getPositionForNode then
			pos = sc.getPositionForNode(node)
		end
		if pos then
			registerPosition(pos, nodeId)
		end
	end
end

function FactoryAPI.setRemoveNodeHandler(handler)
	FactoryAPI._removeNodeHandler = handler
end

-- NODE CONTROL

-- Validate position is finite (no NaN/Inf).
local function isFiniteVector3(v)
	if typeof(v) == "Vector3" then
		return v.X == v.X and v.Y == v.Y and v.Z == v.Z
			and math.abs(v.X) < 1e9 and math.abs(v.Y) < 1e9 and math.abs(v.Z) < 1e9
	end
	if typeof(v) == "CFrame" then
		local p = v.Position
		return p.X == p.X and p.Y == p.Y and p.Z == p.Z
			and math.abs(p.X) < 1e9 and math.abs(p.Y) < 1e9 and math.abs(p.Z) < 1e9
	end
	return false
end

-- placeNode(config): config = { type|nodeType, position|cframe, orientation?, attributes?, ownerId? }. Handler receives full config.
function FactoryAPI.placeNode(config)
	if type(config) ~= "table" then return err("config must be table") end
	local nodeType = config.type or config.nodeType
	local position = config.position or config.cframe
	local posStr = ""
	if typeof(position) == "Vector3" then posStr = string.format("%.0f, %.0f, %.0f", position.X, position.Y, position.Z)
	elseif typeof(position) == "CFrame" then local p = position.Position; posStr = string.format("%.0f, %.0f, %.0f", p.X, p.Y, p.Z) end
	apiIn("placeNode", "Type: " .. tostring(nodeType) .. " | Pos: " .. posStr)
	if not nodeType or type(nodeType) ~= "string" or #nodeType == 0 then return err("missing or empty 'type' (prefab name, e.g. 'Conveyor', 'UniversalMachine')") end
	if #nodeType > MAX_STRING_LEN then return err("type too long (max " .. MAX_STRING_LEN .. " chars)") end
	if not position then return err("missing 'position' or 'cframe' (Vector3 or CFrame required)") end
	if typeof(position) ~= "Vector3" and typeof(position) ~= "CFrame" then return err("position/cframe must be Vector3 or CFrame, got " .. typeof(position)) end
	if not isFiniteVector3(position) then return err("position contains NaN or Inf") end
	if config.orientation ~= nil and type(config.orientation) ~= "number" then return err("orientation must be a number (radians) or nil") end
	if type(config.attributes) == "table" then
		local attOk, attErr = validateAttributesTable(config.attributes)
		if not attOk then return err(attErr) end
	end
	-- ValidationService: collision check on snapped position
	local rawPos = extractPosition(position)
	local occupied, occupantId = isPositionOccupied(rawPos)
	if occupied then
		local r = err("PositionOccupied")
		apiOut("placeNode", r)
		return r
	end
	local handler = FactoryAPI._placeNodeHandler
	if not handler or type(handler) ~= "function" then return err("placeNode handler not set — call FactoryAPI.setPlaceNodeHandler() first") end
	local handlerConfig = table.clone(config)
	handlerConfig.type = handlerConfig.type or handlerConfig.nodeType
	handlerConfig.position = handlerConfig.position or handlerConfig.cframe
	local nodeId
	local handlerOk, handlerErr = pcall(function()
		nodeId = handler(handlerConfig)
	end)
	if not handlerOk then return err("placeNode handler error: " .. tostring(handlerErr)) end
	if not nodeId then return err("place failed — handler returned nil (prefab '" .. tostring(nodeType) .. "' may not exist in ReplicatedStorage.Prefabs)") end
	if type(nodeId) ~= "string" or #nodeId == 0 then return err("place failed (handler returned invalid nodeId: " .. tostring(nodeId) .. ")") end
	registerPosition(rawPos, nodeId)
	if type(config.attributes) == "table" then
		for k, v in pairs(config.attributes) do
			if k and type(k) == "string" then
				local r = FactoryAPI.setAttribute(nil, nodeId, k, v)
				if not r.success then
					unregisterPosition(rawPos)
					return r
				end
			end
		end
	end
	invalidateSnapshotCache()
	local r = ok({ nodeId = nodeId })
	apiOut("placeNode", r)
	return r
end

-- Bulk-place many nodes efficiently. Wraps beginBuild/endBuild so simulation pauses and
-- connections are built once at the end. Each config follows the same format as placeNode.
-- Returns { success, data = { nodeIds = {}, errors = {} } }.
function FactoryAPI.bulkPlaceNodes(configs)
	apiIn("bulkPlaceNodes", "Count: " .. tostring(type(configs) == "table" and #configs or 0))
	if type(configs) ~= "table" then local r = err("configs must be a table (array of placeNode configs)"); apiOut("bulkPlaceNodes", r); return r end
	if #configs == 0 then local r = ok({ nodeIds = {}, errors = {} }); apiOut("bulkPlaceNodes", r); return r end
	local FactoryEngine = require(script.Parent.FactoryEngine)
	FactoryEngine.beginBuild()
	local nodeIds = {}
	local errors = {}
	for i, config in ipairs(configs) do
		local r = FactoryAPI.placeNode(config)
		if r.success and r.data then
			table.insert(nodeIds, r.data.nodeId)
		else
			table.insert(errors, { index = i, reason = r.reason or "unknown" })
		end
		if i % 50 == 0 then task.wait(0) end
	end
	FactoryEngine.endBuild()
	invalidateSnapshotCache()
	EventHub.emit("connectionsUpdated", { source = "bulkPlaceNodes", count = #nodeIds })
	local r = ok({ nodeIds = nodeIds, errors = #errors > 0 and errors or nil })
	apiOut("bulkPlaceNodes", r)
	return r
end

function FactoryAPI.getNode(nodeId)
	if not validateNodeId(nodeId) then return err("invalid nodeId") end
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return err("flow not set") end
	local node = flow.getNodes()[nodeId]
	if not node then return err("node not found") end
	local context = nil
	if FactoryAPI._socketConnector and FactoryAPI._socketConnector.getPositionForNode then
		context = {
			getPosition = function(n) return FactoryAPI._socketConnector.getPositionForNode(n) end,
			getRotationYaw = function(n) return FactoryAPI._socketConnector.getRotationYawForNode(n) end,
		}
	end
	local public
	local e = pcallErr(function()
		public = NodeAdapter.toPublic(node, context)
	end)
	if e then return e end
	if not public then return err("node serialization failed") end
	return ok(table.clone(public))
end

function FactoryAPI.getAllNodes()
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return err("flow not set") end
	local list = {}
	for id, _ in pairs(flow.getNodes()) do
		local r = FactoryAPI.getNode(id)
		if r.success and r.data then table.insert(list, r.data) end
	end
	return ok(list)
end

function FactoryAPI.getNodeIds()
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return err("flow not set") end
	local ids = {}
	for id, _ in pairs(flow.getNodes()) do table.insert(ids, id) end
	return ok(ids)
end

-- getWorldSnapshot(): engine-authoritative; nodes, connections, attributes, recipes, inventory, state. No workspace dependency for structure.
function FactoryAPI.getWorldSnapshot()
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return err("flow not set") end
	local now = tick()
	if FactoryAPI._snapshotCache.data and (now - FactoryAPI._snapshotCache.time) < SNAPSHOT_CACHE_TTL then
		return FactoryAPI._snapshotCache.data
	end
	local result
	local e = pcallErr(function()
		local nodesList = {}
		for id, node in pairs(flow.getNodes()) do
			local state = "idle"
			if type(node.getFlowState) == "function" then state = node:getFlowState() or state
			elseif type(node.getState) == "function" then state = node:getState() or state end
			local inventory = getNodeInventoryView(node)
			local recipeId = nil
			if node._recipe and type(node._recipe) == "table" and node._recipe.id then recipeId = node._recipe.id end
			local attributes = {}
			local instance = node.instance or (function()
				local conn = FactoryAPI._socketConnector
				if not conn or not conn.getRegisteredPairs then return nil end
				for _, pair in ipairs(conn.getRegisteredPairs()) do
					if pair and pair.node == node and pair.instance then return pair.instance end
				end
				return nil
			end)()
			if instance and type(instance.GetAttributes) == "function" then
				local attrs = instance:GetAttributes()
				if type(attrs) == "table" then attributes = table.clone(attrs) end
			end
			table.insert(nodesList, {
				nodeId = id,
				nodeType = node.flowType or "Unknown",
				state = state,
				recipeId = recipeId,
				inventory = inventory,
				attributes = attributes,
			})
		end
		local connectionsList = {}
		for id, node in pairs(flow.getNodes()) do
			for _, out in ipairs(node._outputs or {}) do
				local toNode = out and out.node
				if toNode and toNode.id then
					local cid = id .. "->" .. toNode.id
					table.insert(connectionsList, { fromNodeId = id, toNodeId = toNode.id, connectionId = cid })
				end
			end
		end
		result = ok({ nodes = nodesList, connections = connectionsList })
	end)
	if e then return e end
	FactoryAPI._snapshotCache.data = result
	FactoryAPI._snapshotCache.time = now
	return result
end

-- Emit worldSnapshot event (e.g. DevEventLogger). Uses getWorldSnapshot data.
function FactoryAPI.emitWorldSnapshot()
	local r = FactoryAPI.getWorldSnapshot()
	if r.success and r.data then
		EventHub.emit("worldSnapshot", r.data)
	end
end

function FactoryAPI.getNodeDebug(nodeId)
	local r = FactoryAPI.getNode(nodeId)
	if not r.success or not r.data then return nil end
	local p = r.data
	return {
		id = p.id,
		nodeType = p.nodeType,
		state = p.state,
		recipeId = p.attributes and p.attributes.recipeId,
		inventoryCount = p.inventoryCount,
		position = p.position,
		rotation = p.rotation,
		filterConfig = p.attributes and p.attributes.filterConfig,
	}
end

-- STATE & INVENTORY
function FactoryAPI.getNodeState(nodeId)
	if not validateNodeId(nodeId) then return err("invalid nodeId") end
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return err("flow not set") end
	local node = flow.getNodes()[nodeId]
	if not node then return err("node not found") end
	local state = "idle"
	local e = pcallErr(function()
		if type(node.getFlowState) == "function" then state = node:getFlowState() or state
		elseif type(node.getState) == "function" then state = node:getState() or state end
	end)
	if e then return e end
	return ok(state)
end

function FactoryAPI.getInventory(nodeId)
	if not validateNodeId(nodeId) then return err("invalid nodeId") end
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return err("flow not set") end
	local node = flow.getNodes()[nodeId]
	if not node then return err("node not found") end
	local copy
	local e = pcallErr(function() copy = getNodeInventoryView(node) end)
	if e then return e end
	return ok(copy)
end

-- CONNECTION CONTROL (engine graph; connectionId = "fromNodeId->toNodeId")
function FactoryAPI.getConnections()
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return err("flow not set") end
	local list = {}
	for id, node in pairs(flow.getNodes()) do
		for _, out in ipairs(node._outputs or {}) do
			local toNode = out and out.node
			if toNode and toNode.id then
				local cid = id .. "->" .. toNode.id
				table.insert(list, { fromNodeId = id, toNodeId = toNode.id, connectionId = cid })
			end
		end
	end
	return ok(list)
end

-- When player is nil (server-internal), ownership and rate limit are skipped.
function FactoryAPI.disconnectNodes(player, connectionId)
	apiIn("disconnectNodes", "ConnectionId: " .. tostring(connectionId))
	if not connectionId or type(connectionId) ~= "string" or #connectionId == 0 or #connectionId > (MAX_NODE_ID_LEN * 2 + 4) then local r = err("invalid connectionId"); apiOut("disconnectNodes", r); return r end
	if player and not checkRateLimit(player) then local r = err("RateLimited"); apiOut("disconnectNodes", r); return r end
	local fromId, toId = connectionId:match("^(.+)%->(.+)$")
	if not fromId or not toId then local r = err("connectionId must be fromNodeId->toNodeId"); apiOut("disconnectNodes", r); return r end
	local fromNode, er = requireOwnership(player, fromId, "disconnectNodes")
	if not fromNode then apiOut("disconnectNodes", er); return er end
	local toNode, er2 = requireOwnership(player, toId, "disconnectNodes")
	if not toNode then apiOut("disconnectNodes", er2); return er2 end
	local flow = FactoryAPI._flow
	if not flow or not flow.disconnect then local r = err("flow not set"); apiOut("disconnectNodes", r); return r end
	local result = flow.disconnect(fromNode, toNode)
	if not result.success then local r = err(result.reason); apiOut("disconnectNodes", r); return r end
	EventHub.emit("connectionRemoved", { fromNodeId = fromId, toNodeId = toId, connectionId = connectionId })
	invalidateSnapshotCache()
	local r = ok(nil)
	apiOut("disconnectNodes", r)
	return r
end

-- Supported event names for subscribe/on. External systems can listen for these.
FactoryAPI.EVENTS = {
	"nodePlaced", "nodeRemoved", "nodeCreated",
	"connectionAdded", "connectionRemoved", "connectionsUpdated",
	"recipeSet", "nodeStateChanged", "inventoryChanged",
	"itemProduced", "itemMoved", "nodeStarved", "nodeBlocked", "flowResumed",
	"attributesChanged", "nodeMoved", "worldSnapshot", "routingDecision",
}

-- EVENTS: subscribe(eventName, callback). Alias: on(). Returns true on success.
function FactoryAPI.subscribe(eventName, callback)
	if type(eventName) ~= "string" or #eventName == 0 then
		return false
	end
	if type(callback) ~= "function" then
		return false
	end
	EventHub.subscribe(eventName, callback)
	return true
end
function FactoryAPI.on(eventName, callback)
	return FactoryAPI.subscribe(eventName, callback)
end

-- Spawn node: FactoryAPI.spawnNode(player, config). Validates player and injects config.ownerId = player.UserId.
function FactoryAPI.spawnNode(player, config)
	local pName = player and player.Name or "server"
	apiIn("spawnNode", "Player: " .. pName .. " | Type: " .. tostring(config and config.type or "?"))
	if type(config) ~= "table" or not config.type then local r = err("invalid config or missing type"); apiOut("spawnNode", r); return r end
	if player then
		if not player.UserId then local r = err("invalid player"); apiOut("spawnNode", r); return r end
		config.ownerId = player.UserId
	end
	local position = config.position
	if not position then local r = err("missing position"); apiOut("spawnNode", r); return r end
	local r = FactoryAPI.placeNode({
		type = config.type,
		position = position,
		orientation = config.orientation,
		attributes = config.attributes,
		ownerId = config.ownerId,
	})
	if not r.success then apiOut("spawnNode", r); return r end
	local nodeId = r.data and r.data.nodeId
	if not nodeId then local r2 = err("placeNode did not return nodeId"); apiOut("spawnNode", r2); return r2 end
	if config.rotation and typeof(config.rotation) == "Vector3" then
		FactoryAPI.setTransform(player, nodeId, { position = position, rotation = config.rotation })
	end
	local result = ok({ nodeId = nodeId })
	apiOut("spawnNode", result)
	return result
end

-- CONNECTION CONTROL. When player is nil (server-internal), ownership and rate limit are skipped.
-- SocketConnector does NOT call this; it calls Flow.connect directly. No pcall around flow.connect so errors surface.
function FactoryAPI.connectNodes(player, outputNodeId, inputNodeId)
	apiIn("connectNodes", tostring(outputNodeId) .. " -> " .. tostring(inputNodeId))
	if not validateNodeId(outputNodeId) then local r = err("invalid outputNodeId"); apiOut("connectNodes", r); return r end
	if not validateNodeId(inputNodeId) then local r = err("invalid inputNodeId"); apiOut("connectNodes", r); return r end
	if outputNodeId == inputNodeId then local r = err("cannot connect node to itself"); apiOut("connectNodes", r); return r end
	if player and not checkRateLimit(player) then local r = err("RateLimited"); apiOut("connectNodes", r); return r end
	local outNode, er = requireOwnership(player, outputNodeId, "connectNodes")
	if not outNode then apiOut("connectNodes", er); return er end
	local inNode, er2 = requireOwnership(player, inputNodeId, "connectNodes")
	if not inNode then apiOut("connectNodes", er2); return er2 end
	local flow = FactoryAPI._flow
	if not flow or not flow.connect then local r = err("flow not set"); apiOut("connectNodes", r); return r end
	local result = flow.connect(outNode, inNode, nil)
	if not result then local r = err("connect failed"); apiOut("connectNodes", r); return r end
	if not result.success then local r = err(result.reason or "connect failed"); apiOut("connectNodes", r); return r end
	EventHub.emit("connectionAdded", { fromNodeId = outputNodeId, toNodeId = inputNodeId, connectionId = outputNodeId .. "->" .. inputNodeId })
	invalidateSnapshotCache()
	local r = ok(nil)
	apiOut("connectNodes", r)
	return r
end

-- removeNode(player, nodeId) = eier-sjekk + handler. removeNode(instance) = sikker fjerning ut fra Workspace-instans (ett argument).
function FactoryAPI.removeNode(playerOrInstance, nodeId)
	if nodeId == nil then
		return FactoryAPI.removeNodeByInstance(playerOrInstance)
	end
	apiIn("removeNode", "NodeId: " .. tostring(nodeId))
	if not validateNodeId(nodeId) then local r = err("invalid nodeId"); apiOut("removeNode", r); return r end
	if playerOrInstance and not checkRateLimit(playerOrInstance) then local r = err("RateLimited"); apiOut("removeNode", r); return r end
	local node, er = requireOwnership(playerOrInstance, nodeId, "removeNode")
	if not node then apiOut("removeNode", er); return er end
	local handler = FactoryAPI._removeNodeHandler
	if not handler or type(handler) ~= "function" then local r = err("removeNode handler not set"); apiOut("removeNode", r); return r end
	local e = pcallErr(function() handler(nodeId) end)
	if e then apiOut("removeNode", e); return e end
	unregisterPositionByNodeId(nodeId)
	invalidateSnapshotCache()
	local r = ok(nil)
	apiOut("removeNode", r)
	return r
end

-- Sikker fjerning av node ut fra Workspace-instans. Bruker SocketConnector for mapping, Flow for å fjerne logisk node, deretter Destroy.
-- Håndterer allerede slettet instans eller node som ikke finnes i Flow uten å krasje.
function FactoryAPI.removeNodeByInstance(instance)
	if not instance then return err("missing instance") end
	local flow = FactoryAPI._flow
	local connector = FactoryAPI._socketConnector
	local root = nil
	if connector and type(connector.getRootForInstance) == "function" then
		root = connector:getRootForInstance(instance)
	end
	root = root or instance
	local node = nil
	if connector and type(connector.getNodeForInstance) == "function" then
		node = connector:getNodeForInstance(instance)
	end
	if node then
		if connector and type(connector.setInstanceRemoving) == "function" then
			connector:setInstanceRemoving(root, true)
		end
		if flow and type(flow.unregisterNode) == "function" then
			flow.unregisterNode(node)
		end
		if connector and type(connector.unregisterNodeInstance) == "function" then
			connector:unregisterNodeInstance(root)
		end
		if connector and type(connector.setInstanceRemoving) == "function" then
			connector:setInstanceRemoving(root, false)
		end
		unregisterPositionByNodeId(node.id)
	end
	if root and root.Parent then
		pcall(function() root:Destroy() end)
	end
	invalidateSnapshotCache()
	return ok(nil)
end

-- Sjekk om spillerens beholdning dekker byggekostnaden for nodetype. playerInventory: [itemId] = amount. Valuta-trekket gjøres i ConstructionService.
function FactoryAPI.canAfford(nodeType, playerInventory)
	if not nodeType or type(nodeType) ~= "string" then return false end
	local cost = NodeDefinitions.getCost(nodeType)
	if not cost or #cost == 0 then return true end
	if type(playerInventory) ~= "table" then return false end
	for _, entry in ipairs(cost) do
		local itemId = entry and entry.itemId
		local need = (entry and entry.amount) or 0
		if need > 0 then
			local have = (playerInventory[itemId] or 0) + 0
			if have < need then return false end
		end
	end
	return true
end

-- RECIPE CONTROL
function FactoryAPI.setRecipe(player, nodeId, recipeId)
	apiIn("setRecipe", "NodeId: " .. tostring(nodeId) .. " | Recipe: " .. tostring(recipeId))
	if not validateNodeId(nodeId) then local r = err("invalid nodeId"); apiOut("setRecipe", r); return r end
	if player and not checkRateLimit(player) then local r = err("RateLimited"); apiOut("setRecipe", r); return r end
	local node, er = requireOwnership(player, nodeId, "setRecipe")
	if not node then apiOut("setRecipe", er); return er end
	if not node.setRecipe then local r = err("node does not support setRecipe"); apiOut("setRecipe", r); return r end
	local recipe = nil
	if recipeId and recipeId ~= "" and recipeId ~= "NONE" then
		if type(recipeId) ~= "string" or #recipeId > MAX_STRING_LEN then local r = err("invalid recipeId"); apiOut("setRecipe", r); return r end
		recipe = RecipeDefinitions.getRecipe(tostring(recipeId))
		if not recipe then local r = err("recipe '" .. tostring(recipeId) .. "' not found"); apiOut("setRecipe", r); return r end
	end
	local e = pcallErr(function() node:setRecipe(recipe) end)
	if e then apiOut("setRecipe", e); return e end
	invalidateSnapshotCache()
	local r = ok(nil)
	apiOut("setRecipe", r)
	return r
end

function FactoryAPI.clearRecipe(player, nodeId)
	return FactoryAPI.setRecipe(player, nodeId, nil)
end

function FactoryAPI.injectItem(player, nodeId, itemId)
	apiIn("injectItem", "NodeId: " .. tostring(nodeId) .. " | Item: " .. tostring(itemId))
	if not validateNodeId(nodeId) then local r = err("invalid nodeId"); apiOut("injectItem", r); return r end
	if not itemId or type(itemId) ~= "string" or #itemId == 0 or #itemId > MAX_STRING_LEN then local r = err("invalid itemId"); apiOut("injectItem", r); return r end
	if player and not checkRateLimit(player) then local r = err("RateLimited"); apiOut("injectItem", r); return r end
	local node, er = requireOwnership(player, nodeId, "injectItem")
	if not node then apiOut("injectItem", er); return er end
	if node.addToInventory then
		local e = pcallErr(function() node:addToInventory(itemId, 1) end)
		if e then apiOut("injectItem", e); return e end
	elseif node.addItem and type(node.addItem) == "function" then
		local e = pcallErr(function() node:addItem(itemId, 1) end)
		if e then apiOut("injectItem", e); return e end
	else
		local r = err("node does not support inject"); apiOut("injectItem", r); return r
	end
	invalidateSnapshotCache()
	local r = ok(nil)
	apiOut("injectItem", r)
	return r
end

-- CONTROL LAYER: safe developer control; engine owns simulation. No internal node/table exposure.

-- Resolve instance for node from connector (internal use only; never exposed).
local function getInstanceForNode(node)
	local connector = FactoryAPI._socketConnector
	if not connector or not connector.getRegisteredPairs then return nil end
	for _, pair in ipairs(connector.getRegisteredPairs()) do
		if pair and pair.node == node and pair.instance then
			return pair.instance
		end
	end
	return nil
end

-- ATTRIBUTE CONTROL (validated against NodeDefinitions when definition exists)
function FactoryAPI.setAttribute(player, nodeId, key, value)
	if not validateNodeId(nodeId) then return err("invalid nodeId") end
	if not key or type(key) ~= "string" or #key == 0 or #key > MAX_STRING_LEN then return err("invalid key") end
	local valueStr = (type(value) == "string" and value) or tostring(value)
	if #valueStr > MAX_STRING_LEN then return err("attribute value too long (max " .. tostring(MAX_STRING_LEN) .. ")") end
	if player and not checkRateLimit(player) then return err("RateLimited") end
	local node, er = requireOwnership(player, nodeId, "setAttribute")
	if not node then return er end
	local flowType = node.flowType or "Machine"
	local defOk = NodeDefinitions.isValidAttribute(flowType, key)
	if not defOk then return err("invalid attribute for node type") end
	local instance = node.instance or getInstanceForNode(node)
	if not instance or not instance.SetAttribute then return err("no instance for node") end
	local e = pcallErr(function()
		instance:SetAttribute(key, value)
	end)
	if e then return e end
	local attrs = {}
	e = pcallErr(function()
		if instance.GetAttributes and type(instance.GetAttributes) == "function" then
			local a = instance:GetAttributes()
			if type(a) == "table" then attrs = table.clone(a) end
		end
	end)
	if e then return e end
	EventHub.emit("attributesChanged", { nodeId = nodeId, attributes = attrs })
	invalidateSnapshotCache()
	return ok(nil)
end

function FactoryAPI.getAttributes(nodeId)
	if not validateNodeId(nodeId) then return err("invalid nodeId") end
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return err("flow not set") end
	local node = flow.getNodes()[nodeId]
	if not node then return err("node not found") end
	local instance = node.instance or getInstanceForNode(node)
	local attributes = {}
	local e = pcallErr(function()
		if instance and type(instance.GetAttributes) == "function" then
			local attrs = instance:GetAttributes()
			if type(attrs) == "table" then attributes = table.clone(attrs) end
		end
	end)
	if e then return e end
	return ok(attributes)
end

function FactoryAPI.setAttributes(player, nodeId, attributesTable)
	if not validateNodeId(nodeId) then return err("invalid nodeId") end
	local attOk, attErr = validateAttributesTable(attributesTable)
	if not attOk then return err(attErr or "invalid attributesTable") end
	for k, v in pairs(attributesTable) do
		if k and type(k) == "string" then
			local r = FactoryAPI.setAttribute(player, nodeId, k, v)
			if not r.success then return r end
		end
	end
	return ok(nil)
end

function FactoryAPI.configureNode(player, nodeId, configTable)
	if not validateNodeId(nodeId) then return err("invalid nodeId") end
	if player and not checkRateLimit(player) then return err("RateLimited") end
	local node, er = requireOwnership(player, nodeId, "configureNode")
	if not node then return er end
	if type(configTable) ~= "table" then return err("invalid configTable") end
	if node.configure and type(node.configure) == "function" then
		local e = pcallErr(function() node:configure(configTable) end)
		if e then return e end
		invalidateSnapshotCache()
		return ok(nil)
	end
	if node.setConfig and type(node.setConfig) == "function" then
		local e = pcallErr(function() node:setConfig(configTable) end)
		if e then return e end
		invalidateSnapshotCache()
		return ok(nil)
	end
	return err("node does not support configure/setConfig")
end

-- setTransform(player, nodeId, transform) — adapter: position/rotation; may trigger connection rescan.
function FactoryAPI.setTransform(player, nodeId, transform)
	if not validateNodeId(nodeId) then return err("invalid nodeId") end
	if player and not checkRateLimit(player) then return err("RateLimited") end
	local node, er = requireOwnership(player, nodeId, "setTransform")
	if not node then return er end
	local instance = node.instance or getInstanceForNode(node)
	if not instance then return err("no instance for node") end
	if type(transform) ~= "table" then return err("invalid transform") end
	local position = transform.position
	local rotation = transform.rotation
	local newCF = nil
	if typeof(position) == "Vector3" then
		if rotation ~= nil then
			if typeof(rotation) == "Vector3" then
				newCF = CFrame.new(position) * CFrame.Angles(math.rad(rotation.X), math.rad(rotation.Y), math.rad(rotation.Z))
			elseif typeof(rotation) == "CFrame" then
				newCF = CFrame.new(position) * rotation
			else
				newCF = CFrame.new(position)
			end
		else
			local currentCF = (instance.GetPivot and instance:GetPivot()) or instance.CFrame
			if currentCF then
				local rx, ry, rz = currentCF:ToEulerAnglesXYZ()
				newCF = CFrame.new(position) * CFrame.Angles(rx, ry, rz)
			else
				newCF = CFrame.new(position)
			end
		end
	end
	if not newCF then return err("could not build CFrame") end
	local newPos = newCF.Position
	local occupied = isPositionOccupied(newPos, nodeId)
	if occupied then
		return err("PositionOccupied")
	end
	unregisterPositionByNodeId(nodeId)
	local e = pcallErr(function()
		if instance.PivotTo and type(instance.PivotTo) == "function" then
			instance:PivotTo(newCF)
		elseif instance.CFrame then
			instance.CFrame = newCF
		end
		local connector = FactoryAPI._socketConnector
		if connector and connector.connectSingle and type(connector.connectSingle) == "function" and not (connector.isBuilding) then
			connector.connectSingle(instance)
		end
		local context = nil
		if FactoryAPI._socketConnector and FactoryAPI._socketConnector.getPositionForNode then
			context = {
				getPosition = function(n) return FactoryAPI._socketConnector.getPositionForNode(n) end,
				getRotationYaw = function(n) return FactoryAPI._socketConnector.getRotationYawForNode(n) end,
			}
		end
		local publicNode = NodeAdapter.toPublic(node, context)
		if publicNode then EventHub.emit("nodeMoved", { node = publicNode }) end
	end)
	if e then return e end
	registerPosition(newPos, nodeId)
	invalidateSnapshotCache()
	return ok(nil)
end

-- PURE ENGINE NODE CREATION (no workspace dependency; for headless/test usage)
function FactoryAPI.createNode(flowType, options)
	local FactoryEngine = require(script.Parent.FactoryEngine)
	return FactoryEngine.createNode(flowType, options)
end

-- SERIALIZATION (legacy pure-engine; no workspace)
function FactoryAPI.serializeWorld()
	local FactoryEngine = require(script.Parent.FactoryEngine)
	return FactoryEngine.serializeWorld()
end

function FactoryAPI.loadWorld(data)
	local FactoryEngine = require(script.Parent.FactoryEngine)
	return FactoryEngine.loadWorld(data)
end

--[[
	SNAPSHOT SYSTEM — full factory save/load for DataStore.
	Snapshot contains only raw data (strings, numbers, booleans, tables). No Instance refs.
	Use with JSON encode/decode and Roblox DataStoreService.

	DataStore example:
		local DataStoreService = game:GetService("DataStoreService")
		local ds = DataStoreService:GetDataStore("FactorySaveV1")
		-- Save:
		local r = FactoryAPI.getSnapshot()
		if r.success and r.data then
			local json = game:GetService("HttpService"):JSONEncode(r.data)
			ds:SetAsync(userId, json)
		end
		-- Load:
		local json = ds:GetAsync(userId)
		if json then
			local data = game:GetService("HttpService"):JSONDecode(json)
			local loadR = FactoryAPI.loadSnapshot(data)
		end
]]

local SNAPSHOT_VERSION = 1
FactoryAPI.SNAPSHOT_VERSION = SNAPSHOT_VERSION
-- Set to true to enable debug print in getSnapshot: "Saving Node [ID] with Recipe [RecipeID] and [Count] items".
FactoryAPI._snapshotDebug = false

-- flowType -> prefab name for placement. Override via FactoryAPI.setFlowTypeToPrefab({ ProcessorNode = "MyMachine", ... }).
FactoryAPI._flowTypeToPrefab = {
	ProcessorNode = "UniversalMachine",
	StorageNode = "UniversalMachine",
	TransportNode = "Conveyor",
	RoutingNode = "Splitter",
	SinkNode = "Sink",
}

function FactoryAPI.setFlowTypeToPrefab(map)
	if type(map) == "table" then
		for k, v in pairs(map) do FactoryAPI._flowTypeToPrefab[k] = v end
	end
end

-- Returns a JSON-friendly table for the entire factory (nodes + connections + state). No Instance refs.
function FactoryAPI.getSnapshot()
	local flow = FactoryAPI._flow
	local connector = FactoryAPI._socketConnector
	if not flow or not flow.getNodes then return err("flow not set") end
	local nodesList = {}
	local connGraph = (connector and type(connector.getConnectionGraph) == "function") and connector:getConnectionGraph() or {}
	for id, node in pairs(flow.getNodes()) do
		local instance = getInstanceForNode(node)
		local isDemoNode = (instance and type(instance.GetAttribute) == "function" and instance:GetAttribute("IsDemoNode") == true)
		if isDemoNode then
			-- Demo-node: lagre nodeId, recipeId, state OG inventory/queue/slots (TransportNode._queue, ProcessorNode._inventory/_slots).
			local activeRecipeId = nil
			if instance and type(instance.GetAttribute) == "function" then
				activeRecipeId = instance:GetAttribute("CurrentRecipe") or instance:GetAttribute("RecipeId") or instance:GetAttribute("RecipeID")
			end
			if (not activeRecipeId or activeRecipeId == "") and node._recipe and type(node._recipe) == "table" and node._recipe.id then
				activeRecipeId = tostring(node._recipe.id)
			end
			if activeRecipeId then activeRecipeId = tostring(activeRecipeId) end
			local inventory = {}
			local slots = nil
			local queue = nil
			local outputQueue = nil
			if node._inventory and type(node._inventory) == "table" and not node._isStorage then
				for itemId, count in pairs(node._inventory) do
					if count and count > 0 then inventory[tostring(itemId)] = count end
				end
			end
			if node._isStorage and node._slots and type(node._slots) == "table" then
				slots = {}
				for _, stack in ipairs(node._slots) do
					if stack and stack.itemId then
						table.insert(slots, { itemId = tostring(stack.itemId), amount = stack.amount or 1 })
					end
				end
			end
			if node._queue and type(node._queue) == "table" then
				queue = {}
				local simTime = (flow and type(flow.getSimTime) == "function" and flow.getSimTime()) or (node._simTime or 0)
				local travelTime = (type(node._travelTime) == "number" and node._travelTime > 0) and node._travelTime or 1
				for i, e in ipairs(node._queue) do
					if i > MAX_QUEUE_ENTRIES_PER_NODE then break end
					local itemId = (e and e.itemId) and tostring(e.itemId) or ""
					if itemId ~= "" then
						local enterTime = (e and type(e.enterTime) == "number") and e.enterTime or 0
						local progress = math.clamp((simTime - enterTime) / travelTime, 0, 1)
						table.insert(queue, { itemId = itemId, progress = progress })
					end
				end
				if #queue == 0 then queue = nil end
			end
			if node._outputQueue and type(node._outputQueue) == "table" and #node._outputQueue > 0 then
				outputQueue = {}
				for i, e in ipairs(node._outputQueue) do
					if i > MAX_OUTPUT_QUEUE_ENTRIES_PER_NODE then break end
					local itemId = (type(e) == "table" and e.itemId) and tostring(e.itemId) or (e and tostring(e)) or ""
					if itemId ~= "" then
						table.insert(outputQueue, { itemId = itemId, preferredOutput = (type(e) == "table" and e.preferredOutput) or nil })
					end
				end
				if #outputQueue == 0 then outputQueue = nil end
			end
			table.insert(nodesList, {
				nodeId = tostring(id),
				isDemoNode = true,
				recipeId = activeRecipeId,
				activeRecipeId = activeRecipeId,
				state = {
					powered = node._powered == true,
					crafting = node._crafting == true,
					timer = type(node._timer) == "number" and node._timer or 0,
				},
				inventory = inventory,
				slots = slots,
				queue = queue,
				outputQueue = outputQueue,
			})
			continue
		end
		-- Node uten fysisk instans (f.eks. noPos): lagre nodeId/recipeId/state og inventory/queue/slots.
		if not instance then
			local recipeId = (node._recipe and type(node._recipe) == "table" and node._recipe.id) and tostring(node._recipe.id) or nil
			local inventory = {}
			local slots = nil
			local queue = nil
			local outputQueue = nil
			if node._inventory and type(node._inventory) == "table" and not node._isStorage then
				for itemId, count in pairs(node._inventory) do
					if count and count > 0 then inventory[tostring(itemId)] = count end
				end
			end
			if node._isStorage and node._slots and type(node._slots) == "table" then
				slots = {}
				for _, stack in ipairs(node._slots) do
					if stack and stack.itemId then
						table.insert(slots, { itemId = tostring(stack.itemId), amount = stack.amount or 1 })
					end
				end
			end
			if node._queue and type(node._queue) == "table" then
				queue = {}
				local simTime = (flow and type(flow.getSimTime) == "function" and flow.getSimTime()) or (node._simTime or 0)
				local travelTime = (type(node._travelTime) == "number" and node._travelTime > 0) and node._travelTime or 1
				for i, e in ipairs(node._queue) do
					if i > MAX_QUEUE_ENTRIES_PER_NODE then break end
					local itemId = (e and e.itemId) and tostring(e.itemId) or ""
					if itemId ~= "" then
						local enterTime = (e and type(e.enterTime) == "number") and e.enterTime or 0
						local progress = math.clamp((simTime - enterTime) / travelTime, 0, 1)
						table.insert(queue, { itemId = itemId, progress = progress })
					end
				end
				if #queue == 0 then queue = nil end
			end
			if node._outputQueue and type(node._outputQueue) == "table" and #node._outputQueue > 0 then
				outputQueue = {}
				for i, e in ipairs(node._outputQueue) do
					if i > MAX_OUTPUT_QUEUE_ENTRIES_PER_NODE then break end
					local itemId = (type(e) == "table" and e.itemId) and tostring(e.itemId) or (e and tostring(e)) or ""
					if itemId ~= "" then
						table.insert(outputQueue, { itemId = itemId, preferredOutput = (type(e) == "table" and e.preferredOutput) or nil })
					end
				end
				if #outputQueue == 0 then outputQueue = nil end
			end
			table.insert(nodesList, {
				nodeId = tostring(id),
				isDemoNode = true,
				recipeId = recipeId,
				activeRecipeId = recipeId,
				state = { powered = node._powered == true },
				inventory = inventory,
				slots = slots,
				queue = queue,
				outputQueue = outputQueue,
			})
			continue
		end
		-- Vanlig node: full snapshot inkl. CFrame.
		-- CFrame: prefer root instance (script-spawned nodes may use descendant; getRootForInstance ensures we have the registered root).
		local cframeSource = instance
		if instance and connector and type(connector.getRootForInstance) == "function" then
			local root = connector:getRootForInstance(instance)
			if root then cframeSource = root end
		end
		local cframe = nil
		if cframeSource then
			if type(cframeSource.GetPivot) == "function" then
				cframe = cframeSource:GetPivot():GetComponents()
			elseif cframeSource.CFrame then
				cframe = cframeSource.CFrame:GetComponents()
			end
		end
		-- Fallback when node has no instance (e.g. pure-engine node): use SocketConnector position + yaw if available.
		if (not cframe or type(cframe) ~= "table") and connector and node then
			local pos = type(connector.getPositionForNode) == "function" and connector:getPositionForNode(node)
			local yaw = type(connector.getRotationYawForNode) == "function" and connector:getRotationYawForNode(node)
			if pos and (type(pos) == "Vector3" or (pos.X ~= nil and pos.Y ~= nil and pos.Z ~= nil)) then
				local x, y, z = pos.X, pos.Y, pos.Z
				local rad = type(yaw) == "number" and yaw or 0
				local cf = CFrame.new(x, y, z) * CFrame.Angles(0, rad, 0)
				cframe = cf:GetComponents()
			end
		end
		if not cframe or type(cframe) ~= "table" then
			cframe = { 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1 }
		end
		local prefabName = nil
		if instance and type(instance.GetAttribute) == "function" then
			prefabName = instance:GetAttribute("PrefabName")
		end
		local inventory = {}
		local slots = nil
		local queue = nil
		local outputQueue = nil
		if node._inventory and type(node._inventory) == "table" and not node._isStorage then
			for itemId, count in pairs(node._inventory) do
				if count and count > 0 then inventory[tostring(itemId)] = count end
			end
		end
		if node._isStorage and node._slots and type(node._slots) == "table" then
			slots = {}
			for _, stack in ipairs(node._slots) do
				if stack and stack.itemId then
					table.insert(slots, { itemId = tostring(stack.itemId), amount = stack.amount or 1 })
				end
			end
		end
		-- Kun aktive varer på bånd: bare itemId og progress (øyeblikksbilde, ingen traceId/historikk).
		if node._queue and type(node._queue) == "table" then
			queue = {}
			local simTime = (flow and type(flow.getSimTime) == "function" and flow.getSimTime()) or (node._simTime or 0)
			local travelTime = (type(node._travelTime) == "number" and node._travelTime > 0) and node._travelTime or 1
			for i, e in ipairs(node._queue) do
				if i > MAX_QUEUE_ENTRIES_PER_NODE then break end
				local itemId = (e and e.itemId) and tostring(e.itemId) or ""
				if itemId ~= "" then
					local enterTime = (e and type(e.enterTime) == "number") and e.enterTime or 0
					local progress = math.clamp((simTime - enterTime) / travelTime, 0, 1)
					table.insert(queue, { itemId = itemId, progress = progress })
				end
			end
			if #queue == 0 then queue = nil end
		end
		if node._outputQueue and type(node._outputQueue) == "table" and #node._outputQueue > 0 then
			outputQueue = {}
			for i, e in ipairs(node._outputQueue) do
				if i > MAX_OUTPUT_QUEUE_ENTRIES_PER_NODE then break end
				local itemId = (type(e) == "table" and e.itemId) and tostring(e.itemId) or (e and tostring(e)) or ""
				if itemId ~= "" then
					table.insert(outputQueue, { itemId = itemId, preferredOutput = (type(e) == "table" and e.preferredOutput) or nil })
				end
			end
			if #outputQueue == 0 then outputQueue = nil end
		end
		-- activeRecipeId: prefer runtime value from instance (CurrentRecipe), then RecipeId, then node._recipe.id.
		local activeRecipeId = nil
		if instance and type(instance.GetAttribute) == "function" then
			activeRecipeId = instance:GetAttribute("CurrentRecipe") or instance:GetAttribute("RecipeId") or instance:GetAttribute("RecipeID")
		end
		if (not activeRecipeId or activeRecipeId == "") and node._recipe and type(node._recipe) == "table" and node._recipe.id then
			activeRecipeId = tostring(node._recipe.id)
		end
		if activeRecipeId then activeRecipeId = tostring(activeRecipeId) end
		local recipeId = activeRecipeId -- backward compat
		-- Kun attributter nødvendige for gjenskapelse; ingen traceId/historikk.
		local attributes = {}
		if instance and type(instance.GetAttributes) == "function" then
			local attrs = instance:GetAttributes()
			if type(attrs) == "table" then
				local n = 0
				for k, v in pairs(attrs) do
					if n >= MAX_ATTRIBUTES then break end
					if type(k) == "string" and (type(v) == "string" or type(v) == "number" or type(v) == "boolean") then
						attributes[k] = v
						n = n + 1
					end
				end
			end
		end
		local invCount = 0
		for _, c in pairs(inventory) do invCount = invCount + (c or 0) end
		local slotCount = 0
		if slots then for _, s in ipairs(slots) do slotCount = slotCount + (s and (s.amount or 0) or 0) end end
		local queueLen = queue and #queue or 0
		local outQueueLen = outputQueue and #outputQueue or 0
		local totalItems = invCount + slotCount + queueLen + outQueueLen
		if FactoryAPI._snapshotDebug then
			print(string.format("[getSnapshot] Saving Node [%s] with Recipe [%s] and [%d] items", tostring(id), tostring(activeRecipeId or "none"), totalItems))
		end
		table.insert(nodesList, {
			nodeId = tostring(id),
			isDemoNode = false,
			flowType = tostring(node.flowType or "ProcessorNode"),
			prefabName = prefabName and tostring(prefabName) or nil,
			cframe = cframe,
			inventory = inventory,
			slots = slots,
			queue = queue,
			outputQueue = outputQueue,
			state = {
				powered = node._powered == true,
				crafting = node._crafting == true,
				timer = type(node._timer) == "number" and node._timer or 0,
			},
			ownerId = node.ownerId,
			recipeId = recipeId,
			activeRecipeId = activeRecipeId,
			attributes = attributes,
			_name = (node._name and tostring(node._name)) or nil,
			_maxInput = type(node._maxInput) == "number" and node._maxInput or nil,
			_capacity = type(node._capacity) == "number" and node._capacity or nil,
			_travelTime = type(node._travelTime) == "number" and node._travelTime or nil,
			_flowRate = type(node._flowRate) == "number" and node._flowRate or nil,
		})
	end
	table.sort(nodesList, function(a, b) return (a.nodeId or "") < (b.nodeId or "") end)
	local connectionsList = {}
	for _, c in ipairs(connGraph) do
		if c.fromNodeId and c.toNodeId then
			table.insert(connectionsList, {
				fromNodeId = tostring(c.fromNodeId),
				toNodeId = tostring(c.toNodeId),
				fromSocketIndex = type(c.fromSocketIndex) == "number" and c.fromSocketIndex or nil,
				toSocketIndex = type(c.toSocketIndex) == "number" and c.toSocketIndex or nil,
				filterSlot = c.filterSlot,
			})
		end
	end
	if #connectionsList == 0 and flow and flow.getNodes then
		for nodeId, node in pairs(flow.getNodes()) do
			for _, out in ipairs(node._outputs or {}) do
				local toNode = out and out.node
				if toNode and toNode.id then
					table.insert(connectionsList, {
						fromNodeId = tostring(nodeId),
						toNodeId = tostring(toNode.id),
						fromSocketIndex = (type(out) == "table" and type(out.filterSlot) == "number") and out.filterSlot or nil,
						filterSlot = (type(out) == "table" and out.filterSlot) or nil,
					})
				end
			end
		end
	end
	table.sort(connectionsList, function(a, b)
		if a.fromNodeId ~= b.fromNodeId then return a.fromNodeId < b.fromNodeId end
		return (a.toNodeId or "") < (b.toNodeId or "")
	end)
	return ok({
		version = SNAPSHOT_VERSION,
		nodes = nodesList,
		connections = connectionsList,
	})
end

-- Fjerner alle varer fra belter og maskiner. Påvirker ikke noder, koblinger eller oppskrifter.
function FactoryAPI.clearAllItems()
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return err("flow not set") end
	for id, node in pairs(flow.getNodes()) do
		if node then
			if node._inventory ~= nil then node._inventory = {} end
			if node._queue ~= nil then node._queue = {} end
			if node._outputQueue ~= nil then node._outputQueue = {} end
			if node._slots ~= nil then node._slots = {} end
			EventHub.emit("inventoryChanged", { nodeId = id, nodeType = node.flowType or "Node", inventoryCount = 0 })
		end
	end
	invalidateSnapshotCache()
	return ok(nil)
end

-- Removes all nodes and their physical instances. skipDemoNodes = true: beholder Demo-noder (IsDemoNode = true) i verden.
function FactoryAPI.clearFactory(skipDemoNodes)
	local flow = FactoryAPI._flow
	local connector = FactoryAPI._socketConnector
	if not flow or not flow.getNodes then return err("flow not set") end
	local pairsList = {}
	if connector and type(connector.getRegisteredPairs) == "function" then
		for _, p in ipairs(connector:getRegisteredPairs()) do
			if p and p.node and p.instance then
				local root = (connector.getRootForInstance and connector:getRootForInstance(p.instance)) or p.instance
				local isDemo = (skipDemoNodes and root and type(root.GetAttribute) == "function" and root:GetAttribute("IsDemoNode") == true)
				if not isDemo then
					table.insert(pairsList, { node = p.node, instance = p.instance })
				end
			end
		end
	end
	for _, p in ipairs(pairsList) do
		if flow.unregisterNode then flow.unregisterNode(p.node) end
		if connector and connector.unregisterNodeInstance then
			connector:unregisterNodeInstance(p.instance)
		end
		pcall(function()
			if p.instance and p.instance.Parent then p.instance:Destroy() end
		end)
	end
	if connector then
		-- Fjern kun referanser til noder vi fjernet; Demo-noder står igjen i _instanceToNode. Rydd _connectedPairs fullt ut så loadSnapshot gjenoppretter fra snapshot.
		if not skipDemoNodes then
			connector._instanceToNode = {}
		end
		connector._connectedPairs = {}
		connector._instancesRemoving = {}
	end
	invalidateSnapshotCache()
	return ok(nil)
end

-- Rebuilds the factory from a snapshot table. Clears existing factory first. Uses placeNode handler for physical models.
-- Respekterer _G.LoadSnapshotAbortRequested for timeout-avbrytelse.
function FactoryAPI.loadSnapshot(snapshotData)
	local nodeCount = type(snapshotData) == "table" and type(snapshotData.nodes) == "table" and #snapshotData.nodes or 0
	apiIn("loadSnapshot", "Nodes: " .. tostring(nodeCount))
	if type(snapshotData) ~= "table" then local r = err("snapshotData must be a table"); apiOut("loadSnapshot", r); return r end
	if _G.LoadSnapshotAbortRequested then return err("aborted") end
	local version = snapshotData.version
	if version == nil then version = 1 end
	if type(version) ~= "number" or version > SNAPSHOT_VERSION then
		return err("unsupported snapshot version " .. tostring(version))
	end
	local flow = FactoryAPI._flow
	local connector = FactoryAPI._socketConnector
	local placeHandler = FactoryAPI._placeNodeHandler
	if not flow or not flow.getNodes then return err("flow not set") end
	if not placeHandler or type(placeHandler) ~= "function" then
		return err("placeNode handler not set; cannot create physical models")
	end
	local clearR = FactoryAPI.clearFactory(true)
	if not clearR.success then return clearR end
	local nodesData = snapshotData.nodes
	local connectionsData = snapshotData.connections
	if type(nodesData) ~= "table" then return err("snapshot missing nodes") end
	local idMap = {}
	local demoNodeIds = {}
	local prefabMap = FactoryAPI._flowTypeToPrefab or {}
	local nodeIndex = 0
	for _, entry in ipairs(nodesData) do
		nodeIndex = nodeIndex + 1
		if nodeIndex % 50 == 0 then
			task.wait(0)
			if _G.LoadSnapshotAbortRequested then return err("aborted") end
		end
		local oldId = entry.nodeId
		if entry.isDemoNode == true then
			local node = flow.getNodes()[oldId]
			if node then
				idMap[oldId] = oldId
				demoNodeIds[oldId] = true
			end
			continue
		end
		-- Vanlig node (ikke DemoNode): opprett ny modell. Hvis nodeId er Node_X_Y_Z og noden finnes ikke i verden, bruk koordinatene fra ID for plassering.
		local flowType = entry.flowType
		local prefabName = (entry.prefabName and tostring(entry.prefabName)) or prefabMap[flowType] or "UniversalMachine"
		local cframe
		if type(entry.cframe) == "table" and #entry.cframe >= 12 then
			cframe = CFrame.new(entry.cframe[1], entry.cframe[2], entry.cframe[3],
				entry.cframe[4], entry.cframe[5], entry.cframe[6],
				entry.cframe[7], entry.cframe[8], entry.cframe[9],
				entry.cframe[10], entry.cframe[11], entry.cframe[12])
		else
			cframe = CFrame.new(0, 0, 0)
		end
		-- Hvis nodeId matcher Node_X_Y_Z (evt. Node_X_Y_Z_N) og noden finnes ikke: bruk posisjon fra ID slik at placeHandler spawne på riktig sted og returnerer samme ID.
		local nodeExists = flow.getNodes()[oldId]
		local x, y, z = oldId:match("^Node_(%d+)_(%d+)_(%d+)")
		if not nodeExists and x and y and z then
			x, y, z = tonumber(x), tonumber(y), tonumber(z)
			if x and y and z then
				cframe = CFrame.new(x, y, z)
			end
		end
		local config = { type = prefabName, position = cframe, ownerId = entry.ownerId, _skipPersistence = true }
		local newId
		local okCreate, errCreate = pcall(function()
			newId = placeHandler(config)
		end)
		if not okCreate or not newId then
			-- (node restore failure: silent, handled by caller)
			continue
		end
		idMap[oldId] = newId
		local node = flow.getNodes()[newId]
		if not node then continue end
		-- Set recipe immediately so the machine knows what to produce (use activeRecipeId or recipeId). Manglende recipe avbryter ikke gjenopprettingen.
		pcall(function()
			local recipeIdToSet = (entry.activeRecipeId and type(entry.activeRecipeId) == "string" and entry.activeRecipeId ~= "") and entry.activeRecipeId or entry.recipeId
			if recipeIdToSet and type(recipeIdToSet) == "string" and node.setRecipe then
				local RecipeDefinitions = require(script.Parent.RecipeDefinitions)
				local recipe = RecipeDefinitions.getRecipe(recipeIdToSet)
				if recipe then
					node:setRecipe(recipe)
				end
			end
		end)
		-- Restore powered state: explicit true/false so runtime-off machines stay off after load.
		pcall(function()
			if entry.state and type(entry.state) == "table" then
				if entry.state.powered == false then node._powered = false
				elseif entry.state.powered == true then node._powered = true end
			end
		end)
		pcall(function()
			if entry.state and entry.state.crafting == true then
				node._crafting = true
				node._timer = (entry.state.timer and entry.state.timer) or 0
			end
		end)
		pcall(function()
			if entry.inventory and type(entry.inventory) == "table" then
				local nodeIdStr = tostring(node.id or newId or entry.nodeId or "?")
				if node.addToInventory then
					for itemId, count in pairs(entry.inventory) do
						local n = type(count) == "number" and count or 1
						for _ = 1, n do
							node:addToInventory(tostring(itemId), 1)
						end
					end
				elseif node.flowType == "TransportNode" and node._queue and type(node._queue) == "table" then
					for itemId, count in pairs(entry.inventory) do
						local n = type(count) == "number" and count or 1
						local simTime = flow._simTime or 0
						if node.setSimTime then node:setSimTime(simTime) end
						for _ = 1, n do
							table.insert(node._queue, { itemId = tostring(itemId), amount = 1, enterTime = simTime })
						end
					end
				end
			end
		end)
		pcall(function()
			if entry.slots and type(entry.slots) == "table" and node._slots then
				for _, stack in ipairs(entry.slots) do
					if stack and stack.itemId and (stack.amount or 0) > 0 then
						node:addToInventory(tostring(stack.itemId), stack.amount or 1)
					end
				end
			end
		end)
		pcall(function()
			if entry.queue and type(entry.queue) == "table" and node._queue then
				local simTime = (flow._simTime or 0)
				if node.setSimTime then node:setSimTime(simTime) end
				local travelTime = (type(node._travelTime) == "number" and node._travelTime > 0) and node._travelTime or 1
				for _, q in ipairs(entry.queue) do
					local progress = type(q.progress) == "number" and q.progress or nil
					local enterTime = progress ~= nil and (simTime - (progress * travelTime)) or (type(q.enterTime) == "number" and q.enterTime or simTime)
					table.insert(node._queue, {
						itemId = tostring(q.itemId or ""),
						amount = q.amount or 1,
						enterTime = enterTime,
					})
				end
			end
		end)
		pcall(function()
			if entry.outputQueue and type(entry.outputQueue) == "table" and node._outputQueue then
				for _, o in ipairs(entry.outputQueue) do
					table.insert(node._outputQueue, {
						itemId = tostring(o.itemId or ""),
						preferredOutput = o.preferredOutput,
					})
				end
			end
		end)
				pcall(function()
					if entry.attributes and type(entry.attributes) == "table" then
						local instance = getInstanceForNode(node)
						if instance and instance.SetAttribute then
							for k, v in pairs(entry.attributes) do
								if type(k) == "string" then instance:SetAttribute(k, v) end
							end
						end
					end
				end)
		-- Tving visuell oppdatering for conveyor/transport etter queue-restore.
		pcall(function()
			if node.view and type(node.view.update) == "function" then node.view:update(0) end
		end)
		pcall(function()
			if type(node.updateVisuals) == "function" then node:updateVisuals() end
		end)
		pcall(function()
			if type(node.refreshModels) == "function" then node:refreshModels() end
		end)
	end
	-- Rydd _outputs/_inputs for demo-noder FØR connections gjenopprettes.
	-- clearFactory(true) beholder demo-noder med stale _outputs/_inputs fra
	-- den første scanAndConnect. Uten reset akkumuleres duplikater, og
	-- getUniqueOutputs() beholder den første (med feil/nil filterSlot) –
	-- noe som gjør at splitter-filtre mapper feil og bare én utgang er eligible.
	for nodeId, _ in pairs(demoNodeIds) do
		local node = flow.getNodes()[nodeId]
		if node then
			node._outputs = {}
			node._inputs = {}
		end
	end

	for _, conn in ipairs(connectionsData or {}) do
		local newFrom = idMap[conn.fromNodeId]
		local newTo = idMap[conn.toNodeId]
		if newFrom and newTo then
			-- Demo-til-demo connections: scanAndConnect etablerer disse med korrekt
			-- filterSlot fra fysiske sokler. Snapshot-entries mangler filterSlot og
			-- ville gitt duplikater med feil slot-mapping.
			if demoNodeIds[newFrom] and demoNodeIds[newTo] then
				continue
			end
			local fromNode = flow.getNodes()[newFrom]
			local toNode = flow.getNodes()[newTo]
			if fromNode and toNode and flow.connect then
				flow.connect(fromNode, toNode, conn.filterSlot or conn.fromSocketIndex)
			end
		end
	end
	-- Tving én flow-oppdatering (step) så fabrikken kjører én kalkulering med nye data; trigger spawning av visuelle modeller for conveyor-varer.
	if flow.update and type(flow.update) == "function" then
		flow.update(0.1)
	end
	-- Bygg koblinger på nytt fra sokler (output-sokler sorteres på node-id så 16/18 får merger før 37/38).
	if connector and type(connector.scanAndConnect) == "function" then
		connector.scanAndConnect()
	end
	invalidateSnapshotCache()
	local r = ok({ idMap = idMap })
	apiOut("loadSnapshot", r)
	return r
end

-- Påfør kun recipeId, state, queue, inventory og slots på noder som allerede finnes (samme nodeId). Lager ikke nye noder, tømmer ikke fabrikk. Bruk etter restorePlacements().
function FactoryAPI.applyStatusOnly(snapshotData)
	if type(snapshotData) ~= "table" then return err("snapshotData must be a table") end
	local version = snapshotData.version
	if version == nil then version = 1 end
	if type(version) ~= "number" or version > SNAPSHOT_VERSION then
		return err("unsupported snapshot version " .. tostring(version))
	end
	local flow = FactoryAPI._flow
	if not flow or not flow.getNodes then return err("flow not set") end
	local nodesData = snapshotData.nodes
	if type(nodesData) ~= "table" then return err("snapshot missing nodes") end
	for _, entry in ipairs(nodesData) do
		local nodeId = entry.nodeId
		local node = flow.getNodes()[nodeId]
		if not node then
			-- Node finnes ikke (feil ID eller ikke gjenopprettet); hopp over
		else
		pcall(function()
			local recipeIdToSet = (entry.activeRecipeId and type(entry.activeRecipeId) == "string" and entry.activeRecipeId ~= "") and entry.activeRecipeId or entry.recipeId
			if recipeIdToSet and type(recipeIdToSet) == "string" and node.setRecipe then
				local RecipeDefinitions = require(script.Parent.RecipeDefinitions)
				local recipe = RecipeDefinitions.getRecipe(recipeIdToSet)
				if recipe then
					node:setRecipe(recipe)
				end
			end
		end)
		pcall(function()
			if entry.state and type(entry.state) == "table" then
				if entry.state.powered == false then node._powered = false
				elseif entry.state.powered == true then node._powered = true end
				if entry.state.crafting == true then
					node._crafting = true
					node._timer = (entry.state.timer and entry.state.timer) or 0
				end
			end
		end)
		pcall(function()
			if entry.inventory and type(entry.inventory) == "table" then
				if node.addToInventory then
					for itemId, count in pairs(entry.inventory) do
						local n = type(count) == "number" and count or 1
						for _ = 1, n do
							node:addToInventory(tostring(itemId), 1)
						end
					end
				elseif node.flowType == "TransportNode" and node._queue and type(node._queue) == "table" then
					local simTime = flow._simTime or 0
					if node.setSimTime then node:setSimTime(simTime) end
					for itemId, count in pairs(entry.inventory) do
						local n = type(count) == "number" and count or 1
						for _ = 1, n do
							table.insert(node._queue, { itemId = tostring(itemId), amount = 1, enterTime = simTime })
						end
					end
				end
			end
		end)
		pcall(function()
			if entry.slots and type(entry.slots) == "table" and node._slots then
				for _, stack in ipairs(entry.slots) do
					if stack and stack.itemId and (stack.amount or 0) > 0 then
						node:addToInventory(tostring(stack.itemId), stack.amount or 1)
					end
				end
			end
		end)
		pcall(function()
			if entry.queue and type(entry.queue) == "table" and node._queue then
				local simTime = (flow._simTime or 0)
				if node.setSimTime then node:setSimTime(simTime) end
				local travelTime = (type(node._travelTime) == "number" and node._travelTime > 0) and node._travelTime or 1
				for _, q in ipairs(entry.queue) do
					local progress = type(q.progress) == "number" and q.progress or nil
					local enterTime = progress ~= nil and (simTime - (progress * travelTime)) or (type(q.enterTime) == "number" and q.enterTime or simTime)
					table.insert(node._queue, {
						itemId = tostring(q.itemId or ""),
						amount = q.amount or 1,
						enterTime = enterTime,
					})
				end
			end
		end)
		pcall(function()
			if entry.outputQueue and type(entry.outputQueue) == "table" and node._outputQueue then
				for _, o in ipairs(entry.outputQueue) do
					table.insert(node._outputQueue, {
						itemId = tostring(o.itemId or ""),
						preferredOutput = o.preferredOutput,
					})
				end
			end
		end)
		-- Tving visuell oppdatering for conveyor etter queue-restore.
		pcall(function()
			if node.view and type(node.view.update) == "function" then node.view:update(0) end
		end)
		pcall(function()
			if type(node.updateVisuals) == "function" then node:updateVisuals() end
		end)
		pcall(function()
			if type(node.refreshModels) == "function" then node:refreshModels() end
		end)
		-- Smartsplitter: gjenopprett filter per output fra lagret filterConfig.
		pcall(function()
			local filterConfig = entry.attributes and entry.attributes.filterConfig
			if type(filterConfig) == "table" and node.setFilter and type(node.setFilter) == "function" then
				local nodes = flow.getNodes()
				for downstreamNodeId, itemId in pairs(filterConfig) do
					local downNode = nodes and nodes[tostring(downstreamNodeId)]
					if downNode then
						node:setFilter(downNode, itemId and tostring(itemId) or nil)
					end
				end
			end
		end)
		end
	end
	if flow.update and type(flow.update) == "function" then
		flow.update(0.1)
	end
	invalidateSnapshotCache()
	return ok(nil)
end

-- Merk alle noder som for øyeblikket er registrert som Demo-noder (IsDemoNode = true). Bruk når spillet starter uten å laste snapshot (initial state).
function FactoryAPI.markAllCurrentNodesAsDemo()
	local connector = FactoryAPI._socketConnector
	if not connector or not connector.getRegisteredPairs then return end
	for _, p in ipairs(connector:getRegisteredPairs()) do
		if p and p.instance then
			local root = (connector.getRootForInstance and connector:getRootForInstance(p.instance)) or p.instance
			if root and type(root.SetAttribute) == "function" then
				root:SetAttribute("IsDemoNode", true)
			end
		end
	end
end

-- Allow external code (e.g. Main) to invalidate snapshot cache when graph changes outside API (SocketConnector.scanAndConnect, restorePlacements).
function FactoryAPI.invalidateSnapshotCache()
	invalidateSnapshotCache()
end

return FactoryAPI
