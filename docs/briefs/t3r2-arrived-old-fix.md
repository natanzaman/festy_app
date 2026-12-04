# Brief: T3R-2, no "You're here" on an old fix

## Goal
The friend guidance card shows a green check and "You're here" whenever I am within `Navigation.arrivedMeters` (15 m) of the friend's *shown* position, however old that position is. On hardware (F6, 2026-10-20) it said "You're here" over "via mesh · 21 min ago". At a festival that is wrong: I am where they were. Source: lora review `~/lora_project/docs/briefs/task3-fable-review.md`, T3R-2.

## Change
1. `Sources/FestyCore/Navigation.swift`: add a pure predicate
   `public static func arrived(distance: Double?, theirFixAgeMs: Int64?) -> Bool`:
   true only when `distance` is non-nil, `distance <= arrivedMeters`, and the age is nil or `<= LastSeen.afterMs` (15 min, in `Sources/FestyCore/Presence.swift`; same module). Short `///` comment saying why (rule 15's threshold: past it the fix reads "last seen", so it cannot mean they are here). Nil age = a pin or no age known → distance alone decides.
   Also add `public static func nearOldFix(distance: Double?, theirFixAgeMs: Int64?) -> Bool`: within `arrivedMeters` but the age is over `LastSeen.afterMs`.
2. `App/CrewModel.swift:34` (`NavState`): `arrived` calls `Navigation.arrived(distance:theirFixAgeMs:)`; add `var nearOldFix: Bool` calling the second predicate.
3. `App/NavViews.swift`:
   - `indicator` (~line 61): when `nav.nearOldFix`, show a grey (`.secondary`) `mappin.circle.fill` at the same size as the check (40) instead of the green check or the arrow.
   - `detail` (~line 76): when `nav.nearOldFix`, return `"They were here " + MeshAge.text(ms: age)` (e.g. "They were here 21 min ago"), with `age = nav.theirFixAgeMs`.
   - `hint` (~line 92): no hint when `nav.nearOldFix` (same as when arrived).
   - Leave the `via` caption as it is.
   Do not touch anything else (not `checkArrival`/`Arrival`, not the precise finder).

## Tests first (`Tests/FestyCoreTests/FestyCoreTests.swift`, class `NavigationTests`)
Write these before the code and see them fail to compile/fail, then pass:
- 5 m + 21 min → not arrived, nearOldFix true
- 5 m + 2 min → arrived, nearOldFix false
- 5 m + age nil → arrived, nearOldFix false
- 50 m + 2 min → not arrived, nearOldFix false
- distance nil → neither
- boundary: 5 m + exactly `LastSeen.afterMs` → arrived

## Files you may edit
`Sources/FestyCore/Navigation.swift`, `App/CrewModel.swift` (NavState only), `App/NavViews.swift`, `Tests/FestyCoreTests/FestyCoreTests.swift`. Nothing else. Do not commit.

## Done when (run both, paste the result lines)
- `swift test` → all pass (was 282 tests, 0 failures)
- `xcodebuild -project Festy.xcodeproj -scheme Festy -destination 'platform=iOS Simulator,name=iPhone 16' -derivedDataPath build/DerivedData build` → `** BUILD SUCCEEDED **`
Report: the diff summary, both result lines, open questions.

## Part 2: re-check finding (cloud friends standing still)
The first diff (uncommitted, in the tree) passes `theirFixAgeMs = now − fixTs` to the predicates. For a **cloud** entry `fixTs` is the last real GPS fix; a still phone sends no new fixes but heartbeats `lastSeen` every 60 s (`LiveLocation.heartbeat`, Models.swift ~110; `MarkerState.of` in Presence.swift uses `now − max(fixTs, lastSeen)` for cloud; `LastSeen.applies` excludes cloud). So a friend sitting still for 20 min, online, would wrongly read "They were here 20 min ago".
Fix:
1. `Sources/FestyCore/Navigation.swift`: add `public static func freshnessAgeMs(for loc: LiveLocation, nowMs: Int64) -> Int64?`: nil when `loc.fixTs` is nil; for `.cloud`: `nowMs − max(fixTs, loc.lastSeen ?? 0)`; otherwise (mesh, relay): `nowMs − fixTs`. `///` comment: same freshness rule as `MarkerState.of`.
2. `App/CrewModel.swift`: `NavState` gets `var theirFreshnessAgeMs: Int64? = nil`; `arrived`/`nearOldFix` pass it (not `theirFixAgeMs`) to the predicates. Where `theirAge` is computed (~line 491-508) also compute it with `Navigation.freshnessAgeMs(for: entry, nowMs:)` and pass it in all three `NavState(...)` inits. Keep `theirFixAgeMs` as is (the "via" caption needs the true fix age).
3. `App/NavViews.swift`: the "They were here" detail uses `nav.theirFreshnessAgeMs`.
Tests first in `NavigationTests` (build `LiveLocation` with its memberwise init; check Models.swift for the fields): cloud, fixTs 21 min old, lastSeen 30 s old, online → freshness ~30 s, so at 5 m arrived true, nearOldFix false; mesh, fixTs 21 min old → arrived false, nearOldFix true at 5 m; cloud, fixTs and lastSeen both 21 min old → nearOldFix true; fixTs nil → nil.
Same file list, same done commands.
