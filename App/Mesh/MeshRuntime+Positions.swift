import Foundation
import MeshKit
import FestyCore

// Node positions: the NodeDB dump at the handshake, then every position packet the node hears. My own location is
// MeshKit's selector's business (`MyLocationDirector`); these feed the crew markers and the status row.

extension MeshRuntime {
    /// Seeds `nodeFixes` from the node's NodeDB after a handshake. A NodeDB position keeps its own (checked) time, however
    /// old: an old crew position stays findable and reads "last seen" (MeshKit rule 15).
    func seedPositions(_ ctx: MeshContext) async {
        let nodes = await ctx.session.nodes()
        guard context === ctx else { return }
        let now = clock.nowMs()
        var changed = false
        for node in nodes {
            guard let p = node.position else { continue }
            if record(p, now: now) { changed = true }
        }
        if changed { onNodeFixesChanged?() }
    }

    /// A position the session decoded, live or from the NodeDB (MeshKit tags which, `PositionOrigin`).
    func handle(position: NodePosition, _ ctx: MeshContext) {
        guard context === ctx else { return }
        if record(position, now: clock.nowMs()) { onNodeFixesChanged?() }
    }

    /// Keeps the newest fix per node (by resolved time); returns whether anything changed. The time is MeshKit's rule 10
    /// check, taken now (at arrival): a position it cannot date (a NodeDB copy without a stamp, a clock far ahead) is not
    /// shown as fresh, so it is skipped and an older fix stays.
    private func record(_ p: NodePosition, now: Int64) -> Bool {
        guard let checked = p.checkedFixTimeMs(nowMs: now) else { return false }
        let fix = MeshFix(nodeNum: p.nodeNum, lat: p.lat, lng: p.lng, altitudeM: p.altitudeM,
                          fixTimeMs: p.fixTimeMs, gpsTimestampMs: p.gpsTimestampMs, receivedAtMs: p.receivedAtMs > 0 ? p.receivedAtMs : now,
                          precisionBits: p.precisionBits, checkedTimeMs: checked)
        guard MeshFixRecording.shouldReplace(old: nodeFixes[p.nodeNum], checkedMs: checked, nowMs: now) else { return false }
        nodeFixes[p.nodeNum] = fix
        if p.nodeNum == pairedNodeNum || p.nodeNum == context?.myNum { myNodeFix = fix }
        return true
    }

    /// How old my node's newest fix is, for the status row.
    func myNodeFixAgeMs(nowMs: Int64) -> Int64? {
        myNodeFix.map { nowMs - $0.resolvedTimeMs(nowMs: nowMs) }
    }
}
