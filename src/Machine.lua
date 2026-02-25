--[[
	Machine - A machine that produces items and sends events via EventBus.
	Machine.new(name, eventBus)
	machine:produce(itemName)
]]

local Machine = {}
Machine.__index = Machine

function Machine.new(name: string, eventBus)
	local self = setmetatable({}, Machine)
	self._name = name
	self._eventBus = eventBus
	return self
end

function Machine:produce(itemName: string)
	-- Item created; emitted via EventBus
	self._eventBus:emit("ITEM_CREATED", {
		itemName = itemName,
		machineName = self._name,
	})
end

return Machine
