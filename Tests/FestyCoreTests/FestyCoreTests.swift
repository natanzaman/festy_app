import XCTest
import CoreLocation
@testable import FestyCore

final class FestyCoreTests: XCTestCase {
    func testJoinCodeAlphabetAndLength() {
        XCTAssertEqual(JoinCodeGenerator.alphabet.count, 32)
        XCTAssertFalse(JoinCodeGenerator.alphabet.contains("O"))
        XCTAssertFalse(JoinCodeGenerator.alphabet.contains("I"))
        for _ in 0..<200 { XCTAssertTrue(JoinCodeGenerator.isValid(JoinCodeGenerator.generate())) }
        XCTAssertFalse(JoinCodeGenerator.isValid("ABCDEO"))
        XCTAssertFalse(JoinCodeGenerator.isValid("ABC"))
    }

    func testMarkerStateByAge() {
        let now: Int64 = 1_000_000_000
        func loc(age: Int64, sharing: SharingState = .live) -> LiveLocation {
            LiveLocation(lat: 1, lng: 1, fixTs: now - age, sharing: sharing)
        }
        XCTAssertEqual(MarkerState.of(loc(age: 30_000), nowMs: now), .live)
        XCTAssertEqual(MarkerState.of(loc(age: 5 * 60_000), nowMs: now), .faded)
        XCTAssertEqual(MarkerState.of(loc(age: 11 * 60_000), nowMs: now), .stale)
        XCTAssertEqual(MarkerState.of(loc(age: 0, sharing: .paused), nowMs: now), .paused)
        XCTAssertEqual(MarkerState.of(LiveLocation(), nowMs: now), .unknown)
        XCTAssertEqual(MarkerState.of(LiveLocation(lat: 1, lng: 1, fixTs: now, online: false), nowMs: now), .offline)
        XCTAssertEqual(MarkerState.of(LiveLocation(sharing: .paused, online: false), nowMs: now), .paused)
    }

    func testLiveLocationCodableOmitsNilAndRoundTrips() throws {
        let paused = LiveLocation(sharing: .paused, online: true, lastSeen: 5)
        let data = try JSONEncoder().encode(paused)
        let json = String(data: data, encoding: .utf8)!
        XCTAssertFalse(json.contains("lat"))
        XCTAssertEqual(try JSONDecoder().decode(LiveLocation.self, from: data), paused)
    }

    func testPublishReachesSubscriberWithServerTimestamp() async throws {
        let store = MockLocationStore(now: { 42 })
        var it = store.crewLocations(groupId: "g1").makeAsyncIterator()
        let initial = await it.next()
        XCTAssertEqual(initial?.isEmpty, true)

        try await store.publish(LiveLocation(lat: 10, lng: 20, fixTs: 1), groupId: "g1")
        let next = await it.next()
        XCTAssertEqual(next?[MockLocationStore.meUid]?.lat, 10)
        XCTAssertEqual(next?[MockLocationStore.meUid]?.ts, 42)
    }

    func testCrewsAreIsolated() async throws {
        let store = MockLocationStore()
        try await store.publish(LiveLocation(lat: 1, lng: 1), groupId: "a")
        var it = store.crewLocations(groupId: "b").makeAsyncIterator()
        let snap = await it.next()
        XCTAssertEqual(snap?.isEmpty, true)
    }

    func testSimulationMovesFriends() async {
        let store = MockLocationStore()
        var it = store.crewLocations(groupId: "g").makeAsyncIterator()
        _ = await it.next()
        store.simulateStep(groupId: "g")
        var latest: [String: LiveLocation] = [:]
        for _ in 0..<MockLocationStore.defaultFriends.count { latest = await it.next() ?? latest }
        let before = latest["friend-ava"]!
        store.simulateStep(groupId: "g")
        for _ in 0..<MockLocationStore.defaultFriends.count { latest = await it.next() ?? latest }
        let after = latest["friend-ava"]!
        XCTAssertNotEqual(before.lat, after.lat)
        XCTAssertEqual(latest.count, 3)
    }
}

final class CrewTests: XCTestCase {
    func testCreateThenJoinByCode() async throws {
        let store = MockLocationStore(now: { 1_000 })
        let crew = try await store.createCrew(name: "Sat", uid: "a", expiresAt: 5_000)
        XCTAssertTrue(JoinCodeGenerator.isValid(crew.meta.joinCode))

        let joined = try await store.joinCrew(code: " \(crew.meta.joinCode.lowercased()) ", uid: "b")
        XCTAssertEqual(joined.groupId, crew.groupId)
        let mine = await store.myCrew(uid: "b")
        XCTAssertEqual(mine?.groupId, crew.groupId)
    }

    func testJoinErrors() async throws {
        let store = MockLocationStore(now: { 10_000 })
        let crew = try await store.createCrew(name: "Old", uid: "a", expiresAt: 5_000)
        do { _ = try await store.joinCrew(code: "abc", uid: "b"); XCTFail() } catch { XCTAssertEqual(error as? CrewError, .invalidCode) }
        do { _ = try await store.joinCrew(code: "AAAAAA", uid: "b"); XCTFail() } catch { XCTAssertEqual(error as? CrewError, .codeNotFound) }
        do { _ = try await store.joinCrew(code: crew.meta.joinCode, uid: "b"); XCTFail() } catch { XCTAssertEqual(error as? CrewError, .codeExpired) }
    }

    func testLeaveRemovesMembershipAndLiveEntry() async throws {
        let store = MockLocationStore(now: { 1 })
        let crew = try await store.createCrew(name: "X", uid: MockLocationStore.meUid, expiresAt: 9)
        try await store.publish(LiveLocation(lat: 1, lng: 1), groupId: crew.groupId)
        try await store.leaveCrew(groupId: crew.groupId, uid: MockLocationStore.meUid)
        let mine = await store.myCrew(uid: MockLocationStore.meUid)
        XCTAssertNil(mine)
        var it = store.crewLocations(groupId: crew.groupId).makeAsyncIterator()
        let snap = await it.next()
        XCTAssertEqual(snap?.isEmpty, true)
    }
}

final class PinTests: XCTestCase {
    func testPinCreateStreamAndDelete() async throws {
        let store = MockLocationStore(now: { 77 })
        var it = store.pins(groupId: "g").makeAsyncIterator()
        let first = await it.next()
        XCTAssertEqual(first?.isEmpty, true)

        let id = try await store.createPin(Pin(kind: .meetup, title: "Main Stage", lat: 1, lng: 2, meetAt: 500, createdBy: "ignored"), groupId: "g")
        let after = await it.next()
        XCTAssertEqual(after?[id]?.title, "Main Stage")
        XCTAssertEqual(after?[id]?.createdBy, MockLocationStore.meUid)
        XCTAssertEqual(after?[id]?.createdAt, 77)

        try await store.deletePin(groupId: "g", pinId: id)
        let gone = await it.next()
        XCTAssertEqual(gone?.isEmpty, true)
    }

    func testUpdatePinChangesEditableFieldsAndKeepsAuthor() async throws {
        let store = MockLocationStore(now: { 5 })
        let id = try await store.createPin(Pin(kind: .custom, title: "Water", note: "old", lat: 1, lng: 2, createdBy: "x"), groupId: "g")
        var edit = Pin(kind: .meetup, title: "Water refill", note: nil, lat: 3, lng: 4, icon: "drop.fill", meetAt: 900, createdBy: "hijack", createdAt: 1)
        edit.expiresAt = 1
        try await store.updatePin(edit, pinId: id, groupId: "g")
        var it = store.pins(groupId: "g").makeAsyncIterator()
        let pin = (await it.next())?[id]
        XCTAssertEqual(pin?.title, "Water refill")
        XCTAssertEqual(pin?.kind, .meetup)
        XCTAssertNil(pin?.note)
        XCTAssertEqual(pin?.lat, 3)
        XCTAssertEqual(pin?.meetAt, 900)
        XCTAssertEqual(pin?.createdBy, MockLocationStore.meUid)        // author and creation time are not editable
        XCTAssertEqual(pin?.createdAt, 5)
    }

    func testIntentSetAndRemove() async throws {
        let store = MockLocationStore(now: { 9 })
        var it = store.intents(groupId: "g").makeAsyncIterator()
        _ = await it.next()
        try await store.setIntent(groupId: "g", ref: "pin:a", status: .going, etaAt: nil)
        let set = await it.next()
        XCTAssertEqual(set?["pin:a"]?[MockLocationStore.meUid]?.status, .going)
        try await store.setIntent(groupId: "g", ref: "pin:a", status: nil, etaAt: nil)
        let cleared = await it.next()
        XCTAssertEqual(cleared?["pin:a"]?[MockLocationStore.meUid]?.status, .cleared)   // a tombstone, not a delete (mesh plan)
    }

    func testArrivalFlipsOnlyGoingPinsWithinRadiusAndGoodAccuracy() {
        let pins = ["near": Pin(kind: .custom, title: "a", lat: 37.77000, lng: -122.48000, createdBy: "x"),
                    "far": Pin(kind: .custom, title: "b", lat: 37.78000, lng: -122.48000, createdBy: "x"),
                    "maybe": Pin(kind: .custom, title: "c", lat: 37.77001, lng: -122.48000, createdBy: "x")]
        let mine = [Pin.ref("near"): Intent(status: .going), Pin.ref("far"): Intent(status: .going), Pin.ref("maybe"): Intent(status: .maybe)]
        let here = CLLocationCoordinate2D(latitude: 37.77010, longitude: -122.48000)             // about 11 m from "near"
        XCTAssertEqual(Arrival.arrivedRefs(fix: here, accuracy: 5, pins: pins, myIntents: mine), ["pin:near"])
        XCTAssertEqual(Arrival.arrivedRefs(fix: here, accuracy: 120, pins: pins, myIntents: mine), [])   // too inaccurate
        let already = [Pin.ref("near"): Intent(status: .here)]
        XCTAssertEqual(Arrival.arrivedRefs(fix: here, accuracy: 5, pins: pins, myIntents: already), [])
    }
}

final class PlanTests: XCTestCase {
    private func plan(_ title: String, at start: Int64, by uid: String = "a") -> PlanItem {
        PlanItem(title: title, startAt: start, createdBy: uid)
    }

    func testTimelineMergesCrewAndMemberPlansSoonestFirst() {
        let entries = PlanTimeline.merge(
            crew: ["c1": plan("Dinner", at: 300), "c2": plan("Meet at gate", at: 100)],
            members: ["bob": ["m1": plan("Set: Fred again", at: 200, by: "bob")], "amy": ["m2": plan("Yoga", at: 50, by: "amy")]])
        XCTAssertEqual(entries.map(\.item.title), ["Yoga", "Meet at gate", "Set: Fred again", "Dinner"])
        XCTAssertEqual(entries[1].owner, .crew)
        XCTAssertEqual(entries[2].owner, .member("bob"))
        XCTAssertEqual(Set(entries.map(\.id)).count, 4)                       // ids are unique across crew and members
    }

    func testTimelineLinksPinsAndGroupsByDay() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let day: Int64 = 86_400_000
        var withPin = plan("Water", at: 5_000)
        withPin.targetRef = "pin:abc"
        let entries = PlanTimeline.merge(crew: ["x": withPin, "y": plan("Next day", at: day + 5_000)], members: [:])
        XCTAssertEqual(entries[0].pinId, "abc")
        XCTAssertNil(entries[1].pinId)
        XCTAssertEqual(PlanTimeline.byDay(entries, calendar: cal).map(\.entries.count), [1, 1])
    }

    func testMockSavesEditsAndDeletesPlans() async throws {
        let store = MockLocationStore(now: { 1_000 })
        var crew = store.groupPlan(groupId: "g").makeAsyncIterator()
        var mine = store.memberPlans(groupId: "g").makeAsyncIterator()
        _ = await crew.next(); _ = await mine.next()

        let id = try await store.savePlan(plan("Dinner", at: 10, by: "ignored"), id: nil, mine: false, groupId: "g")
        let created = await crew.next()
        XCTAssertEqual(created?[id]?.createdBy, MockLocationStore.meUid)
        XCTAssertEqual(created?[id]?.updatedAt, 1_000)

        _ = try await store.savePlan(plan("Late dinner", at: 20, by: "someone-else"), id: id, mine: false, groupId: "g")
        let edited = await crew.next()
        XCTAssertEqual(edited?[id]?.title, "Late dinner")
        XCTAssertEqual(edited?[id]?.createdBy, "someone-else")                 // edits keep the original author

        let own = try await store.savePlan(plan("Yoga", at: 5), id: nil, mine: true, groupId: "g")
        let ownSnap = await mine.next()
        XCTAssertEqual(ownSnap?[MockLocationStore.meUid]?[own]?.title, "Yoga")
        try await store.deletePlan(id: own, mine: true, groupId: "g")
        let gone = await mine.next()
        XCTAssertNil(gone?[MockLocationStore.meUid]?[own])
    }
}

final class NavigationTests: XCTestCase {
    private func c(_ lat: Double, _ lng: Double) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }

    func testArrivedIgnoresOldFixes() {
        let old: Int64 = 21 * 60_000, fresh: Int64 = 2 * 60_000
        XCTAssertFalse(Navigation.arrived(distance: 5, theirFixAgeMs: old))
        XCTAssertTrue(Navigation.nearOldFix(distance: 5, theirFixAgeMs: old))
        XCTAssertTrue(Navigation.arrived(distance: 5, theirFixAgeMs: fresh))
        XCTAssertFalse(Navigation.nearOldFix(distance: 5, theirFixAgeMs: fresh))
        XCTAssertTrue(Navigation.arrived(distance: 5, theirFixAgeMs: nil))      // a pin: distance alone decides
        XCTAssertFalse(Navigation.nearOldFix(distance: 5, theirFixAgeMs: nil))
        XCTAssertFalse(Navigation.arrived(distance: 50, theirFixAgeMs: fresh))
        XCTAssertFalse(Navigation.nearOldFix(distance: 50, theirFixAgeMs: fresh))
        XCTAssertFalse(Navigation.arrived(distance: nil, theirFixAgeMs: fresh))
        XCTAssertFalse(Navigation.nearOldFix(distance: nil, theirFixAgeMs: old))
        XCTAssertTrue(Navigation.arrived(distance: 5, theirFixAgeMs: LastSeen.afterMs))   // boundary is inclusive
        XCTAssertFalse(Navigation.nearOldFix(distance: 5, theirFixAgeMs: LastSeen.afterMs))
    }

    func testFreshnessAgeFollowsMarkerRule() {
        let now: Int64 = 10_000_000, min: Int64 = 60_000
        // Cloud friend standing still: old fix, recent heartbeat -> fresh.
        let still = LiveLocation(lat: 1, lng: 1, fixTs: now - 21 * min, online: true, lastSeen: now - 30_000, source: .cloud)
        let age = Navigation.freshnessAgeMs(for: still, nowMs: now)
        XCTAssertEqual(age, 30_000)
        XCTAssertTrue(Navigation.arrived(distance: 5, theirFixAgeMs: age))
        XCTAssertFalse(Navigation.nearOldFix(distance: 5, theirFixAgeMs: age))
        // Mesh: lastSeen does not count.
        let mesh = LiveLocation(lat: 1, lng: 1, fixTs: now - 21 * min, online: true, lastSeen: now - 30_000, source: .mesh)
        let meshAge = Navigation.freshnessAgeMs(for: mesh, nowMs: now)
        XCTAssertEqual(meshAge, 21 * min)
        XCTAssertFalse(Navigation.arrived(distance: 5, theirFixAgeMs: meshAge))
        XCTAssertTrue(Navigation.nearOldFix(distance: 5, theirFixAgeMs: meshAge))
        // Cloud with both old.
        let cold = LiveLocation(lat: 1, lng: 1, fixTs: now - 21 * min, online: true, lastSeen: now - 21 * min, source: .cloud)
        XCTAssertTrue(Navigation.nearOldFix(distance: 5, theirFixAgeMs: Navigation.freshnessAgeMs(for: cold, nowMs: now)))
        // No fix time.
        XCTAssertNil(Navigation.freshnessAgeMs(for: LiveLocation(lastSeen: now), nowMs: now))
    }

    func testBearingAlongCompassDirections() {
        let origin = c(37.77, -122.48)
        XCTAssertEqual(Navigation.bearing(from: origin, to: c(37.78, -122.48)), 0, accuracy: 0.01)       // north
        XCTAssertEqual(Navigation.bearing(from: origin, to: c(37.77, -122.47)), 90, accuracy: 0.2)       // east
        XCTAssertEqual(Navigation.bearing(from: origin, to: c(37.76, -122.48)), 180, accuracy: 0.01)     // south
        XCTAssertEqual(Navigation.bearing(from: origin, to: c(37.77, -122.49)), 270, accuracy: 0.2)      // west
        XCTAssertEqual(Navigation.bearing(from: c(0, 0), to: c(1, 1)), 45, accuracy: 0.3)               // north-east
    }

    func testDistance() {
        XCTAssertEqual(Navigation.distance(from: c(0, 0), to: c(1, 0)), 110_574, accuracy: 100)          // one degree of latitude at the equator, on the WGS-84 ellipsoid
        XCTAssertEqual(Navigation.distance(from: c(37.77, -122.48), to: c(37.78, -122.48)), 1_111, accuracy: 10)   // about 1.1 km per 0.01 degrees
        XCTAssertEqual(Navigation.distance(from: c(37.77, -122.48), to: c(37.77, -122.48)), 0, accuracy: 0.001)
    }

    func testArrowAngleTurnsWithTheHeading() {
        XCTAssertEqual(Navigation.arrowAngle(bearing: 90, heading: 90), 0)       // facing it: straight up
        XCTAssertEqual(Navigation.arrowAngle(bearing: 90, heading: 0), 90)       // it is to my right
        XCTAssertEqual(Navigation.arrowAngle(bearing: 10, heading: 350), 20)     // wraps past north
        XCTAssertEqual(Navigation.arrowAngle(bearing: 350, heading: 10), 340)
        XCTAssertEqual(Navigation.arrowAngle(bearing: 135, heading: nil), 135)   // no compass: relative to north
    }

    func testCompassPoints() {
        XCTAssertEqual(["N", "NE", "E", "SE", "S", "SW", "W", "NW"], [0, 45, 90, 135, 180, 225, 270, 315].map(Navigation.compassPoint))
        XCTAssertEqual(Navigation.compassPoint(359), "N")
        XCTAssertEqual(Navigation.compassPoint(22), "N")
        XCTAssertEqual(Navigation.compassPoint(23), "NE")
        XCTAssertEqual(Navigation.compassPoint(-90), "W")
    }
}

final class AccuracyTests: XCTestCase {
    func testCombinedAccuracyAddsIndependentErrors() {
        XCTAssertEqual(Navigation.combinedAccuracy(mine: 3, theirs: 4)!, 5, accuracy: 0.001)
        XCTAssertEqual(Navigation.combinedAccuracy(mine: 8, theirs: nil)!, 8)
        XCTAssertEqual(Navigation.combinedAccuracy(mine: nil, theirs: 6)!, 6)
        XCTAssertNil(Navigation.combinedAccuracy(mine: nil, theirs: nil))
        XCTAssertEqual(Navigation.combinedAccuracy(mine: -1, theirs: 6)!, 6)       // a negative accuracy means "invalid"
    }

    func testDirectionIsReliableOnlyBeyondTheErrorMargin() {
        XCTAssertTrue(Navigation.isDirectionReliable(distance: 300, accuracy: 10))
        XCTAssertFalse(Navigation.isDirectionReliable(distance: 30, accuracy: 20))   // inside twice the error
        XCTAssertFalse(Navigation.isDirectionReliable(distance: 12, accuracy: 2))    // never trust the bearing inside 15 m
        XCTAssertTrue(Navigation.isDirectionReliable(distance: 80, accuracy: nil))
        XCTAssertFalse(Navigation.isDirectionReliable(distance: 20, accuracy: nil))
    }

    func testFindRequestFreshness() {
        let request = FindRequest(from: "a", status: .requested, updatedAt: 1_000_000)
        XCTAssertTrue(request.isFresh(nowMs: 1_030_000))
        XCTAssertFalse(request.isFresh(nowMs: 1_120_000))        // stale requests never pop up
    }

    func testLiveLocationCarriesForegroundAndNavTo() throws {
        let loc = LiveLocation(lat: 1, lng: 2, foreground: true, navTo: "bob")
        let decoded = try JSONDecoder().decode(LiveLocation.self, from: JSONEncoder().encode(loc))
        XCTAssertEqual(decoded.foreground, true)
        XCTAssertEqual(decoded.navTo, "bob")
        let old = try JSONDecoder().decode(LiveLocation.self, from: Data(#"{"sharing":"live","online":true}"#.utf8))
        XCTAssertNil(old.foreground)                              // entries written by older builds still decode
    }
}

final class ScreenAngleTests: XCTestCase {
    private let flat = Vector3(0, 0, -1)          // lying screen-up: gravity points out of the back
    private let upright = Vector3(0, -1, 0)       // held in portrait: gravity points toward the bottom edge

    private func angle(_ x: Double, _ y: Double, _ z: Double, gravity: Vector3?) -> Double {
        Navigation.screenAngle(direction: Vector3(x, y, z), gravity: gravity) ?? -999
    }

    func testFlatPhoneUsesTheTopEdgeAsAhead() {
        XCTAssertEqual(angle(0, 1, 0, gravity: flat), 0, accuracy: 0.01)         // along the top edge: straight ahead
        XCTAssertEqual(angle(1, 0, 0, gravity: flat), 90, accuracy: 0.01)        // to the right
        XCTAssertEqual(angle(0, -1, 0, gravity: flat), 180, accuracy: 0.01)      // behind
        XCTAssertEqual(angle(-1, 0, 0, gravity: flat), 270, accuracy: 0.01)      // to the left
        // The case from the field test: held flat, friend almost along the top edge, a little to the left.
        XCTAssertEqual(angle(-0.25, 0.97, -0.01, gravity: flat), 345, accuracy: 1.5)
    }

    func testUprightPhoneUsesTheCameraDirectionAsAhead() {
        XCTAssertEqual(angle(0, 0, -1, gravity: upright), 0, accuracy: 0.01)
        XCTAssertEqual(angle(1, 0, 0, gravity: upright), 90, accuracy: 0.01)
        XCTAssertEqual(angle(0, 0, 1, gravity: upright), 180, accuracy: 0.01)
        XCTAssertEqual(angle(-1, 0, 0, gravity: upright), 270, accuracy: 0.01)
    }

    func testTiltedBetweenFlatAndUpright() {
        let tilted = Vector3(0, -0.7071, -0.7071)                                // 45 degrees
        XCTAssertEqual(angle(0, 1, -1, gravity: tilted), 0, accuracy: 0.5)       // the horizontal "ahead" in this pose
        XCTAssertEqual(angle(1, 0, 0, gravity: tilted), 90, accuracy: 0.5)
        XCTAssertEqual(angle(0, -1, 1, gravity: tilted), 180, accuracy: 0.5)
    }

    func testHeightDoesNotChangeTheLeftRightAnswer() {
        // Friend ahead and above (the old formula went wrong here when flat), and ahead and below.
        XCTAssertEqual(angle(0, 1, 1, gravity: flat), 0, accuracy: 0.01)
        XCTAssertEqual(angle(0.5, 1, -2, gravity: flat), angle(0.5, 1, 2, gravity: flat), accuracy: 0.01)
        XCTAssertEqual(angle(0, 1, -0.5, gravity: upright), 0, accuracy: 0.01)
    }

    func testStraightAboveOrBelowHasNoDirection() {
        XCTAssertNil(Navigation.screenAngle(direction: Vector3(0, 0, 1), gravity: flat))
        XCTAssertNil(Navigation.screenAngle(direction: Vector3(0, 1, 0), gravity: upright))
    }

    func testWithoutGravityItFallsBackToTheUprightFormula() {
        XCTAssertEqual(angle(1, 0, 0, gravity: nil), 90, accuracy: 0.01)
        XCTAssertEqual(angle(0, 0, -1, gravity: nil), 0, accuracy: 0.01)
    }
}

final class DistanceTrendTests: XCTestCase {
    private func feed(_ distances: [Double], every dt: Double = 0.1) -> DistanceTrend {
        var trend = DistanceTrend()
        for (i, d) in distances.enumerated() { trend.add(d, at: Double(i) * dt) }
        return trend
    }

    func testClosingInReadsAsCloser() {
        // 3.0 m down to 2.0 m over about 1.5 s: roughly 0.7 m/s.
        XCTAssertEqual(feed((0...15).map { 3.0 - Double($0) * 0.065 }).direction(), .closer)
    }

    func testWalkingAwayReadsAsFarther() {
        XCTAssertEqual(feed((0...15).map { 2.0 + Double($0) * 0.065 }).direction(), .farther)
    }

    func testStandingStillReadsAsSteadyEvenWithNoise() {
        let noisy = (0...15).map { 2.0 + (($0 % 2 == 0) ? 0.03 : -0.03) }
        XCTAssertEqual(feed(noisy).direction(), .steady)
    }

    func testNotEnoughDataSaysNothing() {
        XCTAssertNil(feed([2.0, 1.9, 1.8]).direction())                       // too few readings
        XCTAssertNil(feed([2.0, 1.9, 1.8, 1.7, 1.6], every: 0.05).direction())   // spread over only 0.2 s
    }

    func testOldReadingsAgeOut() {
        var trend = DistanceTrend()
        for i in 0...15 { trend.add(3.0 - Double(i) * 0.065, at: Double(i) * 0.1) }      // closing in
        for i in 0...25 { trend.add(2.0, at: 1.6 + Double(i) * 0.1) }                    // then standing still for 2.5 s
        XCTAssertEqual(trend.direction(), .steady)
    }
}

final class HeldArrowTests: XCTestCase {
    func testFirstReadingIsTakenAsIs() {
        var arrow = HeldArrow()
        arrow.add(40, at: 0)
        XCTAssertEqual(arrow.value(at: 0)?.angle ?? -1, 40, accuracy: 0.001)
        XCTAssertNil(HeldArrow().value(at: 0))
    }

    func testWobbleIsDampedAndCloseRangeMoreSo() {
        var far = HeldArrow(), near = HeldArrow()
        far.add(100, at: 0); far.add(120, at: 0.1)
        near.add(100, at: 0); near.add(120, at: 0.1, closeRange: true)
        XCTAssertEqual(far.value(at: 0.1)!.angle, 107, accuracy: 0.1)          // 35% of 20
        XCTAssertEqual(near.value(at: 0.1)!.angle, 103.6, accuracy: 0.1)       // 18% of 20
    }

    func testBlendingGoesTheShortWayAcrossNorth() {
        var arrow = HeldArrow()
        arrow.add(350, at: 0); arrow.add(10, at: 0.1)
        let a = arrow.value(at: 0.1)!.angle
        XCTAssertTrue(a > 350 || a < 10, "got \(a)")
    }

    func testARealTurnIsFollowedFaster() {
        var arrow = HeldArrow()
        arrow.add(0, at: 0); arrow.add(120, at: 0.1)
        XCTAssertEqual(arrow.value(at: 0.1)!.angle, 84, accuracy: 0.5)          // 70% of 120
    }

    func testTheHeldAngleIsKeptForeverAndReportsItsAge() {
        var arrow = HeldArrow()
        arrow.add(90, at: 10)
        XCTAssertEqual(arrow.value(at: 10.2)?.age ?? -1, 0.2, accuracy: 0.001)
        let old = arrow.value(at: 130)                                           // two minutes later, with no new reading
        XCTAssertEqual(old?.angle ?? -1, 90, accuracy: 0.001)
        XCTAssertEqual(old?.age ?? -1, 120, accuracy: 0.001)
    }

    func testTurningThePhoneTurnsTheHeldArrowTheOtherWayOnScreen() {
        var arrow = HeldArrow()
        arrow.add(30, at: 0)
        arrow.turn(counterclockwise: 30)                       // phone turns left: a fixed target moves right on screen
        XCTAssertEqual(arrow.value(at: 1)!.angle, 60, accuracy: 0.001)
        arrow.turn(counterclockwise: -40)                      // phone turns right by 40
        XCTAssertEqual(arrow.value(at: 1)!.angle, 20, accuracy: 0.001)
        arrow.turn(counterclockwise: -50)                      // wraps below zero
        XCTAssertEqual(arrow.value(at: 1)!.angle, 330, accuracy: 0.001)
        var empty = HeldArrow(); empty.turn(counterclockwise: 10)
        XCTAssertNil(empty.value(at: 0))
    }

    func testANewReadingAfterTurningBlendsWithTheTurnedAngle() {
        var arrow = HeldArrow()
        arrow.add(30, at: 0)
        arrow.turn(counterclockwise: 90)                       // held angle is now 120
        arrow.add(120, at: 1)                                  // a reading that agrees leaves it where it is
        XCTAssertEqual(arrow.value(at: 1)!.angle, 120, accuracy: 0.001)
        XCTAssertEqual(arrow.value(at: 1)!.age, 0, accuracy: 0.001)
    }

    func testYawChangeFromTheGyroscope() {
        let flat = Vector3(0, 0, -1), upright = Vector3(0, -1, 0)
        // 1 rad/s about the screen's normal for 0.1 s, phone flat: 5.73 degrees counterclockwise.
        XCTAssertEqual(Navigation.yawChange(rotationRate: Vector3(0, 0, 1), gravity: flat, dt: 0.1), 5.7296, accuracy: 0.01)
        // Upright, the vertical is the phone's long axis.
        XCTAssertEqual(Navigation.yawChange(rotationRate: Vector3(0, 1, 0), gravity: upright, dt: 0.1), 5.7296, accuracy: 0.01)
        // Turning about a horizontal axis (tipping the phone up) is not a turn of the arrow.
        XCTAssertEqual(Navigation.yawChange(rotationRate: Vector3(1, 0, 0), gravity: flat, dt: 0.1), 0, accuracy: 0.001)
        XCTAssertEqual(Navigation.yawChange(rotationRate: Vector3(0, 0, 1), gravity: Vector3(0, 0, 0), dt: 0.1), 0)
    }
}

final class UpcomingPlansTests: XCTestCase {
    private let hour: Int64 = 3_600_000
    private func plan(_ title: String, start: Int64, end: Int64? = nil) -> PlanItem {
        PlanItem(title: title, startAt: start, endAt: end, createdBy: "amy")
    }

    func testWindowKeepsWhatIsSoonAndWhatIsUnderWay() {
        let now: Int64 = 100 * hour
        let plans = [
            "past": plan("Breakfast", start: now - 5 * hour, end: now - 4 * hour),         // over
            "now": plan("Long set", start: now - hour, end: now + hour),                    // under way
            "soon": plan("Dinner", start: now + 3 * hour),
            "late": plan("Headliner", start: now + 20 * hour),
            "far": plan("Brunch", start: now + 30 * hour),                                  // beyond 24 h
        ]
        let titles = PlanTimeline.upcoming(plans: plans, owner: "amy", from: now).map(\.item.title)
        XCTAssertEqual(titles, ["Long set", "Dinner", "Headliner"])
    }

    func testLimitAndWindowLength() {
        let now: Int64 = 0
        let plans = ["a": plan("A", start: hour), "b": plan("B", start: 2 * hour), "c": plan("C", start: 5 * hour)]
        XCTAssertEqual(PlanTimeline.upcoming(plans: plans, owner: "amy", from: now, limit: 2).map(\.item.title), ["A", "B"])
        XCTAssertEqual(PlanTimeline.upcoming(plans: plans, owner: "amy", from: now, hours: 3).map(\.item.title), ["A", "B"])
        XCTAssertTrue(PlanTimeline.upcoming(plans: [:], owner: "amy", from: now).isEmpty)
    }

    func testEntriesBelongToTheOwner() {
        let entry = PlanTimeline.upcoming(plans: ["x": plan("A", start: 1)], owner: "amy", from: 0).first
        XCTAssertEqual(entry?.owner, .member("amy"))
    }
}

final class VenueArrivalTests: XCTestCase {
    private let spot = CLLocationCoordinate2D(latitude: 37.7700, longitude: -122.4800)

    private func fix(metersNorth: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: spot.latitude + metersNorth / 111_320, longitude: spot.longitude)
    }

    func testEachTargetUsesItsOwnRadius() {
        let stage = ArrivalTarget(ref: "poi:e:stage", coordinate: spot, radius: 75)
        let water = ArrivalTarget(ref: "poi:e:water", coordinate: spot, radius: 20)
        let going = ["poi:e:stage": Intent(status: .going), "poi:e:water": Intent(status: .going)]
        XCTAssertEqual(Arrival.arrivedRefs(fix: fix(metersNorth: 60), accuracy: 5, targets: [stage, water], myIntents: going), ["poi:e:stage"])
        XCTAssertEqual(Arrival.arrivedRefs(fix: fix(metersNorth: 25), accuracy: 5, targets: [water], myIntents: going), [])
        XCTAssertEqual(Arrival.arrivedRefs(fix: fix(metersNorth: 15), accuracy: 5, targets: [water], myIntents: going), ["poi:e:water"])
    }

    func testOnlyGoingAndOnlyWithGoodAccuracy() {
        let stage = ArrivalTarget(ref: "poi:e:stage", coordinate: spot, radius: 75)
        XCTAssertEqual(Arrival.arrivedRefs(fix: fix(metersNorth: 10), accuracy: 5, targets: [stage], myIntents: ["poi:e:stage": Intent(status: .maybe)]), [])
        XCTAssertEqual(Arrival.arrivedRefs(fix: fix(metersNorth: 10), accuracy: 5, targets: [stage], myIntents: ["poi:e:stage": Intent(status: .here)]), [])
        XCTAssertEqual(Arrival.arrivedRefs(fix: fix(metersNorth: 10), accuracy: 90, targets: [stage], myIntents: ["poi:e:stage": Intent(status: .going)]), [])
        XCTAssertEqual(Arrival.arrivedRefs(fix: fix(metersNorth: 10), accuracy: nil, targets: [stage], myIntents: [:]), [])
    }

    func testFestivalIconsOnPins() {
        var pin = Pin(kind: .custom, title: "t", lat: 0, lng: 0, icon: "fest:water", createdBy: "u")
        XCTAssertEqual(pin.festivalKindId, "water")
        XCTAssertEqual(pin.symbolName, "mappin")                    // not an SF Symbol
        pin.icon = "drop.fill"
        XCTAssertNil(pin.festivalKindId)
        XCTAssertEqual(pin.symbolName, "drop.fill")
        pin.icon = "fest:"
        XCTAssertNil(pin.festivalKindId)
        pin.icon = nil
        XCTAssertEqual(pin.symbolName, "mappin")
        pin.kind = .meetup
        XCTAssertEqual(pin.symbolName, "flag.fill")
        XCTAssertLessThanOrEqual(("fest:" + String(repeating: "k", count: 35)).count, 40)
    }
}

final class CrewFestivalTests: XCTestCase {
    func testMockCrewKeepsItsFestival() async throws {
        let store = MockLocationStore()
        let withFest = try await store.createCrew(name: "A", uid: "u", expiresAt: 1, eventId: "demo-fest")
        XCTAssertEqual(withFest.meta.eventId, "demo-fest")
        let without = try await store.createCrew(name: "B", uid: "u", expiresAt: 1)       // the convenience overload
        XCTAssertNil(without.meta.eventId)
    }
}
