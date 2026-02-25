--[[
	Main.server.lua - Factory Flow Engine.
	Attribute-driven: Part/Model with NodeType (Machine, Conveyor, Splitter) is auto-discovered.
	No hardcoded part names. Set NodeType + optional MachineId, Throughput, InventorySize, RecipeId.
	Attachments (InputSocket / OutputSocket) define physical connections.
]]

-- Lim inn streng fra Output (mellom COPY_THIS_START og COPY_THIS_END, uten prefiks/suffiks) for testing uten DataStore/ServerStorage.
local HardcodedSave = ""

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local DataStoreService = game:GetService("DataStoreService")
local Workspace = game:GetService("Workspace")
local HttpService = game:GetService("HttpService")

local STUDIO_BACKUP_DATASTORE = "StudioBackup"
local STUDIO_BACKUP_KEY = "LastSession"

-- Sørg for at _STUDIO_PERSISTENT_DATA og LastSession finnes ved oppstart; fyll fra DataStore hvis mappen er tom.
do
	local persistentFolder = ServerStorage:FindFirstChild("_STUDIO_PERSISTENT_DATA")
	if not persistentFolder then
		persistentFolder = Instance.new("Folder")
		persistentFolder.Name = "_STUDIO_PERSISTENT_DATA"
		persistentFolder.Parent = ServerStorage
	end
	if not persistentFolder:FindFirstChild("LastSession") then
		local lastSession = Instance.new("StringValue")
		lastSession.Name = "LastSession"
		lastSession.Parent = persistentFolder
	end
	local ls = persistentFolder:FindFirstChild("LastSession")
	local currentVal = (ls and ls:IsA("StringValue")) and ls.Value or ""
	-- Tøm LastSession KUN hvis vi finner faktiske gamle UUID-er i nodeId-felt (bindestreker i nodeId). Ikke tøm pga. manglende recipe eller andre endringer.
	local function hasUuidNodeIds(jsonStr)
		if not jsonStr or type(jsonStr) ~= "string" or #jsonStr == 0 then return false end
		local ok, data = pcall(function()
			return game:GetService("HttpService"):JSONDecode(jsonStr)
		end)
		if not ok or type(data) ~= "table" or type(data.nodes) ~= "table" then return false end
		for _, node in ipairs(data.nodes) do
			local nid = type(node) == "table" and node.nodeId
			if type(nid) == "string" and nid:find("%-") then return true end
		end
		return false
	end
	if currentVal and #tostring(currentVal) > 0 and hasUuidNodeIds(currentVal) then
		if ls then ls.Value = "" end
	end
	if not currentVal or #tostring(currentVal) == 0 then
		local ok, backupJson = pcall(function()
			local ds = DataStoreService:GetDataStore(STUDIO_BACKUP_DATASTORE)
			return ds:GetAsync(STUDIO_BACKUP_KEY)
		end)
		if ok and backupJson and type(backupJson) == "string" and #backupJson > 0 and ls then
			if not hasUuidNodeIds(backupJson) then
				ls.Value = backupJson
			end
		end
	end
end

local Flow = require(script.Parent.Flow)
local EventBus = require(script.Parent.EventBus)
local SocketConnector = require(script.Parent.SocketConnector)
local DebugVisualLayer = require(script.Parent.DebugVisualLayer)
local NodeFactory = require(script.Parent.NodeFactory)
local AutoBootstrap = require(script.Parent.AutoBootstrap)
local RecipeDefinitions = require(script.Parent.RecipeDefinitions)
local FactoryDatabaseService = require(script.Parent.FactoryDatabaseService)
local EventHub = require(script.Parent.EventHub)
local NodeAdapter = require(script.Parent.NodeAdapter)
local FactoryAPI = require(script.Parent.FactoryAPI)
FactoryDatabaseService:LoadAsync()
local RecipeDatabaseService = require(script.Parent.RecipeDatabaseService)
local MachineStateService = require(script.Parent.MachineStateService)
local PlacementPersistenceService = require(script.Parent.PlacementPersistenceService)
local AnchorModel = require(script.Parent.AnchorModel)
local LogConfig = require(script.Parent.LogConfig)
require(script.Parent.FactoryEditorServer)

-- Register recipes from runtime DB (FactoryDatabaseService) so NodeFactory/ProcessorNode getRecipe() works
for _, recipe in ipairs(RecipeDatabaseService.getAllRecipes()) do
	if recipe and recipe.id then
		RecipeDefinitions.define(recipe)
	end
end

Flow.Debug = true

local eventBus = EventBus.new()

Flow.setEventBus(eventBus)
SocketConnector.setFlow(Flow)
SocketConnector.setEventBus(eventBus)
DebugVisualLayer.start(eventBus, Flow, SocketConnector)

-- FactoryAPI: safe developer interface (non-destructive wrapper)
FactoryAPI.setFlow(Flow)
assert(SocketConnector._flow == FactoryAPI._flow, "Flow instance mismatch: SocketConnector and FactoryAPI must share the same Flow (connections would not appear in worldSnapshot)")
FactoryAPI.setSocketConnector(SocketConnector)
-- Tøm traceId-referanser i køer hver 10. minutt for å begrense minnebruk
task.spawn(function()
	while true do
		task.wait(600)
		pcall(function()
			Flow.clearTraceIdReferences()
		end)
	end
end)
-- placeNode/removeNode handlers set after spawnPlacement is defined (see below)
-- Forward engine events to EventHub (passive; after logic completes)
eventBus:on("ItemTransferred", function(data)
	local payload = {
		fromNodeId = data.fromNode and data.fromNode.id,
		fromNodeType = data.fromNode and data.fromNode.flowType,
		toNodeId = data.toNode and data.toNode.id,
		toNodeType = data.toNode and data.toNode.flowType,
		itemId = data.itemId,
		time = data.time,
		traceId = data.traceId,
	}
	EventHub.emit("itemMoved", payload)
end)
eventBus:on("ConnectionCreated", function(data)
	local payload = {
		fromNodeId = data.fromNode and data.fromNode.id,
		fromNodeType = data.fromNode and data.fromNode.flowType,
		toNodeId = data.toNode and data.toNode.id,
		toNodeType = data.toNode and data.toNode.flowType,
	}
	EventHub.emit("flowConnected", payload)
	EventHub.emit("connectionAdded", payload)
	FactoryAPI.invalidateSnapshotCache()
end)
eventBus:on("connectionsUpdated", function()
	-- Event ordering: connectionsUpdated after all nodePlaced for this build; simulation can run.
	EventHub.emit("connectionsUpdated", {})
end)
-- nodeCreated: once per node when fully registered; world visualization data only (no per-frame updates)
eventBus:on("NodeRegistered", function(data)
	local node = data and data.node
	local instance = data and data.instance
	if not node or not instance then return end
	local part = (instance:IsA("Model") and instance.PrimaryPart) or (instance:IsA("BasePart") and instance) or instance.PrimaryPart or instance:FindFirstChildWhichIsA("BasePart")
	local position = { x = 0, y = 0, z = 0 }
	local orientation = { x = 0, y = 0, z = 0 }
	if part then
		position = { x = part.Position.X, y = part.Position.Y, z = part.Position.Z }
		orientation = { x = part.Orientation.X, y = part.Orientation.Y, z = part.Orientation.Z }
	end
	local public = NodeAdapter.toPublic(node)
	local attributes = (public and public.attributes and table.clone(public.attributes)) or {}
	EventHub.emit("nodeCreated", {
		nodeId = node.id,
		nodeType = node.flowType or node.nodeType or "Unknown",
		position = position,
		orientation = orientation,
		attributes = attributes,
	})
end)

-- Hjelpefunksjon: finn alle unike node-instanser (Model/BasePart med NodeType) i en mappe, sortert stabilt.
local function getNodeInstance(instance)
	if (instance:IsA("BasePart") or instance:IsA("Model")) and instance:GetAttribute("NodeType") then
		return instance
	end
	local current = instance.Parent
	while current and current ~= Workspace do
		if (current:IsA("BasePart") or current:IsA("Model")) and current:GetAttribute("NodeType") then
			return current
		end
		current = current.Parent
	end
	return nil
end

local function getDemoFactoryNodeInstances()
	local folder = Workspace:FindFirstChild("DemoFactory") or Workspace
	local seen = {}
	local list = {}
	for _, desc in ipairs(folder:GetDescendants()) do
		if desc:GetAttribute("NodeType") == nil then continue end
		local nodeInst = getNodeInstance(desc)
		if not nodeInst or seen[nodeInst] then continue end
		if not (nodeInst:IsA("BasePart") or nodeInst:IsA("Model")) then continue end
		seen[nodeInst] = true
		table.insert(list, nodeInst)
	end
	-- Stabil sortering: etter posisjon (X, Y, Z) så navn
	table.sort(list, function(a, b)
		local pa = (a:IsA("Model") and a.PrimaryPart) and a.PrimaryPart.Position or (a:IsA("BasePart") and a.Position) or Vector3.zero
		local pb = (b:IsA("Model") and b.PrimaryPart) and b.PrimaryPart.Position or (b:IsA("BasePart") and b.Position) or Vector3.zero
		if math.abs(pa.X - pb.X) > 0.01 then return pa.X < pb.X end
		if math.abs(pa.Y - pb.Y) > 0.01 then return pa.Y < pb.Y end
		if math.abs(pa.Z - pb.Z) > 0.01 then return pa.Z < pb.Z end
		return (a.Name or "") < (b.Name or "")
	end)
	return list
end

-- Generer deterministisk nodeId fra posisjon (samme sted = samme ID etter restart). Unik ved kollisjon ved å legge til _2, _3, ...
-- prefix: "Demo" for workspace-noder, "Node" for runtime-plasserte noder.
local function positionBasedNodeId(position, flow, prefix)
	prefix = prefix or "Node"
	if not position then return nil end
	local pos = typeof(position) == "Vector3" and position or (position.Position and position.Position or Vector3.new(0, 0, 0))
	local x, y, z = math.floor(pos.X), math.floor(pos.Y), math.floor(pos.Z)
	local baseId = prefix .. "_" .. tostring(x) .. "_" .. tostring(y) .. "_" .. tostring(z)
	local nodes = flow and flow.getNodes and flow.getNodes() or {}
	local candidate = baseId
	local n = 0
	while nodes[candidate] do
		n = n + 1
		candidate = baseId .. "_" .. tostring(n)
	end
	return candidate
end

-- Registrer ALLE noder i Workspace.DemoFactory (eller Workspace) med posisjonsbaserte ID-er (Demo_X_Y_Z) FØR AutoBootstrap.
-- Posisjonsbaserte ID-er er stabile selv om noder legges til/fjernes – ingen sekvensiell nummerering som forskyves.
local function getInstancePosition(inst)
	if inst:IsA("BasePart") then return inst.Position end
	if inst:IsA("Model") then
		if inst.PrimaryPart then return inst.PrimaryPart.Position end
		local ok, pivot = pcall(function() return inst:GetPivot() end)
		if ok and pivot then return pivot.Position end
	end
	return Vector3.zero
end

local function registerDemoFactoryWithFixedIds()
	local list = getDemoFactoryNodeInstances()
	for _, inst in ipairs(list) do
		local pos = getInstancePosition(inst)
		local fixedId = positionBasedNodeId(pos, Flow, "Demo")
		inst:SetAttribute("InstanceId", fixedId)
		inst:SetAttribute("IsDemoNode", true)
		AnchorModel(inst)
		NodeFactory.register(inst)
	end
end

-- Zero-setup: register all NodeType instances in workspace, then connect nearby sockets
NodeFactory.setFlow(Flow)
NodeFactory.setSocketConnector(SocketConnector)
registerDemoFactoryWithFixedIds()
AutoBootstrap.run(SocketConnector)
FactoryAPI.invalidateSnapshotCache()

local function applyPersistedRecipes()
	-- recipe persistence disabled intentionally
	return
end

-- applyPersistedRecipes()
SocketConnector.startAutoDiscovery()

-- RemoteEvent: toggle debug visuals from client (F7)
local toggleDebugRE = ReplicatedStorage:FindFirstChild("ToggleDebugVisuals")
if not toggleDebugRE or not toggleDebugRE:IsA("RemoteEvent") then
	toggleDebugRE = Instance.new("RemoteEvent")
	toggleDebugRE.Name = "ToggleDebugVisuals"
	toggleDebugRE.Parent = ReplicatedStorage
end
toggleDebugRE.OnServerEvent:Connect(function(player, enabled)
	local on = (enabled == true)
	Flow.Debug = on
	if on then
		DebugVisualLayer.start(eventBus, Flow, SocketConnector)
	else
		DebugVisualLayer.stop()
	end
	print("[Main] Debug visuals toggled", on and "ON" or "OFF", "by", player.Name)
end)

-- RemoteEvent for BuildSnapPreview: client fires RequestPlaceNode(socketAttachment)
local requestPlaceNode = ReplicatedStorage:FindFirstChild("RequestPlaceNode")
if not requestPlaceNode or not requestPlaceNode:IsA("RemoteEvent") then
	requestPlaceNode = Instance.new("RemoteEvent")
	requestPlaceNode.Name = "RequestPlaceNode"
	requestPlaceNode.Parent = ReplicatedStorage
end
requestPlaceNode.OnServerEvent:Connect(function(player, prefabName, targetOutSocket)
	if not targetOutSocket or not targetOutSocket:IsA("Attachment") then return end
	if prefabName and type(prefabName) == "string" then
		local pos = targetOutSocket.WorldPosition
		local instanceId = positionBasedNodeId(pos, Flow)
		if not instanceId then instanceId = "Node_" .. math.floor(pos.X) .. "_" .. math.floor(pos.Y) .. "_" .. math.floor(pos.Z) end
		spawnPlacementAlignedToSocket(prefabName, instanceId, targetOutSocket)
	end
end)

-- Runtime recipe selection: must be defined before spawnPlacement (used there).
local lastMachineForPlayer = {}
local openMachineRecipeGUI = ReplicatedStorage:FindFirstChild("OpenMachineRecipeGUI")
if not openMachineRecipeGUI or not openMachineRecipeGUI:IsA("RemoteEvent") then
	openMachineRecipeGUI = Instance.new("RemoteEvent")
	openMachineRecipeGUI.Name = "OpenMachineRecipeGUI"
	openMachineRecipeGUI.Parent = ReplicatedStorage
end
local function ensureMachineProximityPrompt(machineInstance)
	if not machineInstance or machineInstance:GetAttribute("NodeType") ~= "Machine" then return end
	local prompt = machineInstance:FindFirstChildOfClass("ProximityPrompt")
	if not prompt then
		prompt = Instance.new("ProximityPrompt")
		prompt.Name = "SelectRecipe"
		prompt.ActionText = "Select Recipe"
		prompt.ObjectText = machineInstance.Name or "Machine"
		prompt.MaxActivationDistance = 8
		prompt.Parent = machineInstance
	end
	-- Guard: only connect handler once (prevents duplicate FireClient when called multiple times)
	if prompt:GetAttribute("_handlerConnected") then return end
	prompt:SetAttribute("_handlerConnected", true)
	prompt.Triggered:Connect(function(player)
		lastMachineForPlayer[player] = machineInstance
		openMachineRecipeGUI:FireClient(player)
	end)
end

-- BuildMode: place selected prefab at client ghost pivot. Client sends (prefabName, pivotCFrame); backward compat (pivotCFrame only) = UniversalMachine.
local PREFAB_CATEGORIES = { "Machines", "Conveyors", "Routing", "Inventory" }

local function findPrefabTemplate(prefabs, prefabName)
	if not prefabs or not prefabName then return nil end
	local t = prefabs:FindFirstChild(prefabName)
	if t then return t end
	for _, cat in ipairs(PREFAB_CATEGORIES) do
		local folder = prefabs:FindFirstChild(cat)
		if folder then t = folder:FindFirstChild(prefabName); if t then return t end end
	end
	return nil
end

local function spawnPlacement(prefabName, instanceId, cframe)
	local prefabs = ReplicatedStorage:FindFirstChild("Prefabs")
	if not prefabs then return nil end
	local template = findPrefabTemplate(prefabs, prefabName)
	if not template then return nil end
	local newInstance = template:Clone()
	newInstance.Name = prefabName
	if newInstance:GetAttribute("NodeType") == nil then newInstance:SetAttribute("NodeType", "Machine") end
	if newInstance:GetAttribute("MaxInputs") == nil then newInstance:SetAttribute("MaxInputs", 4) end
	if newInstance:GetAttribute("MaxOutputs") == nil then newInstance:SetAttribute("MaxOutputs", 4) end
	newInstance:SetAttribute("InstanceId", instanceId)
	newInstance:SetAttribute("IsDemoNode", false)
	AnchorModel(newInstance)
	newInstance.Parent = Workspace
	if newInstance:IsA("Model") then newInstance:PivotTo(cframe) elseif newInstance:IsA("BasePart") then newInstance.CFrame = cframe end
	local node = NodeFactory.register(newInstance)
	if node then
		if not SocketConnector.isBuilding then
			SocketConnector.connectSingle(newInstance)
		end
		if newInstance:GetAttribute("NodeType") == "Machine" then ensureMachineProximityPrompt(newInstance) end
	end
	return newInstance
end

-- Shared placement pipeline: same path as player build (spawn + persistence). Grid snap/rotation come from caller (client sends CFrame; API uses snapped position).
local GRID_SIZE = 1
local function snapToGrid(v)
	return math.floor(v / GRID_SIZE + 0.5) * GRID_SIZE
end

local function runPlacementPipeline(prefabName, instanceId, cframe)
	local newInstance = spawnPlacement(prefabName, instanceId, cframe)
	if not newInstance then return nil end
	PlacementPersistenceService:AddPlacement(instanceId, prefabName, cframe)
	return newInstance
end

-- Spawn prefab aligned to target output socket (no model forward/yaw; uses attachment WorldCFrame and inSocket.CFrame).
local function spawnPlacementAlignedToSocket(prefabName, instanceId, targetOutSocket)
	if not targetOutSocket or not targetOutSocket:IsA("Attachment") then return nil end
	local prefabs = ReplicatedStorage:FindFirstChild("Prefabs")
	if not prefabs then return nil end
	local template = findPrefabTemplate(prefabs, prefabName)
	if not template then return nil end
	local newInstance = template:Clone()
	newInstance.Name = prefabName
	if newInstance:GetAttribute("NodeType") == nil then newInstance:SetAttribute("NodeType", "Machine") end
	if newInstance:GetAttribute("MaxInputs") == nil then newInstance:SetAttribute("MaxInputs", 4) end
	if newInstance:GetAttribute("MaxOutputs") == nil then newInstance:SetAttribute("MaxOutputs", 4) end
	newInstance:SetAttribute("InstanceId", instanceId)
	newInstance:SetAttribute("IsDemoNode", false)
	AnchorModel(newInstance)
	newInstance.Parent = Workspace
	local inSocket = SocketConnector.findFirstInputSocket(newInstance)
	if inSocket then
		SocketConnector.alignModelToSocket(inSocket, targetOutSocket)
	else
		newInstance:PivotTo(CFrame.new(targetOutSocket.WorldPosition))
	end
	local node = NodeFactory.register(newInstance)
	if node then
		if not SocketConnector.isBuilding then
			SocketConnector.connectSingle(newInstance)
		end
		if newInstance:GetAttribute("NodeType") == "Machine" then ensureMachineProximityPrompt(newInstance) end
	end
	local cf = newInstance:IsA("Model") and newInstance:GetPivot() or newInstance.CFrame
	if cf then PlacementPersistenceService:AddPlacement(instanceId, prefabName, cf) end
	return newInstance
end

-- FactoryAPI placeNode: handler receives config (type, position, orientation?, ownerId?). ALLE nye maskiner i runtime får Node_X_Y_Z som ID (aldri GenerateGUID).
FactoryAPI.setPlaceNodeHandler(function(config)
	if not config or not config.type then return nil end
	local prefabName = config.type
	local position = config.position
	if not position then return nil end
	local cf
	if typeof(position) == "CFrame" then
		cf = position
	else
		local pos = typeof(position) == "Vector3" and position or Vector3.new(0, 0, 0)
		local snapX, snapY, snapZ = snapToGrid(pos.X), snapToGrid(pos.Y), snapToGrid(pos.Z)
		cf = type(config.orientation) == "number" and (CFrame.new(snapX, snapY, snapZ) * CFrame.Angles(0, config.orientation, 0)) or CFrame.new(snapX, snapY, snapZ)
	end
	local instanceId = positionBasedNodeId(cf, Flow)
	if not instanceId then instanceId = "Node_" .. math.floor(cf.Position.X) .. "_" .. math.floor(cf.Position.Y) .. "_" .. math.floor(cf.Position.Z) end
	local newInstance = runPlacementPipeline(prefabName, instanceId, cf)
	if not newInstance then return nil end
	local node = SocketConnector.getNodeForInstance(newInstance)
	if node then
		if config.ownerId ~= nil then
			node.ownerId = config.ownerId
		end
		local snapshotContext = {
			getPosition = function(n) return SocketConnector.getPositionForNode(n) end,
			getRotationYaw = function(n) return SocketConnector.getRotationYawForNode(n) end,
		}
		local publicNode = NodeAdapter.toPublic(node, snapshotContext)
		if publicNode then
			EventHub.emit("nodePlaced", { node = publicNode })
		end
		return node.id
	end
	return nil
end)
FactoryAPI.setRemoveNodeHandler(function(nodeId)
	if not nodeId or type(nodeId) ~= "string" then return end
	local node = Flow.getNodes()[nodeId]
	if not node then return end
	local instance = nil
	for _, p in ipairs(SocketConnector.getRegisteredPairs()) do
		if p.node == node then instance = p.instance break end
	end
	if not instance or not instance.Parent then return end
	Flow.unregisterNode(node)
	SocketConnector.unregisterNodeInstance(instance)
	local instanceId = instance:GetAttribute("InstanceId")
	if instanceId then PlacementPersistenceService:RemovePlacement(instanceId) end
	EventHub.emit("nodeRemoved", { nodeId = nodeId })
	instance:Destroy()
end)

local placeMachineAt = ReplicatedStorage:FindFirstChild("PlaceMachineAt")
if not placeMachineAt or not placeMachineAt:IsA("RemoteEvent") then
	placeMachineAt = Instance.new("RemoteEvent")
	placeMachineAt.Name = "PlaceMachineAt"
	placeMachineAt.Parent = ReplicatedStorage
end

-- Runtime-plassering: ALLE nye maskiner får Node_X_Y_Z som ID (aldri GenerateGUID).
placeMachineAt.OnServerEvent:Connect(function(player, prefabNameOrCFrame, pivotCFrame)
	local prefabName
	local pivot
	if typeof(prefabNameOrCFrame) == "CFrame" then
		prefabName = "UniversalMachine"
		pivot = prefabNameOrCFrame
	else
		prefabName = type(prefabNameOrCFrame) == "string" and prefabNameOrCFrame or "UniversalMachine"
		pivot = pivotCFrame
	end
	if not pivot or typeof(pivot) ~= "CFrame" then return end
	local instanceId = positionBasedNodeId(pivot, Flow)
	if not instanceId then instanceId = "Node_" .. math.floor(pivot.Position.X) .. "_" .. math.floor(pivot.Position.Y) .. "_" .. math.floor(pivot.Position.Z) end
	local newInstance = runPlacementPipeline(prefabName, instanceId, pivot)
	if newInstance and player and player.UserId then
		local node = SocketConnector.getNodeForInstance(newInstance)
		if node then
			node.ownerId = player.UserId
		end
	end
end)

-- Restore build-mode placements: (1) Workspace-noder har allerede posisjonsbaserte ID-er fra registerDemoFactory, bare anchoring. (2) Spawn fra PlacementPersistenceService med LAGRET instanceId.
local function restorePlacements()
	local list = getDemoFactoryNodeInstances()
	for _, inst in ipairs(list) do
		AnchorModel(inst)
	end
	local placementList = PlacementPersistenceService:GetPlacements()
	local restored = 0
	for _, entry in ipairs(placementList or {}) do
		local prefabName = entry.prefabName
		local c = entry.c
		if prefabName and type(c) == "table" and #c >= 12 then
			local rawId = (entry.instanceId and type(entry.instanceId) == "string" and #entry.instanceId > 0) and entry.instanceId or nil
			local cf = CFrame.new(c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12])
			local fixedId
			if rawId and #rawId <= 30 and not rawId:find("-") then
				fixedId = rawId
			else
				fixedId = positionBasedNodeId(cf.Position, Flow)
			end
			if spawnPlacement(prefabName, fixedId, cf) then
				restored = restored + 1
			end
		end
	end
	local nodeCount = 0
	for id, _ in pairs(Flow.getNodes()) do
		nodeCount = nodeCount + 1
		if type(id) == "string" and #id >= 32 and id:find("-") then
			warn("[Main] INVALID: Node has GUID-like id: " .. id:sub(1, 20) .. "... (ID must come from Name/InstanceId only)")
		end
	end
	if restored > 0 or nodeCount > 0 then
		print("[Main] Factory ready: " .. tostring(restored) .. " restored, " .. tostring(nodeCount) .. " nodes")
		for id, node in pairs(Flow.getNodes()) do
			local inv = (node.getAvailableCount and node:getAvailableCount()) or 0
			local inputs = #(node._inputs or {})
			local outputs = #(node._outputs or {})
			LogConfig.logFlow("[RestoreState] node=" .. tostring(id) .. " inventory=" .. tostring(inv) .. " inputs=" .. tostring(inputs) .. " outputs=" .. tostring(outputs))
		end
	end
end

-- a) ALLTID bygg fabrikk først: restorePlacements() med faste ID-er. b) Deretter sjekk lagring (HardcodedSave, LastSession). c) Hvis lagring: loadSnapshot. Hvis ingen lagring: fabrikken står i fysisk grunnform uten automatiske oppskrifter.
task.defer(function()
	task.wait(0.5)
	restorePlacements()
	-- IsDemoNode settes nå eksplisitt: true i registerDemoFactoryWithFixedIds(), false i spawnPlacement().
	-- markAllCurrentNodesAsDemo() er ikke lenger nødvendig.
	FactoryAPI.invalidateSnapshotCache()
	task.wait(2)
	SocketConnector.scanAndConnect()

	local function tryLoadSnapshot(jsonString, sourceName)
		if not jsonString or jsonString == "" or jsonString == "[]" or jsonString == "{}" then return false end
		local ok, data = pcall(function()
			return HttpService:JSONDecode(jsonString)
		end)
		if not ok or not data or type(data) ~= "table" or type(data.nodes) ~= "table" then return false end
		local r = FactoryAPI.loadSnapshot(data)
		if r and r.success then
			_G.HasLoaded = true
			return true
		end
		if r and not r.success then
			warn("[Main] loadSnapshot fra ", sourceName, " feilet: ", r.reason)
		end
		return false
	end

	-- 1. HardcodedSave
	if HardcodedSave and #HardcodedSave > 0 and tryLoadSnapshot(HardcodedSave, "HardcodedSave") then
		return
	end

	-- 2. ServerStorage._STUDIO_PERSISTENT_DATA.LastSession.Value (opprettes ved oppstart hvis mangler)
	local persistentFolder = ServerStorage:FindFirstChild("_STUDIO_PERSISTENT_DATA")
	if persistentFolder and persistentFolder:FindFirstChild("LastSession") then
		local json = (persistentFolder.LastSession and persistentFolder.LastSession.Value) and tostring(persistentFolder.LastSession.Value) or ""
		if json ~= "" then
			-- Gjenoppretter forrige sesjon
			if tryLoadSnapshot(json, "_STUDIO_PERSISTENT_DATA") then
				return
			end
		end
	end

	-- Ingen lagret sesjon: fabrikken står i fysisk grunnform (_G.HasLoaded forblir false), ingen oppskrifter settes automatisk.
	-- Ingen lagret sesjon
end)

-- Runtime recipe selection: machine attributes MaxInputs, MaxOutputs; CurrentRecipe set when player selects.
local getCompatibleRecipesRF = ReplicatedStorage:FindFirstChild("GetCompatibleRecipesForMachine")
if not getCompatibleRecipesRF or not getCompatibleRecipesRF:IsA("RemoteFunction") then
	getCompatibleRecipesRF = Instance.new("RemoteFunction")
	getCompatibleRecipesRF.Name = "GetCompatibleRecipesForMachine"
	getCompatibleRecipesRF.Parent = ReplicatedStorage
end
getCompatibleRecipesRF.OnServerInvoke = function(player)
	local machine = lastMachineForPlayer[player]
	if not machine or not machine.Parent then return {} end
	local list = RecipeDatabaseService.GetCompatibleRecipes(machine)
	-- Return serializable list for client (id, display name); one entry per recipe id
	local seen = {}
	local out = {}
	for _, r in ipairs(list) do
		if r and r.id and not seen[r.id] then
			seen[r.id] = true
			table.insert(out, { id = r.id, name = r.id })
		end
	end
	return out
end

local setMachineRecipeRE = ReplicatedStorage:FindFirstChild("SetMachineRecipe")
if not setMachineRecipeRE or not setMachineRecipeRE:IsA("RemoteEvent") then
	setMachineRecipeRE = Instance.new("RemoteEvent")
	setMachineRecipeRE.Name = "SetMachineRecipe"
	setMachineRecipeRE.Parent = ReplicatedStorage
end
setMachineRecipeRE.OnServerEvent:Connect(function(player, recipeId)
	local machine = lastMachineForPlayer[player]
	if not machine or not machine.Parent then return end
	local node = SocketConnector.getNodeForInstance(machine)
	if not node then return end
	if node.ownerId ~= nil and player.UserId ~= node.ownerId then
		warn("[SECURITY] setRecipe", player.UserId, node.id)
		return
	end
	recipeId = type(recipeId) == "string" and recipeId or nil
	if not recipeId or recipeId == "" then return end

	-- "NONE" = clear recipe (machine becomes idle, accepts nothing)
	if recipeId == "NONE" then
		machine:SetAttribute("CurrentRecipe", "")
		if node.setRecipe then
			node:setRecipe(nil)
		end
		return
	end

	local compatible = RecipeDatabaseService.GetCompatibleRecipes(machine)
	local recipe = nil
	for _, r in ipairs(compatible) do
		if r.id == recipeId then recipe = r break end
	end
	if not recipe then return end
	machine:SetAttribute("CurrentRecipe", recipeId)
	if node.setRecipe then
		node:setRecipe(recipe)
	end
end)

-- Remove placed instance (demolish): client sends instanceId; server finds, unregisters, destroys, removes from persistence.
local removePlacedRE = ReplicatedStorage:FindFirstChild("RemovePlacedInstance")
if not removePlacedRE or not removePlacedRE:IsA("RemoteEvent") then
	removePlacedRE = Instance.new("RemoteEvent")
	removePlacedRE.Name = "RemovePlacedInstance"
	removePlacedRE.Parent = ReplicatedStorage
end
local function findRoot(instance)
	local current = instance
	while current and current ~= Workspace do
		if (current:IsA("BasePart") or current:IsA("Model")) and current.Parent == Workspace then
			return current
		end
		current = current.Parent
	end
	return nil
end
removePlacedRE.OnServerEvent:Connect(function(player, instanceId)
	if not instanceId or type(instanceId) ~= "string" or #instanceId == 0 then return end
	local target = nil
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:GetAttribute("InstanceId") == instanceId then
			target = findRoot(desc)
			break
		end
	end
	if not target or not target.Parent then return end
	local node = SocketConnector.getNodeForInstance(target)
	if node then
		if node.ownerId ~= nil and player.UserId ~= node.ownerId then
			warn("[SECURITY] removePlacedInstance", player.UserId, node.id)
			return
		end
		Flow.unregisterNode(node)
		SocketConnector.unregisterNodeInstance(target)
	end
	PlacementPersistenceService:RemovePlacement(instanceId)
	target:Destroy()
end)

-- Add ProximityPrompts to existing machines (after bootstrap)
for _, pair in ipairs(SocketConnector.getRegisteredPairs()) do
	local instance = pair.instance
	if instance and instance.GetAttribute and instance:GetAttribute("NodeType") == "Machine" then
		ensureMachineProximityPrompt(instance)
	end
end

local lastTick = os.clock()
local _lastInventoryByNode = {}
-- Runtime summary every 2s: blocked set + fallback count (logging only; no logic change).
local _runtimeSummaryAccum = 0
local _inventoryCheckAccum = 0
local _blockedNodeIds = {}
local _fallbackRoutingCountSinceSummary = 0
EventHub.subscribe("nodeBlocked", function(data)
	if data and data.nodeId then _blockedNodeIds[data.nodeId] = true end
end)
EventHub.subscribe("flowResumed", function(data)
	if data and data.nodeId then _blockedNodeIds[data.nodeId] = nil end
end)
EventHub.subscribe("routingDecision", function(data)
	if data and (data.reason or "normal") ~= "normal" then
		_fallbackRoutingCountSinceSummary = _fallbackRoutingCountSinceSummary + 1
	end
end)
-- API layer only: cache previous public state for change detection (not stored on engine nodes)
local _previousNodeStates = {}
local _hasInitializedNodeStateCache = false
RunService.Heartbeat:Connect(function()
	LogConfig.advanceFrame()
	local now = os.clock()
	local dt = now - lastTick
	lastTick = now
	SocketConnector.update(dt)
	Flow.update(dt)
	-- Condensed runtime summary every 2 seconds (flow-level logging).
	_runtimeSummaryAccum = _runtimeSummaryAccum + dt
	if _runtimeSummaryAccum >= 2 then
		_runtimeSummaryAccum = 0
		local nodes = Flow.getNodes()
		local activeCount = 0
		local itemsTotal = 0
		for id, node in pairs(nodes) do
			activeCount = activeCount + 1
			if node and node.getAvailableCount and type(node.getAvailableCount) == "function" then
				itemsTotal = itemsTotal + (node:getAvailableCount() or 0)
			end
		end
		local blockedCount = 0
		for _ in pairs(_blockedNodeIds) do blockedCount = blockedCount + 1 end
		LogConfig.logFlow("[RuntimeSummary] active_nodes = " .. tostring(activeCount) .. " blocked_nodes = " .. tostring(blockedCount) .. " fallback_routing_count = " .. tostring(_fallbackRoutingCountSinceSummary) .. " items_in_system = " .. tostring(itemsTotal))
		_fallbackRoutingCountSinceSummary = 0
	end
	-- Inventory consistency check every 1 second (observational only).
	_inventoryCheckAccum = _inventoryCheckAccum + dt
	if _inventoryCheckAccum >= 1 then
		_inventoryCheckAccum = 0
		for id, node in pairs(Flow.getNodes()) do
			local inv = (node.getAvailableCount and node:getAvailableCount()) or 0
			local outputs = #(node._outputs or {})
			local anomaly = (inv < 0)
				or (node._capacity and type(node._capacity) == "number" and inv > node._capacity)
				or (inv > 0 and outputs == 0)
			if anomaly then
				LogConfig.logFlow("[InventoryAnomaly] node=" .. tostring(id) .. " inventory=" .. tostring(inv) .. " outputs=" .. tostring(outputs))
			end
		end
	end
	eventBus:emit("NodeStateChanged", { nodes = Flow.getNodes() })
	-- API layer: emit nodeStateChanged only when a node's public state actually changed
	do
		local snapshotContext = {
			getPosition = function(n) return SocketConnector.getPositionForNode(n) end,
			getRotationYaw = function(n) return SocketConnector.getRotationYawForNode(n) end,
		}
		local changedNodes = {}
		for id, node in pairs(Flow.getNodes()) do
			local p = NodeAdapter.toPublic(node, snapshotContext)
			if not p then continue end
			local prev = _previousNodeStates[id]
			local stateChanged = (prev == nil)
				or (prev.state ~= p.state)
				or (prev.inventoryCount ~= p.inventoryCount)
				or (prev.inputCount ~= p.inputCount)
				or (prev.outputCount ~= p.outputCount)
			if not _hasInitializedNodeStateCache then
				-- First tick: populate cache only; do not add to changedNodes
			elseif stateChanged then
				changedNodes[id] = p
			end
			_previousNodeStates[id] = {
				state = p.state,
				inventoryCount = p.inventoryCount,
				inputCount = p.inputCount,
				outputCount = p.outputCount,
			}
		end
		if not _hasInitializedNodeStateCache then
			_hasInitializedNodeStateCache = true
		elseif next(changedNodes) then
			EventHub.emit("nodeStateChanged", { nodes = changedNodes })
		end
	end
	-- inventoryChanged: only when count actually changes (existing diff logic)
	do
		for id, node in pairs(Flow.getNodes()) do
			local cur = (node.getAvailableCount and node:getAvailableCount()) or 0
			local prev = _lastInventoryByNode[id]
			if prev ~= nil and cur ~= prev then
				EventHub.emit("inventoryChanged", { nodeId = id, nodeType = node.flowType, inventoryCount = cur })
			end
			_lastInventoryByNode[id] = cur
		end
	end
end)

-- Dev tools: optional test panel + engine inspector (only when Config.DEV_MODE == true)
do
	local Config = require(script.Parent.Config)
	if Config.DEV_MODE then
		require(script.Parent.DevTools.DevRunner).run()
		-- EngineInspector: read-only snapshot via RemoteFunction for client UI (F8)
		local EngineInspector = require(script.Parent.dev.EngineInspector)
		local devFolder = ReplicatedStorage:FindFirstChild("Dev")
		if not devFolder then
			devFolder = Instance.new("Folder")
			devFolder.Name = "Dev"
			devFolder.Parent = ReplicatedStorage
		end
		local getSnapshotRF = devFolder:FindFirstChild("GetEngineInspectorSnapshot")
		if not getSnapshotRF or not getSnapshotRF:IsA("RemoteFunction") then
			getSnapshotRF = Instance.new("RemoteFunction")
			getSnapshotRF.Name = "GetEngineInspectorSnapshot"
			getSnapshotRF.Parent = devFolder
		end
		getSnapshotRF.OnServerInvoke = function()
			return EngineInspector.getSnapshot()
		end
	end
end
