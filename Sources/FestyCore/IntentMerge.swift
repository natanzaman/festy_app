import Foundation

/// Merges the cloud intents with statuses heard over the mesh ("Merge rules: Intents" in docs/mesh-integration-plan.md).
/// Every candidate originates on the owner's phone, so their `at` values share one clock.
public enum IntentMerge {
    /// One status claim for a (ref, uid), whatever its source.
    public struct Candidate: Equatable, Sendable {
        public var status: IntentStatus
        public var at: Int64
        public var etaAt: Int64?

        public init(status: IntentStatus, at: Int64, etaAt: Int64? = nil) {
            self.status = status; self.at = at; self.etaAt = etaAt
        }

        /// Newer `at` wins; on a tie the higher status rank. Equal on both returns false.
        public func beats(_ other: Candidate) -> Bool {
            if at != other.at { return at > other.at }
            return Self.rank(status) > Self.rank(other.status)
        }

        static func rank(_ status: IntentStatus) -> Int {
            MeshEventKind(status: status).flatMap { MeshEventKind.rank[$0] } ?? 0
        }
    }

    /// A mesh-heard status further ahead than this is a skewed clock, not a real event.
    public static let futureToleranceMs: Int64 = 10 * 60_000

    /// Result keyed ref → uid, with no `cleared` entries and no empty refs.
    public static func merge(cloud: [String: [String: Intent]], relayed: [String: [String: RelayedIntent]],
                             overlay: [String: [String: RelayedIntent]], nowMs: Int64) -> [String: [String: Intent]] {
        var out: [String: [String: Intent]] = [:]
        let refs = Set(cloud.keys).union(relayed.keys).union(overlay.keys)
        for ref in refs {
            let uids = Set(cloud[ref, default: [:]].keys).union(relayed[ref, default: [:]].keys).union(overlay[ref, default: [:]].keys)
            for uid in uids {
                if let intent = winner(cloud: cloud[ref]?[uid], relayed: relayed[ref]?[uid], overlay: overlay[ref]?[uid], nowMs: nowMs) {
                    out[ref, default: [:]][uid] = intent
                }
            }
        }
        return out
    }

    /// The visible intent for one (ref, uid), or nil when nothing applies or the winner is a `cleared` tombstone.
    public static func winner(cloud: Intent?, relayed: RelayedIntent?, overlay: RelayedIntent?, nowMs: Int64) -> Intent? {
        let a = cloud.map { Candidate(status: $0.status, at: $0.eventTime, etaAt: $0.etaAt) }
        // Each mesh candidate is checked against the clock first, so a skewed one can't hide a valid one.
        let bs = [relayed, overlay].compactMap { $0 }
            .filter { $0.at <= nowMs + futureToleranceMs }
            .map { Candidate(status: $0.status, at: $0.at, etaAt: $0.etaAt) }
        // Equal on time and rank keeps the relayed (cloud-confirmed) record, the first in the list.
        let b = bs.reduce(nil as Candidate?) { best, c in best.map { c.beats($0) ? c : $0 } ?? c }

        // B must beat A outright: a full tie keeps the cloud entry.
        let result: Intent?
        if let b, a.map({ b.beats($0) }) ?? true { result = intent(from: b) } else { result = cloud }
        return result?.status == .cleared ? nil : result
    }

    /// Drops tombstones (and refs left empty) from intents shown without a mesh merge.
    public static func visible(_ intents: [String: [String: Intent]]) -> [String: [String: Intent]] {
        intents.compactMapValues { uids in
            let kept = uids.filter { $0.value.status != .cleared }
            return kept.isEmpty ? nil : kept
        }
    }

    private static func intent(from c: Candidate) -> Intent {
        Intent(status: c.status, etaAt: c.etaAt, updatedAt: c.at, at: c.at)
    }
}
