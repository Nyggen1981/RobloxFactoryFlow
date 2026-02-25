--[[
	ResourceUtil - Standalone utility for nearby resource detection.
	Scans world for Models/Parts with Attribute "ResourceType" near a given position.
	Does NOT modify any existing system. Used as a filtering layer by RecipeDatabaseService.
]]

local Workspace = game:GetService("Workspace")

local ResourceUtil = {}

-- Default scan radius (studs). Can be overridden per call.
ResourceUtil.DEFAULT_RADIUS = 10

-- Find all unique ResourceType values within radius of a world position.
-- Returns { [resourceType] = true } set.
function ResourceUtil.getNearbyResourceTypes(position: Vector3, radius: number?): { [string]: boolean }
	local r = radius or ResourceUtil.DEFAULT_RADIUS
	local result = {}
	for _, desc in ipairs(Workspace:GetDescendants()) do
		local resType = desc:GetAttribute("ResourceType")
		if resType and type(resType) == "string" and #resType > 0 then
			local pos = nil
			if desc:IsA("Model") then
				local primary = desc.PrimaryPart or desc:FindFirstChildWhichIsA("BasePart")
				if primary then pos = primary.Position end
			elseif desc:IsA("BasePart") then
				pos = desc.Position
			end
			if pos and (pos - position).Magnitude <= r then
				result[resType] = true
			end
		end
	end
	return result
end

-- Convenience: pass a machine Model/Part directly instead of a Vector3.
function ResourceUtil.getNearbyResourceTypesForMachine(machine: Instance, radius: number?): { [string]: boolean }
	if not machine then return {} end
	local pos = nil
	if machine:IsA("Model") then
		local primary = machine.PrimaryPart or machine:FindFirstChildWhichIsA("BasePart")
		if primary then pos = primary.Position end
	elseif machine:IsA("BasePart") then
		pos = machine.Position
	end
	if not pos then return {} end
	return ResourceUtil.getNearbyResourceTypes(pos, radius)
end

return ResourceUtil
