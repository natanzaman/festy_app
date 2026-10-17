# Brief: MeshKit 0.2.0 → 0.3.0 bump and fable-40 Phase 1 follow-ups (festy)

Started 2026-10-16 by the lora hub (session local_257350c5). Festy on 0.3.0 is a start condition for fable-40 Phase 2
(MeshKit 0.4.0). Rule: wrap up existing work, only real bugs; no new features. Festy's `CLAUDE.md` wins on gate,
commits and agents.

## Read first
- `CLAUDE.md` (festy), `docs/mesh-integration-plan.md` (Code map at the end).
- `/Users/natanzamanzadeh/lora_project/docs/festy-integration.md`, sections Storage, Roster announce, Location (staleness
  line), Send gate (FailureExplainer hook), "Coming in 0.3.0". Read only. Its 60 s re-receipt line under Events is
  stale: 0.3.0 re-receipts at most once per 20 s.
- MeshKit 0.3.0 source, read only: `git -C /Users/natanzamanzadeh/lora_project show 0.3.0:<path>`
  (`Sources/MeshKit/AppSupport/{SystemKeychainSecretStore,AtomicJSONFile,FailureExplainer,RosterAnnouncePolicy}.swift`,
  `Sources/MeshKit/Delivery/DeliveryTypes.swift`). **Never edit lora_project**; if MeshKit needs a change, stop and report.

## Changes (files you may edit)
1. `project.yml`: MeshKit `exactVersion: 0.3.0` (tag commit 5e7085d). Then `xcodegen generate` and let the build
   re-resolve, so `Festy.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` pins 0.3.0 / 5e7085d6….
2. Compile fixes. Known: `DeliveryUpdate` gained `.receiptsRequeued(packetId:receipts:reads:)` and the receipt cases
   changed shape; `App/Mesh/MeshRuntime+Events.swift` `handle(_ update:)` must list it with the other ignored cases.
   No festy use of `ConversationItem(bubbleTimeMs:)`, `DeliveryConfig`, `AirtimeGovernor` was found; fix anything else
   the build reports, minimally.
3. Keychain (security-relevant): delete `App/Mesh/Platform/KeychainSecretStore.swift`; `App/CrewModel+Mesh.swift`
   uses `SystemKeychainSecretStore(service: keychainService)` with the **same** service `com.enzee.festy.mesh`. The
   queries are identical (generic password; service + account; `AfterFirstUnlockThisDeviceOnly` on add; update first),
   so stored invites and PINs still read. Do not call `removeEverything()` on the real service. Grep `App/` for any
   other `KeychainSecretStore`/`KeychainError` reference.
4. Roster file: `App/CrewModel+Mesh.swift` `loadRoster`/`saveRoster` go through `AtomicJSONFile(url:)`: `write` (0600,
   atomic, data protection set by MeshKit), `read`; a file that exists but does not decode is `quarantine()`d and the
   roster starts empty (today it is silently ignored and later overwritten). A read that throws (locked device) must not
   quarantine and must not let a later save overwrite good data with an empty roster: keep today's behaviour as far
   as possible, but if an empty in-memory roster would then be saved over an unreadable file, say so in your report
   rather than inventing a policy. `MeshStorage.remove` already deletes `.corrupt-` copies.
5. Announce gate: drop `MeshContext.crewReadyAnnounced` (`App/Mesh/MeshRuntime.swift`, `MeshRuntime+Events.swift`)
   in favour of `RosterAnnouncePolicy.onReadyIfNeeded(nowMs:)` in `App/Mesh/MeshAnnounceDriver.swift`: true once per
   connection, false on repeats while connected (timer untouched), true again after `onDisconnect()`. Keep the
   behaviour: `onCrewReady?(num)` and the announce fire once per ready-with-match; every non-ready state (and a crew
   change on a live link, `MeshRuntime.swift` ~line 357) re-arms. Do not restart the tick loop on repeat calls. If
   `onCrewReady` needs a once-per-connection signal, take it from the driver's return value, not a second flag.
6. Wording: `App/Mesh/MeshWording.swift` `explain(_ error:)` calls
   `FailureExplainer.explain(error, appExplanation: nil-or-festy-closure, crewSetupAdvice: <festy line>)` with the
   festy crew-setup line ("Set the node up in the Mesh sheet: Check node, then Apply"), and drops the
   `adviceLines` entry that only existed for MeshKit's default crew-setup line. `explain(report:)` and
   `bluetoothProblem` have no hook in 0.3.0, so the phrase/advice rewrite (`festy(_:)`) stays for them and for the
   detail texts; keep it applied to `explain(_ error:)` output too where the detail still has demo wording. Same
   user-visible text as today for every case (add tests only if FestyCore can host them; MeshWording is App-only).
7. Position seeding: `MeshRuntime+Positions.swift` / FestyCore `MeshSeedPolicy` vs the doc line ("judge staleness by
   `gpsTimestampMs` when present, else `fixTimeMs`, which may be only the node's send time; both 0/nil: age unknown;
   never `receivedAtMs`"). Festy already seeds only when the node's own stamps are fresh. Check for any real gap
   (for example a stale `gpsTimestampMs` with a fresh `fixTimeMs` being accepted, or `receivedAtMs` deciding age);
   fix only a real gap with a FestyCore test, otherwise update the `///` comment to cite the doc line and report "no
   change needed".
8. `App/Mesh/Debug/MockMeshWorld.swift`: `try! CrewKey(bytes:)` → `try?` (handle the optional sensibly; DEBUG only).

Do not touch: `PreciseFinder` and finder files, lora_project, `.claude/`, Firebase rules. Never print, log or
screenshot an invite, key or PIN.

## Done
- `swift test` passes; `xcodegen generate`; the simulator build succeeds:
  `xcodebuild -project Festy.xcodeproj -scheme Festy -destination 'platform=iOS Simulator,name=iPhone 16' -derivedDataPath build/DerivedData build`
- Report: files changed, each item's outcome, anything left UNVERIFIED (Keychain readability of an existing invite on a
  real phone; receipt `want_ack` under festival load). Do not commit.
