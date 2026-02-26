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
local _dirty = false

local function saveSync()
	if placements == nil then return end
	local key = getListKey()
	local success, saveErr = pcall(function()
		local ds = DataStoreService:GetDataStore(DATASTORE_NAME)
		ds:SetAsync(key, placements)
	end)
	if not success then
		warn("[Placement] Save error:", tostring(saveErr))
	end
	_dirty = false
end

local function save()
	if placements == nil then return end
	_dirty = true
	local key = getListKey()
	local data = placements
	task.spawn(function()
		local success, saveErr = pcall(function()
			local ds = DataStoreService:GetDataStore(DATASTORE_NAME)
			ds:SetAsync(key, data)
		end)
		if not success then
			warn("[Placement] Save error:", tostring(saveErr))
		else
			_dirty = false
		end
	end)
end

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
	local raw = (success and type(data) == "table") and data or {}
	local clean = {}
	local dropped = 0
	for _, entry in ipairs(raw) do
		if type(entry) == "table" and type(entry.instanceId) == "string" and #entry.instanceId > 0 and type(entry.prefabName) == "string" then
			table.insert(clean, entry)
		else
			dropped = dropped + 1
		end
	end
	if dropped > 0 then
		warn("[Placement] Dropped " .. dropped .. " corrupt entries — saving clean list")
		placements = clean
		saveSync()
	else
		placements = clean
	end
end

game:BindToClose(function()
	if _dirty and placements then
		saveSync()
	end
end)

local PlacementPersistenceService = {}

function PlacementPersistenceService:GetPlacements()
	load()
	print("[Placement] Loaded " .. #placements .. " entries from DataStore")
	for i, entry in ipairs(placements) do
		print("  [" .. i .. "] " .. tostring(entry.instanceId) .. " | " .. tostring(entry.prefabName))
	end
	return placements
end

function PlacementPersistenceService:AddPlacement(instanceId, prefabName, cframe)
	if not instanceId or type(instanceId) ~= "string" or #instanceId == 0 then return end
	if not prefabName or type(prefabName) ~= "string" then return end
	if not cframe or typeof(cframe) ~= "CFrame" then return end
	load()
	-- Prevent duplicates: skip if instanceId already exists
	for _, entry in ipairs(placements) do
		if entry.instanceId == instanceId then return end
	end
	local components = { cframe:GetComponents() }
	table.insert(placements, { prefabName = prefabName, instanceId = instanceId, c = components })
	save()
end

function PlacementPersistenceService:RemovePlacement(instanceId)
	if not instanceId or type(instanceId) ~= "string" or #instanceId == 0 then return end
	load()
	local removed = 0
	for i = #placements, 1, -1 do
		if placements[i] and placements[i].instanceId == instanceId then
			table.remove(placements, i)
			removed = removed + 1
		end
	end
	if removed > 0 then
		print("[Placement] Removed " .. removed .. " entry for " .. instanceId .. " | Remaining: " .. #placements)
		saveSync()
	end
end

function PlacementPersistenceService:UpdateEntry(index, updates)
	load()
	local entry = placements[index]
	if not entry or type(updates) ~= "table" then return end
	for k, v in pairs(updates) do
		entry[k] = v
	end
end

function PlacementPersistenceService:SaveNow()
	saveSync()
end

function PlacementPersistenceService:ClearAll()
	placements = {}
	saveSync()
end

return PlacementPersistenceService
