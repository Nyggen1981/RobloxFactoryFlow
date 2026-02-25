--[[
	PURE DATA. Single source of truth for recipes (displayed in Factory Editor, loaded into RecipeDefinitions on startup).
	Standard recipes: inputs + outputs + craftTime (seconds per craft).
	Miners: inputs = {}, outputs only, craftTime = rate (seconds per unit produced).
	Optional: requiredTags = { "smelting", ... } — machine must have MachineTags containing all of these.
]]
return {
	{ id = "MineCopper", outputs = { CopperOre = 1 }, craftTime = 3, requiredTags = { "mining" }, resourceType = "Copper" },
	{ id = "MineIron", outputs = { IronOre = 1 }, craftTime = 3, requiredTags = { "mining" }, resourceType = "Iron" },
	{ id = "MineGold", outputs = { GoldOre = 1 }, craftTime = 3, requiredTags = { "mining" }, resourceType = "Gold" },

	{ id = "SmeltCopper", inputs = { CopperOre = 1 }, outputs = { CopperBar = 1 }, craftTime = 3, requiredTags = { "smelting" } },
	{ id = "SmeltIron", inputs = { IronOre = 1 }, outputs = { IronBar = 1 }, craftTime = 3, requiredTags = { "smelting" } },
	{ id = "SmeltGold", inputs = { GoldOre = 1 }, outputs = { GoldBar = 1 }, craftTime = 3, requiredTags = { "smelting" } },

	{ id = "Alloy", inputs = { CopperBar = 1, IronBar = 1 }, outputs = { Alloy = 1 }, craftTime = 4 },

	{ id = "Supertool", inputs = { CopperBar = 1, IronBar = 1, GoldBar = 1, Alloy = 1 }, outputs = { ["Supertool"] = 1 }, craftTime = 30 },

}
