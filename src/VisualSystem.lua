--[[
	VisualSystem - Visuals ONLY. Read-only: reads node state, never affects flow/simulation.
	Auto-attach: setup(instance, node) when node is registered.
	Flow.lua = simulation | SocketConnector = connections | VisualSystem = visuals.
]]

local BILLBOARD_NAME = "FlowBillboard"
local COLORS = {
	active = Color3.fromRGB(0, 200, 0),
	blocked = Color3.fromRGB(220, 50, 50),
	idle = Color3.fromRGB(120, 120, 120),
}

local VisualSystem = {}
VisualSystem._bindings = {} -- list of { instance, node, label }

local function setInstanceColor(instance, color)
	if instance:IsA("BasePart") then
		instance.Color = color
	elseif instance:IsA("Model") then
		for _, desc in ipairs(instance:GetDescendants()) do
			if desc:IsA("BasePart") then
				desc.Color = color
			end
		end
	end
end

local function getAdornee(instance)
	if instance:IsA("BasePart") then return instance end
	if instance:IsA("Model") and instance.PrimaryPart then return instance.PrimaryPart end
	return instance
end

-- Setup: create BillboardGui + TextLabel if not present. Do not add twice.
function VisualSystem.setup(instance, node)
	if not instance or not node then return end
	if not (instance:IsA("BasePart") or instance:IsA("Model")) then return end
	if instance:FindFirstChild(BILLBOARD_NAME) then return end

	local billboard = Instance.new("BillboardGui")
	billboard.Name = BILLBOARD_NAME
	billboard.Adornee = getAdornee(instance)
	billboard.Size = UDim2.fromOffset(140, 44)
	billboard.StudsOffset = Vector3.new(0, 2, 0)
	billboard.AlwaysOnTop = true
	billboard.Parent = instance

	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
	label.BackgroundTransparency = 0.3
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.Parent = billboard

	table.insert(VisualSystem._bindings, { instance = instance, node = node, label = label })
end

local NO_COLOR_CHANGE = { RoutingNode = true, SinkNode = true, StorageNode = true }

-- Update single binding: color + text from node state (read-only).
function VisualSystem.update(instance, node, label)
	if not instance or not node then return end
	local state = node.getState and node:getState() or "idle"
	if not NO_COLOR_CHANGE[node.flowType] then
		local color = COLORS[state] or COLORS.idle
		setInstanceColor(instance, color)
	end
	if label then
		label.Text = node.getDebugText and node:getDebugText() or ""
	end
end

-- Attach visuals to instance+node (call when node is registered). Safe to call multiple times.
function VisualSystem.attach(instance, node)
	if not instance or not node then return end
	if instance:FindFirstChild(BILLBOARD_NAME) then return end
	VisualSystem.setup(instance, node)
end

-- Update all bound (instance, node) pairs. Call every frame when node state may have changed.
function VisualSystem.updateAll()
	for _, binding in ipairs(VisualSystem._bindings) do
		if binding.instance.Parent and binding.node then
			VisualSystem.update(binding.instance, binding.node, binding.label)
		end
	end
end

-- Remove binding when instance is unregistered (optional cleanup).
function VisualSystem.detach(instance)
	if not instance then return end
	local billboard = instance:FindFirstChild(BILLBOARD_NAME)
	if billboard then billboard:Destroy() end
	for i = #VisualSystem._bindings, 1, -1 do
		if VisualSystem._bindings[i].instance == instance then
			table.remove(VisualSystem._bindings, i)
			break
		end
	end
end

return VisualSystem
