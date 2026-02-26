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

Flow.Debug = false

local eventBus = EventBus.new()

Flow.setEventBus(eventBus)
SocketConnector.setFlow(Flow)
SocketConnector.setEventBus(eventBus)
DebugVisualLayer.init(eventBus, Flow, SocketConnector)

-- FactoryAPI: safe developer interface (non-destructive wrapper)
FactoryAPI.setFlow(Flow)
assert(SocketConnector._flow == FactoryAPI._flow, "Flow instance mismatch: SocketConnector and FactoryAPI must share the same Flow (connections would not appear in worldSnapshot)")
FactoryAPI.setSocketConnector(SocketConnector)
-- NodeRenderer subscribes to EventHub; visual spawning is a side-effect of API events.
-- ensureMachineProximityPrompt callback passed so NodeRenderer can add ProximityPrompts on new machines.
-- (init here so subscriptions are registered before any placement happens)
-- Tøm traceId-referanser i køer hver 10. minutt for å begrense minnebruk
task.spawn(function()
	while true do
		task.wait(600)
		pcall(function()
			Flow.clearTraceIdReferences()
		end)
	end
end)
local NodeRenderer = require(script.Parent.NodeRenderer)
-- placeNode/removeNode handlers are set after helper functions are defined (see below)
-- Forward engine events to EventHub (passive; after logic completes)
eventBus:on("ItemTransferred", function(data)
	local fromNode = data.fromNode
	local toNode = data.toNode
	local fromInv = (fromNode and fromNode.getAvailableCount and fromNode:getAvailableCount()) or 0
	local toInv = (toNode and toNode.getAvailableCount and toNode:getAvailableCount()) or 0
	local fromState = (fromNode and fromNode.getState and fromNode:getState()) or "idle"
	local toState = (toNode and toNode.getState and toNode:getState()) or "idle"
	local payload = {
		itemId = data.itemId,
		fromNodeId = fromNode and fromNode.id,
		fromNodeType = fromNode and fromNode.flowType,
		fromInventoryCount = fromInv,
		fromState = fromState,
		toNodeId = toNode and toNode.id,
		toNodeType = toNode and toNode.flowType,
		toInventoryCount = toInv,
		toState = toState,
		time = data.time,
		traceId = data.traceId,
	}
	EventHub.emit("itemMoved", payload)
end)
eventBus:on("ConnectionCreated", function(data)
	FactoryAPI.invalidateSnapshotCache()
	if not data or data.source ~= "connectSingle" then return end
	if not FactoryAPI._collisionCheckEnabled then return end
	local fromId = data.fromNode and data.fromNode.id or "?"
	local toId = data.toNode and data.toNode.id or "?"
	EventHub.emit("autoConnect", { fromNodeId = fromId, toNodeId = toId })
end)
eventBus:on("connectionsUpdated", function()
	local connCount = 0
	for _ in pairs(SocketConnector._connectedPairs or {}) do connCount = connCount + 1 end
	EventHub.emit("connectionsUpdated", { source = "scanAndConnect", count = connCount })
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
FactoryAPI.syncPositionRegistry()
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
	print("[API IN]  debugVisuals | Toggle: " .. tostring(on) .. " | Player: " .. tostring(player.Name))
	Flow.Debug = on
	if on then
		DebugVisualLayer.start(eventBus, Flow, SocketConnector)
	else
		DebugVisualLayer.stop()
	end
	print("[API OUT] debugVisuals | Active: " .. tostring(DebugVisualLayer._active))
end)

-- RemoteEvent: Verbose event filter toggle (F5)
local verboseToggleRE = Instance.new("RemoteEvent")
verboseToggleRE.Name = "ToggleVerboseEvents"
verboseToggleRE.Parent = ReplicatedStorage
verboseToggleRE.OnServerEvent:Connect(function(player, active)
	EventHub.setVerbose(active == true)
end)

-- RequestSnapBuild: client fires (prefabName, targetOutputSocket) to place aligned to a socket.
local requestSnapBuild = ReplicatedStorage:FindFirstChild("RequestSnapBuild")
if not requestSnapBuild or not requestSnapBuild:IsA("RemoteEvent") then
	requestSnapBuild = Instance.new("RemoteEvent")
	requestSnapBuild.Name = "RequestSnapBuild"
	requestSnapBuild.Parent = ReplicatedStorage
end
requestSnapBuild.OnServerEvent:Connect(function(player, prefabName, targetOutSocket)
	if not targetOutSocket or not targetOutSocket:IsA("Attachment") then return end
	if not prefabName or type(prefabName) ~= "string" then return end
	local cf = computeAlignedCFrame(prefabName, targetOutSocket)
	if not cf then
		-- (CFrame computation failure logged via API trace)
		return
	end
	local r = FactoryAPI.spawnNode(player, { type = prefabName, position = cf })
	if not r.success then
		-- (failure logged via API trace)
	end
end)

-- Runtime recipe selection: ProximityPrompt on machines opens recipe GUI.
local lastMachineForPlayer = {}
local openMachineRecipeGUI = ReplicatedStorage:FindFirstChild("OpenMachineRecipeGUI")
if not openMachineRecipeGUI or not openMachineRecipeGUI:IsA("RemoteEvent") then
	openMachineRecipeGUI = Instance.new("RemoteEvent")
	openMachineRecipeGUI.Name = "OpenMachineRecipeGUI"
	openMachineRecipeGUI.Parent = ReplicatedStorage
end
local function ensureMachineProximityPrompt(machineInstance)
	if not machineInstance or machineInstance:GetAttribute("NodeType") ~= "Machine" then return end
	if machineInstance:GetAttribute("ResourceType") then return end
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

-- BuildMode: place selected prefab at client ghost pivot.
local function findPrefabTemplate(prefabs, prefabName)
	if not prefabs or not prefabName then return nil end
	local t = prefabs:FindFirstChild(prefabName)
	if t and (t:IsA("Model") or t:IsA("BasePart")) then return t end
	for _, child in ipairs(prefabs:GetChildren()) do
		if child:IsA("Folder") then
			t = child:FindFirstChild(prefabName)
			if t and (t:IsA("Model") or t:IsA("BasePart")) then return t end
		end
	end
	return nil
end

-- Read NodeType and relevant attributes from a prefab template without cloning.
local function readPrefabConfig(prefabName)
	local prefabs = ReplicatedStorage:FindFirstChild("Prefabs")
	if not prefabs then return nil end
	local template = findPrefabTemplate(prefabs, prefabName)
	if not template then return nil end
	local nodeType = template:GetAttribute("NodeType") or "Machine"
	if nodeType ~= "Resource" and template:GetAttribute("ResourceType") then
		nodeType = "Resource"
	end
	return {
		nodeType = nodeType,
		inventorySize = template:GetAttribute("InventorySize"),
		throughput = template:GetAttribute("Throughput"),
		travelTime = template:GetAttribute("TravelTime"),
		pullRate = template:GetAttribute("PullRate"),
		resourceType = template:GetAttribute("ResourceType"),
	}
end

local GRID_SIZE = 1
local function snapToGrid(v)
	return math.floor(v / GRID_SIZE + 0.5) * GRID_SIZE
end

-- Compute aligned CFrame for a prefab that should snap to a target output socket.
local function computeAlignedCFrame(prefabName, targetOutSocket)
	if not targetOutSocket or not targetOutSocket:IsA("Attachment") then return nil end
	local prefabs = ReplicatedStorage:FindFirstChild("Prefabs")
	if not prefabs then return nil end
	local template = findPrefabTemplate(prefabs, prefabName)
	if not template then return nil end
	local tempInstance = template:Clone()
	tempInstance.Parent = Workspace
	local inSocket = SocketConnector.findFirstInputSocket(tempInstance)
	local cf
	if inSocket then
		SocketConnector.alignModelToSocket(inSocket, targetOutSocket)
		cf = tempInstance:IsA("Model") and tempInstance:GetPivot() or tempInstance.CFrame
	else
		cf = CFrame.new(targetOutSocket.WorldPosition)
	end
	tempInstance:Destroy()
	return cf
end

-- Runtime splitter filter selection: ProximityPrompt on splitters opens filter GUI.
local lastSplitterForPlayer = {}
local openSplitterFilterGUI = ReplicatedStorage:FindFirstChild("OpenSplitterFilterGUI")
if not openSplitterFilterGUI or not openSplitterFilterGUI:IsA("RemoteEvent") then
	openSplitterFilterGUI = Instance.new("RemoteEvent")
	openSplitterFilterGUI.Name = "OpenSplitterFilterGUI"
	openSplitterFilterGUI.Parent = ReplicatedStorage
end
local function ensureSplitterProximityPrompt(splitterInstance)
	if not splitterInstance or splitterInstance:GetAttribute("NodeType") ~= "Splitter" then return end
	local prompt = splitterInstance:FindFirstChildOfClass("ProximityPrompt")
	if not prompt then
		prompt = Instance.new("ProximityPrompt")
		prompt.Name = "ConfigureOutputs"
		prompt.ActionText = "Configure Outputs"
		prompt.ObjectText = splitterInstance.Name or "Splitter"
		prompt.MaxActivationDistance = 8
		prompt.Parent = splitterInstance
	end
	if prompt:GetAttribute("_handlerConnected") then return end
	prompt:SetAttribute("_handlerConnected", true)
	prompt.Triggered:Connect(function(player)
		lastSplitterForPlayer[player] = splitterInstance
		openSplitterFilterGUI:FireClient(player)
	end)
end

-- Initialize NodeRenderer (must happen after prompt helpers are defined)
local function onNodeCreated(instance)
	local nodeType = instance:GetAttribute("NodeType")
	if nodeType == "Machine" and not instance:GetAttribute("ResourceType") then
		ensureMachineProximityPrompt(instance)
	elseif nodeType == "Splitter" then
		ensureSplitterProximityPrompt(instance)
	end
end
NodeRenderer.init(EventHub, SocketConnector, Flow, onNodeCreated)

-- FactoryAPI placeNode handler: purely logical node creation.
-- Visual spawning is handled by NodeRenderer via the nodePlaced event.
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
	local nodeId = positionBasedNodeId(cf, Flow)
	if not nodeId then nodeId = "Node_" .. math.floor(cf.Position.X) .. "_" .. math.floor(cf.Position.Y) .. "_" .. math.floor(cf.Position.Z) end

	local prefabConfig = readPrefabConfig(prefabName)
	if not prefabConfig then return nil end
	prefabConfig.id = nodeId
	prefabConfig.name = prefabName

	local node = NodeFactory.createFromConfig(prefabConfig, Flow)
	if not node then return nil end
	Flow.registerNode(node)

	if config.ownerId ~= nil then
		node.ownerId = config.ownerId
	end

	if not config._skipPersistence then
		PlacementPersistenceService:AddPlacement(nodeId, prefabName, cf)
	end

	local publicNode = NodeAdapter.toPublic(node)
	EventHub.emit("nodePlaced", {
		node = publicNode,
		nodeId = nodeId,
		prefabName = prefabName,
		cframe = cf,
		nodeType = prefabConfig.nodeType,
	})

	return nodeId
end)
-- removeNode handler: purely logical. NodeRenderer handles visual cleanup via nodeRemoved event.
FactoryAPI.setRemoveNodeHandler(function(nodeId)
	if not nodeId or type(nodeId) ~= "string" then return end
	local node = Flow.getNodes()[nodeId]
	if not node then return end
	Flow.unregisterNode(node)
	PlacementPersistenceService:RemovePlacement(nodeId)
	EventHub.emit("nodeRemoved", { nodeId = nodeId })
end)

-- RequestBuild: client sends (prefabName, pivotCFrame) → FactoryAPI.spawnNode.
local requestBuild = ReplicatedStorage:FindFirstChild("RequestBuild")
if not requestBuild or not requestBuild:IsA("RemoteEvent") then
	requestBuild = Instance.new("RemoteEvent")
	requestBuild.Name = "RequestBuild"
	requestBuild.Parent = ReplicatedStorage
end
requestBuild.OnServerEvent:Connect(function(player, prefabNameOrCFrame, pivotCFrame)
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
	FactoryAPI.spawnNode(player, { type = prefabName, position = pivot })
end)

-- Restore build-mode placements via FactoryAPI (logical + visual via NodeRenderer).
local function restorePlacements()
	local list = getDemoFactoryNodeInstances()
	for _, inst in ipairs(list) do
		AnchorModel(inst)
	end
	local placementList = PlacementPersistenceService:GetPlacements()
	local needsSave = false
	for i, entry in ipairs(placementList or {}) do
		local prefabName = entry.prefabName
		local c = entry.c
		if prefabName and type(c) == "table" and #c >= 12 then
			local cf = CFrame.new(c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12])
			local nodeId = FactoryAPI.placeNode({ type = prefabName, position = cf, _skipPersistence = true })
			if nodeId and nodeId ~= entry.instanceId then
				PlacementPersistenceService:UpdateEntry(i, { instanceId = nodeId })
				needsSave = true
			end
		end
	end
	if needsSave then
		PlacementPersistenceService:SaveNow()
	end
end

-- a) ALLTID bygg fabrikk først: restorePlacements() med faste ID-er. b) Deretter sjekk lagring (HardcodedSave, LastSession). c) Hvis lagring: loadSnapshot. Hvis ingen lagring: fabrikken står i fysisk grunnform uten automatiske oppskrifter.
task.defer(function()
	task.wait(0.5)
	restorePlacements()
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
		return false
	end

	-- 1. HardcodedSave
	local loaded = false
	if HardcodedSave and #HardcodedSave > 0 then
		loaded = tryLoadSnapshot(HardcodedSave, "HardcodedSave")
	end

	-- 2. ServerStorage._STUDIO_PERSISTENT_DATA.LastSession.Value (opprettes ved oppstart hvis mangler)
	if not loaded then
		local persistentFolder = ServerStorage:FindFirstChild("_STUDIO_PERSISTENT_DATA")
		if persistentFolder and persistentFolder:FindFirstChild("LastSession") then
			local json = (persistentFolder.LastSession and persistentFolder.LastSession.Value) and tostring(persistentFolder.LastSession.Value) or ""
			if json ~= "" then
				loaded = tryLoadSnapshot(json, "_STUDIO_PERSISTENT_DATA")
			end
		end
	end

	-- Startup complete: re-sync registry from actual state, then enable collision checking.
	FactoryAPI.syncPositionRegistry()
	FactoryAPI.enableCollisionCheck()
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
	recipeId = type(recipeId) == "string" and recipeId or nil
	if not recipeId or recipeId == "" then return end
	-- Compatibility check: only allow recipes compatible with this machine
	if recipeId ~= "NONE" then
		local compatible = RecipeDatabaseService.GetCompatibleRecipes(machine)
		local found = false
		for _, r in ipairs(compatible) do
			if r.id == recipeId then found = true break end
		end
		if not found then return end
	end
	local r = FactoryAPI.setRecipe(player, node.id, recipeId)
	if r.success then
		machine:SetAttribute("CurrentRecipe", recipeId == "NONE" and "" or recipeId)
	else
		-- (failure logged via API trace)
	end
end)

-- Splitter filter configuration: GetSplitterOutputInfo + SetSplitterFilters
local SLOT_NAMES = { "R", "F", "L" }
local SLOT_DISPLAY = { R = "Right", F = "Forward", L = "Left" }
local SLOT_INDEX_MAP = { R = 1, F = 2, L = 3 }

local getSplitterOutputInfoRF = ReplicatedStorage:FindFirstChild("GetSplitterOutputInfo")
if not getSplitterOutputInfoRF or not getSplitterOutputInfoRF:IsA("RemoteFunction") then
	getSplitterOutputInfoRF = Instance.new("RemoteFunction")
	getSplitterOutputInfoRF.Name = "GetSplitterOutputInfo"
	getSplitterOutputInfoRF.Parent = ReplicatedStorage
end

local function findOutputForSlot(node, slotIndex)
	if not node or not node._outputs then return nil end
	for _, out in ipairs(node._outputs) do
		if out and out.filterSlot == slotIndex and out.node then
			return out.node
		end
	end
	return nil
end

getSplitterOutputInfoRF.OnServerInvoke = function(player)
	local splitter = lastSplitterForPlayer[player]
	if not splitter or not splitter.Parent then return {} end
	local node = SocketConnector.getNodeForInstance(splitter)
	if not node then return {} end

	local outputs = {}
	for _, slotName in ipairs(SLOT_NAMES) do
		local idx = SLOT_INDEX_MAP[slotName]
		local outNode = findOutputForSlot(node, idx)
		local currentFilter = nil
		if outNode and node._outputFilters and node._outputFilters[outNode] then
			currentFilter = node._outputFilters[outNode]
		elseif node._defaultFilters and node._defaultFilters[idx] then
			currentFilter = node._defaultFilters[idx]
		end
		table.insert(outputs, {
			slotIndex = idx,
			slotName = slotName,
			displayName = SLOT_DISPLAY[slotName],
			currentFilter = currentFilter,
			connectedNodeId = outNode and outNode.id or nil,
		})
	end

	local allItems = RecipeDatabaseService.getAllItems()
	local items = {}
	for _, item in ipairs(allItems or {}) do
		if item and item.id then
			table.insert(items, { id = item.id, name = item.name or item.id })
		end
	end

	return { outputs = outputs, items = items }
end

local setSplitterFiltersRE = ReplicatedStorage:FindFirstChild("SetSplitterFilters")
if not setSplitterFiltersRE or not setSplitterFiltersRE:IsA("RemoteEvent") then
	setSplitterFiltersRE = Instance.new("RemoteEvent")
	setSplitterFiltersRE.Name = "SetSplitterFilters"
	setSplitterFiltersRE.Parent = ReplicatedStorage
end
setSplitterFiltersRE.OnServerEvent:Connect(function(player, filterTable)
	if type(filterTable) ~= "table" then return end
	local splitter = lastSplitterForPlayer[player]
	if not splitter or not splitter.Parent then return end
	local node = SocketConnector.getNodeForInstance(splitter)
	if not node or not node.setFilter then return end

	for _, slotName in ipairs(SLOT_NAMES) do
		local value = filterTable[slotName]
		if value ~= nil and type(value) ~= "string" then continue end
		local idx = SLOT_INDEX_MAP[slotName]
		local outNode = findOutputForSlot(node, idx)
		if outNode then
			node:setFilter(outNode, value)
		end
		node._defaultFilters = node._defaultFilters or {}
		node._defaultFilters[idx] = value
		splitter:SetAttribute("Filter" .. slotName, (value and value ~= "") and value or "")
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
		local r = FactoryAPI.removeNode(player, node.id)
		if not r.success then
			-- (failure logged via API trace)
		end
	else
		PlacementPersistenceService:RemovePlacement(instanceId)
		target:Destroy()
	end
end)

-- Add ProximityPrompts to existing machines and splitters (after bootstrap)
for _, pair in ipairs(SocketConnector.getRegisteredPairs()) do
	local instance = pair.instance
	if instance and instance.GetAttribute then
		onNodeCreated(instance)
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
	-- RuntimeSummary and InventoryAnomaly disabled (API trace only)

	eventBus:emit("NodeStateChanged", { nodes = Flow.getNodes() })

	local snapshotContext = {
		getPosition = function(n) return SocketConnector.getPositionForNode(n) end,
		getRotationYaw = function(n) return SocketConnector.getRotationYawForNode(n) end,
	}

	-- nodeStateChanged: full public snapshot per changed node
	do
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
				-- First tick: populate cache only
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

	-- inventoryChanged: full public node snapshot when inventory count changes
	do
		for id, node in pairs(Flow.getNodes()) do
			local cur = (node.getAvailableCount and node:getAvailableCount()) or 0
			local prev = _lastInventoryByNode[id]
			if prev ~= nil and cur ~= prev then
				local p = NodeAdapter.toPublic(node, snapshotContext)
				EventHub.emit("inventoryChanged", p or { nodeId = id, inventoryCount = cur })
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
