--[[
	Flow.SinkNode - Dedikert sluk: tar imot varer fra alle upstreams og "sletter" dem (teller _totalDestroyed).
	Arver fra Node. canAccept alltid true. onUpdate: pull fra alle inputs så fort som mulig (akkumulator).
]]

local Node = require(script.Parent.Node)
local LogConfig = require(script.Parent.LogConfig)

local SinkNode = setmetatable({}, { __index = Node })
SinkNode.__index = SinkNode

function SinkNode.new(options)
	options = options or {}
	local self = Node.new("Sink")
	setmetatable(self, SinkNode)
	self.flowType = "SinkNode"
	self._totalDestroyed = 0
	self._simTime = 0
	self._pullRate = options.pullRate or 10
	self._accumulator = 0
	return self
end

function SinkNode:setSimTime(t: number)
	self._simTime = t
end

function SinkNode:canAccept(itemId: string, amount: number?): boolean
	return true
end

function SinkNode:onUpdate(dt: number)
	self._simTime = (self._simTime or 0) + dt
	self._accumulator = (self._accumulator or 0) + dt * (self._pullRate or 10)
	local inputs = self._inputs or {}
	local n = #inputs
	if n == 0 then return end
	while self._accumulator >= 1 and n > 0 do
		local pulled = false
		for i = 1, n do
			local upstream = inputs[i]
			if not upstream then continue end
			local itemId, time, traceId, amount = nil, nil, nil, nil
			if upstream.peekItem then
				local peek = upstream:peekItem()
				if peek and peek.itemId then
					itemId, time, traceId, amount = upstream:tryTakeItem(self)
				end
			else
				itemId, time, traceId, amount = upstream:tryTakeItem(self)
			end
			if itemId then
				local amt = amount or 1
				LogConfig.logFlow("[ItemDestroyed] item = " .. tostring(itemId) .. " lastTarget = " .. tostring(self.id))
				self._totalDestroyed = (self._totalDestroyed or 0) + amt
				self._lastActivity = time or self._simTime
				self._accumulator = self._accumulator - 1
				pulled = true
				if self._eventBus then
					local payload = { itemId = itemId, fromNode = upstream, toNode = self, time = time or self._simTime }
					if traceId then payload.traceId = traceId end
					self._eventBus:emit("ItemTransferred", payload)
				end
				break
			end
		end
		if not pulled then break end
	end
end

function SinkNode:getTotalDestroyed(): number
	return self._totalDestroyed or 0
end

function SinkNode:isActive(): boolean
	if (self._inputs and #self._inputs > 0) then return true end
	return Node.isActive(self)
end

function SinkNode:getAvailableCount(): number
	return 0
end

function SinkNode:getDebugText(): string
	return string.format("[SINK] destroyed=%d", self._totalDestroyed or 0)
end

return SinkNode
