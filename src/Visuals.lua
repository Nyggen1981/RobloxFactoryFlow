--[[
	Visuals - Feedback layer. Reads simulation state only; never affects logic.
	Green = active flow, Red = blocked, Gray = idle.
	Set Visuals.showCounters = true to show item-flow text above each part.
]]

local Visuals = {}
Visuals._bindings = {} -- [nodeId] = { node, part, label? }
Visuals.showCounters = true -- Counter/debug text on parts

local COLORS = {
	active = Color3.fromRGB(0, 200, 0),
	blocked = Color3.fromRGB(220, 50, 50),
	idle = Color3.fromRGB(120, 120, 120),
}

local function ensureLabel(binding)
	if binding.billboard then
		binding.billboard.Enabled = true
		return binding.label
	end
	local part = binding.part
	local billboard = Instance.new("BillboardGui")
	billboard.Name = "FlowCounter"
	billboard.Adornee = part
	billboard.Size = UDim2.fromOffset(120, 40)
	billboard.StudsOffset = Vector3.new(0, 2, 0)
	billboard.AlwaysOnTop = true
	billboard.Parent = part
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
	label.BackgroundTransparency = 0.3
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.Parent = billboard
	binding.billboard = billboard
	binding.label = label
	return label
end

function Visuals.bind(node, part)
	if not part or not part:IsA("BasePart") then
		return
	end
	Visuals._bindings[node.id] = { node = node, part = part }
end

function Visuals.unbind(node)
	local binding = Visuals._bindings[node.id]
	if binding and binding.billboard then
		binding.billboard:Destroy()
	end
	Visuals._bindings[node.id] = nil
end

function Visuals.update()
	local NO_COLOR_CHANGE = { RoutingNode = true, SinkNode = true, StorageNode = true }
	for _, binding in pairs(Visuals._bindings) do
		local state = binding.node:getState()
		if not NO_COLOR_CHANGE[binding.node.flowType] then
			local color = COLORS[state] or COLORS.idle
			binding.part.Color = color
		end
		if Visuals.showCounters and binding.node.getDebugText then
			local label = ensureLabel(binding)
			label.Text = binding.node:getDebugText()
		elseif binding.billboard then
			binding.billboard.Enabled = false
		end
	end
end

return Visuals
