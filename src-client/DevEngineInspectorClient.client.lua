--[[
	DevEngineInspectorClient - Real-time engine state inspector UI.
	Toggle: F8. Data via ReplicatedStorage.Dev.GetEngineInspectorSnapshot (RemoteFunction).
	Text-only, no workspace/visuals. Updates every 0.5s.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local DEV_FOLDER_NAME = "Dev"
local REMOTE_NAME = "GetEngineInspectorSnapshot"
local UPDATE_INTERVAL = 0.5

local function getRemote()
	local dev = ReplicatedStorage:FindFirstChild(DEV_FOLDER_NAME)
	if not dev then return nil end
	local rf = dev:FindFirstChild(REMOTE_NAME)
	if not rf or not rf:IsA("RemoteFunction") then return nil end
	return rf
end

local gui = nil
local listLayout = nil
local nodeFrames = {}
local expanded = {}
local selectedNodeId = nil
local lastSnapshot = nil

local NORMAL_ROW_COLOR = Color3.fromRGB(28, 28, 32)

local function buildAdjacency(snapshot)
	local adj = {}
	local conns = snapshot and snapshot.connections or {}
	for _, c in ipairs(conns) do
		local fromId = c.fromNodeId or c.from
		local toId = c.toNodeId or c.to
		if fromId and toId then
			adj[fromId] = adj[fromId] or {}
			adj[toId] = adj[toId] or {}
			table.insert(adj[fromId], toId)
			table.insert(adj[toId], fromId)
		end
	end
	return adj
end

local function getFlowSet(adj, startId)
	if not startId then return nil end
	local visited = {}
	local queue = { startId }
	while #queue > 0 do
		local id = table.remove(queue, 1)
		if not visited[id] then
			visited[id] = true
			for _, n in ipairs(adj[id] or {}) do
				table.insert(queue, n)
			end
		end
	end
	return visited
end

local function computeFlowGroups(snapshot)
	local adj = buildAdjacency(snapshot)
	local flowIdByNode = {}
	local flowIndex = 0
	local nodeList = snapshot and snapshot.nodes or {}
	for _, node in ipairs(nodeList) do
		local nid = node.nodeId or node.id
		if nid and not flowIdByNode[nid] then
			flowIndex = flowIndex + 1
			local set = getFlowSet(adj, nid)
			for id, _ in pairs(set or {}) do
				flowIdByNode[id] = flowIndex
			end
		end
	end
	return flowIdByNode
end

local function buildInputOutputMaps(snapshot)
	local inputsByNode = {}
	local outputsByNode = {}
	if not snapshot or not snapshot.connections then return inputsByNode, outputsByNode end
	for _, c in ipairs(snapshot.connections) do
		if c.fromNodeId and c.toNodeId then
			outputsByNode[c.fromNodeId] = outputsByNode[c.fromNodeId] or {}
			table.insert(outputsByNode[c.fromNodeId], c.toNodeId)
			inputsByNode[c.toNodeId] = inputsByNode[c.toNodeId] or {}
			table.insert(inputsByNode[c.toNodeId], c.fromNodeId)
		end
	end
	return inputsByNode, outputsByNode
end

local function formatInventory(inv)
	if not inv or type(inv) ~= "table" then return "{}" end
	local parts = {}
	for k, v in pairs(inv) do
		if v and v > 0 then
			table.insert(parts, tostring(k) .. "=" .. tostring(v))
		end
	end
	table.sort(parts)
	return "{" .. table.concat(parts, ", ") .. "}"
end

local function formatAttrs(attrs)
	if not attrs or type(attrs) ~= "table" then return "{}" end
	local parts = {}
	for k, v in pairs(attrs) do
		table.insert(parts, tostring(k) .. "=" .. tostring(v))
	end
	table.sort(parts)
	return "{" .. table.concat(parts, ", ") .. "}"
end

local function formatList(ids)
	if not ids or #ids == 0 then return "none" end
	return table.concat(ids, ", ")
end

local function stateToHeaderColor(state)
	local s = state and tostring(state) or ""
	if s == "active" then return Color3.fromRGB(100, 255, 100) end
	if s == "blocked" then return Color3.fromRGB(255, 100, 100) end
	if s == "idle" then return Color3.fromRGB(180, 180, 180) end
	if s == "error" then return Color3.fromRGB(255, 165, 0) end
	return Color3.fromRGB(255, 255, 255)
end

local function createNodeEntry(nodeId, node, inputs, outputs, container, flowId)
	local isExpanded = expanded[nodeId]
	local header = Instance.new("TextButton")
	header.Name = "Header_" .. nodeId:sub(1, 8)
	header.Size = UDim2.new(1, -8, 0, 22)
	header.BackgroundColor3 = Color3.fromRGB(50, 50, 50)
	header.TextColor3 = stateToHeaderColor(node.state)
	header.TextXAlignment = Enum.TextXAlignment.Left
	header.Text = (isExpanded and "[-] " or "[+] ") .. (node.nodeType or "?") .. " " .. nodeId:sub(1, 8) .. "..."
	header.BorderSizePixel = 0
	header.Parent = container

	local detail = Instance.new("Frame")
	detail.Name = "Detail"
	detail.Size = UDim2.new(1, -16, 0, 0)
	detail.BackgroundColor3 = Color3.fromRGB(35, 35, 35)
	detail.BorderSizePixel = 0
	detail.Visible = isExpanded
	detail.Parent = container

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 2)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = detail

	local function addRow(text, order)
		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -8, 0, 16)
		lbl.BackgroundTransparency = 1
		lbl.TextColor3 = Color3.fromRGB(200, 200, 200)
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.Text = text
		lbl.LayoutOrder = order
		lbl.Parent = detail
		return lbl
	end

	addRow("NodeID: " .. nodeId, 1)
	addRow("Type: " .. tostring(node.nodeType or "?"), 2)
	addRow("State: " .. tostring(node.state or "?"), 3)
	addRow("Recipe: " .. tostring(node.recipeId or "none"), 4)
	addRow("Inventory: " .. formatInventory(node.inventory), 5)
	addRow("Inputs: " .. formatList(inputs), 6)
	addRow("Outputs: " .. formatList(outputs), 7)
	addRow("FlowID: " .. tostring(flowId or "-"), 8)
	addRow("Attributes: " .. formatAttrs(node.attributes), 9)

	layout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
		detail.Size = UDim2.new(1, -16, 0, layout.AbsoluteContentSize.Y + 4)
	end)
	detail.Size = UDim2.new(1, -16, 0, layout.AbsoluteContentSize.Y + 4)

	header.Activated:Connect(function()
		expanded[nodeId] = not expanded[nodeId]
		detail.Visible = expanded[nodeId]
		header.Text = (expanded[nodeId] and "[-] " or "[+] ") .. (node.nodeType or "?") .. " " .. nodeId:sub(1, 8) .. "..."
	end)

	return header, detail
end

local function refreshUI(snapshot)
	if not gui or not gui:FindFirstChild("MainFrame") then return end
	local scroll = gui.MainFrame:FindFirstChild("Scroll")
	local container = scroll and scroll:FindFirstChild("NodeList")
	if not container then return end

	-- Snapshot structure: support snapshot.data.nodes (array) or snapshot.nodes
	local nodes = (snapshot and snapshot.data and snapshot.data.nodes) or (snapshot and snapshot.nodes) or nil
	local connections = (snapshot and snapshot.data and snapshot.data.connections) or (snapshot and snapshot.connections) or nil

	-- Clear content once before rendering (scroll content = container)
	container:ClearAllChildren()
	nodeFrames = {}

	-- Re-add list layout so new rows stack (ClearAllChildren removed it)
	local listLayout = Instance.new("UIListLayout")
	listLayout.Name = "NodeListLayout"
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Padding = UDim.new(0, 4)
	listLayout.FillDirection = Enum.FillDirection.Vertical
	listLayout.Parent = container

	if not nodes or type(nodes) ~= "table" then
		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -8, 0, 24)
		lbl.Text = "Ingen snapshot (vent på server / sjekk DEV_MODE)"
		lbl.TextColor3 = Color3.fromRGB(180, 180, 180)
		lbl.Parent = container
		return
	end

	if #nodes == 0 then
		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -8, 0, 24)
		lbl.Text = "Ingen noder i verden. Plasser noen maskiner/conveyors."
		lbl.TextColor3 = Color3.fromRGB(180, 180, 180)
		lbl.Parent = container
		return
	end

	local inputsByNode, outputsByNode = buildInputOutputMaps({ nodes = nodes, connections = connections })

	local snapForGraph = { nodes = nodes, connections = connections }
	local adj = buildAdjacency(snapForGraph)
	local flowSet = getFlowSet(adj, selectedNodeId)
	local flowIds = computeFlowGroups(snapForGraph)

	lastSnapshot = snapshot

	-- Oppdater tittel med antall noder
	local titleLbl = gui.MainFrame:FindFirstChild("Title")
	if titleLbl then
		local connCount = (connections and #connections) or 0
		titleLbl.Text = string.format("Engine Inspector (F8) — %d noder, %d koblinger", #nodes, connCount)
	end

	print("Inspector rendering nodes:", #nodes)

	for idx, node in ipairs(nodes) do
		local nodeId = node.nodeId or ("row_" .. tostring(idx))
		local frame = Instance.new("Frame")
		frame.Name = "Node_" .. tostring(nodeId):sub(1, 8)
		frame.Size = UDim2.new(1, -4, 0, 0)
		frame.AutomaticSize = Enum.AutomaticSize.Y
		frame.BackgroundTransparency = 0
		if nodeId == selectedNodeId then
			frame.BackgroundColor3 = Color3.fromRGB(60, 120, 255)
		elseif flowSet and flowSet[nodeId] then
			frame.BackgroundColor3 = Color3.fromRGB(40, 60, 120)
		else
			frame.BackgroundColor3 = NORMAL_ROW_COLOR
		end
		frame.LayoutOrder = idx
		frame.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				selectedNodeId = nodeId
				if lastSnapshot then
					refreshUI(lastSnapshot)
				end
			end
		end)
		local fl = Instance.new("UIListLayout")
		fl.SortOrder = Enum.SortOrder.LayoutOrder
		fl.Padding = UDim.new(0, 2)
		fl.Parent = frame
		local header, detail = createNodeEntry(nodeId, node, inputsByNode[nodeId] or {}, outputsByNode[nodeId] or {}, frame, flowIds[nodeId])
		header.LayoutOrder = 1
		detail.LayoutOrder = 2
		frame.Parent = container
		nodeFrames[nodeId] = frame
	end

	-- Update canvas size after all rows are added
	local layout = container:FindFirstChild("NodeListLayout")
	if layout then
		scroll.CanvasSize = UDim2.new(0, 0, 0, math.max(layout.AbsoluteContentSize.Y, scroll.AbsoluteSize.Y))
	end
end

local function createGui()
	if gui then gui.Enabled = true return end
	gui = Instance.new("ScreenGui")
	gui.Name = "EngineInspector"
	gui.ResetOnSpawn = false

	local main = Instance.new("Frame")
	main.Name = "MainFrame"
	main.Size = UDim2.new(0, 320, 0, 400)
	main.Position = UDim2.new(1, -330, 0, 10)
	main.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
	main.BorderSizePixel = 1
	main.ClipsDescendants = false
	main.Parent = gui

	-- Drag: tittelbar (TextButton så vi kan dra vinduet)
	local title = Instance.new("TextButton")
	title.Name = "Title"
	title.Size = UDim2.new(1, -28, 0, 24)
	title.Position = UDim2.new(0, 4, 0, 2)
	title.BackgroundTransparency = 1
	title.Text = "Engine Inspector (F8 to toggle)"
	title.TextColor3 = Color3.fromRGB(255, 255, 255)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.AutoButtonColor = false
	title.Parent = main

	local dragging = false
	local dragStartPos = nil
	local dragStartMouse = nil
	title.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			dragStartPos = Vector2.new(main.AbsolutePosition.X, main.AbsolutePosition.Y)
			dragStartMouse = UserInputService:GetMouseLocation()
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = false
		end
	end)
	RunService.RenderStepped:Connect(function()
		if not dragging then return end
		local mouse = UserInputService:GetMouseLocation()
		local delta = mouse - dragStartMouse
		local newX = math.clamp(dragStartPos.X + delta.X, 0, gui.AbsoluteSize.X - main.AbsoluteSize.X)
		local newY = math.clamp(dragStartPos.Y + delta.Y, 0, gui.AbsoluteSize.Y - main.AbsoluteSize.Y)
		main.Position = UDim2.new(0, newX, 0, newY)
	end)

	-- Resize: håndtak nederst til høyre
	local MIN_W, MIN_H = 220, 180
	local MAX_W, MAX_H = 600, 700
	local resizeGrip = Instance.new("TextButton")
	resizeGrip.Name = "ResizeGrip"
	resizeGrip.Size = UDim2.new(0, 20, 0, 20)
	resizeGrip.Position = UDim2.new(1, -22, 1, -22)
	resizeGrip.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
	resizeGrip.Text = ""
	resizeGrip.BorderSizePixel = 0
	resizeGrip.Parent = main
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 4)
	corner.Parent = resizeGrip

	local resizing = false
	local resizeStartSize = nil
	local resizeStartMouse = nil
	resizeGrip.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			resizing = true
			resizeStartSize = main.AbsoluteSize
			resizeStartMouse = UserInputService:GetMouseLocation()
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			resizing = false
		end
	end)
	RunService.RenderStepped:Connect(function()
		if not resizing then return end
		local mouse = UserInputService:GetMouseLocation()
		local delta = mouse - resizeStartMouse
		local newW = math.clamp(resizeStartSize.X + delta.X, MIN_W, MAX_W)
		local newH = math.clamp(resizeStartSize.Y + delta.Y, MIN_H, MAX_H)
		main.Size = UDim2.new(0, newW, 0, newH)
	end)

	local scroll = Instance.new("ScrollingFrame")
	scroll.Name = "Scroll"
	scroll.Size = UDim2.new(1, -8, 1, -36)
	scroll.Position = UDim2.new(0, 4, 0, 28)
	scroll.BackgroundColor3 = Color3.fromRGB(25, 25, 25)
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 6
	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.Parent = main

	local list = Instance.new("UIListLayout")
	list.Name = "HintLayout"
	list.Padding = UDim.new(0, 4)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = scroll

	local container = Instance.new("Frame")
	container.Name = "NodeList"
	container.Size = UDim2.new(1, 0, 0, 0)
	container.AutomaticSize = Enum.AutomaticSize.Y
	container.BackgroundTransparency = 1
	container.Parent = scroll
	local cl = Instance.new("UIListLayout")
	cl.SortOrder = Enum.SortOrder.LayoutOrder
	cl.Parent = container
	cl.FillDirection = Enum.FillDirection.Vertical

	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
end

local function fetchAndRefresh()
	local rf = getRemote()
	if not rf then
		-- Remote ikke opprettet ennå (DEV_MODE eller server ikke klar)
		refreshUI(nil)
		return
	end
	local ok, data = pcall(function()
		return rf:InvokeServer()
	end)
	if ok and data then
		refreshUI(data)
	else
		if gui and gui:FindFirstChild("MainFrame") then
			local scroll = gui.MainFrame:FindFirstChild("Scroll")
			local container = scroll and scroll:FindFirstChild("NodeList")
			if container then
				container:ClearAllChildren()
				local lbl = Instance.new("TextLabel")
				lbl.Size = UDim2.new(1, -8, 0, 24)
				lbl.Text = "Kunne ikke hente snapshot. Sjekk at DEV_MODE er på."
				lbl.TextColor3 = Color3.fromRGB(200, 100, 100)
				lbl.Parent = container
			end
		end
	end
end

local visible = false

local function toggle()
	visible = not visible
	if visible then
		createGui()
		if not gui.Parent then gui.Parent = playerGui end
		fetchAndRefresh()
		task.spawn(function()
			while visible and gui and gui.Parent do
				fetchAndRefresh()
				task.wait(UPDATE_INTERVAL)
			end
		end)
	else
		if gui then gui.Enabled = false end
	end
end

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed then return end
	if input.KeyCode == Enum.KeyCode.F8 then
		toggle()
	end
end)

-- One-time check: if Dev folder and remote exist, allow toggling; else inspector is no-op until server creates them.
if getRemote() then
	-- Server already has dev tools; ready.
end
