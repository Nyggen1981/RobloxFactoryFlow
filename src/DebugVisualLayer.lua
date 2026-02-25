--[[
	DebugVisualLayer - Debug visuals ONLY. Subscribes to Flow events via EventBus.
	Socket markers (blue/green spheres), connection lines/beams, billboard + colors.
	All ONLY when Flow.Debug = true. No gameplay or simulation impact.
	Events: NodeRegistered, NodeStateChanged, ConnectionCreated, NodeUnregistered.
]]

local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")

local BILLBOARD_NAME = "FlowBillboard"
local INPUT_SOCKET_NAME = "InputSocket"
local OUTPUT_SOCKET_NAME = "OutputSocket"
-- Match prefix so InputSocket, InputSocket1, InputSocket2 etc. all count (prefab sockets may be numbered)
local function isInputSocketName(name)
	return type(name) == "string" and (name == INPUT_SOCKET_NAME or name:sub(1, #INPUT_SOCKET_NAME) == INPUT_SOCKET_NAME)
end
local function isOutputSocketName(name)
	return type(name) == "string" and (name == OUTPUT_SOCKET_NAME or name:sub(1, #OUTPUT_SOCKET_NAME) == OUTPUT_SOCKET_NAME)
end
local SOCKET_MARKER_SIZE = 0.5
local SOCKET_MARKER_OFFSET = 0.25 -- studs out from the surface so they don't disappear when parts overlap
local COLORS = {
	active = Color3.fromRGB(0, 200, 0),
	blocked = Color3.fromRGB(220, 50, 50),
	idle = Color3.fromRGB(120, 120, 120),
}
--[[
	CONVEYOR: Hele beltet (base + Visuals) samme farge: tom = hvit, har items = grønn, full = rød. Enklere å debugge.
	MASKIN: Av (uten oppskrift) = alt grått inkl. Visuals. På = base hvit; Visuals: tom/deaktivert = hvit, har items = originalfarge.
	Ingen hardkodede part-navn – alt som ligger i en mappe som heter "Visuals" (FindFirstChild) får denne logikken.
]]
local VISUALS_FOLDER_NAME = "Visuals"
local CONVEYOR_EMPTY_COLOR = Color3.fromRGB(255, 255, 255)
local CONVEYOR_HAS_ITEMS_COLOR = Color3.fromRGB(0, 200, 0)  -- grønn når den har items
local CONVEYOR_FULL_COLOR = Color3.fromRGB(220, 50, 50)
local EMPTY_OR_OFF_COLOR = Color3.fromRGB(255, 255, 255)   -- Visuals når tom/deaktivert (maskin)
local MACHINE_OFF_COLOR = Color3.fromRGB(120, 120, 120)
local MACHINE_ON_BASE_COLOR = Color3.fromRGB(255, 255, 255)
local SOCKET_COLORS = {
	[INPUT_SOCKET_NAME] = Color3.fromRGB(60, 120, 255),
	[OUTPUT_SOCKET_NAME] = Color3.fromRGB(60, 220, 100),
}

local DebugVisualLayer = {}
DebugVisualLayer._bindings = {} -- { instance, node, label }
DebugVisualLayer._socketMarkers = {} -- [Attachment] = SphereHandleAdornment
DebugVisualLayer._connectionBeams = {} -- { beam, fromAttachment, toAttachment }
DebugVisualLayer._originalColors = {} -- [BasePart] = original Color3 (saved before debug coloring)
DebugVisualLayer._eventBus = nil
DebugVisualLayer._flow = nil
DebugVisualLayer._heartbeatConnection = nil
DebugVisualLayer._eventsSubscribed = false

-- Find the node instance owning this descendant.
-- Prefers nearest ancestor with NodeType; falls back to Workspace-level root.
local function getRoot(instance)
	local current = instance and instance.Parent
	while current and current ~= Workspace do
		if (current:IsA("BasePart") or current:IsA("Model")) and current:GetAttribute("NodeType") then
			return current
		end
		current = current.Parent
	end
	-- Fallback: Workspace-level root
	current = instance and instance.Parent
	while current and current ~= Workspace do
		if (current:IsA("BasePart") or current:IsA("Model")) and current.Parent == Workspace then
			return current
		end
		current = current.Parent
	end
	return nil
end

local function saveOriginalColor(part)
	if not DebugVisualLayer._originalColors[part] then
		DebugVisualLayer._originalColors[part] = part.Color
	end
end

-- Alle BasePart som er inne i en mappe som heter Visuals (direkte barn av instance). Ingen hardkodede part-navn.
local function getVisualsParts(instance)
	local out = {}
	if not instance then return out end
	local visuals = instance:IsA("Model") and instance:FindFirstChild(VISUALS_FOLDER_NAME) or nil
	if not visuals or not visuals.GetDescendants then return out end
	for _, desc in ipairs(visuals:GetDescendants()) do
		if desc:IsA("BasePart") then
			table.insert(out, desc)
		end
	end
	return out
end

-- Alle BasePart i instance (selv + GetDescendants).
local function getAllBaseParts(instance)
	local out = {}
	if not instance then return out end
	if instance:IsA("BasePart") then
		table.insert(out, instance)
	end
	if instance:IsA("Model") and instance.GetDescendants then
		for _, desc in ipairs(instance:GetDescendants()) do
			if desc:IsA("BasePart") then
				table.insert(out, desc)
			end
		end
	end
	return out
end

-- Returner baseParts (alt utenom Visuals) og visualsParts (deler inne i Visuals).
local function getBeltAndVisualsParts(instance)
	local visualsParts = getVisualsParts(instance)
	local visualSet = {}
	for _, p in ipairs(visualsParts) do visualSet[p] = true end
	local baseParts = {}
	local all = getAllBaseParts(instance)
	for _, part in ipairs(all) do
		if not visualSet[part] then
			table.insert(baseParts, part)
		end
	end
	return baseParts, visualsParts
end

-- Farge base-deler og Visuals-deler. visualsColor = nil -> Visuals får baseColor.
-- useOriginalForVisuals = true -> Visuals-deler får lagret originalfarge (lagres ved første treff).
local function setInstanceColorsSplit(instance, baseColor, visualsColor, useOriginalForVisuals)
	local baseParts, visualsParts = getBeltAndVisualsParts(instance)
	local visualC = visualsColor or baseColor
	for _, part in ipairs(baseParts) do
		saveOriginalColor(part)
		part.Color = baseColor
	end
	for _, part in ipairs(visualsParts) do
		saveOriginalColor(part)
		if useOriginalForVisuals then
			part.Color = DebugVisualLayer._originalColors[part] or part.Color
		else
			part.Color = visualC
		end
	end
	if #baseParts == 0 and #visualsParts == 0 and instance then
		local main = (instance:IsA("Model") and instance.PrimaryPart) or (instance:IsA("BasePart") and instance)
		if main then
			saveOriginalColor(main)
			main.Color = baseColor
		end
	end
end

-- Opererer KUN på den spesifikke instance som sendes inn.
local function setInstanceColor(instance, color)
	if not instance then return end
	if instance:IsA("BasePart") then
		saveOriginalColor(instance)
		instance.Color = color
	elseif instance:IsA("Model") and instance.PrimaryPart then
		saveOriginalColor(instance.PrimaryPart)
		instance.PrimaryPart.Color = color
	end
end

-- Gjenopprett original farge for alle deler i instance som vi har lagret.
local function restoreInstanceColor(instance)
	if not instance then return end
	local baseParts, visualsParts = getBeltAndVisualsParts(instance)
	for _, part in ipairs(baseParts) do
		local orig = DebugVisualLayer._originalColors[part]
		if orig then part.Color = orig end
	end
	for _, part in ipairs(visualsParts) do
		local orig = DebugVisualLayer._originalColors[part]
		if orig then part.Color = orig end
	end
	local main = (instance:IsA("Model") and instance.PrimaryPart) or (instance:IsA("BasePart") and instance)
	if main and (#baseParts == 0 and #visualsParts == 0) then
		local orig = DebugVisualLayer._originalColors[main]
		if orig then main.Color = orig end
	end
end

local function getAdornee(instance)
	if instance:IsA("BasePart") then return instance end
	if instance:IsA("Model") and instance.PrimaryPart then return instance.PrimaryPart end
	return instance
end

local function addSocketMarkers(instance)
	if not instance or not instance.GetDescendants then return end
	local host = instance:IsA("BasePart") and instance or (instance.PrimaryPart or instance:FindFirstChildWhichIsA("BasePart"))
	if not host or not host:IsA("BasePart") then return end
	local count = 0
	for _, desc in ipairs(instance:GetDescendants()) do
		if not desc:IsA("Attachment") then continue end
		local name = desc.Name
		if not isInputSocketName(name) and not isOutputSocketName(name) then continue end
		if DebugVisualLayer._socketMarkers[desc] then continue end
		local color = isOutputSocketName(name) and SOCKET_COLORS[OUTPUT_SOCKET_NAME] or SOCKET_COLORS[INPUT_SOCKET_NAME]
		-- SphereHandleAdornment: offset along UpVector so the marker doesn't disappear when parts connect
		local adorn = Instance.new("SphereHandleAdornment")
		adorn.Name = "SocketMarker_" .. desc.Name
		adorn.Adornee = desc.Parent and desc.Parent:IsA("BasePart") and desc.Parent or host
		adorn.CFrame = desc.CFrame * CFrame.new(0, SOCKET_MARKER_OFFSET, 0)
		adorn.Radius = SOCKET_MARKER_SIZE
		adorn.Color3 = color
		adorn.Transparency = 0
		adorn.AlwaysOnTop = true
		adorn.Parent = adorn.Adornee
		DebugVisualLayer._socketMarkers[desc] = adorn
		count = count + 1
	end
	-- Socket markers created for this instance
end

local function removeSocketMarkersForInstance(instance)
	for att, adorn in pairs(DebugVisualLayer._socketMarkers) do
		if getRoot(att) == instance then
			adorn:Destroy()
			DebugVisualLayer._socketMarkers[att] = nil
		end
	end
end

local function addConnectionBeam(fromAttachment, toAttachment)
	if not fromAttachment or not toAttachment then return end
	if not fromAttachment.Parent or not toAttachment.Parent then return end
	local beam = Instance.new("Beam")
	beam.Name = "FlowBeam"
	beam.Attachment0 = fromAttachment
	beam.Attachment1 = toAttachment
	beam.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, SOCKET_COLORS[OUTPUT_SOCKET_NAME]),
		ColorSequenceKeypoint.new(1, SOCKET_COLORS[INPUT_SOCKET_NAME]),
	})
	beam.Width0 = 0.35
	beam.Width1 = 0.35
	beam.LightEmission = 1
	beam.LightInfluence = 0
	beam.Transparency = NumberSequence.new(0)
	beam.FaceCamera = false
	beam.Segments = 4
	beam.Parent = Workspace
	table.insert(DebugVisualLayer._connectionBeams, {
		beam = beam,
		fromAttachment = fromAttachment,
		toAttachment = toAttachment,
	})
	-- Connection beam created
end

local function removeConnectionBeamsForInstance(instance)
	for i = #DebugVisualLayer._connectionBeams, 1, -1 do
		local entry = DebugVisualLayer._connectionBeams[i]
		if getRoot(entry.fromAttachment) == instance or getRoot(entry.toAttachment) == instance then
			entry.beam:Destroy()
			table.remove(DebugVisualLayer._connectionBeams, i)
		end
	end
end

local function setup(instance, node)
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

	table.insert(DebugVisualLayer._bindings, { instance = instance, node = node, label = label })
end

-- Rett conveyor og svinger (Unions): samme visuell feedback – BasePart.Color på root + alle GetDescendants() (inkl. UnionOperation).
local function isConveyorLike(node, instance)
	if node.flowType == "TransportNode" then return true end
	if not instance then return false end
	local nodeType = type(instance.GetAttribute) == "function" and instance:GetAttribute("NodeType")
	if nodeType == "Conveyor" or nodeType == "Sving" or nodeType == "CurvedConveyor" then return true end
	local name = (instance.Name or ""):lower()
	if name:find("sving") or name:find("curved") or name:find("conveyor") then return true end
	return false
end

local function updateBinding(binding)
	if not binding.instance.Parent or not binding.node then return end
	local node = binding.node
	local instance = binding.instance
	local state = node.getState and node:getState() or "idle"
	local color = COLORS[state] or COLORS.idle

	if isConveyorLike(node, instance) then
		-- Conveyor: hele beltet (base + Visuals) samme farge – tom = hvit, har items = grønn, full = rød.
		local queueCount = (node._queue and #node._queue) or 0
		local readyCount = (node.getAvailableCount and type(node.getAvailableCount) == "function") and (node:getAvailableCount() or 0) or 0
		local totalQ = math.max(queueCount, readyCount)
		local cap = node._capacity or 100
		local full = (totalQ >= cap)
		local hasItems = (totalQ > 0)
		local conveyorColor = full and CONVEYOR_FULL_COLOR or (hasItems and CONVEYOR_HAS_ITEMS_COLOR) or CONVEYOR_EMPTY_COLOR
		setInstanceColorsSplit(instance, conveyorColor, conveyorColor)
	elseif node.flowType == "ProcessorNode" or node.flowType == "StorageNode" then
		-- Maskin/storage: av = alt grått. På + inaktiv = hvit. På + aktiv = grønn (som conveyors).
		local isOff = not node._recipe and not node._isStorage
		if isOff then
			setInstanceColorsSplit(instance, MACHINE_OFF_COLOR, nil)
		else
			local isActive = (node._crafting) or (node._outputQueue and #node._outputQueue > 0) or (node.isActive and node:isActive())
			if isActive then
				setInstanceColorsSplit(instance, CONVEYOR_HAS_ITEMS_COLOR, CONVEYOR_HAS_ITEMS_COLOR)
			else
				setInstanceColorsSplit(instance, MACHINE_ON_BASE_COLOR, EMPTY_OR_OFF_COLOR)
			end
		end
	elseif node.flowType == "RoutingNode" then
		-- Merger/Splitter: grønn når noen innganger har varer tilgjengelig (samsvar med conveyors som har items).
		local hasItemsUpstream = false
		for _, up in ipairs(node._inputs or {}) do
			local n = (up.getAvailableCount and up:getAvailableCount()) or 0
			if n and n > 0 then hasItemsUpstream = true break end
		end
		local routeColor = hasItemsUpstream and CONVEYOR_HAS_ITEMS_COLOR or CONVEYOR_EMPTY_COLOR
		setInstanceColor(instance, routeColor)
	else
		setInstanceColor(instance, color)
	end

	if binding.label then
		local ok, text = pcall(function()
			return node.getDebugText and node:getDebugText() or ""
		end)
		binding.label.Text = ok and text or ("[error: " .. tostring(text):sub(1, 30) .. "]")
	end
end

local function updateAll()
	for _, binding in ipairs(DebugVisualLayer._bindings) do
		updateBinding(binding)
	end
	-- Keep socket markers in world space in sync (when parented to Workspace)
	for att, sphere in pairs(DebugVisualLayer._socketMarkers) do
		if sphere.Parent == Workspace and att.Parent then
			sphere.CFrame = att.WorldCFrame
		end
	end
end

local function detach(instance)
	if not instance or typeof(instance) ~= "Instance" then return end
	local billboard = instance:FindFirstChild(BILLBOARD_NAME)
	if billboard then billboard:Destroy() end
	removeSocketMarkersForInstance(instance)
	removeConnectionBeamsForInstance(instance)
	for i = #DebugVisualLayer._bindings, 1, -1 do
		if DebugVisualLayer._bindings[i].instance == instance then
			table.remove(DebugVisualLayer._bindings, i)
			break
		end
	end
end

-- Subscribe to events. Call with eventBus, flow, and optionally socketConnector for seeding existing nodes.
-- Safe to call multiple times (events subscribe only once; heartbeat & seed refresh each call).
function DebugVisualLayer.start(eventBus, flow, socketConnector)
	if not eventBus or not flow then return end
	DebugVisualLayer._eventBus = eventBus
	DebugVisualLayer._flow = flow
	-- Cache socketConnector for re-seed on restart
	if socketConnector then
		DebugVisualLayer._socketConnector = socketConnector
	end
	local sc = socketConnector or DebugVisualLayer._socketConnector

	-- Subscribe event listeners only once (EventBus has no :off)
	if not DebugVisualLayer._eventsSubscribed then
		DebugVisualLayer._eventsSubscribed = true

		eventBus:on("NodeRegistered", function(data)
			local instance = data and data.instance
			local node = data and data.node
			if not instance or not node then return end
			if DebugVisualLayer._flow and DebugVisualLayer._flow.Debug then
				setup(instance, node)
				addSocketMarkers(instance)
			end
		end)

		eventBus:on("NodeStateChanged", function(data)
			if DebugVisualLayer._flow and DebugVisualLayer._flow.Debug then
				updateAll()
			end
		end)

		eventBus:on("ConnectionCreated", function(data)
			if not (DebugVisualLayer._flow and DebugVisualLayer._flow.Debug) then return end
			local fromAtt = data and data.fromAttachment
			local toAtt = data and data.toAttachment
			if fromAtt and toAtt then
				addConnectionBeam(fromAtt, toAtt)
			end
		end)

		eventBus:on("NodeUnregistered", function(data)
			local instance = data and data.instance
			if instance then
				detach(instance)
			end
		end)
	end

	-- (Re)start heartbeat
	if DebugVisualLayer._heartbeatConnection then DebugVisualLayer._heartbeatConnection:Disconnect() end
	DebugVisualLayer._heartbeatConnection = RunService.Heartbeat:Connect(function()
		if DebugVisualLayer._flow and DebugVisualLayer._flow.Debug then
			updateAll()
		end
	end)

	-- Seed visuals for all already-registered nodes
	if sc then
		local pairs = sc.getRegisteredPairs and sc.getRegisteredPairs() or {}
		local connections = sc.getConnectedPairs and sc.getConnectedPairs() or {}
		-- Seeding debug visuals for existing nodes and connections
		for _, pair in ipairs(pairs) do
			if pair.instance and pair.node then
				setup(pair.instance, pair.node)
				addSocketMarkers(pair.instance)
			end
		end
		for _, conn in ipairs(connections) do
			if conn.fromAttachment and conn.toAttachment then
				addConnectionBeam(conn.fromAttachment, conn.toAttachment)
			end
		end
	end
end

function DebugVisualLayer.stop()
	if DebugVisualLayer._heartbeatConnection then
		DebugVisualLayer._heartbeatConnection:Disconnect()
		DebugVisualLayer._heartbeatConnection = nil
	end
	-- Keep _eventBus/_flow refs so dormant event callbacks don't error;
	-- Flow.Debug = false prevents them from doing work.

	-- Restore original part colors before removing bindings
	for _, binding in ipairs(DebugVisualLayer._bindings) do
		if binding.instance and binding.instance.Parent then
			restoreInstanceColor(binding.instance)
		end
		if binding.instance and binding.instance:FindFirstChild(BILLBOARD_NAME) then
			binding.instance:FindFirstChild(BILLBOARD_NAME):Destroy()
		end
	end
	DebugVisualLayer._bindings = {}
	DebugVisualLayer._originalColors = {}
	for _, part in pairs(DebugVisualLayer._socketMarkers) do
		if part and part.Parent then part:Destroy() end
	end
	DebugVisualLayer._socketMarkers = {}
	for _, entry in ipairs(DebugVisualLayer._connectionBeams) do
		if entry.beam then entry.beam:Destroy() end
	end
	DebugVisualLayer._connectionBeams = {}
end

return DebugVisualLayer
