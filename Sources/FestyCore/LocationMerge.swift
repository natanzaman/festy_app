import Foundation

/// Combines a friend's cloud entry, a relayed node fix and a locally heard mesh fix into the one `LiveLocation` the map
/// shows. Pure; `CrewModel` runs it on every snapshot change.
public enum LocationMerge {
    /// A mesh or relayed fix this far ahead of the phone's clock is a broken node clock, not news.
    public static let futureToleranceMs: Int64 = 120_000
    /// Older than this and a mesh or relayed fix is history, even with no cloud entry at all.
    public static let maxAgeMs: Int64 = 24 * 3600_000
    /// A cloud entry that is online and was seen this recently is their own phone talking (same window as `RelayPolicy`).
    public static let presenceWindowMs: Int64 = 90_000

    /// - Parameters:
    ///   - cloud: `live/$gid`, keyed by uid.
    ///   - relayed: `relayed/$gid`, keyed by uid.
    ///   - mesh: fixes heard by this phone's node, already attributed through the roster and keyed by uid.
    ///   - myUid: my own entry is passed through from the cloud untouched: I publish it, nobody relays me to me.
    ///   - members: the crew's uids; relayed and mesh fixes for anyone else are dropped (cloud entries are the rules'
    ///     business). Nil: not known yet, nothing is dropped.
    public static func merge(cloud: [String: LiveLocation], relayed: [String: RelayedFix], mesh: [String: MeshFix],
                             myUid: String, nowMs: Int64, members: Set<String>? = nil) -> [String: LiveLocation] {
        let relayed = CrewMembership.keep(relayed, members: members)
        let mesh = CrewMembership.keep(mesh, members: members)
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
        // `ts` is the write time (a heartbeat restamps it), so an entry with coordinates but no `fixTs` has no usable time.
        if let cloud, cloud.coordinate != nil, let fixTs = cloud.fixTs {
            candidates.append(.cloud(cloud, fixTs))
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
            // No presence travels over the radio: offline/background until their own phone says otherwise. A node
            // reports no accuracy, so the "±" is the estimate (GPS error and position precision), never my phone's alone.
            return withPresence(from: cloud, nowMs: nowMs,
                                LiveLocation(lat: fix.lat, lng: fix.lng, acc: MeshAccuracy.estimate(precisionBits: fix.precisionBits),
                                             fixTs: t, ts: fix.receivedAtMs, sharing: .live,
                                             online: false, lastSeen: fix.receivedAtMs, foreground: false, source: .mesh))
        case .relayed(let fix, let t):
            // The relayer uploads its estimate; an upload from before that carries none and gets the GPS error alone.
            return withPresence(from: cloud, nowMs: nowMs,
                                LiveLocation(lat: fix.lat, lng: fix.lng, acc: fix.acc ?? MeshAccuracy.estimate(precisionBits: 0),
                                             fixTs: t, ts: fix.ts, sharing: .live,
                                             online: false, lastSeen: fix.ts, foreground: false, source: .relayed))
        }
    }

    /// Presence carry-over: when a mesh or relayed fix wins but the cloud entry is online and was seen within
    /// `presenceWindowMs`, their phone is still publishing (just with an older fix, e.g. indoors), so the result keeps
    /// the cloud `online`, `foreground` and `lastSeen`; position, `fixTs` and `source` stay the winner's.
    private static func withPresence(from cloud: LiveLocation?, nowMs: Int64, _ result: LiveLocation) -> LiveLocation {
        guard let cloud, cloud.online, let seen = cloud.lastSeen, nowMs - seen <= presenceWindowMs else { return result }
        var r = result
        r.online = cloud.online; r.foreground = cloud.foreground; r.lastSeen = cloud.lastSeen
        return r
    }
}
