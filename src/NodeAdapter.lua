--[[
	NodeAdapter - Read-only translator from internal node to safe public representation.
	Never returns raw internal node tables.
]]

local NodeAdapter = {}

-- context: optional { getPosition(node), getRotationYaw(node) } for spatial data (plain Vector3 / number only).
function NodeAdapter.toPublic(internalNode, context)
	if not internalNode then return nil end
	local inputCount = 0
	if internalNode._inputs then
		for _ in ipairs(internalNode._inputs) do
			inputCount = inputCount + 1
		end
	end
	local outputCount = 0
	if internalNode._outputs then
		for _ in ipairs(internalNode._outputs) do
			outputCount = outputCount + 1
		end
	end
	local inventoryCount = 0
	if internalNode.getAvailableCount and type(internalNode.getAvailableCount) == "function" then
		inventoryCount = internalNode:getAvailableCount()
	elseif internalNode._inventory then
		for _, c in pairs(internalNode._inventory) do
			inventoryCount = inventoryCount + (c or 0)
		end
	end
	local state = "idle"
	if internalNode.getState and type(internalNode.getState) == "function" then
		state = internalNode:getState() or "idle"
	end
	local inst = internalNode.instance
	-- Prefab name (safest available source)
	local prefab = internalNode.prefabName or internalNode.prefab or (inst and inst.Name)
	-- Itemized inventory: { itemId = count, ... }
	local inventory = {}
	if internalNode._inventory and type(internalNode._inventory) == "table" then
		for itemId, count in pairs(internalNode._inventory) do
			if count and count > 0 then
				inventory[tostring(itemId)] = count
			end
		end
	end
	if internalNode._outputQueue and type(internalNode._outputQueue) == "table" then
		for _, entry in ipairs(internalNode._outputQueue) do
			local id = (type(entry) == "table" and entry.itemId) or entry
			if id then
				id = tostring(id)
				inventory[id] = (inventory[id] or 0) + 1
			end
		end
	end
	-- Queue summary for transport nodes
	local queueItems = {}
	if internalNode._queue and type(internalNode._queue) == "table" then
		for _, entry in ipairs(internalNode._queue) do
			if type(entry) == "table" and entry.itemId then
				local id = tostring(entry.itemId)
				queueItems[id] = (queueItems[id] or 0) + 1
			end
		end
	end
	-- Merge queue items into inventory view for transport nodes
	if internalNode.flowType == "TransportNode" then
		for id, count in pairs(queueItems) do
			inventory[id] = (inventory[id] or 0) + count
		end
	end

	local capacity = nil
	if type(internalNode._capacity) == "number" then capacity = internalNode._capacity end

	local powered = nil
	if internalNode._powered ~= nil then powered = internalNode._powered end

	local crafting = internalNode._crafting == true

	local public = {
		id = internalNode.id,
		type = internalNode.flowType,
		nodeType = internalNode.nodeType or internalNode.flowType or "Unknown",
		state = state,
		inventoryCount = inventoryCount,
		inventory = inventory,
		inputCount = inputCount,
		outputCount = outputCount,
		capacity = capacity,
		powered = powered,
		crafting = crafting,
		attributes = {},
	}
	if type(prefab) == "string" then
		public.prefab = prefab
	end
	-- World transform from instance when available (plain numbers only; no CFrame ref)
	if inst then
		local cf = nil
		if inst.GetPivot and type(inst.GetPivot) == "function" then
			cf = inst:GetPivot()
		elseif inst.CFrame then
			cf = inst.CFrame
		end
		if cf then
			public.position = {
				x = cf.Position.X,
				y = cf.Position.Y,
				z = cf.Position.Z,
			}
			local rx, ry, rz = cf:ToEulerAnglesXYZ()
			public.rotation = { x = rx, y = ry, z = rz }
		end
		if type(inst.GetAttributes) == "function" then
			local attrs = inst:GetAttributes()
			if type(attrs) == "table" then
				public.attributes = table.clone(attrs)
			end
		end
	end
	-- Spatial fallback when no instance (context-based)
	local pos = nil
	if not public.position and internalNode.getWorldPosition and type(internalNode.getWorldPosition) == "function" then
		pos = internalNode:getWorldPosition()
	elseif not public.position and context and context.getPosition and type(context.getPosition) == "function" then
		pos = context.getPosition(internalNode)
	end
	if not public.position and typeof(pos) == "Vector3" then
		public.position = { x = pos.X, y = pos.Y, z = pos.Z }
	elseif not public.position and type(pos) == "table" and type(pos.X) == "number" and type(pos.Y) == "number" and type(pos.Z) == "number" then
		public.position = { x = pos.X, y = pos.Y, z = pos.Z }
	end
	local yaw = nil
	if not public.rotation and internalNode.getWorldRotationYaw and type(internalNode.getWorldRotationYaw) == "function" then
		yaw = internalNode:getWorldRotationYaw()
	elseif not public.rotation and context and context.getRotationYaw and type(context.getRotationYaw) == "function" then
		yaw = context.getRotationYaw(internalNode)
	end
	if not public.rotation and type(yaw) == "number" then
		public.rotation = { x = 0, y = yaw, z = 0 }
	end
	-- ATTRIBUTES (read-only metadata); defensive checks, no internal refs
	if internalNode.flowType then
		public.attributes.type = internalNode.flowType
	end
	if internalNode.getRecipe and type(internalNode.getRecipe) == "function" then
		local recipe = internalNode:getRecipe()
		if recipe and recipe.id then
			public.attributes.recipeId = recipe.id
		end
	end
	if internalNode.getCapabilities and type(internalNode.getCapabilities) == "function" then
		local caps = internalNode:getCapabilities()
		if type(caps) == "table" then
			public.attributes.capabilities = table.clone(caps)
		end
	end
	if internalNode.getFilterConfig and type(internalNode.getFilterConfig) == "function" then
		local filters = internalNode:getFilterConfig()
		if type(filters) == "table" then
			public.attributes.filterConfig = table.clone(filters)
		end
	end
	if internalNode.maxInputs ~= nil then
		public.attributes.maxInputs = internalNode.maxInputs
	end
	if internalNode.maxOutputs ~= nil then
		public.attributes.maxOutputs = internalNode.maxOutputs
	end
	public.attributes.flowState = (internalNode.getFlowState and type(internalNode.getFlowState) == "function") and internalNode:getFlowState() or nil
	public.attributes.flowReason = (internalNode.getFlowReason and type(internalNode.getFlowReason) == "function") and internalNode:getFlowReason() or nil
	-- Connected node IDs
	local inputIds = {}
	if internalNode._inputs then
		for _, n in ipairs(internalNode._inputs) do
			if n and n.id then table.insert(inputIds, n.id) end
		end
	end
	local outputIds = {}
	if internalNode._outputs then
		for _, out in ipairs(internalNode._outputs) do
			local n = out and out.node
			if n and n.id then table.insert(outputIds, n.id) end
		end
	end
	public.inputs = inputIds
	public.outputs = outputIds
	return public
end

return NodeAdapter
