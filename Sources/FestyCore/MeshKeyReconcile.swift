import Foundation

/// What to do when the crew key in the Keychain and the one at `groups/$gid/meshKey` disagree. Pure: the app mints,
/// saves or asks. A different local key is never silently replaced: that would drop this phone off the channel its node
/// is already set up for.
public enum MeshKeyReconcile {
    public enum Outcome: Equatable, Sendable {
        case mint                                   // owner, nothing anywhere: generate and upload
        case adoptCloud(String)                     // no local key: save the cloud invite
        case keepLocal                              // nothing to change (the owner re-uploads if the cloud is empty)
        case conflict(local: String, cloud: String) // two different keys: the UI has to ask
    }

    public static func decide(local: String?, cloud: String?, isOwner: Bool) -> Outcome {
        let local = normalized(local)
        let cloud = normalized(cloud)
        switch (local, cloud) {
        case (nil, nil): return isOwner ? .mint : .keepLocal
        case (nil, let cloud?): return .adoptCloud(cloud)
        case (_?, nil): return .keepLocal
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
