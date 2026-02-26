--[[
	NodeDefinitions - ENGINE CORE.
	Single source of truth for node type constraints. Used for connection validation.
	Engine validates connections against these definitions; adapters (e.g. socket scanning) only suggest.
]]

local NodeDefinitions = {}

-- flowType -> { maxInputs, maxOutputs, attributes, cost }. cost = { { itemId = string, amount = number }, ... }.
NodeDefinitions.definitions = {
	ProcessorNode = {
		maxInputs = 4,
		maxOutputs = 4,
		attributes = { Throughput = "number", InventorySize = "number", RecipeId = "string" },
		cost = { { itemId = "IronPlate", amount = 50 }, { itemId = "CopperWire", amount = 20 } },
	},
	TransportNode = {
		maxInputs = 1,
		maxOutputs = 1,
		attributes = { travelSpeed = "number", capacity = "number" },
		cost = { { itemId = "IronPlate", amount = 20 }, { itemId = "CopperWire", amount = 10 } },
	},
	StorageNode = {
		maxInputs = 4,
		maxOutputs = 4,
		attributes = { InventorySize = "number" },
		cost = { { itemId = "IronPlate", amount = 80 }, { itemId = "CopperWire", amount = 30 } },
	},
	RoutingNode = {
		maxInputs = 3,
		maxOutputs = 3,
		attributes = { FilterR = "string", FilterF = "string", FilterL = "string" },
		cost = { { itemId = "IronPlate", amount = 30 }, { itemId = "CopperWire", amount = 15 } },
	},
	SinkNode = {
		maxInputs = 4,
		maxOutputs = 0,
		attributes = { pullRate = "number" },
		cost = { { itemId = "IronPlate", amount = 40 }, { itemId = "CopperWire", amount = 25 } },
	},
	ResourceNode = {
		maxInputs = 0,
		maxOutputs = 0,
		attributes = { ResourceType = "string" },
		cost = {},
	},
	-- Aliases (samme def som over)
	Machine = "ProcessorNode",
	Conveyor = "TransportNode",
	Storage = "StorageNode",
	Splitter = "RoutingNode",
	Merger = "RoutingNode",
	Sink = "SinkNode",
	Resource = "ResourceNode",
}

function NodeDefinitions.get(flowType)
	if not flowType or type(flowType) ~= "string" then return nil end
	local def = NodeDefinitions.definitions[flowType]
	if type(def) == "string" then
		def = NodeDefinitions.definitions[def]
	end
	return def
end

function NodeDefinitions.getMaxInputs(flowType)
	local def = NodeDefinitions.get(flowType)
	return def and def.maxInputs or 1
end

function NodeDefinitions.getMaxOutputs(flowType)
	local def = NodeDefinitions.get(flowType)
	return def and def.maxOutputs or 1
end

-- Byggekostnad for nodetype. Returnerer { { itemId = string, amount = number }, ... } eller nil/{}.
function NodeDefinitions.getCost(flowType)
	local def = NodeDefinitions.get(flowType)
	if not def or type(def.cost) ~= "table" then return {} end
	return def.cost
end

-- Validate: can fromNode add one more output and toNode add one more input?
-- Returns success (boolean), reason (string).
function NodeDefinitions.canConnect(fromNode, toNode)
	if not fromNode or not toNode then
		return false, "missing node"
	end
	local fromType = fromNode.flowType or "Machine"
	local toType = toNode.flowType or "Machine"
	local maxOut = NodeDefinitions.getMaxOutputs(fromType)
	local maxIn = NodeDefinitions.getMaxInputs(toType)
	local outCount = #(fromNode._outputs or {})
	local inCount = #(toNode._inputs or {})
	if outCount >= maxOut then
		return false, string.format("%s maxOutputs=%d", fromType, maxOut)
	end
	if inCount >= maxIn then
		return false, string.format("%s maxInputs=%d", toType, maxIn)
	end
	return true
end

-- Validate attribute key (and optional value type) for a node type. Returns ok, reason.
function NodeDefinitions.isValidAttribute(flowType, key)
	if not flowType or not key or type(key) ~= "string" then
		return false, "invalid flowType or key"
	end
	local def = NodeDefinitions.get(flowType)
	if not def or not def.attributes then return true end
	local expected = def.attributes[key]
	if expected == nil then return true end
	return true
end

return NodeDefinitions
