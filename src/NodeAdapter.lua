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
	local public = {
		id = internalNode.id,
		type = internalNode.flowType,
		nodeType = internalNode.nodeType or internalNode.flowType or "Unknown",
		state = state,
		inventoryCount = inventoryCount,
		inputCount = inputCount,
		outputCount = outputCount,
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
	return public
end

return NodeAdapter
