import Foundation

/// One festival day of the lineup. A day runs from `dayStartHour` local to the same hour the next morning, so a set
/// at 00:30 belongs to the evening before.
public struct LineupDay: Equatable, Sendable, Identifiable {
    public let start: Int64
    public let end: Int64
    public var id: Int64 { start }

    public init(start: Int64, end: Int64) { self.start = start; self.end = end }
    public func contains(_ ms: Int64) -> Bool { ms >= start && ms < end }

    /// The day (in the calendar's time zone) a moment belongs to, even when nothing is planned that day.
    public static func containing(_ ms: Int64, calendar cal: Calendar, dayStartHour: Int = 6) -> LineupDay {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        let shifted = cal.date(byAdding: .hour, value: -dayStartHour, to: date) ?? date
        let midnight = cal.startOfDay(for: shifted)
        let start = cal.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: midnight) ?? midnight
        let next = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return LineupDay(start: Int64(start.timeIntervalSince1970 * 1000), end: Int64(next.timeIntervalSince1970 * 1000))
    }
}

/// Side-by-side layout for overlapping blocks (Google Calendar style): each block gets a lane inside its cluster of
/// overlapping blocks, and `lanes` says how many lanes that cluster needs, so width = 1 / lanes.
public enum OverlapPacker {
    public struct Slot: Equatable, Sendable {
        public let lane: Int
        public let lanes: Int
        public init(lane: Int, lanes: Int) { self.lane = lane; self.lanes = lanes }
    }

    /// One slot per input, in input order. Intervals are half-open, so one that starts as another ends doesn't overlap it.
    /// A zero-length interval counts as 1 unit long so it still takes a lane.
    public static func pack(_ intervals: [(start: Int64, end: Int64)]) -> [Slot] {
        let order = intervals.indices.sorted {
            let a = intervals[$0], b = intervals[$1]
            return (a.start, b.end, $0) < (b.start, a.end, $1)
        }
        var lanes = [Int](repeating: 0, count: intervals.count)
        var counts = [Int](repeating: 1, count: intervals.count)
        var cluster: [Int] = []
        var laneEnds: [Int64] = []
        var clusterEnd = Int64.min

        func close() {
            for i in cluster { counts[i] = max(1, laneEnds.count) }
            cluster = []; laneEnds = []
        }
        for i in order {
            let start = intervals[i].start
            let end = max(intervals[i].end, start + 1)
            if start >= clusterEnd { close(); clusterEnd = Int64.min }
            if let lane = laneEnds.firstIndex(where: { $0 <= start }) { laneEnds[lane] = end; lanes[i] = lane }
            else { laneEnds.append(end); lanes[i] = laneEnds.count - 1 }
            cluster.append(i)
            clusterEnd = max(clusterEnd, end)
        }
        close()
        return intervals.indices.map { Slot(lane: lanes[$0], lanes: counts[$0]) }
    }
}

extension Festival {
    /// The festival's own calendar: its time zone, not the phone's.
    public var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: manifest.timeZone) ?? .current
        return c
    }

    public func set(id: String) -> FestivalSet? { manifest.sets.first { $0.id == id } }

    /// The set a schedule entry came from, if it came from this festival's lineup.
    public func set(forPlan item: PlanItem) -> FestivalSet? {
        guard let setId = item.setId, case .poi(let eventId, _)? = item.targetRef.flatMap(PlaceRef.init), eventId == id else { return nil }
        return set(id: setId)
    }

    /// A schedule entry for a set: the artist as the title, the set's times, the stage as the place, and the set id.
    public func planItem(for set: FestivalSet, createdBy: String, updatedAt: Int64 = 0) -> PlanItem {
        PlanItem(title: set.artist, startAt: set.startAt, endAt: set.endAt, targetRef: ref(set.poiId).string,
                 setId: set.id, createdBy: createdBy, updatedAt: updatedAt)
    }

    public func stageName(for set: FestivalSet) -> String {
        manifest.pois.first { $0.id == set.poiId }?.name ?? set.poiId
    }

    public var sortedSets: [FestivalSet] {
        manifest.sets.sorted { ($0.startAt, $0.endAt, $0.artist, $0.id) < ($1.startAt, $1.endAt, $1.artist, $1.id) }
    }

    /// Every day that has at least one set, earliest first.
    public func lineupDays(dayStartHour: Int = 6) -> [LineupDay] {
        var starts = Set<Int64>()
        for set in manifest.sets { starts.insert(dayStart(of: set.startAt, dayStartHour: dayStartHour).start) }
        return starts.sorted().map { start in
            let cal = calendar
            let next = cal.date(byAdding: .day, value: 1, to: Date(timeIntervalSince1970: Double(start) / 1000)) ?? .distantFuture
            return LineupDay(start: start, end: Int64(next.timeIntervalSince1970 * 1000))
        }
    }

    /// The festival day a moment belongs to (it may have no sets).
    public func dayStart(of ms: Int64, dayStartHour: Int = 6) -> LineupDay {
        LineupDay.containing(ms, calendar: calendar, dayStartHour: dayStartHour)
    }

    public func sets(on day: LineupDay) -> [FestivalSet] {
        sortedSets.filter { day.contains($0.startAt) }
    }

    public func sets(onStage poiId: String) -> [FestivalSet] { sortedSets.filter { $0.poiId == poiId } }

    /// Stages that have sets that day, in the order the bundle lists them (the `pois` dictionary has no order).
    public func stages(on day: LineupDay) -> [FestivalPOI] {
        let used = Set(sets(on: day).map(\.poiId))
        return manifest.pois.filter { used.contains($0.id) }
    }

    /// The hour-aligned time window worth drawing for a day: from the earliest set start to the latest set end.
    public func window(for day: LineupDay) -> (start: Int64, end: Int64) {
        let sets = self.sets(on: day)
        guard let first = sets.map(\.startAt).min(), let last = sets.map(\.endAt).max() else { return (day.start, day.end) }
        let hour: Int64 = 3_600_000
        let start = day.start + ((first - day.start) / hour) * hour
        let end = day.start + (((last - day.start) + hour - 1) / hour) * hour
        return (start, max(end, start + hour))
    }

    /// The set playing on a stage at a moment, if any.
    public func current(onStage poiId: String, at ms: Int64) -> FestivalSet? {
        sets(onStage: poiId).first { $0.startAt <= ms && ms < $0.endAt }
    }

    /// The next sets on a stage that haven't started yet.
    public func upcoming(onStage poiId: String, after ms: Int64, limit: Int = 3) -> [FestivalSet] {
        Array(sets(onStage: poiId).filter { $0.startAt > ms }.prefix(limit))
    }

    /// Sets whose artist or stage matches the query, best matches first. An empty query lists everything by start time.
    /// Every word must appear in the artist or the stage name; an artist match outranks a stage-only match.
    public func search(_ query: String, limit: Int = 60) -> [FestivalSet] {
        let words = Self.fold(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return Array(sortedSets.prefix(limit)) }
        var ranked: [(rank: Int, set: FestivalSet)] = []
        for set in sortedSets {
            let artist = Self.fold(set.artist), stage = Self.fold(stageName(for: set))
            guard words.allSatisfy({ artist.contains($0) || stage.contains($0) }) else { continue }
            let whole = words.joined(separator: " ")
            let artistWords = artist.split(separator: " ").map(String.init)
            let rank: Int
            if artist.hasPrefix(whole) { rank = 0 }
            else if words.allSatisfy({ w in artistWords.contains { $0.hasPrefix(w) } }) { rank = 1 }
            else if words.allSatisfy({ artist.contains($0) }) { rank = 2 }
            else { rank = 3 }
            ranked.append((rank, set))
        }
        return Array(ranked.sorted { ($0.rank, $0.set.startAt, $0.set.id) < ($1.rank, $1.set.startAt, $1.set.id) }.prefix(limit).map(\.set))
    }

    /// Other sets that overlap this one (any stage), by start time.
    public func overlapping(_ set: FestivalSet) -> [FestivalSet] {
        sortedSets.filter { $0.id != set.id && $0.startAt < set.endAt && set.startAt < $0.endAt }
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

extension TimelineEntry {
    /// The lineup set this entry was added from, if any.
    public var setId: String? { item.setId }
}

/// One set placed in the lineup grid: which stage lane it is in, and which row inside that lane when sets on one stage overlap.
public struct LineupBlock: Identifiable, Equatable, Sendable {
    public let set: FestivalSet
    /// Index into `LineupLayout.stages`.
    public let lane: Int
    /// 0-based row inside the lane (stages normally have none, so this is 0 and `LineupLayout.laneRows[lane]` is 1).
    public let row: Int
    public var id: String { self.set.id }
}

/// Where every set of one festival day goes in the stage-by-time grid. The view turns lanes and rows into the across axis
/// and time into the along axis, so flipping the grid is only a change of which axis is which.
public struct LineupLayout: Equatable, Sendable {
    public let day: LineupDay
    /// Stages that play that day, in bundle order.
    public let stages: [FestivalPOI]
    /// The hour-aligned span worth drawing.
    public let start: Int64
    public let end: Int64
    public let blocks: [LineupBlock]
    /// How many rows each lane needs (1 unless a stage has overlapping sets).
    public let laneRows: [Int]

    public init(festival: Festival, day: LineupDay) {
        let sets = festival.sets(on: day)
        let stages = festival.stages(on: day)
        let window = festival.window(for: day)
        var blocks: [LineupBlock] = []
        var rows = [Int](repeating: 1, count: stages.count)
        for (lane, stage) in stages.enumerated() {
            let here = sets.filter { $0.poiId == stage.id }
            let slots = OverlapPacker.pack(here.map { (start: $0.startAt, end: $0.endAt) })
            rows[lane] = max(1, slots.map(\.lanes).max() ?? 1)
            for (set, slot) in zip(here, slots) { blocks.append(LineupBlock(set: set, lane: lane, row: slot.lane)) }
        }
        self.day = day; self.stages = stages; self.start = window.start; self.end = window.end
        self.blocks = blocks; self.laneRows = rows
    }

    public var hours: Double { Double(end - start) / 3_600_000 }
    public var totalRows: Int { laneRows.reduce(0, +) }
    /// The first row of each lane, counting rows of the lanes above it.
    public var laneFirstRow: [Int] {
        var running = 0
        var firsts: [Int] = []
        for rows in laneRows { firsts.append(running); running += rows }
        return firsts
    }
}
