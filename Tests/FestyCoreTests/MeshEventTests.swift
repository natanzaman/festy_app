import XCTest
@testable import FestyCore

private let minute: Int64 = 60_000
private let elevenAM: Int64 = 1_786_000_000_000

final class MeshEventKindTests: XCTestCase {
    func testRawValuesEqualTheSpecInts() {
        let expected: [MeshEventKind: Int] = [.going: 1, .maybe: 2, .here: 3, .checkedIn: 4, .cleared: 5, .message: 6,
                                              .sharingPaused: 7, .sharingResumed: 8]
        XCTAssertEqual(MeshEventKind.allCases.count, 8)
        for kind in MeshEventKind.allCases { XCTAssertEqual(kind.rawValue, expected[kind], "\(kind)") }
        XCTAssertEqual(try JSONEncoder().encode(MeshEventKind.checkedIn), Data("4".utf8))
    }

    func testStatusRoundTrip() {
        for status: IntentStatus in [.going, .maybe, .here, .checkedIn] {
            XCTAssertEqual(MeshEventKind(status: status).status, status)
        }
        XCTAssertEqual(MeshEventKind(status: nil), .cleared)
        XCTAssertEqual(MeshEventKind(status: .cleared), .cleared)
        XCTAssertNil(MeshEventKind.cleared.status)
        XCTAssertNil(MeshEventKind.message.status)
        XCTAssertNil(MeshEventKind.sharingPaused.status)
        XCTAssertNil(MeshEventKind.sharingResumed.status)
        XCTAssertEqual(MeshEventKind.allCases.filter(\.isStatus), [.going, .maybe, .here, .checkedIn, .cleared])
    }

    func testRankOrder() {
        let r = MeshEventKind.rank
        XCTAssertGreaterThan(r[.checkedIn]!, r[.here]!)
        XCTAssertGreaterThan(r[.here]!, r[.going]!)
        XCTAssertGreaterThan(r[.going]!, r[.maybe]!)
        XCTAssertGreaterThan(r[.maybe]!, r[.cleared]!)
        XCTAssertNil(r[.message])
    }
}

final class MeshRefTests: XCTestCase {
    func testGrammar() {
        XCTAssertEqual(MeshRef.pin("abc"), "pin:abc")
        XCTAssertEqual(MeshRef.poi(eventId: "fest", poiId: "stage"), "poi:fest:stage")
        XCTAssertEqual(PlaceRef(MeshRef.pin("abc")), .pin("abc"), "mesh refs parse back as place refs")
    }

    func testValidityBounds() {
        XCTAssertFalse(MeshRef.isValid(""))
        XCTAssertTrue(MeshRef.isValid("a"))
        XCTAssertTrue(MeshRef.isValid(String(repeating: "a", count: 96)))
        XCTAssertFalse(MeshRef.isValid(String(repeating: "a", count: 97)))
        // Bytes, not characters: 48 two-byte characters fit, 49 do not.
        XCTAssertTrue(MeshRef.isValid(String(repeating: "é", count: 48)))
        XCTAssertFalse(MeshRef.isValid(String(repeating: "é", count: 49)))
        XCTAssertFalse(MeshRef.isValid("a\u{0}b"))
        XCTAssertFalse(MeshRef.isValid("a\nb"))
        XCTAssertFalse(MeshRef.isValid("a\u{1F}"))
        XCTAssertFalse(MeshRef.isValid("a\u{7F}"))
        XCTAssertTrue(MeshRef.isValid("a\u{80}b"), "C1 controls are allowed by the spec")
        XCTAssertTrue(MeshRef.isValid("poi:a b"))
    }
}

final class IntentMergeTests: XCTestCase {
    let now = elevenAM + 45 * minute

    private func merge(cloud: Intent? = nil, relayed: RelayedIntent? = nil, overlay: RelayedIntent? = nil,
                       nowMs: Int64? = nil) -> Intent? {
        let ref = "pin:a", uid = "friend-ava"
        let result = IntentMerge.merge(cloud: cloud.map { [ref: [uid: $0]] } ?? [:],
                                       relayed: relayed.map { [ref: [uid: $0]] } ?? [:],
                                       overlay: overlay.map { [ref: [uid: $0]] } ?? [:], nowMs: nowMs ?? now)
        return result[ref]?[uid]
    }

    func testPlanWorkedExampleQueuedOldGoingLosesToRelayedHere() {
        // Offline owner taps going at 11:00, auto-flips to here at 11:20 (relayed), queued going lands at 11:45.
        let queued = Intent(status: .going, updatedAt: elevenAM + 45 * minute, at: elevenAM)
        let here = RelayedIntent(status: .here, at: elevenAM + 20 * minute, relayedBy: "friend-milo", ts: elevenAM + 21 * minute)
        XCTAssertEqual(merge(cloud: queued, relayed: here),
                       Intent(status: .here, etaAt: nil, updatedAt: elevenAM + 20 * minute, at: elevenAM + 20 * minute))
    }

    func testNewerMeshCandidateWinsAndCarriesItsEta() {
        let cloud = Intent(status: .maybe, updatedAt: elevenAM, at: elevenAM)
        let b = RelayedIntent(status: .going, at: elevenAM + minute, etaAt: elevenAM + 30 * minute)
        XCTAssertEqual(merge(cloud: cloud, overlay: b),
                       Intent(status: .going, etaAt: elevenAM + 30 * minute, updatedAt: elevenAM + minute, at: elevenAM + minute))
    }

    func testNewerCloudWins() {
        let cloud = Intent(status: .maybe, updatedAt: elevenAM + 2 * minute, at: elevenAM + 2 * minute)
        XCTAssertEqual(merge(cloud: cloud, relayed: RelayedIntent(status: .here, at: elevenAM + minute)), cloud)
    }

    func testCloudWithoutAtUsesUpdatedAt() {
        let cloud = Intent(status: .maybe, updatedAt: elevenAM + 2 * minute)
        XCTAssertEqual(merge(cloud: cloud, relayed: RelayedIntent(status: .here, at: elevenAM + minute)), cloud)
        XCTAssertEqual(merge(cloud: cloud, relayed: RelayedIntent(status: .here, at: elevenAM + 3 * minute))?.status, .here)
    }

    func testFutureMeshCandidateIsIgnored() {
        let cloud = Intent(status: .maybe, updatedAt: elevenAM, at: elevenAM)
        XCTAssertEqual(merge(cloud: cloud, relayed: RelayedIntent(status: .here, at: now + 10 * minute + 1)), cloud)
        XCTAssertNil(merge(overlay: RelayedIntent(status: .here, at: now + 11 * minute)))
        // Exactly at the tolerance still counts.
        XCTAssertEqual(merge(cloud: cloud, relayed: RelayedIntent(status: .here, at: now + 10 * minute))?.status, .here)
        // A skewed overlay can't hide a valid relayed entry.
        XCTAssertEqual(merge(cloud: cloud, relayed: RelayedIntent(status: .going, at: elevenAM + minute),
                             overlay: RelayedIntent(status: .here, at: now + 20 * minute))?.status, .going)
    }

    func testEqualTimeGoesToHigherRank() {
        let cloud = Intent(status: .going, updatedAt: elevenAM + 5 * minute, at: elevenAM)
        XCTAssertEqual(merge(cloud: cloud, relayed: RelayedIntent(status: .checkedIn, at: elevenAM))?.status, .checkedIn)
        let checkedIn = Intent(status: .checkedIn, updatedAt: elevenAM, at: elevenAM)
        XCTAssertEqual(merge(cloud: checkedIn, relayed: RelayedIntent(status: .here, at: elevenAM)), checkedIn)
    }

    func testFullTieKeepsTheCloudEntry() {
        let cloud = Intent(status: .going, etaAt: elevenAM + 9 * minute, updatedAt: elevenAM + 3 * minute, at: elevenAM)
        XCTAssertEqual(merge(cloud: cloud, relayed: RelayedIntent(status: .going, at: elevenAM, etaAt: elevenAM + 20 * minute)), cloud)
    }

    func testClearedWinnerRemovesTheEntry() {
        let cloud = Intent(status: .going, updatedAt: elevenAM, at: elevenAM)
        XCTAssertNil(merge(cloud: cloud, overlay: RelayedIntent(status: .cleared, at: elevenAM + minute)))
        // A cloud tombstone beats an older relayed status: the status can't come back.
        let tombstone = Intent(status: .cleared, updatedAt: elevenAM + 2 * minute, at: elevenAM + 2 * minute)
        XCTAssertNil(merge(cloud: tombstone, relayed: RelayedIntent(status: .here, at: elevenAM + minute)))
        XCTAssertNil(merge(cloud: tombstone))
        // Equal time: any status outranks cleared.
        XCTAssertEqual(merge(cloud: tombstone, relayed: RelayedIntent(status: .maybe, at: elevenAM + 2 * minute))?.status, .maybe)
    }

    func testOverlayAndRelayedPickTheLargerAt() {
        let relayed = RelayedIntent(status: .going, at: elevenAM + 2 * minute)
        let overlay = RelayedIntent(status: .maybe, at: elevenAM + 3 * minute)
        XCTAssertEqual(merge(relayed: relayed, overlay: overlay)?.status, .maybe)
        XCTAssertEqual(merge(relayed: overlay, overlay: relayed)?.status, .maybe)
        // An older overlay can't override a newer relayed tombstone.
        XCTAssertNil(merge(relayed: RelayedIntent(status: .cleared, at: elevenAM + 4 * minute), overlay: overlay))
    }

    func testMergeKeepsOtherEntriesAndDropsEmptyRefs() {
        let result = IntentMerge.merge(
            cloud: ["pin:a": ["u1": Intent(status: .going, updatedAt: 1, at: 1), "u2": Intent(status: .cleared, updatedAt: 1, at: 1)],
                    "pin:b": ["u1": Intent(status: .cleared, updatedAt: 1, at: 1)]],
            relayed: ["pin:c": ["u3": RelayedIntent(status: .here, at: 2)]],
            overlay: [:], nowMs: now)
        XCTAssertEqual(Set(result.keys), ["pin:a", "pin:c"])
        XCTAssertEqual(Set(result["pin:a"]!.keys), ["u1"])
        XCTAssertEqual(result["pin:c"]?["u3"]?.status, .here)
    }

    func testVisibleDropsTombstones() {
        let going = Intent(status: .going, updatedAt: 1)
        let v = IntentMerge.visible(["pin:a": ["u1": going, "u2": Intent(status: .cleared, updatedAt: 1)],
                                     "pin:b": ["u1": Intent(status: .cleared, updatedAt: 1)]])
        XCTAssertEqual(v, ["pin:a": ["u1": going]])
    }
}

final class EventFeedTests: XCTestCase {
    func testDedupeKeepsTheCloudCopy() {
        let cloud = FeedEntry(uid: "u", code: 1, at: 10, relayedBy: "r", ts: 11)
        let local = FeedEntry(uid: "u", code: 1, at: 10, relayedBy: "u", ts: 0)
        XCTAssertEqual(EventFeed.merge(cloud: [cloud.key: cloud], local: [local, local]), [cloud])
    }

    func testNewestFirstAndStableForEqualTimes() {
        let a = FeedEntry(uid: "b", code: 1, at: 10), b = FeedEntry(uid: "a", code: 2, at: 10), c = FeedEntry(uid: "c", code: 3, at: 20)
        XCTAssertEqual(EventFeed.merge(cloud: [a.key: a], local: [c, b]), [c, b, a])
        XCTAssertEqual(EventFeed.merge(cloud: [:], local: [a, b, c]), [c, b, a])
    }

    func testCap() {
        let entries = (1...250).map { FeedEntry(uid: "u", code: 1, at: Int64($0)) }
        let merged = EventFeed.merge(cloud: [:], local: entries)
        XCTAssertEqual(merged.count, 200)
        XCTAssertEqual(merged.first?.at, 250)
        XCTAssertEqual(merged.last?.at, 51)
        XCTAssertEqual(EventFeed.merge(cloud: [:], local: entries, cap: 3).map(\.at), [250, 249, 248])
        XCTAssertEqual(EventFeed.merge(cloud: [:], local: entries, cap: 0), [])
    }

    func testRender() {
        let entry = FeedEntry(uid: "u", code: 2, ref: "pin:a", at: 7)
        XCTAssertEqual(EventFeed.render(entry, catalogue: .starter, names: ["u": "Ava"]),
                       FeedItem(id: "u_7", uid: "u", code: 2, ref: "pin:a", at: 7, text: "Running late"))
        XCTAssertEqual(EventFeed.render(FeedEntry(uid: "u", code: 999, at: 7), catalogue: .starter, names: [:]).text, "Message #999")
    }
}

final class PremadeCatalogueTests: XCTestCase {
    func testStarterHasTwelveStableCodes() {
        XCTAssertEqual(PremadeCatalogue.starter.all.map(\.code), Array(1...12))
        XCTAssertEqual(PremadeCatalogue.starter.text(for: 1), "On my way")
        XCTAssertEqual(PremadeCatalogue.starter.text(for: 12), "Wait for me")
    }

    func testAllowedSubset() {
        XCTAssertEqual(PremadeCatalogue.starter.entries(allowed: nil).count, 12)
        XCTAssertEqual(PremadeCatalogue.starter.entries(allowed: [3, 1, 40]).map(\.code), [1, 3])
        XCTAssertEqual(PremadeCatalogue.starter.entries(allowed: []), [])
    }

    func testUnknownCodeText() {
        XCTAssertEqual(PremadeCatalogue.starter.text(for: 13), "Message #13")
        XCTAssertEqual(PremadeCatalogue.starter.text(for: 65535), "Message #65535")
    }

    func testCodesOutsideTheProtocolRangeAreDropped() {
        let c = PremadeCatalogue([.init(code: 0, text: "x"), .init(code: 65536, text: "y"), .init(code: 65535, text: "z"),
                                  .init(code: 65535, text: "dup")])
        XCTAssertEqual(c.all, [.init(code: 65535, text: "z")])
    }
}

final class StatusChangeTests: XCTestCase {
    let at = elevenAM

    func testOffOrNotReadySendsNothing() {
        let change = StatusChange(ref: "pin:a", status: .going, at: at)
        XCTAssertNil(change.meshEvent(chat: .off, meshReady: true))
        let badRef = StatusChange(ref: String(repeating: "x", count: 97), status: change.status, etaAt: change.etaAt, at: change.at)
        XCTAssertNil(badRef.meshEvent(chat: .quick, meshReady: true), "an invalid ref yields no mesh event")
        let hugeEta = StatusChange(ref: "pin:a", status: .going, etaAt: .max, at: at)
        XCTAssertEqual(hugeEta.meshEvent(chat: .quick, meshReady: true)?.etaMin, 1440, "an extreme eta clamps instead of overflowing")
        XCTAssertTrue(MessageSend(code: 1, ref: nil, at: at).isSendable)
        XCTAssertFalse(MessageSend(code: 1, ref: "bad\u{01}", at: at).isSendable)
        XCTAssertNil(change.meshEvent(chat: .quick, meshReady: false))
        XCTAssertEqual(change.meshEvent(chat: .quick, meshReady: true), MeshEventPlan(kind: .going, ref: "pin:a", etaMin: nil))
        XCTAssertEqual(change.meshEvent(chat: .full, meshReady: true), MeshEventPlan(kind: .going, ref: "pin:a", etaMin: nil))
    }

    func testGoingEtaIsRoundedUpAndClamped() {
        func eta(_ etaAt: Int64?, status: IntentStatus = .going) -> Int? {
            StatusChange(ref: "r", status: status, etaAt: etaAt, at: at).meshEvent(chat: .quick, meshReady: true)?.etaMin
        }
        XCTAssertEqual(eta(at + 1), 1)
        XCTAssertEqual(eta(at + minute), 1)
        XCTAssertEqual(eta(at + minute + 1), 2)
        XCTAssertEqual(eta(at + 1440 * minute), 1440)
        XCTAssertEqual(eta(at + 3000 * minute), 1440)
        XCTAssertNil(eta(at))
        XCTAssertNil(eta(at - minute))
        XCTAssertNil(eta(nil))
        XCTAssertNil(eta(at + 5 * minute, status: .maybe), "only GOING carries an eta")
    }

    func testClearedStatusIsAClearedEvent() {
        let removed = StatusChange(ref: "pin:a", status: nil, etaAt: at + minute, at: at)
        XCTAssertEqual(removed.meshEvent(chat: .quick, meshReady: true), MeshEventPlan(kind: .cleared, ref: "pin:a"))
        XCTAssertEqual(StatusChange(ref: "pin:a", status: .cleared, at: at).meshEvent(chat: .quick, meshReady: true)?.kind, .cleared)
        let write = removed.cloudWrite
        XCTAssertNil(write.status)
        XCTAssertNil(write.etaAt)
        XCTAssertEqual(write.at, at)
    }

    func testCloudWriteCarriesTheSameAt() {
        let write = StatusChange(ref: "pin:a", status: .going, etaAt: at + 9 * minute, at: at).cloudWrite
        XCTAssertEqual(write.status, .going)
        XCTAssertEqual(write.etaAt, at + 9 * minute)
        XCTAssertEqual(write.at, at)
    }

    func testMessageMinInterval() {
        XCTAssertTrue(MessageSend.allowed(lastSentMs: nil, nowMs: at))
        XCTAssertFalse(MessageSend.allowed(lastSentMs: at, nowMs: at + 29_999))
        XCTAssertTrue(MessageSend.allowed(lastSentMs: at, nowMs: at + 30_000))
    }

    func testMessageFeedEntry() {
        let entry = MessageSend(code: 3, ref: "poi:x", at: at).feedEntry(uid: "me")
        XCTAssertEqual(entry, FeedEntry(uid: "me", code: 3, ref: "poi:x", at: at, relayedBy: "me", ts: 0))
        XCTAssertEqual(entry.key, "me_\(at)")
    }
}

final class MeshUidTests: XCTestCase {
    func testAcceptsFirebaseSafeUids() {
        for uid in ["abc123", "friend-noah", "me", "Ab_9", String(repeating: "x", count: 64)] { XCTAssertTrue(MeshUid.isValid(uid), uid) }
    }

    func testRejectsPathBreakingAndOversizedUids() {
        for uid in ["", "a.b", "a$b", "a/b", "a#b", "[a]", "a]", "a\u{0}b", "a\u{7F}b", String(repeating: "x", count: 65)] {
            XCTAssertFalse(MeshUid.isValid(uid), uid.debugDescription)
        }
    }
}
