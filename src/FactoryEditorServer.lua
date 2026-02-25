--[[
	FactoryEditorServer - Exposes FactoryDatabaseService to editor GUI via RemoteFunctions.
	READ_ONLY_MODE: GUI only uses GetData. SaveData handler disabled (commented out).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local FactoryDatabaseService = require(script.Parent.FactoryDatabaseService)

local folder = ReplicatedStorage:FindFirstChild("FactoryEditor")
if not folder then
	folder = Instance.new("Folder")
	folder.Name = "FactoryEditor"
	folder.Parent = ReplicatedStorage
end

-- Plugin listens to this; when SaveToFiles fails (capability), client fires with itemsSource, recipesSource and plugin writes .Source
local function ensureWriteToFilesEvent()
	local ev = folder:FindFirstChild("WriteToFilesRequest")
	if ev and ev:IsA("BindableEvent") then return ev end
	ev = Instance.new("BindableEvent")
	ev.Name = "WriteToFilesRequest"
	ev.Parent = folder
	return ev
end
ensureWriteToFilesEvent()

local function getDataRemote()
	local r = folder:FindFirstChild("GetData")
	if r and r:IsA("RemoteFunction") then return r end
	r = Instance.new("RemoteFunction")
	r.Name = "GetData"
	r.Parent = folder
	return r
end

local function saveDataRemote()
	local r = folder:FindFirstChild("SaveData")
	if r and r:IsA("RemoteFunction") then return r end
	r = Instance.new("RemoteFunction")
	r.Name = "SaveData"
	r.Parent = folder
	return r
end

getDataRemote().OnServerInvoke = function()
	FactoryDatabaseService:LoadAsync()
	return FactoryDatabaseService:GetData()
end

-- READ_ONLY_MODE: Editing disabled intentionally. GUI is viewer-only; no SetItems/SetRecipes/SaveToFiles.
-- saveDataRemote().OnServerInvoke = function(player, payload)
-- 	if type(payload) ~= "table" or type(payload.items) ~= "table" or type(payload.recipes) ~= "table" then
-- 		return { success = false }
-- 	end
-- 	FactoryDatabaseService:LoadAsync()
-- 	FactoryDatabaseService:SetItems(payload.items)
-- 	FactoryDatabaseService:SetRecipes(payload.recipes)
-- 	... SaveToFiles / GetSerializedSource / WriteToFilesRequest ...
-- end
saveDataRemote().OnServerInvoke = function(player, payload)
	return false -- READ_ONLY_MODE: no-op; GUI should not call SaveData
end

return {}
