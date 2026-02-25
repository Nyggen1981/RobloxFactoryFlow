# Factory Flow — Developer Documentation

Documentation of fields, attributes and API for the Factory Flow system.

---

## 1. Overview

Factory Flow is **attribute-driven**: any Part/Model with the **NodeType** attribute is automatically discovered and connected to the Flow engine. Connections are managed by **Attachments** (OutputSocket / InputSocket). ProcessorNode uses **only RecipeId**; without a recipe, it accepts/produces nothing.

**Zero-setup (AutoBootstrap):** On startup, **AutoBootstrap** scans the workspace for instances with **NodeType**, calls **NodeFactory.register(instance)** for each, then runs **SocketConnector.scanAndConnect()**. Sockets are discovered automatically: all Attachments named **InputSocket** or **OutputSocket** (e.g. InputSocket, InputSocket1, OutputSocket2) are used without manual mapping. **SNAP_DISTANCE** controls the proximity requirement for connections; only non-already-connected pairs are connected.

### 1.1 Engine core vs adapter
                                                                                                                                                        
- **Engine core (source of truth):** Flow (nodes, connections, inventory, recipe execution), NodeDefinitions (maxInputs/maxOutputs), deterministic tick. The simulation graph is authoritative; workspace/attachments are **not** source of truth.
- **Adapter layer:** SocketConnector (socket scanning, attachment detection, distance/facing checks) only **suggests** connections. The engine validates (e.g. against NodeDefinitions) and applies. Visual positioning and runtime placement helpers live in the adapter layer.
- **Build phase:** Use **FactoryEngine.beginBuild()** before spawning multiple nodes and **FactoryEngine.endBuild()** after all are placed. During build, simulation does not run; connections are built once at **endBuild()**.

### 1.2 Event ordering

Events are emitted in a consistent order: **nodePlaced** (or nodeCreated) before **connectionsUpdated**. Connection events are never emitted before the node is placed. After a build, **connectionsUpdated** fires once when **endBuild()** completes.

### 1.3 API results (strict response format)

Every FactoryAPI call returns **{ success = boolean, reason = string, data = optional }**. No silent failures. Use `result.success` and `result.data` (e.g. `result.data.nodeId`, `result.data.nodes`).

### 1.4 FactoryAPI V1 — full control

- **Node:** `placeNode(config)` (config: type, position, orientation?, attributes?), `bulkPlaceNodes(configs)` (batch-plassering med beginBuild/endBuild), `removeNode(player, nodeId)` or `removeNode(instance)` (sikker fjerning ut fra Workspace-instans), `removeNodeByInstance(instance)`, `getNode(nodeId)`, `getAllNodes()`, `getNodeIds()`, `canAfford(nodeType, playerInventory)` (sjekk byggekostnad mot beholdning).
- **Connections:** `connectNodes(player, outputNodeId, inputNodeId)`, `disconnectNodes(player, connectionId)` (connectionId = `"fromNodeId->toNodeId"`), `getConnections()`.
- **Recipe:** `setRecipe(player, nodeId, recipeId)`, `clearRecipe(player, nodeId)`. Returns descriptive error if recipe not found.
- **Attributes:** `setAttribute(player, nodeId, key, value)`, `getAttributes(nodeId)` (validated against NodeDefinitions).
- **State / inventory:** `getNodeState(nodeId)`, `getInventory(nodeId)`.
- **Snapshot:** `getWorldSnapshot()` — nodes, connections, attributes, recipes, inventory, state; no workspace dependency for structure.
- **Events:** `FactoryAPI.subscribe(eventName, callback)` (alias: `on()`). Returns `true` on success. Supported events listed in `FactoryAPI.EVENTS`: nodePlaced, nodeRemoved, nodeCreated, connectionAdded, connectionRemoved, connectionsUpdated, flowConnected, recipeSet, nodeStateChanged, inventoryChanged, itemProduced, itemMoved, nodeStarved, nodeBlocked, flowResumed, attributesChanged, nodeMoved, worldSnapshot, routingDecision.
- **Validation:** All API calls return `{ success = false, reason = "descriptive message" }` on invalid input (missing fields, NaN positions, unknown recipes, etc.).

### 1.5 placeNode flow (handler contract)

**Config:** `type` or `nodeType` (prefab name), `position` or `cframe` (Vector3 or CFrame), optional `orientation`, `attributes`, `ownerId`. API normalises to `type`/`position` before calling the handler.

**What the handler does (see Main.server.lua):**

1. Resolve prefab: `ReplicatedStorage.Prefabs:FindFirstChild(config.type)` (or equivalent).
2. Clone, set attributes (NodeType, InstanceId, etc.), `instance:PivotTo(cframe)`, `instance.Parent = Workspace`.
3. Register in engine: `NodeFactory.register(instance)` — this runs `NodeFactory.create(instance, flow)`, then `flow.registerNode(node)` and `SocketConnector.registerNodeInstance(instance, node)`. Do **not** call `NodeFactory.create(instance, config.attributes)`; the second argument is the Flow instance, and attributes are applied by the API after the handler returns.
4. Connections: `SocketConnector.connectSingle(instance)` for targeted scanning (only the new node and neighbors within ~15 studs). Full factory scan remains `SocketConnector.scanAndConnect()` (e.g. at endBuild or on interval).
5. Optional: set `node.ownerId` from `config.ownerId`, emit `nodePlaced`, then return `node.id`.

API return: `{ success = true, data = { nodeId = nodeId } }`. Instance is not exposed in the API.

### 1.6 bulkPlaceNodes(configs)

Batch-plassering av mange noder. Wrapper `FactoryEngine.beginBuild()` / `endBuild()` slik at simulering pauses og connections bygges én gang.

```lua
local result = FactoryAPI.bulkPlaceNodes({
    { type = "Conveyor", position = Vector3.new(10, 0, 0) },
    { type = "Conveyor", position = Vector3.new(14, 0, 0) },
    { type = "UniversalMachine", position = Vector3.new(18, 0, 0), attributes = { RecipeId = "IronSmelt" } },
})
-- result.data.nodeIds = { "Node_10_0_0", "Node_14_0_0", "Node_18_0_0" }
-- result.data.errors = nil (or list of { index, reason })
```

Emitter `connectionsUpdated` etter at alle noder er plassert og connections er bygget.

---

## 2. Part/Model Attributes (Roblox Studio)

These attributes are set on **Instances** (Part or Model) that are direct children of Workspace. NodeFactory reads them when creating nodes.

| Attribute      | Type    | Required | Used by        | Description |
|----------------|---------|----------|----------------|-------------|
| **NodeType**   | string  | Yes      | All            | Nodetype: `ProcessorNode`, `TransportNode`, `RoutingNode`, `StorageNode`, `SinkNode`. I Studio settes verdien til tilsvarende (f.eks. Machine → ProcessorNode, Conveyor → TransportNode). |
| **MachineId**  | string  | No       | ProcessorNode, StorageNode | Display name. Fallback: `instance.Name`. |
| **RecipeId**   | string  | No (ProcessorNode) | ProcessorNode | Initial/default recipe. Used if **CurrentRecipe** is not set. Also accepts **RecipeID**. |
| **CurrentRecipe** | string | No | ProcessorNode | Runtime-selected recipe (set when player selects in machine GUI). Takes priority over RecipeId. |
| **MaxInputs**  | number  | No       | ProcessorNode | Max number of *input* slots for recipe selection. Only recipes with `count(inputs) <= MaxInputs` are shown. |
| **MaxOutputs** | number  | No       | ProcessorNode | Max number of *output* slots for recipe selection. Only recipes with `count(outputs) <= MaxOutputs` are shown. |
| **MachineTags** | string | No | ProcessorNode | Comma-separated list of tags (e.g. `"smelting,mining"`). When set: only recipes where all `requiredTags` exist on the machine are shown. **Missing attribute** = no tag filter. |
| **Throughput** | number  | No       | ProcessorNode, TransportNode | **ProcessorNode:** not used (crafting by recipe.craftTime). **TransportNode:** items per second (default 2). |
| **InventorySize** | number | No | ProcessorNode, StorageNode, TransportNode | **ProcessorNode/StorageNode:** max items in inventory (default 1000). **TransportNode:** queue capacity (default 100). |
| **TravelTime**    | number | No | TransportNode | Seconds before an item can be taken from the belt (simulated travel time). Default 0.25. |
| **PullRate**      | number | No | SinkNode | Items per second the sink pulls from upstreams (default 10). |

### Example (ProcessorNode med recipe)

- `NodeType` = `"Machine"` (→ ProcessorNode)
- `RecipeId` = `"CopperSmelt"` (eller **CurrentRecipe** etter valg i GUI)
- `MaxInputs` = `2`, `MaxOutputs` = `2` (for oppslagsliste)
- `MachineId` = `"CopperSmelter"` (valgfri)
- `InventorySize` = `500` (valgfri)

Spilleren velger recipe via ProximityPrompt. Filtrering: kapasitet (MaxInputs/MaxOutputs); ved **MachineTags** også tag-filter. Valget lagres som **CurrentRecipe**. Tag-konstanter: `src/ProductionTags.lua`.

### Example (TransportNode)

- `NodeType` = `"Conveyor"` (→ TransportNode)
- `Throughput` = `3`
- `InventorySize` = `100`
- `TravelTime` = `1.5` (valgfri; sekunder før vare kan tas)

### Example (StorageNode)

- `NodeType` = `"Storage"` (→ StorageNode)
- `MachineId` = `"MainStorage"`
- `InventorySize` = `2000`

### Build mode and UniversalMachine prefab (pivot)

For the placed machine to land **exactly** where the ghost is shown, the prefab **ReplicatedStorage.Prefabs.UniversalMachine** must have the correct pivot. Ghost and spawn use the same pivot — no offset in code.

**How to set the pivot in Studio:**

1. Open the prefab **UniversalMachine** (under ReplicatedStorage → Prefabs).
2. Select the model (Model, not just a Part).
3. **Model** tab → **Pivot** → **Edit Pivot**.
4. Move the pivot to the placement origin (usually the **center bottom** of the machine, where it meets the floor).
5. Alternatively: have a **PrimaryPart** placed at the desired placement point, and let the pivot follow it.

The ghost is a plain **Clone()** of the prefab (only visual changes: Transparency, CanCollide). The server does **Clone()** and **PivotTo(pivotCFrame)** without re-snap or offset. If ghost and spawn still don't match, check that the prefab pivot in Studio is set as described above.

---

## 3. Node Types and Behaviour

### 3.1 ProcessorNode (multi-input / multi-output)

- **Engine type:** ProcessorNode. I Studio: `NodeType` = `"Machine"`.
- **Required:** `RecipeId` (peker på definert recipe).
- **Behaviour:** Aksepterer kun varer i `recipe.inputs`, crafter etter `recipe.craftTime`, produserer kun `recipe.outputs`. Uten gyldig RecipeId aksepterer/produserer den ingenting.

**Arkitektur:** `ProcessorNode.maxInputSockets = 4`, `maxOutputSockets = 4`. Recipe styrer faktisk behov. **Input:** iterer upstreams, peek → hvis recipe aksepterer, pull. **Crafting:** når inventory dekker `recipe.inputs`, konsumer og legg alle `recipe.outputs` i intern FIFO output-kø. **Output:** `tryTakeItem()` returnerer neste fra køen. Kun pull, aldri push.

### 3.2 TransportNode

- **Engine type:** TransportNode. I Studio: `NodeType` = `"Conveyor"`.
- **Behaviour:** FIFO-kø med **travel time**: vare lagrer `enterTime`, kan bare peek/take når `currentTime >= enterTime + travelTime`. **TravelTime = 0** gir umiddelbar tilgjengelighet. Debug-farger: hvit (tom), grønn (har varer), rød (full).

### 3.3 RoutingNode (Splitter)

- **Engine type:** RoutingNode. I Studio: `NodeType` = `"Splitter"` (én inn, flere ut).
- **Bruker ikke RecipeId.** Kun routing. Pass-through; nedstrøms puller on-demand.
- **Behaviour:** Én input → flere outputs. Round-robin fra input. Én **InputSocket**, flere **OutputSocket**.

**Filter per output:**

- **ITEM** (f.eks. `"CopperBar"`): Kun den outputen får varen.
- **ANY**: Catch-all (round-robin med andre ANY).
- **NONE**: Den outputen får aldri varer.

API: `routingNode:setFilter(outputNode, itemId)` med `RoutingNode.FILTER_ANY` / `FILTER_NONE`. Attributter: **FilterR**, **FilterF**, **FilterL**.

### 3.4 RoutingNode (Merger)

- **Engine type:** RoutingNode. I Studio: `NodeType` = `"Merger"` (flere inn, én ut).
- **Bruker ikke RecipeId.** Pass-through; nedstrøms puller, merger puller round-robin fra inputs.
- **Behaviour:** Flere inputs → én output. Flere **InputSocket**, én **OutputSocket**.

### 3.5 StorageNode

- **Engine type:** StorageNode (ProcessorNode med `isStorage = true`). I Studio: `NodeType` = `"Storage"`.
- **Behaviour:** Aksepterer alle varer opp til kapasitet (ingen recipe). Slot-basert lagring (stacks, max slots, stack limit).

### 3.6 SinkNode

- **Engine type:** SinkNode. I Studio: `NodeType` = `"Sink"`.
- **Behaviour:** Dedicated consumer — `canAccept` alltid true. Puller fra alle upstreams etter **pull rate**, «sletter» varer (ingen inventory). Teller **total destroyed**. Ingen outputs.

---

## 4. RecipeDefinitions — API and Fields

Recipes are defined in `RecipeDefinitions.lua` and referenced with **RecipeId** on machines.

### 4.1 Recipe object (internal structure)

| Field        | Type   | Description |
|--------------|--------|-------------|
| **id**       | string | Unique recipe ID (e.g. `"CopperSmelt"`). |
| **inputs**   | table  | `{ [itemId] = count }` — e.g. `{ CopperOre = 1 }`. |
| **outputs**  | table  | `{ [itemId] = count }` — e.g. `{ CopperBar = 1 }`. |
| **craftTime** | number | Seconds per craft (default 1). |

### 4.2 define(recipe)

Advanced API: registers a recipe with full control.

```lua
RecipeDefinitions.define({
    id = "Alloy",
    inputs = { CopperBar = 1, IronBar = 1 },
    outputs = { Alloy = 1 },
    craftTime = 4
})
```

| Field        | Required | Description |
|--------------|----------|-------------|
| **id**       | Yes      | Unique string. |
| **inputs**   | No (default `{}`) | Table `[itemId] = count`. |
| **outputs**  | No (default `{}`) | Table `[itemId] = count`. |
| **craftTime** | No (default 1) | Seconds. |

#### Output only (miner / producer)

For machines that only produce (no input), use **inputs = {}**. **craftTime** is then the interval in seconds between each unit produced.

```lua
-- Miner: produces CopperOre every 2 seconds
RecipeDefinitions.define({ id = "MinerCopper", inputs = {}, outputs = { CopperOre = 1 }, craftTime = 2 })

-- Iron miner
RecipeDefinitions.define({ id = "MinerIron", inputs = {}, outputs = { IronOre = 1 }, craftTime = 2 })
```

In Roblox Studio: set **RecipeId** on the Part/Model to e.g. `"MinerCopper"`. The machine then accepts nothing and only outputs the defined output.

### 4.3 simple(...)

Simple API for 1 input → 1 output or table form.

**Variant A — three strings (1→1, craftTime = 1):**

```lua
RecipeDefinitions.simple("IronSmelt", "IronOre", "IronBar")
```

| Argument       | Type   | Description |
|----------------|--------|-------------|
| **id**         | string | Recipe ID. |
| **inputItem**  | string | One input type (count 1). |
| **outputItem** | string | One output type (count 1). |

**Variant B — one table (with optional time and multiple input/output):**

```lua
RecipeDefinitions.simple({
    id = "CopperSmelt",
    input = "CopperOre",
    output = "CopperBar",
    time = 3
})
```

| Field     | Required | Description |
|-----------|----------|-------------|
| **id**    | Yes      | Recipe ID. |
| **input** | Yes      | String (one type, count 1) or table `{ [itemId] = count }`. |
| **output** | Yes     | String (one type, count 1) or table `{ [itemId] = count }`. |
| **time**  | No (default 1) | craftTime in seconds. |

### 4.4 getRecipe(recipeId)

Returns the recipe table for a given ID, or `nil`.

```lua
local recipe = RecipeDefinitions.getRecipe("CopperSmelt")
```

### 4.5 getAllRecipes()

Returns a list of all registered recipes.

### 4.6 Factory Database and Editor (data as source)

**Items.lua and Recipes.lua are the single source of truth.** No DataStore for this data.

- **ReplicatedStorage/FactoryDatabase/Items.lua** — ModuleScript returning a table with `{ id, name, icon }` per item.
- **ReplicatedStorage/FactoryDatabase/Recipes.lua** — ModuleScript returning a table with `{ id, inputs, outputs, craftTime }` per recipe. Optional: **requiredTags** = `{ "smelting", ... }` for tag-based compatibility with machines (MachineTags).

**FactoryDatabaseService** (server): On startup, data is loaded only from these modules → `runtimeItems` and `runtimeRecipes`. **SaveToFiles()** serializes runtime to Lua and writes to `ModuleScript.Source` for Items and Recipes (i.e. changes are saved in the modules in the place). With Rojo, project files are synced from disk to Roblox; changes made in the editor only update ModuleScript.Source in-game, not automatically the files on disk.

**RecipeDatabaseService** (server): Reads only from FactoryDatabaseService runtime. `getAllItems()`, `getAllRecipes()`, `getCompatibleRecipes(...)`. On startup, RecipeDefinitions is populated from runtime so NodeFactory/ProcessorNode works.

**Factory Editor** (StarterGui/FactoryEditorGui): GUI with tabs **Items** and **Recipes**. **Save** sends runtime to server, which writes to Items.lua/Recipes.lua (ModuleScript.Source). All gameplay reads only from runtime.

**Writing to ModuleScript.Source:** Regular scripts don't have permission to write to `Source` (requires PluginOrOpenCloud). When Save fails with that error, the server returns the generated Lua to the client, which forwards it to a **plugin**. Install the plugin file `plugin/FactoryEditorSave.lua` in Roblox Studio (copy to `%LocalAppData%\Roblox\Plugins\`) so Save in the editor will update the Items and Recipes modules during Play via the plugin.

---

## 5. Programmatic Nodes (options for .new())

Ved å opprette noder i kode (ikke NodeFactory) brukes disse opsjonstabellene. Typenavn er engine-typer: ProcessorNode, TransportNode, RoutingNode, StorageNode, SinkNode.

### 5.1 ProcessorNode.new(options)

| Field             | Type    | Required | Description |
|-------------------|---------|----------|-------------|
| **name**          | string  | No       | Display name (default `"Processor"`). |
| **recipe**        | table   | No*      | Recipe fra RecipeDefinitions.getRecipe. Uten recipe og uten isStorage aksepterer/produserer noden ingenting. |
| **allowedInputs** | table   | No       | `{ [itemId] = true }` — satt fra recipe.inputs av NodeFactory. |
| **maxInput**      | number  | No       | Maks antall varer i inventory (default 1000). |
| **isStorage**     | boolean | No       | `true` = StorageNode (aksepterer og viderefører alt). |

### 5.2 TransportNode.new(options)

| Field        | Type   | Required | Description |
|--------------|--------|----------|-------------|
| **flowRate** | number | No       | Varer per sekund (default 2). |
| **capacity** | number | No       | Maks kølengde (default 100). |
| **travelTime** | number | No    | Sekunder før vare kan tas (simulert reisetid; default 0.25). |

### 5.3 RoutingNode.new()

Ingen opsjoner; standard oppførsel (Splitter eller Merger avhenger av antall inputs/outputs).

### 5.4 SinkNode.new(options)

| Field        | Type   | Required | Description |
|--------------|--------|----------|-------------|
| **pullRate** | number | No       | Items per second pulled from upstreams (default 10). |

---

## 6. NodeDefinitions — cost og canAfford

Hver nodetype har en **cost**-definisjon i `NodeDefinitions.definitions`: `cost = { { itemId = "IronPlate", amount = 50 }, ... }`. Brukes for byggekostnad (ConstructionService trekker valuta; API leverer data).

- **NodeDefinitions.getCost(flowType)** — returnerer cost-tabellen for typen (eller `{}`). `flowType` er engine-typen: ProcessorNode, TransportNode, RoutingNode, StorageNode, SinkNode.
- **FactoryAPI.canAfford(nodeType, playerInventory)** — `nodeType` er engine-typen (ProcessorNode, TransportNode, …). `playerInventory` er tabell `{ [itemId] = amount }`. Returnerer `true` bare når spilleren har nok av alle cost-entries. Selve trekket gjøres i ConstructionService.

### 6.1 Snapshot — lagring og lasting av fabrikk

**FactoryAPI.getSnapshot()** returnerer en tabell (JSON-vennlig) som representerer hele fabrikken: noder (nodeId, flowType, cframe, inventory/slots/queue, state, recipeId, attributes, koblinger), samt **connections**. Snapshotet inneholder kun rådata (strenger, tall, boolske, tabeller); ingen Instance-referanser, så det kan lagres i DataStore.

**FactoryAPI.loadSnapshot(snapshotData)** gjenoppbygger fabrikken: kaller først **FactoryAPI.clearFactory()**, oppretter fysiske modeller via placeNode-handleren, gjenoppretter logiske noder og inventory/slots/kø/tilstand, deretter alle koblinger. Versjonssjekk (`version = 1`); én korrupt node krasjer ikke hele lasting (pcall per node).

**DataStore-eksempel:** Lagre med `local r = FactoryAPI.getSnapshot(); if r.success then DataStore:SetAsync(userId, HttpService:JSONEncode(r.data)) end`. Laste med `local data = HttpService:JSONDecode(DataStore:GetAsync(userId)); FactoryAPI.loadSnapshot(data)`. Prefab-mapping (flowType → prefab-navn) styres med **FactoryAPI.setFlowTypeToPrefab(map)** eller standard (ProcessorNode/StorageNode → UniversalMachine, TransportNode → Conveyor, osv.).

---

## 7. Connections — Attachments (SocketConnector)

Connections between nodes are managed by **Attachments** inside the same Part/Model (or children).

| Attachment name   | Role |
|-------------------|------|
| **OutputSocket** | Output — downstream nodes "pull" from here. |
| **InputSocket**  | Input — this node "pulls" from upstream here. |

- SocketConnector scans for Attachments whose name **contains** `"OutputSocket"` or `"InputSocket"`.
- A connection is created when OutputSocket and InputSocket are within **SNAP_DISTANCE** (1.5 studs) and on different nodes (getRoot).
- **Targeted scan:** `SocketConnector.connectSingle(instance)` uses `workspace:GetPartBoundsInRadius` (radius ~15 studs) and OverlapParams (excluding the instance) to find neighbor nodes, then only compares sockets on that instance and neighbors. Used when placing or moving a single node. **Full scan:** `SocketConnector.scanAndConnect()` iterates all registered nodes; used at endBuild or on a timer.
- Root (Part/Model that is a direct child of Workspace) must have **NodeType** set (til en av engine-typene); deretter opprettes node via NodeFactory og koblinger knyttes til den.

### Miner → TransportNode → Merger (to minere inn i én merger)

- **Each** conveyor between miner and merger must have **one InputSocket** (towards the miner) and **one OutputSocket** (towards the merger).
- **Each** miner must have **one OutputSocket** placed so that it is within 1.5 studs of the **conveyor's InputSocket** (not the merger).
- The merger must have **two InputSockets** (one per conveyor), each within 1.5 studs of the **conveyor's OutputSocket**.
- If a conveyor shows **"Conv In: -"** it has **no** upstream: it is not connected to any miner. Then Inv stays 0 and the merger gets nothing from that line. Check that the miner has an OutputSocket and that it is near the conveyor Part's InputSocket.

---

## 8. Architecture Rules (Flow.lua)

- **Downstream pull:** Only the receiver initiates transfer (requestItem / tryTakeItem). Upstream never pushes.
- **TransportNode er streng FIFO:** Ingen filtrering, hopp eller omstilling. Feil varer blokkerer.
- **ProcessorNode eksponerer kun recipe.outputs:** Aldri recipe.inputs eller vilkårlig inventory. Malm som går inn i smelter står der til den er craftet.

---

## 9. Debug and Display

- **DebugVisualLayer** shows billboards with `getDebugText()` per node (Inv, Out, Craft, In, etc.).
- TransportNode-farger: **hvit** = tom, **grønn** = har varer, **rød** = full.
- **Flow.Debug** / **_flowDebug** på node: aktiverer `[FLOW]`-logging (f.eks. PULL request, ProcessorNode output).

---

## 10. Changes and Extensions

- Nye **nodetyper:** legg til i NodeDefinitions (ProcessorNode, TransportNode, RoutingNode, StorageNode, SinkNode), NodeFactory.create() og Flow.createNode(); bruk engine-typen som typenavn.
- Nye **recipes:** RecipeDefinitions.simple() eller define() i RecipeDefinitions.lua; sett **RecipeId** på ProcessorNode-instanser.
- Nye **attributes:** les dem i NodeFactory.getAttr/getAttrNumber og send til .new()-opsjoner.
