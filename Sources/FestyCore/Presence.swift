import Foundation

/// Marker state by fix age (now − fixTs): <2 min live, 2–10 min faded, >10 min grey.
public enum MarkerState: Equatable, Sendable {
    case live, faded, stale, paused, offline, unknown

    public static let liveWindowMs: Int64 = 2 * 60_000
    public static let fadedWindowMs: Int64 = 10 * 60_000

    public static func of(_ loc: LiveLocation, nowMs: Int64) -> MarkerState {
        if loc.sharing == .paused { return .paused }
        guard let fixTs = loc.fixTs, loc.coordinate != nil else { return .unknown }
        if !loc.online { return .offline }                 // onDisconnect fired: the app is gone, don't wait out the age windows
        let age = nowMs - fixTs
        if age < liveWindowMs { return .live }
        if age < fadedWindowMs { return .faded }
        return .stale
    }
}
