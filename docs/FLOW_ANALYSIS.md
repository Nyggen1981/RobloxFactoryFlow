# Flow-system analyse – hvorfor logikken ikke følger de opprinnelige reglene

## 1. Opprinnelig arkitektur (Flow.lua / Node-dokumentasjon)

- **Pull-only:** Kun mottaker initierer overføring via `tryTakeItem`. Upstream pusher aldri.
- **Conveyors er aktive pullere:** Fyller seg fra upstream i `onUpdate` (akku × flowRate); venter ikke på at downstream ber.
- **Topologisk rekkefølge:** `getUpdateOrder()` følger `_outputs` (DFS), snur så upstream kommer først – upstream fylles før downstream trekker.
- **Kun aktive noder oppdateres:** `if node:isActive() then node:update(dt) end`. TransportNode er aktiv hvis `#_queue > 0` eller `_blocked` eller `#_inputs > 0`.

## 2. Endringer som er gjort over tid (sammendrag)

| Område | Endring | Formål |
|--------|---------|--------|
| Invariant | Gruppering `inAttToCandidates[inAtt]` (én upstream per **socket**) | Unngå at merger mister andre innganger |
| Rebuild | Full clear: alle noder `_inputs = {}`, `_outputs = {}`, deretter kun apply fra `acceptedPairs` | Én sannhetskilde, ingen diff |
| Rebuild | Fjernet disconnect-løkke og `engineAlreadyConnected`-guard | Unngå skjulte duplikater |
| Flow.disconnect | Fjerner alle matchende kanter i ett kall | Ryddige duplikater |
| Runtime | Dedup upstream: `uniqueInputs` i RoutingNode/TransportNode (én per node.id) | Stabil upstream-valg, mindre UpstreamSwitch-spam |
| Runtime | Dedup downstream: `getUniqueOutputs` i RoutingNode/TransportNode | Samme for outputs |
| Runtime | **Ikke pull uten downstream:** I `pullOneFromUpstream` og TransportNode `onUpdate`: `if not outputs or #outputs == 0 then return` | Unngå opphoping i noder uten utgang |
| Diagnostikk | [AcceptedDuplicateEdge], [GraphDuplicateEdge], [MultiSocketSameUpstream/Downstream] | Finne duplikater |

## 3. Mulige årsaker til at det “ikke fungerer som før”

### A) Siste conveyor i kjeden (ingen downstream)

- **Regel nå:** Transport med `#_outputs == 0` gjør tidlig return i `onUpdate` → **trekker aldri fra upstream**.
- **Konsekvens:** Den siste belt-segmentet blir alltid tomt. Alt som skulle til enden blir stående på **nest siste** segment → “items forsvinner fra enden” / “samler seg ikke opp på enden”.
- **Opprinnelig idé:** Conveyors skal fylle seg (aktiv pull); at de ikke har downstream betyr bare at ingenting trekker fra dem – de kan fortsatt trekke og vise varer.

**Anbefaling:** Fjern “ingen outputs → return”-guarden **kun for TransportNode** (behold den for RoutingNode). Da kan siste conveyor fortsatt trekke og vise varer; de “forsvinner” ikke fra enden.

### B) Rebuild hver 0,5 s (SCAN_INTERVAL)

- `SocketConnector.update(dt)` øker `_scanAccum`; ved ≥ 0,5 s kalles `scanAndConnect()` som kjører full rebuild (clear + apply).
- Grafen nullstilles altså periodisk og bygges kun fra `acceptedPairs`. Dette er konsistent med “én sannhetskilde”, men:
  - Hvis skanning/avstand noen ganger feiler (f.eks. 1.5 studs-grense), kan koblinger mangle i én periode og dukke opp igjen neste scan → ustabil flyt.
  - `connectSingle(instance)` legger til koblinger med `forceEngineLink` **uten** å kjøre invariant/rebuild. Det kan teoretisk gi ekstra kanter mellom to scans; neste full rebuild fjerner dem igjen. Verdt å være klar over, men mindre sannsynlig som hovedårsak til “mange items på båndene”.

### C) Duplikatkanter

- Hvis [AcceptedDuplicateEdge] logges: duplikater kommer fra **accepted**-mengden (invariant/bygg av `acceptedConnections`).
- Hvis [GraphDuplicateEdge] logges uten [AcceptedDuplicateEdge]: duplikater oppstår i **apply** (f.eks. `forceEngineLink` kalles to ganger for samme kant), eller fra `connectSingle` som legger til utenom full rebuild.
- Dedup i runtime (uniqueInputs/uniqueOutputs) gjør at samme node ikke teller flere ganger i pull/round-robin; det retter ikke grafen, men reduserer feil oppførsel når grafen likevel har duplikater.

### D) Topologisk rekkefølge og isActive

- Rekkefølge bygges fra `node._outputs` etter rebuild. Etter clear+apply er grafen lik `acceptedPairs`, så rekkefølgen bør være riktig.
- RoutingNode bruker **ikke** egen `onUpdate` for flyt – den svarer bare på `tryTakeItem` fra downstream og kaller `pullOneFromUpstream` der. Derfor er det forventet at RoutingNode ofte er `isActive() == false`; det stopper ikke flyt gjennom den.
- TransportNode med `#_inputs > 0` er alltid aktiv og kjører pull; det er i tråd med opprinnelig design.

## 4. Konklusjon og konkret tiltak

- **Mest sannsynlig konflikt med “slik det fungerte tidligere”:** Guarden som forbyr pull når det ikke finnes downstream. Den er nyttig for RoutingNode (unngå opphoping i splitter/merger uten utgang), men for **TransportNode** fører den til at siste belt-segment aldri trekker → varer “forsvinner” fra enden og samler seg ikke der.
- **Forslag:** Behold “ingen outputs → ikke pull” i **RoutingNode.pullOneFromUpstream**. **Fjern** den tilsvarende guarden i **TransportNode.onUpdate**, slik at conveyors alltid kan trekke (og vise varer) også uten downstream. Da følger conveyors den opprinnelige regelen om å være aktive pullere, samtidig som du unngår at splitter/merger uten utgang hamstrer varer.

Etter endring: verifiser at [AcceptedDuplicateEdge] / [GraphDuplicateEdge] ikke dukker opp (ev. rydd opp i rebuild/connectSingle hvis de gjør det).
