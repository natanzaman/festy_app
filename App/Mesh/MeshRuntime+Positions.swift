import Foundation
import MeshKit
import FestyCore

// Node positions: the NodeDB dump at the handshake, then every position packet the node hears.

extension MeshRuntime {
    /// Seeds `nodeFixes` from the node's NodeDB after a handshake. A dump entry's `receivedAtMs` is the handshake
    /// time, not an age, so only an entry whose own stamps are recent is kept.
    func seedPositions(_ ctx: MeshContext) async {
        let nodes = await ctx.session.nodes()
        guard context === ctx else { return }
        let now = clock.nowMs()
        var changed = false
        for node in nodes {
            guard let p = node.position,
                  MeshSeedPolicy.isFresh(fixTimeMs: p.fixTimeMs, gpsTimestampMs: p.gpsTimestampMs, nowMs: now) else { continue }
            if record(p, now: now) { changed = true }
        }
        if changed { onNodeFixesChanged?() }
    }

    /// A position the session decoded. Before the handshake completes these come from the dump, so the same freshness
    /// rule applies; afterwards a friend's arrival time is a true arrival. My own node's dump entry also arrives after
    /// `.ready` (lora note 18: no origin marker yet), so my node always gets the rule (`MeshSeedPolicy.accepts`).
    func handle(position: NodePosition, _ ctx: MeshContext) {
        guard context === ctx else { return }
        let now = clock.nowMs()
        let ready: Bool
        if case .ready = ctx.sessionState { ready = true } else { ready = false }
        let isOwnNode = position.nodeNum == pairedNodeNum || position.nodeNum == ctx.myNum
        guard MeshSeedPolicy.accepts(isOwnNode: isOwnNode, sessionReady: ready, fixTimeMs: position.fixTimeMs,
                                     gpsTimestampMs: position.gpsTimestampMs, nowMs: now) else { return }
        if record(position, now: now) { onNodeFixesChanged?() }
    }

    /// Keeps the newest fix per node (by resolved time); returns whether anything changed.
    private func record(_ p: NodePosition, now: Int64) -> Bool {
        let fix = MeshFix(nodeNum: p.nodeNum, lat: p.lat, lng: p.lng, altitudeM: p.altitudeM.map(Double.init),
                          fixTimeMs: p.fixTimeMs, gpsTimestampMs: p.gpsTimestampMs, receivedAtMs: p.receivedAtMs > 0 ? p.receivedAtMs : now,
                          precisionBits: p.precisionBits)
        if let old = nodeFixes[p.nodeNum], old.resolvedTimeMs(nowMs: now) > fix.resolvedTimeMs(nowMs: now) { return false }
        nodeFixes[p.nodeNum] = fix
        if p.nodeNum == pairedNodeNum || p.nodeNum == context?.myNum { myNodeFix = fix }
        return true
    }

    /// How old my node's newest fix is, for the status row.
    func myNodeFixAgeMs(nowMs: Int64) -> Int64? {
        myNodeFix.map { nowMs - $0.resolvedTimeMs(nowMs: nowMs) }
    }
}
