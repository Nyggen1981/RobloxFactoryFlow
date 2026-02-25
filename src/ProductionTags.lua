--[[
	ProductionTags - Optional constants for machine/recipe tag-based compatibility.
	Use as: local Tags = require(script.Parent.ProductionTags)
	Recipe: requiredTags = { Tags.SMELTING }
	Machine: MachineTags attribute = Tags.SMELTING .. "," .. Tags.ASSEMBLY (or set in Studio).
	No hard dependency; strings can be used directly.
]]
return {
	SMELTING = "smelting",
	ASSEMBLY = "assembly",
	CHEMICAL = "chemical",
	MINING = "mining",
}
