import XCTest
@testable import FestyCore

final class RelayPlannerTests: XCTestCase {
    let now: Int64 = 1_700_000_000_000
    let minute: Int64 = 60_000

    private func fix(node: UInt32 = 0x1001, age: Int64, stamped: Bool = true) -> MeshFix {
        MeshFix(nodeNum: node, lat: 37.77, lng: -122.48, fixTimeMs: stamped ? now - age : 0,
                gpsTimestampMs: stamped ? now - age : nil, receivedAtMs: now - age + 500)
    }

    private func inputs(_ fixes: [String: MeshFix], cloud: [String: LiveLocation] = [:], relayed: [String: RelayedFix] = [:],
                        last: [String: Int64] = [:], relay: Bool = true, connected: Bool = true) -> RelayPlanner.Inputs {
        RelayPlanner.Inputs(fixes: fixes, cloud: cloud, relayed: relayed, lastUploadMs: last, myUid: "me", nowMs: now,
                            relayEnabled: relay, cloudConnected: connected)
    }

    func testUploadsANewerFixWithTheResolvedTimeAndMeAsRelayer() {
        let planned = RelayPlanner.plan(inputs(["ava": fix(age: minute)]))
        let ava = try! XCTUnwrap(planned["ava"])
        XCTAssertEqual(ava.fixTs, now - minute)
        XCTAssertEqual(ava.relayedBy, "me")
        XCTAssertEqual(ava.src, "node")
        XCTAssertEqual(ava.acc, MeshAccuracy.estimate(precisionBits: 0))           // the node's GPS error, never nil
        XCTAssertEqual(ava.ts, 0)                                              // the store stamps server time
        XCTAssertEqual(ava.lat, 37.77); XCTAssertEqual(ava.lng, -122.48)
        // A fix with no usable stamp resolves to its arrival time.
        let unstamped = RelayPlanner.plan(uid: "ava", inputs(["ava": fix(age: minute, stamped: false)]))
        XCTAssertEqual(unstamped?.fixTs, now - minute + 500)
    }

    func testUploadedAccuracyFollowsTheNodesPrecision() {
        var coarse = fix(age: minute); coarse.precisionBits = 16
        XCTAssertEqual(RelayPlanner.plan(uid: "ava", inputs(["ava": coarse]))?.acc, MeshAccuracy.estimate(precisionBits: 16))
    }

    func testSkipsWhenTheirOwnPhoneIsPublishing() {
        let online = LiveLocation(lat: 1, lng: 2, fixTs: now - 10 * minute, online: true, lastSeen: now - 60_000)
        XCTAssertTrue(RelayPlanner.plan(inputs(["ava": fix(age: minute)], cloud: ["ava": online])).isEmpty)
        let quiet = LiveLocation(lat: 1, lng: 2, fixTs: now - 10 * minute, online: true, lastSeen: now - 91_000)
        XCTAssertNotNil(RelayPlanner.plan(inputs(["ava": fix(age: minute)], cloud: ["ava": quiet]))["ava"])
    }

    func testSkipsOldFixesAndPausedMembers() {
        XCTAssertTrue(RelayPlanner.plan(inputs(["ava": fix(age: 11 * minute)])).isEmpty)
        let paused = LiveLocation(sharing: .paused, online: false, lastSeen: now - 3600_000)
        XCTAssertTrue(RelayPlanner.plan(inputs(["ava": fix(age: minute)], cloud: ["ava": paused])).isEmpty)
    }

    func testSkipsWhatTheCloudAlreadyHas() {
        let relayed = RelayedFix(lat: 1, lng: 2, fixTs: now - minute, relayedBy: "milo")
        XCTAssertTrue(RelayPlanner.plan(inputs(["ava": fix(age: minute)], relayed: ["ava": relayed])).isEmpty)   // equal: not newer
        let older = RelayedFix(lat: 1, lng: 2, fixTs: now - 2 * minute, relayedBy: "milo")
        XCTAssertNotNil(RelayPlanner.plan(inputs(["ava": fix(age: minute)], relayed: ["ava": older]))["ava"])
    }

    func testRespectsThePerUidInterval() {
        let two = ["ava": fix(age: minute), "milo": fix(node: 0x1002, age: minute)]
        let planned = RelayPlanner.plan(inputs(two, last: ["ava": now - 20_000, "milo": now - 30_000]))
        XCTAssertNil(planned["ava"])
        XCTAssertNotNil(planned["milo"])
    }

    func testPlansNothingWhenRelayingIsOffOrOffline() {
        XCTAssertTrue(RelayPlanner.plan(inputs(["ava": fix(age: minute)], relay: false)).isEmpty)
        XCTAssertTrue(RelayPlanner.plan(inputs(["ava": fix(age: minute)], connected: false)).isEmpty)
    }

    func testSkipsAUidPausedOverTheMesh() {
        var inputs = inputs(["ava": fix(age: minute), "milo": fix(node: 0x1002, age: minute)])
        inputs.pausedUids = ["ava"]
        let planned = RelayPlanner.plan(inputs)
        XCTAssertNil(planned["ava"])
        XCTAssertNotNil(planned["milo"])
    }

    func testNeverPlansMyOwnUid() {
        let planned = RelayPlanner.plan(inputs(["me": fix(age: minute), "ava": fix(node: 0x1002, age: minute)]))
        XCTAssertNil(planned["me"])
        XCTAssertNotNil(planned["ava"])
    }
}

final class MeshMemberNameTests: XCTestCase {
    func testTrimsToThirtyTwoBytesOnCharacterBoundariesAndFallsBack() {
        XCTAssertEqual(MeshMemberName.forAnnounce("  Natan  "), "Natan")
        XCTAssertEqual(MeshMemberName.forAnnounce(""), "Festy member")
        XCTAssertEqual(MeshMemberName.forAnnounce("\u{01}\t"), "Festy member")
        let long = String(repeating: "é", count: 20)                       // 40 bytes
        let trimmed = MeshMemberName.forAnnounce(long)
        XCTAssertEqual(trimmed, String(repeating: "é", count: 16))
        XCTAssertLessThanOrEqual(trimmed.utf8.count, MeshMemberName.maxBytes)
    }
}

final class MyLocationSourceTextTests: XCTestCase {
    func testLine() {
        XCTAssertEqual(MyLocationSourceText.line(node: true), "Location: node")
        XCTAssertEqual(MyLocationSourceText.line(node: false), "Location: phone")
    }
}
