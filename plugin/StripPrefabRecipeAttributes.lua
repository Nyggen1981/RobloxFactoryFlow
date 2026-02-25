--[[
	Strip Prefab Recipe Attributes (Studio plugin)

	Removes CurrentRecipe, RecipeId, RecipeID from every instance under
	ReplicatedStorage.Prefabs so prefab templates never contain recipe
	attributes. Recipes must only exist on spawned runtime instances.

	Run once in Studio (toolbar button), then Save the place.
	Install: Copy to %LocalAppData%\Roblox\Plugins\StripPrefabRecipeAttributes.lua
]]

local plugin = plugin or getplugin and getplugin()
if not plugin then return end

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RECIPE_ATTRS = { "CurrentRecipe", "RecipeId", "RecipeID" }

local function stripRecipeAttributesFromPrefabTemplates()
	local prefabs = ReplicatedStorage:FindFirstChild("Prefabs")
	if not prefabs then
		warn("[StripPrefabRecipeAttributes] ReplicatedStorage.Prefabs not found.")
		return 0
	end
	local count = 0
	for _, inst in ipairs(prefabs:GetDescendants()) do
		for _, attr in ipairs(RECIPE_ATTRS) do
			if inst:GetAttribute(attr) ~= nil then
				inst:SetAttribute(attr, nil)
				count = count + 1
			end
		end
	end
	return count
end

local toolbar = plugin:CreateToolbar("Factory Flow")
local btn = toolbar:CreateButton(
	"Strip recipe attributes from Prefabs",
	"Removes CurrentRecipe, RecipeId, RecipeID from all instances under ReplicatedStorage.Prefabs. Save the place after running.",
	"rbxassetid://0"
)
btn.Click:Connect(function()
	local n = stripRecipeAttributesFromPrefabTemplates()
	print(string.format("[StripPrefabRecipeAttributes] Removed %d recipe attribute(s) from Prefabs. Save the place to persist.", n))
end)
