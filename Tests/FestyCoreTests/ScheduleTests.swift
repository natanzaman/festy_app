import XCTest
@testable import FestyCore

final class CrewPaletteTests: XCTestCase {
    func testEveryoneGetsADistinctColourWhenThePaletteIsBigEnough() {
        let uids = (0..<11).map { "u\($0)" }
        let colours = CrewPalette.resolve(uids: uids, preferred: [:])
        XCTAssertEqual(Set(colours.values).count, 11)
    }

    func testAPreferredColourIsKeptWhenFree() {
        let colours = CrewPalette.resolve(uids: ["a", "b"], preferred: ["a": "#5b8def", "b": "#FF6B6B"])
        XCTAssertEqual(colours["a"], "#5B8DEF")          // upper-cased
        XCTAssertEqual(colours["b"], "#FF6B6B")
    }

    func testACollisionBumpsTheLaterUidToTheFirstFreeColour() {
        let colours = CrewPalette.resolve(uids: ["b", "a"], preferred: ["a": "#FF6B6B", "b": "#FF6B6B"])
        XCTAssertEqual(colours["a"], "#FF6B6B")          // "a" sorts first, so it keeps it
        XCTAssertEqual(colours["b"], "#4ECDC4")          // the first palette colour nobody has
    }

    func testTheAnswerDoesNotDependOnInputOrder() {
        let preferred = ["a": "#FF6B6B", "b": "#FF6B6B", "c": "#4ECDC4"]
        XCTAssertEqual(CrewPalette.resolve(uids: ["a", "b", "c"], preferred: preferred),
                       CrewPalette.resolve(uids: ["c", "b", "a", "b"], preferred: preferred))
    }

    func testMissingOrBadPreferencesFallBackAndAnOversizedCrewRepeatsColours() {
        let colours = CrewPalette.resolve(uids: ["a", "b"], preferred: ["a": "red", "b": ""])
        XCTAssertEqual(colours["a"], CrewPalette.colors[0])
        XCTAssertEqual(colours["b"], CrewPalette.colors[1])
        let many = CrewPalette.resolve(uids: (0..<30).map { "u\($0)" }, preferred: [:])
        XCTAssertEqual(many.count, 30)
        XCTAssertTrue(many.values.allSatisfy { CrewPalette.colors.contains($0) })
    }
}

final class ScheduleLayoutTests: XCTestCase {
    private let hour: Int64 = 3_600_000
    private func la(_ month: Int, _ day: Int, _ h: Int, _ m: Int = 0) -> Int64 {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return Int64(cal.date(from: DateComponents(year: 2027, month: month, day: day, hour: h, minute: m))!.timeIntervalSince1970 * 1000)
    }

    private func festival(_ sets: [FestivalSet]) throws -> Festival {
        let dir = try Scratch.make().appendingPathComponent("bundle")
        try FileManager.default.copyItem(at: RepoPaths.demo, to: dir)
        var m = try FestivalManifest.read(from: dir)
        m.sets = sets
        try JSONEncoder().encode(m).write(to: dir.appendingPathComponent("festival.json"))
        return try Festival.load(from: dir)
    }

    private var sets: [FestivalSet] {
        [FestivalSet(id: "a", artist: "A", poiId: "main-stage", startAt: la(8, 6, 20), endAt: la(8, 6, 21, 30)),
         FestivalSet(id: "b", artist: "B", poiId: "sutro", startAt: la(8, 7, 14), endAt: la(8, 7, 15))]
    }

    func testAPlanFromASetShowsTheLiveSetTimes() throws {
        let f = try festival(sets)
        var plan = f.planItem(for: f.set(id: "a")!, createdBy: "me")
        plan.startAt = 1; plan.endAt = 2; plan.title = "stale copy"       // the stored copy is out of date
        let r = ScheduleResolver.resolve(plan, festival: f)
        XCTAssertEqual(r.title, "A")
        XCTAssertEqual(r.start, la(8, 6, 20))
        XCTAssertEqual(r.end, la(8, 6, 21, 30))
        XCTAssertEqual(r.set?.id, "a")
        XCTAssertTrue(r.hasEnd)
    }

    func testAPlanWhoseSetIsGoneFallsBackToItsOwnCopy() throws {
        let f = try festival(sets)
        var plan = f.planItem(for: f.set(id: "a")!, createdBy: "me")
        plan.setId = "removed"
        let r = ScheduleResolver.resolve(plan, festival: f)
        XCTAssertNil(r.set)
        XCTAssertEqual(r.title, "A")                   // the title copied when it was added
        XCTAssertEqual(r.start, plan.startAt)
        XCTAssertNil(ScheduleResolver.resolve(plan, festival: nil).set)
    }

    func testAPlainPlanWithNoEndGetsADefaultLength() {
        let plan = PlanItem(title: "Dinner", startAt: 1_000_000, createdBy: "me")
        let r = ScheduleResolver.resolve(plan, festival: nil)
        XCTAssertEqual(r.end, 1_000_000 + 30 * 60_000)
        XCTAssertFalse(r.hasEnd)
        let backwards = ScheduleResolver.resolve(PlanItem(title: "x", startAt: 10, endAt: 5, createdBy: "me"), festival: nil)
        XCTAssertEqual(backwards.end, 10)              // an end before the start is treated as the start
    }

    func testBlocksInOneColumnShareTheWidthAndShortOnesStayApart() {
        let start = la(8, 6, 12)
        let slots = DayLayout.place([
            (start: start, end: start + 2 * hour),                            // 12:00 to 14:00
            (start: start + hour, end: start + 3 * hour),                     // 13:00 to 15:00, overlaps the first
            (start: start + 4 * hour, end: start + 4 * hour + 600_000),       // a 10 minute plan
            (start: start + 4 * hour + 20 * 60_000, end: start + 5 * hour),   // starts 20 minutes later
        ], windowStart: start)
        XCTAssertEqual(slots[0].lanes, 2); XCTAssertEqual(slots[1].lanes, 2)
        XCTAssertNotEqual(slots[0].lane, slots[1].lane)
        XCTAssertEqual(slots[0].top, 0); XCTAssertEqual(slots[0].length, 2)
        XCTAssertEqual(slots[2].length, 0.5, accuracy: 1e-9, "a 10 minute plan is drawn 30 minutes long")
        XCTAssertEqual(slots[2].lanes, 2, "judged on a 30 minute drawn length, the next plan would overlap it")
        XCTAssertEqual(slots[3].top, 4 + 1.0 / 3.0, accuracy: 1e-9)
    }

    func testDaysUnionTheLineupDaysAndEveryPlannedDay() throws {
        let f = try festival(sets)
        let extra = la(8, 8, 18)           // a plan on Aug 8, which has no lineup
        let days = ScheduleDays.days(starts: [extra, la(8, 6, 20)], festival: f, now: la(8, 1, 12), calendar: f.calendar)
        XCTAssertEqual(days.map(\.start), [la(8, 6, 6), la(8, 7, 6), la(8, 8, 6)])
        XCTAssertEqual(ScheduleDays.initial(days, now: la(8, 6, 21))?.start, la(8, 6, 6))      // now
        XCTAssertEqual(ScheduleDays.initial(days, now: la(8, 7, 3))?.start, la(8, 6, 6))       // 3 AM is still Friday's night
        XCTAssertEqual(ScheduleDays.initial(days, now: la(8, 1, 12))?.start, la(8, 6, 6))      // before the festival: the first day
        XCTAssertEqual(ScheduleDays.initial(days, now: la(9, 1, 12))?.start, la(8, 8, 6))      // after: the last
    }

    func testWithNoFestivalAndNoPlansTodayIsOffered() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let now: Int64 = 1_800_000_000_000
        let days = ScheduleDays.days(starts: [], festival: nil, now: now, calendar: cal)
        XCTAssertEqual(days.count, 1)
        XCTAssertTrue(days[0].contains(now))
        XCTAssertNil(ScheduleDays.initial([], now: now))
    }

    func testWindowFollowsTheLineupAndStretchesToFitPlans() throws {
        let f = try festival(sets)
        let day = f.dayStart(of: la(8, 6, 20))
        let base = ScheduleDays.window(for: day, blocks: [], festival: f)
        XCTAssertEqual(base.start, la(8, 6, 20)); XCTAssertEqual(base.end, la(8, 6, 22))
        let wide = ScheduleDays.window(for: day, blocks: [(start: la(8, 6, 17, 30), end: la(8, 6, 18)), (start: la(8, 7, 0, 30), end: la(8, 7, 2, 10))], festival: f)
        XCTAssertEqual(wide.start, la(8, 6, 17)); XCTAssertEqual(wide.end, la(8, 7, 3))
        // A day with no lineup (Aug 8) defaults to 10:00 to midnight.
        let empty = ScheduleDays.window(for: f.dayStart(of: la(8, 8, 12)), blocks: [], festival: f)
        XCTAssertEqual(empty.start, la(8, 8, 10)); XCTAssertEqual(empty.end, la(8, 9, 0))
        XCTAssertEqual(ScheduleDays.window(for: day, blocks: [], festival: nil).start, day.start + 4 * hour)
    }
}
