import Foundation
import Observation
import MeshKit
import FestyCore

/// Keeps the crew key on this phone in step with `groups/$gid/meshKey`: the owner mints one when nothing exists
/// anywhere, a member adopts the cloud copy, and two different keys are reported to the Mesh sheet's conflict section.
/// A scanned QR (the offline fallback) comes in through `adoptScanned`. `MeshKeyReconcile` / `MeshKeyScan` decide; this
/// only applies. The invite itself is handed to `MeshRuntime`, the Keychain and the QR view only; it never reaches a
/// log or a banner, and the conflict is shown by four hex digits of each key id.
@MainActor
@Observable
final class MeshKeyService {
    /// The Keychain and the cloud hold different keys: this phone keeps its own until the user decides.
    private(set) var keyConflict = false
    /// The two key ids in a conflict, four hex digits each, so the user can tell them apart.
    private(set) var conflictIds: ConflictIds?
    /// "Keep mine" was chosen: the conflict stays, the choices collapse until asked again.
    private(set) var keptMine = false
    /// A cloud invite that does not parse, a refused upload, or a Keychain write that failed, in words.
    private(set) var problem: Explanation?
    /// The cloud's key has been read at least once since `start` (the scan path needs it to judge a scan).
    private(set) var cloudKnown = false
    private(set) var cloudHasKey = false
    /// The owner's key upload (a mint or a re-upload) missed its deadline: the key is saved here and the SDK keeps the
    /// write queued until the phone is back online.
    var uploadPending: Bool { upload.pending }
    private(set) var upload = MeshKeyUpload()

    struct ConflictIds: Equatable {
        let mine: String
        let crew: String
    }

    /// What a scanned invite did.
    enum ScanResult: Equatable {
        case joined, alreadyJoined, needsConfirm, ownerKeeps, notCrewKey
        case failed(Explanation)
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    /// The mint in flight: its Firebase write runs off the stream loop, which skips cloud values until it settles
    /// (the echo of the optimistic write is ours; a foreign key refuses the write and is adopted on the refusal path).
    @ObservationIgnored private var mintTask: Task<Void, Never>?
    /// Bumped by every new mint and by `stop()`, so a finished mint task clears `mintTask` only if still current.
    @ObservationIgnored private var mintGeneration = 0
    /// Bumped by `stop()`: an answer that arrives after a restart (maybe in another crew) belongs to no one.
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var local: CrewInvite?
    /// The id of a mint the cloud refused: the SDK echoes the optimistic write before reverting it, and that echo must
    /// not be adopted as if another phone had minted it.
    @ObservationIgnored private var refusedMintId: String?
    /// The last cloud invite the loop took in (nil: none, or not read yet; see `cloudKnown`).
    @ObservationIgnored private var cloudInvite: String?
    @ObservationIgnored private var context: Context?

    private struct Context {
        let store: LocationStore
        let groupId: String
        let isOwner: Bool
        let secrets: AppSecrets
        let onInvite: @MainActor (CrewInvite?) async -> Void
    }

    /// The Keychain holds one invite, and it belongs to one crew: entering another crew drops it rather than reporting
    /// a conflict against a crew this phone has left. The `UserDefaults` key that remembers the crew; the mock run
    /// uses its own so it never makes a real invite look stale.
    nonisolated static let defaultGroupKey = "meshKey.groupId"
    @ObservationIgnored private let groupKey: String

    init(groupKey: String = MeshKeyService.defaultGroupKey) {
        self.groupKey = groupKey
    }

    var isOwner: Bool { context?.isOwner ?? false }

    /// `onInvite` runs on every change of the key this phone uses (nil: none yet).
    func start(store: LocationStore, groupId: String, isOwner: Bool, crewName: String, secrets: AppSecrets,
               onInvite: @escaping @MainActor (CrewInvite?) async -> Void) {
        stop()
        context = Context(store: store, groupId: groupId, isOwner: isOwner, secrets: secrets, onInvite: onInvite)
        task = Task { [weak self] in
            guard let self else { return }
            await loadLocal(secrets: secrets, groupId: groupId)
            await onInvite(local)
            for await cloud in store.meshKey(groupId: groupId) {
                if Task.isCancelled { return }
                if mintTask != nil { continue }
                if let cloud, let refused = refusedMintId, MeshKeyReconcile.inviteId(cloud) == refused { continue }
                noteCloud(cloud)
                upload.cloudChanged(cloud)
                let current: String? = (try? local?.encoded()) ?? nil
                switch MeshKeyReconcile.decide(local: current, cloud: cloud, isOwner: isOwner) {
                case .keepLocal:
                    clearConflict()
                    problem = nil
                case .reupload(let text):
                    // The cloud lost its copy (or never had one) while the owner still holds the key: put it back,
                    // off the loop (offline the write never returns, and the loop must keep reading).
                    clearConflict()
                    problem = nil
                    reupload(text, store: store, groupId: groupId)
                case .mint:
                    mintGeneration += 1
                    let generation = mintGeneration
                    mintTask = Task { [weak self] in
                        guard let self else { return }
                        await mint(store: store, groupId: groupId, crewName: crewName, secrets: secrets, onInvite: onInvite)
                        // A stopped service may have started a newer mint since: only clear our own.
                        if mintGeneration == generation { mintTask = nil }
                    }
                case .adoptCloud(let text):
                    await adopt(text, groupId: groupId, secrets: secrets, onInvite: onInvite)
                case .conflict(let mine, let crew):
                    setConflict(mine: mine, crew: crew)
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        mintTask?.cancel()
        mintTask = nil
        mintGeneration += 1
        session += 1
        context = nil
        cloudInvite = nil
        cloudKnown = false
        cloudHasKey = false
        upload = MeshKeyUpload()
    }

    /// Reads the Keychain invite, and drops it when it belongs to another crew. Run before `MeshRuntime.start()`, so
    /// the runtime never attaches a stale crew's invite (its queue file, crew gate and guard) before the check.
    func loadLocal(secrets: AppSecrets, groupId: String) async {
        do { local = try await secrets.loadInvite() } catch { problem = MeshWording.explain(error) }
        guard local != nil, UserDefaults.standard.string(forKey: groupKey) != groupId else { return }
        try? await secrets.removeInvite()
        local = nil
    }

    // MARK: QR and conflict

    /// The invite this phone uses, read from the Keychain for the QR view only (nil: none). The caller keeps it in view
    /// state while it is shown and nowhere else.
    func revealInvite() async -> String? {
        guard let context, let invite = try? await context.secrets.loadInvite() else { return nil }
        return try? invite.encoded()
    }

    /// A crew key from a scanned QR (or, in DEBUG, a pasted one). `confirmed`: the user agreed to replace a different
    /// key on this phone when the crew's key could not be checked.
    func adoptScanned(invite: CrewInvite, confirmed: Bool = false) async -> ScanResult {
        // A mint in flight is about to save its own key and skips the cloud until it settles: a scan now would race it.
        guard mintTask == nil else { return .failed(Self.minting) }
        guard let context else { return .failed(Self.notReady) }
        guard let scanned = try? invite.encoded() else { return .failed(Self.unreadable) }
        let current: String? = (try? local?.encoded()) ?? nil
        switch MeshKeyScan.decide(scanned: scanned, local: current, cloud: cloudInvite, isOwner: context.isOwner) {
        case .alreadyJoined: return .alreadyJoined
        case .ownerKeeps: return .ownerKeeps
        case .notCrewKey: return .notCrewKey
        case .confirmReplace where !confirmed: return .needsConfirm
        case .adopt, .confirmReplace:
            do {
                try await save(invite, context: context)
            } catch {
                let explanation = MeshWording.explain(error)
                problem = explanation
                return .failed(explanation)
            }
            // A key taken while the crew's is unknown (or different) is a conflict the section reports.
            refreshConflict()
            return .joined
        }
    }

    /// "Use the crew's key": the cloud copy replaces this phone's; the node then needs setting up again.
    func useCrewKey() async {
        guard let context, let cloud = cloudInvite else { return }
        guard case .adoptCloud(let text) = MeshKeyReconcile.decide(local: nil, cloud: cloud, isOwner: context.isOwner) else { return }
        await adopt(text, groupId: context.groupId, secrets: context.secrets, onInvite: context.onInvite)
    }

    /// "Keep mine": nothing changes; this phone stays off the crew's channel until the conflict is resolved.
    func keepMine() { keptMine = true }

    /// "Choose again" after "Keep mine".
    func reconsider() { keptMine = false }

    // MARK: Internals

    /// Upload first, then save: a key the cloud refused (another of the owner's devices minted first) must not stay on
    /// this phone, so the refusal re-reads the cloud and adopts what is there. No answer within the deadline (offline):
    /// the key is saved anyway and the SDK keeps the write queued (`uploadPending`). If that write is refused later, the
    /// cloud shows the other key and the conflict section asks; the local key is never replaced silently.
    private func mint(store: LocationStore, groupId: String, crewName: String, secrets: AppSecrets,
                      onInvite: @MainActor (CrewInvite?) async -> Void) async {
        refusedMintId = nil
        let invite = CrewInvite(crewKey: CrewKey.generate(), crewName: MeshCrewName.forInvite(crewName))
        guard let encoded = try? invite.encoded() else { return }
        let landed: Bool
        upload.start(encoded)
        do {
            landed = try await uploadWithDeadline(encoded, store: store, groupId: groupId)
        } catch {
            if Task.isCancelled { return }
            refusedMintId = MeshKeyReconcile.inviteId(encoded)
            var cloud: String?
            for await first in store.meshKey(groupId: groupId) { cloud = first; break }
            if Task.isCancelled { return }
            if let cloud, MeshKeyReconcile.inviteId(cloud) != refusedMintId {
                noteCloud(cloud)
                await adopt(cloud, groupId: groupId, secrets: secrets, onInvite: onInvite)
            } else {
                problem = MeshWording.explain(error)
            }
            return
        }
        if Task.isCancelled { return }
        // Still queued: its echo is not the cloud's copy, so the cloud is left as last read.
        if landed { noteCloud(encoded) }
        do {
            try await secrets.saveInvite(invite)
        } catch {
            problem = MeshWording.explain(error)
            return
        }
        UserDefaults.standard.set(groupId, forKey: groupKey)
        local = invite
        clearConflict()
        problem = nil
        await onInvite(invite)
    }

    /// The owner's key back into an empty cloud, without holding up the stream loop. At most one write in flight, and
    /// never a key the cloud refused: the cloud then holds another key, and its value arrives as a conflict.
    private func reupload(_ encoded: String, store: LocationStore, groupId: String) {
        guard upload.mayReupload(encoded) else { return }
        upload.start(encoded)                               // now, so the loop's next value can't start a second one
        let started = session
        Task { [weak self] in
            do {
                _ = try await self?.uploadWithDeadline(encoded, store: store, groupId: groupId)
            } catch {
                // Refused in time: nobody else reports it, and `refused` blocks any retry.
                guard let self, context != nil, session == started else { return }
                problem = MeshWording.explain(error)
            }
        }
    }

    /// Writes `meshKey` (after `upload.start`), answering within `CrewModel.saveDeadline`: true when the server took
    /// it, false when it is still queued (`uploadPending` until the server answers). Throws when refused in time. The
    /// write runs on past the deadline and reports its own answer to `upload`.
    private func uploadWithDeadline(_ encoded: String, store: LocationStore, groupId: String) async throws -> Bool {
        let outcome = try await MeshSaveDeadline.race(seconds: CrewModel.saveDeadline) { [weak self] in
            do {
                try await store.setMeshKey(encoded, groupId: groupId)
            } catch {
                await self?.uploadSettled(encoded, landed: false, error: error)
                throw error
            }
            await self?.uploadSettled(encoded, landed: true)
            return true
        }
        guard outcome == .timedOut else { return true }
        upload.timedOut(encoded)
        return false
    }

    /// A write's own answer. After the deadline nobody is waiting on it, so it is recorded here: a landed key that is
    /// this phone's becomes the cloud copy (Firebase sends no new value when a queued write is confirmed unchanged),
    /// and a refusal is shown. An answer in time is the caller's (the mint's catch, the re-upload's catch).
    private func uploadSettled(_ encoded: String, landed: Bool, error: Error? = nil) {
        let late = upload.pending
        switch upload.settled(encoded, landed: landed) {
        case .ignored:
            break
        case .landed:
            // `upload` only ever tracks this phone's own key and `stop()` resets it, so a landed write is our key even
            // when a mint's `local` isn't set yet (it lands while the Keychain save is still running).
            noteCloud(encoded)
        case .refused:
            if late, context != nil, let error { problem = MeshWording.explain(error) }
        }
    }

    private func adopt(_ text: String, groupId: String, secrets: AppSecrets,
                       onInvite: @MainActor (CrewInvite?) async -> Void) async {
        do {
            let invite = try CrewInvite(parsing: text)
            try await secrets.saveInvite(invite)
            UserDefaults.standard.set(groupId, forKey: groupKey)
            local = invite
            clearConflict()
            problem = nil
            await onInvite(invite)
        } catch {
            // The explanation names the kind of problem, never the text.
            problem = MeshWording.explain(error)
        }
    }

    /// Keychain first, then the runtime: the same order as `adopt`, for an invite that is already parsed.
    private func save(_ invite: CrewInvite, context: Context) async throws {
        try await context.secrets.saveInvite(invite)
        UserDefaults.standard.set(context.groupId, forKey: groupKey)
        local = invite
        problem = nil
        await context.onInvite(invite)
    }

    private func noteCloud(_ cloud: String?) {
        cloudInvite = cloud
        cloudKnown = true
        cloudHasKey = !(cloud?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    /// The conflict state after this phone's key changed outside the stream loop (a scan).
    private func refreshConflict() {
        let current: String? = (try? local?.encoded()) ?? nil
        if case .conflict(let mine, let crew) = MeshKeyReconcile.decide(local: current, cloud: cloudInvite, isOwner: isOwner) {
            setConflict(mine: mine, crew: crew)
        } else {
            clearConflict()
        }
    }

    private func setConflict(mine: String, crew: String) {
        keyConflict = true
        conflictIds = ConflictIds(mine: MeshKeyConflict.shortId(mine), crew: MeshKeyConflict.shortId(crew))
    }

    private func clearConflict() {
        keyConflict = false
        conflictIds = nil
        keptMine = false
    }

    private static let notReady = Explanation(title: "The mesh is still starting",
                                              detail: "The crew key can't be changed until the mesh has started.",
                                              advice: ["Try again in a few seconds"])
    private static let minting = Explanation(title: "The crew key is being set up",
                                             detail: "This phone is saving the crew's key right now.",
                                             advice: ["Try again in a few seconds"])
    private static let unreadable = Explanation(title: "That code can't be used",
                                                detail: "The scanned crew key could not be read back.",
                                                advice: ["Ask for the QR code again"])
}
