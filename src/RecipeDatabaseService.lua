--[[
	RecipeDatabaseService - Read-only view of FactoryDatabaseService for gameplay.
	Items and recipes come from FactoryDatabaseService runtime (loaded from Items.lua / Recipes.lua).
	Capacity: always filter by MaxInputs/MaxOutputs.
	Tags: only when machine HAS MachineTags, require recipe.requiredTags to be subset of machine tags.
	Machine without MachineTags => show ALL recipes that pass capacity (no tag filter).
	Does NOT modify Flow, ProcessorNode, or TransportNode.
]]

local FactoryDatabaseService = require(script.Parent.FactoryDatabaseService)
local okRU, ResourceUtil = pcall(require, script.Parent:FindFirstChild("ResourceUtil"))
if not okRU then
	warn("[RecipeDatabaseService] ResourceUtil not found — resource filtering disabled. Ensure Rojo synced ResourceUtil.lua")
	ResourceUtil = nil
end

local RecipeDatabaseService = {}

local function countKeys(t)
	if not t or type(t) ~= "table" then return 0 end
	local n = 0
	for _ in pairs(t) do
		n = n + 1
	end
	return n
end

-- Parse comma-separated tags string into lookup table. Handles nil/empty/malformed safely.
-- Returns { [tag] = true } for trimming and lowercasing optional.
local function parseTags(str)
	local out = {}
	if str == nil or type(str) ~= "string" then return out end
	for part in str:gmatch("[^,%s]+") do
		local tag = part:gsub("^%s+", ""):gsub("%s+$", "")
		if #tag > 0 then
			out[tag] = true
		end
	end
	return out
end

RecipeDatabaseService.parseTags = parseTags

function RecipeDatabaseService.getAllItems()
	return FactoryDatabaseService:GetData().items
end

function RecipeDatabaseService.getAllRecipes()
	return FactoryDatabaseService:GetData().recipes
end

-- Return full recipe table by id, or nil.
function RecipeDatabaseService.GetRecipeById(id)
	if not id or type(id) ~= "string" then return nil end
	local recipes = FactoryDatabaseService:GetData().recipes
	for _, recipe in ipairs(recipes or {}) do
		if recipe and recipe.id == id then return recipe end
	end
	return nil
end

-- Compatibility: count(recipe.inputs) <= inputSocketCount and count(recipe.outputs) <= outputSocketCount
function RecipeDatabaseService.getCompatibleRecipes(inputSocketCount, outputSocketCount)
	local result = {}
	local recipes = FactoryDatabaseService:GetData().recipes
	for _, recipe in ipairs(recipes) do
		local inputs = recipe.inputs or {}
		local outputs = recipe.outputs or {}
		local inCount = countKeys(inputs)
		local outCount = countKeys(outputs)
		if inCount <= (inputSocketCount or 0) and outCount <= (outputSocketCount or 0) then
			table.insert(result, recipe)
		end
	end
	return result
end

-- Tag matching (only used when machine HAS tags): recipe allowed if recipe.requiredTags is nil, or every required tag is in machineTagsLookup.
local function recipeMatchesMachineTags(recipe, machineTagsLookup)
	local required = recipe.requiredTags
	if required == nil or type(required) ~= "table" then return true end
	if next(required) == nil then return true end
	for _, tag in ipairs(required) do
		local t = type(tag) == "string" and tag:gsub("^%s+", ""):gsub("%s+$", "") or tostring(tag)
		if #t > 0 and not machineTagsLookup[t] then
			return false
		end
	end
	return true
end

-- Get recipes that fit machine capacity. If machine has MachineTags, also filter by tag (requiredTags subset of MachineTags).
-- Deduplicate by recipe.id so each recipe appears at most once.
function RecipeDatabaseService.GetCompatibleRecipes(machine)
	if not machine or not machine.GetAttribute then return {} end
	local maxInputs = tonumber(machine:GetAttribute("MaxInputs")) or 0
	local maxOutputs = tonumber(machine:GetAttribute("MaxOutputs")) or 0
	local byCapacity = RecipeDatabaseService.getCompatibleRecipes(maxInputs, maxOutputs)

	local machineTagsStr = machine:GetAttribute("MachineTags")
	local machineTags = parseTags(machineTagsStr)
	local list = byCapacity
	if next(machineTags) ~= nil then
		local filtered = {}
		for _, recipe in ipairs(byCapacity) do
			if recipeMatchesMachineTags(recipe, machineTags) then
				table.insert(filtered, recipe)
			end
		end
		list = filtered
	end
	-- Deduplicate by id (same recipe must not appear twice)
	local seen = {}
	local deduped = {}
	for _, recipe in ipairs(list) do
		if recipe and recipe.id and not seen[recipe.id] then
			seen[recipe.id] = true
			table.insert(deduped, recipe)
		end
	end

	-- Nearby resource filtering: if recipe has resourceType, only include it
	-- when a matching ResourceType node exists near the machine in the world.
	-- Recipes WITHOUT resourceType pass through unfiltered (non-mining recipes).
	-- If ResourceUtil not loaded, skip filtering (all recipes pass).
	if not ResourceUtil then return deduped end

	local nearbyResources = ResourceUtil.getNearbyResourceTypesForMachine(machine)

	local result = {}
	for _, recipe in ipairs(deduped) do
		if recipe.resourceType then
			-- Recipe requires a nearby resource; only include if present
			if nearbyResources[recipe.resourceType] then
				table.insert(result, recipe)
			end
		else
			-- No resource requirement; always include
			table.insert(result, recipe)
		end
	end
	return result
end

return RecipeDatabaseService
