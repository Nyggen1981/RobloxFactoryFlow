--[[
	Flow.Node - ENGINE CORE. Base class for all flow nodes.
	Simulation only: inventory, connections, pull-driven transfer. No workspace/PrimaryPart/pivot dependency.
	ARCHITECTURE: Downstream PULL only. Upstream must NEVER push items.
	ID: Node.id must be set by registration layer from instance Name or InstanceId attribute only (never GenerateGUID).
]]

local Node = {}
Node.__index = Node

function Node.new(flowType: string)
	local self = setmetatable({}, Node)
	self.id = nil
	self.flowType = flowType
	-- Inventory: [itemId] = count (for storage/machines)
	self._inventory = {}
	-- Transit: items in flight (conveyor queue etc.)
	self._transit = {}
	-- Outputs: { { node = Node, socketName = string }, ... } (who we feed; they pull from us)
	self._outputs = {}
	-- Inputs: nodes we pull from (set by Flow.connect)
	self._inputs = {}
	-- State for active system & visuals
	self._blocked = false
	self._lastActivity = 0
	-- Power: noder med _powerRequired > 0 kjører kun når _powered er true (default true = ingen strøm-avhengighet).
	self._powered = true
	self._powerRequired = 0
	return self
end

-- Skal denne noden kjøre onUpdate denne tick? False hvis strøm kreves men noden ikke er powered (nil-sikker).
function Node:canUpdate(): boolean
	local required = self._powerRequired or 0
	if required <= 0 then return true end
	return self._powered == true
end

-- Override in subclasses. Fase 1: flagge f.eks. "vil ha ledig plass denne tick" (for sirkel-håndtering).
function Node:prepareUpdate(dt: number) end

-- Override in subclasses for custom logic
function Node:onUpdate(dt: number) end

function Node:update(dt: number)
	self:onUpdate(dt)
end

-- Active = has inventory, has transit, or is blocked (can unblock)
function Node:isActive(): boolean
	local hasInv = false
	for _, c in pairs(self._inventory) do
		if c and c > 0 then hasInv = true break end
	end
	if hasInv then return true end
	if #self._transit > 0 then return true end
	if self._blocked then return true end
	return false
end

-- Add item to inventory (storage/machine input)
function Node:addToInventory(itemId: string, count: number?)
	local n = count or 1
	self._inventory[itemId] = (self._inventory[itemId] or 0) + n
	self._lastActivity = os.clock()
end

-- Remove from inventory. Returns amount actually removed.
function Node:removeFromInventory(itemId: string, count: number?): number
	local have = self._inventory[itemId] or 0
	local take = count and math.min(count, have) or have
	self._inventory[itemId] = have - take
	if self._inventory[itemId] == 0 then
		self._inventory[itemId] = nil
	end
	return take
end

-- Can this node accept an item? amount default 1 (bakoverkompatibel). Override for slot/capacity.
function Node:canAccept(itemId: string, amount: number?): boolean
	return true
end

-- Register output connection (who we feed; they pull from us)
-- filterSlot: optional number (Order attribute from socket) for RoutingNode filter lookup.
function Node:addOutput(node, filterSlot)
	table.insert(self._outputs, { node = node, filterSlot = filterSlot })
end

-- Register input connection (upstream we pull from). Called by Flow.connect.
function Node:addInput(node)
	table.insert(self._inputs, node)
end

-- Clear all input/output links (e.g. before SocketConnector rescan). No graph events.
function Node:clearConnections()
	self._inputs = {}
	self._outputs = {}
end

-- REQUEST ITEM (pull model): downstream calls this on upstream. Returns itemId, time or nil, nil.
function Node:requestItem()
	return self:tryTakeItem()
end

-- Peek first available item (for downstream to check before pulling). Returns { itemId = itemId } or nil. Does not remove.
function Node:peekItem()
	if not self._inventory then return nil end
	for itemId, count in pairs(self._inventory) do
		if count and count > 0 then
			return { itemId = itemId }
		end
	end
	return nil
end

-- Try to take one item from this node. Returns itemId, time, traceId?, amount (amount default 1). Item = { id, amount } konvensjon.
function Node:tryTakeItem(requestingNode)
	for itemId, count in pairs(self._inventory) do
		if count and count > 0 then
			local take = 1
			self:removeFromInventory(itemId, take)
			return itemId, self._lastActivity or 0, nil, take
		end
	end
	return nil, nil, nil, nil
end

-- Put back an item (e.g. downstream pulled but could not accept). amount default 1.
function Node:putBack(itemId: string, time: number?, amount: number?)
	self:addToInventory(itemId, amount or 1)
end

-- DEPRECATED: Do not use for transfer. Pull model: downstream calls requestItem/tryTakeItem on upstream and adds to self.
function Node:push(itemId: string, arrivalTime: number): boolean
	-- Guard: must not be used for upstream-initiated transfer
	if self._flowArchitectureGuard and self._flowArchitectureGuard == "PULL_ONLY" then
		error("Push transfers are forbidden. Use requestItem/tryTakeItem (downstream pull).", 2)
	end
	if not self:canAccept(itemId) then return false end
	self:addToInventory(itemId, 1)
	return true
end

-- State for visuals: "active" | "blocked" | "idle"
function Node:getState(): string
	if self._blocked then return "blocked" end
	if self:isActive() then return "active" end
	return "idle"
end

-- How many items available to pull (for debug: "inventory at this node"). Override in Conveyor/Splitter.
function Node:getAvailableCount(): number
	local total = 0
	for _, count in pairs(self._inventory or {}) do
		total = total + (count or 0)
	end
	return total
end

-- Compact item summary: "Iron×3 Copper×1" (strips "Bar"/"Ore"/"Ingot" suffix for brevity)
function Node.formatItems(inventory)
	local parts = {}
	for itemId, count in pairs(inventory or {}) do
		if count and count > 0 then
			-- Shorten common suffixes for readability
			local short = itemId:gsub("Ingot$", ""):gsub("Bar$", ""):gsub("Ore$", "O")
			table.insert(parts, short .. "×" .. count)
		end
	end
	table.sort(parts)
	return #parts > 0 and table.concat(parts, " ") or "empty"
end

function Node:getDebugText(): string
	local total = 0
	for _, c in pairs(self._inventory or {}) do total = total + (c or 0) end
	return "[NODE] " .. Node.formatItems(self._inventory)
end

return Node
