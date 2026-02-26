--[[
	NodeRenderer - Event-driven visual spawning.
	Subscribes to EventHub: nodePlaced → clone prefab, position, anchor, register with SocketConnector.
	                         nodeRemoved → unregister from SocketConnector, destroy instance.
	Pure side-effect: disabling the renderer leaves the logical factory graph intact.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local AnchorModel = require(script.Parent.AnchorModel)

local NodeRenderer = {}
NodeRenderer._active = true
NodeRenderer._nodeInstances = {} -- [nodeId] = instance
NodeRenderer._socketConnector = nil
NodeRenderer._flow = nil
NodeRenderer._eventHub = nil
NodeRenderer._onMachineCreated = nil -- callback for ProximityPrompt setup

local function findPrefabTemplate(prefabName)
	local prefabs = ReplicatedStorage:FindFirstChild("Prefabs")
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

function NodeRenderer.init(eventHub, socketConnector, flow, onMachineCreated)
	NodeRenderer._eventHub = eventHub
	NodeRenderer._socketConnector = socketConnector
	NodeRenderer._flow = flow
	NodeRenderer._onMachineCreated = onMachineCreated

	eventHub.subscribe("nodePlaced", function(data)
		if not NodeRenderer._active then return end
		NodeRenderer._createVisual(data)
	end)

	eventHub.subscribe("nodeRemoved", function(data)
		if not NodeRenderer._active then return end
		NodeRenderer._removeVisual(data)
	end)
end

function NodeRenderer._createVisual(data)
	local prefabName = data.prefabName
	local cframe = data.cframe
	local nodeId = data.nodeId or (data.node and data.node.id)
	if not prefabName or not cframe or not nodeId then return end

	local template = findPrefabTemplate(prefabName)
	if not template then return end

	local newInstance = template:Clone()
	newInstance.Name = prefabName
	local resolvedNodeType = data.nodeType or newInstance:GetAttribute("NodeType") or "Machine"
	if resolvedNodeType ~= "Resource" and newInstance:GetAttribute("ResourceType") then
		resolvedNodeType = "Resource"
	end
	newInstance:SetAttribute("NodeType", resolvedNodeType)
	if resolvedNodeType ~= "Resource" then
		if newInstance:GetAttribute("MaxInputs") == nil then newInstance:SetAttribute("MaxInputs", 4) end
		if newInstance:GetAttribute("MaxOutputs") == nil then newInstance:SetAttribute("MaxOutputs", 4) end
	end
	newInstance:SetAttribute("InstanceId", nodeId)
	newInstance:SetAttribute("IsDemoNode", false)
	AnchorModel(newInstance)
	newInstance.Parent = Workspace
	if newInstance:IsA("Model") then
		newInstance:PivotTo(cframe)
	elseif newInstance:IsA("BasePart") then
		newInstance.CFrame = cframe
	end

	NodeRenderer._nodeInstances[nodeId] = newInstance

	local sc = NodeRenderer._socketConnector
	local flow = NodeRenderer._flow
	local node = flow and flow.getNodes and flow.getNodes()[nodeId]

	if sc and node then
		sc.registerNodeInstance(newInstance, node)
		if not sc.isBuilding then
			sc.connectSingle(newInstance)
		end
	end

	if NodeRenderer._onMachineCreated then
		NodeRenderer._onMachineCreated(newInstance)
	end
end

function NodeRenderer._removeVisual(data)
	local nodeId = data.nodeId
	if not nodeId then return end

	local instance = NodeRenderer._nodeInstances[nodeId]
	if not instance then return end

	local sc = NodeRenderer._socketConnector
	if sc and sc.unregisterNodeInstance then
		sc.unregisterNodeInstance(instance)
	end

	if instance.Parent then
		instance:Destroy()
	end
	NodeRenderer._nodeInstances[nodeId] = nil
end

function NodeRenderer.setActive(active)
	NodeRenderer._active = active
end

function NodeRenderer.getInstanceForNode(nodeId)
	return NodeRenderer._nodeInstances[nodeId]
end

return NodeRenderer
