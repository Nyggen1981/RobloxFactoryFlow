--[[
	FactoryDatabaseService - Items.lua and Recipes.lua are the ONLY source of truth.

	Load: require Items + Recipes once at init → runtimeItems, runtimeRecipes (deep copies).
	Editor: modifies runtime via SetItems/SetRecipes.
	Save: SaveToFiles() serializes runtime to Lua and overwrites ModuleScript.Source for Items and Recipes.

	No DataStore. No overrides. Gameplay reads only runtime.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FactoryDatabaseService = {}
FactoryDatabaseService._ready = false

-- Runtime: the ONLY data used by editor and gameplay
FactoryDatabaseService.items = {}
FactoryDatabaseService.recipes = {}

local function deepCopy(src)
	if type(src) ~= "table" then return src end
	local out = {}
	for k, v in pairs(src) do
		out[k] = deepCopy(v)
	end
	return out
end

local function copyArrayOfTables(src)
	if type(src) ~= "table" then return {} end
	local out = {}
	for i, v in ipairs(src) do
		out[i] = type(v) == "table" and table.clone(v) or v
	end
	return out
end

-- Get Items and Recipes ModuleScripts from ReplicatedStorage.FactoryDatabase
local function getFactoryDatabaseModules()
	local factoryDb = ReplicatedStorage:FindFirstChild("FactoryDatabase")
	if not factoryDb then return nil, nil end
	local itemsModule = factoryDb:FindFirstChild("Items")
	local recipesModule = factoryDb:FindFirstChild("Recipes")
	if not (itemsModule and itemsModule:IsA("ModuleScript")) then itemsModule = nil end
	if not (recipesModule and recipesModule:IsA("ModuleScript")) then recipesModule = nil end
	return itemsModule, recipesModule
end

-- Load data ONLY from Items.lua and Recipes.lua (called once at init)
function FactoryDatabaseService:LoadAsync()
	if self._ready then return end
	local itemsModule, recipesModule = getFactoryDatabaseModules()
	if itemsModule then
		local data = require(itemsModule)
		self.items = copyArrayOfTables(type(data) == "table" and data or {})
	else
		self.items = {}
	end
	if recipesModule then
		local data = require(recipesModule)
		self.recipes = copyArrayOfTables(type(data) == "table" and data or {})
	else
		self.recipes = {}
	end
	self._ready = true
end

-- Editor and gameplay: read runtime only
function FactoryDatabaseService:GetData()
	return {
		items = copyArrayOfTables(self.items),
		recipes = copyArrayOfTables(self.recipes),
	}
end

-- Editor modifies runtime directly
function FactoryDatabaseService:SetItems(itemsTable)
	if type(itemsTable) == "table" then
		self.items = copyArrayOfTables(itemsTable)
	end
end

function FactoryDatabaseService:SetRecipes(recipeTable)
	if type(recipeTable) == "table" then
		self.recipes = copyArrayOfTables(recipeTable)
	end
end

local function escapeString(s)
	if type(s) ~= "string" then return tostring(s) end
	return ("%q"):format(s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"))
end

-- Generate Lua module source for items array
local function itemsToLuaSource(items)
	local lines = {}
	table.insert(lines, "--[[ PURE DATA. No functions. Edited by Factory Editor or manually. ]]")
	table.insert(lines, "return {")
	for i, item in ipairs(items) do
		if type(item) == "table" then
			local id = escapeString(tostring(item.id or ""))
			local name = escapeString(tostring(item.name or ""))
			local icon = escapeString(tostring(item.icon or ""))
			table.insert(lines, ('    { id = %s, name = %s, icon = %s },')
				:format(id, name, icon))
		end
	end
	table.insert(lines, "}")
	return table.concat(lines, "\n")
end

-- Generate Lua module source for recipes array
local function recipesToLuaSource(recipes)
	local lines = {}
	table.insert(lines, "--[[")
	table.insert(lines, "\tPURE DATA. Single source of truth for recipes (displayed in Factory Editor, loaded into RecipeDefinitions on startup).")
	table.insert(lines, "\tStandard recipes: inputs + outputs + craftTime (seconds per craft).")
	table.insert(lines, "\tMiners: inputs = {}, outputs only, craftTime = rate (seconds per unit produced).")
	table.insert(lines, "]]")
	table.insert(lines, "return {")
	for i, rec in ipairs(recipes) do
		if type(rec) == "table" and rec.id then
			local id = escapeString(tostring(rec.id))
			local inputs = rec.inputs
			local outputs = rec.outputs
			local craftTime = type(rec.craftTime) == "number" and rec.craftTime or 0
			local inpStr = "{}"
			if type(inputs) == "table" and next(inputs) then
				local parts = {}
				for k, v in pairs(inputs) do
					parts[#parts + 1] = ("%s = %s"):format(
						type(k) == "string" and k:match("^[%a_][%w_]*$") and k or ("[" .. escapeString(tostring(k)) .. "]"),
						tostring(v))
				end
				table.sort(parts)
				inpStr = "{ " .. table.concat(parts, ", ") .. " }"
			end
			local outStr = "{}"
			if type(outputs) == "table" and next(outputs) then
				local parts = {}
				for k, v in pairs(outputs) do
					local key = type(k) == "string" and k:match("^[%a_][%w_]*$") and k or ("[" .. escapeString(tostring(k)) .. "]")
					parts[#parts + 1] = ("%s = %s"):format(key, tostring(v))
				end
				table.sort(parts)
				outStr = "{ " .. table.concat(parts, ", ") .. " }"
			end
			local reqTagsStr = ""
			if type(rec.requiredTags) == "table" and #rec.requiredTags > 0 then
				local parts = {}
				for _, tag in ipairs(rec.requiredTags) do
					parts[#parts + 1] = escapeString(tostring(tag))
				end
				reqTagsStr = ", requiredTags = { " .. table.concat(parts, ", ") .. " }"
			end
			table.insert(lines, ("\t{ id = %s, inputs = %s, outputs = %s, craftTime = %s%s },"):format(id, inpStr, outStr, tostring(craftTime), reqTagsStr))
		end
	end
	table.insert(lines, "}")
	return table.concat(lines, "\n")
end

-- Write runtime to ModuleScript.Source. Fails in normal scripts (needs PluginOrOpenCloud); plugin can use GetSerializedSource + set .Source.
function FactoryDatabaseService:SaveToFiles()
	local itemsModule, recipesModule = getFactoryDatabaseModules()
	if itemsModule then
		itemsModule.Source = itemsToLuaSource(self.items)
	end
	if recipesModule then
		recipesModule.Source = recipesToLuaSource(self.recipes)
	end
end

-- Returns { itemsSource, recipesSource } for plugin or when SaveToFiles cannot write (capability).
function FactoryDatabaseService:GetSerializedSource()
	return {
		itemsSource = itemsToLuaSource(self.items),
		recipesSource = recipesToLuaSource(self.recipes),
	}
end

-- Debug / compatibility
function FactoryDatabaseService:GetRuntimeRecipes()
	return copyArrayOfTables(self.recipes)
end

function FactoryDatabaseService:GetRuntimeItems()
	return copyArrayOfTables(self.items)
end

return FactoryDatabaseService
