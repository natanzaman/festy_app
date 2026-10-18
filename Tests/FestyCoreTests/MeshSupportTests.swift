import XCTest
@testable import FestyCore

private let minute: Int64 = 60_000

final class MeshFixAttributionTests: XCTestCase {
    let now: Int64 = 1_700_000_000_000

    private func fix(_ node: UInt32, at t: Int64) -> MeshFix {
        MeshFix(nodeNum: node, lat: 37.77, lng: -122.48, fixTimeMs: t, receivedAtMs: t)
    }

    func testAttributesThroughRosterAndDropsUnknownNodes() {
        var roster = MeshRoster()
        roster.apply(uid: "ava", nodeNum: 0x1001, at: now, source: .cloud)
        let result = MeshFixAttribution.attribute([0x1001: fix(0x1001, at: now), 0x1002: fix(0x1002, at: now)], roster: roster, nowMs: now)
        XCTAssertEqual(result.keys.sorted(), ["ava"])
        XCTAssertEqual(result["ava"]?.nodeNum, 0x1001)
    }

    func testMemberOnTwoNodesKeepsNewestFix() {
        var roster = MeshRoster()
        roster.apply(uid: "ava", nodeNum: 0x1001, at: now - 2 * minute, source: .mesh)
        roster.apply(uid: "ava", nodeNum: 0x1002, at: now, source: .mesh)
        let result = MeshFixAttribution.attribute([0x1001: fix(0x1001, at: now - minute), 0x1002: fix(0x1002, at: now - 3 * minute)],
                                                  roster: roster, nowMs: now)
        XCTAssertEqual(result["ava"]?.nodeNum, 0x1001)
    }
}

final class MeshAgeTests: XCTestCase {
    func testFormats() {
        XCTAssertEqual(MeshAge.text(ms: 300), "just now")
        XCTAssertEqual(MeshAge.text(ms: -5_000), "just now")
        XCTAssertEqual(MeshAge.text(ms: 90_000), "90 s ago")
        XCTAssertEqual(MeshAge.text(ms: 3 * minute), "3 min ago")
        XCTAssertEqual(MeshAge.text(ms: 2 * 3_600_000 + 1), "2 h ago")
    }
}

final class MeshCrewNameTests: XCTestCase {
    func testKeepsShortNamesAndTrims() {
        XCTAssertEqual(MeshCrewName.forInvite("Demo crew"), "Demo crew")
        XCTAssertEqual(MeshCrewName.forInvite("  spaced  "), "spaced")
    }

    func testCutsAtThirtyTwoBytesOnCharacterBoundary() {
        let long = String(repeating: "é", count: 20)                   // 40 bytes
        let cut = MeshCrewName.forInvite(long)
        XCTAssertEqual(cut.utf8.count, 32)
        XCTAssertEqual(cut, String(repeating: "é", count: 16))
    }

    func testControlCharactersAndEmptyFallBack() {
        XCTAssertEqual(MeshCrewName.forInvite("a\u{01}b"), "ab")
        XCTAssertEqual(MeshCrewName.forInvite("\n"), MeshCrewName.fallback)
        XCTAssertEqual(MeshCrewName.forInvite(""), MeshCrewName.fallback)
    }
}

final class MeshRosterSyncTests: XCTestCase {
    let now: Int64 = 1_700_000_000_000

    func testCloudSnapshotAddsAndRemovesCloudEntries() {
        var roster = MeshRoster()
        roster.apply(uid: "ava", nodeNum: 0x1001, at: now - minute, source: .cloud)
        roster.apply(uid: "zoe", nodeNum: 0x1003, at: now - minute, source: .mesh)
        let changed = MeshRosterSync.applyCloud(["milo": MeshNodeEntry(nodeNum: 0x1002, updatedAt: now)], to: &roster)
        XCTAssertTrue(changed)
        // Ava deleted her node entry: gone. Zoe was only heard over the air: an absent cloud entry says nothing about her.
        XCTAssertNil(roster.uid(for: 0x1001))
        XCTAssertEqual(roster.uid(for: 0x1002), "milo")
        XCTAssertEqual(roster.uid(for: 0x1003), "zoe")
    }

    func testUnchangedSnapshotReportsNoChange() {
        var roster = MeshRoster()
        let cloud = ["ava": MeshNodeEntry(nodeNum: 0x1001, updatedAt: now)]
        XCTAssertTrue(MeshRosterSync.applyCloud(cloud, to: &roster))
        XCTAssertFalse(MeshRosterSync.applyCloud(cloud, to: &roster))
    }
}

final class MeshAccuracyTests: XCTestCase {
    func testFullPrecisionIsTheNodeGpsErrorAlone() {
        XCTAssertEqual(MeshAccuracy.estimate(precisionBits: 0), MeshAccuracy.nodeGpsErrorM)
        XCTAssertEqual(MeshAccuracy.estimate(precisionBits: 32), MeshAccuracy.nodeGpsErrorM)
        XCTAssertEqual(MeshAccuracy.nodeGpsErrorM, 10)
    }

    func testReducedPrecisionAddsTheCell() {
        // 16 bits: a cell of 2^16 × 1e-7° ≈ 729.5 m; 0.71 of it ≈ 518 m, combined with 10 m.
        XCTAssertEqual(MeshAccuracy.estimate(precisionBits: 16), 518.08, accuracy: 1)
        // 13 bits (a common "approximate" channel setting): ≈ 4.1 km.
        XCTAssertEqual(MeshAccuracy.estimate(precisionBits: 13), 4143.8, accuracy: 1)
        XCTAssertGreaterThan(MeshAccuracy.estimate(precisionBits: 31), MeshAccuracy.nodeGpsErrorM)
        XCTAssertLessThan(MeshAccuracy.estimate(precisionBits: 31), MeshAccuracy.estimate(precisionBits: 30))
    }

    /// My node's fix goes out with MeshKit's coarse accuracy, or the estimate when it has none: never -1 (unknown).
    func testNodeFixUsesItsAccuracyElseTheEstimate() {
        XCTAssertEqual(MeshAccuracy.forNodeFix(accuracyM: 64.5, precisionBits: 19), 64.5)
        XCTAssertEqual(MeshAccuracy.forNodeFix(accuracyM: nil, precisionBits: nil), MeshAccuracy.nodeGpsErrorM)
        XCTAssertEqual(MeshAccuracy.forNodeFix(accuracyM: nil, precisionBits: 16), MeshAccuracy.estimate(precisionBits: 16))
        XCTAssertEqual(MeshAccuracy.forNodeFix(accuracyM: -1, precisionBits: nil), MeshAccuracy.nodeGpsErrorM)
        XCTAssertEqual(MeshAccuracy.forNodeFix(accuracyM: .nan, precisionBits: nil), MeshAccuracy.nodeGpsErrorM)
    }
}

final class PhoneFixFieldsTests: XCTestCase {
    func testNegativeAccuracyIsUnknown() {
        XCTAssertEqual(PhoneFixFields.accuracyM(horizontalAccuracy: 5), 5)
        XCTAssertEqual(PhoneFixFields.accuracyM(horizontalAccuracy: 0), 0)
        XCTAssertNil(PhoneFixFields.accuracyM(horizontalAccuracy: -1))
        XCTAssertNil(PhoneFixFields.accuracyM(horizontalAccuracy: .infinity))
    }

    /// MeshKit reads a fix time of 0 as "no time": a phone fix always has one.
    func testFixTimeIsNeverZero() {
        XCTAssertEqual(PhoneFixFields.fixTimeMs(timestampMs: 1_700_000_000_000, nowMs: 1_700_000_005_000), 1_700_000_000_000)
        XCTAssertEqual(PhoneFixFields.fixTimeMs(timestampMs: 0, nowMs: 1_700_000_005_000), 1_700_000_005_000)
        XCTAssertEqual(PhoneFixFields.fixTimeMs(timestampMs: -10, nowMs: 0), 1)
    }
}

final class PhoneGPSModeTests: XCTestCase {
    /// The phone feeds my location: full accuracy, foreground or not.
    func testWantedIsFull() {
        XCTAssertEqual(PhoneGPSMode.decide(phoneWanted: true, foreground: true), .full)
        XCTAssertEqual(PhoneGPSMode.decide(phoneWanted: true, foreground: false), .full)
    }

    /// The node feeds: fully off in the foreground, low accuracy in the background so the location session survives.
    func testNodeFeedsIsOffInForegroundLowInBackground() {
        XCTAssertEqual(PhoneGPSMode.decide(phoneWanted: false, foreground: true), .off)
        XCTAssertEqual(PhoneGPSMode.decide(phoneWanted: false, foreground: false), .low)
    }

    /// Only full-accuracy fixes are my location: a low-accuracy fix while the node feeds is never published.
    func testOnlyFullPublishes() {
        XCTAssertTrue(PhoneGPSMode.full.publishesFixes)
        XCTAssertFalse(PhoneGPSMode.low.publishesFixes)
        XCTAssertFalse(PhoneGPSMode.off.publishesFixes)
    }

    func testOnlyOffStopsCoreLocation() {
        XCTAssertFalse(PhoneGPSMode.off.updating)
        XCTAssertTrue(PhoneGPSMode.low.updating)
        XCTAssertTrue(PhoneGPSMode.full.updating)
    }

    /// After low → full, a fix queued while low or the cached coarse one (stamped before the switch) is not mine.
    func testFixBeforeTheSwitchToFullIsRejected() {
        XCTAssertFalse(PhoneGPSMode.accepts(fixTimestampMs: 999, accuracyM: 5, fullSinceMs: 1_000))
        XCTAssertFalse(PhoneGPSMode.accepts(fixTimestampMs: 400, accuracyM: 3_000, fullSinceMs: 1_000))
    }

    func testFixAfterTheSwitchIsAccepted() {
        XCTAssertTrue(PhoneGPSMode.accepts(fixTimestampMs: 1_000, accuracyM: 5, fullSinceMs: 1_000))
        XCTAssertTrue(PhoneGPSMode.accepts(fixTimestampMs: 1_500, accuracyM: nil, fullSinceMs: 1_000))
    }

    /// No window (launch, off → full, or the window already closed): every fix passes, so the launch fix is never lost.
    func testNoWindowAcceptsEverything() {
        XCTAssertTrue(PhoneGPSMode.accepts(fixTimestampMs: 0, accuracyM: nil, fullSinceMs: nil))
        XCTAssertTrue(PhoneGPSMode.accepts(fixTimestampMs: 400, accuracyM: 3_000, fullSinceMs: nil))
    }

    /// Low mode keeps Core Location's session, not a useful position: a filter of kilometres, not metres.
    func testLowDistanceFilterIsLarge() {
        XCTAssertGreaterThanOrEqual(PhoneGPSMode.lowDistanceFilterM, 1_000)
    }
}

final class CrewMembershipTests: XCTestCase {
    func testNilMeansNoFilter() {
        XCTAssertEqual(CrewMembership.keep(["a": 1, "s": 2], members: nil), ["a": 1, "s": 2])
        XCTAssertEqual(CrewMembership.keep(byRef: ["pin:1": ["a": 1, "s": 2]], members: nil), ["pin:1": ["a": 1, "s": 2]])
    }

    func testStrangersAreDropped() {
        XCTAssertEqual(CrewMembership.keep(["a": 1, "s": 2], members: ["a"]), ["a": 1])
        // A ref left with nobody goes too.
        XCTAssertEqual(CrewMembership.keep(byRef: ["pin:1": ["a": 1, "s": 2], "pin:2": ["s": 3]], members: ["a"]), ["pin:1": ["a": 1]])
    }
}

final class MeshFixRecordingTests: XCTestCase {
    let now: Int64 = 1_700_000_000_000
    private func old(checked: Int64) -> MeshFix {
        MeshFix(nodeNum: 1, lat: 1, lng: 1, fixTimeMs: checked, receivedAtMs: checked, checkedTimeMs: checked)
    }

    func testNilCheckedTimeKeepsOldAndIsNotRecordedWithoutOne() {
        XCTAssertFalse(MeshFixRecording.shouldReplace(old: old(checked: now - minute), checkedMs: nil, nowMs: now))
        XCTAssertFalse(MeshFixRecording.shouldReplace(old: nil, checkedMs: nil, nowMs: now))
    }
    func testNewerReplacesAndFirstIsRecorded() {
        XCTAssertTrue(MeshFixRecording.shouldReplace(old: old(checked: now - 5 * minute), checkedMs: now - minute, nowMs: now))
        XCTAssertTrue(MeshFixRecording.shouldReplace(old: nil, checkedMs: now - minute, nowMs: now))
    }
    func testOlderKeepsOld() {
        XCTAssertFalse(MeshFixRecording.shouldReplace(old: old(checked: now - minute), checkedMs: now - 5 * minute, nowMs: now))
    }
}
