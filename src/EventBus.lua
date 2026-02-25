--[[
	EventBus - Enkelt event-system for factory flow.
	EventBus:on(eventName, callback)
	EventBus:emit(eventName, data)

	Events (for external visuals / integrations):
	- NodeStateChanged: { nodes } - after Flow.update
	- ItemTransferred: { itemId, fromNode, toNode, time } - when an item moves between nodes (e.g. conveyor → next)
]]

local EventBus = {}
EventBus.__index = EventBus

function EventBus.new()
	local self = setmetatable({}, EventBus)
	self._listeners = {} -- [eventName] = { callback1, callback2, ... }
	return self
end

function EventBus:on(eventName: string, callback: (data: any) -> ())
	if not self._listeners[eventName] then
		self._listeners[eventName] = {}
	end
	table.insert(self._listeners[eventName], callback)
end

function EventBus:emit(eventName: string, data: any?)
	local list = self._listeners[eventName]
	if not list then
		return
	end
	for _, callback in ipairs(list) do
		callback(data)
	end
end

return EventBus
