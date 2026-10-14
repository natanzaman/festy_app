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

final class MeshSeedPolicyTests: XCTestCase {
    let now: Int64 = 1_700_000_000_000

    func testRecentStampIsFresh() {
        XCTAssertTrue(MeshSeedPolicy.isFresh(fixTimeMs: now - 5 * minute, gpsTimestampMs: nil, nowMs: now))
        XCTAssertTrue(MeshSeedPolicy.isFresh(fixTimeMs: now - 30 * minute, gpsTimestampMs: now - minute, nowMs: now))
    }

    func testOldOrMissingStampsAreNotFresh() {
        XCTAssertFalse(MeshSeedPolicy.isFresh(fixTimeMs: now - 11 * minute, gpsTimestampMs: nil, nowMs: now))
        XCTAssertFalse(MeshSeedPolicy.isFresh(fixTimeMs: 0, gpsTimestampMs: nil, nowMs: now))
        XCTAssertFalse(MeshSeedPolicy.isFresh(fixTimeMs: 0, gpsTimestampMs: 0, nowMs: now))
        // A node clock far ahead is not fresh either.
        XCTAssertFalse(MeshSeedPolicy.isFresh(fixTimeMs: now + 5 * minute, gpsTimestampMs: nil, nowMs: now))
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
