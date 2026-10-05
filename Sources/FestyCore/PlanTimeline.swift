import Foundation

/// One row of the crew timeline: either a shared crew plan or one person's own plan.
public struct TimelineEntry: Identifiable, Equatable, Sendable {
    public enum Owner: Equatable, Sendable { case crew, member(String) }

    public var id: String { owner == .crew ? "crew:\(itemId)" : "\(authorUid):\(itemId)" }
    public let itemId: String
    public let owner: Owner
    public let item: PlanItem

    public var authorUid: String {
        if case .member(let uid) = owner { uid } else { item.createdBy }
    }

    /// The place this plan points at, if any (a crew pin or a festival venue).
    public var place: PlaceRef? { item.targetRef.flatMap(PlaceRef.init) }

    /// The pin this plan points at, if any ("pin:<id>" -> "<id>").
    public var pinId: String? { place?.pinId }
}

public enum PlanTimeline {
    /// Merges the shared crew plan and everyone's own plans into one list, soonest first.
    public static func merge(crew: [String: PlanItem], members: [String: [String: PlanItem]]) -> [TimelineEntry] {
        var entries = crew.map { TimelineEntry(itemId: $0.key, owner: .crew, item: $0.value) }
        for (uid, plans) in members {
            entries += plans.map { TimelineEntry(itemId: $0.key, owner: .member(uid), item: $0.value) }
        }
        return entries.sorted { ($0.item.startAt, $0.item.title, $0.id) < ($1.item.startAt, $1.item.title, $1.id) }
    }

    /// One person's own plans that are happening now or start within the next `hours`, soonest first.
    /// A plan counts while it is under way, so a long one that began earlier still shows.
    public static func upcoming(plans: [String: PlanItem], owner uid: String, from nowMs: Int64, hours: Double = 24,
                                limit: Int? = nil) -> [TimelineEntry] {
        let horizon = nowMs + Int64(hours * 3_600_000)
        let entries = merge(crew: [:], members: [uid: plans]).filter {
            $0.item.startAt <= horizon && ($0.item.endAt ?? $0.item.startAt) >= nowMs
        }
        return limit.map { Array(entries.prefix($0)) } ?? entries
    }

    /// Splits a sorted timeline into calendar days.
    public static func byDay(_ entries: [TimelineEntry], calendar: Calendar = .current) -> [(day: Date, entries: [TimelineEntry])] {
        var days: [(day: Date, entries: [TimelineEntry])] = []
        for entry in entries {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(entry.item.startAt) / 1000))
            if let last = days.last, last.day == day { days[days.count - 1].entries.append(entry) }
            else { days.append((day, [entry])) }
        }
        return days
    }
}

/// A value that streams every change to its watchers; used for the schedule in the mock store.
final class Feed<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    private var watchers: [UUID: AsyncStream<Value>.Continuation] = [:]

    init(_ initial: Value) { value = initial }

    func stream() -> AsyncStream<Value> {
        AsyncStream { continuation in
            let id = UUID()
            let current = lock.withLock { () -> Value in watchers[id] = continuation; return value }
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.watchers[id] = nil } }
        }
    }

    func mutate(_ change: (inout Value) -> Void) {
        let (snapshot, targets) = lock.withLock { () -> (Value, [AsyncStream<Value>.Continuation]) in
            change(&value)
            return (value, Array(watchers.values))
        }
        targets.forEach { $0.yield(snapshot) }
    }
}
