import XCTest
@testable import FestyCore

private let minute: Int64 = 60_000

final class MeshFixTimeTests: XCTestCase {
    let received: Int64 = 1_000_000_000

    func testPlausibleGpsTimeWins() {
        let gps = received - 2 * minute
        XCTAssertEqual(MeshFixTime.resolve(fixTimeMs: received - minute, gpsTimestampMs: gps, receivedAtMs: received, nowMs: received), gps)
    }

    func testStaleGpsFallsBackToFixTimeThenReceived() {
        let fix = received - 3 * minute
        XCTAssertEqual(MeshFixTime.resolve(fixTimeMs: fix, gpsTimestampMs: received - 20 * minute, receivedAtMs: received, nowMs: received), fix)
        XCTAssertEqual(MeshFixTime.resolve(fixTimeMs: received - 20 * minute, gpsTimestampMs: received - 16 * minute,
                                           receivedAtMs: received, nowMs: received), received)
    }

    func testFutureStampsAreNotTrusted() {
        XCTAssertEqual(MeshFixTime.resolve(fixTimeMs: received + 2 * minute, gpsTimestampMs: received + 5 * minute,
                                           receivedAtMs: received, nowMs: received), received)
        // Just inside the tolerance is fine (clocks are never exactly aligned).
        XCTAssertEqual(MeshFixTime.resolve(fixTimeMs: 0, gpsTimestampMs: received + 30_000, receivedAtMs: received, nowMs: received), received + 30_000)
        // A stamp ahead of the phone's clock is rejected even when the arrival stamp would allow it.
        XCTAssertEqual(MeshFixTime.resolve(fixTimeMs: 0, gpsTimestampMs: received + 30_000, receivedAtMs: received, nowMs: received - 5 * minute), received)
    }

    func testMissingStampsUseArrivalTime() {
        XCTAssertEqual(MeshFixTime.resolve(fixTimeMs: 0, gpsTimestampMs: nil, receivedAtMs: received, nowMs: received), received)
    }

    /// MeshKit's rule 10 time, taken at arrival, is the fix's time: an old GPS fix keeps its age, never "just now".
    func testCheckedTimeWinsOverTheClamp() {
        let old = received - 3 * 60 * minute
        let fix = MeshFix(nodeNum: 1, lat: 1, lng: 2, fixTimeMs: received, gpsTimestampMs: old, receivedAtMs: received,
                          checkedTimeMs: old)
        XCTAssertEqual(fix.resolvedTimeMs(nowMs: received), old)
        var unchecked = fix
        unchecked.checkedTimeMs = nil
        XCTAssertEqual(unchecked.resolvedTimeMs(nowMs: received), received)       // the old clamp: send time
    }
}

final class MeshModelsCodableTests: XCTestCase {
    private func roundTrip<T: Codable & Equatable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(T.self, from: data), value, file: file, line: line)
    }

    func testMeshModelsRoundTrip() throws {
        try roundTrip(MeshNodeEntry(nodeNum: 0xFFFF_FFFF, updatedAt: 7))
        try roundTrip(RelayedFix(lat: 1, lng: 2, acc: 3, fixTs: 4, relayedBy: "r", ts: 5))
        try roundTrip(RelayedFix(lat: 1, lng: 2, fixTs: 4))
        try roundTrip(RelayedIntent(status: .checkedIn, at: 9, etaAt: nil, relayedBy: "r", ts: 10))
        try roundTrip(FeedEntry(uid: "u", code: 12, ref: "pin:a", at: 3, relayedBy: "r", ts: 4))
        try roundTrip(MeshFix(nodeNum: 1, lat: 1, lng: 2, altitudeM: nil, fixTimeMs: 3, gpsTimestampMs: 4, receivedAtMs: 5))
    }

    func testMeshFixKeepsItsPrecisionAndOldDataStillDecodes() throws {
        var fix = MeshFix(nodeNum: 1, lat: 1, lng: 2, fixTimeMs: 3, receivedAtMs: 5)
        XCTAssertEqual(fix.precisionBits, 0)
        fix.precisionBits = 13
        try roundTrip(fix)
        // Persisted before precision was recorded: no key at all.
        let old = #"{"nodeNum":1,"lat":1,"lng":2,"fixTimeMs":3,"receivedAtMs":5}"#
        let decoded = try JSONDecoder().decode(MeshFix.self, from: Data(old.utf8))
        XCTAssertEqual(decoded, MeshFix(nodeNum: 1, lat: 1, lng: 2, fixTimeMs: 3, receivedAtMs: 5))
    }

    func testMeshFixKeepsItsCheckedTime() throws {
        let fix = MeshFix(nodeNum: 1, lat: 1, lng: 2, fixTimeMs: 3, receivedAtMs: 5, checkedTimeMs: 4)
        try roundTrip(fix)
        let old = #"{"nodeNum":1,"lat":1,"lng":2,"fixTimeMs":3,"receivedAtMs":5,"precisionBits":0}"#
        XCTAssertNil(try JSONDecoder().decode(MeshFix.self, from: Data(old.utf8)).checkedTimeMs)
    }

    func testRelayedFixDecodesFromTheDatabaseShape() throws {
        let json = #"{"lat":37.7,"lng":-122.4,"fixTs":100,"src":"node","relayedBy":"friend-ava","ts":200}"#
        let fix = try JSONDecoder().decode(RelayedFix.self, from: Data(json.utf8))
        XCTAssertEqual(fix, RelayedFix(lat: 37.7, lng: -122.4, acc: nil, fixTs: 100, src: "node", relayedBy: "friend-ava", ts: 200))
        XCTAssertEqual(FeedEntry(uid: "u", code: 1, at: 42).key, "u_42")
    }

    func testLiveLocationNeverEncodesItsSource() throws {
        let loc = LiveLocation(lat: 1, lng: 2, fixTs: 3, online: false, source: .mesh)
        let data = try JSONEncoder().encode(loc)
        XCTAssertFalse(String(data: data, encoding: .utf8)!.contains("source"))
        let decoded = try JSONDecoder().decode(LiveLocation.self, from: data)
        XCTAssertEqual(decoded.source, .cloud)                 // anything read back from the database is a cloud entry
        XCTAssertEqual(decoded.lat, 1)
        XCTAssertEqual(decoded.online, false)
    }

    func testHeartbeatKeepsTheFixTime() {
        let loc = LiveLocation(lat: 1, lng: 2, fixTs: 100, ts: 100, online: false, lastSeen: 100)
        let beat = loc.heartbeat(nowMs: 500)
        XCTAssertEqual(beat.fixTs, 100)
        XCTAssertEqual(beat.lastSeen, 500)
        XCTAssertEqual(beat.ts, 500)
        XCTAssertTrue(beat.online)
        XCTAssertEqual(beat.lat, 1)
    }
}

final class MeshConfigTests: XCTestCase {
    func testDecodesPremadeMapAndIgnoresFalseEntries() throws {
        let json = #"{"enabled":true,"chat":"full","relay":false,"premade":{"12":true,"3":false,"7":true},"updatedAt":5}"#
        let config = try JSONDecoder().decode(MeshConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config, MeshConfig(enabled: true, chat: .full, relay: false, premade: [12, 7], updatedAt: 5))
        XCTAssertTrue(config.allows(code: 12))
        XCTAssertFalse(config.allows(code: 3))
        XCTAssertNil(try JSONDecoder().decode(MeshConfig.self, from: Data(#"{"enabled":false,"chat":"off","relay":true,"updatedAt":1}"#.utf8)).premade)
    }

    func testDecodesPremadeArrayAsTheSdkDeliversIt() throws {
        // The RTDB iOS SDK turns {"1":true,"2":true} into [null,true,true] (small integer keys become a padded array).
        let json = #"{"enabled":false,"chat":"off","relay":true,"premade":[null,true,true],"updatedAt":1}"#
        let config = try JSONDecoder().decode(MeshConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.premade, [1, 2])
        XCTAssertFalse(config.enabled)
        XCTAssertEqual(config.chat, .off)
        XCTAssertNil(try JSONDecoder().decode(MeshConfig.self, from: Data(#"{"enabled":true,"chat":"off","relay":true,"premade":[],"updatedAt":1}"#.utf8)).premade)
        XCTAssertNil(try JSONDecoder().decode(MeshConfig.self, from: Data(#"{"enabled":true,"chat":"off","relay":true,"premade":null,"updatedAt":1}"#.utf8)).premade)
    }

    func testEncodesPremadeAsMapAndOmitsItWhenNil() throws {
        let data = try JSONEncoder().encode(MeshConfig(enabled: true, chat: .quick, relay: true, premade: [4], updatedAt: 9))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["premade"] as? [String: Bool], ["4": true])
        XCTAssertEqual(object["chat"] as? String, "quick")
        let all = try JSONEncoder().encode(MeshConfig.fallback)
        XCTAssertFalse(String(data: all, encoding: .utf8)!.contains("premade"))
        XCTAssertEqual(try JSONDecoder().decode(MeshConfig.self, from: data), MeshConfig(enabled: true, chat: .quick, relay: true, premade: [4], updatedAt: 9))
    }

    func testResolverPrecedenceIsWholeDocument() {
        let crew = MeshConfig(enabled: false, chat: .off, relay: false, premade: [1], updatedAt: 1)
        let global = MeshConfig(enabled: true, chat: .full, relay: true, premade: nil, updatedAt: 2)
        XCTAssertEqual(MeshConfigResolver.resolve(crew: crew, global: global), crew)
        XCTAssertEqual(MeshConfigResolver.resolve(crew: nil, global: global), global)
        XCTAssertEqual(MeshConfigResolver.resolve(crew: nil, global: nil), .fallback)
        XCTAssertEqual(MeshConfig.fallback, MeshConfig(enabled: true, chat: .quick, relay: true, premade: nil, updatedAt: 0))
        XCTAssertTrue(MeshConfig.fallback.allows(code: 65535))
    }
}

final class MeshRosterTests: XCTestCase {
    func testNewestClaimWinsPerNode() {
        var roster = MeshRoster()
        roster.apply(uid: "a", nodeNum: 1, at: 10, source: .mesh)
        roster.apply(uid: "b", nodeNum: 1, at: 20, source: .mesh)
        XCTAssertEqual(roster.uid(for: 1), "b")
        roster.apply(uid: "c", nodeNum: 1, at: 15, source: .mesh)     // older: ignored
        XCTAssertEqual(roster.uid(for: 1), "b")
        XCTAssertNil(roster.node(for: "a"))                            // one node, one person
    }

    func testCloudBeatsMeshRegardlessOfTime() {
        var roster = MeshRoster()
        roster.apply(uid: "a", nodeNum: 1, at: 100, source: .mesh)
        roster.apply(uid: "b", nodeNum: 1, at: 1, source: .cloud)
        XCTAssertEqual(roster.uid(for: 1), "b")
        roster.apply(uid: "c", nodeNum: 1, at: 1_000, source: .mesh)  // an announce never replaces the member's own write
        XCTAssertEqual(roster.uid(for: 1), "b")
        roster.apply(uid: "d", nodeNum: 1, at: 2, source: .cloud)      // a newer cloud write does
        XCTAssertEqual(roster.uid(for: 1), "d")
    }

    func testUidCurrentNodeIsItsNewestClaim() {
        var roster = MeshRoster()
        roster.apply(uid: "a", nodeNum: 1, at: 10, source: .cloud)
        roster.apply(uid: "a", nodeNum: 2, at: 20, source: .mesh)      // swapped nodes mid-festival
        XCTAssertEqual(roster.node(for: "a"), 2)
        XCTAssertEqual(roster.uid(for: 1), "a")                        // the old node still maps until someone else claims it
        roster.remove(uid: "a")
        XCTAssertNil(roster.node(for: "a"))
        XCTAssertNil(roster.uid(for: 1))
        XCTAssertTrue(roster.isEmpty)
    }

    func testCloudClaimDropsTheMembersOtherNodes() {
        var roster = MeshRoster()
        roster.apply(uid: "a", nodeNum: 1, at: 10, source: .mesh)
        roster.apply(uid: "a", nodeNum: 2, at: 20, source: .cloud)     // their own write names their current node
        XCTAssertNil(roster.uid(for: 1))
        XCTAssertEqual(roster.node(for: "a"), 2)
        roster.apply(uid: "a", nodeNum: 3, at: 30, source: .mesh)      // an announce only adds
        XCTAssertEqual(roster.uid(for: 2), "a")
        XCTAssertEqual(roster.node(for: "a"), 3)
    }

    func testCodableRoundTrip() throws {
        var roster = MeshRoster()
        roster.apply(uid: "a", nodeNum: 0xDEAD_BEEF, at: 10, source: .cloud)
        roster.apply(uid: "b", nodeNum: 2, at: 20, source: .mesh)
        let data = try JSONEncoder().encode(roster)
        let decoded = try JSONDecoder().decode(MeshRoster.self, from: data)
        XCTAssertEqual(decoded, roster)
        XCTAssertEqual(decoded.uid(for: 0xDEAD_BEEF), "a")
    }
}

final class LocationMergeTests: XCTestCase {
    let now: Int64 = 1_700_000_000_000
    let me = "me"

    private func cloud(fixTs: Int64?, lat: Double = 1, online: Bool = true, lastSeen: Int64? = nil, ts: Int64? = nil) -> LiveLocation {
        LiveLocation(lat: lat, lng: 2, acc: 5, fixTs: fixTs, ts: ts ?? fixTs, online: online, lastSeen: lastSeen, foreground: true)
    }
    private func meshFix(at t: Int64, lat: Double = 3) -> MeshFix {
        MeshFix(nodeNum: 7, lat: lat, lng: 4, fixTimeMs: t, gpsTimestampMs: t, receivedAtMs: t + 1_000)
    }
    private func relayed(at t: Int64, lat: Double = 5) -> RelayedFix {
        RelayedFix(lat: lat, lng: 6, acc: 9, fixTs: t, relayedBy: "r", ts: t + 2_000)
    }

    func testLargestTimeWinsAndTiesGoCloudMeshRelayed() {
        let t = now - minute
        var out = LocationMerge.merge(cloud: ["f": cloud(fixTs: t)], relayed: ["f": relayed(at: t + 10)], mesh: ["f": meshFix(at: t + 5)], myUid: me, nowMs: now)
        XCTAssertEqual(out["f"]?.source, .relayed)
        out = LocationMerge.merge(cloud: ["f": cloud(fixTs: t)], relayed: ["f": relayed(at: t)], mesh: ["f": meshFix(at: t)], myUid: me, nowMs: now)
        XCTAssertEqual(out["f"]?.source, .cloud)
        out = LocationMerge.merge(cloud: ["f": cloud(fixTs: t - 1)], relayed: ["f": relayed(at: t)], mesh: ["f": meshFix(at: t)], myUid: me, nowMs: now)
        XCTAssertEqual(out["f"]?.source, .mesh)
        out = LocationMerge.merge(cloud: [:], relayed: ["f": relayed(at: t + 1)], mesh: ["f": meshFix(at: t)], myUid: me, nowMs: now)
        XCTAssertEqual(out["f"]?.source, .relayed)
    }

    /// Rule 15: an old crew position is shown with its real age, never hidden for it; only the 24 h cap drops it.
    func testAnOldCheckedMeshFixKeepsItsAgeUntilTheCap() {
        let threeHours = now - 3 * 60 * minute
        let old = MeshFix(nodeNum: 7, lat: 3, lng: 4, fixTimeMs: now, gpsTimestampMs: threeHours, receivedAtMs: now,
                          checkedTimeMs: threeHours)
        let shown = LocationMerge.merge(cloud: [:], relayed: [:], mesh: ["f": old], myUid: me, nowMs: now)["f"]
        XCTAssertEqual(shown?.source, .mesh)
        XCTAssertEqual(shown?.fixTs, threeHours)
        var expired = old
        expired.checkedTimeMs = now - LocationMerge.maxAgeMs - minute
        XCTAssertNil(LocationMerge.merge(cloud: [:], relayed: [:], mesh: ["f": expired], myUid: me, nowMs: now)["f"])
    }

    func testMeshAndRelayedResultsCarryNoPresence() {
        let t = now - minute
        let mesh = LocationMerge.merge(cloud: [:], relayed: [:], mesh: ["f": meshFix(at: t)], myUid: me, nowMs: now)["f"]
        XCTAssertEqual(mesh, LiveLocation(lat: 3, lng: 4, acc: MeshAccuracy.nodeGpsErrorM, fixTs: t, ts: t + 1_000, sharing: .live, online: false,
                                          lastSeen: t + 1_000, foreground: false, source: .mesh))
        let viaRelay = LocationMerge.merge(cloud: [:], relayed: ["f": relayed(at: t)], mesh: [:], myUid: me, nowMs: now)["f"]
        XCTAssertEqual(viaRelay, LiveLocation(lat: 5, lng: 6, acc: 9, fixTs: t, ts: t + 2_000, sharing: .live, online: false,
                                             lastSeen: t + 2_000, foreground: false, source: .relayed))
        // A winning cloud entry is returned as is (presence, accuracy, foreground intact).
        let c = cloud(fixTs: t + 5, lastSeen: now)
        var expected = c; expected.source = .cloud
        XCTAssertEqual(LocationMerge.merge(cloud: ["f": c], relayed: ["f": relayed(at: t)], mesh: [:], myUid: me, nowMs: now)["f"], expected)
    }

    func testImplausibleMeshAndRelayedTimesAreDropped() {
        let t = now - minute
        let c = cloud(fixTs: t)
        var out = LocationMerge.merge(cloud: ["f": c], relayed: ["f": relayed(at: now + 3 * minute)], mesh: ["f": meshFix(at: now + 3 * minute)], myUid: me, nowMs: now)
        XCTAssertEqual(out["f"]?.source, .cloud)
        out = LocationMerge.merge(cloud: [:], relayed: ["f": relayed(at: now - 25 * 3600_000)], mesh: ["g": meshFix(at: now - 25 * 3600_000)], myUid: me, nowMs: now)
        XCTAssertTrue(out.isEmpty)
        // Just inside both edges is kept.
        out = LocationMerge.merge(cloud: [:], relayed: ["f": relayed(at: now + 2 * minute)], mesh: ["g": meshFix(at: now - 24 * 3600_000 + 2_000)], myUid: me, nowMs: now)
        XCTAssertEqual(out.count, 2)
    }

    func testPausedCloudEntryWinsEvenWithoutCoordinates() {
        let paused = LiveLocation(sharing: .paused, online: true, lastSeen: now)
        let out = LocationMerge.merge(cloud: ["f": paused], relayed: ["f": relayed(at: now)], mesh: ["f": meshFix(at: now)], myUid: me, nowMs: now)
        XCTAssertEqual(out["f"]?.sharing, .paused)
        XCTAssertNil(out["f"]?.coordinate)                     // the node's beacon never leaks a paused friend's position
        XCTAssertEqual(out["f"]?.source, .cloud)
    }

    func testCloudEntryWithoutCoordinatesIsNotACandidate() {
        let presenceOnly = LiveLocation(online: true, lastSeen: now)
        XCTAssertEqual(LocationMerge.merge(cloud: ["f": presenceOnly], relayed: ["f": relayed(at: now - 3 * minute)], mesh: [:], myUid: me, nowMs: now)["f"]?.source, .relayed)
        // Alone, it is still listed (they announced presence and have no fix yet).
        let alone = LocationMerge.merge(cloud: ["f": presenceOnly], relayed: [:], mesh: [:], myUid: me, nowMs: now)["f"]
        XCTAssertNotNil(alone)
        XCTAssertNil(alone?.coordinate)
    }

    func testCloudEntryWithoutFixTimeHasNoUsableTime() {
        // `ts` is when the entry was written (a heartbeat restamps it), not when the fix was taken.
        let noFix = cloud(fixTs: nil, lat: 10, ts: now)
        let out = LocationMerge.merge(cloud: ["f": noFix], relayed: ["f": relayed(at: now - 3 * minute)], mesh: [:], myUid: me, nowMs: now)
        XCTAssertEqual(out["f"]?.source, .relayed)
        // Alone it still passes through, like a presence-only entry.
        let alone = LocationMerge.merge(cloud: ["f": noFix], relayed: [:], mesh: [:], myUid: me, nowMs: now)["f"]
        XCTAssertEqual(alone?.lat, 10)
        XCTAssertEqual(alone?.source, .cloud)
    }

    func testFreshOnlinePresenceCarriesOverToAMeshOrRelayedWinner() {
        let t = now - 5 * minute
        let online = cloud(fixTs: t, lat: 10, online: true, lastSeen: now - 30_000, ts: now)   // foreground: true
        let viaMesh = LocationMerge.merge(cloud: ["f": online], relayed: [:], mesh: ["f": meshFix(at: t + minute)], myUid: me, nowMs: now)["f"]
        XCTAssertEqual(viaMesh?.source, .mesh)
        XCTAssertEqual(viaMesh?.lat, 3)
        XCTAssertEqual(viaMesh?.fixTs, t + minute)
        XCTAssertEqual(viaMesh?.online, true)
        XCTAssertEqual(viaMesh?.foreground, true)
        XCTAssertEqual(viaMesh?.lastSeen, now - 30_000)
        let viaRelay = LocationMerge.merge(cloud: ["f": online], relayed: ["f": relayed(at: t + minute)], mesh: [:], myUid: me, nowMs: now)["f"]
        XCTAssertEqual(viaRelay?.source, .relayed)
        XCTAssertEqual(viaRelay?.lat, 5)
        XCTAssertEqual(viaRelay?.online, true)
        XCTAssertEqual(viaRelay?.foreground, true)
        XCTAssertEqual(viaRelay?.lastSeen, now - 30_000)
        // Quiet for longer than the online window, or offline: no presence travels with the fix.
        let quiet = cloud(fixTs: t, online: true, lastSeen: now - 91_000, ts: now)
        let q = LocationMerge.merge(cloud: ["f": quiet], relayed: [:], mesh: ["f": meshFix(at: t + minute)], myUid: me, nowMs: now)["f"]
        XCTAssertEqual(q?.online, false)
        XCTAssertEqual(q?.foreground, false)
        let offline = cloud(fixTs: t, online: false, lastSeen: now, ts: now)
        XCTAssertEqual(LocationMerge.merge(cloud: ["f": offline], relayed: [:], mesh: ["f": meshFix(at: t + minute)], myUid: me, nowMs: now)["f"]?.online, false)
    }

    func testMyOwnEntryPassesThroughUntouched() {
        let mine = cloud(fixTs: now - 10 * minute, online: false)
        let out = LocationMerge.merge(cloud: [me: mine], relayed: [me: relayed(at: now)], mesh: [me: meshFix(at: now)], myUid: me, nowMs: now)
        XCTAssertEqual(out[me], mine)
        XCTAssertTrue(LocationMerge.merge(cloud: [:], relayed: [me: relayed(at: now)], mesh: [:], myUid: me, nowMs: now).isEmpty)
    }

    func testMeshAndRelayedWinnersCarryAnHonestAccuracy() {
        let t = now - minute
        var coarse = meshFix(at: t); coarse.precisionBits = 16
        let mesh = LocationMerge.merge(cloud: [:], relayed: [:], mesh: ["f": coarse], myUid: me, nowMs: now)["f"]
        XCTAssertEqual(mesh?.acc, MeshAccuracy.estimate(precisionBits: 16))
        // A relayed fix keeps the accuracy its relayer uploaded; an older upload without one gets the node GPS error.
        var bare = relayed(at: t); bare.acc = nil
        XCTAssertEqual(LocationMerge.merge(cloud: [:], relayed: ["f": bare], mesh: [:], myUid: me, nowMs: now)["f"]?.acc,
                       MeshAccuracy.estimate(precisionBits: 0))
        XCTAssertEqual(LocationMerge.merge(cloud: [:], relayed: ["f": relayed(at: t)], mesh: [:], myUid: me, nowMs: now)["f"]?.acc, 9)
    }

    func testDistanceErrorToAMeshFriendIsMoreThanMyOwn() {
        let friend = LocationMerge.merge(cloud: [:], relayed: [:], mesh: ["f": meshFix(at: now - minute)], myUid: me, nowMs: now)["f"]
        let combined = try! XCTUnwrap(Navigation.combinedAccuracy(mine: 5, theirs: friend?.acc))
        XCTAssertGreaterThan(combined, 5)
        XCTAssertEqual(combined, (25.0 + 100).squareRoot(), accuracy: 0.001)
    }

    func testMembershipDropsStrangersFromRelayedAndMeshOnly() {
        let t = now - minute
        let cloudIn = ["s": cloud(fixTs: t - minute), "f": cloud(fixTs: t - minute)]
        let relayedIn = ["s": relayed(at: t), "x": relayed(at: t)]
        let meshIn = ["y": meshFix(at: t), "f": meshFix(at: t)]
        let out = LocationMerge.merge(cloud: cloudIn, relayed: relayedIn, mesh: meshIn, myUid: me, nowMs: now, members: ["f", me])
        XCTAssertEqual(out["s"]?.source, .cloud)               // a stranger's newer relay is dropped; their cloud entry stays
        XCTAssertEqual(out["s"]?.lat, 1)
        XCTAssertNil(out["x"])
        XCTAssertNil(out["y"])
        XCTAssertEqual(out["f"]?.source, .mesh)
        // Not known yet (nil): nothing is filtered.
        let all = LocationMerge.merge(cloud: cloudIn, relayed: relayedIn, mesh: meshIn, myUid: me, nowMs: now, members: nil)
        XCTAssertEqual(all["s"]?.source, .relayed)
        XCTAssertNotNil(all["x"])
        XCTAssertNotNil(all["y"])
        // My own entry passes through even when the set doesn't list me.
        let mine = cloud(fixTs: t)
        XCTAssertEqual(LocationMerge.merge(cloud: [me: mine], relayed: [:], mesh: [:], myUid: me, nowMs: now, members: [])[me], mine)
    }

    func testQueuedCloudWritesLandingLaterCannotBeatANewerRelay() {
        // Offline owner's phone queued a fix at 11:00; a friend relayed their node at 11:20; the queue drains at 11:45
        // with the true fixTs (the heartbeat no longer restamps it), so the relay still wins.
        let eleven = now - 45 * minute
        let queued = cloud(fixTs: eleven, lat: 10, online: true, lastSeen: now, ts: now)
        let out = LocationMerge.merge(cloud: ["f": queued], relayed: ["f": relayed(at: eleven + 20 * minute, lat: 11)], mesh: [:], myUid: me, nowMs: now)
        XCTAssertEqual(out["f"]?.lat, 11)
        XCTAssertEqual(out["f"]?.source, .relayed)
        // Same data in both places: the cloud copy (with its presence) is shown.
        let same = LocationMerge.merge(cloud: ["f": cloud(fixTs: eleven, lat: 10)], relayed: ["f": relayed(at: eleven, lat: 10)], mesh: [:], myUid: me, nowMs: now)
        XCTAssertEqual(same["f"]?.source, .cloud)
    }
}

final class RelayPolicyTests: XCTestCase {
    let now: Int64 = 1_700_000_000_000
    let policy = RelayPolicy()

    private func fix(age: Int64) -> MeshFix {
        MeshFix(nodeNum: 1, lat: 1, lng: 2, fixTimeMs: now - age, gpsTimestampMs: now - age, receivedAtMs: now - age + 500)
    }

    func testUploadsOnlyWhatIsNewerThanTheCloud() {
        let d = policy.shouldUpload(fix: fix(age: minute), uid: "f", cloud: nil, relayed: nil, lastUploadMs: nil, nowMs: now)
        XCTAssertTrue(d.upload, d.reason)
        let staleCloud = LiveLocation(lat: 1, lng: 2, fixTs: now - 5 * minute, online: false, lastSeen: now - 5 * minute)
        XCTAssertTrue(policy.shouldUpload(fix: fix(age: minute), uid: "f", cloud: staleCloud, relayed: nil, lastUploadMs: nil, nowMs: now).upload)
        XCTAssertFalse(policy.shouldUpload(fix: fix(age: minute), uid: "f", cloud: nil,
                                           relayed: RelayedFix(lat: 1, lng: 2, fixTs: now - minute), lastUploadMs: nil, nowMs: now).upload)   // equal: not newer
        XCTAssertFalse(policy.shouldUpload(fix: fix(age: 2 * minute), uid: "f",
                                           cloud: LiveLocation(lat: 1, lng: 2, fixTs: now - minute, online: false, lastSeen: now - 5 * minute),
                                           relayed: nil, lastUploadMs: nil, nowMs: now).upload)
    }

    func testSkipsWhenTheirOwnPhoneIsPublishing() {
        let online = LiveLocation(lat: 1, lng: 2, fixTs: now - 10 * minute, online: true, lastSeen: now - 60_000)
        XCTAssertFalse(policy.shouldUpload(fix: fix(age: minute), uid: "f", cloud: online, relayed: nil, lastUploadMs: nil, nowMs: now).upload)
        let quiet = LiveLocation(lat: 1, lng: 2, fixTs: now - 10 * minute, online: true, lastSeen: now - 91_000)
        XCTAssertTrue(policy.shouldUpload(fix: fix(age: minute), uid: "f", cloud: quiet, relayed: nil, lastUploadMs: nil, nowMs: now).upload)
    }

    func testSkipsOldFixesPausedMembersAndRateLimits() {
        XCTAssertFalse(policy.shouldUpload(fix: fix(age: 11 * minute), uid: "f", cloud: nil, relayed: nil, lastUploadMs: nil, nowMs: now).upload)
        let paused = LiveLocation(sharing: .paused, online: true, lastSeen: now - 3600_000)
        XCTAssertFalse(policy.shouldUpload(fix: fix(age: minute), uid: "f", cloud: paused, relayed: nil, lastUploadMs: nil, nowMs: now).upload)
        XCTAssertFalse(policy.shouldUpload(fix: fix(age: minute), uid: "f", cloud: nil, relayed: nil, lastUploadMs: now - 20_000, nowMs: now).upload)
        XCTAssertTrue(policy.shouldUpload(fix: fix(age: minute), uid: "f", cloud: nil, relayed: nil, lastUploadMs: now - 30_000, nowMs: now).upload)
    }
}

final class MeshKeyReconcileTests: XCTestCase {
    let a = "festymesh://join?v=1&id=0a1b2c3d&k=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&n=Crew"
    let aRenamed = "festymesh://join?v=1&id=0a1b2c3d&k=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&n=Other%20name"
    let b = "festymesh://join?v=1&id=ffffffff&k=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB&n=Crew"

    func testAllFourOutcomes() {
        XCTAssertEqual(MeshKeyReconcile.decide(local: nil, cloud: nil, isOwner: true), .mint)
        XCTAssertEqual(MeshKeyReconcile.decide(local: nil, cloud: nil, isOwner: false), .keepLocal)
        XCTAssertEqual(MeshKeyReconcile.decide(local: nil, cloud: a, isOwner: false), .adoptCloud(a))
        XCTAssertEqual(MeshKeyReconcile.decide(local: a, cloud: nil, isOwner: true), .reupload(a))
        XCTAssertEqual(MeshKeyReconcile.decide(local: a, cloud: nil, isOwner: false), .keepLocal)
        XCTAssertEqual(MeshKeyReconcile.decide(local: a, cloud: a, isOwner: false), .keepLocal)
        XCTAssertEqual(MeshKeyReconcile.decide(local: a, cloud: aRenamed, isOwner: false), .keepLocal)   // same key, renamed crew
        XCTAssertEqual(MeshKeyReconcile.decide(local: a, cloud: b, isOwner: true), .conflict(local: a, cloud: b))
    }

    func testEmptyCloudValueCountsAsNone() {
        XCTAssertEqual(MeshKeyReconcile.decide(local: a, cloud: "  ", isOwner: false), .keepLocal)
        XCTAssertEqual(MeshKeyReconcile.decide(local: a, cloud: "  ", isOwner: true), .reupload(a))
        XCTAssertEqual(MeshKeyReconcile.decide(local: "", cloud: a, isOwner: false), .adoptCloud(a))
    }

    func testInviteIdIsReadTextually() {
        XCTAssertEqual(MeshKeyReconcile.inviteId(a), "0a1b2c3d")
        XCTAssertEqual(MeshKeyReconcile.inviteId("festymesh://join?id=zz&v=1"), "zz")
        XCTAssertEqual(MeshKeyReconcile.inviteId("garbage"), "garbage")                  // no id: the whole string compares
        XCTAssertEqual(MeshKeyReconcile.decide(local: "garbage", cloud: "garbage2", isOwner: false), .conflict(local: "garbage", cloud: "garbage2"))
    }
}

final class MockLocationStoreMeshTests: XCTestCase {
    func testStreamsYieldSeededValues() async throws {
        let store = MockLocationStore(now: { 77 })
        store.seedMeshNodes(groupId: "g", ["friend-ava": MeshNodeEntry(nodeNum: 11, updatedAt: 1)])
        store.seedRelayed(groupId: "g", uid: "friend-ava", RelayedFix(lat: 1, lng: 2, fixTs: 3, relayedBy: "x", ts: 4))
        store.seedMeshConfig(groupId: "g", MeshConfig(enabled: true, chat: .off, relay: false, premade: [1], updatedAt: 2))
        store.seedGlobalMeshConfig(MeshConfig(enabled: false, chat: .full, relay: true, premade: nil, updatedAt: 3))

        var nodes = store.meshNodes(groupId: "g").makeAsyncIterator()
        let n = await nodes.next()
        XCTAssertEqual(n?["friend-ava"]?.nodeNum, 11)
        var relayed = store.relayedFixes(groupId: "g").makeAsyncIterator()
        let r = await relayed.next()
        XCTAssertEqual(r?["friend-ava"]?.fixTs, 3)
        var config = store.meshConfig(groupId: "g").makeAsyncIterator()
        let c = await config.next()
        XCTAssertEqual(c??.chat, .off)
        var global = store.globalMeshConfig().makeAsyncIterator()
        let g = await global.next()
        XCTAssertEqual(g??.chat, .full)
        var key = store.meshKey(groupId: "g").makeAsyncIterator()
        let none = await key.next()
        XCTAssertEqual(none, .some(nil))                        // nothing written yet, but the stream still answers
        try await store.setMeshKey("festymesh://join?v=1&id=00000000&k=x&n=t", groupId: "g")
        let written = await key.next()
        XCTAssertEqual(written??.contains("id=00000000"), true)
        // Another crew sees none of it.
        var other = store.relayedFixes(groupId: "h").makeAsyncIterator()
        let o = await other.next()
        XCTAssertEqual(o?.isEmpty, true)
    }

    func testCrewMembersAreTheCrewAndItsSimulatedFriends() async throws {
        let store = MockLocationStore(now: { 1_000 })
        let crew = try await store.createCrew(name: "C", uid: MockLocationStore.meUid, expiresAt: 10_000)
        var it = store.crewMembers(groupId: crew.groupId).makeAsyncIterator()
        let first = await it.next()
        XCTAssertEqual(first, [MockLocationStore.meUid, "friend-ava", "friend-milo", "friend-zoe"])
        _ = try await store.joinCrew(code: crew.meta.joinCode, uid: "u2")
        let joined = await it.next()
        XCTAssertEqual(joined?.contains("u2"), true)
        try await store.leaveCrew(groupId: crew.groupId, uid: "u2")
        let left = await it.next()
        XCTAssertEqual(left?.contains("u2"), false)
        store.addFriend(uid: "friend-kai", name: "Kai", colorHex: "#34D399")
        let added = await it.next()
        XCTAssertEqual(added?.contains("friend-kai"), true)
        // A crew the store doesn't know has nobody.
        var other = store.crewMembers(groupId: "nope").makeAsyncIterator()
        let none = await other.next()
        XCTAssertEqual(none, [])
    }

    func testClearingAnIntentWritesATombstoneWithItsTime() async throws {
        let store = MockLocationStore(now: { 500 })
        var it = store.intents(groupId: "g").makeAsyncIterator()
        _ = await it.next()
        try await store.setIntent(groupId: "g", ref: "pin:a", status: .going, etaAt: 9, at: 100)
        let going = await it.next()
        XCTAssertEqual(going?["pin:a"]?[MockLocationStore.meUid], Intent(status: .going, etaAt: 9, updatedAt: 500, at: 100))
        try await store.setIntent(groupId: "g", ref: "pin:a", status: nil, etaAt: 9, at: 200)
        let cleared = await it.next()
        XCTAssertEqual(cleared?["pin:a"]?[MockLocationStore.meUid], Intent(status: .cleared, etaAt: nil, updatedAt: 500, at: 200))
        // The 4-arg form stamps "now" from the wall clock.
        let before = Int64(Date().timeIntervalSince1970 * 1000)
        try await store.setIntent(groupId: "g", ref: "pin:b", status: .here, etaAt: nil)
        let here = await it.next()
        let at = try XCTUnwrap(here?["pin:b"]?[MockLocationStore.meUid]?.at)
        XCTAssertGreaterThanOrEqual(at, before)
    }

    func testPublishedRelayAndNodeAreVisibleAndStamped() async throws {
        let store = MockLocationStore(now: { 900 })
        var relayed = store.relayedFixes(groupId: "g").makeAsyncIterator()
        _ = await relayed.next()
        try await store.publishRelayed(RelayedFix(lat: 1, lng: 2, acc: 4, fixTs: 3), for: "friend-ava", groupId: "g")
        let r = await relayed.next()
        XCTAssertEqual(r?["friend-ava"], RelayedFix(lat: 1, lng: 2, acc: 4, fixTs: 3, relayedBy: MockLocationStore.meUid, ts: 900))

        var nodes = store.meshNodes(groupId: "g").makeAsyncIterator()
        _ = await nodes.next()
        try await store.setMyMeshNode(nodeNum: 42, groupId: "g")
        let set = await nodes.next()
        XCTAssertEqual(set?[MockLocationStore.meUid], MeshNodeEntry(nodeNum: 42, updatedAt: 900))
        try await store.setMyMeshNode(nodeNum: nil, groupId: "g")
        let removed = await nodes.next()
        XCTAssertNil(removed?[MockLocationStore.meUid])

        var intents = store.relayedIntents(groupId: "g").makeAsyncIterator()
        _ = await intents.next()
        try await store.publishRelayedIntent(RelayedIntent(status: .here, at: 5), ref: "pin:a", for: "friend-zoe", groupId: "g")
        let ri = await intents.next()
        XCTAssertEqual(ri?["pin:a"]?["friend-zoe"], RelayedIntent(status: .here, at: 5, relayedBy: MockLocationStore.meUid, ts: 900))

        var feed = store.feed(groupId: "g").makeAsyncIterator()
        _ = await feed.next()
        let entry = FeedEntry(uid: "friend-zoe", code: 3, at: 6)
        try await store.publishFeed(entry, key: entry.key, groupId: "g")
        let f = await feed.next()
        XCTAssertEqual(f?["friend-zoe_6"], FeedEntry(uid: "friend-zoe", code: 3, at: 6, relayedBy: MockLocationStore.meUid, ts: 900))
    }

    func testLeavingTheCrewDropsMyNode() async throws {
        let store = MockLocationStore(now: { 1 })
        let crew = try await store.createCrew(name: "c", uid: MockLocationStore.meUid, expiresAt: 10)
        try await store.setMyMeshNode(nodeNum: 5, groupId: crew.groupId)
        var nodes = store.meshNodes(groupId: crew.groupId).makeAsyncIterator()
        let before = await nodes.next()
        XCTAssertEqual(before?[MockLocationStore.meUid], MeshNodeEntry(nodeNum: 5, updatedAt: 1))
        try await store.leaveCrew(groupId: crew.groupId, uid: MockLocationStore.meUid)
        let n = await nodes.next()
        XCTAssertNil(n?[MockLocationStore.meUid])
    }

    func testSetMeshConfigStampsUpdatedAt() async throws {
        let store = MockLocationStore(now: { 321 })
        try await store.setMeshConfig(MeshConfig(enabled: true, chat: .quick, relay: false, premade: [2]), groupId: "g")
        var config = store.meshConfig(groupId: "g").makeAsyncIterator()
        let c = await config.next()
        XCTAssertEqual(c??.updatedAt, 321)
        XCTAssertEqual(c??.premade, [2])
    }
}

final class PresenceMeshTests: XCTestCase {
    let now: Int64 = 1_000_000_000

    func testStationaryOnlinePhoneStaysLiveThroughHeartbeats() {
        let still = LiveLocation(lat: 1, lng: 1, fixTs: now - 30 * minute, online: true, lastSeen: now - 30_000)
        XCTAssertEqual(MarkerState.of(still, nowMs: now), .live)
        let quiet = LiveLocation(lat: 1, lng: 1, fixTs: now - 30 * minute, online: true, lastSeen: now - 5 * minute)
        XCTAssertEqual(MarkerState.of(quiet, nowMs: now), .faded)
        // A fresh fix with an old lastSeen is still fresh: the newer of the two counts.
        XCTAssertEqual(MarkerState.of(LiveLocation(lat: 1, lng: 1, fixTs: now - 10_000, online: true, lastSeen: now - 30 * minute), nowMs: now), .live)
    }

    func testOldStyleEntryWithoutLastSeenIsUnchanged() {
        XCTAssertEqual(MarkerState.of(LiveLocation(lat: 1, lng: 1, fixTs: now - 30_000), nowMs: now), .live)
        XCTAssertEqual(MarkerState.of(LiveLocation(lat: 1, lng: 1, fixTs: now - 5 * minute), nowMs: now), .faded)
        XCTAssertEqual(MarkerState.of(LiveLocation(lat: 1, lng: 1, fixTs: now - 11 * minute), nowMs: now), .stale)
    }

    func testOfflineCloudEntryIsStillOffline() {
        XCTAssertEqual(MarkerState.of(LiveLocation(lat: 1, lng: 1, fixTs: now, online: false, lastSeen: now), nowMs: now), .offline)
    }

    func testMeshAndRelayedEntriesAgeByFixTimeOnly() {
        let mesh = LiveLocation(lat: 1, lng: 1, fixTs: now - 30_000, online: false, lastSeen: now - 30_000, source: .mesh)
        XCTAssertEqual(MarkerState.of(mesh, nowMs: now), .live)
        // A relay's upload time (lastSeen) says nothing about the fix.
        let relayed = LiveLocation(lat: 1, lng: 1, fixTs: now - 5 * minute, online: false, lastSeen: now, source: .relayed)
        XCTAssertEqual(MarkerState.of(relayed, nowMs: now), .faded)
        XCTAssertEqual(MarkerState.of(LiveLocation(lat: 1, lng: 1, fixTs: now - 11 * minute, online: false, source: .mesh), nowMs: now), .stale)
        XCTAssertEqual(MarkerState.of(LiveLocation(fixTs: now, online: false, source: .mesh), nowMs: now), .unknown)
    }
}

final class LastSeenTests: XCTestCase {
    let now: Int64 = 1_700_000_000_000

    /// Mirrors MeshKit's `LocationPolicy.lastSeenAfterMs` (rule 15).
    func testThresholdIsFifteenMinutes() {
        XCTAssertEqual(LastSeen.afterMs, 15 * minute)
    }

    func testMeshAndRelayedFixesReadLastSeenAfterFifteenMinutes() {
        for source in [FixSource.mesh, .relayed] {
            XCTAssertFalse(LastSeen.applies(to: LiveLocation(lat: 1, lng: 1, fixTs: now - 15 * minute, online: false, source: source), nowMs: now))
            XCTAssertTrue(LastSeen.applies(to: LiveLocation(lat: 1, lng: 1, fixTs: now - 15 * minute - 1, online: false, source: source), nowMs: now))
        }
    }

    func testCloudPausedAndPositionlessEntriesNever() {
        XCTAssertFalse(LastSeen.applies(to: LiveLocation(lat: 1, lng: 1, fixTs: now - 60 * minute, online: true), nowMs: now))
        XCTAssertFalse(LastSeen.applies(to: LiveLocation(lat: 1, lng: 1, fixTs: now - 60 * minute, sharing: .paused, source: .mesh), nowMs: now))
        XCTAssertFalse(LastSeen.applies(to: LiveLocation(fixTs: now - 60 * minute, online: false, source: .mesh), nowMs: now))
    }
}

final class IntentModelTests: XCTestCase {
    func testEventTimePrefersAt() {
        XCTAssertEqual(Intent(status: .going, updatedAt: 50, at: 20).eventTime, 20)
        XCTAssertEqual(Intent(status: .going, updatedAt: 50).eventTime, 50)
    }

    func testCodableWithAndWithoutAt() throws {
        let old = try JSONDecoder().decode(Intent.self, from: Data(#"{"status":"here","updatedAt":5}"#.utf8))
        XCTAssertEqual(old, Intent(status: .here, etaAt: nil, updatedAt: 5, at: nil))
        let new = try JSONDecoder().decode(Intent.self, from: Data(#"{"status":"checkedIn","updatedAt":5,"at":3,"etaAt":9}"#.utf8))
        XCTAssertEqual(new, Intent(status: .checkedIn, etaAt: 9, updatedAt: 5, at: 3))
        let tomb = try JSONDecoder().decode(Intent.self, from: Data(#"{"status":"cleared","updatedAt":5,"at":3}"#.utf8))
        XCTAssertEqual(tomb.status, .cleared)
        let json = String(data: try JSONEncoder().encode(Intent(status: .going, updatedAt: 1)), encoding: .utf8)!
        XCTAssertFalse(json.contains("\"at\""))                 // nil stays absent, as the rules expect
        XCTAssertEqual(IntentStatus.checkedIn.rawValue, "checkedIn")
        XCTAssertEqual(IntentStatus.cleared.rawValue, "cleared")
    }
}
