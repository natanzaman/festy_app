import Foundation
import Observation
import MeshKit
import FestyCore

/// Keeps the crew key on this phone in step with `groups/$gid/meshKey`: the owner mints one when nothing exists
/// anywhere, a member adopts the cloud copy, and two different keys are reported (Phase 9 builds the UI). The invite
/// itself is handed to `MeshRuntime` and the Keychain only; it never reaches a view, a log or a banner.
@MainActor
@Observable
final class MeshKeyService {
    /// The Keychain and the cloud hold different keys: this phone keeps its own until the user decides.
    private(set) var keyConflict = false
    /// A cloud invite that does not parse, a refused upload, or a Keychain write that failed, in words.
    private(set) var problem: Explanation?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var local: CrewInvite?
    /// The id of a mint the cloud refused: the SDK echoes the optimistic write before reverting it, and that echo must
    /// not be adopted as if another phone had minted it.
    @ObservationIgnored private var refusedMintId: String?

    /// The Keychain holds one invite, and it belongs to one crew: entering another crew drops it rather than reporting
    /// a conflict against a crew this phone has left.
    private static let groupKey = "meshKey.groupId"

    /// `onInvite` runs on every change of the key this phone uses (nil: none yet).
    func start(store: LocationStore, groupId: String, isOwner: Bool, crewName: String, secrets: AppSecrets,
               onInvite: @escaping @MainActor (CrewInvite?) async -> Void) {
        stop()
        task = Task { [weak self] in
            guard let self else { return }
            await loadLocal(secrets: secrets, groupId: groupId)
            await onInvite(local)
            for await cloud in store.meshKey(groupId: groupId) {
                if Task.isCancelled { return }
                if let cloud, let refused = refusedMintId, MeshKeyReconcile.inviteId(cloud) == refused { continue }
                let current: String? = (try? local?.encoded()) ?? nil
                switch MeshKeyReconcile.decide(local: current, cloud: cloud, isOwner: isOwner) {
                case .keepLocal:
                    keyConflict = false
                    // The cloud lost its copy (or never had one) while the owner still holds the key: put it back.
                    if isOwner, cloud == nil, let current { try? await store.setMeshKey(current, groupId: groupId) }
                case .mint:
                    await mint(store: store, groupId: groupId, crewName: crewName, secrets: secrets, onInvite: onInvite)
                case .adoptCloud(let text):
                    await adopt(text, groupId: groupId, secrets: secrets, onInvite: onInvite)
                case .conflict:
                    keyConflict = true
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func loadLocal(secrets: AppSecrets, groupId: String) async {
        do { local = try await secrets.loadInvite() } catch { problem = FailureExplainer.explain(error) }
        guard local != nil, UserDefaults.standard.string(forKey: Self.groupKey) != groupId else { return }
        try? await secrets.removeInvite()
        local = nil
    }

    /// Upload first, then save: a key the cloud refused (another of the owner's devices minted first) must not stay on
    /// this phone, so the refusal re-reads the cloud and adopts what is there.
    private func mint(store: LocationStore, groupId: String, crewName: String, secrets: AppSecrets,
                      onInvite: @MainActor (CrewInvite?) async -> Void) async {
        let invite = CrewInvite(crewKey: CrewKey.generate(), crewName: MeshCrewName.forInvite(crewName))
        guard let encoded = try? invite.encoded() else { return }
        do {
            try await store.setMeshKey(encoded, groupId: groupId)
        } catch {
            refusedMintId = MeshKeyReconcile.inviteId(encoded)
            var cloud: String?
            for await first in store.meshKey(groupId: groupId) { cloud = first; break }
            if let cloud, MeshKeyReconcile.inviteId(cloud) != refusedMintId {
                await adopt(cloud, groupId: groupId, secrets: secrets, onInvite: onInvite)
            } else {
                problem = FailureExplainer.explain(error)
            }
            return
        }
        do {
            try await secrets.saveInvite(invite)
        } catch {
            problem = FailureExplainer.explain(error)
            return
        }
        UserDefaults.standard.set(groupId, forKey: Self.groupKey)
        local = invite
        keyConflict = false
        await onInvite(invite)
    }

    private func adopt(_ text: String, groupId: String, secrets: AppSecrets,
                       onInvite: @MainActor (CrewInvite?) async -> Void) async {
        do {
            let invite = try CrewInvite(parsing: text)
            try await secrets.saveInvite(invite)
            UserDefaults.standard.set(groupId, forKey: Self.groupKey)
            local = invite
            keyConflict = false
            problem = nil
            await onInvite(invite)
        } catch {
            // The explanation names the kind of problem, never the text.
            problem = FailureExplainer.explain(error)
        }
    }
}
