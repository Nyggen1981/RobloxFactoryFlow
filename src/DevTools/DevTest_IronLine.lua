--[[
	DevTest_IronLine - Runtime test builder using ONLY FactoryAPI.
	Spawns miner, conveyors, smelter, storage; connects them; sets recipes and optional attributes.
	NO internal engine access.
]]

local FactoryAPI = require(script.Parent.Parent.FactoryAPI)
local FactoryEngine = require(script.Parent.Parent.FactoryEngine)

local DevTest_IronLine = {}

function DevTest_IronLine.run()
	print("[DEVTEST] Building Iron Line")

	FactoryEngine.beginBuild()

	--------------------------------------------------
	-- POSITIONS (adjust if needed)
	--------------------------------------------------

	local minerPos = Vector3.new(0, 1, 0)
	local conv1Pos = Vector3.new(6, 0.5, 0)
	local smelterPos = Vector3.new(12, 1, 0)
	local conv2Pos = Vector3.new(18, 0.5, 0)
	local storagePos = Vector3.new(24, 1, 0)

	local rot = Vector3.new(0, 0, 0)

	--------------------------------------------------
	-- SPAWN
	--------------------------------------------------

	local minerR = FactoryAPI.spawnNode(nil, { type = "MachineSmall_0in-1out", position = minerPos, rotation = rot })
	local conv1R = FactoryAPI.spawnNode(nil, { type = "ConveyorStraight3", position = conv1Pos, rotation = rot })
	local smelterR = FactoryAPI.spawnNode(nil, { type = "MachineMedium_2in2out", position = smelterPos, rotation = rot })
	local conv2R = FactoryAPI.spawnNode(nil, { type = "ConveyorStraight3", position = conv2Pos, rotation = rot })
	local storageR = FactoryAPI.spawnNode(nil, { type = "Storage", position = storagePos, rotation = rot })

	local miner = (minerR.success and minerR.data and minerR.data.nodeId) or nil
	local conv1 = (conv1R.success and conv1R.data and conv1R.data.nodeId) or nil
	local smelter = (smelterR.success and smelterR.data and smelterR.data.nodeId) or nil
	local conv2 = (conv2R.success and conv2R.data and conv2R.data.nodeId) or nil
	local storage = (storageR.success and storageR.data and storageR.data.nodeId) or nil

	if not (miner and conv1 and smelter and conv2 and storage) then
		warn("[DEVTEST] Iron Line: one or more nodes failed to spawn. Check prefab names (e.g. UniversalMachine, ConveyorStraight1/3, Storage).")
		return
	end

	FactoryEngine.endBuild()

	--------------------------------------------------
	-- ATTRIBUTES (optional)
	--------------------------------------------------

	FactoryAPI.setAttributes(nil, conv1, {
		travelSpeed = 1,
	})

	FactoryAPI.setAttributes(nil, conv2, {
		travelSpeed = 1,
	})

	--------------------------------------------------
	-- RECIPES
	--------------------------------------------------

	FactoryAPI.setRecipe(nil, miner, "MineIron")
	FactoryAPI.setRecipe(nil, smelter, "SmeltIron")

	print("[DEVTEST] Iron line built")
end

return DevTest_IronLine
