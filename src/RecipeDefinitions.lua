--[[
	RecipeDefinitions - Data-driven recipes. No static recipes.
	All recipes come from FactoryDatabaseService (Recipes.lua is the single source of truth).
	Main.server.lua populates RecipeDefinitions from the database on startup.

	Recipe: { id, inputs = { itemId = count }, outputs = { itemId = count }, craftTime = number }
	Miners: standard recipes with inputs = {}, outputs only, and craftTime = rate (seconds per unit).
]]

local RecipeDefinitions = {}
RecipeDefinitions._recipes = {} -- [recipeId] = recipe

-- Convert legacy { itemId = count } or new array format to array of { item, amount, preferredOutput }. Backwards compatible.
function RecipeDefinitions.normalizeRecipeOutputs(recipe)
	if not recipe or not recipe.outputs then return {} end
	local out = recipe.outputs
	local result = {}
	-- New format: array with first element being { item = string, ... }
	if type(out[1]) == "table" and (out[1].item or out[1][1]) then
		for _, entry in ipairs(out) do
			if type(entry) == "table" then
				local itemId = entry.item or (type(entry[1]) == "string" and entry[1])
				if itemId then
					local amount = (type(entry.amount) == "number" and entry.amount > 0) and entry.amount or 1
					local preferred = (type(entry.preferredOutput) == "number" and entry.preferredOutput >= 1) and entry.preferredOutput or nil
					for _ = 1, amount do
						table.insert(result, { item = tostring(itemId), amount = 1, preferredOutput = preferred })
					end
				end
			end
		end
		return result
	end
	-- Legacy: outputs = { itemId = count }
	for itemId, count in pairs(out) do
		if type(itemId) == "string" and type(count) == "number" then
			for _ = 1, count do
				table.insert(result, { item = itemId, amount = 1, preferredOutput = nil })
			end
		end
	end
	return result
end

function RecipeDefinitions.define(recipe)
	if not recipe or not recipe.id then return end
	local normalizedOutputs = RecipeDefinitions.normalizeRecipeOutputs(recipe)
	RecipeDefinitions._recipes[recipe.id] = {
		id = recipe.id,
		inputs = recipe.inputs or {},
		outputs = recipe.outputs or {},
		craftTime = recipe.craftTime or 1,
		normalizedOutputs = normalizedOutputs,
	}
end

function RecipeDefinitions.getRecipe(recipeId)
	if not recipeId then return nil end
	return RecipeDefinitions._recipes[tostring(recipeId)]
end

function RecipeDefinitions.getAllRecipes()
	local list = {}
	for _, r in pairs(RecipeDefinitions._recipes) do
		table.insert(list, r)
	end
	return list
end

--[[
	SIMPLE API (creator-friendly wrapper)
	Internally calls define() with inputs/outputs tables. No changes to existing consumers.

	Usage A - three strings (1 input → 1 output, craftTime = 1):
		RecipeDefinitions.simple("IronSmelt", "IronOre", "IronBar")

	Usage B - table (optional time, input/output can be string or table):
		RecipeDefinitions.simple({
			id = "IronSmelt",
			input = "IronOre",
			output = "IronBar",
			time = 2
		})
		-- input/output as tables (multiple items):
		RecipeDefinitions.simple({
			id = "Alloy",
			input = { IronOre = 2, CopperOre = 1 },
			output = "AlloyBar",
			time = 4
		})
]]

local function toInputOutputTable(value)
	if type(value) == "string" then
		return { [value] = 1 }
	end
	if type(value) == "table" then
		return value
	end
	return nil
end

function RecipeDefinitions.simple(...)
	local id, inputs, outputs, craftTime
	local argc = select("#", ...)
	local first = select(1, ...)

	if argc == 3 and type(first) == "string" then
		-- Overload A: simple(id, inputItem, outputItem)
		id = first
		local inputItem = select(2, ...)
		local outputItem = select(3, ...)
		if not inputItem or type(inputItem) ~= "string" then
			error("RecipeDefinitions.simple(id, inputItem, outputItem): inputItem is required and must be a string", 2)
		end
		if not outputItem or type(outputItem) ~= "string" then
			error("RecipeDefinitions.simple(id, inputItem, outputItem): outputItem is required and must be a string", 2)
		end
		inputs = { [inputItem] = 1 }
		outputs = { [outputItem] = 1 }
		craftTime = 1
	elseif argc == 1 and type(first) == "table" then
		-- Overload B: simple({ id, input, output, time })
		local t = first
		if not t.id or type(t.id) ~= "string" or t.id == "" then
			error("RecipeDefinitions.simple({ ... }): id is required and must be a non-empty string", 2)
		end
		id = t.id
		inputs = toInputOutputTable(t.input)
		if not inputs then
			error("RecipeDefinitions.simple({ ... }): input is required (string or table)", 2)
		end
		outputs = toInputOutputTable(t.output)
		if not outputs then
			error("RecipeDefinitions.simple({ ... }): output is required (string or table)", 2)
		end
		craftTime = (t.time == nil) and 1 or (tonumber(t.time) or 1)
	else
		error("RecipeDefinitions.simple(...): use simple(id, inputItem, outputItem) or simple({ id, input, output, time })", 2)
	end

	RecipeDefinitions.define({
		id = id,
		inputs = inputs,
		outputs = outputs,
		craftTime = craftTime,
	})
end

-- No static recipes. Everything is loaded from FactoryDatabaseService (Recipes.lua).
-- Miners: recipes with inputs = {}, outputs = { Item = 1 }, craftTime = rate (seconds per unit).

return RecipeDefinitions
