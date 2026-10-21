# Brief: Task 3 review fixes (T3R-3 festy part, T3R-5, T3R-6, T3R-7, T3R-8)

Worktree `~/festy_app/.claude/worktrees/festy-mesh-0-3-0-bump-69a89d`, branch `claude/festy-task3-phone-tests-8032f5`, base HEAD 3987a4f. Do not commit. Do not touch `.build-review/`, `project.yml`, MeshKit, or any file not listed below.

Why: the Fable review of the phone-test branch (`~/lora_project/docs/briefs/task3-decisions-fable-review.md`, sections 2-4) found five small festy issues; Natan approved fixing them now. Read that file's sections 2-4 first.

Write the FestyCore test for each item first (items 2 and 3), see it fail, then fix. Items 1, 4, 5 live in `App/` (no unit tests there): keep them minimal.

## Files you may edit
- `App/DiagnosticsLog.swift`
- `App/Mesh/MeshRuntime+Events.swift`
- `App/RosterView.swift`
- `App/LocationManager.swift`
- `Sources/FestyCore/MeshDiagnostics.swift`
- `Tests/FestyCoreTests/MeshDiagnosticsTests.swift`
- `docs/mesh-acceptance.md` (one note only, item 1)

## 1. T3R-8: NSLog mirror only in debug builds
`App/DiagnosticsLog.swift:20`: wrap `NSLog("[Festy] %@", text)` in `#if DEBUG … #endif`, with a short `///`-style why comment (release builds must not mirror to the system log). In `docs/mesh-acceptance.md`, where the diagnostics log / Console is explained (near the top or section F intro; grep "diagnostics"), add one sentence: Console.app shows the `[Festy]` mesh lines in debug builds only; the on-phone file has them in every build. The other `NSLog` calls in the app are out of scope.

## 2. T3R-5: rate-limit reconnect lines
Today every `.state` event writes a `mesh link` line (`MeshRuntime+Events.swift:14`); a long outage writes connecting/handshaking/reconnecting for every attempt.
- Add `public static func logsReconnect(attempt: Int) -> Bool` to `MeshDiagnostics`: true for attempts 1-5, then every 10th (10, 20, 30 …); attempt ≤ 0 counts as 1. Test it (1…5 true, 6…9 false, 10 true, 11 false, 20 true, 0 true).
- In `handle(_:)` `.state`: always log `ready`, `stopped`, and the first `reconnecting` after a link down. A `waitingToReconnect(attempt)` line is written only when `logsReconnect(attempt:)`; the `connecting` / `handshaking` lines that follow it (while `ctx.linkDownSinceMs != nil`, i.e. a retry) are written only when the current attempt (`ctx.lastReconnectAttempt`) was logged. A first connect (no link down) logs as today. Keep the state handling itself unchanged: only the `DiagnosticsLog.write` call becomes conditional. Note the order: the write happens before `ctx.lastReconnectAttempt` is updated at :22-25, so compute the attempt from the event for `waitingToReconnect`.
- Notes (`mesh note code=link_down …`) and handshake lines are unchanged.

## 3. T3R-6: line shape test; gps 0 → none
- Replace `testNoCoordinatesInAnyLine` (`Tests/FestyCoreTests/MeshDiagnosticsTests.swift:81-97`) with a test that runs every `MeshDiagnostics` line builder with varied inputs (negative ages, nil optionals, attempt, error code with a dot, restore) and asserts each line matches `^mesh [a-z_]+( [a-z_]+=[-0-9a-z._]+)*$` (NSRegularExpression, whole line). Keep the no-`lat`/`lng` asserts.
- Decision: `radioClockLine` changes to `mesh radio_clock result=<outcome>` (keeps the regex strict; key=value like every other line). Update its doc comment and `testRadioClockLine`. The outcome words in `MeshRuntime+Events.swift:65-69` stay as they are.
- `positionLine` (`MeshDiagnostics.swift:40-42`): a `gpsTimestampMs` of 0 prints `gps=none` (like nil), with a test. Update the doc comment if needed.
- grep `docs/` for `radio_clock` and update any line example to the new form (mesh-acceptance.md F1 only names `radio_clock`, which still matches).

## 4. T3R-7: roster/user-card wording for mesh fixes
`App/RosterView.swift:55-67` `statusText`: when `loc.source != .cloud`, `.live` reads "Via mesh" and `.faded` reads "Via mesh · last fix N min ago" (use `ago`). For `loc.source == .relayed` say "Via relay" instead of "Via mesh", matching `App/NavViews.swift:88`. Cloud wording unchanged; the `LastSeen` branch first, unchanged. Update the doc comment.

## 5. T3R-3 festy part: Core Location denial via didFailWithError
`App/LocationManager.swift` has no `locationManager(_:didFailWithError:)`. Add it: when the error is `CLError.denied` (`(error as? CLError)?.code == .denied`), call `onAuthorizationChange?(.denied)` so `CrewModel.swift:212-216` sets `locationDenied` and `myLocationDirector.phoneDenied`. Ignore other errors (`locationUnknown` is transient). One short why comment.

## Done when
- `swift test` passes (paste the "Executed N tests" line).
- Simulator build succeeds: `xcodebuild -project Festy.xcodeproj -scheme Festy -destination 'platform=iOS Simulator,name=iPhone 16' -derivedDataPath build/DerivedData build` (paste the result line and any new warnings).
- Report: files changed, each item's change in one line, test names added, anything you could not do or decided differently, open questions.

## Review fixes (code-reviewer Opus high, 2026-10-21). The items above are already implemented (uncommitted); apply only these
Also allowed now: one new FestyCore file `Sources/FestyCore/LocationAuth.swift` and its tests in `Tests/FestyCoreTests/MeshDiagnosticsTests.swift` (or a new `Tests/FestyCoreTests/LocationAuthTests.swift`).
- R1 (bug): `App/LocationManager.swift` `didFailWithError` marks denied while still authorized. Add pure `public enum LocationAuth { public static func deniedOnError(isDeniedError: Bool, isDeniedStatus: Bool) -> Bool }` (true only when both; keep it free of CoreLocation so FestyCore builds on macOS). In the handler: `guard (error as? CLError)?.code == .denied` ; `let s = manager.authorizationStatus`; forward `onAuthorizationChange?(s)` only when `LocationAuth.deniedOnError(isDeniedError: true, isDeniedStatus: s == .denied || s == .restricted)`; then `manager.stopUpdatingLocation()` in that case. Tests first: denied error + authorized → false; denied error + denied → true; other error → false.
- R2: move the reconnect-line decision in `App/Mesh/MeshRuntime+Events.swift` into a pure helper `MeshDiagnostics.logsLinkState(...)` (you choose the signature: link state kind as a String or small enum, whether the link is down, the event's attempt, the last attempt) and call it from the App. Tests first: first connect logged; first reconnecting logged at any attempt; reconnecting 6-9 silent and their connecting/handshaking silent; attempt 10 logged with its connecting line; ready and stopped always logged. Behaviour must stay identical to the current diff.
- R4: the shape test also loops link states stopped/connecting/handshaking/ready/reconnecting and origins packet/replayed/nodeInfo.
- Keep the widened regex value class (accepted).
Done when: `swift test` passes and the simulator build succeeds (paste result lines); report changes per R-item.
