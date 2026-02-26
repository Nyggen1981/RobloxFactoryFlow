--[[
	NodeFactory - Attribute-driven node creation.
	ALIAS_MAP: "Machine"→ProcessorNode, "Conveyor"→TransportNode, "Splitter"/"Merger"→RoutingNode, "Storage"→StorageNode (ProcessorNode+isStorage).
	Eksisterende bygg og lagringsfiler bruker gamle NodeType; Flow.createNode og NodeDefinitions resolver alias.

	Two creation paths:
	  create(instance, flow)       – reads NodeType from instance attributes (demo/bootstrap)
	  createFromConfig(config, flow) – reads from a config table (API-driven placement)
	Both return a bare node object; caller is responsible for registerNode / registerNodeInstance.
]]

local NodeFactory = {}
local RecipeDefinitions = require(script.Parent.RecipeDefinitions)

-- NodeType fra instance → Flow-klasse. Brukes kun for å velge riktig constructor; lagring bruker Flow.createNode alias.
-- Sving/CurvedConveyor = samme som Conveyor (TransportNode) for identisk visuell feedback og simulering.
local ALIAS_MAP = {
	Machine = "ProcessorNode",
	Conveyor = "TransportNode",
	Sving = "TransportNode",
	CurvedConveyor = "TransportNode",
	Splitter = "RoutingNode",
	Merger = "RoutingNode",
	Storage = "StorageNode",
	Sink = "SinkNode",
	Resource = "ResourceNode",
}

local function getAttr(instance, name, default)
	local v = instance:GetAttribute(name)
	if v == nil then return default end
	return v
end

local function getAttrNumber(instance, name, default)
	local v = instance:GetAttribute(name)
	if v == nil then return default end
	local n = tonumber(v)
	return n ~= nil and n or default
end

NodeFactory._flow = nil
NodeFactory._socketConnector = nil

function NodeFactory.setFlow(flow)
	NodeFactory._flow = flow
end

function NodeFactory.setSocketConnector(socketConnector)
	NodeFactory._socketConnector = socketConnector
end

-- Register instance with Flow and SocketConnector. Node ID comes ONLY from instance: InstanceId attribute or Name (Explorer). Never GenerateGUID.
function NodeFactory.register(instance)
	local flow = NodeFactory._flow
	if not flow or not flow.registerNode then return nil end
	local node = NodeFactory.create(instance, flow)
	if not node then return nil end
	local instanceId = instance:GetAttribute("InstanceId")
	if instanceId and type(instanceId) == "string" and #instanceId > 0 then
		node.id = instanceId
	else
		local name = (instance.Name and type(instance.Name) == "string" and #instance.Name > 0) and instance.Name or nil
		node.id = name or "Node_Unnamed"
	end
	flow.registerNode(node)
	if NodeFactory._socketConnector and NodeFactory._socketConnector.registerNodeInstance then
		NodeFactory._socketConnector.registerNodeInstance(instance, node)
	end
	return node
end

-- Create a Flow node from an instance with NodeType attribute. Returns nil if not a known type.
function NodeFactory.create(instance, flow)
	if not instance or not flow then return nil end
	local nodeType = instance:GetAttribute("NodeType")
	if not nodeType or type(nodeType) ~= "string" then return nil end

	nodeType = nodeType :: string
	if nodeType ~= "Resource" and instance:GetAttribute("ResourceType") then
		nodeType = "Resource"
	end
	local nameRaw = getAttr(instance, "MachineId", instance.Name)
	local name = (nameRaw and tostring(nameRaw)) or instance.Name or instance.ClassName
	local throughput = getAttrNumber(instance, "Throughput", nil)
	local inventorySize = getAttrNumber(instance, "InventorySize", nil)

	if nodeType == "Machine" then
		local recipeIdRaw = getAttr(instance, "CurrentRecipe", nil) or getAttr(instance, "RecipeId", nil) or getAttr(instance, "RecipeID", nil)
		local recipe = recipeIdRaw and RecipeDefinitions.getRecipe(tostring(recipeIdRaw)) or nil
		local allowedInputs = nil
		if recipe and recipe.inputs then
			allowedInputs = {}
			for itemId, _ in pairs(recipe.inputs) do
				allowedInputs[itemId] = true
			end
		end
		return flow.ProcessorNode and flow.ProcessorNode.new({
			name = name,
			recipe = recipe,
			allowedInputs = allowedInputs,
			maxInput = inventorySize or 1000,
		}) or nil
	end

	if nodeType == "Conveyor" or nodeType == "Sving" or nodeType == "CurvedConveyor" then
		local travelTime = getAttrNumber(instance, "TravelTime", nil)
		return flow.TransportNode and flow.TransportNode.new({
			model = instance,
			flowRate = throughput or 2,
			capacity = inventorySize or 100,
			travelTime = travelTime,
		}) or nil
	end

	if nodeType == "Splitter" or nodeType == "Merger" then
		local node = flow.RoutingNode and flow.RoutingNode.new() or nil
		if node and nodeType == "Splitter" then
			local slotNames = { "R", "F", "L" }
			for i, slotName in ipairs(slotNames) do
				local v = instance:GetAttribute("Filter" .. slotName)
				if v and type(v) == "string" and #v > 0 then
					node._defaultFilters = node._defaultFilters or {}
					node._defaultFilters[i] = tostring(v)
				end
			end
		end
		return node
	end

	if nodeType == "Storage" then
		return flow.ProcessorNode and flow.ProcessorNode.new({
			name = name,
			recipe = nil,
			maxInput = inventorySize or 1000,
			isStorage = true,
		}) or nil
	end

	if nodeType == "Sink" then
		local pullRate = getAttrNumber(instance, "PullRate", 10)
		return flow.SinkNode and flow.SinkNode.new({ pullRate = pullRate }) or nil
	end

	if nodeType == "Resource" then
		local node = flow.Node and flow.Node.new("ResourceNode") or nil
		if node then
			node._isResource = true
			node._resourceType = getAttr(instance, "ResourceType", nil)
		end
		return node
	end

	return nil
end

-- Create a Flow node from a config table (no instance required).
-- config = { nodeType, id, name?, inventorySize?, throughput?, travelTime?, pullRate?, recipe?, filters?, isStorage? }
-- Does NOT register in Flow or SocketConnector; caller must do that.
function NodeFactory.createFromConfig(config, flow)
	if not config or not flow then return nil end
	local nodeType = config.nodeType
	if not nodeType or type(nodeType) ~= "string" then return nil end

	local name = config.name or config.id or "Node"
	local inventorySize = config.inventorySize and tonumber(config.inventorySize) or nil
	local throughput = config.throughput and tonumber(config.throughput) or nil

	if nodeType == "Machine" then
		local recipe = nil
		if config.recipe and type(config.recipe) == "string" then
			recipe = RecipeDefinitions.getRecipe(config.recipe)
		end
		local allowedInputs = nil
		if recipe and recipe.inputs then
			allowedInputs = {}
			for itemId, _ in pairs(recipe.inputs) do
				allowedInputs[itemId] = true
			end
		end
		local node = flow.ProcessorNode and flow.ProcessorNode.new({
			name = name,
			recipe = recipe,
			allowedInputs = allowedInputs,
			maxInput = inventorySize or 1000,
		}) or nil
		if node and config.id then node.id = config.id end
		return node
	end

	if nodeType == "Conveyor" or nodeType == "Sving" or nodeType == "CurvedConveyor" then
		local travelTime = config.travelTime and tonumber(config.travelTime) or nil
		local node = flow.TransportNode and flow.TransportNode.new({
			flowRate = throughput or 2,
			capacity = inventorySize or 100,
			travelTime = travelTime,
		}) or nil
		if node and config.id then node.id = config.id end
		return node
	end

	if nodeType == "Splitter" or nodeType == "Merger" then
		local node = flow.RoutingNode and flow.RoutingNode.new() or nil
		if node and nodeType == "Splitter" and config.filters and type(config.filters) == "table" then
			node._defaultFilters = node._defaultFilters or {}
			for i, v in ipairs(config.filters) do
				if v and type(v) == "string" and #v > 0 then
					node._defaultFilters[i] = v
				end
			end
		end
		if node and config.id then node.id = config.id end
		return node
	end

	if nodeType == "Storage" then
		local node = flow.ProcessorNode and flow.ProcessorNode.new({
			name = name,
			recipe = nil,
			maxInput = inventorySize or 1000,
			isStorage = true,
		}) or nil
		if node and config.id then node.id = config.id end
		return node
	end

	if nodeType == "Sink" then
		local pullRate = config.pullRate and tonumber(config.pullRate) or 10
		local node = flow.SinkNode and flow.SinkNode.new({ pullRate = pullRate }) or nil
		if node and config.id then node.id = config.id end
		return node
	end

	if nodeType == "Resource" then
		local node = flow.Node and flow.Node.new("ResourceNode") or nil
		if node then
			node._isResource = true
			node._resourceType = config.resourceType
			if config.id then node.id = config.id end
		end
		return node
	end

	return nil
end

return NodeFactory
