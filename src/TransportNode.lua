--[[
	Flow.TransportNode - ACTIVE puller (tidligere Conveyor). FIFO queue med travel time.
	Rate limited by flowRate (items/sec) via accumulator. prepareUpdate + _willHaveSpaceThisTick for sirkler.
]]

local Node = require(script.Parent.Node)
local LogConfig = require(script.Parent.LogConfig)

local TransportNode = setmetatable({}, { __index = Node })
TransportNode.__index = TransportNode

local function getUniqueOutputs(self)
	local uniqueOutputs = {}
	local seen = {}
	for _, output in ipairs(self._outputs or {}) do
		local id = output and output.node and output.node.id or nil
		if not id then continue end
		if not seen[id] then
			table.insert(uniqueOutputs, output)
			seen[id] = true
		else
			if LogConfig.shouldLogFlow() then print("[MultiSocketSameDownstream] node=" .. tostring(self.id) .. " downstream=" .. tostring(id)) end
		end
	end
	return uniqueOutputs
end

local function isConnectedDownstream(self, targetNode)
	if not targetNode or not self._outputs then return false end
	local uniqueOutputs = getUniqueOutputs(self)
	for _, out in ipairs(uniqueOutputs) do
		if out and out.node == targetNode then return true end
	end
	return false
end

local function firstReady(self)
	if not self or not self._queue then return nil end
	local first = self._queue[1]
	if not first then return nil end
	local enterTime = (type(first) == "table" and first.enterTime) or 0
	local travelTime = self._travelTime or 0
	if (self._simTime or 0) >= enterTime + travelTime then
		return first
	end
	return nil
end

function TransportNode.new(options)
	options = options or {}
	local self = Node.new("Transport")
	setmetatable(self, TransportNode)
	self.flowType = "TransportNode"
	self._queue = {}
	self._capacity = options.capacity or 100
	self._flowRate = options.flowRate or 2
	self._accumulator = 0
	self._travelTime = options.travelTime or 0
	self._simTime = 0
	self._nextInputIndex = 1
	self._model = options.model
	self._lastItemTime = 0
	self._willHaveSpaceThisTick = false
	return self
end

function TransportNode:prepareUpdate(dt: number)
	local queue = self._queue
	local first = (queue and queue[1])
	local enterTime = (first and type(first) == "table" and first.enterTime) or 0
	local travelTime = self._travelTime or 0
	local hasItemReady = (first ~= nil and (self._simTime or 0) >= enterTime + travelTime)
	local hasDownstream = (self._outputs and #self._outputs > 0)
	self._willHaveSpaceThisTick = (hasItemReady and hasDownstream)
end

function TransportNode:setSimTime(t: number)
	self._simTime = t
end

function TransportNode:canAccept(itemId: string, amount: number?): boolean
	local amt = (amount == nil or amount < 1) and 1 or amount
	if not self._queue or (#self._queue + amt) <= self._capacity then return true end
	if self._willHaveSpaceThisTick ~= true then return false end
	return (#self._queue + amt) <= self._capacity
end

function TransportNode:tryTakeItem(requestingNode)
	if not isConnectedDownstream(self, requestingNode) then return nil, nil, nil, nil end
	local ready = firstReady(self)
	if not ready then return nil, nil, nil, nil end
	table.remove(self._queue, 1)
	self._itemsInTransit = (self._itemsInTransit or 0) + 1
	local readyTime = (ready.enterTime or 0) + self._travelTime
	self._lastItemTime = self._simTime
	local traceId = (type(ready) == "table" and ready.traceId) or nil
	local amount = (type(ready) == "table" and ready.amount) or 1
	return ready.itemId, readyTime, traceId, amount
end

function TransportNode:peekItem()
	local ready = firstReady(self)
	if not ready then return nil end
	return { itemId = ready.itemId }
end

function TransportNode:putBack(itemId: string, time: number?, amount: number?)
	self._itemsInTransit = (self._itemsInTransit or 0) - 1
	if self._itemsInTransit and self._itemsInTransit < 0 then
		LogConfig.logFlow("[TransitMismatch] node=" .. tostring(self.id) .. " inTransit=" .. tostring(self._itemsInTransit))
	end
	table.insert(self._queue, 1, { itemId = itemId, enterTime = 0, amount = amount or 1 })
end

function TransportNode:onUpdate(dt: number)
	if #(self._inputs or {}) == 0 and #(self._outputs or {}) > 0 and not self._warnedNoInput then
		self._warnedNoInput = true
		if LogConfig.shouldLogFlow() then warn("[Flow] Transport has no upstream.") end
	end
	-- Conveyors are active pullers: always pull from upstream when we have input capacity.
	-- (No "no outputs then return" here – so items can flow onto the last segment and be visible.)
	self._blocked = false
	self._accumulator = self._accumulator + (dt * (self._flowRate or 0))
	local inputs = self._inputs or {}
	-- Dedupe by upstream node id: first occurrence only (no round-robin between same node).
	local uniqueInputs = {}
	local seen = {}
	for _, input in ipairs(inputs) do
		local id = input and input.id or nil
		if not id then continue end
		if seen[id] then
			if LogConfig.shouldLogFlow() then print("[MultiSocketSameUpstream] node=" .. tostring(self.id) .. " upstream=" .. tostring(id)) end
		else
			seen[id] = true
			table.insert(uniqueInputs, input)
		end
	end
	local n = #uniqueInputs
	if n == 0 then return end
	local allowOneOver = (self._willHaveSpaceThisTick == true)
	while self._accumulator >= 1 and (#self._queue < self._capacity or (allowOneOver and #self._queue <= self._capacity)) do
		local pulled = false
		for i = 1, n do
			if #self._queue > self._capacity then break end
			if #self._queue >= self._capacity and not allowOneOver then break end
			local idx = ((self._nextInputIndex + i - 2) % n) + 1
			local upstream = uniqueInputs[idx]
			local peek = upstream.peekItem and upstream:peekItem()
			if not peek then continue end
			local invBefore = nil
			if LogConfig.isPullTraceWindowActive(self.id) then invBefore = (self.getAvailableCount and self:getAvailableCount()) or 0 end
			local itemId, time, traceId, amount = upstream:tryTakeItem(self)
			local amt = amount or 1
			if itemId and self:canAccept(itemId, amt) then
				if n > 1 and self._lastUpstreamIdUsed and upstream and upstream.id and self._lastUpstreamIdUsed ~= upstream.id then
					LogConfig.logFlow("[UpstreamSwitch] node=" .. tostring(self.id) .. " from=" .. tostring(self._lastUpstreamIdUsed) .. " to=" .. tostring(upstream.id))
				end
				self._lastUpstreamIdUsed = upstream and upstream.id or nil
				local entry = { itemId = itemId, enterTime = self._simTime, amount = amt }
				if traceId then entry.traceId = traceId end
				table.insert(self._queue, entry)
				self._lastActivity = self._simTime
				self._nextInputIndex = (idx % n) + 1
				self._accumulator = self._accumulator - 1
				pulled = true
				if self._eventBus then
					local payload = { itemId = itemId, fromNode = upstream, toNode = self, time = time or self._simTime }
					if traceId then payload.traceId = traceId end
					self._eventBus:emit("ItemTransferred", payload)
				end
				if LogConfig.isPullTraceWindowActive(self.id) and invBefore ~= nil then
					LogConfig.logFlow("[PullTrace] node=" .. tostring(self.id) .. " upstreamPullResult=" .. tostring(itemId) .. " inventoryBefore=" .. tostring(invBefore) .. " inventoryAfter=" .. tostring((self.getAvailableCount and self:getAvailableCount()) or 0))
				end
				break
			elseif itemId then
				if upstream.putBack then upstream:putBack(itemId, time, amount) end
				if LogConfig.isPullTraceWindowActive(self.id) and invBefore ~= nil then
					LogConfig.logFlow("[PullTrace] node=" .. tostring(self.id) .. " upstreamPullResult=" .. tostring(itemId) .. " (rejected) inventoryBefore=" .. tostring(invBefore) .. " inventoryAfter=" .. tostring((self.getAvailableCount and self:getAvailableCount()) or 0))
				end
			end
		end
		if not pulled then break end
	end
	if self._willHaveSpaceThisTick ~= nil then self._willHaveSpaceThisTick = false end
end

function TransportNode:isActive(): boolean
	if #self._queue > 0 then return true end
	if self._blocked then return true end
	if #(self._inputs or {}) > 0 then return true end
	return Node.isActive(self)
end

function TransportNode:getAvailableCount(): number
	local n = 0
	for _, e in ipairs(self._queue or {}) do
		if self._simTime >= (e.enterTime or 0) + self._travelTime then
			n = n + 1
		else
			break
		end
	end
	return n
end

function TransportNode:hasRecentActivity(window)
	return (self._simTime - (self._lastItemTime or 0)) < (window or 1)
end

-- Visual sync: return queue entries with progress (0–1) basert på (simTime - enterTime) / travelTime.
function TransportNode:getQueueWithProgress(): { { itemId: string, enterTime: number, progress: number, amount: number?, traceId: string? } }
	local out = {}
	local simTime = self._simTime or 0
	local travelTime = (self._travelTime or 0) > 0 and self._travelTime or 1
	for _, e in ipairs(self._queue or {}) do
		local enterTime = (type(e) == "table" and e.enterTime) or 0
		local progress = math.clamp((simTime - enterTime) / travelTime, 0, 1)
		table.insert(out, {
			itemId = e.itemId or "",
			enterTime = enterTime,
			progress = progress,
			amount = (type(e) == "table" and e.amount) or 1,
			traceId = (type(e) == "table" and e.traceId) or nil,
		})
	end
	return out
end

function TransportNode:getDebugText(): string
	local qLen = self._queue and #self._queue or 0
	local cap = self._capacity or 1
	local byType = {}
	for _, e in ipairs(self._queue or {}) do
		local id = e.itemId or "?"
		byType[id] = (byType[id] or 0) + (e.amount or 1)
	end
	return string.format("[TRANSPORT] %d/%d | %s", qLen, cap, Node.formatItems(byType))
end

return TransportNode
