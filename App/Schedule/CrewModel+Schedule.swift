import Foundation
import FestyCore

/// One column of a schedule grid: a person, or the plans the whole crew shares.
struct ScheduleColumn: Identifiable, Equatable {
    static let crewId = "crew"
    let id: String
    let title: String
    let colorHex: String
    var isCrew: Bool { id == Self.crewId }
}

/// One entry placed on a column, with what to draw already worked out (the live set when it came from the lineup).
struct ScheduleBlock: Identifiable {
    let entry: TimelineEntry
    let plan: ResolvedPlan
    let columnId: String
    var id: String { entry.id }
}

extension CrewModel {
    /// Everyone who can appear on a schedule: me, the roster, and anyone who has plans.
    var schedulePeople: [String] {
        var ids = Set(members.map(\.id)); ids.formUnion(memberPlans.keys); ids.insert(myUid)
        return ids.sorted { (rank($0), displayName(of: $0), $0) < (rank($1), displayName(of: $1), $1) }
    }

    private func rank(_ uid: String) -> Int { uid == myUid ? 0 : 1 }

    /// "You" for me, else the profile name.
    func displayName(of uid: String) -> String { uid == myUid ? "You" : (profiles[uid]?.displayName ?? "…") }

    /// A distinct colour for every person on the schedule (see `CrewPalette`).
    var scheduleColors: [String: String] {
        CrewPalette.resolve(uids: schedulePeople, preferred: profiles.compactMapValues(\.avatarColor))
    }

    /// The crew's shared plans first (when there are any), then people.
    func scheduleColumns(people: [String], includeCrew: Bool) -> [ScheduleColumn] {
        let colors = scheduleColors
        var out: [ScheduleColumn] = []
        if includeCrew, !groupPlan.isEmpty { out.append(ScheduleColumn(id: ScheduleColumn.crewId, title: "Crew", colorHex: "#6B7280")) }
        for uid in people { out.append(ScheduleColumn(id: uid, title: displayName(of: uid), colorHex: colors[uid] ?? "#888888")) }
        return out
    }

    /// Every block on a column, soonest first.
    func scheduleBlocks(for column: ScheduleColumn) -> [ScheduleBlock] {
        let festival = festivals.active?.festival
        let entries = column.isCrew
            ? PlanTimeline.merge(crew: groupPlan, members: [:])
            : PlanTimeline.merge(crew: [:], members: [column.id: memberPlans[column.id] ?? [:]])
        return entries.map { ScheduleBlock(entry: $0, plan: ScheduleResolver.resolve($0.item, festival: festival), columnId: column.id) }
            .sorted { ($0.plan.start, $0.entry.id) < ($1.plan.start, $1.entry.id) }
    }

    /// The stage or place line under a block's title.
    func placeName(for block: ScheduleBlock) -> String? {
        if let set = block.plan.set { return festivals.active?.festival.stageName(for: set) }
        return block.entry.place.flatMap { place($0)?.title }
    }
}
