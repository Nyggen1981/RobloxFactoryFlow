--[[
	BuildSnapPreview.client.lua - Client-side only.
	Realtime snapping preview when placing new nodes. No flow logic.
	Requires: Tool named "BuildTool" (or set BuildSnapPreviewEnabled in ReplicatedStorage),
	          ReplicatedStorage.RequestSnapBuild (RemoteEvent),
	          optional ReplicatedStorage.BuildSnapPreview.PreviewModel (Model to clone).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local INPUT_SOCKET_NAME = "InputSocket"
local OUTPUT_SOCKET_NAME = "OutputSocket"
-- Match prefix so InputSocket, InputSocket1, etc. work (prefab sockets may be numbered after move)
local function isInputSocketName(name)
	return type(name) == "string" and (name == INPUT_SOCKET_NAME or name:sub(1, #INPUT_SOCKET_NAME) == INPUT_SOCKET_NAME)
end
local function isOutputSocketName(name)
	return type(name) == "string" and (name == OUTPUT_SOCKET_NAME or name:sub(1, #OUTPUT_SOCKET_NAME) == OUTPUT_SOCKET_NAME)
end
local SNAP_PREVIEW_RANGE = 15
local VALID_COLOR = Color3.fromRGB(60, 220, 100)
local INVALID_COLOR = Color3.fromRGB(220, 60, 60)

local player = Players.LocalPlayer
local camera = Workspace.CurrentCamera
local previewInstance = nil
local currentTargetSocket = nil
local snapMode = "OutputToInput" -- "OutputToInput" = we have output, find InputSocket; "InputToOutput" = we have input, find OutputSocket

local function getRemoteEvent()
	local rem = ReplicatedStorage:FindFirstChild("RequestSnapBuild")
	if rem and rem:IsA("RemoteEvent") then return rem end
	return nil
end

local function isBuildModeActive(): boolean
	local enabled = ReplicatedStorage:FindFirstChild("BuildSnapPreviewEnabled")
	if enabled and enabled:IsA("BoolValue") then return enabled.Value end
	local char = player.Character
	if not char then return false end
	local tool = char:FindFirstChildOfClass("Tool")
	return tool and tool.Name == "BuildTool"
end

local function getPreviewModel(): Model?
	local folder = ReplicatedStorage:FindFirstChild("BuildSnapPreview")
	if folder and folder:IsA("Folder") then
		local model = folder:FindFirstChild("PreviewModel")
		if model and (model:IsA("Model") or model:IsA("BasePart")) then return model :: Model end
	end
	return nil
end

local function ensurePreview()
	if previewInstance and previewInstance.Parent then return previewInstance end
	local source = getPreviewModel()
	if source then
		previewInstance = source:Clone()
	else
		previewInstance = Instance.new("Part")
		previewInstance.Name = "BuildSnapPreview"
		previewInstance.Size = Vector3.new(2, 1, 1)
		previewInstance.Anchored = true
		previewInstance.CanCollide = false
	end
	previewInstance.Parent = Workspace
	return previewInstance
end

local function destroyPreview()
	if previewInstance then
		previewInstance:Destroy()
		previewInstance = nil
	end
	currentTargetSocket = nil
end

local function getCompatibleSocketName(): string
	if snapMode == "OutputToInput" then return INPUT_SOCKET_NAME end
	return OUTPUT_SOCKET_NAME
end

local function getAllSocketsOfType(socketName)
	local list = {}
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if not desc:IsA("Attachment") then continue end
		local match = (socketName == INPUT_SOCKET_NAME and isInputSocketName(desc.Name)) or (socketName == OUTPUT_SOCKET_NAME and isOutputSocketName(desc.Name))
		if match then table.insert(list, desc) end
	end
	return list
end

local function raycastMouse(): Vector3?
	local mouse = player:GetMouse()
	local unitRay = camera:ScreenPointToRay(mouse.X, mouse.Y)
	local result = Workspace:Raycast(unitRay.Origin, unitRay.Direction * 500)
	if result then return result.Position end
	return unitRay.Origin + unitRay.Direction * 20
end

local function findNearestSocket(nearPosition: Vector3): (Attachment?, boolean)
	local socketName = getCompatibleSocketName()
	local sockets = getAllSocketsOfType(socketName)
	local nearest = nil
	local nearestDist = SNAP_PREVIEW_RANGE + 1
	for _, att in ipairs(sockets) do
		if not att.Parent then continue end
		local dist = (att.WorldPosition - nearPosition).Magnitude
		if dist < nearestDist then
			nearestDist = dist
			nearest = att
		end
	end
	local valid = nearest ~= nil and nearestDist <= SNAP_PREVIEW_RANGE
	return nearest, valid
end

local function setPreviewColor(valid: boolean)
	if not previewInstance then return end
	local color = valid and VALID_COLOR or INVALID_COLOR
	if previewInstance:IsA("BasePart") then
		previewInstance.Color = color
	elseif previewInstance:IsA("Model") then
		for _, desc in ipairs(previewInstance:GetDescendants()) do
			if desc:IsA("BasePart") then desc.Color = color end
		end
	end
end

local function updatePreview()
	if not isBuildModeActive() then
		destroyPreview()
		return
	end
	local rayPos = raycastMouse()
	if not rayPos then return end
	local targetSocket, valid = findNearestSocket(rayPos)
	currentTargetSocket = targetSocket
	ensurePreview()
	if targetSocket then
		previewInstance.CFrame = targetSocket.WorldCFrame
		if previewInstance:IsA("Model") then
			previewInstance:PivotTo(targetSocket.WorldCFrame)
		else
			previewInstance.CFrame = targetSocket.WorldCFrame
		end
	else
		previewInstance.CFrame = CFrame.new(rayPos)
		if previewInstance:IsA("Model") then
			previewInstance:PivotTo(CFrame.new(rayPos))
		else
			previewInstance.CFrame = CFrame.new(rayPos)
		end
	end
	setPreviewColor(valid)
end

local function onPlaceRequested()
	local rem = getRemoteEvent()
	if not rem then return end
	if not currentTargetSocket then return end
	rem:FireServer(currentTargetSocket)
end

RunService.RenderStepped:Connect(function()
	if not isBuildModeActive() then
		destroyPreview()
		return
	end
	updatePreview()
end)

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed then return end
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		if isBuildModeActive() then
			onPlaceRequested()
		end
	end
end)

player.CharacterRemoving:Connect(function()
	destroyPreview()
end)
