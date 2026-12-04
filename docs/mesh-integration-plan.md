<!-- Approved 2026-10-14 in a Claude Code planning chat (Fable 5.1). Festy owns the integration; lora_project/plan.md and decisions.md point here. Keep this file current: tick phases in the table below as they land. -->

# MeshKit into Festy: long-range LoRa positions, close-range festy finding, admin-gated quick chat, offline event sync

## Context

`lora_project` (MeshKit) is a finished, spec-driven Swift package that turns a Meshtastic LoRa node into a radio modem for a crew: node GPS positions on an encrypted crew channel, a 212-byte app envelope (texts, receipts, roster announce), BLE transport, node setup, a persistent delivery queue. It was built "festy-ready" and its plan ends with a "Later: festy integration" section. `festy_app` is the crew-finder app (SwiftUI, Firebase RTDB): live friend positions, pins, going/maybe/here intents, schedules, a GPS nav arrow and a UWB precise finder. Its schema designed a "no-signal mode" (relay friends' fixes to `relayed/`, newest `fixTs` wins) that was never implemented; the mesh replaces the Multipeer relay it assumed.

Goal: one app. Far away or with no service, friends' positions arrive over LoRa and show on festy's map; any phone with service relays them to Firebase so even people out of radio range (or without a node) see them. Up close, festy's existing nav arrow and precise finder take over. A crew owner (or a global default we set) decides whether a quick chat is on: premade messages plus automated status events ("Natan is going to X", "arrived at X", "checked into Y"). Those events travel over LoRa when there is no service and reconcile into Firebase later without conflicts.

Exploration findings that shape the design (all verified by reading code):
- MeshKit exposes everything as actors and `AsyncStream`s (`Session`, `DeliveryEngine`, `LocationSourceSelector`, `NodeConfigExecutor`); the demo app glue in `lora_project/App/Model/MeshRuntime*.swift` is the port template. Every sealed envelope is at most 212 bytes; a roster body leaves 58 bytes free, so an event body fits with room.
- The roster (node number to uid) is unowned on both sides: MeshKit surfaces `DeliveryUpdate.roster` and the demo drops it; spec section 14 leaves roster behaviour unspecified.
- Festy has no relay read path (`relayed/` is denied by rules), no merge (`CrewModel.enter` replaces `locations` wholesale at `App/CrewModel.swift:265-271`), `MarkerState.of` returns `.offline` whenever `online == false` (`Sources/FestyCore/Presence.swift:13`), and the 60 s heartbeat restamps `fixTs = now` on a stale coordinate (`App/CrewModel.swift:682`), which would beat any real mesh fix under newest-fix-wins. No feature flags, admin UI, chat or activity feed exist.
- Intent deletion removes the node, so "cleared" has no timestamp to reconcile; `intents` rules force `updatedAt == now` (server time), so a client event time needs a new field.
- `lora_project/tools/check.sh` fails if `festy_app` has any git change; it must be relaxed before integration work starts.

## Decisions (made with Natan in this chat; do not re-ask)

1. **Packaging:** festy consumes MeshKit as a git SPM dependency pinned to a tag of `https://github.com/natanzaman/lora_project.git` (remote created 2026-10-14, no tags yet; local repo has no `origin` configured yet). SwiftProtobuf arrives transitively (approved). lora phases end with gate, commit, annotated tag `0.x.y`, push; festy phases bump the tag.
2. **Admin:** per crew, the owner (`groups/$gid/meta/createdBy`) edits `groups/$gid/meshConfig`; a global default `config/mesh` is written only via console/Admin SDK. Config is cached on the phone. Hardcoded fallback: enabled, chat `quick`, relay on, all premade codes.
3. **Crew key:** the owner's app generates the key (`CrewKey.generate()`), stores the `festymesh://` invite string at `groups/$gid/meshKey` (create-once, members read); QR of the same invite is the offline fallback; Keychain (`AppSecrets.saveInvite`) is canonical on the phone. Spec section 12 gains a paragraph on the cloud copy and the SDK cache.
4. **Bonus scope:** new envelope body `EventBody` (type 4) for status events on existing refs (pin id / `poi:` ref) and premade messages by code. Offline pin creation deferred. Chat levels `off` / `quick` / `full`; `full` (free text, already in MeshKit) is defined but its UI is deferred.
5. Decided under "auto accept everything": add `SHARING_PAUSED` / `SHARING_RESUMED` event kinds in Draft 9 (zero size cost; a paused member is hidden and not relayed, UI says the node still beacons); node-as-primary-location ships behind a local flag, off until a two-phone field test passes; relay attribution is unauthenticated among insiders (accepted, documented); clock-offset correction via Firebase `.info/serverTimeOffset` is deferred; premade catalogue is hardcoded with a per-crew enabled subset; key rotation/revocation is documented as out of scope (owner "reset mesh" later); `MAYBE` is an event kind so relays map 1:1 to festy statuses.

## Architecture (end state)

```
festy app
  CrewModel ──(merge)── LocationMerge(cloud live/, cloud relayed/, local mesh fixes)
     │                  IntentMerge(intents/, relayedIntents/, local mesh overlay)
     │
  App/Mesh/MeshRuntime (port of demo glue): Session + NodeConfigExecutor + DeliveryEngine
     │   positions()  → MeshRoster (uid↔nodeNum: cloud meshNodes/ beats mesh RosterAnnounce)
     │   updates()    → incoming events / roster / texts(deferred)
     │   RelayPolicy  → publishRelayed / publishRelayedIntent / publishFeed when this phone has service
     │   MyLocationDirector → owns MeshKit's LocationSourceSelector (node GPS vs phone GPS, via PhoneLocationAdapter)
  FestyCore (pure, tested): MeshConfig, MeshRoster, LocationMerge, IntentMerge, RelayPolicy,
                            EventFeed, PremadeCatalogue, MeshEventKind, MeshKeyReconcile
MeshKit (lora_project, tagged): EventBody + engine.send(event:), engine.announce(roster), RosterAnnouncePolicy
```

Close range is unchanged: the GPS arrow (`App/NavViews.swift`) works from merged positions plus phone heading; the UWB precise finder (`App/PreciseFinder.swift`, untouched) stays gated on cloud presence (`online && foreground`) in this plan. A read-only spike measures `NIDiscoveryToken` size to decide a later over-mesh find request.

## Phase order (one phase per chat; festy phases commit at phase end and push only when Natan says so; lora phases follow lora's CLAUDE.md process)

| # | Repo | Goal | Needs | Ends with |
|---|---|---|---|---|
| 0 | both | Record this plan in the repos | none | commit |
| 1 | lora | Relax gate, packaging spike, tag `0.1.0` | 0 | tag `0.1.0` pushed |
| 2 | festy | Prerequisites: heartbeat, MarkerState, rules + schema + models | 0 | commit |
| 3 | festy | FestyCore pure logic (positions/roster/config/policies) + `LocationStore` additions | 2 | commit |
| 4 | festy | MeshKit integration core: dependency, runtime port, pairing + setup, key mint/read, mesh positions on the map, `-mockMesh` | 1, 3 | commit; **hardware check A** (positions over LoRa, cloud roster) |
| 5 | lora (2 chats) | Spec Draft 9: EventBody, roster rules, section 12; vectors; Python; Swift codec | 1 | commit |
| 6 | lora | Engine: tracked events, `announce`, `RosterAnnouncePolicy`, simulator hooks, `docs/festy-integration.md`; tag `0.2.0` | 5 | tag `0.2.0` pushed |
| 7 | festy | Bump to `0.2.0`; relay upload, roster sync (cloud + announce), config cache, my-location policy + flag | 4, 6 | commit; **hardware check B** (relay via a phone with service, offline roster) |
| 8 | festy (2 chats) | Events: core merge/feed types, status fan-out, send/receive/relay, quick-message sheet, feed UI, chat gating | 7 | commit |
| 9 | festy | Owner settings, QR show/scan fallback, key-conflict UI, acceptance doc, NI token spike | 8 | commit |
| 10 | festy | **Done 2026-10-16.** Bump to `0.3.0` (lora Phase 4 + fable-40 Phase 1); MeshKit `SystemKeychainSecretStore`, `AtomicJSONFile` roster, `onReadyIfNeeded`, `crewSetupAdvice` hook, GPS-stamp seed rule | 9, lora `0.3.0` | commit |

Phase 4 is the largest; if it overruns, split into 4a (dependency, runtime, pairing, key) and 4b (positions on the map, `-mockMesh`).

## Phase details

### Phase 0: record the plan (both repos, one chat)
- Copy this plan to `festy_app/docs/mesh-integration-plan.md` (festy owns the integration) and add a "Mesh integration" pointer + status row to `festy_app/plan.md`; add a pointer in `lora_project/plan.md` (Status table row "Festy integration") and `decisions.md` (packaging, tag policy, cloud key, Draft 9 scope). Update `festy_app/festy_schema.md` phase 4 text: Multipeer replaced by LoRa mesh (the claude.ai schema doc is the master; note that it needs the same edit).

### Phase 1: lora housekeeping, spike, tag 0.1.0
- `tools/check.sh`: both the `--quick` block (lines 99-107) and step 6 (242-251) become a `SKIP` line; drop `FESTY_APP`; fix the header comment (line 15).
- `CLAUDE.md` / `AGENTS.md`: replace "do not modify festy_app" (intro, Commands, Working rules) with: festy is edited only in festy phases under its own gate; document the `0.x.y` tag policy and that festy pins `exactVersion`.
- `git remote add origin https://github.com/natanzaman/lora_project.git`; push `main` and the tag.
- Spike in the session scratchpad (outside both repos): a tiny package depending on `file:///Users/natanzamanzadeh/lora_project` at `exact: "0.1.0"` plus `firebase-ios-sdk` 11.x; `swift build` (macOS) and `xcodebuild -destination 'generic/platform=iOS Simulator'`; confirm one `swift-protobuf` resolves. Risk: `Package.swift` has `.unsafeFlags` in `meshctl`'s linker settings; festy uses only the `MeshKit` product, which should pass, but if SwiftPM refuses, gate the flags behind an env var or move `meshctl` to a nested package `Tools/meshctl/` depending on `path: "../.."` (update `check.sh` and CLAUDE.md accordingly).
- `plan.md` Progress log, `decisions.md`. Gate: `tools/check.sh`. Done: gate green, scratch consumer builds, tag exists and is pushed.

### Phase 2: festy prerequisites (independent of lora)
- `Sources/FestyCore/Models.swift`: `IntentStatus` gains `checkedIn`, `cleared`; `Intent.at: Int64?` and `eventTime = at ?? updatedAt`; pure `LiveLocation.heartbeat(nowMs:)` keeping `fixTs`, refreshing `lastSeen`.
- `Sources/FestyCore/Presence.swift`: for `online == true`, age = `nowMs - max(fixTs, lastSeen ?? 0)` (so a stationary online phone stays live without restamping `fixTs`).
- `App/CrewModel.swift`: `publish`/`republishLastFix` (665-684) stop restamping `fixTs`; line 602 `order[$0.status]!` gets a default. `App/PinViews.swift:364` exhaustive switch and `App/CrewMapView.swift:213,230` attendee counts handle the new statuses (`checkedIn` counts as attending; `cleared` never reaches the UI).
- `database.rules.json` + `rules/rules.test.mjs`: everything in "Firebase schema and rules" below. Do not deploy rules (ask first).
- `festy_schema.md`: tree, field tables, rules table. Gate: `swift test`; `cd rules && PATH=/opt/homebrew/opt/openjdk/bin:$PATH npm test`; `xcodegen generate` + Simulator build; headless `-mock -mockCrew` screenshot.

### Phase 3: FestyCore pure logic + store additions
New files under `Sources/FestyCore/` (one `XCTestCase` per type in `Tests/FestyCoreTests/FestyCoreTests.swift`):
- `MeshConfig.swift`: `ChatLevel {off, quick, full}`, `MeshConfig {enabled, chat, relay, premade: Set<Int>?, updatedAt}` (custom Codable reads `premade/$code: true`), `MeshConfig.fallback`, `MeshConfigResolver.resolve(crew:global:)` (document-level: crew beats global beats fallback).
- `MeshRoster.swift`: per node number newest wins, `.cloud` source beats `.mesh` regardless of time, a uid's current node = newest announce, one node maps to one uid; Codable for `Application Support/Mesh/roster.json`.
- `MeshFix.swift`: `FixSource {cloud, relayed, mesh}`, `MeshFix`, `RelayedFix`, `MeshFixTime.resolve(fixTimeMs:gpsTimestampMs:receivedAtMs:nowMs:)` (gps time if within `[received − 15 min, received + 1 min]`, else fixTime under the same test, else received).
- `LocationMerge.swift`, `RelayPolicy.swift`, `MeshKeyReconcile.swift` (`decide(local:cloud:isOwner:) -> .mint/.adoptCloud/.keepLocal/.conflict`, parses `id=` textually, never silently replaces a different local key). Rules in "Merge rules" below.
- `Models.swift`: in-memory `LiveLocation.source: FixSource = .cloud` excluded from `CodingKeys`; `Presence.swift` skips the `.offline` shortcut when `source != .cloud`.
- `LocationStore.swift`: additions below, with default implementations in the existing extension; `MockLocationStore.swift` and `App/FirebaseLocationStore.swift` implement them (Firebase uses a quiet writer that swallows `PERMISSION_DENIED` and never posts `.festyWriteFailed`; `leaveCrew` also deletes `meshNodes/$gid/$uid`). `setIntent` gains `at:`; the 4-arg form forwards with `at = now`; `status nil` now writes a `cleared` tombstone.
- Gate: `swift test`, rules test unchanged, Simulator build, `-mock -mockCrew` regression. FestyCore must still build with no MeshKit import.

### Phase 4: MeshKit integration core (festy)
- `project.yml`: package `MeshKit: url: https://github.com/natanzaman/lora_project.git, exactVersion: 0.1.0`, product `MeshKit` on the Festy target only (not in `Package.swift`, so `swift test` stays BLE-free); `NSBluetoothAlwaysUsageDescription`; `bluetooth-central` in `UIBackgroundModes`; `xcodegen generate`.
- New `App/Mesh/` (slim port of the demo; skip diagnostics, field-test mode, airtime UI, texts/status tabs):
  - `MeshRuntime.swift` from `lora_project/App/Model/MeshRuntime.swift` `startContext` (361-400) and `attachCrew` (407-441): `Session(transport:clock:config: .init(autoReconnect: true))`, `NodeConfigExecutor`, `DeliveryEngine(cipher:sender:store: FileDeliveryStore, clock:)`, pump `session.receivedPackets()` into `engine.handleInbound`, consume `engine.updates()` and `executor.startConnectGuard`.
  - `MeshRuntime+Positions.swift`: seed from `session.nodes()` then `session.positions()`; never trust a NodeDB-dump position older than 10 min (superseded by MeshKit 0.5.0: every NodeDB position with a checked time is kept, rule 15; see `plan.md` Progress log, 2026-10-18 0.5.0 entry).
  - `NodeDiscovery.swift` (`LazyBLENodeDiscovery` over MeshKit's `BLENodeDiscovery.shared`), `Platform/KeychainSecretStore.swift` + `Platform/MeshStorage.swift` (from `App/Platform/`, festy-specific Keychain service), `MeshKeyService.swift` (owner mints after `createCrew` or when opening Mesh setup with no `meshKey`; member reads the stream, parses `CrewInvite(parsing:)`, `saveInvite`, runs `MeshKeyReconcile`).
  - `Views/MeshPairingView.swift`, `Views/NodeSetupView.swift` from the demo's `App/Views/Crew/` (check-only, then apply, PIN entry, `FailureExplainer` for errors), restyled minimally.
  - `Debug/MockMeshWorld.swift` (DEBUG): `-mockMesh` drives `SimulatedNode` over `MockTransport` with scripted moving friends.
- `App/CrewModel.swift`: holds `mesh: MeshRuntime?`; `enter()` replaces `self.locations = snapshot` with `LocationMerge` over the latest cloud, relayed and mesh snapshots; `locations` stays `[String: LiveLocation]`. Friends' nodes are attributed via `MeshRoster` fed from `meshNodes/` (cloud) in this phase; unattributed nodes are not shown.
- `App/CrewMapView.swift`: "Mesh" entry point to the pairing sheet. `NavState` gains `theirFixAgeMs`, `theirSource`; one line on the guidance card ("via mesh, 90 s ago"). Precise-finder gate unchanged.
- festy `CLAUDE.md`: layout for `App/Mesh/`, MeshKit + SwiftProtobuf in the allowed dependencies, `-mockMesh`.
- Gate: `swift test`, XcodeGen, Simulator build; `-mock -mockCrew -mockMesh` shows simulated friends from mesh; pairing + setup end to end against `SimulatedNode`. Real BLE: UNVERIFIED until hardware check A.

### Phase 5: lora spec Draft 9 (chat 1 spec + implement + gate; chat 2 exit review + commit)
- `spec/PROTOCOL.md`: Draft 9 status; section 3 table type 4 = event; section 5 new row + "Event semantics"; 6.2 size rows; 7 Seal/Open type range 1..4 and check "roster `node_num` must equal `fromNode`" (`invalidBody`); 10 vector shapes; 11 "Events" and "Roster" subsections; 12 cloud-held key + attribution forgery paragraphs; 14 drop the roster bullet.
- `proto/festy_mesh.proto`: `PAYLOAD_TYPE_EVENT = 4`, `EventKind`, `EventBody` (below); `tools/gen-proto.sh`.
- Run `meshkit-spec-adversary` right after the spec text, settle findings, then `tools/vectors/generate.py` (event seal/open cases incl. worst case ref 96 + eta 1440, non-canonical open_ok cases, open_errors: invalid UTF-8 ref, type 5, roster node mismatch; seal_errors per kind), `meshkit-python-reference` (`tools/ref_python/festy_mesh/envelope.py`, tests, `check_vectors.py`), `meshkit-implementer` for Swift: `Sources/MeshKit/Crew/EnvelopeBody.swift` (`EventKind`, `EventMessage {sentAtMs, kind, ref, code, etaMin}`, `.event`, `validate(fromNode:)`), `CrewCipher.swift` (type range, serialize/parse, roster check, `maxRefBytes = 96`, `maxEventEtaMin = 1440`, `maxPremadeCode = 65535`), fix the `validate()` call at `DeliveryEngine.swift:142`, tests under `Tests/MeshKitTests/Crew/`.
- Chat 2: `meshkit-code-reviewer` at `xhigh` (Crew/ + wire format), fixes via implementer, fix re-check, `plan.md`/`decisions.md`, commit (no tag).

### Phase 6: lora engine events + roster announce, tag 0.2.0
- `Delivery/DeliveryTypes.swift`: `OutboundMessage.event: EventMessage?` (decodeIfPresent), `DeliveryFailure.superseded`, `IncomingEvent {fromNode, msgId, event, receivedAtMs, hopsAway}`, `DeliveryUpdate.outboundEvent` / `.incomingEvent`, `DeliveryError.invalidEvent`, `DeliveryConfig.maxOutboundEvents = 50`, `eventMaxAgeMs = 2 h`, `eventMaxAttempts = 3`.
- `Delivery/DeliveryEngine.swift`: `send(event:ref:code:etaMin:sentAtMs:) -> OutboundMessage` (caller passes the same `at` used for the Firebase write; a newer status event for the same ref supersedes an unfinished one; `MESSAGE` never superseded), `outboundEvents()`, `outbound()` stays text-only, `attempt()` seals by record kind (replaces the hardcoded `.text` at 612-614), per-kind expiry/attempts, inbound `.event` branch emits `.incomingEvent` + `queueReceipt`, duplicate events re-receipt like texts (line 264), `announce(uid:displayName:) -> AnnounceResult` (untracked, `wantAck: false`, gated by `sendRefusal`). `DeliveryStore.swift`: bump `DeliverySnapshot.currentVersion`.
- New `AppSupport/RosterAnnouncePolicy.swift` (pure, injected clock/random): announce on every `ready` with crew match, every 30 min ±20 %, and the stranger rule (authentic envelope from an unknown node → announce after 2-10 s, at most once per 5 min).
- `Simulation/SimulatedNode.swift`: `receiveEvent(from:event:)`, `receiveRosterAnnounce(from:uid:name:)`. Demo app compile fixes for the new update cases (`App/Model/MeshRuntime+Events.swift`). Optional `meshctl send-event` + `watch` decode.
- New `docs/festy-integration.md`: API digest (Session, engine, events, roster policy, storage, background notes) used as the kickoff for festy chats.
- Tests: `Tests/MeshKitTests/Delivery/DeliveryEventTests.swift` (send/retry identical bytes/receipt → delivered, supersede, expiry, queue cap, inbound + receipt, duplicate re-receipt once per 60 s, texts unaffected, old v2 snapshot loads), announce (not tracked, gated, `node_num == fromNode`), `RosterAnnouncePolicyTests`. Gate `tools/check.sh` x3; `meshkit-code-reviewer` `high`; tag `0.2.0`; push.

### Phase 7: festy relay, roster sync, config cache, location policy
- `project.yml` → `exactVersion: 0.2.0`.
- `App/Mesh/MeshRelay.swift` (positions → `relayed/` via `RelayPolicy`, 0-3 s jitter, re-check, quiet writer), `MeshRosterSync.swift` (on `ready` + crew match write `meshNodes/$gid/$me`; run `engine.announce` per `RosterAnnouncePolicy`; feed `.roster`/`.memberHeard` and the `meshNodes` stream into `MeshRoster`; persist), `MeshConfigStore.swift` (UserDefaults cache `meshConfig.<gid>` / `meshConfig.global`, resolver; `enabled == false` hides mesh UI, stops the session and relaying), `MyLocationDirector.swift` owning MeshKit's `LocationSourceSelector` with `PhoneLocationAdapter.swift`; `App/LocationManager.swift` gains `stop()` / `isRunning`.
- `App/CrewModel.swift`: a node-sourced own fix becomes the published `LiveLocation` (true `fixTs`), `myLocation` (synthesized `CLLocation`, accuracy −1; since MeshKit 0.5.0 MeshKit's coarse accuracy or the estimate, see `plan.md` Progress log, 2026-10-18 0.5.0 entry) and runs `checkArrival`. Flag `mesh.nodeIsPrimaryLocation` (UserDefaults / DEBUG `-meshNodePrimary`), default off.
- Gate: `swift test`, rules, Simulator build; `-mockMesh`: a third mock phone sees relayed fixes; node-primary path with the flag on.

### Phase 8: festy events (chat 1 core + wiring, chat 2 UI)
- FestyCore: `MeshEventKind.swift` (mirror enum with the spec ints, mapping to/from `IntentStatus`; DEBUG assertion in the app that raw values equal `MeshKit.EventKind`), `IntentMerge.swift` (`RelayedIntent`, `merge`, `visible` drops tombstones), `EventFeed.swift` (`FeedEntry`, `FeedItem`, render, merge, dedupe on `uid_at`, newest first, cap 200), `PremadeCatalogue.swift` (stable codes 1..12 starter set with English text; unknown code renders "Message #n"), a pure `StatusChange` fan-out type. Tests for each.
- `App/Mesh/MeshEvents.swift` (route `.incomingEvent` through the roster to a uid; status events into the local mesh overlay; everything into the feed; relay via `MeshEventRelay.swift` when `config.relay` and the phone has service), `App/CrewModel.swift` one fan-out used by `setMyStatus` (595), `checkArrival` (626-642), `reconcileMovedPins` (615-623): `at = nowMs()`, `store.setIntent(..., at:)` (SDK queues it offline), and if mesh ready and chat ≥ `quick`, `engine.send(event:, sentAtMs: at)`.
- UI: `Views/QuickMessageSheet.swift` (premade list filtered by `config.premade`, sends `.message` + own `feed` write, one per 30 s), `Views/CrewFeedView.swift`, "Check in" on meetup pins (`App/PinViews.swift`), feed badge/entry in `CrewMapView` / `RosterView`. Gating: `off` = no event traffic, incoming ignored; `quick` = premade + automated; `full` = same as quick for now. `-mockMesh` scripts friend events.
- Gate: `swift test`, rules, Simulator build; `-mockMesh` with events: a scripted friend's `going` + premade message appear in feed and map; my status taps produce both a Firebase write and a mesh event in the mock.

### Phase 9: owner settings, QR fallback, hardening, acceptance
- `Views/MeshSettingsView.swift` (owner only: enabled, chat, relay, premade subset → `store.setMeshConfig`), QR show/scan reusing the demo's `QRCodeImage` / `QRScannerView` / `InviteReveal` pattern (invite never printed or screenshotted; `NSCameraUsageDescription` exists), offline-join path (scan → `saveInvite`), conflict UI for `MeshKeyReconcile.conflict`.
- Read-only DEBUG spike: archived `NIDiscoveryToken` size; if > ~150 bytes an over-mesh find request needs a design the spec forbids (no chunking) → record the number in `decisions`.
- Docs: `festy_schema.md` final pass, `plan.md`, `CLAUDE.md`, new `docs/mesh-acceptance.md` (every hardware item UNVERIFIED until run).

### Phase 10: festy bump to 0.3.0 (fable-40 Phase 1 follow-ups) — DONE 2026-10-16
- Brief: `docs/briefs/mesh-0.3.0-bump.md`. `project.yml` → `exactVersion: 0.3.0` (tag commit `5e7085d`); `.receiptsRequeued` added to the ignored `DeliveryUpdate` cases.
- `App/Mesh/Platform/KeychainSecretStore.swift` deleted for MeshKit's `SystemKeychainSecretStore`, same service `com.enzee.festy.mesh` and identical queries; `roster.json` through `AtomicJSONFile` (undecodable file quarantined, unreadable file left in place); `crewReadyAnnounced` replaced by `RosterAnnouncePolicy.onReadyIfNeeded` (`MeshAnnounceDriver.ready() -> Bool`, also requires an engine); `MeshWording` passes festy's crew-setup line through `FailureExplainer`'s `crewSetupAdvice`; the old `MeshSeedPolicy` is gone (MeshKit's `myFixTimeMs` rule decides); `MockMeshWorld` keys `try?`.
- Gate: `swift test` 260 tests 0 failures; Simulator build succeeded. UNVERIFIED: an existing invite/PIN still reads from the Keychain on a real phone; receipt `want_ack` (now on by default) under festival load (fallback `receiptWantAck = false`).
- **Deferred follow-up (Natan, 2026-10-16): do it in the festy 0.4.0 adoption phase, which rewrites this code anyway.** Roster file overwrite after an unreadable launch (review finding 2, older than this phase). If festy launches in the background after a reboot and before the first unlock, `roster.json` cannot be read (data protection), the roster starts empty, and after the unlock the next roster change saves over the file. Lost: node→uid entries learned only from mesh announces (cloud `meshNodes` entries come back online). Effect: offline, that friend's mesh dot and events are unattributed until their next announce (24-36 min). Likelihood low; whether iOS relaunches festy in the background before the first unlock is UNVERIFIED. Fix (~30 lines + FestyCore test): a `rosterWritable` flag like `MeshRuntime.stateWritable`, false after a read error, so no save happens until a later read succeeds (or re-read before the first save). Code: `App/CrewModel+Mesh.swift` `loadRoster`/`saveRoster`.

## EventBody design (spec Draft 9)

```
enum EventKind { UNSPECIFIED=0; GOING=1; MAYBE=2; HERE=3; CHECKED_IN=4; CLEARED=5; MESSAGE=6; SHARING_PAUSED=7; SHARING_RESUMED=8; }
message EventBody {
  int64     sent_at_ms = 1;  // 08
  EventKind kind       = 2;  // 10, 0 is invalidBody
  string    ref        = 3;  // 1a, UTF-8 1..96 bytes, no U+0000-001F/U+007F; opaque to the protocol (festy grammar pin:/poi:)
  uint32    code       = 4;  // 20, premade id 1..65535
  uint32    eta_min    = 5;  // 28, minutes after sent_at_ms, 1..1440
}
```
Per kind: GOING ref required, eta optional; MAYBE/HERE/CHECKED_IN/CLEARED ref required; MESSAGE code required, ref optional; SHARING_* nothing else. Anything else is `invalidBody`. Delivery: tracked like a text (broadcast, `want_ack`, identical bytes on retry), 3 attempts, 2 h expiry, queue cap 50, supersede per ref, receipts (no reads). App ordering per `(sender, ref)`: newer `sent_at_ms` wins, ties by rank checkedIn > here > going > maybe > cleared.

Worst-case sizes (6-byte `sent_at_ms`): GOING ref 96 + eta 1440 → plaintext 110, envelope **151**; MESSAGE code 65535 + ref 96 → **152**; all fields (invalid, upper bound) → **156**. Typical GOING with a 30-byte poi ref → 85; MESSAGE code only → 54. Cap stays 212; roster worst case stays 154.

Roster rules (section 11): MUST `node_num == sealing fromNode` (vectored); uid compared as UTF-8 bytes, `display_name` informational; SHOULD announce on ready, every 30 min ±20 %, stranger rule; untracked, `want_ack` false; receiver table newest wins per node, a uid's newest announce is its current node. Festy extension: cloud `meshNodes` beats mesh announces.

## Firebase schema and rules (Phase 2; `M` = member of `$gid`; every rule also requires `auth.token.phone_number != null`)

```
groups/$gid/meshKey                  NEW  festymesh:// invite (string ≤ 200, regex-validated)   read M; write owner, create-once or delete
groups/$gid/meshConfig               NEW  {enabled, chat off|quick|full, relay, premade/$code:true, updatedAt==now}  read M; write owner
config/mesh                          NEW  same shape                                              read any phone-verified; write nobody
meshNodes/$gid/$uid                  NEW  {nodeNum 1..2^32-1, updatedAt==now}                     read M; write self (incl. delete)
relayed/$gid/$uid                    NEW  {lat, lng, acc?, fixTs, src:'node', relayedBy==auth.uid, ts==now}
                                          write M, $uid != auth.uid, $uid is a member, fixTs in (now-24h, now+120s], fixTs > data.fixTs
relayedIntents/$gid/$ref/$uid        NEW  {status, at, etaAt?, relayedBy, ts}  same membership; $ref regex as intents; at >= data.at
feed/$gid/$uid_$at                   NEW  {uid (member), code 1..65535, ref?, at, relayedBy, ts}  create-only, key begins with uid+'_'
intents/$gid/$ref/$uid               CHANGED  status adds checkedIn, cleared; optional at in (now-72h, now+10min); updatedAt==now kept
```
Rules tests to add in `rules/rules.test.mjs`: per path, owner/member/non-member/self cases, each validation bound (stale/equal/future `fixTs`, `at` bounds, enums, unknown keys, forged `relayedBy`, create-once), `config/mesh` unwritable even by the owner, `intents` regression unchanged, leave-crew deletes `meshNodes`.

## LocationStore additions (Phase 3)

```swift
func meshKey(groupId:) -> AsyncStream<String?>;  func setMeshKey(_ invite: String?, groupId:) async throws
func meshConfig(groupId:) -> AsyncStream<MeshConfig?>;  func setMeshConfig(_:groupId:) async throws;  func globalMeshConfig() -> AsyncStream<MeshConfig?>
func meshNodes(groupId:) -> AsyncStream<[String: MeshNodeEntry]>;  func setMyMeshNode(nodeNum: UInt32?, groupId:) async throws
func relayedFixes(groupId:) -> AsyncStream<[String: RelayedFix]>;  func publishRelayed(_:for uid:groupId:) async throws
func relayedIntents(groupId:) -> AsyncStream<[String: [String: RelayedIntent]]>;  func publishRelayedIntent(_:ref:for uid:groupId:) async throws
func feed(groupId:) -> AsyncStream<[String: FeedEntry]>;  func publishFeed(_:key:groupId:) async throws
func setIntent(groupId:ref:status:etaAt:at:) async throws   // 4-arg form forwards with at = now; nil status writes a cleared tombstone
```

## Merge rules

**Positions, per friend uid (never my own):** candidates C = `live/` (time `fixTs`), R = `relayed/` (time `fixTs`), M = local mesh fix (time from `MeshFixTime.resolve`). Drop candidates without coordinates; drop M/R newer than now + 120 s or older than 24 h. If C is `paused`, show C and ignore M/R. Winner = largest time; ties C, then M, then R. Result is a `LiveLocation` copy with `source`; for M/R: `online = false`, `foreground = false`, `sharing = .live`, `acc = nil`, `lastSeen = ts = receivedAtMs`; `MarkerState` skips the offline shortcut for non-cloud sources. When an offline owner's queued `live/` writes land later they carry true `fixTs` (heartbeat fixed in Phase 2), so they cannot beat a newer relayed fix; identical data ties go to C.

**Intents, per (ref, uid):** A = `intents` (time `at ?? updatedAt`), B = the larger-`at` of cloud `relayedIntents` and the local mesh overlay. Ignore B with `at > now + 10 min`. Winner = larger time; ties by status rank then A. A `cleared` winner means no entry. Both A and B originate on the owner's phone, so `at` values share one clock. Example: offline owner taps going at 11:00, auto-flips to here at 11:20 (relayed by a friend); at 11:45 the queued `going (at 11:00)` lands → `here` still wins because the comparison is on `at`, not `updatedAt`.

**Relay upload policy (pure `RelayPolicy`):** upload only if newer than `max(cloud.fixTs, relayed.fixTs)`; skip if the cloud entry is online with `lastSeen` within 90 s (their own phone is publishing); skip fixes older than 10 min; skip paused members; at most one upload per uid per 30 s; 0-3 s random delay then re-check; `PERMISSION_DENIED` (lost a race against another relayer) is swallowed.

**My location policy:** node iff flag on, node paired, connected with crew match, node fix ≤ 5 min old (or connected < 30 s ago), and not navigating in the foreground; node→phone immediate, phone→node needs a fresh node fix and 60 s since the last switch. Default flag off: phone GPS as today until hardware check B passes.

## Risks accepted (decided)
- (Phase 4, as built) The owner mints the crew key as soon as the mesh runtime starts in a crew, not only when the Mesh sheet is opened: a crew whose owner never opens the sheet still gets a key members can adopt.
- (2026-10-14) `project.yml` fetches MeshKit over SSH (`git@github.com:…`), because HTTPS push failed on the dev machine; this plan's Decision 1 still says HTTPS. Revisit when CI is set up: a CI runner needs a deploy key, or the repo goes public and the URL switches to HTTPS.
- Background Bluetooth wake/state restoration on iOS is UNVERIFIED → node-primary stays behind the flag.
- Packaging `unsafeFlags` → Phase 1 spike with fallbacks.
- Insider forgery of roster/relay attribution → accepted v1, section 12.
- Phone clock skew drops mesh events silently (±10 min / 24 h windows) → serverTimeOffset-corrected clock deferred.
- Receipts per event add airtime → 3 attempts, supersede, 30 s premade limit; revisit after a field test.
- Mixed drafts: a Draft 8 receiver drops type 4 as `unknownType` (no receipt) → acceptable, nothing deployed.

## Verification

| Phase | Automated | Simulator / headless | Hardware (UNVERIFIED until run) |
|---|---|---|---|
| 1 | `tools/check.sh` | scratch consumer builds macOS + iOS Simulator | — |
| 2, 3 | `swift test`; `cd rules && npm test`; XcodeGen + Simulator build | `-mock -mockCrew` screenshot regression | rules not deployed |
| 4 | `swift test`; build | `-mock -mockCrew -mockMesh`: pairing, setup, mesh friends on the map | **Check A:** two phones + two T1000-E, cloud roster, friend's dot from LoRa at range; BLE PIN prompt; background receive |
| 5 | `tools/check.sh` (Swift + Python vectors agree) | — | event envelope on air (size computed, ceiling 231) |
| 6 | `tools/check.sh` x3; review `high` | — | event retry/receipts on a real mesh; announce storm |
| 7 | `swift test`; rules; build | `-mockMesh`: third mock phone sees relayed fixes; node-primary flag path | **Check B:** phone with service relays an offline friend's node position to a third phone out of range; offline roster via announce; node-primary battery/background |
| 8 | `swift test`; rules; build | `-mockMesh` scripted events; status tap → Firebase write + mesh event | two-phone events on air; relay from a phone with signal; auto-here latency at 120 s node interval |
| 9 | `swift test`; rules; build | owner settings screen; QR flow in the mock | offline QR join outdoors; NI token size |

Headless recipe (festy docs/simulator.md): `xcrun simctl boot "iPhone 16"`, install `build/DerivedData/.../Festy.app`, grant location, `launch booted com.enzee.festy -mock -mockCrew [-mockMesh]`, `io booted screenshot`.

## Process notes for the executing chats
- One phase per chat; start each chat from the previous handoff and this file. lora chats: orchestrator on Sonnet 5.5 high, `meshkit-*` agents per lora `CLAUDE.md`; festy chats: implementer / code-reviewer / verifier per the global rules; Explore and waiters on Haiku.
- Commit only own files with explicit `git add <paths>`. Tag pushes for lora phases 1 and 6 were pre-approved in this planning chat ("auto accept everything"); say in the handoff exactly what was pushed.
- Never print or screenshot an invite, PIN or key. Never confirm the SOS sheet. Tests never touch real Bluetooth.

## Code map (moved from CLAUDE.md, 2026-10-15)
`MeshRuntime` (+ `Events`/`Positions`/`Actions`) is a slim port of the MeshKit demo's runtime: session, node setup, delivery engine, node positions. `MeshKeyService` keeps the crew key in step with `groups/$gid/meshKey`; `NodeDiscovery` is BLE or the mock; `Platform/` holds the Keychain store and `Application Support/Mesh/`; `Views/` the Mesh sheet (`MeshPairingView`), with `MeshSettingsView` (owner edits `meshConfig`, others read-only), `MeshKeyQRView` (show / scan the crew key QR, the offline join) and `MeshKeyConflictView`; `Debug/MockMeshWorld.swift` the simulated node, `Debug/NITokenSpike.swift` the NI token-size spike. Hardware acceptance checks live in `docs/mesh-acceptance.md`. `CrewModel+Mesh.swift` builds the runtime when the resolved `MeshConfig` is enabled and merges cloud, relayed and mesh fixes into `locations`.

## Check closure (2026-12-03)

| Check (file:line) | State | Evidence or reason |
|---|---|---|
| docs/mesh-integration-plan.md:103 real BLE, hardware check A | PASS | docs/mesh-acceptance.md:11 (A1), :13 (A3), :14 (A4); A2 passed on the old build only (:12, WAIVED on 0.5.0 at :102) |
| docs/mesh-integration-plan.md:134 every hardware item UNVERIFIED until run | NOT A CHECK: rule; each item closed per row in docs/mesh-acceptance.md:101-112 | |
| docs/mesh-integration-plan.md:139 existing invite/PIN still reads from Keychain on real phone | PASS | docs/mesh-acceptance.md:65 (F8, store swap, still paired, 2026-10-18) |
| docs/mesh-integration-plan.md:139 receipt want_ack under festival load | WAIVED (Natan 2026-12-03, not validated in real life) | same item as F9, docs/mesh-acceptance.md:66,103; 10-message load not run |
| docs/mesh-integration-plan.md:200 background Bluetooth wake/state restoration | WAIVED (Natan 2026-12-03, not validated in real life) | same item as A5, docs/mesh-acceptance.md:15,104; force-quit relaunch not run |
| docs/mesh-integration-plan.md:209 table, Hardware column (Checks A and B and later rows) | PASS for Check A (mesh-acceptance.md:11,13,14); rest WAIVED (Natan 2026-12-03, not validated in real life) | other hardware cells closed per docs/mesh-acceptance.md:101-112 (B/C/D rows waived); relay, QR join, event air tests not run |
