# Brief: festy adopts MeshKit 0.5.0 (Task 2)

Started 2026-10-17 from the lora hub (local_257350c5); kickoff `~/lora_project/docs/briefs/festy-adopt-0.5.0-kickoff.md`.
festy pinned MeshKit 0.3.0; this moves it to 0.5.0 (0.4.0 reshape + 0.5.0 shared location policy). festy's `CLAUDE.md`
wins on gate, layout and agents. **Never edit `~/lora_project`**: a MeshKit bug is reported (stop and say so), not
worked around. Never stage `docs/multi-crew-plan.md` or `.claude/`.

## Read first
- `CLAUDE.md`, `docs/mesh-integration-plan.md` (Code map).
- `~/lora_project/docs/festy-integration.md`: "0.4.0 breaking changes", "Cross-cutting 0.4.0 notes", "0.5.0 changes"
  incl. "What festy must do in Task 2" (items 0-5). Read only.
- MeshKit 0.5.0 source, read only: `git -C ~/lora_project show 0.5.0:<path>`, e.g.
  `Sources/MeshKit/Location/{LocationSourceSelector,LocationPolicy,NodeLocationSource,NodePosition,LocationSource,PhoneLocationSource}.swift`,
  `Sources/MeshKit/AppSupport/{PairingState,PairingStateStore,AppState}.swift`, `Sources/MeshKit/Session/Session.swift`.
  The demo's own adoption is the reference: `App/Model/MeshRuntime+Events.swift` (`makeSelector`, `restartLocation`).

## Orchestrator decisions (recorded in the handoff; reversible)
- D1 festy keeps its own `Session` plumbing (`MeshRuntime`/`MeshContext`); it does NOT adopt `MeshClient` in this
  phase (smaller diff before the phone tests; MeshClient adoption is a follow-up). So the crew-epoch rule (kickoff
  item 2) does not apply as written: festy's crew switch (`adoptInvite` → `detachCrew`/`attachCurrentCrew`) is
  synchronous on the main actor, cancels the old crew's stream readers and removes the old delivery file. Keep that.
- D2 Pairing storage: festy reads only the pairing keys from `app-state.json`, so it switches to
  `FilePairingStateStore(url: storage.appStateURL, clock:)` on the SAME url, holding a `PairingState`.
- D3 Location: the selector is built before `session.start()`, so `positions(replayCurrent: true)` finds an empty
  NodeDB. The own-node seed actually comes from the live `.nodeInfo` position at the handshake, which
  `NodeLocationSource` accepts once `myNode()` is set; replay stays as a harmless guard. MeshKit's `myFixTimeMs` drops
  an own seed older than 10 min, which is festy's old rule.

## Piece A: breaking changes and session lifecycle (Opus high)
Files: `project.yml` (already bumped), `App/Mesh/MeshRuntime*.swift`, `App/Mesh/NodeDiscovery.swift`,
`App/Mesh/Debug/MockMeshWorld.swift`, `App/Mesh/Platform/MeshStorage.swift`, and whatever else the build names.
1. Fix every compile error from the bump (build log path given in the prompt), per the doc's lists:
   `DeliveryUpdate.record(DeliveryRecord)`, `MessagePayload`, `positions()` async, `NodePosition.altitudeM: Double?`,
   `BLETransport.restored(...) async`, MeshKit's own `NodeDiscovery`/`DiscoveredNode`/`BLENodeDiscovery` now
   colliding with festy's copies (prefer deleting festy's copy and using MeshKit's when the shapes match; keep
   festy's `ProbingTransport` only if `Session.lastConnectError()` cannot replace it — prefer `lastConnectError()`).
2. `Session(transport:clock:config:setsRadioClock: true)` in `startContext` (done criterion; rule 17).
3. D2: `stateStore` becomes `FilePairingStateStore`; `appState` becomes `pairing: PairingState`; `MockMeshWorld`
   writes a `PairingState` through the same store type. Keep `stateWritable` semantics (a load that throws: never save).
4. Keep subscribe-before-start in `startContext` (it already is); check nothing new breaks it.
5. Expose what piece B needs from the runtime, minimal: the current context's `Session` (e.g. `currentSession`) and a
   hook fired when the context (session) changes (`onSessionChanged: ((Session?) -> Void)?`, fired after a context is
   created and before its session starts, and with nil when it is stopped/torn down).
6. Release note: snapshot v4 (a 0.4.0+ build rewrites the delivery file as v4, a 0.3.0 build moves it aside: a
   downgrade loses the queue). Add a line to `plan.md`'s Progress log entry for this session (create the entry).
Do not touch location code (MyLocationDirector, MeshRuntime+Positions beyond compile fixes, CrewModel location).

## Piece B: location policy (Opus high), after A
Files: `App/Mesh/MyLocationDirector.swift`, `App/Mesh/MeshRuntime+Positions.swift`, `App/CrewModel.swift`,
`App/CrewModel+Mesh.swift`, `App/LocationManager.swift`, `App/CrewMapView.swift`, `App/Mesh/Views/MeshStatusRow.swift`,
`App/RosterView.swift`, `App/Mesh/MeshWording.swift`, `Sources/FestyCore/{MyLocationPolicy,MeshFix,MeshSupport,Presence,LocationMerge}.swift`,
`Tests/FestyCoreTests/*`, a new App file for the phone adapter if wanted (then `xcodegen generate`).
1. Phone source: wrap `LocationManager` as a `PhoneLocationProvider` (Sendable; CLLocationManager on the main actor).
   Its `LocationFix`es: `source == .phone`, no `nodeNum`, `accuracyM` from `horizontalAccuracy` (nil if < 0),
   `fixTimeMs` from the CLLocation timestamp, never 0. Phone fixes keep reaching `CrewModel.publish(CLLocation)` as
   today (speed/course needed); the selector only decides whether the phone GPS runs (provider start/stop).
   Teardown: when the runtime goes, the adapter is detached synchronously first (later async `stop()` from the old
   selector is a no-op), then the phone GPS is started again. With no runtime the phone GPS runs as today.
2. `MyLocationDirector` becomes the selector's owner: builds a NEW `LocationSourceSelector` per session (single use)
   on the runtime's session hook, with `NodeLocationSource(positions: { await session.positions(replayCurrent: true) },
   myNodeNum: { await session.myNode()?.nodeNum }, clock:)`, `availability(from: session)`, `allowed: flagOn`,
   `nodePaired`, `crewMatch`, `navigating`, `phoneDenied` (`CrewModel.locationDenied`); pushes every change through
   the setters; stops the old selector on change/teardown. No session (unpaired): no selector, phone GPS runs.
   Delete `MyLocationPolicy` and its tests; the 15 s timer and the hysteresis go (the selector owns them).
3. Subscribe `shownFixChanges()` for the shown "my location" state (`.live`/`.aging`/`.lastSeen`) and `activeChanges()`
   for the source (`runtime.myLocationSource`, now `LocationSourceKind`); publish node fixes from `myLocation()` (only
   `source == .node`). The status row says "last seen <time>" for my location when `.lastSeen`.
4. Crew markers (rule 10, 15): a friend's mesh fix time is `NodePosition.checkedFixTimeMs(nowMs:)` computed at
   arrival (carry it into `MeshFix`, e.g. an optional checked time that `resolvedTimeMs` prefers; FestyCore cannot
   import MeshKit). A position whose checked time is nil is not shown as fresh (skip it, or keep an older fix). Friends
   from the NodeDB dump are no longer dropped for age (never hide an old position); `LocationMerge`'s 24 h cap stays.
   After 15 min (`LocationPolicy.lastSeenAfterMs`; mirror the constant in FestyCore with a test pinning 15 min) a
   mesh/relayed friend reads "last seen <time>" in `RosterView`/user card. Remove `MeshSeedPolicy` if unused.
5. `CrewModel.publishNodeFix` publishes with the fix's `accuracyM` (from `LocationFix`, MeshKit's coarse accuracy;
   fall back to `MeshAccuracy.estimate(precisionBits:)` when nil), not -1.
6. FestyCore tests for every pure rule you add/change (one test class per area).

## Done (both pieces)
- `xcodebuild ... build` with 0 warnings in festy's own files (report any MeshKit-package warnings separately),
  `swift test` passes. Report: files changed, decisions, anything UNVERIFIED, open questions. Never commit.
