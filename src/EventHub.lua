--[[
	EventHub - Lightweight event dispatcher for developer API.
	Engine can emit; developers subscribe. No dependency on engine internals.
]]

local EventHub = {}
EventHub._listeners = {} -- [eventName] = { callback1, callback2, ... }
EventHub._verbose = false

local IMPORTANT_EVENTS = {
	nodePlaced = true, nodeRemoved = true,
	connectionAdded = true, connectionRemoved = true, connectionsUpdated = true,
	autoConnect = true,
	recipeSet = true, attributesChanged = true,
}

function EventHub.setVerbose(on)
	EventHub._verbose = on
	print("[API EVT] Verbose logging " .. (on and "ON" or "OFF"))
end

function EventHub.subscribe(eventName, callback)
	if not eventName or type(callback) ~= "function" then return end
	if not EventHub._listeners[eventName] then
		EventHub._listeners[eventName] = {}
	end
	table.insert(EventHub._listeners[eventName], callback)
end

local function buildDetail(data)
	if type(data) ~= "table" then return "" end
	local detail = ""
	if data.node and type(data.node) == "table" and data.node.id then
		detail = " | NodeId: " .. tostring(data.node.id)
	elseif data.nodeId then
		detail = " | NodeId: " .. tostring(data.nodeId)
	end
	if data.fromNodeId then
		detail = detail .. " | " .. tostring(data.fromNodeId) .. " -> " .. tostring(data.toNodeId)
	end
	if data.count ~= nil then
		detail = detail .. " | Count: " .. tostring(data.count)
	end
	if data.source then
		detail = detail .. " | Source: " .. tostring(data.source)
	end
	if data.itemId then
		detail = detail .. " | Item: " .. tostring(data.itemId)
	end
	return detail
end

function EventHub.emit(eventName, data)
	if EventHub._verbose or IMPORTANT_EVENTS[eventName] then
		print("[API EVT] " .. eventName .. buildDetail(data))
	end
	local list = EventHub._listeners[eventName]
	if not list then return end
	for _, callback in ipairs(list) do
		callback(data)
	end
end

-- Remove all listeners (used during engine reset).
function EventHub.clear()
	EventHub._listeners = {}
end

return EventHub
