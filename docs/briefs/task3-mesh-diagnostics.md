# Brief: mesh lines in the diagnostics log (Task 3, phone tests)

## Goal
The real-phone checks F1-F5 and A4/A5/B3/C3 in `docs/mesh-acceptance.md` are measured from `Documents/festy-diagnostics.log`, but festy writes almost nothing about the mesh there (only `my location source=`). Add short, secret-free mesh lines so a test done away from the Mac can be examined afterwards. Festy owns its log; MeshKit already hands festy typed, text-free diagnostics (`SessionEvent.note(SessionNote)`) for exactly this.

## Hard rules
- Never write an invite, crew key, PSK, PIN, key id, channel name, node private key, or any MeshKit `.log(String)` / `.debugText` free text (they hold full node ids and firmware text). Never write coordinates (lat/lng/alt).
- A node appears only as its **tag**: the low 16 bits of the node number as 4 lowercase hex digits (e.g. `5e95`).
- Times as ages in whole seconds relative to now (phone clock), not absolute dates (the line already has its own stamp).
- Swift 5 mode, short `///` comments saying why, match surrounding style. No new dependencies. Never hand-edit `project.pbxproj` (run `xcodegen generate` if you add a file under `App/`).

## What to add
1. **FestyCore, pure and tested:** a new `Sources/FestyCore/MeshDiagnostics.swift` with `public enum MeshDiagnostics` of static formatters that take plain values (FestyCore does not import MeshKit):
   - `nodeTag(_ nodeNum: UInt32) -> String` (4 hex, low 16 bits, zero-padded).
   - `linkLine(state: String, attempt: Int?, downForMs: Int64?) -> String` → e.g. `mesh link state=ready` / `mesh link state=reconnecting attempt=2` / with `down=37s` when a down time is known.
   - `handshakeLine(nodeNum: UInt32, downForMs: Int64?, first: Bool) -> String` → `mesh handshake node=5e95 first=0 down=41s` (down omitted when nil).
   - `noteLine(code: String, nodeNum: UInt32?, error: String?) -> String` → `mesh note code=link_down node=5e95 error=<code>`; `error` is MeshKit's `DiagnosticCode` description/raw code only.
   - `positionLine(nodeNum: UInt32, own: Bool, origin: String, fixTimeMs: Int64, gpsTimestampMs: Int64?, receivedAtMs: Int64, nowMs: Int64, precisionBits: UInt32, sats: UInt32?) -> String` → `mesh pos node=5e95 own=1 origin=packet fix=3s gps=3s rx=0s prec=32 sats=7`; `fix=none` when `fixTimeMs == 0`, `gps=none` when nil; negative ages (clock ahead) printed as negative numbers, not clamped (F1/F2 need to see skew).
   - `restoreLine(adopted: Bool, waitedMs: Int64) -> String` → `mesh restore adopted=1 waited=1.2s`.
   - `radioClockLine(_ outcome: String) -> String` → `mesh radio_clock <outcome>` where outcome is one of the fixed words below.
   Tests in a new `Tests/FestyCoreTests/MeshDiagnosticsTests.swift` (class `MeshDiagnosticsTests`), written first: tag padding/truncation, every line shape above, `fix=none`/`gps=none`, negative age, no `lat`/`lng` substrings anywhere.
2. **App wiring** (no tests possible; keep each call one line):
   - `App/Mesh/MeshRuntime+Events.swift` `handle(_ event:_:)`: on `.state` write `linkLine` (state names: stopped, connecting, handshaking, ready, reconnecting; `downForMs` = now − `ctx.linkDownSinceMs` when set, read before it is cleared); on `.handshakeComplete` write `handshakeLine` (down time from `ctx.linkDownSinceMs` before ready clears it, if that ordering holds; otherwise omit); on `.note` write `noteLine` **except** `nodeLogRecord`, `emptyFromRadio`, `ignoredPacket`, `queueProbe` (noise); on `.log(message)`: if `message` starts with the fixed MeshKit prefixes `radio clock waits for the restart hold` → `radioClockLine("wait_restart")`, `radio clock waits for the config re-read` → `"wait_reread"`, `radio clock not set` → `"failed"` (never the rest of the message). Keep the existing `ctx.lastLog = message`.
   - `App/Mesh/MeshRuntime+Positions.swift` `handle(position:_:)` and `seedPositions`: write `positionLine` for every position, before the `record` filter (own = node is `pairedNodeNum` or `context?.myNum`; origin = `PositionOrigin.rawValue`). Rate: at most one line per node per 20 s for `origin == packet` friends is NOT needed; log all (nodes send every ~120 s).
   - `App/Mesh/MeshRuntime.swift` `resumePairing(id:)`: time the `restoredTransport(matching:)` call and write `restoreLine(adopted:waitedMs:)`.
   - Use `DiagnosticsLog.write` (App/DiagnosticsLog.swift) and the runtime's `clock.nowMs()`.

## Files you may create or edit
`Sources/FestyCore/MeshDiagnostics.swift` (new), `Tests/FestyCoreTests/MeshDiagnosticsTests.swift` (new), `App/Mesh/MeshRuntime+Events.swift`, `App/Mesh/MeshRuntime+Positions.swift`, `App/Mesh/MeshRuntime.swift`. Nothing else. Do not commit.

## Done
- `swift test` passes (was 271 tests; report the new count).
- `xcodebuild -project Festy.xcodeproj -scheme Festy -destination 'platform=iOS Simulator,name=iPhone 16' -derivedDataPath build/DerivedData build` → BUILD SUCCEEDED, 0 Swift warnings from these files.
- Simulator: `xcrun simctl terminate booted com.enzee.festy`, install, launch with `-mock -mockCrew -mockMesh -meshNodePrimary`, wait ~20 s, and paste the `mesh ` lines from the app container's `Documents/festy-diagnostics.log` into your report (the mock uses fake nodes; fine to show).
- Report: files changed, test count, the sample lines, and anything in the brief that did not fit the code (open questions; no design decisions of your own).
