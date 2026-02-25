--[[
	EventHub - Lightweight event dispatcher for developer API.
	Engine can emit; developers subscribe. No dependency on engine internals.
]]

local EventHub = {}
EventHub._listeners = {} -- [eventName] = { callback1, callback2, ... }

function EventHub.subscribe(eventName, callback)
	if not eventName or type(callback) ~= "function" then return end
	if not EventHub._listeners[eventName] then
		EventHub._listeners[eventName] = {}
	end
	table.insert(EventHub._listeners[eventName], callback)
end

function EventHub.emit(eventName, data)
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
