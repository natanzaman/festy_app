import Foundation

/// What to do when the crew key in the Keychain and the one at `groups/$gid/meshKey` disagree. Pure: the app mints,
/// saves or asks. A different local key is never silently replaced: that would drop this phone off the channel its node
/// is already set up for.
public enum MeshKeyReconcile {
    public enum Outcome: Equatable, Sendable {
        case mint                                   // owner, nothing anywhere: generate and upload
        case adoptCloud(String)                     // no local key: save the cloud invite
        case reupload(String)                       // owner, the cloud lost its copy (or never got it): put this key back
        case keepLocal                              // nothing to change
        case conflict(local: String, cloud: String) // two different keys: the UI has to ask
    }

    public static func decide(local: String?, cloud: String?, isOwner: Bool) -> Outcome {
        let local = normalized(local)
        let cloud = normalized(cloud)
        switch (local, cloud) {
        case (nil, nil): return isOwner ? .mint : .keepLocal
        case (nil, let cloud?): return .adoptCloud(cloud)
        // A member can't write `meshKey`: they keep theirs and wait for the owner's.
        case (let local?, nil): return isOwner ? .reupload(local) : .keepLocal
        case (let local?, let cloud?):
            // Same key, possibly a renamed crew (`n=`): fine. Only the key id decides.
            if inviteId(local) == inviteId(cloud) { return .keepLocal }
            return .conflict(local: local, cloud: cloud)
        }
    }

    /// The `id=` value of a `festymesh://join?v=1&id=<8 hex>&k=…&n=…` invite, by plain text search: `URLComponents`
    /// percent-decodes and can reject an invite it doesn't like, and the key must never be touched. Without an `id`
    /// the whole string stands in, so two malformed invites still compare.
    public static func inviteId(_ invite: String) -> String {
        guard let q = invite.firstIndex(of: "?") else { return invite }
        for part in invite[invite.index(after: q)...].split(separator: "&") where part.hasPrefix("id=") {
            return String(part.dropFirst(3))
        }
        return invite
    }

    private static func normalized(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
}

/// The crew key's upload to `groups/$gid/meshKey`, as the Mesh sheet tells it. An SDK write with no connection neither
/// returns nor fails, and it echoes at once as if it had landed, so only the write's own answer (or the cloud later
/// holding our key, or another one) ends "uploads when you're back online". Keeps key ids only, never an invite.
public struct MeshKeyUpload: Equatable, Sendable {
    /// The key id of the write the SDK still holds (nil: none).
    public private(set) var inFlight: String?
    /// The write missed its deadline and is still queued: the Mesh sheet says so.
    public private(set) var pending = false
    /// Key ids the cloud refused (another of the owner's devices wrote first): never re-uploaded.
    public private(set) var refused: Set<String> = []

    public init() {}

    /// A write of `invite` starts; it is the one the notice follows from now on.
    public mutating func start(_ invite: String) {
        inFlight = MeshKeyReconcile.inviteId(invite)
        pending = false
    }

    /// At most one write in flight, and never one the cloud refused already.
    public func mayReupload(_ invite: String) -> Bool {
        inFlight == nil && !refused.contains(MeshKeyReconcile.inviteId(invite))
    }

    /// The deadline passed: still queued, unless the server answered in the meantime.
    public mutating func timedOut(_ invite: String) {
        if inFlight == MeshKeyReconcile.inviteId(invite) { pending = true }
    }

    /// What a write's answer meant for the followed write.
    public enum Settlement: Equatable, Sendable {
        case ignored    // not the write this follows (an older one, or one from before a reset)
        case landed     // the key is now the cloud's copy
        case refused    // the server refused it; the key is never re-uploaded
    }

    /// The server answered. An answer for a write this no longer follows (an older one, or one from before a reset)
    /// changes nothing. The caller reads `pending` first to tell a late answer (the notice was up) from one in time.
    @discardableResult
    public mutating func settled(_ invite: String, landed: Bool) -> Settlement {
        let id = MeshKeyReconcile.inviteId(invite)
        guard inFlight == id else { return .ignored }
        if !landed { refused.insert(id) }
        inFlight = nil
        pending = false
        return landed ? .landed : .refused
    }

    /// A cloud value after the deadline: our key (it landed) or another (the conflict section takes over) ends the
    /// notice. The echo of the write itself comes before the deadline, so it cannot end a notice that isn't up yet.
    public mutating func cloudChanged(_ cloud: String?) {
        guard pending, let cloud = cloud?.trimmingCharacters(in: .whitespacesAndNewlines), !cloud.isEmpty else { return }
        pending = false
    }
}
