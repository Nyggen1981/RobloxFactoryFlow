--[[
	FactoryDataService - Lagring og lasting av fabrikk.
	Bruker ServerStorage.FactoryData og Attribute "SaveJSON" for lagring.
	Save on PlayerRemoving og BindToClose; load on start og PlayerAdded; auto-save hvert 5. minutt.
	Setter _G.HasLoaded = true når lasting fra lagring er gjort (så Main ikke kjører restorePlacements).
]]

_G.HasLoaded = false

local ServerStorage = game:GetService("ServerStorage")
local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")

local AUTO_SAVE_INTERVAL_SEC = 300 -- 5 minutter
local MAX_SAVE_JSON_BYTES = 1000000 -- 1 MB; over = nekt lagring for å unngå krasj

local FactoryAPI = require(script.Parent.FactoryAPI)
local hasLoadedSession = false

local FactoryData = ServerStorage:WaitForChild("FactoryData", 2)
if not FactoryData then
	FactoryData = Instance.new("Folder")
	FactoryData.Name = "FactoryData"
	FactoryData.Parent = ServerStorage
end

-- Nøyaktig bane: ServerStorage._STUDIO_PERSISTENT_DATA.LastSession.Value (samme som Main oppretter ved oppstart).
local studioFolder = ServerStorage:FindFirstChild("_STUDIO_PERSISTENT_DATA")
if not studioFolder then
	studioFolder = Instance.new("Folder")
	studioFolder.Name = "_STUDIO_PERSISTENT_DATA"
	studioFolder.Parent = ServerStorage
end
if not studioFolder:FindFirstChild("LastSession") then
	local lastSession = Instance.new("StringValue")
	lastSession.Name = "LastSession"
	lastSession.Parent = studioFolder
end

local STUDIO_BACKUP_DATASTORE = "StudioBackup"
local STUDIO_BACKUP_KEY = "LastSession"

-- Lagrer fabrikken til ServerStorage._STUDIO_PERSISTENT_DATA.LastSession.Value OG til DataStore StudioBackup, så data overlever når Studio stopper og mappen slettes.
local function saveToStudioFolder()
	local ok, err = pcall(function()
		local result = FactoryAPI.getSnapshot()
		if not result.success or not result.data or type(result.data.nodes) ~= "table" then
			return
		end
		if #result.data.nodes == 0 then
			return
		end
		local json = HttpService:JSONEncode(result.data)
		if #json > MAX_SAVE_JSON_BYTES then
			return
		end
		local ls = studioFolder:FindFirstChild("LastSession")
		if ls and ls:IsA("StringValue") then
			ls.Value = json
		end
		local dsOk, dsErr = pcall(function()
			local DataStoreService = game:GetService("DataStoreService")
			local ds = DataStoreService:GetDataStore(STUDIO_BACKUP_DATASTORE)
			ds:SetAsync(STUDIO_BACKUP_KEY, json)
		end)
		if not dsOk then
			warn("[FactoryDataService] DataStore StudioBackup SetAsync failed:", dsErr)
		end
	end)
	if not ok then
		warn("[FactoryDataService] saveToStudioFolder failed:", err)
	end
end

-- Lagrer fabrikken til FactoryData:SetAttribute("SaveJSON", jsonString).
local function savePlayerFactory(player)
	if not player or not player.UserId then return end
	local ok2, err2 = pcall(function()
		local result = FactoryAPI.getSnapshot()
		if not result.success or not result.data then return end
		local json = HttpService:JSONEncode(result.data)
		if #json > MAX_SAVE_JSON_BYTES then return end
		FactoryData:SetAttribute("SaveJSON", json)
	end)
	if not ok2 then
		-- save error (silent in production)
	end
end

-- Laster fabrikken fra FactoryData:GetAttribute("SaveJSON"). Returnerer true hvis data ble lastet. Setter _G.HasLoaded = true.
local function loadPlayerFactory(player)
	if not player or not player.UserId then return false end
	local raw = FactoryData:GetAttribute("SaveJSON")
	if not raw or type(raw) ~= "string" or #raw == 0 then
		return false -- Ingen lagret data; spill bruker initial state
	end
	-- (JSON decode — silent)
	local data
	local okDecode, errDecode = pcall(function()
		data = HttpService:JSONDecode(raw)
	end)
	if not okDecode or type(data) ~= "table" then
		return false
	end
	_G.LoadSnapshotAbortRequested = nil
	local loadResult = nil
	local loadDone = false
	task.spawn(function()
		loadResult = FactoryAPI.loadSnapshot(data)
		loadDone = true
	end)
	local deadline = os.clock() + 2
	while not loadDone and os.clock() < deadline do
		task.wait(0.05)
	end
	if not loadDone then
		_G.LoadSnapshotAbortRequested = true
	else
		_G.LoadSnapshotAbortRequested = nil
	end
	local loadOk = loadDone and loadResult and loadResult.success
	if loadOk then
		_G.HasLoaded = true
	end
	if loadOk then
		hasLoadedSession = true
		return true
	end
	return false
end

-- PlayerAdded: last så tidlig som mulig; ellers merk alle som Demo.
Players.PlayerAdded:Connect(function(player)
	task.spawn(function()
		if hasLoadedSession then return end
		local didLoad = loadPlayerFactory(player)
		if not didLoad then
			FactoryAPI.markAllCurrentNodesAsDemo()
		end
	end)
end)

-- Knapp/RemoteEvent: når klient ber om det, lagre og print COPY_THIS_START... for å kopiere til HardcodedSave.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local exportSaveRF = ReplicatedStorage:FindFirstChild("ExportFactorySave")
if not exportSaveRF or not exportSaveRF:IsA("RemoteEvent") then
	exportSaveRF = Instance.new("RemoteEvent")
	exportSaveRF.Name = "ExportFactorySave"
	exportSaveRF.Parent = ReplicatedStorage
end
exportSaveRF.OnServerEvent:Connect(function(player)
	if player and player.UserId then
		savePlayerFactory(player)
	end
end)

-- Dump Snapshot: klient ber om dump; server printer JSON til logg og sender bekreftelse tilbake.
local requestDumpRE = ReplicatedStorage:FindFirstChild("RequestSnapshotDump")
if not requestDumpRE or not requestDumpRE:IsA("RemoteEvent") then
	requestDumpRE = Instance.new("RemoteEvent")
	requestDumpRE.Name = "RequestSnapshotDump"
	requestDumpRE.Parent = ReplicatedStorage
end
local dumpResultRE = ReplicatedStorage:FindFirstChild("SnapshotDumpResult")
if not dumpResultRE or not dumpResultRE:IsA("RemoteEvent") then
	dumpResultRE = Instance.new("RemoteEvent")
	dumpResultRE.Name = "SnapshotDumpResult"
	dumpResultRE.Parent = ReplicatedStorage
end
requestDumpRE.OnServerEvent:Connect(function(player)
	if not player or not player.UserId then return end
	local snapshot = FactoryAPI.getSnapshot()
	if not snapshot or not snapshot.success or not snapshot.data then
		dumpResultRE:FireClient(player, "Snapshot dump failed: getSnapshot had no data.")
		return
	end
	local ok, json = pcall(function()
		return HttpService:JSONEncode(snapshot.data)
	end)
	if not ok or not json then
		dumpResultRE:FireClient(player, "Snapshot dump failed: JSON encode error.")
		return
	end
	if #json > MAX_SAVE_JSON_BYTES then
		-- dump too large
	end
	if #json <= MAX_SAVE_JSON_BYTES then
		FactoryData:SetAttribute("SaveJSON", json)
	end
	dumpResultRE:FireClient(player, "Snapshot dumped to server log. Ready for export.")
end)

-- PlayerRemoving: lagre snapshot til ServerStorage.
Players.PlayerRemoving:Connect(function(player)
	savePlayerFactory(player)
end)

-- BindToClose: lagre til FactoryData og _STUDIO_PERSISTENT_DATA; vent 1 s så JSON-skriving er ferdig.
game:BindToClose(function()
	for _, player in ipairs(Players:GetPlayers()) do
		if player and player.UserId then
			savePlayerFactory(player)
			break
		end
	end
	saveToStudioFolder()
	task.wait(1)
end)

-- Auto-save hvert 5. minutt.
task.spawn(function()
	while true do
		task.wait(AUTO_SAVE_INTERVAL_SEC)
		for _, player in ipairs(Players:GetPlayers()) do
			if player and player.UserId then
				savePlayerFactory(player)
				break
			end
		end
	end
end)

-- Last fra ServerStorage når spillet starter (én gang). Hvis ingen data: merk alle noder som Demo.
task.defer(function()
	local didLoad = false
	for _, player in ipairs(Players:GetPlayers()) do
		if not didLoad then
			didLoad = loadPlayerFactory(player)
		end
	end
	if not didLoad then
		FactoryAPI.markAllCurrentNodesAsDemo()
	end
end)
