--[[
	Flow.RoutingNode - Erstatter Splitter og Merger. Én klasse som oppfører seg som:
	- Splitter (1 inn, mange ut): round-robin utganger, filter per output (ITEM/ANY/NONE).
	- Merger (mange inn, 1 ut): round-robin fra innganger, én utgang.
	Mode bestemmes av tilkoblinger: #inputs <= 1 og #outputs > 1 → Splitter; #inputs > 1 og #outputs <= 1 → Merger.
	prepareUpdate + _willHaveSpaceThisTick for sirkulære grafer.
]]

local Node = require(script.Parent.Node)
local EventHub = require(script.Parent.EventHub)
local LogConfig = require(script.Parent.LogConfig)

local RoutingNode = setmetatable({}, { __index = Node })
RoutingNode.__index = RoutingNode

RoutingNode.FILTER_ANY = "ANY"
RoutingNode.FILTER_NONE = "NONE"

local function isSplitterMode(self)
	local ins = self._inputs and #self._inputs or 0
	local outs = self._outputs and #self._outputs or 0
	return ins <= 1 and outs > 1
end

local function isMergerMode(self)
	local ins = self._inputs and #self._inputs or 0
	local outs = self._outputs and #self._outputs or 0
	return ins > 1 and outs <= 1
end

function RoutingNode.new()
	local self = Node.new("Routing")
	setmetatable(self, RoutingNode)
	self.flowType = "RoutingNode"
	self._nextInputIndex = 1
	self._nextOutputIndex = 1
	self._outputFilters = {}
	self._defaultFilters = nil
	self._lastUpstream = nil
	self._willHaveSpaceThisTick = false
	self._warnedNoInput = false
	self._overflowOutputs = {}
	self._warnedNoOutput = false
	return self
end

function RoutingNode:setOverflow(outputNode, isOverflow: boolean)
	if outputNode == nil then return end
	if isOverflow then
		self._overflowOutputs[outputNode] = true
	else
		self._overflowOutputs[outputNode] = nil
	end
end

function RoutingNode:prepareUpdate(dt: number)
	local hasInputs = (self._inputs and #self._inputs > 0)
	local hasDownstream = (self._outputs and #self._outputs > 0)
	self._willHaveSpaceThisTick = (hasInputs and hasDownstream)
	if isMergerMode(self) and hasInputs and not hasDownstream and not self._warnedNoOutput then
		self._warnedNoOutput = true
		warn("[Flow] Merger (node " .. tostring(self.id) .. ") has no downstream. Connect its OutputSocket within 1.5 studs to a conveyor or machine – otherwise the merger never pulls and everything backs up.")
	end
end

function RoutingNode:setFilter(outputNode, itemId)
	if outputNode == nil then return end
	if itemId == nil then
		self._outputFilters[outputNode] = nil
	else
		self._outputFilters[outputNode] = tostring(itemId)
	end
end

function RoutingNode:getFilterConfig()
	local copy = {}
	for node, itemId in pairs(self._outputFilters or {}) do
		if node and node.id then
			copy[node.id] = itemId
		end
	end
	return copy
end

-- Build unique outputs by downstream node id (first occurrence); assert on duplicate.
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
			print("[MultiSocketSameDownstream] node=" .. tostring(self.id) .. " downstream=" .. tostring(id))
		end
	end
	return uniqueOutputs
end

-- Normaliser filter/itemId for sammenligning (trim + lowercase) så "IronBar" matcher "ironbar" / " IronBar ".
local function filterMatchesItem(filterVal, itemId)
	if filterVal == nil or itemId == nil then return false end
	local a = tostring(filterVal):gsub("^%s+", ""):gsub("%s+$", ""):lower()
	local b = tostring(itemId):gsub("^%s+", ""):gsub("%s+$", ""):lower()
	return a == b
end

-- Splitter: hvilke outputs kan motta denne itemId?
local function getEligibleOutputSet(self, peekId, outputsOverride)
	local outputs = outputsOverride or getUniqueOutputs(self)
	local filters = self._outputFilters
	local defaults = self._defaultFilters
	local itemMatch = {}
	for i, outEntry in ipairs(outputs) do
		local node = outEntry and outEntry.node
		if not node then continue end
		local f = filters[node]
		if f == nil and defaults then
			local slot = outEntry.filterSlot or i
			f = defaults[slot] or defaults[i]
		end
		if f ~= self.FILTER_NONE and f ~= nil and f ~= self.FILTER_ANY and filterMatchesItem(f, peekId) then
			table.insert(itemMatch, node)
		end
	end
	if #itemMatch > 0 then return itemMatch end
	local anyOutputs = {}
	for i, outEntry in ipairs(outputs) do
		local node = outEntry and outEntry.node
		if not node then continue end
		local f = filters[node]
		if f == nil and defaults then
			local slot = outEntry.filterSlot or i
			f = defaults[slot] or defaults[i]
		end
		if f ~= self.FILTER_NONE and (f == self.FILTER_ANY or f == nil) then
			table.insert(anyOutputs, node)
		end
	end
	return anyOutputs
end

local function isConnectedDownstream(self, targetNode)
	if not targetNode or not self._outputs then return false end
	local uniqueOutputs = getUniqueOutputs(self)
	for _, out in ipairs(uniqueOutputs) do
		if out and out.node == targetNode then return true end
	end
	return false
end

local function isOutputEligibleForItem(self, requestingNode, peekId)
	local eligible = getEligibleOutputSet(self, peekId)
	for _, node in ipairs(eligible) do
		if node == requestingNode then return true end
	end
	return false
end

local function peekNextItem(self)
	local inputs = self._inputs or {}
	local n = #inputs
	if n == 0 then return nil end
	for i = 1, n do
		local idx = ((self._nextInputIndex + i - 2) % n) + 1
		local upstream = inputs[idx]
		if upstream and upstream.peekItem then
			local peek = upstream:peekItem()
			if peek and peek.itemId then return peek.itemId end
		end
	end
	return nil
end

local function pullOneFromUpstream(self)
	local outputs = self._outputs
	if not outputs or #outputs == 0 then
		return nil, nil, nil, nil
	end
	local inputs = self._inputs or {}
	if #inputs == 0 then
		if #(self._outputs or {}) > 0 and not self._warnedNoInput then
			self._warnedNoInput = true
			warn("[Flow] RoutingNode has no upstream. Connect Transport/Processor OutputSocket within 1.5 studs.")
		end
		return nil, nil, nil, nil
	end
	-- Dedupe by upstream node id: first occurrence only (no round-robin between same node).
	local uniqueInputs = {}
	local seen = {}
	for _, input in ipairs(inputs) do
		local id = input and input.id or nil
		if not id then continue end
		if seen[id] then
			print("[MultiSocketSameUpstream] node=" .. tostring(self.id) .. " upstream=" .. tostring(id))
		else
			seen[id] = true
			table.insert(uniqueInputs, input)
		end
	end
	local n = #uniqueInputs
	if n == 0 then return nil, nil, nil, nil end
	for i = 1, n do
		local idx = ((self._nextInputIndex + i - 2) % n) + 1
		local upstream = uniqueInputs[idx]
		local itemId, time, traceId, amount = upstream:tryTakeItem(self)
		if itemId then
			if n > 1 and self._lastUpstreamIdUsed and upstream and upstream.id and self._lastUpstreamIdUsed ~= upstream.id then
				LogConfig.logFlow("[UpstreamSwitch] node=" .. tostring(self.id) .. " from=" .. tostring(self._lastUpstreamIdUsed) .. " to=" .. tostring(upstream.id))
			end
			self._nextInputIndex = (idx % n) + 1
			self._lastUpstreamIdUsed = upstream and upstream.id or nil
			self._lastActivity = time or 0
			if self._eventBus then
				local payload = { itemId = itemId, fromNode = upstream, toNode = self, time = time or 0 }
				if traceId then payload.traceId = traceId end
				self._eventBus:emit("ItemTransferred", payload)
			end
			return itemId, time or 0, upstream, traceId, amount or 1
		end
	end
	return nil, nil, nil, nil, nil
end

function RoutingNode:canAccept(itemId: string, amount: number?): boolean
	return true
end

function RoutingNode:peekItem()
	if isMergerMode(self) then
		local inputs = self._inputs or {}
		local uniqueInputs = {}
		local seen = {}
		for _, input in ipairs(inputs) do
			local id = input and input.id or nil
			if id and not seen[id] then seen[id] = true table.insert(uniqueInputs, input) end
		end
		local n = #uniqueInputs
		if n == 0 then return nil end
		for i = 1, n do
			local idx = ((self._nextInputIndex + i - 2) % n) + 1
			local upstream = uniqueInputs[idx]
			if upstream and upstream.peekItem then
				local peek = upstream:peekItem()
				if peek and peek.itemId then return peek end
			end
		end
		return nil
	end
	local peekId = peekNextItem(self)
	if peekId then return { itemId = peekId } end
	return nil
end

function RoutingNode:tryTakeItem(requestingNode)
	if not requestingNode or not isConnectedDownstream(self, requestingNode) then return nil, nil, nil, nil end
	local outputs = self._outputs or {}
	local uniqueOutputs = getUniqueOutputs(self)
	local inputs = self._inputs or {}
	if #uniqueOutputs == 0 then return nil, nil, nil, nil end

	-- Merger: mange inn, 1 ut – round-robin fra inputs
	if isMergerMode(self) then
		local n = #inputs
		if n == 0 then
			if not self._warnedNoInput then
				self._warnedNoInput = true
				warn("[Flow] Merger (node " .. tostring(self.id) .. ") has no upstream. Connect conveyors/machines OutputSockets within 1.5 studs of the merger's InputSockets.")
			end
			return nil, nil, nil, nil
		end
		for i = 1, n do
			local idx = ((self._nextInputIndex + i - 2) % n) + 1
			local upstream = inputs[idx]
			local itemId, time, traceId, amount = upstream:tryTakeItem(self)
			if itemId then
				self._nextInputIndex = (idx % n) + 1
				self._lastActivity = time or 0
				if self._eventBus then
					local payload = { itemId = itemId, fromNode = upstream, toNode = self, time = time or 0 }
					if traceId then payload.traceId = traceId end
					self._eventBus:emit("ItemTransferred", payload)
				end
				local reason = "singleOutput"
				EventHub.emit("routingDecision", {
					nodeId = self.id,
					nodeType = self.flowType,
					itemId = itemId,
					chosenOutput = requestingNode.id,
					reason = reason,
				})
				LogConfig.logFlow("[TransferAttempt] item = " .. tostring(itemId) .. " fromNode = " .. tostring(self.id) .. " toNode = " .. tostring(requestingNode and requestingNode.id or "?") .. " reason = " .. tostring(reason) .. " cause=" .. LogConfig.buildFlowSnapshot(requestingNode))
				return itemId, time, traceId, amount or 1
			end
		end
		return nil, nil, nil, nil
	end

	-- Splitter: 1 inn, mange ut – filter + round-robin (use uniqueOutputs)
	if not self._splitterDiagDone and #uniqueOutputs > 1 then
		self._splitterDiagDone = true
		local parts = {}
		for i, outEntry in ipairs(uniqueOutputs) do
			local node = outEntry and outEntry.node
			local f = self._outputFilters[node]
			if f == nil and self._defaultFilters then
				local slot = outEntry.filterSlot or i
				f = self._defaultFilters[slot] or self._defaultFilters[i]
			end
			local socketName = outEntry.socketName or "?"
		table.insert(parts, string.format("out%d=%s slot=%s socket=%s filter=%s", i, tostring(node and node.id or "?"), tostring(outEntry.filterSlot), tostring(socketName), tostring(f)))
		end
		local defParts = {}
		if self._defaultFilters then
			for k, v in pairs(self._defaultFilters) do
				table.insert(defParts, tostring(k) .. "=" .. tostring(v))
			end
		end
		print(string.format("[SplitterDiag] node=%s outputs=%d %s defaults={%s}",
			tostring(self.id), #uniqueOutputs, table.concat(parts, " | "), table.concat(defParts, ", ")))
	end
	for i, outEntry in ipairs(uniqueOutputs) do
		if outEntry and outEntry.node == requestingNode then
			local filterSlot = outEntry.filterSlot
			if self._outputFilters[requestingNode] == nil and self._defaultFilters then
				local def = (filterSlot and self._defaultFilters[filterSlot]) or self._defaultFilters[i]
				if def then self._outputFilters[requestingNode] = def end
			end
			break
		end
	end
	local peekId = peekNextItem(self)
	if not peekId then return nil, nil, nil, nil end
	local filterVal = self._outputFilters[requestingNode]
	if filterVal == self.FILTER_NONE then return nil, nil, nil, nil end
	if not isOutputEligibleForItem(self, requestingNode, peekId) then return nil, nil, nil, nil end

	local overflowOutputs = self._overflowOutputs or {}
	local eligible = getEligibleOutputSet(self, peekId, uniqueOutputs)
	local anyNonOverflowCanAccept = false
	for _, node in ipairs(eligible) do
		if not overflowOutputs[node] and node.canAccept and node:canAccept(peekId, 1) then
			anyNonOverflowCanAccept = true
			break
		end
	end
	if overflowOutputs[requestingNode] and anyNonOverflowCanAccept then
		return nil, nil, nil, nil
	end

	local n = #uniqueOutputs
	if n == 0 then return nil, nil, nil, nil end
	-- Keep round-robin index valid for current unique output count (e.g. after dedup).
	self._nextOutputIndex = ((self._nextOutputIndex - 1) % n) + 1
	local isOnTurn = false
	for i = 1, n do
		local idx = ((self._nextOutputIndex + i - 2) % n) + 1
		local outEntry = uniqueOutputs[idx]
		if not outEntry or not outEntry.node then continue end
		local nodeEligible = false
		for _, en in ipairs(eligible) do
			if en == outEntry.node then nodeEligible = true break end
		end
		if not nodeEligible then continue end
		if outEntry.node == requestingNode then
			isOnTurn = true
			break
		end
		if outEntry.node.canAccept and outEntry.node:canAccept(peekId, 1) then
			isOnTurn = false
			break
		end
	end
	if not isOnTurn then return nil, nil, nil, nil end

	local itemId, time, fromUpstream, traceId, amount = pullOneFromUpstream(self)
	if not itemId then return nil, nil, nil, nil end
	if not isConnectedDownstream(self, requestingNode) then
		if fromUpstream and fromUpstream.putBack then fromUpstream:putBack(itemId, time, amount) end
		return nil, nil, nil, nil
	end

	if #eligible > 1 then
		for i = 1, n do
			local idx = ((self._nextOutputIndex + i - 2) % n) + 1
			local outEntry = uniqueOutputs[idx]
			if outEntry and outEntry.node == requestingNode then
				self._nextOutputIndex = (idx % n) + 1
				break
			end
		end
	end

	local reason = #eligible == 1 and "singleOutput" or (filterMatchesItem(filterVal, peekId) and "filterMatch") or (filterVal == self.FILTER_ANY or filterVal == nil) and "fallback" or "roundRobin"
	EventHub.emit("routingDecision", {
		nodeId = self.id,
		nodeType = self.flowType,
		itemId = itemId,
		chosenOutput = requestingNode and requestingNode.id or nil,
		reason = reason,
	})
	LogConfig.logFlow("[TransferAttempt] item = " .. tostring(itemId) .. " fromNode = " .. tostring(self.id) .. " toNode = " .. tostring(requestingNode and requestingNode.id or "?") .. " reason = " .. tostring(reason) .. " cause=" .. LogConfig.buildFlowSnapshot(requestingNode))
	self._lastUpstream = fromUpstream
	return itemId, time, traceId, amount or 1
end

function RoutingNode:putBack(itemId: string, time: number?, amount: number?)
	if self._lastUpstream and self._lastUpstream.putBack then
		self._lastUpstream:putBack(itemId, time, amount)
	end
end

function RoutingNode:onUpdate(dt: number)
end

function RoutingNode:isActive(): boolean
	if #(self._inputs or {}) > 0 then return true end
	return Node.isActive(self)
end

function RoutingNode:getAvailableCount(): number
	return 0
end

function RoutingNode:getDebugText(): string
	local ins = self._inputs and #self._inputs or 0
	local outs = self._outputs and #self._outputs or 0
	if isMergerMode(self) then
		local inCounts = {}
		local total = 0
		for _, up in ipairs(self._inputs or {}) do
			local n = up.getAvailableCount and up:getAvailableCount() or 0
			table.insert(inCounts, tostring(n))
			total = total + n
		end
		return "[ROUTE-MERGE] " .. (#inCounts > 0 and table.concat(inCounts, "+") or "0") .. " = " .. total
	end
	local slotLabels = { "R", "F", "L" }
	local filterParts = {}
	for i, outEntry in ipairs(self._outputs or {}) do
		local node = outEntry and outEntry.node
		local f = node and self._outputFilters[node] or (self._defaultFilters and self._defaultFilters[i])
		local label = slotLabels[i] or tostring(i)
		local fStr = (f == nil or f == self.FILTER_ANY) and "Any" or (f == self.FILTER_NONE and "Off") or f:gsub("Ingot$", ""):gsub("Bar$", ""):gsub("Ore$", "O")
		table.insert(filterParts, label .. ":" .. fStr)
	end
	local inTotal = 0
	for _, up in ipairs(self._inputs or {}) do
		inTotal = inTotal + (up.getAvailableCount and up:getAvailableCount() or 0)
	end
	return "[ROUTE-SPLIT] " .. (#filterParts > 0 and table.concat(filterParts, " ") or "no outputs") .. "\nIn: " .. inTotal .. " | RR: " .. (self._nextOutputIndex or 1)
end

return RoutingNode
