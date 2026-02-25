--[[
	EngineInspector - Read-only real-time engine state inspector.
	Uses ONLY FactoryAPI.getWorldSnapshot(). Never modifies engine state or references workspace.
]]

local FactoryAPI = require(script.Parent.Parent.FactoryAPI)

local Inspector = {}
local latestSnapshot = nil

function Inspector.getSnapshot()
	return latestSnapshot
end

task.spawn(function()
	while true do
		local res = FactoryAPI.getWorldSnapshot()
		if res and res.success then
			latestSnapshot = res.data
		end
		task.wait(0.5)
	end
end)

return Inspector
