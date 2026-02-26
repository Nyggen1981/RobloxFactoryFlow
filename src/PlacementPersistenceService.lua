--[[
	PlacementPersistenceService - Saves placed prefabs between play sessions.
	DataStore: FactoryFlow_Placements. Key = "dev_test_key" in Studio (never UserId 0), otherwise "list".
]]

local DataStoreService = game:GetService("DataStoreService")
local RunService = game:GetService("RunService")

local DATASTORE_NAME = "FactoryFlow_Placements"
-- In Studio: use a fixed dev key. Don't use UserId (can be 0).
local function getListKey()
	if RunService:IsStudio() then
		return "dev_test_key"
	end
	return "list"
end

local placements = nil -- array of { prefabName, instanceId, c = { 12 numbers } }

local function load()
	if placements ~= nil then return end
	local key = getListKey()
	local success, data = pcall(function()
		local ds = DataStoreService:GetDataStore(DATASTORE_NAME)
		return ds:GetAsync(key)
	end)
	if not success then
		warn("[Placement] Load error:", data)
	end
	placements = (success and type(data) == "table") and data or {}
end

local function save()
	if placements == nil then return end
	local key = getListKey()
	local data = placements
	task.spawn(function()
		local success, err = pcall(function()
			local ds = DataStoreService:GetDataStore(DATASTORE_NAME)
			ds:SetAsync(key, data)
		end)
		if not success then
			warn("[Placement] Save error:", tostring(err))
		end
	end)
end

local PlacementPersistenceService = {}

function PlacementPersistenceService:GetPlacements()
	load()
	return placements
end

function PlacementPersistenceService:AddPlacement(instanceId, prefabName, cframe)
	if not instanceId or type(instanceId) ~= "string" or #instanceId == 0 then return end
	if not prefabName or type(prefabName) ~= "string" then return end
	if not cframe or typeof(cframe) ~= "CFrame" then return end
	load()
	local components = { cframe:GetComponents() }
	table.insert(placements, { prefabName = prefabName, instanceId = instanceId, c = components })
	save()
end

function PlacementPersistenceService:RemovePlacement(instanceId)
	if not instanceId or type(instanceId) ~= "string" or #instanceId == 0 then return end
	load()
	local n = #placements
	for i = n, 1, -1 do
		if placements[i] and placements[i].instanceId == instanceId then
			table.remove(placements, i)
			break
		end
	end
	save()
end

return PlacementPersistenceService
