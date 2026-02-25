--[[
	MachineStateService - Persistent machine recipe state (gameplay state).
	Key: InstanceId (placement) or GetFullName() for machines already in the place (stable key between restarts).
	Note: In Studio, the DataStore is cleared when you stop the game; persistence applies in published games.
]]

local DataStoreService = game:GetService("DataStoreService")

local DATASTORE_KEY = "FactoryFlow_MachineState"
local machineStates = nil -- [key] = { recipe = recipeId }

local function load()
	if machineStates ~= nil then return end
	local ok, data = pcall(function()
		return DataStoreService:GetDataStore(DATASTORE_KEY):GetAsync("state")
	end)
	machineStates = (ok and type(data) == "table") and data or {}
end

local function save()
	if machineStates == nil then return end
	pcall(function()
		DataStoreService:GetDataStore(DATASTORE_KEY):SetAsync("state", machineStates)
	end)
end

-- Return stable key for a machine: InstanceId if set, else GetFullName() (same between restarts for the same place).
local function getMachineKey(machine)
	if not machine or not machine.GetAttribute then return nil end
	local id = machine:GetAttribute("InstanceId")
	if id and type(id) == "string" and #id > 0 then return id end
	if machine.GetFullName then
		local path = machine:GetFullName()
		if path and type(path) == "string" and #path > 0 then return path end
	end
	return nil
end

local MachineStateService = {}

-- Get saved recipe id for a machine key (InstanceId or full path). Returns nil if none.
function MachineStateService:GetRecipe(machineKey)
	if not machineKey or type(machineKey) ~= "string" or #machineKey == 0 then return nil end
	load()
	local row = machineStates[machineKey]
	return row and row.recipe or nil
end

-- Persist recipe for a machine. Uses InstanceId or GetFullName() so machines in place also persist.
function MachineStateService:SetRecipe(machine, recipeId)
	local key = getMachineKey(machine)
	if not key then return end
	recipeId = (type(recipeId) == "string" and recipeId ~= "") and recipeId or nil
	load()
	machineStates[key] = { recipe = recipeId }
	save()
end

return MachineStateService
