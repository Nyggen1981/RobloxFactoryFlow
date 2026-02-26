--[[
	PrefabRegistry - Names of prefabs available for placement.
	Actual models live under ReplicatedStorage.Prefabs[name].
]]

return {
	Machines = {
		"MachineSmall_0in-1out",
		"MachineMedium_2in2out",
		"MachineLarge_4in4out",
	},
	Conveyors = {
		"ConveyorStraight",
		"ConveyorCurveLeft",
		"ConveyorCurveRight",
	},
	Routing = {
		"Splitter",
		"Merger",
		"SmartSplitter",
	},
	Inventory = {
		"Storage",
	},
	Sinks = {
		"Sink",
	},
}
