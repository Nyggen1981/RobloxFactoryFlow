--[[
	Flow.ProcessorNode - Producer and/or consumer (tidligere MachineNode). PULL-DRIVEN: never pushes.
	Generic multi-input, multi-output: recipe determines required inputs/outputs.
	StorageNode = ProcessorNode med isStorage = true (ingen recipe, bare lagring).
]]

local HttpService = game:GetService("HttpService")
local Node = require(script.Parent.Node)
local EventHub = require(script.Parent.EventHub)
local LogConfig = require(script.Parent.LogConfig)

local ProcessorNode = setmetatable({}, { __index = Node })
ProcessorNode.__index = ProcessorNode

ProcessorNode.maxInputSockets = 4
ProcessorNode.maxOutputSockets = 4

local function outputSocketNameToIndex(socketName, proc)
	if not socketName or type(socketName) ~= "string" then
		local nextIdx = proc and (proc._nextUnnumberedOutputIndex or 1) or 1
		if proc then proc._nextUnnumberedOutputIndex = nextIdx + 1 end
		return nextIdx
	end
	local num = socketName:match("^OutputSocket(%d*)$")
	if num and num ~= "" then
		return tonumber(num) or 1
	end
	local nextIdx = proc and (proc._nextUnnumberedOutputIndex or 1) or 1
	if proc then proc._nextUnnumberedOutputIndex = nextIdx + 1 end
	return nextIdx
end

function ProcessorNode.new(options)
	options = options or {}
	local self = Node.new("Processor")
	setmetatable(self, ProcessorNode)
	self.flowType = options.isStorage and "StorageNode" or "ProcessorNode"
	self._name = options.name or (options.isStorage and "Storage" or "Processor")
	self._allowedInputs = options.allowedInputs
	self._maxInput = options.maxInput or 1000
	self._simTime = 0
	self._recipe = options.recipe
	self._isStorage = options.isStorage
	self._crafting = false
	self._timer = 0
	self._nextInputIndex = 1
	self._outputQueue = {}
	self._outputByIndex = {}
	self._nodeToOutputIndex = {}
	self._nextOutputIndex = 1
	self._nextUnnumberedOutputIndex = 1
	self._prevStarved = false
	self._prevBlocked = false
	self._flowReason = nil
	self._willHaveSpaceThisTick = false
	-- Slot-basert lagring (kun når isStorage)
	if self._isStorage then
		self._slots = {}
		self._maxSlots = 30
		self._stackLimit = 100
	end
	return self
end

function ProcessorNode:prepareUpdate(dt: number)
	local hasItemsReady = (self._outputQueue and #self._outputQueue > 0)
	local hasDownstream = (self._outputs and #self._outputs > 0)
	self._willHaveSpaceThisTick = (hasItemsReady and hasDownstream)
end

function ProcessorNode:getFlowState()
	if self._prevBlocked then return "blocked" end
	if self._prevStarved then return "starved" end
	if self._crafting then return "active" end
	return "idle"
end

-- Visual state: machines without recipe must not show green (active).
function ProcessorNode:getState(): string
	if self._blocked then return "blocked" end
	if not self._recipe and not self._isStorage then return "idle" end
	if self._crafting then return "active" end
	if self._prevBlocked then return "blocked" end
	if self:isActive() then return "active" end
	return "idle"
end

function ProcessorNode:getFlowReason()
	return self._flowReason
end

function ProcessorNode:addOutput(node, socketName)
	Node.addOutput(self, node, socketName)
	local idx = outputSocketNameToIndex(socketName, self)
	self._outputByIndex[idx] = node
	self._nodeToOutputIndex[node] = idx
end

function ProcessorNode:getRecipe()
	return self._recipe
end

function ProcessorNode:setRecipe(recipe)
	self._recipe = recipe
	self._allowedInputs = nil
	if recipe and recipe.inputs then
		self._allowedInputs = {}
		for itemId, _ in pairs(recipe.inputs) do
			self._allowedInputs[itemId] = true
		end
	end
	local recipeId = recipe and recipe.id or nil
	EventHub.emit("recipeSet", { nodeId = self.id, nodeType = self.flowType, recipeId = recipeId })
end

function ProcessorNode:addItem(itemId, amount)
	self:addToInventory(itemId, amount or 1)
end

function ProcessorNode:removeItem(itemId, amount)
	self:removeFromInventory(itemId, amount or 1)
end

-- Slot storage: merge into existing stack of same itemId (up to _stackLimit), then new slots.
local function addToSlotStorage(self, itemId, count)
	local slots = self._slots or {}
	local stackLimit = self._stackLimit or 100
	local maxSlots = self._maxSlots or 30
	local left = count or 1
	for _, stack in ipairs(slots) do
		if left <= 0 then break end
		if stack and stack.itemId == itemId and (stack.amount or 0) < stackLimit then
			local room = stackLimit - (stack.amount or 0)
			local add = math.min(left, room)
			stack.amount = (stack.amount or 0) + add
			left = left - add
		end
	end
	while left > 0 and #slots < maxSlots do
		local add = math.min(left, stackLimit)
		table.insert(slots, { itemId = itemId, amount = add })
		left = left - add
	end
end

-- Slot storage: remove from first slot(s) containing this itemId (FIFO). Returns amount removed.
local function removeFromSlotStorage(self, itemId, count)
	local slots = self._slots or {}
	local take = count or 1
	local removed = 0
	local i = 1
	while i <= #slots and removed < take do
		local stack = slots[i]
		if stack and stack.itemId == itemId then
			local have = stack.amount or 0
			local sub = math.min(have, take - removed)
			stack.amount = have - sub
			removed = removed + sub
			if (stack.amount or 0) <= 0 then
				table.remove(slots, i)
			else
				i = i + 1
			end
		else
			i = i + 1
		end
	end
	return removed
end

local function hasRequiredInputs(self, recipe)
	if not recipe then return false end
	if not recipe.inputs or next(recipe.inputs) == nil then return true end
	for itemId, need in pairs(recipe.inputs) do
		local have = self._inventory[itemId] or 0
		if have < need then return false end
	end
	return true
end

local function consumeInputs(self, recipe)
	if not recipe or not recipe.inputs then return end
	for itemId, need in pairs(recipe.inputs) do
		self:removeItem(itemId, need)
	end
end

function ProcessorNode:setSimTime(t: number)
	self._simTime = t
end

function ProcessorNode:addToInventory(itemId: string, count: number?)
	if self._isStorage then
		addToSlotStorage(self, itemId, count or 1)
		self._lastActivity = self._simTime or 0
		return
	end
	Node.addToInventory(self, itemId, count)
end

function ProcessorNode:removeFromInventory(itemId: string, count: number?): number
	if self._isStorage then
		return removeFromSlotStorage(self, itemId, count or 1)
	end
	return Node.removeFromInventory(self, itemId, count)
end

function ProcessorNode:canAccept(itemId: string, amount: number?): boolean
	local amt = (amount == nil or amount < 1) and 1 or amount
	if not self._recipe and not self._isStorage then
		return false
	end
	if self._isStorage then
		local slots = self._slots or {}
		local maxSlots = self._maxSlots or 30
		local stackLimit = self._stackLimit or 100
		for _, stack in ipairs(slots) do
			if stack and stack.itemId == itemId and (stack.amount or 0) < stackLimit then
				local room = stackLimit - (stack.amount or 0)
				if amt <= room then return true end
				amt = amt - room
			end
		end
		local usedSlots = #slots
		local slotsNeeded = math.ceil(amt / stackLimit)
		return (usedSlots + slotsNeeded) <= maxSlots
	end
	if self._recipe then
		if not self._recipe.inputs or not self._recipe.inputs[itemId] then
			return false
		end
		local numInputTypes = 0
		for _ in pairs(self._recipe.inputs) do numInputTypes = numInputTypes + 1 end
		if numInputTypes > 1 then
			local maxPerType = math.floor(self._maxInput / numInputTypes)
			if (self._inventory[itemId] or 0) + amt > maxPerType then
				return false
			end
		end
	end
	local total = 0
	for _, c in pairs(self._inventory) do
		total = total + (c or 0)
	end
	return (total + amt) <= self._maxInput
end

function ProcessorNode:peekItem()
	if self._isStorage then
		local slots = self._slots or {}
		if #slots > 0 and slots[1] then
			return { itemId = slots[1].itemId, amount = slots[1].amount or 1 }
		end
		return nil
	end
	if not self._recipe then return nil end
	local q = self._outputQueue or {}
	if #q > 0 then
		local front = q[1]
		local id = (type(front) == "table" and front.itemId) or front
		return { itemId = id }
	end
	return nil
end

local function isConnectedDownstream(self, targetNode)
	if not targetNode or not self._outputs then return false end
	for _, out in ipairs(self._outputs) do
		if out and out.node == targetNode then return true end
	end
	return false
end

function ProcessorNode:tryTakeItem(requestingNode)
	if not requestingNode or not isConnectedDownstream(self, requestingNode) then return nil, nil, nil, nil end
	if self._isStorage then
		local slots = self._slots or {}
		if #slots == 0 then return nil, nil, nil, nil end
		local stack = table.remove(slots, 1)
		if not stack then return nil, nil, nil, nil end
		local itemId = stack.itemId or ""
		local amt = stack.amount or 1
		return itemId, self._lastActivity or self._simTime or 0, nil, amt
	end
	if not self._recipe then return nil, nil end
	local q = self._outputQueue or {}
	if #q == 0 then return nil, nil end
	local front = q[1]
	local itemId = (type(front) == "table" and front.itemId) or front
	local preferredOutput = (type(front) == "table" and front.preferredOutput) or nil
	local requestingIndex = self._nodeToOutputIndex and self._nodeToOutputIndex[requestingNode] or nil
	if preferredOutput and preferredOutput >= 1 and requestingIndex ~= nil then
		if requestingIndex == preferredOutput then
			table.remove(q, 1)
			local traceId = (type(front) == "table" and front.traceId) or nil
			return itemId, self._lastActivity or self._simTime or 0, traceId, 1
		else
			return nil, nil, nil, nil
		end
	end
	local outputs = self._outputs or {}
	local n = #outputs
	if n == 0 then
		return nil, nil, nil, nil
	end
	local idx = ((self._nextOutputIndex - 1) % n) + 1
	local onTurnEntry = outputs[idx]
	local onTurnNode = onTurnEntry and onTurnEntry.node
	local function giveAndAdvance()
		table.remove(q, 1)
		self._nextOutputIndex = (idx % n) + 1
		local traceId = (type(front) == "table" and front.traceId) or nil
		return itemId, self._lastActivity or self._simTime or 0, traceId, 1
	end
	if requestingNode == onTurnNode then
		return giveAndAdvance()
	end
	local onTurnCanAccept = true
	if onTurnNode and onTurnNode.canAccept and type(onTurnNode.canAccept) == "function" then
		onTurnCanAccept = onTurnNode:canAccept(itemId, 1)
	end
	if onTurnCanAccept then
		return nil, nil, nil, nil
	end
	for _, out in ipairs(outputs) do
		if out and out.node == requestingNode then
			return giveAndAdvance()
		end
	end
	return nil, nil, nil, nil
end

function ProcessorNode:getAvailableCount(): number
	if self._isStorage then
		local total = 0
		for _, stack in ipairs(self._slots or {}) do
			total = total + (stack and (stack.amount or 0) or 0)
		end
		return total
	end
	if self._recipe then
		return #(self._outputQueue or {})
	end
	return 0
end

function ProcessorNode:onUpdate(dt: number)
	self._simTime = self._simTime + dt
	self._blocked = false

	local total, maxCap
	if self._isStorage then
		total = 0
		for _, stack in ipairs(self._slots or {}) do
			total = total + (stack and (stack.amount or 0) or 0)
		end
		maxCap = (self._maxSlots or 30) * (self._stackLimit or 100)
	else
		total = 0
		for _, c in pairs(self._inventory or {}) do total = total + (c or 0) end
		maxCap = self._maxInput or 1000
	end
	local inputs = self._inputs or {}
	local numInputs = #inputs
	if total < maxCap and numInputs > 0 then
		for i = 1, numInputs do
			local idx = ((self._nextInputIndex - 1 + i - 1) % numInputs) + 1
			local upstream = inputs[idx]
			local itemId, time, traceId, amount = nil, nil, nil, nil
			if upstream.peekItem then
				local nextItem = upstream:peekItem()
				local amt = (nextItem and nextItem.amount) or 1
				if nextItem and self:canAccept(nextItem.itemId, amt) then
					itemId, time, traceId, amount = upstream:tryTakeItem(self)
				end
			else
				itemId, time, traceId, amount = upstream:tryTakeItem(self)
				if itemId and not self:canAccept(itemId, amount or 1) then
					if upstream.putBack then upstream:putBack(itemId, time, amount) end
					itemId, time, traceId, amount = nil, nil, nil, nil
				end
			end
			local amt = amount or 1
			if itemId and self:canAccept(itemId, amt) then
				self:addToInventory(itemId, amt)
				self._lastActivity = time or self._simTime
				if self._eventBus then
					local payload = { itemId = itemId, fromNode = upstream, toNode = self, time = time or self._simTime }
					if traceId then payload.traceId = traceId end
					self._eventBus:emit("ItemTransferred", payload)
				end
				self._nextInputIndex = (idx % numInputs) + 1
				break
			end
		end
	end

	-- Kun kjøre crafting-timer når noden kan oppdatere (f.eks. strøm).
	if self:canUpdate() and self._recipe then
		if self._crafting then
			self._timer = self._timer - dt
			if self._timer <= 0 then
				self._crafting = false
				local normalized = self._recipe.normalizedOutputs
				if normalized and #normalized > 0 then
					for _, entry in ipairs(normalized) do
						local itemId = entry.item
						table.insert(self._outputQueue, { itemId = itemId, preferredOutput = entry.preferredOutput })
						local outEntry = self._outputQueue[#self._outputQueue]
						if not outEntry.traceId then outEntry.traceId = HttpService:GenerateGUID(false) end
						EventHub.emit("itemProduced", { nodeId = self.id, nodeType = self.flowType, itemId = itemId, traceId = outEntry.traceId })
					end
				else
					for itemId, count in pairs(self._recipe.outputs or {}) do
						for _ = 1, (count or 1) do
							table.insert(self._outputQueue, { itemId = itemId, preferredOutput = nil })
							local outEntry = self._outputQueue[#self._outputQueue]
							if not outEntry.traceId then outEntry.traceId = HttpService:GenerateGUID(false) end
							EventHub.emit("itemProduced", { nodeId = self.id, nodeType = self.flowType, itemId = itemId, traceId = outEntry.traceId })
						end
					end
				end
			end
		else
			if hasRequiredInputs(self, self._recipe) then
				consumeInputs(self, self._recipe)
				self._crafting = true
				self._timer = self._recipe.craftTime
			end
		end
	end
	local recipeHasInputs = self._recipe and self._recipe.inputs and next(self._recipe.inputs) ~= nil
	local starvedNow = recipeHasInputs and not hasRequiredInputs(self, self._recipe) and not self._crafting
	local blockedNow = #(self._outputQueue or {}) > 0
	if starvedNow and not self._prevStarved then
		EventHub.emit("nodeStarved", { nodeId = self.id, nodeType = self.flowType, reason = "missingInput" })
	end
	if blockedNow and not self._prevBlocked then
		EventHub.emit("nodeBlocked", { nodeId = self.id, nodeType = self.flowType, reason = "outputFull" })
		if #(self._outputs or {}) == 0 and not self._warnedNoOutput then
			self._warnedNoOutput = true
			if LogConfig.shouldLogFlow() then warn(string.format("[Flow] Processor %s has items but no outputs.", self.id or "?")) end
		end
	end
	if (self._prevStarved or self._prevBlocked) and not starvedNow and not blockedNow then
		EventHub.emit("flowResumed", { nodeId = self.id, nodeType = self.flowType })
	end
	self._prevStarved = starvedNow
	self._prevBlocked = blockedNow
	self._flowReason = starvedNow and "starved" or blockedNow and "blocked" or self._crafting and "active" or "idle"
end

function ProcessorNode:isActive(): boolean
	if self._recipe then
		if self._crafting or hasRequiredInputs(self, self._recipe) then return true end
		if #(self._outputQueue or {}) > 0 then return true end
		if #(self._outputs or {}) > 0 then
			for _, count in pairs(self._inventory or {}) do
				if count and count > 0 then return true end
			end
		end
	end
	local total = 0
	if self._isStorage then
		for _, stack in ipairs(self._slots or {}) do
			total = total + (stack and (stack.amount or 0) or 0)
		end
	else
		for _, c in pairs(self._inventory or {}) do total = total + (c or 0) end
	end
	local maxCap = self._isStorage and ((self._maxSlots or 30) * (self._stackLimit or 100)) or (self._maxInput or 0)
	if self._isStorage and (total > 0 or (#(self._inputs or {}) > 0 and total < maxCap)) then return true end
	-- Active when we have upstream and capacity so we pull items in (also when idle / no recipe yet).
	if #(self._inputs or {}) > 0 and total < maxCap then return true end
	return Node.isActive(self)
end

function ProcessorNode:getDebugText(): string
	local recipeId = self._recipe and self._recipe.id or nil
	local header = self._isStorage and "[STORE]" or (recipeId and ("[" .. recipeId .. "]") or "[Idle]")
	local craftStr = ""
	if self._recipe then
		local total = self._recipe.craftTime or 1
		local elapsed = total - math.max(0, self._timer or 0)
		if self._crafting then
			local pct = math.clamp(elapsed / total, 0, 1)
			local bars = math.floor(pct * 8)
			craftStr = " " .. string.rep("|", bars) .. string.rep(".", 8 - bars) .. " " .. string.format("%.1fs", math.max(0, self._timer or 0))
		else
			craftStr = " waiting"
		end
	end
	local invTotal = 0
	local invStr
	if self._isStorage then
		local byType = {}
		for _, stack in ipairs(self._slots or {}) do
			if stack and stack.itemId then
				invTotal = invTotal + (stack.amount or 0)
				byType[stack.itemId] = (byType[stack.itemId] or 0) + (stack.amount or 0)
			end
		end
		invStr = Node.formatItems(byType)
	else
		for _, c in pairs(self._inventory or {}) do invTotal = invTotal + (c or 0) end
		invStr = Node.formatItems(self._inventory)
	end
	local outStr = ""
	if self._isStorage then
		-- Storage har bare _slots – vis aldri outputQueue som "Out:" (det er for maskiner med recipe).
		outStr = " (" .. invTotal .. "/" .. ((self._maxSlots or 30) * (self._stackLimit or 100)) .. ")"
	elseif self._recipe then
		local q = self._outputQueue or {}
		local byType = {}
		for _, entry in ipairs(q) do
			local id = (type(entry) == "table" and entry.itemId) or entry
			byType[id] = (byType[id] or 0) + 1
		end
		outStr = "\nOut: " .. Node.formatItems(byType)
	end
	if self._isStorage then
		return header .. " " .. invStr .. outStr
	end
	return header .. craftStr .. "\nIn: " .. invStr .. outStr
end

return ProcessorNode
