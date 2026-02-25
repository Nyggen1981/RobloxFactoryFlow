--[[
	SocketConnector - ADAPTER LAYER. Spatial socket connection adapter.
	NOT source of truth: workspace/attachments are only used to SUGGEST connections.
	Engine (Flow + NodeDefinitions) validates and applies; this module scans and proposes.
	Attribute-driven: Part/Model with NodeType becomes a Flow node (NodeFactory).
	Scans for Attachments whose name contains "OutputSocket" or "InputSocket".
	Avstand = (OutputSocket.WorldPosition - InputSocket.WorldPosition).Magnitude; kobling når <= 2.5 studs. Mangler Attachment => warn, ingen fallback til part-sentrum.
	Streng flow: A→B tillates ikke hvis B→A allerede er koblet (ingen direkte loops).
	Én kobling per Output.
	Emits: NodeRegistered, ConnectionCreated, NodeUnregistered, connectionsUpdated.
]]

local Workspace = game:GetService("Workspace")
local NodeFactory = require(script.Parent.NodeFactory)
local LogConfig = require(script.Parent.LogConfig)

local OUTPUT_SOCKET_PREFIX = "OutputSocket"
local INPUT_SOCKET_PREFIX = "InputSocket"
local SNAP_DISTANCE = 1.5
-- Minimum avstand for å godta kobling (0 = tillat alle avstander inkl. perfekt overlapp).
local MIN_SOCKET_SEPARATION = 0
-- Maks avstand mellom to noders root (modell-sentrum). Kobles aldri noder som er lenger enn dette fra hverandre (sanity mot feil WorldPosition).
local MAX_ROOT_DISTANCE = 50  -- Avstand mellom modellenes pivot; 10 var for strengt (conveyor→smelter ble kuttet).
-- Ved merger recovery (forkastet pga multi_input_socket): tillat litt større avstand til ledig inputsokkel så flere conveyors får koblet.
local MERGER_RECOVERY_SNAP = 2.5
local CONNECT_SINGLE_RADIUS = 15 -- studs; radius for målrettet skanning ved plassering
local SCAN_INTERVAL = 0.5

local SocketConnector = {}
SocketConnector._instanceToNode = {} -- [Instance] = Flow node
SocketConnector._connectedPairs = {} -- [OutputAttachment] = InputAttachment
SocketConnector._scanAccum = 0
SocketConnector._flow = nil
SocketConnector._descendantConnection = nil
SocketConnector._eventBus = nil
SocketConnector.isBuilding = false
SocketConnector._instancesRemoving = {}
SocketConnector._lastRebuildSignature = nil
SocketConnector._rebuildSummaryTimes = {}
SocketConnector._loggedDeadFlow = {}
SocketConnector._loggedOverlapPairs = {}

-- Find the node instance owning this descendant (Attachment, Part, etc.).
-- Returns the nearest ancestor (or self) that has NodeType attribute.
-- Falls back to Workspace-level root for legacy instances without NodeType on nested models.
local function getRoot(obj)
	if type(obj) ~= "userdata" or typeof(obj) ~= "Instance" then
		return nil
	end
	local current = obj
	while current and current ~= Workspace do
		if (current:IsA("BasePart") or current:IsA("Model")) and current:GetAttribute("NodeType") then
			return current
		end
		current = current.Parent
	end
	current = obj
	while current and current ~= Workspace do
		if (current:IsA("BasePart") or current:IsA("Model")) and current.Parent == Workspace then
			return current
		end
		current = current.Parent
	end
	return nil
end

-- Måler KUN fra sokler (Attachments). Aldri fra Part – bruk Attachment.WorldPosition.
local function getSocketWorldPosition(socket)
	if not socket or not socket:IsA("Attachment") then return nil end
	return socket.WorldPosition
end
local function getAttachmentWorldPosition(att)
	return getSocketWorldPosition(att)
end
-- Avstand mellom OutputSocket.WorldPosition og InputSocket.WorldPosition.
local function socketDistanceStuds(outSocketWorldPos, inSocketWorldPos)
	return (outSocketWorldPos - inSocketWorldPos).Magnitude
end

-- Attachment name contains "OutputSocket" or "InputSocket".
local function isOutputSocketName(name)
	return type(name) == "string" and string.find(name, OUTPUT_SOCKET_PREFIX) ~= nil
end

local function isInputSocketName(name)
	return type(name) == "string" and string.find(name, INPUT_SOCKET_PREFIX) ~= nil
end

local function hasSocket(instance)
	if not instance or not instance.GetDescendants then return false end
	for _, desc in ipairs(instance:GetDescendants()) do
		if desc:IsA("Attachment") and (isOutputSocketName(desc.Name) or isInputSocketName(desc.Name)) then
			return true
		end
	end
	return false
end

local function getNodeForAttachment(attachment)
	local root = getRoot(attachment)
	if not root then return nil end
	return SocketConnector._instanceToNode[root]
end

-- Maps socket direction suffix to NodeFactory slotNames order: R=1, F=2, L=3.
local SLOT_DIRECTION_MAP = { R = 1, F = 2, L = 3 }

-- For splitter (RoutingNode): resolve filter slot from socket name direction suffix
-- (R/F/L) matching NodeFactory slotNames {R=1, F=2, L=3}. Falls back to alphabetical
-- index if no direction suffix is found.
local function getOutputSocketSlotIndex(root, outAtt)
	if not root or not root.GetDescendants or not outAtt then return nil end
	local name = outAtt.Name or ""
	local dir = name:match("[_%-]([RFL])%d*$") or name:match("([RFL])$")
	if dir and SLOT_DIRECTION_MAP[dir] then
		return SLOT_DIRECTION_MAP[dir]
	end
	local list = {}
	for _, desc in ipairs(root:GetDescendants()) do
		if desc:IsA("Attachment") and isOutputSocketName(desc.Name) then
			table.insert(list, desc)
		end
	end
	if #list == 0 then return nil end
	table.sort(list, function(a, b) return (a.Name or "") < (b.Name or "") end)
	for i, att in ipairs(list) do
		if att == outAtt then return i end
	end
	return nil
end

function SocketConnector.findFirstInputSocket(instance)
	if not instance or not instance.GetDescendants then return nil end
	for _, desc in ipairs(instance:GetDescendants()) do
		if desc:IsA("Attachment") and isInputSocketName(desc.Name) then
			return desc
		end
	end
	return nil
end

local function getNodeDisplayName(node)
	if node._name then return node._name end
	return node.flowType or "Node"
end

-- Align model containing inSocket so it lines up with target outSocket. Uses attachment orientation only (no model forward/yaw).
-- targetCF = outSocket world CFrame, localOffset = inSocket.CFrame, newModelCF = targetCF * localOffset:Inverse()
local SNAP_SKIP_DISTANCE = 0.05 -- do not snap if sockets already this close (avoids re-snapping aligned conveyors)
local function getSocketWorldCFrame(socket)
	if not socket or not socket:IsA("Attachment") then return nil end
	return socket.WorldCFrame
end
function SocketConnector.alignModelToSocket(inSocket, outSocket)
	if not inSocket or not outSocket then return end
	if not inSocket:IsA("Attachment") or not outSocket:IsA("Attachment") then return end
	local model = getRoot(inSocket)
	if not model then return end
	local targetCF = getSocketWorldCFrame(outSocket)
	if not targetCF then return end
	local localOffset = inSocket.CFrame
	local newModelCF = targetCF * localOffset:Inverse()
	if LogConfig.shouldLogRebuildVerbose() then
		local name = model.Name or tostring(model)
		local hasVisuals = model:FindFirstChild("Visuals") and " (has Visuals)" or ""
		print("[alignModelToSocket] PivotTo model=" .. tostring(name) .. hasVisuals)
	end
	if model.PivotTo and type(model.PivotTo) == "function" then
		model:PivotTo(newModelCF)
	elseif model.CFrame then
		model.CFrame = newModelCF
	end
end

-- Prevent repeated snapping: only connect/snap once per output socket.
local function alreadyConnected(outputSocket)
	return SocketConnector._connectedPairs[outputSocket] ~= nil
end

-- Force engine link: update node _outputs/_inputs directly so engine matches physical distance.
local function forceEngineLink(sourceNode, targetNode, filterSlot)
	if not sourceNode or not targetNode then return false end
	sourceNode:addOutput(targetNode, filterSlot)
	targetNode:addInput(sourceNode)
	return true
end

function SocketConnector.setFlow(flow)
	SocketConnector._flow = flow
end

function SocketConnector.setEventBus(eventBus)
	SocketConnector._eventBus = eventBus
end

local function emit(eventName, data)
	if SocketConnector._eventBus then
		SocketConnector._eventBus:emit(eventName, data)
	end
end

-- Attribute-driven: create node via NodeFactory when instance (or nearest NodeType ancestor) has NodeType
local function tryRegisterNodeFromInstance(instance)
	local nodeInst = getRoot(instance)
	if not nodeInst then return end
	if not (nodeInst:IsA("BasePart") or nodeInst:IsA("Model")) then return end
	if SocketConnector._instanceToNode[nodeInst] then return end
	if nodeInst:GetAttribute("NodeType") == nil then return end
	local flow = SocketConnector._flow
	if not flow or not flow.registerNode then return end
	local node = NodeFactory.create(nodeInst, flow)
	if node then
		flow.registerNode(node)
		SocketConnector.registerNodeInstance(nodeInst, node)
	end
end

function SocketConnector.startAutoDiscovery()
	if SocketConnector._descendantConnection then return end
	SocketConnector._descendantConnection = Workspace.DescendantAdded:Connect(function(obj)
		if obj:GetAttribute("NodeType") == nil then return end
		tryRegisterNodeFromInstance(obj)
	end)
	-- Discover existing: unique roots with NodeType
	local seen = {}
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:GetAttribute("NodeType") ~= nil then
			local root = getRoot(desc)
			if root and not seen[root] then
				seen[root] = true
				tryRegisterNodeFromInstance(root)
			end
		end
	end
end

function SocketConnector.stopAutoDiscovery()
	if SocketConnector._descendantConnection then
		SocketConnector._descendantConnection:Disconnect()
		SocketConnector._descendantConnection = nil
	end
end

-- Return root Model/Part used for registration (same key as in _instanceToNode). For removeNode/Destroy.
function SocketConnector.getRootForInstance(instance)
	if not instance then return nil end
	return getRoot(instance)
end

-- Mark instance (root) as being removed so connect logic skips it. Nil to clear.
function SocketConnector.setInstanceRemoving(instance, isRemoving)
	if not instance then return end
	if isRemoving then
		SocketConnector._instancesRemoving[instance] = true
	else
		SocketConnector._instancesRemoving[instance] = nil
	end
end

function SocketConnector.isInstanceRemoving(instance)
	if not instance then return false end
	local root = getRoot(instance)
	return root and SocketConnector._instancesRemoving[root] == true or false
end

-- Return Flow node for a machine instance (Part or Model, or descendant). Used for runtime recipe selection.
function SocketConnector.getNodeForInstance(instance)
	if not instance then return nil end
	local root = getRoot(instance)
	if root and SocketConnector._instancesRemoving[root] then return nil end
	return root and SocketConnector._instanceToNode[root] or nil
end

-- Return instance (root Model/Part) for a node. Used only to derive plain spatial data; do not expose Instance.
local function getInstanceForNode(node)
	if not node then return nil end
	for instance, n in pairs(SocketConnector._instanceToNode) do
		if n == node then return instance end
	end
	return nil
end

-- Return world position as plain Vector3 (no Instance). For API/NodeAdapter only.
function SocketConnector.getPositionForNode(node)
	local instance = getInstanceForNode(node)
	if not instance then return nil end
	local part = (instance:IsA("Model") and instance.PrimaryPart) or (instance:IsA("BasePart") and instance) or instance.PrimaryPart or instance:FindFirstChildWhichIsA("BasePart")
	if not part then return nil end
	return Vector3.new(part.Position.X, part.Position.Y, part.Position.Z)
end

-- Return world rotation yaw (radians, XZ plane). Plain number only.
function SocketConnector.getRotationYawForNode(node)
	local instance = getInstanceForNode(node)
	if not instance then return nil end
	local part = (instance:IsA("Model") and instance.PrimaryPart) or (instance:IsA("BasePart") and instance) or instance.PrimaryPart or instance:FindFirstChildWhichIsA("BasePart")
	if not part then return nil end
	local look = part.CFrame.LookVector
	return math.atan2(-look.Z, look.X)
end

-- Return all currently registered (instance, node) pairs for DebugVisualLayer seeding
function SocketConnector.getRegisteredPairs()
	local list = {}
	for instance, node in pairs(SocketConnector._instanceToNode) do
		table.insert(list, { instance = instance, node = node })
	end
	return list
end

-- Return all currently connected socket pairs (fromAttachment, toAttachment)
function SocketConnector.getConnectedPairs()
	local list = {}
	for outAtt, inAtt in pairs(SocketConnector._connectedPairs) do
		table.insert(list, { fromAttachment = outAtt, toAttachment = inAtt })
	end
	return list
end

-- Return connection graph as plain data for debug/snapshot (no Instance refs).
function SocketConnector.getConnectionGraph()
	local list = {}
	for outAtt, inAtt in pairs(SocketConnector._connectedPairs) do
		local outNode = getNodeForAttachment(outAtt)
		local inNode = getNodeForAttachment(inAtt)
		if outNode and inNode and outNode.id and inNode.id then
			local fromSocketIndex = (outAtt.GetAttribute and outAtt:GetAttribute("Order")) or 0
			local toSocketIndex = (inAtt.GetAttribute and inAtt:GetAttribute("Order")) or 0
			table.insert(list, {
				fromNodeId = outNode.id,
				toNodeId = inNode.id,
				fromSocketIndex = fromSocketIndex,
				toSocketIndex = toSocketIndex,
			})
		end
	end
	return list
end

-- Register a Part or Model in Workspace with its Flow node (for Attachment → Node mapping)
-- MUST emit NodeRegistered AFTER registration so DebugVisualLayer can create markers/billboards
function SocketConnector.registerNodeInstance(instance, node)
	if not instance or not node then return end
	SocketConnector._instanceToNode[instance] = node
	local data = { instance = instance, node = node }
	emit("NodeRegistered", data)
end

function SocketConnector.beginBuild()
	SocketConnector.isBuilding = true
	if SocketConnector._flow and type(SocketConnector._flow.setSimulationPaused) == "function" then
		SocketConnector._flow.setSimulationPaused(true)
	end
end

function SocketConnector.endBuild()
	SocketConnector.isBuilding = false
	-- wait one frame so attachments have correct world transforms
	task.wait()
	SocketConnector.clearAllConnections()
	SocketConnector.scanAndConnect()
	-- Unpause so Flow.update runs and items move along connections.
	if SocketConnector._flow and type(SocketConnector._flow.setSimulationPaused) == "function" then
		SocketConnector._flow.setSimulationPaused(false)
	end
	-- Event ordering: connectionsUpdated after all connections built (never before nodePlaced for this build).
	if SocketConnector._eventBus then
		SocketConnector._eventBus:emit("connectionsUpdated", {})
	end
end

function SocketConnector.clearAllConnections()
	SocketConnector._connectedPairs = {}
	for _, node in pairs(SocketConnector._instanceToNode) do
		node._inputs = {}
		node._outputs = {}
	end
end

-- True if engine graph already has outNode -> inNode.
local function hasConnection(outNode, inNode)
	for _, o in ipairs(outNode._outputs or {}) do
		if o and o.node == inNode then return true end
	end
	return false
end

-- Hent alle Output/Input-sokler (kun Attachments – måling fra part brukes ikke).
local function getSocketsFromInstance(root)
	local outputs, inputs = {}, {}
	if not root or not root.GetDescendants then return outputs, inputs end
	for _, desc in ipairs(root:GetDescendants()) do
		if not desc:IsA("Attachment") then continue end
		local name = desc.Name
		if isOutputSocketName(name) then table.insert(outputs, desc) end
		if isInputSocketName(name) then table.insert(inputs, desc) end
	end
	return outputs, inputs
end

-- Posisjon for en root (Model eller BasePart) til bruk i radius-søk.
local function getRootPosition(root)
	if not root then return nil end
	if root:IsA("Model") and root.GetPivot then
		return root:GetPivot().Position
	end
	if root:IsA("BasePart") then
		return root.Position
	end
	return nil
end

-- Målrettet skanning: kun den nye instansen og nabonoder innenfor CONNECT_SINGLE_RADIUS. Bruker GetPartBoundsInRadius + getRoot for å finne relevante noder.
function SocketConnector.connectSingle(instance)
	if SocketConnector.isBuilding then return end
	if not instance or not instance.Parent then return end
	local newRoot = getRoot(instance)
	if not newRoot then return end
	if SocketConnector._instancesRemoving[newRoot] then return end
	if not SocketConnector._instanceToNode[newRoot] then return end

	local flow = SocketConnector._flow
	if not flow or not flow.getNodes then return end
	local nodes = flow.getNodes()

	local center = getRootPosition(newRoot)
	if not center then return end

	local overlapParams = OverlapParams.new()
	overlapParams.FilterDescendantsInstances = { newRoot }
	overlapParams.FilterType = Enum.RaycastFilterType.Exclude
	local parts = workspace:GetPartBoundsInRadius(center, CONNECT_SINGLE_RADIUS, overlapParams)

	local neighborRoots = {}
	for _, part in ipairs(parts or {}) do
		if not part:IsA("BasePart") then continue end
		local root = getRoot(part)
		if root and root ~= newRoot and not SocketConnector._instancesRemoving[root] and SocketConnector._instanceToNode[root] then
			neighborRoots[root] = true
		end
	end

	local newOutputs, newInputs = getSocketsFromInstance(newRoot)
	local neighborOutputs, neighborInputs = {}, {}
	for root, _ in pairs(neighborRoots) do
		local outs, ins = getSocketsFromInstance(root)
		for _, a in ipairs(outs) do table.insert(neighborOutputs, a) end
		for _, a in ipairs(ins) do table.insert(neighborInputs, a) end
	end

	local function connectBestMatch(outAtt, candidateInputs)
		local outNode = getNodeForAttachment(outAtt)
		if not outNode then return end
		local outPos = getAttachmentWorldPosition(outAtt)
		if not outPos then return end
		local outRoot = getRoot(outAtt)
		local outEngineNode = nodes[outNode.id] or outNode
		if SocketConnector._connectedPairs[outAtt] then
			local cur = SocketConnector._connectedPairs[outAtt]
			if cur and cur.Parent then
				local inPos = getAttachmentWorldPosition(cur)
				local d = inPos and (outPos - inPos).Magnitude or 0
				local curInRoot = getRoot(cur)
				local orp = getRootPosition(outRoot)
				local irp = curInRoot and getRootPosition(curInRoot)
				local rootOk = (not orp or not irp) or (orp - irp).Magnitude <= MAX_ROOT_DISTANCE
				if inPos and rootOk and d >= MIN_SOCKET_SEPARATION and d <= SNAP_DISTANCE then return end
			end
		end
		for _, inAtt in ipairs(candidateInputs) do
			if getRoot(inAtt) == outRoot then continue end
			local inNode = getNodeForAttachment(inAtt)
			if not inNode then continue end
			local inPos = getAttachmentWorldPosition(inAtt)
			if not inPos then continue end
			local inRoot = getRoot(inAtt)
			local orp = getRootPosition(outRoot)
			local irp = inRoot and getRootPosition(inRoot)
			if orp and irp and (orp - irp).Magnitude > MAX_ROOT_DISTANCE then continue end
			local d = (outPos - inPos).Magnitude
			if d < MIN_SOCKET_SEPARATION or d > SNAP_DISTANCE then continue end
			local inEngineNode = nodes[inNode.id] or inNode
			if hasConnection(outEngineNode, inEngineNode) then continue end
			if hasConnection(inEngineNode, outEngineNode) then continue end
			forceEngineLink(outEngineNode, inEngineNode, outAtt:GetAttribute("Order"))
			SocketConnector._connectedPairs[outAtt] = inAtt
			emit("ConnectionCreated", { fromNode = outNode, toNode = inNode, fromAttachment = outAtt, toAttachment = inAtt })
			break
		end
	end

	for _, outAtt in ipairs(newOutputs) do
		connectBestMatch(outAtt, neighborInputs)
	end
	for _, outAtt in ipairs(neighborOutputs) do
		connectBestMatch(outAtt, newInputs)
	end

	local ok_api, api = pcall(require, script.Parent.FactoryAPI)
	if ok_api and api and type(api.invalidateSnapshotCache) == "function" then
		api.invalidateSnapshotCache()
	end
end

function SocketConnector.scanAndConnect()
	if SocketConnector.isBuilding then return end

	local flow = SocketConnector._flow
	if not flow or not flow.getNodes then return end
	local nodes = flow.getNodes()

	-- Phase 1: Collect sockets, then compute desired state only (no engine changes yet).
	local outputSockets = {}
	local inputSockets = {}
	for instance, _ in pairs(SocketConnector._instanceToNode) do
		if SocketConnector._instancesRemoving[instance] then continue end
		if not (instance:IsA("Model") or instance:IsA("BasePart")) or not instance.GetDescendants then continue end
		for _, desc in ipairs(instance:GetDescendants()) do
			if not desc:IsA("Attachment") then continue end
			local name = desc.Name
			if isOutputSocketName(name) then table.insert(outputSockets, desc) end
			if isInputSocketName(name) then table.insert(inputSockets, desc) end
		end
	end
	-- Sorter output-sokler etter node-id så conveyors med lavere id (f.eks. 16, 18) får først valg av merger-input.
	table.sort(outputSockets, function(a, b)
		local na, nb = getNodeForAttachment(a), getNodeForAttachment(b)
		return (na and na.id or "") < (nb and nb.id or "")
	end)

	-- Phase 1: Compute desired state into temporary tables. Do NOT mutate _connectedPairs.
	-- desiredConnections[outAtt] = full record for apply; desiredPairs[outAtt] = inAtt for replace.
	local desiredConnections = {}
	local desiredPairs = {}
	local stats = {
		rejectedSameModule = 0,
		rejectedDistanceFail = 0,
		rejectedWrongDirection = 0,
		rejectedWrongType = 0,
	}
	for _, outAtt in ipairs(outputSockets) do
		local outRoot = getRoot(outAtt)
		local outNode = getNodeForAttachment(outAtt)
		if not outRoot or not outNode then continue end
		local outPos = getAttachmentWorldPosition(outAtt)
		if not outPos then continue end
		local outEngineNode = nodes[outNode.id] or outNode
		local currentInAtt = SocketConnector._connectedPairs[outAtt]
		if currentInAtt and currentInAtt.Parent then
			local inPos = getAttachmentWorldPosition(currentInAtt)
			local curDist = inPos and (outPos - inPos).Magnitude or (SNAP_DISTANCE + 1)
			local curInRoot = getRoot(currentInAtt)
			local orp = getRootPosition(outRoot)
			local irp = curInRoot and getRootPosition(curInRoot)
			local rootOk = (not orp or not irp) or (orp - irp).Magnitude <= MAX_ROOT_DISTANCE
			if inPos and rootOk and curDist >= MIN_SOCKET_SEPARATION and curDist <= SNAP_DISTANCE then
				local inNode = getNodeForAttachment(currentInAtt)
				if inNode then
					local order = outAtt:GetAttribute("Order")
					local filterSlot = (type(order) == "number" and order > 0) and order or nil
					if filterSlot == nil and outNode.flowType == "RoutingNode" then
						filterSlot = getOutputSocketSlotIndex(outRoot, outAtt)
					end
					local rec = {
						inAtt = currentInAtt,
						inNode = inNode,
						inEngineNode = nodes[inNode.id] or inNode,
						dist = curDist,
						outNode = outNode,
						outEngineNode = outEngineNode,
						filterSlot = filterSlot,
					}
					desiredConnections[outAtt] = rec
					desiredPairs[outAtt] = currentInAtt
					continue
				end
			end
		end
		-- Finn NÆRMESTE InputSocket innenfor 1.5 studs. Avvis overlap: dist < MIN_SOCKET_SEPARATION.
		local bestRec = nil
		local bestDist = SNAP_DISTANCE + 1
		for _, inAtt in ipairs(inputSockets) do
			if getRoot(inAtt) == outRoot then stats.rejectedSameModule = stats.rejectedSameModule + 1 continue end
			local inRoot = getRoot(inAtt)
			local inNode = getNodeForAttachment(inAtt)
			if not inNode then continue end
			local inPos = getAttachmentWorldPosition(inAtt)
			if not inPos then continue end
			local outRootPos = getRootPosition(outRoot)
			local inRootPos = getRootPosition(inRoot)
			if outRootPos and inRootPos and (outRootPos - inRootPos).Magnitude > MAX_ROOT_DISTANCE then continue end
			local dist = (outPos - inPos).Magnitude
			if dist < MIN_SOCKET_SEPARATION or dist > SNAP_DISTANCE or dist >= bestDist then continue end
			local order = outAtt:GetAttribute("Order")
			local filterSlot = (type(order) == "number" and order > 0) and order or nil
			if filterSlot == nil and outNode.flowType == "RoutingNode" then
				filterSlot = getOutputSocketSlotIndex(outRoot, outAtt)
			end
			bestDist = dist
			bestRec = {
				inAtt = inAtt,
				inNode = inNode,
				inEngineNode = nodes[inNode.id] or inNode,
				dist = dist,
				outNode = outNode,
				outEngineNode = outEngineNode,
				filterSlot = filterSlot,
			}
		end
		if bestRec then
			desiredConnections[outAtt] = bestRec
			desiredPairs[outAtt] = bestRec.inAtt
		else
			stats.rejectedDistanceFail = stats.rejectedDistanceFail + 1
		end
	end

	-- Enforce invariants: max 1 upstream PER INPUT SOCKET (per inAtt), and no cycles. Produce acceptedPairs + acceptedConnections only.
	local acceptedPairs = {}
	local acceptedConnections = {}
	local rejectedCycleCount = 0
	local rejectedMultiInputCount = 0
	do
		local rejected = {}
		-- Bygg nodeId -> liste av input-attachments (for merger: flere innganger på samme node).
		local nodeIdToInAtts = {}
		for _, inAtt in ipairs(inputSockets) do
			local inNode = getNodeForAttachment(inAtt)
			if inNode and inNode.id then
				if not nodeIdToInAtts[inNode.id] then nodeIdToInAtts[inNode.id] = {} end
				table.insert(nodeIdToInAtts[inNode.id], inAtt)
			end
		end
		-- 1) Multi-input: per INPUT ATTACHMENT (one upstream per socket), keep only the closest connection to that inAtt.
		local inAttToCandidates = {}
		for outAtt, rec in pairs(desiredConnections) do
			local inAtt = rec.inAtt
			if not inAtt then continue end
			if not inAttToCandidates[inAtt] then inAttToCandidates[inAtt] = {} end
			table.insert(inAttToCandidates[inAtt], { outAtt = outAtt, rec = rec })
		end

		-- [MergerDebug] Dynamisk: finn alle RoutingNode-mergers og vis input-connections (kun ved verbose logging).
		if LogConfig.shouldLogRebuildVerbose() then
			local function outId(rec) return rec and rec.outNode and rec.outNode.id or "?" end
			local function distVal(rec) return rec and rec.dist or nil end
			for nodeId, node in pairs(nodes) do
				if node.flowType ~= "RoutingNode" then continue end
				local inAtts = nodeIdToInAtts[nodeId]
				local nIn = inAtts and #inAtts or 0
				if nIn == 0 then continue end
				local lines = { "[MergerDebug] merger=" .. tostring(nodeId) .. " input_socket_count=" .. tostring(nIn) }
				for inAtt, candidates in pairs(inAttToCandidates) do
					local inNode = getNodeForAttachment(inAtt)
					if inNode and inNode.id == nodeId then
						for _, c in ipairs(candidates) do
							table.insert(lines, string.format("  %s -> %s dist=%.3f", outId(c.rec), nodeId, distVal(c.rec) or 0))
						end
					end
				end
				print(table.concat(lines, "\n"))
			end
		end

		if LogConfig.shouldLogRebuildVerbose() then
			print("[InvariantDebug]")
			for inAtt, candidates in pairs(inAttToCandidates) do
				local inNode = getNodeForAttachment(inAtt)
				local nodeId = inNode and inNode.id or "?"
				print("  inAtt node=" .. tostring(nodeId) .. " candidates = " .. tostring(#candidates))
			end
		end
		local afterMultiInput = {}
		for inAtt, candidates in pairs(inAttToCandidates) do
			local inNode = getNodeForAttachment(inAtt)
			local nodeId = inNode and inNode.id or "?"
			if #candidates > 1 then
				-- Nærmest vinner; ved lik avstand (innen 0.01) velg lavere node-id (f.eks. 16 før 37).
				table.sort(candidates, function(a, b)
					local da, db = a.rec.dist or 0, b.rec.dist or 0
					if math.abs(da - db) < 0.01 then
						local idA = a.rec.outNode and a.rec.outNode.id or ""
						local idB = b.rec.outNode and b.rec.outNode.id or ""
						return idA < idB
					end
					return da < db
				end)
				table.insert(afterMultiInput, candidates[1])
				local sel = candidates[1]
				local outId = sel.rec.outNode and sel.rec.outNode.id or "?"
				if LogConfig.shouldLogRebuildVerbose() then
					print("[InvariantSelected] inAtt node=" .. tostring(nodeId) .. " selected_out = " .. tostring(outId) .. " selected_dist = " .. tostring(sel.rec.dist) .. " rejected_count = " .. tostring(#candidates - 1))
				end
				LogConfig.logFlow("[MultiInputConflict] node=" .. tostring(nodeId) .. " candidates=" .. tostring(#candidates) .. " selected=" .. tostring(outId))
				for i = 2, #candidates do
					rejectedMultiInputCount = rejectedMultiInputCount + 1
					table.insert(rejected, { outAtt = candidates[i].outAtt, rec = candidates[i].rec, reason = "multi_input_socket" })
				end
			else
				table.insert(afterMultiInput, candidates[1])
				local sel = candidates[1]
				local outId = sel.rec.outNode and sel.rec.outNode.id or "?"
				if LogConfig.shouldLogRebuildVerbose() then
					print("[InvariantSelected] inAtt node=" .. tostring(nodeId) .. " selected_out = " .. tostring(outId) .. " selected_dist = " .. tostring(sel.rec.dist) .. " rejected_count = 0")
				end
			end
		end
		-- 1b) Merger: forkastede outputs som ville til samme inAtt → prøv annen ledig input-sokkel på SAMME node.
		local usedInAtts = {}
		for _, entry in ipairs(afterMultiInput) do
			usedInAtts[entry.rec.inAtt] = true
		end
		for _, r in ipairs(rejected) do
			if r.reason ~= "multi_input_socket" then continue end
			local rec = r.rec
			local inNode = rec.inNode
			local outAtt = r.outAtt
			local outNode = rec.outNode
			local outRoot = getRoot(outAtt)
			local outPos = getAttachmentWorldPosition(outAtt)
			if not outPos or not inNode or not inNode.id then continue end
			local inAttList = nodeIdToInAtts[inNode.id]
			if not inAttList then continue end
			for _, inAtt in ipairs(inAttList) do
				if usedInAtts[inAtt] or inAtt == rec.inAtt then continue end
				local inRoot = getRoot(inAtt)
				local inPos = getAttachmentWorldPosition(inAtt)
				if not inPos then continue end
				local dist = (outPos - inPos).Magnitude
				local maxRecoveryDist = MERGER_RECOVERY_SNAP
				if dist < MIN_SOCKET_SEPARATION or dist > maxRecoveryDist then continue end
				local outRootPos = getRootPosition(outRoot)
				local inRootPos = getRootPosition(inRoot)
				if outRootPos and inRootPos and (outRootPos - inRootPos).Magnitude > MAX_ROOT_DISTANCE then continue end
				usedInAtts[inAtt] = true
				local order = outAtt:GetAttribute("Order")
				local filterSlot = (type(order) == "number" and order > 0) and order or nil
				if filterSlot == nil and outNode.flowType == "RoutingNode" then
					filterSlot = getOutputSocketSlotIndex(outRoot, outAtt)
				end
				table.insert(afterMultiInput, {
					outAtt = outAtt,
					rec = {
						inAtt = inAtt,
						inNode = inNode,
						inEngineNode = nodes[inNode.id] or inNode,
						dist = dist,
						outNode = outNode,
						outEngineNode = rec.outEngineNode,
						filterSlot = filterSlot,
					}
				})
				LogConfig.logFlow("[MultiInputRecover] node=" .. tostring(inNode.id) .. " reassigned out=" .. tostring(outNode and outNode.id or "?") .. " to other socket")
				break
			end
		end
		-- 2) Cycle prevention: simulate graph, add edges in sorted order; reject if edge would create cycle.
		local simGraph = {}
		local function canReach(fromId, toId)
			local visited = {}
			local function dfs(id)
				if id == toId then return true end
				if visited[id] then return false end
				visited[id] = true
				for _, nextId in ipairs(simGraph[id] or {}) do
					if dfs(nextId) then return true end
				end
				return false
			end
			return dfs(fromId)
		end
		table.sort(afterMultiInput, function(a, b)
			local idA = a.rec.outNode and a.rec.outNode.id or ""
			local idB = b.rec.outNode and b.rec.outNode.id or ""
			if idA ~= idB then return idA < idB end
			return (a.outAtt.Name or "") < (b.outAtt.Name or "")
		end)
		local accepted = {}
		for _, entry in ipairs(afterMultiInput) do
			local outId = entry.rec.outNode and entry.rec.outNode.id
			local inId = entry.rec.inNode and entry.rec.inNode.id
			if not outId or not inId then table.insert(accepted, entry) continue end
			if canReach(inId, outId) then
				rejectedCycleCount = rejectedCycleCount + 1
				table.insert(rejected, { outAtt = entry.outAtt, rec = entry.rec, reason = "cycle" })
			else
				table.insert(accepted, entry)
				if not simGraph[outId] then simGraph[outId] = {} end
				table.insert(simGraph[outId], inId)
			end
		end
		if LogConfig.shouldLogRebuildVerbose() then
			for _, r in ipairs(rejected) do
				local fromId = r.rec.outNode and r.rec.outNode.id or "?"
				local toId = r.rec.inNode and r.rec.inNode.id or "?"
				print("[InvariantReject] reason=" .. tostring(r.reason) .. " edge=" .. tostring(fromId) .. " -> " .. tostring(toId))
			end
		end
		-- Populate ONLY from filtered connections; no merge with previous state.
		for _, entry in ipairs(accepted) do
			acceptedPairs[entry.outAtt] = entry.rec.inAtt
			acceptedConnections[entry.outAtt] = entry.rec
		end
		-- Diagnostics: max inputs in acceptedPairs only.
		local inDegreeAccepted = {}
		for _, inAtt in pairs(acceptedPairs) do
			local inNode = inAtt and getNodeForAttachment(inAtt)
			if inNode then inDegreeAccepted[inNode.id] = (inDegreeAccepted[inNode.id] or 0) + 1 end
		end
		local maxInputsAccepted = 0
		for _, d in pairs(inDegreeAccepted) do if d > maxInputsAccepted then maxInputsAccepted = d end end
		if LogConfig.shouldLogRebuildVerbose() then
			print("[InvariantResult] max_inputs_in_acceptedPairs = " .. tostring(maxInputsAccepted))
		end
	end

	-- Temporary runtime check: duplicate edges in accepted set (before clear/apply).
	do
		local seen = {}
		for outAtt, rec in pairs(acceptedConnections) do
			if rec and rec.outEngineNode and rec.inEngineNode then
				local key = (rec.outEngineNode.id or "?") .. "->" .. (rec.inEngineNode.id or "?")
				if seen[key] then
					print("[AcceptedDuplicateEdge] " .. key)
				else
					seen[key] = true
				end
			end
		end
	end

	-- Clear all engine state; rebuild is absolute source of truth (no diff, no partial disconnect).
	for _, node in pairs(nodes) do
		node._inputs = {}
		node._outputs = {}
	end
	SocketConnector._connectedPairs = acceptedPairs

	-- Apply connections from accepted set only: sorted order, then forceEngineLink.
	local sortedOutputs = {}
	for outAtt, _ in pairs(acceptedPairs) do
		table.insert(sortedOutputs, outAtt)
	end
	table.sort(sortedOutputs, function(a, b)
		local nodeA = getNodeForAttachment(a)
		local nodeB = getNodeForAttachment(b)
		local idA = nodeA and nodeA.id or ""
		local idB = nodeB and nodeB.id or ""
		if idA ~= idB then return idA < idB end
		return (a.Name or "") < (b.Name or "")
	end)
	for _, outAtt in ipairs(sortedOutputs) do
		local rec = acceptedConnections[outAtt]
		if not rec then continue end
		forceEngineLink(rec.outEngineNode, rec.inEngineNode, rec.filterSlot)
		emit("ConnectionCreated", {
			fromNode = rec.outNode,
			toNode = rec.inNode,
			fromAttachment = outAtt,
			toAttachment = rec.inAtt,
		})
	end

	-- Diagnostic: dump RoutingNode outputs after scanAndConnect
	for nodeId, node in pairs(nodes) do
		if node.flowType == "RoutingNode" and #(node._outputs or {}) > 0 then
			local parts = {}
			for i, out in ipairs(node._outputs) do
				table.insert(parts, string.format("out%d=%s slot=%s", i, tostring(out.node and out.node.id or "?"), tostring(out.filterSlot)))
			end
			print(string.format("[ScanResult] node=%s outputs=%d %s", tostring(nodeId), #node._outputs, table.concat(parts, " | ")))
		end
	end

	-- Hard assertion: duplicate edges in engine graph (runtime).
	for nodeId, node in pairs(nodes) do
		local seen = {}
		for _, up in ipairs(node._inputs or {}) do
			local id = up and up.id or nil
			if id then
				if seen[id] then
					print("[GraphDuplicateEdge] node=" .. tostring(nodeId) .. " upstream=" .. tostring(id))
				else
					seen[id] = true
				end
			end
		end
	end

	-- Re-anchor alle modeller (inkl. Visuals-sveis) ETTER at koblinger er satt, så kiste/visualler ikke spretter ut.
	do
		local AnchorModel = require(script.Parent.AnchorModel)
		for instance, _ in pairs(SocketConnector._instanceToNode) do
			if instance and instance.Parent and (instance:IsA("Model") or instance:IsA("BasePart")) then
				AnchorModel(instance)
			end
		end
	end

	-- Verification: max inputs and total connections after apply; optional one-line RebuildSummary (rate limited).
	do
		local inDegree = {}
		local allNodeIdsVerify = {}
		for outAtt, inAtt in pairs(SocketConnector._connectedPairs) do
			local outNode = getNodeForAttachment(outAtt)
			local inNode = inAtt and getNodeForAttachment(inAtt)
			if outNode then allNodeIdsVerify[outNode.id] = true end
			if inNode then
				allNodeIdsVerify[inNode.id] = true
				inDegree[inNode.id] = (inDegree[inNode.id] or 0) + 1
			end
		end
		local maxInputs = 0
		for _, d in pairs(inDegree) do if d > maxInputs then maxInputs = d end end
		local totalConnections = 0
		for _ in pairs(SocketConnector._connectedPairs) do totalConnections = totalConnections + 1 end
		local totalModules = 0
		for _ in pairs(allNodeIdsVerify) do totalModules = totalModules + 1 end
		if LogConfig.shouldLogRebuildVerbose() then
			print("[RebuildVerification] max_inputs_after_apply = " .. tostring(maxInputs) .. " total_connections_after_apply = " .. tostring(totalConnections))
		end
		local sig = string.format("%d %d %d %d %d", totalModules, totalConnections, maxInputs, rejectedCycleCount, rejectedMultiInputCount)
		if LogConfig.shouldLogRebuildSummary() and sig ~= (SocketConnector._lastRebuildSignature or "") then
			SocketConnector._lastRebuildSignature = sig
			local t = tick()
			table.insert(SocketConnector._rebuildSummaryTimes, t)
			local cutoff = t - 2
			while #SocketConnector._rebuildSummaryTimes > 0 and SocketConnector._rebuildSummaryTimes[1] < cutoff do
				table.remove(SocketConnector._rebuildSummaryTimes, 1)
			end
			if #SocketConnector._rebuildSummaryTimes > 3 then
				LogConfig.logFlow("[RebuildThrash] rebuilds=" .. tostring(#SocketConnector._rebuildSummaryTimes))
			end
			print("[RebuildSummary] nodes=" .. tostring(totalModules) .. " connections=" .. tostring(totalConnections) .. " max_inputs=" .. tostring(maxInputs) .. " cycles_rejected=" .. tostring(rejectedCycleCount) .. " multi_input_rejected=" .. tostring(rejectedMultiInputCount))
		end
	end
	-- [GapDiag] Engangs-diagnostikk: for hver merger med ubrukte input-sokler, vis nærmeste ubrukte output-socket og avstand.
	if not SocketConnector._gapDiagDone then
		SocketConnector._gapDiagDone = true
		local usedOutputs = {}
		for outAtt, _ in pairs(SocketConnector._connectedPairs) do usedOutputs[outAtt] = true end
		local usedInputs = {}
		for _, inAtt in pairs(SocketConnector._connectedPairs) do usedInputs[inAtt] = true end
		local freeOutputs = {}
		for _, o in ipairs(outputSockets) do
			if not usedOutputs[o] then table.insert(freeOutputs, o) end
		end
		local diagInAtts = {}
		for _, inAtt in ipairs(inputSockets) do
			local inNode = getNodeForAttachment(inAtt)
			if inNode and inNode.id then
				if not diagInAtts[inNode.id] then diagInAtts[inNode.id] = {} end
				table.insert(diagInAtts[inNode.id], inAtt)
			end
		end
		for nodeId, node in pairs(nodes) do
			if node.flowType ~= "RoutingNode" then continue end
			local inAtts = diagInAtts[nodeId]
			if not inAtts then continue end
			for _, inAtt in ipairs(inAtts) do
				if usedInputs[inAtt] then continue end
				local iPos = getSocketWorldPosition(inAtt)
				if not iPos then continue end
				local bestDist, bestId = math.huge, "?"
				for _, freeOut in ipairs(freeOutputs) do
					local oPos = getSocketWorldPosition(freeOut)
					if oPos then
						local d = (oPos - iPos).Magnitude
						if d < bestDist then
							bestDist = d
							local outNode = getNodeForAttachment(freeOut)
							bestId = outNode and outNode.id or "?"
						end
					end
				end
				print(string.format("[GapDiag] merger=%s unconnected_input pos=(%.1f,%.1f,%.1f) nearest_free_output=%s dist=%.3f SNAP=%.1f",
					tostring(nodeId), iPos.X, iPos.Y, iPos.Z, bestId, bestDist, SNAP_DISTANCE))
			end
		end
		local freeOutNodes = {}
		for _, o in ipairs(freeOutputs) do
			local outNode = getNodeForAttachment(o)
			if outNode then
				local oPos = getSocketWorldPosition(o)
				if oPos and not freeOutNodes[outNode.id] then
					freeOutNodes[outNode.id] = true
					print(string.format("[GapDiag] free_output node=%s socket_pos=(%.1f,%.1f,%.1f)", tostring(outNode.id), oPos.X, oPos.Y, oPos.Z))
				end
			end
		end
	end
	-- Zero-distance alert (runtime): once per pair.
	if LogConfig.shouldLogFlow() then
		for outAtt, inAtt in pairs(SocketConnector._connectedPairs) do
			local op = getAttachmentWorldPosition(outAtt)
			local ip = inAtt and getAttachmentWorldPosition(inAtt)
			if op and ip then
				local d = (op - ip).Magnitude
				if d < 0.001 then
					local outNode = getNodeForAttachment(outAtt)
					local inNode = inAtt and getNodeForAttachment(inAtt)
					local fromId = outNode and outNode.id or "?"
					local toId = inNode and inNode.id or "?"
					local key = tostring(fromId) .. "_" .. tostring(toId)
					if not SocketConnector._loggedOverlapPairs[key] then
						SocketConnector._loggedOverlapPairs[key] = true
						LogConfig.logFlow("[SocketOverlap] from=" .. tostring(fromId) .. " to=" .. tostring(toId) .. " dist=" .. string.format("%.6f", d))
					end
				end
			end
		end
	end

	-- Compact graph stats (read-only from _connectedPairs); trace only.
	if LogConfig.shouldLogRebuildVerbose() then
	do
		local graph = {}
		local inDegree = {}
		local allNodeIds = {}
		local function addNode(id)
			if not allNodeIds[id] then allNodeIds[id] = true end
		end
		for outAtt, inAtt in pairs(SocketConnector._connectedPairs) do
			local outNode = getNodeForAttachment(outAtt)
			local inNode = inAtt and getNodeForAttachment(inAtt)
			if outNode and inNode then
				addNode(outNode.id)
				addNode(inNode.id)
				if not graph[outNode.id] then graph[outNode.id] = {} end
				table.insert(graph[outNode.id], inNode.id)
				inDegree[inNode.id] = (inDegree[inNode.id] or 0) + 1
			end
		end
		local totalConnections = 0
		for _ in pairs(SocketConnector._connectedPairs) do totalConnections = totalConnections + 1 end
		local totalModules = 0
		for _ in pairs(allNodeIds) do totalModules = totalModules + 1 end
		local totalSockets = 0
		for id, _ in pairs(allNodeIds) do
			totalSockets = totalSockets + (graph[id] and #graph[id] or 0) + (inDegree[id] or 0)
		end

		local outDegrees, inDegrees = {}, {}
		for id, _ in pairs(allNodeIds) do
			table.insert(outDegrees, graph[id] and #graph[id] or 0)
			table.insert(inDegrees, inDegree[id] or 0)
		end
		local function minMaxAvg(t)
			if #t == 0 then return 0, 0, 0 end
			local minv, maxv, sum = t[1], t[1], 0
			for _, v in ipairs(t) do
				if v < minv then minv = v end
				if v > maxv then maxv = v end
				sum = sum + v
			end
			return minv, maxv, sum / #t
		end
		local outMin, outMax, outAvg = minMaxAvg(outDegrees)
		local inMin, inMax, inAvg = minMaxAvg(inDegrees)

		-- Simple cycle detection (DFS back-edge).
		local cycleNodes = {}
		local path, pathSet = {}, {}
		local visited = {}
		local function dfs(u)
			pathSet[u] = true
			table.insert(path, u)
			for _, v in ipairs(graph[u] or {}) do
				if pathSet[v] then
					local cycle = {}
					local start = 1
					for i = 1, #path do if path[i] == v then start = i break end end
					for i = start, #path do cycle[path[i]] = true end
					cycle[v] = true
					for id, _ in pairs(cycle) do cycleNodes[id] = true end
				elseif not visited[v] then
					dfs(v)
				end
			end
			table.remove(path)
			pathSet[u] = nil
			visited[u] = true
		end
		for id, _ in pairs(allNodeIds) do
			if not visited[id] then dfs(id) end
		end

		-- Topology heuristic (read-only).
		local hasCycles = next(cycleNodes) ~= nil
		local linearCount = 0
		for id, _ in pairs(allNodeIds) do
			local o = graph[id] and #graph[id] or 0
			local i = inDegree[id] or 0
			if o <= 1 and i <= 1 then linearCount = linearCount + 1 end
		end
		local linearRatio = totalModules > 0 and (linearCount / totalModules) or 0
		local maxPossible = totalModules > 1 and (totalModules * (totalModules - 1) / 2) or 0
		local denseThreshold = maxPossible * 0.5
		local topology
		if hasCycles then topology = "cyclic graph"
		elseif totalConnections >= denseThreshold then topology = "dense mesh"
		elseif linearRatio >= 0.9 then topology = "mostly linear chain"
		else topology = "branching tree"
		end

		print("[SocketConnector] Graph Stats:")
		print("1) Total modules: " .. tostring(totalModules))
		print("2) Total sockets: " .. tostring(totalSockets))
		print("3) Total connections: " .. tostring(totalConnections))
		print("4) Degree distribution:")
		print("   - outputs per module: min: " .. tostring(outMin) .. ", max: " .. tostring(outMax) .. ", average: " .. string.format("%.2f", outAvg))
		print("   - inputs per module: min: " .. tostring(inMin) .. ", max: " .. tostring(inMax) .. ", average: " .. string.format("%.2f", inAvg))
		print("5) Fan-in anomalies (input count > 1):")
		local fanInAny = false
		for id, _ in pairs(allNodeIds) do
			local d = inDegree[id] or 0
			if d > 1 then print("   " .. tostring(id) .. " (" .. tostring(d) .. ")") fanInAny = true end
		end
		if not fanInAny then print("   (none)") end
		print("6) Fan-out anomalies (output count > 1):")
		local fanOutAny = false
		for id, _ in pairs(allNodeIds) do
			local d = graph[id] and #graph[id] or 0
			if d > 1 then print("   " .. tostring(id) .. " (" .. tostring(d) .. ")") fanOutAny = true end
		end
		if not fanOutAny then print("   (none)") end
		print("7) Loop detection (simple cycles):")
		if next(cycleNodes) then
			local list = {}
			for id, _ in pairs(cycleNodes) do table.insert(list, tostring(id)) end
			table.sort(list)
			print("   " .. table.concat(list, ", "))
		else
			print("   (none)")
		end
		print("8) Topology shape guess: " .. topology)
	end
	end

	-- [GraphInvariantCheck] Read-only: traverse _connectedPairs, report violations only. Trace only.
	if LogConfig.shouldLogRebuildVerbose() then
	do
		local inDegreeByModule = {}
		local outDegreeByModule = {}
		local multiInputModules = {}
		local directionViolations = {}
		local selfConnections = {}
		for outAtt, inAtt in pairs(SocketConnector._connectedPairs) do
			local outNode = getNodeForAttachment(outAtt)
			local inNode = inAtt and getNodeForAttachment(inAtt)
			if not outNode or not inNode then continue end
			outDegreeByModule[outNode.id] = (outDegreeByModule[outNode.id] or 0) + 1
			inDegreeByModule[inNode.id] = (inDegreeByModule[inNode.id] or 0) + 1
			local keyIsOutput = outAtt and outAtt.Name and isOutputSocketName(outAtt.Name)
			local valIsInput = inAtt and inAtt.Name and isInputSocketName(inAtt.Name)
			if not keyIsOutput or not valIsInput then
				table.insert(directionViolations, tostring(outNode.id) .. " -> " .. tostring(inNode.id) .. " (key_is_output=" .. tostring(keyIsOutput) .. " val_is_input=" .. tostring(valIsInput) .. ")")
			end
			if outNode.id == inNode.id then
				table.insert(selfConnections, tostring(outNode.id))
			end
		end
		for modId, d in pairs(inDegreeByModule) do
			if d > 1 then table.insert(multiInputModules, tostring(modId) .. " (" .. tostring(d) .. ")") end
		end
		table.sort(multiInputModules)
		table.sort(directionViolations)
		table.sort(selfConnections)
		local nonDetSignals = {}
		if #multiInputModules > 0 then
			table.insert(nonDetSignals, "multi_input_modules present: which upstream is used may depend on iteration order")
		end
		table.insert(nonDetSignals, "rebuild applies in sorted order (module ID + socket name); pairs() still used for read-only traversal elsewhere")
		print("[GraphInvariantCheck]")
		print("multi_input_modules:")
		for _, s in ipairs(multiInputModules) do print("  " .. s) end
		if #multiInputModules == 0 then print("  (none)") end
		print("direction_violations:")
		for _, s in ipairs(directionViolations) do print("  " .. s) end
		if #directionViolations == 0 then print("  (none)") end
		print("self_connections:")
		for _, s in ipairs(selfConnections) do print("  " .. s) end
		if #selfConnections == 0 then print("  (none)") end
		print("non_deterministic_order_signals:")
		for _, s in ipairs(nonDetSignals) do print("  " .. s) end
	end
	end

	-- [SocketPositionAudit] Read-only: overlapping sockets, transform usage, zero-distance connections. Trace only.
	if LogConfig.shouldLogRebuildVerbose() then
	do
		local posToCount = {}
		local posToAtts = {}
		for instance, _ in pairs(SocketConnector._instanceToNode) do
			if SocketConnector._instancesRemoving[instance] then continue end
			if not (instance:IsA("Model") or instance:IsA("BasePart")) or not instance.GetDescendants then continue end
			for _, desc in ipairs(instance:GetDescendants()) do
				if not desc:IsA("Attachment") then continue end
				local name = desc.Name
				if not isOutputSocketName(name) and not isInputSocketName(name) then continue end
				local pos = getAttachmentWorldPosition(desc)
				if not pos then continue end
				local key = string.format("%.4f,%.4f,%.4f", pos.X, pos.Y, pos.Z)
				posToCount[key] = (posToCount[key] or 0) + 1
				if not posToAtts[key] then posToAtts[key] = {} end
				table.insert(posToAtts[key], desc)
			end
		end
		local overlappingSocketCount = 0
		for _, c in pairs(posToCount) do
			if c > 1 then overlappingSocketCount = overlappingSocketCount + c end
		end
		local distanceZeroExamples = {}
		local DIST_EPS = 0.0001
		for outAtt, inAtt in pairs(SocketConnector._connectedPairs) do
			local op = getAttachmentWorldPosition(outAtt)
			local ip = inAtt and getAttachmentWorldPosition(inAtt)
			if op and ip then
				local d = (op - ip).Magnitude
				if d < DIST_EPS then
					local outNode = getNodeForAttachment(outAtt)
					local inNode = getNodeForAttachment(inAtt)
					table.insert(distanceZeroExamples, tostring(outNode and outNode.id or "?") .. " -> " .. tostring(inNode and inNode.id or "?") .. " (dist=" .. string.format("%.6f", d) .. ")")
				end
			end
		end
		local totalZero = #distanceZeroExamples
		if totalZero > 5 then
			for i = 6, totalZero do distanceZeroExamples[i] = nil end
			table.insert(distanceZeroExamples, "... (" .. tostring(totalZero) .. " total)")
		end
		print("[SocketPositionAudit]")
		print("overlapping_socket_count: " .. tostring(overlappingSocketCount) .. " (attachments sharing same world position)")
		print("possible_transform_issue: false (connection logic uses WorldPosition only; no LocalPosition for distance)")
		print("distance_zero_connections:")
		for _, s in ipairs(distanceZeroExamples) do print("  " .. s) end
		if #distanceZeroExamples == 0 then print("  (none)") end
	end
	end

	if LogConfig.shouldLogRebuildVerbose() then
		print("[UpstreamConsistencyCheck] graph_source: Flow node._inputs / node._outputs ...")
		print("[RebuildIntegrity] clears_previous_state: true ...")
	end

	-- FlowGap: compact logs for missing upstream/downstream; DeadFlow if still missing after 1s (logging only). Rate-limit DeadFlow to once per node per 10s.
	local MISSING_LINK_WARN_DELAY = 1.0
	local DEAD_FLOW_DELAY = 1.0
	local DEAD_FLOW_LOG_COOLDOWN = 10.0
	if not SocketConnector._missingInputSince then SocketConnector._missingInputSince = {} end
	if not SocketConnector._missingOutputSince then SocketConnector._missingOutputSince = {} end
	if not SocketConnector._loggedDeadFlow then SocketConnector._loggedDeadFlow = {} end
	if not SocketConnector._lastDeadFlowLogTime then SocketConnector._lastDeadFlowLogTime = {} end
	local now = tick()
	for _, node in pairs(nodes) do
		local ft = node.flowType or ""
		if ft == "TransportNode" or ft == "Conveyor" or ft == "Transport" then
			local ni = #(node._inputs or {})
			local no = #(node._outputs or {})
			if ni == 0 and no > 0 then
				if not SocketConnector._missingInputSince[node.id] then SocketConnector._missingInputSince[node.id] = now end
				local elapsed = now - SocketConnector._missingInputSince[node.id]
				if elapsed >= MISSING_LINK_WARN_DELAY and not (SocketConnector._loggedMissingInput and SocketConnector._loggedMissingInput[node.id]) then
					if not SocketConnector._loggedMissingInput then SocketConnector._loggedMissingInput = {} end
					SocketConnector._loggedMissingInput[node.id] = true
					LogConfig.logFlow("[FlowGap] node=" .. tostring(node.id) .. " missing_upstream cause=" .. LogConfig.buildFlowSnapshot(node))
				end
				if elapsed >= DEAD_FLOW_DELAY then
					local lastLog = SocketConnector._lastDeadFlowLogTime[node.id] or 0
					if now - lastLog >= DEAD_FLOW_LOG_COOLDOWN then
						SocketConnector._loggedDeadFlow[node.id] = true
						SocketConnector._lastDeadFlowLogTime[node.id] = now
						LogConfig.activatePullTraceWindow(node.id)
						LogConfig.logFlow("[DeadFlow] node=" .. tostring(node.id) .. " duration_ms=" .. tostring(math.floor(elapsed * 1000)) .. " upstream=" .. tostring(ni) .. " downstream=" .. tostring(no))
					end
				end
			else
				SocketConnector._missingInputSince[node.id] = nil
				SocketConnector._loggedDeadFlow[node.id] = nil
			end
			if ni > 0 and no == 0 then
				if not SocketConnector._missingOutputSince[node.id] then SocketConnector._missingOutputSince[node.id] = now end
				local elapsed = now - SocketConnector._missingOutputSince[node.id]
				if elapsed >= MISSING_LINK_WARN_DELAY and not (SocketConnector._loggedMissingOutput and SocketConnector._loggedMissingOutput[node.id]) then
					if not SocketConnector._loggedMissingOutput then SocketConnector._loggedMissingOutput = {} end
					SocketConnector._loggedMissingOutput[node.id] = true
					LogConfig.logFlow("[FlowGap] node=" .. tostring(node.id) .. " missing_downstream cause=" .. LogConfig.buildFlowSnapshot(node))
					LogConfig.logFlow("[FlowGap] Conveyor has no output – connect Storage/Machine/Conveyor to this node so items can drain; upstream conveyors will stay full until then.")
				end
				if elapsed >= DEAD_FLOW_DELAY then
					local lastLog = SocketConnector._lastDeadFlowLogTime[node.id] or 0
					if now - lastLog >= DEAD_FLOW_LOG_COOLDOWN then
						SocketConnector._loggedDeadFlow[node.id] = true
						SocketConnector._lastDeadFlowLogTime[node.id] = now
						LogConfig.activatePullTraceWindow(node.id)
						LogConfig.logFlow("[DeadFlow] node=" .. tostring(node.id) .. " duration_ms=" .. tostring(math.floor(elapsed * 1000)) .. " upstream=" .. tostring(ni) .. " downstream=" .. tostring(no) .. " – connect an output to drain this conveyor; upstream chain will then empty.")
					end
				end
			else
				SocketConnector._missingOutputSince[node.id] = nil
				SocketConnector._loggedDeadFlow[node.id] = nil
			end
		end
	end

	local ok_api, api = pcall(require, script.Parent.FactoryAPI)
	if ok_api and api and type(api.invalidateSnapshotCache) == "function" then
		api.invalidateSnapshotCache()
	end
end

function SocketConnector.update(dt: number)
	SocketConnector._scanAccum = SocketConnector._scanAccum + dt
	if SocketConnector._scanAccum >= SCAN_INTERVAL then
		SocketConnector._scanAccum = 0
		SocketConnector.scanAndConnect()
	end
end

function SocketConnector.unregisterNodeInstance(instance)
	if not instance then return end
	local root = getRoot(instance) or instance
	SocketConnector._instanceToNode[root] = nil
	SocketConnector._instancesRemoving[root] = nil
	emit("NodeUnregistered", { instance = root })
	for out, inp in pairs(SocketConnector._connectedPairs) do
		if getRoot(out) == root or getRoot(inp) == root then
			SocketConnector._connectedPairs[out] = nil
		end
	end
end

return SocketConnector

