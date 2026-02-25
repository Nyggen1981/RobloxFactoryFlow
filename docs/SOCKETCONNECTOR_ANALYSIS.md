# SocketConnector – Graph-Based Connection Builder (Analysis)

## 1) EXACTLY How Connection Matching Currently Works

### 1.1 Socket collection
- **Source**: All instances in `SocketConnector._instanceToNode` (Model or BasePart, not in `_instancesRemoving`).
- **OutputSocket**: Any descendant `Attachment` whose **name contains** `"OutputSocket"` (substring match).
- **InputSocket**: Any descendant `Attachment` whose **name contains** `"InputSocket"` (substring match).
- One attachment can only be in one list (name either contains OutputSocket or InputSocket, not both).
- **Order**: `outputSockets` and `inputSockets` are filled by iterating instances (undefined key order) and `GetDescendants()`; order is **non-deterministic** across runs.

### 1.2 Distance check
- **Formula**: `(outPos - inPos).Magnitude` where `outPos = outAtt.WorldPosition`, `inPos = inAtt.WorldPosition`.
- **Threshold**: `SNAP_DISTANCE = 1.5` studs. Connection allowed **only** when `dist <= 1.5`.
- **No minimum distance**: Distances like 0.0001 studs are allowed (same or nearly identical positions).
- **No fallback**: If `WorldPosition` is nil, the attachment is skipped (no part-centre fallback).

### 1.3 Direction rules
- **Strict**: Only **OutputSocket → InputSocket**. Outputs are iterated; each is matched only against entries in `inputSockets`.
- **Backwards coupling** (in `connectSingle` only): `hasConnection(inEngineNode, outEngineNode)` prevents creating A→B if B→A already exists. **Not** re-checked in `scanAndConnect` Phase 1 (desired state is built without checking backwards link).

### 1.4 Socket types
- **Identification**: By **name substring** only (`string.find(name, "OutputSocket")` / `"InputSocket"`).
- **No validation** of socket “type” beyond that (e.g. no Order, no slot index required).
- **filterSlot**: Taken from `outAtt:GetAttribute("Order")` and passed to `addOutput(node, filterSlot)` for engine; not used for matching.

### 1.5 Ownership / module validation
- **Same-module check**: `getRoot(inAtt) == outRoot` → skip. So we never connect an output to an input on the **same** root (same “module”).
- **Root**: First ancestor (Model/BasePart) with `NodeType` attribute; else first Model/BasePart with `Parent == Workspace`.
- **Node lookup**: `getNodeForAttachment(att)` = `_instanceToNode[getRoot(att)]`. If root not registered, node is nil and the socket is skipped.
- **No check** that the input socket’s node is “allowed” to receive from this output’s node type (NodeDefinitions not used in SocketConnector).

### 1.6 Graph construction logic
- **Phase 1 (desired state)**  
  For each **OutputSocket** `outAtt`:
  1. If there is a **current** connection in `_connectedPairs[outAtt]`:  
     - Recompute distance to that current input.  
     - If `dist <= 1.5` and node valid → **keep** (desired = current). **No** search for other inputs.
  2. Else (no connection or current out of range):  
     - Loop **inputSockets** in **list order**.  
     - Skip same root, skip missing node/position.  
     - **First** input with `(outPos - inPos).Magnitude <= 1.5` → set as desired and **break**.  
     - No sorting; “first” is purely iteration order.
- **Phase 2 (apply)**  
  For each output that appears in `_connectedPairs` or in `desiredConnections`:
  - If desired node == current node (by reference or id) → **no change**.
  - Else: **disconnect** current (if any) via `flow.disconnect(outEngineNode, currentInEngineNode)`, then **connect** desired (if any) via `forceEngineLink(outEngineNode, desiredInEngineNode, filterSlot)` and update `_connectedPairs`.
- **connectSingle** (on place): Same idea per output – keep-alive if current within 1.5; else first input within 1.5 in **candidate list** (neighbors only). Uses `hasConnection` in both directions to avoid A→B if B→A exists.

---

## 2) Missing Constraints That Could Allow Invalid Connections

| # | Missing constraint | Effect |
|---|--------------------|--------|
| 1 | **One InputSocket can be chosen by many OutputSockets** | Several outputs can connect to the same input if they all see it as “first within 1.5”. Engine limits `maxInputs` per node but not “one input attachment = one upstream”. |
| 2 | **No “input already taken” in Phase 1** | When picking “first input within 1.5”, we don’t mark that input as used. Another output can pick the same input. |
| 3 | **Iteration order defines “first”** | Order of `outputSockets` / `inputSockets` is not stable. “First within 1.5” is arbitrary; can change between runs and produce different graphs. |
| 4 | **No minimum distance** | 0.0001 studs is valid. Sockets on the same part or nearly overlapping can connect; can look wrong or be the wrong logical pair. |
| 5 | **Backwards link not enforced in scanAndConnect** | In Phase 1 we don’t check `hasConnection(inEngineNode, outEngineNode)`. We can add A→B even if B→A is already in the graph (depends on order of application in Phase 2). |
| 6 | **Node type / NodeDefinitions not used** | SocketConnector does not use `NodeDefinitions.canConnect(fromNode, toNode)` or max inputs/outputs. Invalid type pairs can get a link. |
| 7 | **No validation that attachment belongs to node** | We trust `getRoot(att)` and `_instanceToNode[root]`. If mapping is wrong, we can attach wrong module. |
| 8 | **Same physical position, multiple sockets** | If several inputs sit at the same (or almost same) WorldPosition, “first” in list wins; which one is undefined. |

---

## 3) Possible Failure Causes (Ranked by Probability)

1. **High – Order-dependent “first” match**  
   Many inputs within 1.5 studs; we pick the first in list order. Order is non-deterministic → wrong or inconsistent pair chosen.

2. **High – One input chosen by multiple outputs**  
   Several outputs within 1.5 of the same input; all can connect to it. Over-subscription of one input / wrong flow.

3. **Medium – Tiny distances (0.0001 studs)**  
   Two sockets (or two modules) at nearly the same position; connection is “correct” by distance but wrong logically, or same-part sockets connected.

4. **Medium – Backwards link not checked in scan**  
   In `scanAndConnect`, Phase 1 doesn’t skip when B→A exists; we might add A→B and create a loop or inconsistent graph.

5. **Lower – Root / node mapping wrong**  
   `getRoot` or `_instanceToNode` wrong for a few instances → wrong node id / module id in links.

6. **Lower – Same root check edge case**  
   If `getRoot` differs for two attachments on the same logical module (e.g. nested model), we could connect same-module output to input.

---

## 4) Debug Logging Added (No Logic Changes)

Logging is added **only** to reveal:
- Socket type (output/input)
- Direction (which side is from/to)
- Module id (node.id)
- World position
- Connection reason (keep-alive vs new, and distance)

See code: `[SOCKET_DEBUG]` lines in SocketConnector.lua (Phase 1 and Phase 2).
