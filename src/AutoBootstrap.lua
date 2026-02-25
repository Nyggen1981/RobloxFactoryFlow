--[[
	AutoBootstrap - Zero-setup automation layer. Does NOT modify core Flow, ProcessorNode, or TransportNode logic.
	On start: scan workspace for instances with NodeType → register with NodeFactory → run SocketConnector.scanAndConnect().
]]

local Workspace = game:GetService("Workspace")
local NodeFactory = require(script.Parent.NodeFactory)
local AnchorModel = require(script.Parent.AnchorModel)

local AutoBootstrap = {}

-- Find the actual node instance: the instance itself if it has NodeType,
-- otherwise walk up to the nearest ancestor with NodeType.
-- Falls back to Workspace-level root if no ancestor has NodeType.
local function getNodeInstance(instance)
	-- If the instance itself has NodeType, use it directly
	if (instance:IsA("BasePart") or instance:IsA("Model")) and instance:GetAttribute("NodeType") then
		return instance
	end
	-- Walk up: find nearest ancestor with NodeType (for descendants like Attachments inside a node)
	local current = instance.Parent
	while current and current ~= Workspace do
		if (current:IsA("BasePart") or current:IsA("Model")) and current:GetAttribute("NodeType") then
			return current
		end
		current = current.Parent
	end
	return nil
end

-- Scan workspace descendants; if instance has attribute "NodeType", call NodeFactory.register(instance).
-- Registers unique node instances. Then runs SocketConnector.scanAndConnect().
-- Requires NodeFactory.setFlow() and NodeFactory.setSocketConnector() to be called before run().
function AutoBootstrap.run(socketConnector)
	local seen = {}
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:GetAttribute("NodeType") == nil then continue end
		local nodeInst = getNodeInstance(desc)
		if not nodeInst or seen[nodeInst] then continue end
		if not (nodeInst:IsA("BasePart") or nodeInst:IsA("Model")) then continue end
		-- Skip instanser som allerede har fått faste ID-er (registrert i Main før AutoBootstrap).
		local instanceId = nodeInst:GetAttribute("InstanceId")
		if instanceId and type(instanceId) == "string" and (instanceId:match("^DemoNode_") or instanceId:match("^Demo_")) then continue end
		seen[nodeInst] = true
		AnchorModel(nodeInst)
		NodeFactory.register(nodeInst)
	end
	if socketConnector and socketConnector.scanAndConnect then
		socketConnector.scanAndConnect()
	end
end

return AutoBootstrap
