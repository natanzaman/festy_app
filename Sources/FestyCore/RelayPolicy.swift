import Foundation

/// Decides whether this phone (which has service) should upload a friend's mesh fix to `relayed/`. Pure: the caller adds
/// the 0-3 s jitter, re-checks, and swallows a lost race (`PERMISSION_DENIED` from `fixTs > data.fixTs`).
public struct RelayPolicy: Equatable, Sendable {
    public struct Decision: Equatable, Sendable {
        public var upload: Bool
        public var reason: String

        public init(upload: Bool, reason: String) { self.upload = upload; self.reason = reason }
    }

    /// A cloud entry seen this recently means their own phone is publishing; relaying would only add noise.
    public static let onlineWindowMs: Int64 = 90_000
    /// Older than this and the fix is not worth the write: the map would grey it anyway.
    public static let maxFixAgeMs: Int64 = 10 * 60_000
    /// Per friend; a node beacons more often than anyone needs in the cloud.
    public static let minIntervalMs: Int64 = 30_000

    public init() {}

    public func shouldUpload(fix: MeshFix, uid: String, cloud: LiveLocation?, relayed: RelayedFix?,
                             lastUploadMs: Int64?, nowMs: Int64) -> Decision {
        if let cloud, cloud.sharing == .paused {
            return Decision(upload: false, reason: "\(uid) paused sharing")
        }
        if let cloud, cloud.online, let seen = cloud.lastSeen, nowMs - seen <= Self.onlineWindowMs {
            return Decision(upload: false, reason: "\(uid) is publishing themselves")
        }
        let fixTime = fix.resolvedTimeMs(nowMs: nowMs)
        if nowMs - fixTime > Self.maxFixAgeMs {
            return Decision(upload: false, reason: "fix is \((nowMs - fixTime) / 1000) s old")
        }
        let known = max(cloud?.fixTs ?? 0, relayed?.fixTs ?? 0)
        if fixTime <= known {
            return Decision(upload: false, reason: "cloud already has a fix at least this new")
        }
        if let last = lastUploadMs, nowMs - last < Self.minIntervalMs {
            return Decision(upload: false, reason: "uploaded \((nowMs - last) / 1000) s ago")
        }
        return Decision(upload: true, reason: "newer than the cloud by \((fixTime - known) / 1000) s")
    }
}
