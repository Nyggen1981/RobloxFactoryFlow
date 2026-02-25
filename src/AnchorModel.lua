--[[
	AnchorModel - ROOT-PART (ikke i Visuals) er Anchored. Visuals-deler forblir Anchored = true
	så kiste/visualler ikke spretter ut (ingen physics). Resten av modellen: Anchored.
]]

local function isInVisualsFolder(desc, rootModel)
	local p = desc.Parent
	while p and p ~= rootModel do
		if p.Name == "Visuals" then return true end
		p = p.Parent
	end
	return false
end

-- Finn hoveddel (ikke i Visuals) – PrimaryPart, eller første BasePart som ikke ligger i Visuals.
local function getRootPart(model)
	if not model then return nil end
	local primary = model:IsA("Model") and model.PrimaryPart
	if primary and primary:IsA("BasePart") and not isInVisualsFolder(primary, model) then
		return primary
	end
	if model:IsA("BasePart") then return model end
	for _, desc in ipairs(model:GetDescendants()) do
		if desc:IsA("BasePart") and not isInVisualsFolder(desc, model) then
			return desc
		end
	end
	return primary or model:FindFirstChildWhichIsA("BasePart", true)
end

local function AnchorModel(model)
	if not model then return end
	local rootPart = getRootPart(model)
	if not rootPart or not rootPart:IsA("BasePart") then return end

	for _, desc in ipairs(model:GetDescendants()) do
		if not desc:IsA("BasePart") then continue end
		if isInVisualsFolder(desc, model) then
			desc.Anchored = true
			desc.CanCollide = false
			if desc.CanQuery ~= nil then desc.CanQuery = false end
			if desc.CanTouch ~= nil then desc.CanTouch = false end
		else
			desc.Anchored = true
			desc.CanCollide = true
			desc.Massless = true
		end
	end
	rootPart.Anchored = true
	rootPart.CanCollide = true
	rootPart.Massless = true

	if model:IsA("BasePart") and model ~= rootPart then
		model.Anchored = true
		model.CanCollide = true
		model.Massless = true
	end
end

return AnchorModel
