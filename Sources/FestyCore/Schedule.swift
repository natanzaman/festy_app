import Foundation

/// One distinct colour per person on the schedule screens.
public enum CrewPalette {
    /// The map's six colours first (so most people keep the colour their map dot has), then a few more for bigger crews.
    public static let colors = ["#FF6B6B", "#4ECDC4", "#FFD93D", "#5B8DEF", "#B084F5", "#FF9F45",
                                "#7ED957", "#F368E0", "#00A8E8", "#A47551", "#9CA3AF"]

    /// A colour for every uid. People are taken in uid order, so every phone computes the same answer; each keeps the colour on
    /// their profile when nobody before them has it, else gets the first palette colour still free. Beyond the palette, colours repeat.
    public static func resolve(uids: [String], preferred: [String: String]) -> [String: String] {
        var taken = Set<String>()
        var out: [String: String] = [:]
        for uid in Set(uids).sorted() {
            let wanted = preferred[uid]?.uppercased()
            if let wanted, wanted.hasPrefix("#"), wanted.count == 7, !taken.contains(wanted) {
                out[uid] = wanted
            } else if let free = colors.first(where: { !taken.contains($0) }) {
                out[uid] = free
            } else {
                out[uid] = colors[out.count % colors.count]
            }
            taken.insert(out[uid]!)
        }
        return out
    }
}

/// What a schedule entry shows: the live lineup set when the entry came from one, else the entry's own title and times.
public struct ResolvedPlan: Equatable, Sendable {
    public let title: String
    public let start: Int64
    /// `start` plus a default length when the plan has no end time, so it still has a height on the grid.
    public let end: Int64
    public let hasEnd: Bool
    public let set: FestivalSet?
}

public enum ScheduleResolver {
    public static func resolve(_ item: PlanItem, festival: Festival?, defaultMinutes: Int = 30) -> ResolvedPlan {
        if let festival, let set = festival.set(forPlan: item) {
            return ResolvedPlan(title: set.artist, start: set.startAt, end: set.endAt, hasEnd: true, set: set)
        }
        let end = item.endAt.map { max($0, item.startAt) } ?? item.startAt + Int64(defaultMinutes) * 60_000
        return ResolvedPlan(title: item.title, start: item.startAt, end: end, hasEnd: item.endAt != nil, set: nil)
    }
}

/// Side-by-side placement of one column's blocks on a day grid, in hours from the top of the window.
public struct DayBlockSlot: Equatable, Sendable {
    public let lane: Int
    public let lanes: Int
    public let top: Double
    public let length: Double
}

public enum DayLayout {
    /// `minMinutes` is the shortest a block is drawn; overlap is judged on that drawn length, so a 10-minute plan and the plan
    /// right after it don't end up on top of each other.
    public static func place(_ blocks: [(start: Int64, end: Int64)], windowStart: Int64, minMinutes: Int = 30) -> [DayBlockSlot] {
        let minMs = Int64(minMinutes) * 60_000
        let drawn = blocks.map { (start: $0.start, end: max($0.end, $0.start + minMs)) }
        let slots = OverlapPacker.pack(drawn)
        return zip(drawn, slots).map { block, slot in
            DayBlockSlot(lane: slot.lane, lanes: slot.lanes,
                         top: Double(block.start - windowStart) / 3_600_000, length: Double(block.end - block.start) / 3_600_000)
        }
    }
}

public enum ScheduleDays {
    /// The days worth offering: every festival lineup day, every day that has something planned, and today when there is nothing else.
    public static func days(starts: [Int64], festival: Festival?, now: Int64, calendar: Calendar, dayStartHour: Int = 6) -> [LineupDay] {
        var byStart: [Int64: LineupDay] = [:]
        for day in festival?.lineupDays(dayStartHour: dayStartHour) ?? [] { byStart[day.start] = day }
        for ms in starts {
            let day = LineupDay.containing(ms, calendar: calendar, dayStartHour: dayStartHour)
            byStart[day.start] = day
        }
        if byStart.isEmpty {
            let day = LineupDay.containing(now, calendar: calendar, dayStartHour: dayStartHour)
            byStart[day.start] = day
        }
        return byStart.values.sorted { $0.start < $1.start }
    }

    /// The day to open on: the one happening now, else the next one, else the last.
    public static func initial(_ days: [LineupDay], now: Int64) -> LineupDay? {
        days.first { $0.contains(now) } ?? days.first { $0.start > now } ?? days.last
    }

    /// The hour-aligned span to draw for a day: the festival's lineup span for that day (or 10:00 to midnight when there is no
    /// lineup), widened to fit every block.
    public static func window(for day: LineupDay, blocks: [(start: Int64, end: Int64)], festival: Festival?) -> (start: Int64, end: Int64) {
        let hour: Int64 = 3_600_000
        var start = day.start + 4 * hour, end = day.start + 18 * hour
        if let festival, !festival.sets(on: day).isEmpty { (start, end) = festival.window(for: day) }
        if let first = blocks.map(\.start).min() { start = min(start, day.start + ((first - day.start) / hour) * hour) }
        if let last = blocks.map(\.end).max() { end = max(end, day.start + (((last - day.start) + hour - 1) / hour) * hour) }
        return (start, max(end, start + hour))
    }
}
