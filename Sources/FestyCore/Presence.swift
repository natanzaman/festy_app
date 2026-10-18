import Foundation

/// Marker state by fix age (now − fixTs): <2 min live, 2–10 min faded, >10 min grey.
public enum MarkerState: Equatable, Sendable {
    case live, faded, stale, paused, offline, unknown

    public static let liveWindowMs: Int64 = 2 * 60_000
    public static let fadedWindowMs: Int64 = 10 * 60_000

    public static func of(_ loc: LiveLocation, nowMs: Int64) -> MarkerState {
        if loc.sharing == .paused { return .paused }
        guard let fixTs = loc.fixTs, loc.coordinate != nil else { return .unknown }
        let age: Int64
        if loc.source == .cloud {
            if !loc.online { return .offline }                 // onDisconnect fired: the app is gone, don't wait out the age windows
            // A stationary phone sends no fixes but heartbeats lastSeen, so presence counts as freshness.
            age = nowMs - max(fixTs, loc.lastSeen ?? 0)
        } else {
            age = nowMs - fixTs                                // mesh and relayed fixes carry no presence; only the fix time counts
        }
        if age < liveWindowMs { return .live }
        if age < fadedWindowMs { return .faded }
        return .stale
    }
}

/// When a friend's position reads "last seen <time>" (MeshKit location rule 15): a mesh or relayed fix older than
/// MeshKit's `LocationPolicy.lastSeenAfterMs`, mirrored here because FestyCore cannot import MeshKit. Never hidden for
/// it; `LocationMerge.maxAgeMs` is the only cap. A cloud entry has its own presence (`MarkerState`), so it never applies.
public enum LastSeen {
    public static let afterMs: Int64 = 15 * 60_000

    public static func applies(to loc: LiveLocation, nowMs: Int64) -> Bool {
        guard loc.source != .cloud, loc.sharing != .paused, let fixTs = loc.fixTs, loc.coordinate != nil else { return false }
        return nowMs - fixTs > afterMs
    }
}
