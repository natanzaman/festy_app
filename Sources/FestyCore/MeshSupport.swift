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

    public static func isFresh(fixTimeMs: Int64, gpsTimestampMs: Int64?, nowMs: Int64) -> Bool {
        let window = (nowMs - maxAgeMs)...(nowMs + MeshFixTime.futureToleranceMs)
        if let gps = gpsTimestampMs, gps > 0, window.contains(gps) { return true }
        return fixTimeMs > 0 && window.contains(fixTimeMs)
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
