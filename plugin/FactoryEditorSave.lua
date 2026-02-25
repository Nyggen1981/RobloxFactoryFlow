--[[
	Factory Editor Save Plugin

	Writes Items.lua and Recipes.lua ModuleScript.Source when the game cannot
	(script lacks PluginOrOpenCloud capability). Install this plugin so that
	Save in Factory Editor updates the modules during Studio Play.

	Install: Copy this file to:
	  %LocalAppData%\Roblox\Plugins\FactoryEditorSave.lua
	Or use Rojo/sync if your setup syncs a Plugins folder.
]]

local plugin = plugin or getplugin and getplugin()
if not plugin then return end

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local connected = false

local function connectOnce()
	if connected then return end
	local folder = ReplicatedStorage:FindFirstChild("FactoryEditor")
	if not folder then return end
	local ev = folder:FindFirstChild("WriteToFilesRequest")
	if not ev or not ev:IsA("BindableEvent") then return end

	ev.Event:Connect(function(itemsSource, recipesSource)
		if type(itemsSource) ~= "string" or type(recipesSource) ~= "string" then return end
		local db = ReplicatedStorage:FindFirstChild("FactoryDatabase")
		if not db then return end
		local itemsModule = db:FindFirstChild("Items")
		local recipesModule = db:FindFirstChild("Recipes")
		if itemsModule and itemsModule:IsA("ModuleScript") then
			itemsModule.Source = itemsSource
		end
		if recipesModule and recipesModule:IsA("ModuleScript") then
			recipesModule.Source = recipesSource
		end
	end)

	connected = true
end

-- When game runs (Play), FactoryEditor is created; poll until we can connect
task.spawn(function()
	while not connected do
		connectOnce()
		task.wait(0.5)
	end
end)

return plugin
