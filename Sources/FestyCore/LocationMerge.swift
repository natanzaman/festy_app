import Foundation

/// Combines a friend's cloud entry, a relayed node fix and a locally heard mesh fix into the one `LiveLocation` the map
/// shows. Pure; `CrewModel` runs it on every snapshot change.
public enum LocationMerge {
    /// A mesh or relayed fix this far ahead of the phone's clock is a broken node clock, not news.
    public static let futureToleranceMs: Int64 = 120_000
    /// Older than this and a mesh or relayed fix is history, even with no cloud entry at all.
    public static let maxAgeMs: Int64 = 24 * 3600_000

    /// - Parameters:
    ///   - cloud: `live/$gid`, keyed by uid.
    ///   - relayed: `relayed/$gid`, keyed by uid.
    ///   - mesh: fixes heard by this phone's node, already attributed through the roster and keyed by uid.
    ///   - myUid: my own entry is passed through from the cloud untouched: I publish it, nobody relays me to me.
    public static func merge(cloud: [String: LiveLocation], relayed: [String: RelayedFix], mesh: [String: MeshFix],
                             myUid: String, nowMs: Int64) -> [String: LiveLocation] {
        var result: [String: LiveLocation] = [:]
        let uids = Set(cloud.keys).union(relayed.keys).union(mesh.keys)
        for uid in uids {
            if uid == myUid {
                if let mine = cloud[uid] { result[uid] = mine }
                continue
            }
            if let merged = mergeOne(cloud: cloud[uid], relayed: relayed[uid], mesh: mesh[uid], nowMs: nowMs) {
                result[uid] = merged
            }
        }
        return result
    }

    private enum Candidate {
        case cloud(LiveLocation, Int64), mesh(MeshFix, Int64), relayed(RelayedFix, Int64)

        var time: Int64 {
            switch self {
            case .cloud(_, let t), .mesh(_, let t), .relayed(_, let t): t
            }
        }
        /// Ties go to the cloud (their own phone), then what this phone heard itself, then a relay.
        var rank: Int {
            switch self {
            case .cloud: 2
            case .mesh: 1
            case .relayed: 0
            }
        }
    }

    static func mergeOne(cloud: LiveLocation?, relayed: RelayedFix?, mesh: MeshFix?, nowMs: Int64) -> LiveLocation? {
        // Paused means "don't show me": the node still beacons, so a mesh or relayed fix must not leak the position.
        if let cloud, cloud.sharing == .paused {
            var c = cloud; c.source = .cloud
            return c
        }
        var candidates: [Candidate] = []
        if let cloud, cloud.coordinate != nil {
            candidates.append(.cloud(cloud, cloud.fixTs ?? cloud.ts ?? 0))
        }
        let window = (nowMs - maxAgeMs)...(nowMs + futureToleranceMs)
        if let mesh {
            let t = mesh.resolvedTimeMs(nowMs: nowMs)
            if window.contains(t) { candidates.append(.mesh(mesh, t)) }
        }
        if let relayed, window.contains(relayed.fixTs) {
            candidates.append(.relayed(relayed, relayed.fixTs))
        }
        guard let winner = candidates.max(by: { ($0.time, $0.rank) < ($1.time, $1.rank) }) else {
            // Nothing placeable: keep the cloud entry (presence without a fix yet) so the roster still lists them.
            guard var c = cloud else { return nil }
            c.source = .cloud
            return c
        }
        switch winner {
        case .cloud(let loc, _):
            var c = loc; c.source = .cloud
            return c
        case .mesh(let fix, let t):
            // No presence travels over the radio: offline/background until their own phone says otherwise.
            return LiveLocation(lat: fix.lat, lng: fix.lng, acc: nil, fixTs: t, ts: fix.receivedAtMs, sharing: .live,
                                online: false, lastSeen: fix.receivedAtMs, foreground: false, source: .mesh)
        case .relayed(let fix, let t):
            return LiveLocation(lat: fix.lat, lng: fix.lng, acc: nil, fixTs: t, ts: fix.ts, sharing: .live,
                                online: false, lastSeen: fix.ts, foreground: false, source: .relayed)
        }
    }
}
