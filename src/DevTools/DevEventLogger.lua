--[[
	DevEventLogger - DEV TOOL. Subscribes to FactoryAPI events and prints readable logs.
	Respects LogConfig.LOG_LEVEL: runtime = nodeBlocked, flowResumed, routingDecision (anomaly); trace = everything.
]]

local TRACE_PRINT_AFTER_STEPS = 20

local function tracePrefix(traceId)
	if not traceId or type(traceId) ~= "string" then return "" end
	return "[TRACE " .. traceId .. "] "
end

local DevEventLogger = {}

function DevEventLogger.start()
	local FactoryAPI = require(script.Parent.Parent.FactoryAPI)
	local LogConfig = require(script.Parent.Parent.LogConfig)
	local chains = {}
	local function traceOnly() return LogConfig.LOG_LEVEL == "trace" end

	FactoryAPI.on("itemProduced", function(data)
		if not data then return end
		if data.traceId then
			chains[data.traceId] = { origin = data.nodeId or "?", steps = {} }
		end
		if not traceOnly() then return end
		local itemId = data.itemId or "?"
		local nodeId = data.nodeId or "?"
		if data.traceId then
			print(tracePrefix(data.traceId) .. itemId .. " | itemProduced | " .. nodeId)
		else
			print("[FactoryEvent] itemProduced:", itemId, "at node", nodeId)
		end
	end)

	FactoryAPI.on("itemMoved", function(data)
		if not data then return end
		local fromId = data.fromNodeId or "?"
		local toId = data.toNodeId or "?"
		local itemId = data.itemId or "?"
		if data.traceId then
			local chain = chains[data.traceId]
			if chain then
				table.insert(chain.steps, { from = fromId, to = toId })
				if #chain.steps >= TRACE_PRINT_AFTER_STEPS then
					if traceOnly() then
						local pre = tracePrefix(data.traceId)
						print(pre .. "--- trace summary (after " .. TRACE_PRINT_AFTER_STEPS .. " steps) ---")
						print(pre .. "origin: " .. chain.origin)
						for _, s in ipairs(chain.steps) do print(pre .. s.from .. " → " .. s.to) end
					end
					chains[data.traceId] = nil
				end
			end
		end
		if not traceOnly() then return end
		if data.traceId then
			print(tracePrefix(data.traceId) .. itemId .. " | itemMoved | " .. fromId .. " → " .. toId)
		else
			print("[FactoryEvent] itemMoved:", itemId, "from", fromId, "to", toId)
		end
	end)

	FactoryAPI.on("inventoryChanged", function(data)
		if not data or not traceOnly() then return end
		print("[FactoryEvent] inventoryChanged:", data.nodeId or "?", "count =", data.inventoryCount)
	end)

	FactoryAPI.on("nodeStateChanged", function(data)
		if not data or not data.nodes or not traceOnly() then return end
		for id, node in pairs(data.nodes) do
			local state = (node and node.state) or "?"
			print("[FactoryEvent] nodeStateChanged:", id, "state =", state)
		end
	end)

	FactoryAPI.on("flowConnected", function(data)
		if not data or not traceOnly() then return end
		local fromId = data.fromNodeId or "?"
		local toId = data.toNodeId or "?"
		print("[FactoryEvent] flowConnected: from", fromId, "to", toId)
	end)

	FactoryAPI.on("worldSnapshot", function(data)
		if not data or not data.nodes or not traceOnly() then return end
		local nodes = data.nodes
		local count = type(nodes) == "table" and #nodes or 0
		local connCount = (data.connections and type(data.connections) == "table") and #data.connections or 0
		print("[FactoryEvent] worldSnapshot: " .. count .. " nodes (initial state), " .. connCount .. " connections")
		for i = 1, count do
			local n = nodes[i]
			if n then
				local posStr = "noPos"
				local pos = n.worldPosition or n.position
				if pos and type(pos) == "table" and pos.x ~= nil and pos.y ~= nil and pos.z ~= nil then
					posStr = tostring(pos.x) .. "," .. tostring(pos.y) .. "," .. tostring(pos.z)
				end
				local attrsCount = 0
				if n.attributes and type(n.attributes) == "table" then
					for _ in pairs(n.attributes) do attrsCount = attrsCount + 1 end
				end
				local invSize = 0
				if n.inventory and type(n.inventory) == "table" then
					for _, c in pairs(n.inventory) do invSize = invSize + (tonumber(c) or 0) end
				end
				print("[SnapshotDebug]", n.nodeId or "?", n.nodeType or "?", posStr, "attributesCount", attrsCount, "inventorySize", invSize)
			end
		end
		for i = 1, math.min(3, count) do
			local n = nodes[i]
			if n then
				local posStr = "noPos"
				local pos = n.worldPosition or n.position
				if pos and type(pos) == "table" and pos.x ~= nil and pos.y ~= nil and pos.z ~= nil then
					posStr = tostring(pos.x) .. "," .. tostring(pos.y) .. "," .. tostring(pos.z)
				end
				print("[SnapshotPreview]", n.nodeId or "?", n.nodeType or "?", posStr)
			end
		end
	end)

	FactoryAPI.on("nodePlaced", function(data)
		if not data or not traceOnly() then return end
		local id = data.nodeId or (data.node and data.node.id) or data.id or "?"
		print("[FactoryEvent] nodePlaced:", id)
	end)

	FactoryAPI.on("nodeRemoved", function(data)
		if not data or not traceOnly() then return end
		local id = data.nodeId or (data.node and data.node.id) or data.id or "?"
		print("[FactoryEvent] nodeRemoved:", id)
	end)

	FactoryAPI.on("recipeSet", function(data)
		if not data or not traceOnly() then return end
		print("[FactoryEvent] recipeSet:", data.nodeId or "?", "recipe =", data.recipeId)
	end)

	FactoryAPI.on("nodeStarved", function(data)
		if not data or not traceOnly() then return end
		print("[FactoryEvent] nodeStarved:", data.nodeId or "?")
	end)

	FactoryAPI.on("nodeBlocked", function(data)
		if not data then return end
		local msg = "[FactoryEvent] nodeBlocked: " .. tostring(data.nodeId or "?")
		local node = nil
		if data.nodeId and FactoryAPI._flow and type(FactoryAPI._flow.getNodes) == "function" then
			local nodes = FactoryAPI._flow.getNodes()
			node = nodes and nodes[data.nodeId]
		end
		if node then msg = msg .. " cause=" .. LogConfig.buildFlowSnapshot(node) end
		LogConfig.logFlow(msg)
	end)

	FactoryAPI.on("flowResumed", function(data)
		if not data then return end
		LogConfig.logFlow("[FactoryEvent] flowResumed: " .. tostring(data.nodeId or "?"))
	end)

	-- routingDecision: log ONLY when reason != "normal" (anomaly / fallback).
	FactoryAPI.on("routingDecision", function(data)
		if not data then return end
		local reason = data.reason or "normal"
		if reason == "normal" then return end
		LogConfig.logFlow("[FactoryEvent] routingDecision: " .. tostring(data.itemId or "?") .. " at " .. tostring(data.nodeId or "?") .. " → " .. tostring(data.chosenOutput or "?") .. " reason = " .. tostring(reason))
		if data.routingDebug and type(data.routingDebug) == "table" and traceOnly() then
			local d = data.routingDebug
			local candStr = (d.candidates and type(d.candidates) == "table") and table.concat(d.candidates, ",") or ""
			print("[FactoryEvent] routingDebug: candidates =", candStr, "chosen =", tostring(d.chosen or "?"), "blocked =", (d.blocked and type(d.blocked) == "table") and table.concat(d.blocked, ",") or "-")
		end
	end)

	print("[DevEventLogger] Subscribed to FactoryAPI events")
	-- Single initial world snapshot so dev tools can reconstruct the world
	if FactoryAPI.emitWorldSnapshot then
		FactoryAPI.emitWorldSnapshot()
	end
end

return DevEventLogger
