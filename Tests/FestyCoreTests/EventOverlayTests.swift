import XCTest
@testable import FestyCore

final class EventOverlayTests: XCTestCase {
    let now: Int64 = 1_700_000_000_000
    let hour: Int64 = 3600_000

    func testStatusNewestWinsAndEqualTimeGoesToRank() {
        var overlay = EventOverlay()
        XCTAssertTrue(overlay.applyStatus(uid: "zoe", ref: "pin:a", RelayedIntent(status: .going, at: now, etaAt: now + 12 * 60_000)))
        XCTAssertFalse(overlay.applyStatus(uid: "zoe", ref: "pin:a", RelayedIntent(status: .here, at: now - 1)))   // older: dropped
        XCTAssertEqual(overlay.statuses["pin:a"]?["zoe"]?.status, .going)
        XCTAssertTrue(overlay.applyStatus(uid: "zoe", ref: "pin:a", RelayedIntent(status: .here, at: now)))        // same at, higher rank
        XCTAssertFalse(overlay.applyStatus(uid: "zoe", ref: "pin:a", RelayedIntent(status: .maybe, at: now)))      // same at, lower rank
        XCTAssertTrue(overlay.applyStatus(uid: "zoe", ref: "pin:a", RelayedIntent(status: .cleared, at: now + 1)))
        XCTAssertEqual(overlay.statuses["pin:a"]?["zoe"]?.status, .cleared)
        // Another uid on the same ref is its own key.
        XCTAssertTrue(overlay.applyStatus(uid: "ava", ref: "pin:a", RelayedIntent(status: .maybe, at: now - hour)))
        XCTAssertEqual(overlay.statuses["pin:a"]?.count, 2)
    }

    func testPauseAndResume() {
        var overlay = EventOverlay()
        XCTAssertFalse(overlay.applyResume(uid: "noah", at: now))                   // nothing to lift
        XCTAssertTrue(overlay.applyPause(uid: "noah", at: now))
        XCTAssertFalse(overlay.applyPause(uid: "noah", at: now - 1))                // an older pause changes nothing
        XCTAssertFalse(overlay.applyResume(uid: "noah", at: now - 1))               // a resume from before the pause
        XCTAssertEqual(overlay.paused["noah"], now)
        XCTAssertTrue(overlay.applyResume(uid: "noah", at: now))
        XCTAssertNil(overlay.paused["noah"])
    }

    func testPausedUidsYieldToANewerUnpausedCloudEntry() {
        var overlay = EventOverlay()
        overlay.applyPause(uid: "noah", at: now)
        overlay.applyPause(uid: "ava", at: now)
        overlay.applyPause(uid: "milo", at: now)
        let cloud: [String: LiveLocation] = [
            "ava": LiveLocation(lat: 1, lng: 2, fixTs: now + 60_000, online: true, lastSeen: now + 60_000),   // back online after the pause
            "milo": LiveLocation(lat: 1, lng: 2, fixTs: now - 60_000, online: false, lastSeen: now - 60_000),  // older than the pause
        ]
        XCTAssertEqual(overlay.pausedUids(cloud: cloud), ["noah", "milo"])
        // A cloud entry that is itself paused never un-pauses anyone.
        let paused = ["ava": LiveLocation(sharing: .paused, online: true, lastSeen: now + 60_000)]
        XCTAssertTrue(overlay.pausedUids(cloud: paused).contains("ava"))
    }

    func testHidePausedReplacesTheFixWithAPausedEntry() {
        let merged = ["milo": LiveLocation(lat: 1, lng: 2, fixTs: now - 60_000, online: false, lastSeen: now - 30_000, source: .mesh),
                      "ava": LiveLocation(lat: 1, lng: 2, fixTs: now, online: true, lastSeen: now)]
        let out = EventOverlay.hidePaused(merged, uids: ["milo", "zoe"])
        XCTAssertNil(out["milo"]?.coordinate)
        XCTAssertEqual(out["milo"]?.sharing, .paused)
        XCTAssertEqual(out["milo"]?.lastSeen, now - 30_000)
        XCTAssertEqual(out["milo"]?.source, .cloud)
        XCTAssertEqual(out["ava"], merged["ava"])
        XCTAssertNil(out["zoe"])                                                     // nothing to hide
    }

    func testFeedDedupesSortsAndCaps() {
        var overlay = EventOverlay()
        XCTAssertTrue(overlay.applyFeed(FeedEntry(uid: "milo", code: 1, at: now)))
        XCTAssertFalse(overlay.applyFeed(FeedEntry(uid: "milo", code: 2, at: now)))   // same key: a relayed copy
        XCTAssertTrue(overlay.applyFeed(FeedEntry(uid: "ava", code: 3, at: now + 1)))
        XCTAssertEqual(overlay.feed.map(\.uid), ["ava", "milo"])
        for i in 0..<(EventOverlay.feedCap + 10) {
            overlay.applyFeed(FeedEntry(uid: "zoe", code: 1, at: now - Int64(i) - 1))
        }
        XCTAssertEqual(overlay.feed.count, EventOverlay.feedCap)
        XCTAssertEqual(overlay.feed.first?.uid, "ava")                               // the newest survive the cap
        XCTAssertEqual(overlay.feed.last?.at, now - Int64(EventOverlay.feedCap - 2))
    }

    func testPruneDropsADayOldEntries() {
        var overlay = EventOverlay()
        overlay.applyStatus(uid: "zoe", ref: "pin:old", RelayedIntent(status: .going, at: now - 25 * hour))
        overlay.applyStatus(uid: "zoe", ref: "pin:new", RelayedIntent(status: .going, at: now - hour))
        overlay.applyPause(uid: "noah", at: now - 25 * hour)
        overlay.applyPause(uid: "kai", at: now - hour)
        overlay.applyFeed(FeedEntry(uid: "milo", code: 1, at: now - 25 * hour))
        overlay.applyFeed(FeedEntry(uid: "milo", code: 1, at: now - hour))
        overlay.prune(nowMs: now)
        XCTAssertNil(overlay.statuses["pin:old"])
        XCTAssertNotNil(overlay.statuses["pin:new"]?["zoe"])
        XCTAssertEqual(Array(overlay.paused.keys), ["kai"])
        XCTAssertEqual(overlay.feed.map(\.at), [now - hour])
    }
}
