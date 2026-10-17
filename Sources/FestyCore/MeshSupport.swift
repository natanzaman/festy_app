import Foundation

// Small pure helpers for the app's mesh runtime (App/Mesh/), kept here so they are tested without MeshKit.

/// Turns node-keyed fixes into uid-keyed ones through the roster. A node nobody claims is dropped (the map never shows
/// an unattributed dot); a member heard on two nodes keeps the newest fix.
public enum MeshFixAttribution {
    public static func attribute(_ fixes: [UInt32: MeshFix], roster: MeshRoster, nowMs: Int64) -> [String: MeshFix] {
        var result: [String: MeshFix] = [:]
        for (nodeNum, fix) in fixes {
            guard let uid = roster.uid(for: nodeNum) else { continue }
            if let existing = result[uid], existing.resolvedTimeMs(nowMs: nowMs) >= fix.resolvedTimeMs(nowMs: nowMs) { continue }
            result[uid] = fix
        }
        return result
    }
}

/// Whether a position from the node's NodeDB dump is worth seeding. The dump arrives at the handshake, so its
/// `receivedAtMs` says nothing about the fix's age: only the node's own stamps do, and both may be absent (0).
public enum MeshSeedPolicy {
    public static let maxAgeMs: Int64 = 10 * 60_000

    /// MeshKit's festy-integration doc (Location): "judge staleness by `gpsTimestampMs` when present, else by
    /// `fixTimeMs` (which may be only the node's send time) ... Never use `receivedAtMs` for staleness". So a present
    /// GPS stamp decides alone: a fresh send time must not pass an old fix. Both 0/nil: age unknown, not fresh.
    public static func isFresh(fixTimeMs: Int64, gpsTimestampMs: Int64?, nowMs: Int64) -> Bool {
        let window = (nowMs - maxAgeMs)...(nowMs + MeshFixTime.futureToleranceMs)
        if let gps = gpsTimestampMs, gps > 0 { return window.contains(gps) }
        return fixTimeMs > 0 && window.contains(fixTimeMs)
    }

    /// Whether a position the session decoded is kept. Before the handshake completes every position comes from the
    /// dump, so it must be fresh; afterwards a friend's position is a live packet and its arrival time is true. My own
    /// node's dump entry, though, arrives on the same stream after `.ready` with no origin marker (lora note 18), so its
    /// arrival time is the handshake's and an old fix would read "just now": for my own node the rule always applies.
    /// Drop the `isOwnNode` case once lora note 18 marks dump positions.
    public static func accepts(isOwnNode: Bool, sessionReady: Bool, fixTimeMs: Int64, gpsTimestampMs: Int64?, nowMs: Int64) -> Bool {
        if sessionReady, !isOwnNode { return true }
        return isFresh(fixTimeMs: fixTimeMs, gpsTimestampMs: gpsTimestampMs, nowMs: nowMs)
    }
}

/// How far off a node's position may be, for the "±" of a mesh or relayed fix. A node reports no accuracy, so this is an
/// estimate: the GPS error plus the cell a reduced position precision rounds into.
public enum MeshAccuracy {
    /// Assumed GPS error of a node's position, in metres. An assumption, unverified until hardware check A
    /// (`docs/mesh-acceptance.md`) measures a real node.
    public static let nodeGpsErrorM: Double = 10
    /// Metres per degree of latitude.
    static let metresPerDegree: Double = 111_320
    /// The position sits somewhere in a square cell: ~0.71 (half the diagonal) of its side is the worst-case offset.
    static let cellFraction: Double = 0.71

    /// `precisionBits` as Meshtastic sends it: lat/lng are integers of 1e-7° with the low `32 - bits` bits masked, so
    /// the cell side is 2^(32 - bits) × 1e-7°. 0 (unspecified) and 32 mean full precision: the GPS error alone. The two
    /// errors are independent, so they combine as a root sum of squares.
    public static func estimate(precisionBits: UInt32) -> Double {
        guard (1...31).contains(precisionBits) else { return nodeGpsErrorM }
        let cellM = pow(2, Double(32 - precisionBits)) * 1e-7 * metresPerDegree
        let rounding = cellFraction * cellM
        return (rounding * rounding + nodeGpsErrorM * nodeGpsErrorM).squareRoot()
    }
}

/// Keeps only crew members' entries. Relayed and mesh-attributed positions and statuses can name a uid that is not (or
/// no longer) in the crew; `members == nil` means the member list has not arrived yet, so nothing is filtered.
public enum CrewMembership {
    public static func keep<V>(_ byUid: [String: V], members: Set<String>?) -> [String: V] {
        guard let members else { return byUid }
        return byUid.filter { members.contains($0.key) }
    }

    /// The same for `ref -> uid -> value` (relayed statuses); a ref left with nobody is dropped.
    public static func keep<V>(byRef: [String: [String: V]], members: Set<String>?) -> [String: [String: V]] {
        guard members != nil else { return byRef }
        return byRef.mapValues { keep($0, members: members) }.filter { !$0.value.isEmpty }
    }
}

/// "90 s ago" for the guidance card and the status row. Seconds up to two minutes, so a node beaconing every two
/// minutes reads as a count, not "1 min".
public enum MeshAge {
    public static func text(ms: Int64) -> String {
        let secs = max(0, ms) / 1000
        if secs < 1 { return "just now" }
        if secs < 120 { return "\(secs) s ago" }
        if secs < 3600 { return "\(secs / 60) min ago" }
        return "\(secs / 3600) h ago"
    }
}

/// A crew name as a `CrewInvite` allows it: 1 to 32 UTF-8 bytes, no control characters. Festy crew names have no
/// such limit, so the invite carries a trimmed copy (the name in the invite is informational only).
public enum MeshCrewName {
    public static let maxBytes = 32
    public static let fallback = "Festy crew"

    public static func forInvite(_ name: String) -> String {
        MeshNameTrim.trim(name, maxBytes: maxBytes, fallback: fallback)
    }
}

/// My display name as a roster announce carries it: the same 1 to 32 byte, no-control-character rule as the invite's
/// crew name (spec 11, `display_name` is informational). An empty profile name announces as "Festy member".
public enum MeshMemberName {
    public static let maxBytes = 32
    public static let fallback = "Festy member"

    public static func forAnnounce(_ name: String) -> String {
        MeshNameTrim.trim(name, maxBytes: maxBytes, fallback: fallback)
    }
}

/// Cuts a free-text name down to what an envelope field allows, on character boundaries so no code point is split.
enum MeshNameTrim {
    static func trim(_ name: String, maxBytes: Int, fallback: String) -> String {
        let cleaned = String(name.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
            .trimmingCharacters(in: .whitespaces)
        var out = ""
        for ch in cleaned {
            if (out + String(ch)).utf8.count > maxBytes { break }
            out.append(ch)
        }
        out = out.trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? fallback : out
    }
}

/// The status row's line about which GPS publishes my position.
public enum MyLocationSourceText {
    public static func line(_ source: MyLocationPolicy.Source) -> String {
        "Location: \(source.rawValue)"
    }
}

/// Folds a `meshNodes/$gid` snapshot into the roster. The cloud is each member's own statement of their node, so a
/// member whose cloud entry is gone (they deleted it or left) loses their cloud claim; over-the-air claims are not the
/// cloud's to withdraw. Returns whether the roster changed, so the caller persists and re-attributes only then.
public enum MeshRosterSync {
    @discardableResult
    public static func applyCloud(_ snapshot: [String: MeshNodeEntry], to roster: inout MeshRoster) -> Bool {
        let before = roster
        for entry in roster.entries where entry.source == .cloud && snapshot[entry.uid] == nil {
            roster.remove(uid: entry.uid)
        }
        for (uid, entry) in snapshot {
            roster.apply(uid: uid, nodeNum: entry.nodeNum, at: entry.updatedAt, source: .cloud)
        }
        return roster != before
    }
}
