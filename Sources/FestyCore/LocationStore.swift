import Foundation

public struct CrewInfo: Equatable, Sendable {
    public var groupId: String
    public var meta: GroupMeta

    public init(groupId: String, meta: GroupMeta) {
        self.groupId = groupId
        self.meta = meta
    }
}

public extension Notification.Name {
    /// Posted (object: the Error) when a write that was applied locally is later rejected by the server.
    static let festyWriteFailed = Notification.Name("festy.writeFailed")
}

public enum CrewError: Error, Equatable, LocalizedError, Sendable {
    case invalidCode, codeNotFound, codeExpired, notSignedIn, notSupported

    public var errorDescription: String? {
        switch self {
        case .invalidCode: "Codes are 6 characters, letters and numbers."
        case .codeNotFound: "No crew uses that code."
        case .codeExpired: "That code has expired."
        case .notSignedIn: "Not signed in yet."
        case .notSupported: "This store can't do that."
        }
    }
}

/// The storage boundary the rest of the app depends on. Implemented first by
/// `MockLocationStore`, later by a Firebase-backed store.
public protocol LocationStore: Sendable {
    /// My uid if a phone-verified session already exists (an old anonymous session does not count).
    func restoreSession() -> String?
    /// Texts a verification code to an E.164 phone number and returns the verification id.
    func sendPhoneCode(to phone: String) async throws -> String
    /// Completes phone sign-in and returns my uid. An existing anonymous account is upgraded in place, keeping its crew.
    func verifyPhoneCode(_ code: String, verificationID: String) async throws -> String
    /// Marks me offline in the crew, then ends the session.
    func signOut(groupId: String?) async throws
    /// Creates/updates my public profile at users/$uid.
    func saveProfile(_ profile: UserProfile, uid: String) async throws
    /// Streams a user's public profile: the current value, then every change.
    func profiles(uid: String) -> AsyncStream<UserProfile>

    /// The crew I already belong to (v1: one crew at a time), if any.
    func myCrew(uid: String) async -> CrewInfo?
    /// Creates a crew with me as owner and a fresh join code. `eventId` links it to a festival bundle (nil: no festival).
    func createCrew(name: String, uid: String, expiresAt: Int64, eventId: String?) async throws -> CrewInfo
    /// Joins the crew that owns `code`.
    func joinCrew(code: String, uid: String) async throws -> CrewInfo
    /// Leaves the crew and removes my live entry.
    func leaveCrew(groupId: String, uid: String) async throws
    /// The crew's member uids (`groups/$gid/members`): the current set first, then every change. Relayed and mesh
    /// positions for anyone else are dropped.
    func crewMembers(groupId: String) -> AsyncStream<Set<String>>

    /// Marks me online in the crew without touching my last coordinates, so presence doesn't wait for the first GPS fix.
    func announcePresence(groupId: String, sharing: SharingState, foreground: Bool) async throws
    /// Tells the crew whether Festy is open on my screen.
    func setForeground(groupId: String, foreground: Bool) async throws
    /// Streams the crew's pins and meetups, keyed by pin id.
    func pins(groupId: String) -> AsyncStream<[String: Pin]>
    /// Drops a pin (createdBy and createdAt are set by the store) and returns its id.
    func createPin(_ pin: Pin, groupId: String) async throws -> String
    /// Changes a pin's editable fields (kind, title, note, icon, location, meetup time). Its author and creation time stay fixed.
    func updatePin(_ pin: Pin, pinId: String, groupId: String) async throws
    func deletePin(groupId: String, pinId: String) async throws
    /// Streams everyone's going/maybe/here statuses: ref ("pin:<id>") -> uid -> intent.
    func intents(groupId: String) -> AsyncStream<[String: [String: Intent]]>
    /// Sets my status for a pin or venue spot. `at` is when it happened on my phone (a queued offline write lands later
    /// with the true time); nil status writes a `cleared` tombstone rather than deleting, so an older relayed status
    /// can't resurrect it.
    func setIntent(groupId: String, ref: String, status: IntentStatus?, etaAt: Int64?, at: Int64) async throws

    /// Streams the shared crew schedule, keyed by item id.
    func groupPlan(groupId: String) -> AsyncStream<[String: PlanItem]>
    /// Streams everyone's own plans: uid -> item id -> plan.
    func memberPlans(groupId: String) -> AsyncStream<[String: [String: PlanItem]]>
    /// Saves a plan to the crew schedule, or to my own plans when `mine`. A nil `id` creates a new one and returns its id.
    /// createdBy is set on create and kept on edit; updatedAt is set by the store.
    func savePlan(_ item: PlanItem, id: String?, mine: Bool, groupId: String) async throws -> String
    func deletePlan(id: String, mine: Bool, groupId: String) async throws

    // Precise finding with ultra-wideband. The request lives at finds/$gid/$targetUid.
    /// Streams the find request addressed to `targetUid` (nil when there is none). The target watches itself; a requester
    /// watches its target, and must do so after `createFind` has completed.
    func watchFind(groupId: String, targetUid: String) -> AsyncStream<FindRequest?>
    /// Asks `targetUid` to be found; `fromToken` is my base64 discovery token.
    func createFind(groupId: String, targetUid: String, fromToken: String) async throws
    /// The target accepts (with its own token) or declines.
    func answerFind(groupId: String, targetUid: String, accept: Bool, toToken: String?) async throws
    /// Either side ends it: the requester marks it ended and the node is removed.
    func endFind(groupId: String, targetUid: String) async throws

    /// Writes my latest fix to live/$gid/$uid.
    func publish(_ location: LiveLocation, groupId: String) async throws
    /// Streams every crew member's latest fix, keyed by uid.
    func crewLocations(groupId: String) -> AsyncStream<[String: LiveLocation]>

    // LoRa mesh (docs/mesh-integration-plan.md). All streams yield the current value first, then every change.
    /// The crew's `festymesh://` invite at groups/$gid/meshKey (nil: none yet). The owner writes it once; members read it.
    func meshKey(groupId: String) -> AsyncStream<String?>
    func setMeshKey(_ invite: String?, groupId: String) async throws
    /// The owner's per-crew mesh settings (nil: never written, so the global default applies).
    func meshConfig(groupId: String) -> AsyncStream<MeshConfig?>
    func setMeshConfig(_ config: MeshConfig, groupId: String) async throws
    /// config/mesh: the default we set from the console.
    func globalMeshConfig() -> AsyncStream<MeshConfig?>
    /// Who carries which node, keyed by uid.
    func meshNodes(groupId: String) -> AsyncStream<[String: MeshNodeEntry]>
    /// Records (or with nil, deletes) my own node at meshNodes/$gid/$me.
    func setMyMeshNode(nodeNum: UInt32?, groupId: String) async throws
    /// Friends' node positions uploaded by phones with service, keyed by uid.
    func relayedFixes(groupId: String) -> AsyncStream<[String: RelayedFix]>
    /// Uploads a friend's node position (relayedBy and ts are set by the store).
    func publishRelayed(_ fix: RelayedFix, for uid: String, groupId: String) async throws
    /// Status events heard over the mesh and uploaded for their owners: ref -> uid -> intent.
    func relayedIntents(groupId: String) -> AsyncStream<[String: [String: RelayedIntent]]>
    func publishRelayedIntent(_ intent: RelayedIntent, ref: String, for uid: String, groupId: String) async throws
    /// Premade messages, keyed by "$uid_$at".
    func feed(groupId: String) -> AsyncStream<[String: FeedEntry]>
    func publishFeed(_ entry: FeedEntry, key: String, groupId: String) async throws

    /// Whether this phone can reach the backend right now (the current value first, then every change). A relay is
    /// only planned while connected: a queued relay would land stale.
    func connected() -> AsyncStream<Bool>
}

public extension LocationStore {
    /// A crew with no festival.
    func createCrew(name: String, uid: String, expiresAt: Int64) async throws -> CrewInfo {
        try await createCrew(name: name, uid: uid, expiresAt: expiresAt, eventId: nil)
    }

    /// Sets my status as of now.
    func setIntent(groupId: String, ref: String, status: IntentStatus?, etaAt: Int64?) async throws {
        try await setIntent(groupId: groupId, ref: ref, status: status, etaAt: etaAt, at: Int64(Date().timeIntervalSince1970 * 1000))
    }

    /// A store that can't list members ends the stream at once: the reader then never filters.
    func crewMembers(groupId: String) -> AsyncStream<Set<String>> { AsyncStream { $0.finish() } }

    // A store without a mesh behaves as if nothing was ever written: streams end at once, writes are refused.
    func meshKey(groupId: String) -> AsyncStream<String?> { AsyncStream { $0.finish() } }
    func setMeshKey(_ invite: String?, groupId: String) async throws { throw CrewError.notSupported }
    func meshConfig(groupId: String) -> AsyncStream<MeshConfig?> { AsyncStream { $0.finish() } }
    func setMeshConfig(_ config: MeshConfig, groupId: String) async throws { throw CrewError.notSupported }
    func globalMeshConfig() -> AsyncStream<MeshConfig?> { AsyncStream { $0.finish() } }
    func meshNodes(groupId: String) -> AsyncStream<[String: MeshNodeEntry]> { AsyncStream { $0.finish() } }
    func setMyMeshNode(nodeNum: UInt32?, groupId: String) async throws { throw CrewError.notSupported }
    func relayedFixes(groupId: String) -> AsyncStream<[String: RelayedFix]> { AsyncStream { $0.finish() } }
    func publishRelayed(_ fix: RelayedFix, for uid: String, groupId: String) async throws { throw CrewError.notSupported }
    func relayedIntents(groupId: String) -> AsyncStream<[String: [String: RelayedIntent]]> { AsyncStream { $0.finish() } }
    func publishRelayedIntent(_ intent: RelayedIntent, ref: String, for uid: String, groupId: String) async throws { throw CrewError.notSupported }
    func feed(groupId: String) -> AsyncStream<[String: FeedEntry]> { AsyncStream { $0.finish() } }
    func publishFeed(_ entry: FeedEntry, key: String, groupId: String) async throws { throw CrewError.notSupported }

    /// A store that cannot tell is taken as connected; the stream stays open so the reader never falls back to false.
    func connected() -> AsyncStream<Bool> { AsyncStream { $0.yield(true) } }
}
