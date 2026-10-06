import XCTest
@testable import FestyCore

final class OverlapPackerTests: XCTestCase {
    private func pack(_ pairs: [(Int64, Int64)]) -> [OverlapPacker.Slot] {
        OverlapPacker.pack(pairs.map { (start: $0.0, end: $0.1) })
    }

    func testBlocksThatDontOverlapTakeTheFullWidth() {
        XCTAssertEqual(pack([(0, 10), (20, 30)]), [.init(lane: 0, lanes: 1), .init(lane: 0, lanes: 1)])
    }

    func testBlocksThatTouchDontOverlap() {
        XCTAssertEqual(pack([(0, 10), (10, 20)]), [.init(lane: 0, lanes: 1), .init(lane: 0, lanes: 1)])
    }

    func testTwoAtTheSameTimeShareTheWidth() {
        XCTAssertEqual(pack([(0, 10), (0, 10)]), [.init(lane: 0, lanes: 2), .init(lane: 1, lanes: 2)])
    }

    func testAChainReusesALaneOnceItIsFree() {
        // A and B overlap, B and C overlap, A and C don't: C goes back into A's lane, and all three belong to one cluster of 2.
        XCTAssertEqual(pack([(0, 10), (5, 15), (12, 20)]),
                       [.init(lane: 0, lanes: 2), .init(lane: 1, lanes: 2), .init(lane: 0, lanes: 2)])
    }

    func testThreeAtOnceAndAnIndependentClusterAfterwards() {
        let slots = pack([(0, 10), (0, 10), (5, 8), (100, 110)])
        XCTAssertEqual(slots.map(\.lanes), [3, 3, 3, 1])
        XCTAssertEqual(Set(slots.prefix(3).map(\.lane)), [0, 1, 2])
    }

    func testResultFollowsInputOrderAndZeroLengthBlocksStillTakeALane() {
        let slots = pack([(50, 60), (0, 0), (0, 0)])
        XCTAssertEqual(slots[0], .init(lane: 0, lanes: 1))
        XCTAssertEqual(slots[1].lanes, 2)
        XCTAssertNotEqual(slots[1].lane, slots[2].lane)
        XCTAssertTrue(pack([]).isEmpty)
    }
}

final class LineupTests: XCTestCase {
    private let hour: Int64 = 3_600_000

    /// Los Angeles wall-clock time as milliseconds, so the tests don't depend on this machine's zone.
    private func la(_ month: Int, _ day: Int, _ h: Int, _ m: Int = 0) -> Int64 {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let date = cal.date(from: DateComponents(year: 2027, month: month, day: day, hour: h, minute: m))!
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    private func set(_ id: String, _ artist: String, _ stage: String, _ start: Int64, _ end: Int64) -> FestivalSet {
        FestivalSet(id: id, artist: artist, poiId: stage, startAt: start, endAt: end)
    }

    /// The demo bundle with its sets replaced by the test's own.
    private func festival(_ sets: [FestivalSet]) throws -> Festival {
        let dir = try Scratch.make().appendingPathComponent("bundle")
        try FileManager.default.copyItem(at: RepoPaths.demo, to: dir)
        var m = try FestivalManifest.read(from: dir)
        m.sets = sets
        try JSONEncoder().encode(m).write(to: dir.appendingPathComponent("festival.json"))
        return try Festival.load(from: dir)
    }

    private var sample: [FestivalSet] {
        [set("a", "Beyoncé", "main-stage", la(8, 6, 20), la(8, 6, 21, 30)),
         set("b", "Bonobo", "sutro", la(8, 6, 20, 30), la(8, 6, 22)),
         set("c", "Late Night Cat", "twin-peaks", la(8, 7, 0, 30), la(8, 7, 2)),      // after midnight: still Friday's night
         set("d", "Cat Power", "main-stage", la(8, 7, 14), la(8, 7, 15)),
         set("e", "Pablo", "sutro", la(8, 7, 14, 30), la(8, 7, 15, 45))]
    }

    func testFestivalDaysRunFromSixInTheMorning() throws {
        let f = try festival(sample)
        let days = f.lineupDays()
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(days[0].start, la(8, 6, 6))
        XCTAssertEqual(days[0].end, la(8, 7, 6))
        XCTAssertEqual(f.sets(on: days[0]).map(\.id), ["a", "b", "c"])
        XCTAssertEqual(f.sets(on: days[1]).map(\.id), ["d", "e"])
        XCTAssertEqual(f.dayStart(of: la(8, 7, 3)), days[0])
        XCTAssertEqual(f.dayStart(of: la(8, 7, 9)), days[1])
    }

    func testWindowIsHourAlignedAndStagesFollowTheBundleOrder() throws {
        let f = try festival(sample)
        let days = f.lineupDays()
        let w = f.window(for: days[0])
        XCTAssertEqual(w.start, la(8, 6, 20))
        XCTAssertEqual(w.end, la(8, 7, 2))
        let w2 = f.window(for: days[1])
        XCTAssertEqual(w2.start, la(8, 7, 14))
        XCTAssertEqual(w2.end, la(8, 7, 16))
        // The bundle lists main-stage, sutro, twin-peaks; twin-peaks only plays on day one.
        XCTAssertEqual(f.stages(on: days[0]).map(\.id), ["main-stage", "sutro", "twin-peaks"])
        XCTAssertEqual(f.stages(on: days[1]).map(\.id), ["main-stage", "sutro"])
    }

    func testEmptyLineup() throws {
        let f = try festival([])
        XCTAssertTrue(f.lineupDays().isEmpty)
        XCTAssertTrue(f.search("anything").isEmpty)
        XCTAssertTrue(f.search("").isEmpty)
    }

    func testSearchByArtistStageAndAccents() throws {
        let f = try festival(sample)
        XCTAssertEqual(f.search("beyonce").map(\.id), ["a"])                      // no accent typed
        XCTAssertEqual(f.search("BEY").map(\.id), ["a"])
        XCTAssertEqual(f.search("sutro").map(\.id), ["b", "e"])                   // a stage lists its sets
        XCTAssertEqual(f.search("lands end").map(\.id), ["a", "d"])
        XCTAssertEqual(f.search("cat").map(\.id), ["d", "c"])                     // prefix "Cat Power" before word "Late Night Cat"
        XCTAssertEqual(f.search("cat sutro").map(\.id), [])                       // every word must match somewhere
        XCTAssertEqual(f.search("pablo sutro").map(\.id), ["e"])
        XCTAssertEqual(f.search("zzz").count, 0)
        XCTAssertEqual(f.search("").map(\.id), ["a", "b", "c", "d", "e"])         // empty query: everything, by start time
        XCTAssertEqual(f.search("", limit: 2).count, 2)
    }

    func testCurrentUpcomingAndOverlapping() throws {
        let f = try festival(sample)
        XCTAssertEqual(f.current(onStage: "main-stage", at: la(8, 6, 21))?.id, "a")
        XCTAssertNil(f.current(onStage: "main-stage", at: la(8, 6, 21, 30)))       // the end is exclusive
        XCTAssertEqual(f.upcoming(onStage: "main-stage", after: la(8, 6, 21)).map(\.id), ["d"])
        XCTAssertEqual(f.upcoming(onStage: "sutro", after: 0, limit: 1).map(\.id), ["b"])
        XCTAssertEqual(f.overlapping(f.set(id: "a")!).map(\.id), ["b"])
        XCTAssertEqual(f.overlapping(f.set(id: "c")!).map(\.id), [])
    }

    func testSetsAndPlansLinkBothWays() throws {
        let f = try festival(sample)
        let a = f.set(id: "a")!
        let plan = f.planItem(for: a, createdBy: "me")
        XCTAssertEqual(plan.title, "Beyoncé")
        XCTAssertEqual(plan.targetRef, "poi:demo-fest:main-stage")
        XCTAssertEqual(plan.setId, "a")
        XCTAssertEqual(plan.startAt, a.startAt)
        XCTAssertEqual(f.set(forPlan: plan), a)
        XCTAssertEqual(f.stageName(for: a), "Lands End")

        // A set id from another festival, or a plan with no set, doesn't resolve.
        var other = plan
        other.targetRef = "poi:other-fest:main-stage"
        XCTAssertNil(f.set(forPlan: other))
        other = plan; other.setId = nil
        XCTAssertNil(f.set(forPlan: other))
        other = plan; other.setId = "gone"
        XCTAssertNil(f.set(forPlan: other))
        XCTAssertEqual(TimelineEntry(itemId: "x", owner: .crew, item: plan).setId, "a")
    }

    func testSetsDecodeWithOrWithoutTheCardExtras() throws {
        let old = Data(#"{"id":"s","artist":"A","poiId":"p","startAt":1,"endAt":2}"#.utf8)
        let s = try JSONDecoder().decode(FestivalSet.self, from: old)
        XCTAssertNil(s.genre); XCTAssertNil(s.blurb); XCTAssertNil(s.image)
        let full = FestivalSet(id: "s", artist: "A", poiId: "p", startAt: 1, endAt: 2, genre: "Folk", blurb: "Hi", image: "artists/s.jpg")
        XCTAssertEqual(try JSONDecoder().decode(FestivalSet.self, from: JSONEncoder().encode(full)), full)
    }
}

final class SetValidationTests: XCTestCase {
    private func issues(_ edit: (inout FestivalManifest) -> Void) throws -> [FestivalIssue] {
        let dir = try Scratch.make().appendingPathComponent("bundle")
        try FileManager.default.copyItem(at: RepoPaths.demo, to: dir)
        var m = try FestivalManifest.read(from: dir)
        edit(&m)
        try JSONEncoder().encode(m).write(to: dir.appendingPathComponent("festival.json"))
        return FestivalValidator.validate(directory: dir)
    }

    private func good(_ id: String = "s1") -> FestivalSet {
        FestivalSet(id: id, artist: "Artist", poiId: "main-stage", startAt: 1_817_600_000_000, endAt: 1_817_603_600_000)
    }

    private func has(_ list: [FestivalIssue], _ severity: FestivalIssue.Severity, _ path: String) -> Bool {
        list.contains { $0.severity == severity && $0.path == path }
    }

    func testAGoodSetIsClean() throws {
        XCTAssertTrue(try issues { $0.sets = [good()] }.filter { $0.severity == .error || $0.path.hasPrefix("sets") }.isEmpty)
    }

    func testSetErrors() throws {
        XCTAssertTrue(has(try issues { $0.sets = [good("s1"), good("s1")] }, .error, "sets[1].id"))
        XCTAssertTrue(has(try issues { var s = good(); s.endAt = s.startAt; $0.sets = [s] }, .error, "sets[0].endAt"))
        XCTAssertTrue(has(try issues { var s = good(); s.endAt = s.startAt - 1; $0.sets = [s] }, .error, "sets[0].endAt"))
        XCTAssertTrue(has(try issues { var s = good(); s.artist = "   "; $0.sets = [s] }, .error, "sets[0].artist"))
        XCTAssertTrue(has(try issues { var s = good(); s.artist = String(repeating: "a", count: 81); $0.sets = [s] }, .error, "sets[0].artist"))
        XCTAssertTrue(has(try issues { var s = good(); s.genre = String(repeating: "g", count: 41); $0.sets = [s] }, .error, "sets[0].genre"))
        XCTAssertTrue(has(try issues { var s = good(); s.blurb = String(repeating: "b", count: 281); $0.sets = [s] }, .error, "sets[0].blurb"))
        XCTAssertTrue(has(try issues { var s = good(); s.image = "artists/missing.jpg"; $0.sets = [s] }, .error, "sets[0].image"))
        XCTAssertTrue(has(try issues { var s = good(); s.image = "../escape.jpg"; $0.sets = [s] }, .error, "sets[0].image"))
        XCTAssertTrue(has(try issues { var s = good(); s.poiId = "ghost"; $0.sets = [s] }, .error, "sets[0].poiId"))
    }

    func testSetWarnings() throws {
        let outside = try issues { var s = good(); s.startAt = $0.startsAt - 10_000; $0.sets = [s] }
        XCTAssertTrue(has(outside, .warning, "sets[0].startAt"))
        XCTAssertFalse(outside.contains { $0.severity == .error })
        let notAStage = try issues { var s = good(); s.poiId = "water-4"; $0.sets = [s] }
        XCTAssertTrue(has(notAStage, .warning, "sets[0].poiId"))
        XCTAssertFalse(notAStage.contains { $0.severity == .error })
    }
}

final class LineupLayoutTests: XCTestCase {
    private func la(_ day: Int, _ h: Int, _ m: Int = 0) -> Int64 {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return Int64(cal.date(from: DateComponents(year: 2027, month: 8, day: day, hour: h, minute: m))!.timeIntervalSince1970 * 1000)
    }

    private func festival(_ sets: [FestivalSet]) throws -> Festival {
        let dir = try Scratch.make().appendingPathComponent("bundle")
        try FileManager.default.copyItem(at: RepoPaths.demo, to: dir)
        var m = try FestivalManifest.read(from: dir)
        m.sets = sets
        try JSONEncoder().encode(m).write(to: dir.appendingPathComponent("festival.json"))
        return try Festival.load(from: dir)
    }

    func testLanesFollowBundleOrderAndOverlapsOnOneStageGetRows() throws {
        let f = try festival([
            FestivalSet(id: "t1", artist: "T1", poiId: "twin-peaks", startAt: la(6, 14), endAt: la(6, 15)),
            FestivalSet(id: "m1", artist: "M1", poiId: "main-stage", startAt: la(6, 14), endAt: la(6, 15)),
            FestivalSet(id: "m2", artist: "M2", poiId: "main-stage", startAt: la(6, 14, 30), endAt: la(6, 15, 30)),   // overlaps m1 on one stage
            FestivalSet(id: "m3", artist: "M3", poiId: "main-stage", startAt: la(6, 16), endAt: la(6, 17)),
        ])
        let day = try XCTUnwrap(f.lineupDays().first)
        let layout = LineupLayout(festival: f, day: day)
        XCTAssertEqual(layout.stages.map(\.id), ["main-stage", "twin-peaks"])
        XCTAssertEqual(layout.laneRows, [2, 1])
        XCTAssertEqual(layout.totalRows, 3)
        XCTAssertEqual(layout.laneFirstRow, [0, 2])
        let byId = Dictionary(uniqueKeysWithValues: layout.blocks.map { ($0.set.id, $0) })
        XCTAssertEqual(byId["m1"]?.row, 0); XCTAssertEqual(byId["m2"]?.row, 1); XCTAssertEqual(byId["m3"]?.row, 0)
        XCTAssertEqual(byId["t1"]?.lane, 1)
        XCTAssertEqual(layout.start, la(6, 14))
        XCTAssertEqual(layout.end, la(6, 17))
        XCTAssertEqual(layout.hours, 3)
    }

    func testDemoLineupLaysOutEveryDay() throws {
        let f = try Festival.load(from: RepoPaths.demo)
        let days = f.lineupDays()
        XCTAssertEqual(days.count, 3)
        for day in days {
            let layout = LineupLayout(festival: f, day: day)
            XCTAssertEqual(layout.blocks.count, f.sets(on: day).count)
            XCTAssertGreaterThan(layout.hours, 6)
            XCTAssertEqual(layout.laneRows.max(), 1, "the demo has no overlaps inside one stage")
        }
        XCTAssertEqual(f.manifest.sets.count, days.map { f.sets(on: $0).count }.reduce(0, +))
    }
}
