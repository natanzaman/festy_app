import Foundation
import FestyCore

/// Uploads friends' mesh fixes to `relayed/` when this phone has service and their own phone does not. The decision is
/// `RelayPlanner`'s; this adds what a pure function cannot: a random 0-3 s wait (so several phones hearing the same
/// node do not all write), a re-check against the latest state after it (another phone may have won), and the write
/// itself through the store's quiet writer (a lost race is `PERMISSION_DENIED`, logged, never a banner).
/// Owned by `CrewModel` for the crew's lifetime; `CrewModel` supplies the snapshot on every call.
@MainActor
final class MeshRelay {
    private let store: LocationStore
    private let groupId: String
    private let snapshot: () -> RelayPlanner.Inputs?
    private var lastUploadMs: [String: Int64] = [:]
    private var pending: [String: Task<Void, Never>] = [:]
    private var stopped = false

    /// `snapshot`: the current inputs minus `lastUploadMs`, which this keeps; nil once the crew is gone.
    init(store: LocationStore, groupId: String, snapshot: @escaping () -> RelayPlanner.Inputs?) {
        self.store = store
        self.groupId = groupId
        self.snapshot = snapshot
    }

    private func inputs() -> RelayPlanner.Inputs? {
        guard var inputs = snapshot() else { return nil }
        inputs.lastUploadMs = lastUploadMs
        return inputs
    }

    /// Something changed (a mesh fix, the cloud, the relayed copies, connectivity): plan, and schedule what is due.
    func fixesChanged() {
        guard !stopped, let inputs = inputs() else { return }
        for uid in RelayPlanner.plan(inputs).keys where pending[uid] == nil {
            pending[uid] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64.random(in: 0...3_000) * 1_000_000)
                guard let self, !Task.isCancelled else { return }
                await self.upload(uid)
                self.pending[uid] = nil
            }
        }
    }

    private func upload(_ uid: String) async {
        // Re-planned with what is known now, not what was known before the wait.
        guard !stopped, let inputs = inputs(), let fix = RelayPlanner.plan(uid: uid, inputs) else { return }
        do {
            try await store.publishRelayed(fix, for: uid, groupId: groupId)
            lastUploadMs[uid] = inputs.nowMs
            NSLog("[Festy] relayed a fix for %@", uid)
        } catch {
            // The Firebase store never throws here (quiet writer); a store that does is not worth a banner either.
            NSLog("[Festy] relay for %@ failed: %@", uid, error.localizedDescription)
        }
    }

    func stop() {
        stopped = true
        pending.values.forEach { $0.cancel() }
        pending = [:]
    }
}
