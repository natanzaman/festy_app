import Foundation

/// The owner's edit of `groups/$gid/meshConfig` in the settings screen. The premade subset is held expanded (every
/// checked code), because `MeshConfig.premade == nil` means "all" and the screen shows each line with its checkmark.
public struct MeshConfigEdit: Equatable, Sendable {
    public var enabled: Bool
    public var chat: ChatLevel
    public var relay: Bool
    /// The checked codes. Codes from a newer catalogue that this build can't show are kept as they were.
    public private(set) var premade: Set<Int>
    public let catalogue: PremadeCatalogue

    public init(_ config: MeshConfig, catalogue: PremadeCatalogue = .starter) {
        enabled = config.enabled
        chat = config.chat
        relay = config.relay
        premade = config.premade ?? Set(catalogue.all.map(\.code))
        self.catalogue = catalogue
    }

    public func isChecked(_ code: Int) -> Bool { premade.contains(code) }

    public mutating func toggle(_ code: Int) {
        if premade.contains(code) { premade.remove(code) } else { premade.insert(code) }
    }

    /// The rules want at least one `premade/$code`, and an empty set would read back as "all": one line must stay on.
    public var canSave: Bool { premade.contains { code in catalogue.all.contains { $0.code == code } } }

    /// What Save writes. Every line checked is written as nil ("all"), so a later catalogue's new lines are allowed
    /// too; `updatedAt` is the server's to stamp.
    public var config: MeshConfig {
        let all = Set(catalogue.all.map(\.code))
        return MeshConfig(enabled: enabled, chat: chat, relay: relay, premade: all.isSubset(of: premade) ? nil : premade, updatedAt: 0)
    }

    /// Whether Save would change anything compared with `current` (its `updatedAt` aside).
    public func isChanged(from current: MeshConfig) -> Bool {
        config != MeshConfigEdit(current, catalogue: catalogue).config
    }
}

/// What a scanned crew-key QR does on this phone. `MeshKeyReconcile` stays the judge of whether two invites are the
/// same key; this only adds the rules of the scan path (the owner's key defines the crew, an unknown crew key needs a
/// confirm).
public enum MeshKeyScan {
    public enum Outcome: Equatable, Sendable {
        case adopt              // the scan is the crew's key online, or no key here and none known online: save it and attach
        case alreadyJoined      // the same key as this phone's
        case confirmReplace     // a different key and the crew's key is not known here: ask before replacing
        case ownerKeeps         // the owner's key is the crew's: a scan never replaces it
        case notCrewKey         // the crew's key online is not the scanned one
    }

    /// `cloud`: the crew's invite at `groups/$gid/meshKey` as last read, nil when unknown or empty.
    public static func decide(scanned: String, local: String?, cloud: String?, isOwner: Bool) -> Outcome {
        guard let local = nonEmpty(local) else {
            // Nothing here to replace, but a known crew key still decides: a different key is some other crew's.
            if let cloud = nonEmpty(cloud), MeshKeyReconcile.inviteId(cloud) != MeshKeyReconcile.inviteId(scanned) { return .notCrewKey }
            return .adopt
        }
        if MeshKeyReconcile.inviteId(scanned) == MeshKeyReconcile.inviteId(local) { return .alreadyJoined }
        if isOwner { return .ownerKeeps }
        guard let cloud = nonEmpty(cloud) else { return .confirmReplace }
        // The scan in the "local" seat: the same key as the cloud's is nothing to reconcile, so it is the crew's key.
        if case .keepLocal = MeshKeyReconcile.decide(local: scanned, cloud: cloud, isOwner: false) { return .adopt }
        return .notCrewKey
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
}

/// The choices the conflict section offers when this phone's key is not the crew's.
public enum MeshKeyConflict {
    public enum Option: Equatable, Sendable { case useCrewKey, keepMine }

    /// `groups/$gid/meshKey` is create-once, and a conflict needs a cloud key: an owner who wants this phone's key to
    /// be the crew's deletes the cloud's in the console first (`ownerMustDeleteFirst`), then the phone uploads its own.
    public static func options(isOwner: Bool, cloudHasKey: Bool) -> [Option] {
        cloudHasKey ? [.useCrewKey, .keepMine] : [.keepMine]
    }

    public static func ownerMustDeleteFirst(isOwner: Bool, cloudHasKey: Bool) -> Bool { isOwner && cloudHasKey }

    /// The first four hex digits of an invite's `id=`, enough to tell two keys apart on screen; never any of the key.
    /// "?" when the invite has no well-formed id (the fallback of `inviteId` is the whole text, which must not show).
    public static func shortId(_ invite: String) -> String {
        let id = MeshKeyReconcile.inviteId(invite)
        guard id != invite, id.count == 8, id.allSatisfy({ $0.isHexDigit }) else { return "?" }
        return String(id.prefix(4))
    }
}

/// The settings Save against a deadline. An SDK write with no connection neither returns nor fails (it stays queued
/// and goes out when the phone is back online), and it ignores cancellation, so a task group would wait for it
/// forever: the operation runs on its own and whichever of it and the timer answers first wins. A late refusal is
/// the operation's own to report.
public enum MeshSaveDeadline {
    public enum Outcome<T: Sendable & Equatable>: Equatable, Sendable {
        case finished(T)
        case timedOut
    }

    public static func race<T: Sendable & Equatable>(seconds: Double,
                                                     _ operation: @escaping @Sendable () async throws -> T) async throws -> Outcome<T> {
        let once = Once()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Outcome<T>, Error>) in
            let timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                guard !Task.isCancelled, once.claim() else { return }
                continuation.resume(returning: .timedOut)
            }
            Task {
                let result: Result<Outcome<T>, Error>
                do { result = .success(.finished(try await operation())) } catch { result = .failure(error) }
                timer.cancel()
                guard once.claim() else { return }
                continuation.resume(with: result)
            }
        }
    }

    /// The first `claim` wins; the continuation must be resumed exactly once.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool { lock.withLock { defer { claimed = true }; return !claimed } }
    }
}
