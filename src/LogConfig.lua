--[[
	LogConfig - Central log level and frame-based dedup.
	quiet   → only fatal errors
	runtime → runtime flow signals + one-line RebuildSummary (rate limited)
	debug   → runtime + rebuild/invariant single-line
	trace   → everything (verbose rebuild, per-node, etc.)
]]

local LogConfig = {}

LogConfig.LOG_LEVEL = "runtime"
LogConfig._frameSeenLogs = {}
LogConfig._pullTraceWindowUntil = {}
local PULL_TRACE_WINDOW_DURATION = 0.2
function LogConfig.activatePullTraceWindow(nodeId)
	if nodeId == nil then return end
	LogConfig._pullTraceWindowUntil[nodeId] = (type(tick) == "function" and tick() or 0) + PULL_TRACE_WINDOW_DURATION
end
function LogConfig.isPullTraceWindowActive(nodeId)
	if nodeId == nil then return false end
	local t = type(tick) == "function" and tick() or 0
	return (LogConfig._pullTraceWindowUntil[nodeId] or 0) > t
end

function LogConfig.advanceFrame()
	LogConfig._frameSeenLogs = {}
end

function LogConfig.shouldLogRebuildVerbose()
	local L = LogConfig.LOG_LEVEL
	return L == "trace"
end

function LogConfig.shouldLogRebuildSummary()
	local L = LogConfig.LOG_LEVEL
	return L == "runtime" or L == "debug" or L == "trace"
end

function LogConfig.shouldLogFlow()
	local L = LogConfig.LOG_LEVEL
	return L ~= "quiet" and (L == "runtime" or L == "debug" or L == "trace")
end

function LogConfig.logDedup(msg)
	if msg == nil or msg == "" then return end
	if LogConfig._frameSeenLogs[msg] then return end
	LogConfig._frameSeenLogs[msg] = true
	print(msg)
end

function LogConfig.logFlow(msg)
	if not LogConfig.shouldLogFlow() then return end
	LogConfig.logDedup(msg)
end

-- Single-line upstream/downstream snapshot for cause-chain logging (no logic change).
function LogConfig.buildFlowSnapshot(node)
	if not node then return "node=? (no ref)" end
	local inputs = node._inputs or {}
	local outputs = node._outputs or {}
	local upIds = {}
	for _, n in ipairs(inputs) do table.insert(upIds, (n and n.id) and tostring(n.id) or "?") end
	local downIds = {}
	for _, out in ipairs(outputs) do
		local n = out and out.node
		table.insert(downIds, (n and n.id) and tostring(n.id) or "?")
	end
	local inv = 0
	if node.getAvailableCount and type(node.getAvailableCount) == "function" then
		inv = node:getAvailableCount() or 0
	end
	return "node=" .. tostring(node.id) .. " inputs=" .. tostring(#inputs) .. " outputs=" .. tostring(#outputs) .. " inventory=" .. tostring(inv) .. " upstream=[" .. table.concat(upIds, ",") .. "] downstream=[" .. table.concat(downIds, ",") .. "]"
end

return LogConfig
