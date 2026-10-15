import Foundation

/// What this phone should upload to `relayed/` right now, from everything it knows: the friends' mesh fixes (already
/// attributed to uids), the cloud, the relayed copies other phones made, and its own upload times. Pure: `MeshRelay`
/// adds the jitter, the re-check and the write. `RelayPolicy` holds the per-uid rule; this applies it to a snapshot.
public enum RelayPlanner {
    public struct Inputs: Equatable, Sendable {
        public var fixes: [String: MeshFix]             // uid -> newest mesh fix this phone's node heard
        public var cloud: [String: LiveLocation]
        public var relayed: [String: RelayedFix]
        public var lastUploadMs: [String: Int64]        // uid -> when this phone last uploaded for them
        public var myUid: String
        public var nowMs: Int64
        public var relayEnabled: Bool                   // the crew's `meshConfig.relay`
        public var cloudConnected: Bool                 // nothing is planned offline: a queued relay would land stale
        /// Members who said `sharingPaused` over the mesh (`EventOverlay.pausedUids`): their node still beacons.
        public var pausedUids: Set<String>

        public init(fixes: [String: MeshFix] = [:], cloud: [String: LiveLocation] = [:], relayed: [String: RelayedFix] = [:],
                    lastUploadMs: [String: Int64] = [:], myUid: String, nowMs: Int64, relayEnabled: Bool = true,
                    cloudConnected: Bool = true, pausedUids: Set<String> = []) {
            self.fixes = fixes; self.cloud = cloud; self.relayed = relayed; self.lastUploadMs = lastUploadMs
            self.myUid = myUid; self.nowMs = nowMs; self.relayEnabled = relayEnabled; self.cloudConnected = cloudConnected
            self.pausedUids = pausedUids
        }
    }

    /// Every uid worth uploading now, with the fix as `relayed/$gid/$uid` takes it. My own node's fix is never relayed:
    /// my phone publishes it as my location, and the rules refuse `$uid == auth.uid` anyway.
    public static func plan(_ inputs: Inputs, policy: RelayPolicy = RelayPolicy()) -> [String: RelayedFix] {
        var out: [String: RelayedFix] = [:]
        for uid in inputs.fixes.keys {
            if let fix = plan(uid: uid, inputs, policy: policy) { out[uid] = fix }
        }
        return out
    }

    /// The same for one uid; nil when nothing should go up.
    public static func plan(uid: String, _ inputs: Inputs, policy: RelayPolicy = RelayPolicy()) -> RelayedFix? {
        guard inputs.relayEnabled, inputs.cloudConnected, uid != inputs.myUid, !inputs.pausedUids.contains(uid),
              let fix = inputs.fixes[uid] else { return nil }
        let decision = policy.shouldUpload(fix: fix, uid: uid, cloud: inputs.cloud[uid], relayed: inputs.relayed[uid],
                                           lastUploadMs: inputs.lastUploadMs[uid], nowMs: inputs.nowMs)
        guard decision.upload else { return nil }
        // `ts` is the store's (server time); `relayedBy` is mine, as the rules require. `acc` is the same estimate this
        // phone shows for the fix, so every phone's "±" for it agrees.
        return RelayedFix(lat: fix.lat, lng: fix.lng, acc: MeshAccuracy.estimate(precisionBits: fix.precisionBits),
                          fixTs: fix.resolvedTimeMs(nowMs: inputs.nowMs),
                          src: "node", relayedBy: inputs.myUid, ts: 0)
    }
}
