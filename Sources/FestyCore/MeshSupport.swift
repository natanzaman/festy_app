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

    /// The "±" of my node's fix when it is published as my location: MeshKit's coarse accuracy when the fix carries
    /// one (finite, not negative), else the estimate, never "unknown" (-1): friends then draw a circle that fits.
    public static func forNodeFix(accuracyM: Double?, precisionBits: UInt32?) -> Double {
        if let accuracyM, accuracyM.isFinite, accuracyM >= 0 { return accuracyM }
        return estimate(precisionBits: precisionBits ?? 0)
    }
}

/// The fields of a phone GPS fix as MeshKit's location selector reads them (`LocationFix`). FestyCore has neither
/// CoreLocation nor MeshKit, so the app passes the raw values.
public enum PhoneFixFields {
    /// Core Location's negative accuracy means "invalid": nil, not a radius.
    public static func accuracyM(horizontalAccuracy: Double) -> Double? {
        horizontalAccuracy >= 0 && horizontalAccuracy.isFinite ? horizontalAccuracy : nil
    }

    /// The fix's own time; never 0 or below (MeshKit reads 0 as "no time"), so a missing stamp becomes now.
    public static func fixTimeMs(timestampMs: Int64, nowMs: Int64) -> Int64 {
        timestampMs > 0 ? timestampMs : max(1, nowMs)
    }
}

/// How the phone's Core Location runs, from whether the phone feeds my location (the selector's phone source) and
/// whether the app is on screen. While the node feeds in the background Core Location is kept at low accuracy instead
/// of stopped: with When In Use, a start from the background is not guaranteed to deliver, so a full stop there
/// could freeze my location once the node goes stale (review RV2-1). UNVERIFIED on hardware (check B).
public enum PhoneGPSMode: String, Sendable, Codable, Equatable {
    /// Core Location stopped (node feeds, app on screen: a start from the foreground always works).
    case off
    /// Running at kilometre accuracy only to keep the location session alive; its fixes are never my location.
    case low
    /// Best accuracy: the phone feeds my location.
    case full

    /// Distance filter for `.low`, metres: only the session matters, not the fixes.
    public static let lowDistanceFilterM: Double = 3_000

    public static func decide(phoneWanted: Bool, foreground: Bool) -> PhoneGPSMode {
        if phoneWanted { return .full }
        return foreground ? .off : .low
    }

    /// Whether a fix may be my location after low → full. `fullSinceMs` is when accuracy went back up (nil: no
    /// window, e.g. launch or off → full); inside it, a fix stamped before the switch is a leftover from low mode
    /// (queued, or Core Location's cached coarse fix) and is dropped. Accuracy is not judged: a fresh coarse fix
    /// (indoors, Wi-Fi only) is still the phone's best position and must not starve the selector.
    public static func accepts(fixTimestampMs: Int64, accuracyM: Double?, fullSinceMs: Int64?) -> Bool {
        guard let fullSinceMs else { return true }
        return fixTimestampMs >= fullSinceMs
    }

    /// Only the phone feeding (full accuracy) publishes: two GPS never feed my location at once.
    public var publishesFixes: Bool { self == .full }

    /// Whether Core Location's updates are on.
    public var updating: Bool { self != .off }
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

/// The status row's line about which GPS publishes my position (MeshKit's selector decides; `node` while the radio feeds).
public enum MyLocationSourceText {
    public static func line(node: Bool) -> String {
        "Location: " + (node ? "node" : "phone")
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

/// Which node position becomes the stored fix for a node.
public enum MeshFixRecording {
    /// A position MeshKit cannot date (`checkedMs` nil) is never recorded as fresh; otherwise the newest checked time
    /// wins, a tie going to the newer arrival.
    public static func shouldReplace(old: MeshFix?, checkedMs: Int64?, nowMs: Int64) -> Bool {
        guard let checkedMs else { return false }
        guard let old else { return true }
        return old.resolvedTimeMs(nowMs: nowMs) <= checkedMs
    }
}
