import Foundation
import FirebaseAuth
import FirebaseDatabase
import FestyCore

enum FestyConfig {
    static let databaseURL = "https://festy-7f7d8-default-rtdb.firebaseio.com"
    /// Crews expire this long after creation until phase 3 ties `expiresAt` to a festival end.
    static let crewTTLms: Int64 = 3 * 24 * 3600 * 1000
}

/// Firebase Realtime Database implementation of `LocationStore`, following festy_schema.md.
final class FirebaseLocationStore: LocationStore, @unchecked Sendable {
    private let db: Database
    private let auth: Auth

    init() {
        db = Database.database(url: FestyConfig.databaseURL)
        db.isPersistenceEnabled = true                        // queue writes while offline
        auth = Auth.auth()
    }

    // MARK: Auth

    func restoreSession() -> String? {
        guard let user = auth.currentUser, !user.isAnonymous else { return nil }
        return user.uid
    }

    func sendPhoneCode(to phone: String) async throws -> String {
        #if targetEnvironment(simulator)
        // Simulators can't receive SMS or run the app check; this only works with the console's fictional test numbers.
        auth.settings?.isAppVerificationDisabledForTesting = true
        #endif
        return try await PhoneAuthProvider.provider(auth: auth).verifyPhoneNumber(phone, uiDelegate: nil)
    }

    func verifyPhoneCode(_ code: String, verificationID: String) async throws -> String {
        let credential = PhoneAuthProvider.provider(auth: auth).credential(withVerificationID: verificationID, verificationCode: code)
        if let user = auth.currentUser, user.isAnonymous {
            do {
                return try await user.link(with: credential).user.uid              // keeps the uid, so the crew survives
            } catch let error as NSError where error.code == AuthErrorCode.credentialAlreadyInUse.rawValue {
                // This number already has an account: sign in to it with the refreshed credential.
                if let fresh = error.userInfo[AuthErrorUserInfoUpdatedCredentialKey] as? AuthCredential {
                    return try await auth.signIn(with: fresh).user.uid
                }
                throw error
            }
        }
        return try await auth.signIn(with: credential).user.uid
    }

    func signOut(groupId: String?) async throws {
        if let uid = auth.currentUser?.uid, let groupId {
            let ref = db.reference(withPath: "live/\(groupId)/\(uid)")
            _ = try? await ref.updateChildValues(["online": false, "lastSeen": ServerValue.timestamp()])
            _ = try? await ref.cancelDisconnectOperations()
        }
        try auth.signOut()
    }

    // MARK: Profiles

    func saveProfile(_ profile: UserProfile, uid: String) async throws {
        let ref = db.reference(withPath: "users/\(uid)")
        let existing = try await ref.child("createdAt").getData()
        var dict: [String: Any] = ["displayName": profile.displayName, "avatarColor": profile.avatarColor]
        if let url = profile.photoURL { dict["photoURL"] = url }
        dict["createdAt"] = existing.exists() ? (existing.value ?? ServerValue.timestamp()) : ServerValue.timestamp()
        try await ref.setValue(dict)
    }

    func profiles(uid: String) -> AsyncStream<UserProfile> {
        // A live listener rather than a one-time read, which can return a stale disk-cached copy.
        AsyncStream { continuation in
            let ref = db.reference(withPath: "users/\(uid)")
            let handle = ref.observe(.value) { snapshot in
                if snapshot.exists(), let value = snapshot.value, let p = Self.decode(UserProfile.self, from: value) {
                    continuation.yield(p)
                }
            }
            continuation.onTermination = { _ in ref.removeObserver(withHandle: handle) }
        }
    }

    // MARK: Crew

    func myCrew(uid: String) async -> CrewInfo? {
        guard let snap = try? await db.reference(withPath: "userGroups/\(uid)").getData(), snap.exists(),
              let groups = snap.value as? [String: Any] else { return nil }
        for gid in groups.keys.sorted() {
            if let meta = await meta(groupId: gid) { return CrewInfo(groupId: gid, meta: meta) }
        }
        return nil
    }

    func createCrew(name: String, uid: String, expiresAt: Int64, eventId: String?) async throws -> CrewInfo {
        let root = db.reference()
        guard let gid = root.child("groups").childByAutoId().key else { throw CrewError.notSignedIn }

        // Codes are readable only by exact key, so uniqueness is checked with a point read.
        var code = JoinCodeGenerator.generate()
        for _ in 0..<5 where try await root.child("joinCodes/\(code)").getData().exists() {
            code = JoinCodeGenerator.generate()
        }

        let now = ServerValue.timestamp()
        var metaFields: [String: Any] = ["name": name, "createdBy": uid, "createdAt": now, "joinCode": code, "expiresAt": expiresAt]
        if let eventId { metaFields["eventId"] = eventId }          // written only when the crew picked a festival
        try await root.updateChildValues([
            "groups/\(gid)/meta": metaFields,
            "groups/\(gid)/members/\(uid)": ["role": "owner", "joinedAt": now],
            "joinCodes/\(code)": ["groupId": gid, "expiresAt": expiresAt],
            "userGroups/\(uid)/\(gid)": true,
        ])
        guard let meta = await meta(groupId: gid) else { throw CrewError.notSignedIn }
        return CrewInfo(groupId: gid, meta: meta)
    }

    func joinCrew(code rawCode: String, uid: String) async throws -> CrewInfo {
        let code = rawCode.trimmingCharacters(in: .whitespaces).uppercased()
        guard JoinCodeGenerator.isValid(code) else { throw CrewError.invalidCode }

        let root = db.reference()
        let snap = try await root.child("joinCodes/\(code)").getData()
        guard snap.exists(), let value = snap.value, let entry = Self.decode(JoinCode.self, from: value) else {
            throw CrewError.codeNotFound
        }
        guard entry.expiresAt > Int64(Date().timeIntervalSince1970 * 1000) else { throw CrewError.codeExpired }

        // Already joined? Re-writing would demote an owner to member.
        // userGroups is readable by me under the rules; the crew's member list is not, until I am in.
        let alreadyIn = try await root.child("userGroups/\(uid)/\(entry.groupId)").getData().exists()
        if !alreadyIn {
            try await root.updateChildValues([
                "groups/\(entry.groupId)/members/\(uid)": ["role": "member", "joinedAt": ServerValue.timestamp(), "joinedWith": code],
                "userGroups/\(uid)/\(entry.groupId)": true,
            ])
        }
        guard let meta = await meta(groupId: entry.groupId) else { throw CrewError.codeNotFound }
        return CrewInfo(groupId: entry.groupId, meta: meta)
    }

    func leaveCrew(groupId: String, uid: String) async throws {
        // A pending onDisconnect write would be denied (and could resurrect a partial entry) once I'm not a member.
        try await db.reference(withPath: "live/\(groupId)/\(uid)").cancelDisconnectOperations()
        // One multi-path delete: membership, my index entry, my live fix, my mesh node and my relayed fix.
        try await db.reference().updateChildValues([
            "groups/\(groupId)/members/\(uid)": NSNull(),
            "userGroups/\(uid)/\(groupId)": NSNull(),
            "live/\(groupId)/\(uid)": NSNull(),
            "meshNodes/\(groupId)/\(uid)": NSNull(),
            "relayed/\(groupId)/\(uid)": NSNull(),        // only the subject may delete a relayed copy, so it goes with me
        ])
    }

    private func meta(groupId: String) async -> GroupMeta? {
        guard let snap = try? await db.reference(withPath: "groups/\(groupId)/meta").getData(), snap.exists(),
              let value = snap.value else { return nil }
        return Self.decode(GroupMeta.self, from: value)
    }

    // MARK: Live location

    func announcePresence(groupId: String, sharing: SharingState, foreground: Bool) async throws {
        guard let uid = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        let ref = db.reference(withPath: "live/\(groupId)/\(uid)")
        // A child update keeps any earlier coordinates; ts is required by the rules on every entry.
        try await ref.updateChildValues(["sharing": sharing.rawValue, "online": true, "foreground": foreground,
                                         "ts": ServerValue.timestamp(), "lastSeen": ServerValue.timestamp()])
        try await ref.onDisconnectUpdateChildValues(["online": false, "foreground": false, "lastSeen": ServerValue.timestamp()])
    }

    func setForeground(groupId: String, foreground: Bool) async throws {
        guard let uid = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        // Only when an entry exists; a child update on a missing node would create one the rules reject.
        let ref = db.reference(withPath: "live/\(groupId)/\(uid)")
        Self.updateWithoutWaiting(ref, ["foreground": foreground])         // fire-and-forget: it may run as the app goes to the background
    }

    func publish(_ location: LiveLocation, groupId: String) async throws {
        guard let uid = auth.currentUser?.uid else { throw URLError(.userAuthenticationRequired) }
        let ref = db.reference(withPath: "live/\(groupId)/\(uid)")

        var dict: [String: Any] = [
            "sharing": location.sharing.rawValue,
            "online": true,
            "ts": ServerValue.timestamp(),
            "lastSeen": ServerValue.timestamp(),
        ]
        // Paused writes carry no coordinates; setValue replaces the node so old lat/lng disappear.
        if location.sharing == .live {
            for (key, value) in [("lat", location.lat), ("lng", location.lng), ("acc", location.acc),
                                 ("heading", location.heading), ("speed", location.speed),
                                 ("battery", location.battery)] {
                if let value { dict[key] = value }
            }
            if let fixTs = location.fixTs { dict["fixTs"] = fixTs }
            if let zone = location.zoneId { dict["zoneId"] = zone }
            if let navTo = location.navTo { dict["navTo"] = navTo }
        }
        if let foreground = location.foreground { dict["foreground"] = foreground }
        try await ref.setValue(dict)
        try await ref.onDisconnectUpdateChildValues(["online": false, "foreground": false, "lastSeen": ServerValue.timestamp()])
    }

    func crewLocations(groupId: String) -> AsyncStream<[String: LiveLocation]> {
        AsyncStream { continuation in
            let ref = db.reference(withPath: "live/\(groupId)")
            let handle = ref.observe(.value) { snapshot in
                var result: [String: LiveLocation] = [:]
                for case let child as DataSnapshot in snapshot.children {
                    if let value = child.value, let loc = Self.decode(LiveLocation.self, from: value) {
                        result[child.key] = loc
                    }
                }
                continuation.yield(result)
            }
            continuation.onTermination = { _ in ref.removeObserver(withHandle: handle) }
        }
    }

    // MARK: Pins and intents

    /// Realtime Database applies a write locally straight away, so listeners (and the UI) update before the
    /// server answers. Waiting for the answer would freeze the screen on a slow or dropped connection; if the
    /// server later refuses the write, tell the app so it can say so.
    private func write(_ ref: DatabaseReference, _ value: Any?) {
        ref.setValue(value) { error, _ in
            guard let error else { return }
            NSLog("[Festy] write to %@ failed: %@", ref.url, error.localizedDescription)
            NotificationCenter.default.post(name: .festyWriteFailed, object: error)
        }
    }

    /// A child update that does not wait for the server. Synchronous on purpose: called from an async method, the
    /// completion form would draw "consider using asynchronous alternative", and the async form would wait.
    private static func updateWithoutWaiting(_ ref: DatabaseReference, _ values: [AnyHashable: Any],
                                             onError: @escaping (Error) -> Void = { _ in }) {
        ref.updateChildValues(values) { error, _ in
            if let error { onError(error) }
        }
    }

    func pins(groupId: String) -> AsyncStream<[String: Pin]> {
        AsyncStream { continuation in
            let ref = db.reference(withPath: "pins/\(groupId)")
            let handle = ref.observe(.value) { snapshot in
                var result: [String: Pin] = [:]
                for case let child as DataSnapshot in snapshot.children {
                    if let value = child.value, let pin = Self.decode(Pin.self, from: value) { result[child.key] = pin }
                }
                continuation.yield(result)
            }
            continuation.onTermination = { _ in ref.removeObserver(withHandle: handle) }
        }
    }

    func createPin(_ pin: Pin, groupId: String) async throws -> String {
        guard let uid = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        let ref = db.reference(withPath: "pins/\(groupId)").childByAutoId()
        guard let id = ref.key else { throw CrewError.notSignedIn }
        var dict: [String: Any] = [
            "kind": pin.kind.rawValue, "title": pin.title, "lat": pin.lat, "lng": pin.lng,
            "createdBy": uid, "createdAt": ServerValue.timestamp(),
        ]
        if let note = pin.note, !note.isEmpty { dict["note"] = note }
        if let icon = pin.icon { dict["icon"] = icon }
        if let anchor = pin.anchorRef { dict["anchorRef"] = anchor }
        if let meetAt = pin.meetAt { dict["meetAt"] = meetAt }
        if let expires = pin.expiresAt { dict["expiresAt"] = expires }
        write(ref, dict)              // applied locally at once; the server confirms in the background
        return id
    }

    func updatePin(_ pin: Pin, pinId: String, groupId: String) async throws {
        // Only the editable fields are sent; createdBy and createdAt are immutable under the rules. NSNull clears a field.
        let fields: [String: Any] = [
            "kind": pin.kind.rawValue, "title": pin.title, "lat": pin.lat, "lng": pin.lng,
            "note": (pin.note?.isEmpty == false ? pin.note! : NSNull()) as Any,
            "icon": pin.icon ?? NSNull(),
            "meetAt": pin.meetAt ?? NSNull(),
        ]
        Self.updateWithoutWaiting(db.reference(withPath: "pins/\(groupId)/\(pinId)"), fields) { error in
            NSLog("[Festy] pin update failed: %@", error.localizedDescription)
            NotificationCenter.default.post(name: .festyWriteFailed, object: error)
        }
    }

    func deletePin(groupId: String, pinId: String) async throws {
        write(db.reference(withPath: "pins/\(groupId)/\(pinId)"), nil)
    }

    func intents(groupId: String) -> AsyncStream<[String: [String: Intent]]> {
        AsyncStream { continuation in
            let ref = db.reference(withPath: "intents/\(groupId)")
            let handle = ref.observe(.value) { snapshot in
                var result: [String: [String: Intent]] = [:]
                for case let byRef as DataSnapshot in snapshot.children {
                    for case let byUser as DataSnapshot in byRef.children {
                        if let value = byUser.value, let intent = Self.decode(Intent.self, from: value) {
                            result[byRef.key, default: [:]][byUser.key] = intent
                        }
                    }
                }
                continuation.yield(result)
            }
            continuation.onTermination = { _ in ref.removeObserver(withHandle: handle) }
        }
    }

    func setIntent(groupId: String, ref: String, status: IntentStatus?, etaAt: Int64?, at: Int64) async throws {
        guard let uid = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        let node = db.reference(withPath: "intents/\(groupId)/\(ref)/\(uid)")
        // Clearing leaves a tombstone with its time, so a status relayed over the mesh earlier can't bring it back.
        var dict: [String: Any] = ["status": (status ?? .cleared).rawValue, "at": at, "updatedAt": ServerValue.timestamp()]
        if status != nil, let etaAt { dict["etaAt"] = etaAt }
        write(node, dict)
    }

    // MARK: Connectivity

    /// The SDK's own view of the socket: false while offline or still connecting at launch.
    func connected() -> AsyncStream<Bool> {
        observe(".info/connected") { ($0.value as? Bool) ?? false }
    }

    // MARK: Mesh

    /// Mesh writes are best effort: losing a relay race (`PERMISSION_DENIED` on a stale `fixTs`) or a rule refusal
    /// must not pop "Couldn't save that" on screen, so this only logs.
    private func quietWrite(_ ref: DatabaseReference, _ value: Any?) {
        ref.setValue(value) { error, _ in
            if let error { NSLog("[Festy] mesh write to %@ failed: %@", ref.url, error.localizedDescription) }
        }
    }

    /// An awaited write for the owner-only mesh settings: the caller (the mint flow) must know when it was refused
    /// or failed, so the SDK error is rethrown. The completion fires once the server answers.
    private func throwingWrite(_ ref: DatabaseReference, _ value: Any?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ref.setValue(value) { error, _ in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    /// One listener per stream; a refused read ends the stream rather than hanging it.
    private func observe<T>(_ path: String, _ transform: @escaping (DataSnapshot) -> T) -> AsyncStream<T> {
        observe(db.reference(withPath: path), transform)
    }

    private func observe<T>(_ ref: DatabaseQuery, _ transform: @escaping (DataSnapshot) -> T) -> AsyncStream<T> {
        AsyncStream { continuation in
            let handle = ref.observe(.value, with: { continuation.yield(transform($0)) },
                                     withCancel: { _ in continuation.finish() })
            continuation.onTermination = { _ in ref.removeObserver(withHandle: handle) }
        }
    }

    private static func decodeChildren<T: Decodable>(_ type: T.Type, of snapshot: DataSnapshot) -> [String: T] {
        var result: [String: T] = [:]
        for case let child as DataSnapshot in snapshot.children {
            if let value = child.value, let item = decode(T.self, from: value) { result[child.key] = item }
        }
        return result
    }

    /// The keys of `groups/$gid/members` (members may read it).
    func crewMembers(groupId: String) -> AsyncStream<Set<String>> {
        observe("groups/\(groupId)/members") { snapshot in
            var uids = Set<String>()
            for case let child as DataSnapshot in snapshot.children { uids.insert(child.key) }
            return uids
        }
    }

    func meshKey(groupId: String) -> AsyncStream<String?> {
        observe("groups/\(groupId)/meshKey") { $0.value as? String }
    }

    func setMeshKey(_ invite: String?, groupId: String) async throws {
        try await throwingWrite(db.reference(withPath: "groups/\(groupId)/meshKey"), invite)
    }

    func meshConfig(groupId: String) -> AsyncStream<MeshConfig?> {
        observe("groups/\(groupId)/meshConfig") { $0.value.flatMap { Self.decode(MeshConfig.self, from: $0) } }
    }

    func setMeshConfig(_ config: MeshConfig, groupId: String) async throws {
        var dict: [String: Any] = ["enabled": config.enabled, "chat": config.chat.rawValue, "relay": config.relay,
                                   "updatedAt": ServerValue.timestamp()]
        if let premade = config.premade {                      // premade/$code: true, as the rules validate it
            dict["premade"] = Dictionary(uniqueKeysWithValues: premade.map { (String($0), true) })
        }
        try await throwingWrite(db.reference(withPath: "groups/\(groupId)/meshConfig"), dict)
    }

    func globalMeshConfig() -> AsyncStream<MeshConfig?> {
        observe("config/mesh") { $0.value.flatMap { Self.decode(MeshConfig.self, from: $0) } }
    }

    func meshNodes(groupId: String) -> AsyncStream<[String: MeshNodeEntry]> {
        observe("meshNodes/\(groupId)") { Self.decodeChildren(MeshNodeEntry.self, of: $0) }
    }

    func setMyMeshNode(nodeNum: UInt32?, groupId: String) async throws {
        guard let uid = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        let node = db.reference(withPath: "meshNodes/\(groupId)/\(uid)")
        guard let nodeNum else { quietWrite(node, nil); return }
        quietWrite(node, ["nodeNum": nodeNum, "updatedAt": ServerValue.timestamp()] as [String: Any])
    }

    func relayedFixes(groupId: String) -> AsyncStream<[String: RelayedFix]> {
        observe("relayed/\(groupId)") { Self.decodeChildren(RelayedFix.self, of: $0) }
    }

    func publishRelayed(_ fix: RelayedFix, for uid: String, groupId: String) async throws {
        guard let me = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        var dict: [String: Any] = ["lat": fix.lat, "lng": fix.lng, "fixTs": fix.fixTs, "src": fix.src,
                                   "relayedBy": me, "ts": ServerValue.timestamp()]
        if let acc = fix.acc { dict["acc"] = acc }
        quietWrite(db.reference(withPath: "relayed/\(groupId)/\(uid)"), dict)
    }

    func relayedIntents(groupId: String) -> AsyncStream<[String: [String: RelayedIntent]]> {
        observe("relayedIntents/\(groupId)") { snapshot in
            var result: [String: [String: RelayedIntent]] = [:]
            for case let byRef as DataSnapshot in snapshot.children {
                let byUid = Self.decodeChildren(RelayedIntent.self, of: byRef)
                if !byUid.isEmpty { result[byRef.key] = byUid }
            }
            return result
        }
    }

    func publishRelayedIntent(_ intent: RelayedIntent, ref: String, for uid: String, groupId: String) async throws {
        guard let me = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        var dict: [String: Any] = ["status": intent.status.rawValue, "at": intent.at, "relayedBy": me, "ts": ServerValue.timestamp()]
        if let etaAt = intent.etaAt { dict["etaAt"] = etaAt }
        quietWrite(db.reference(withPath: "relayedIntents/\(groupId)/\(ref)/\(uid)"), dict)
    }

    func feed(groupId: String) -> AsyncStream<[String: FeedEntry]> {
        // `feed/` is create-only and never pruned: read only the newest 200 (the UI's cap) by key, which sorts by uid
        // then `at`; close enough for a crew feed, and the whole node is never downloaded on every change.
        observe(db.reference(withPath: "feed/\(groupId)").queryLimited(toLast: 200)) { Self.decodeChildren(FeedEntry.self, of: $0) }
    }

    func publishFeed(_ entry: FeedEntry, key: String, groupId: String) async throws {
        guard let me = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        var dict: [String: Any] = ["uid": entry.uid, "code": entry.code, "at": entry.at, "relayedBy": me, "ts": ServerValue.timestamp()]
        if let ref = entry.ref { dict["ref"] = ref }
        quietWrite(db.reference(withPath: "feed/\(groupId)/\(key)"), dict)
    }

    // MARK: Precise finding

    func watchFind(groupId: String, targetUid: String) -> AsyncStream<FindRequest?> {
        AsyncStream { continuation in
            let ref = db.reference(withPath: "finds/\(groupId)/\(targetUid)")
            let handle = ref.observe(.value, with: { snapshot in
                if snapshot.exists(), let value = snapshot.value, let request = Self.decode(FindRequest.self, from: value) {
                    continuation.yield(request)
                } else {
                    continuation.yield(nil)
                }
            }, withCancel: { _ in continuation.finish() })          // e.g. the rules refused the read
            continuation.onTermination = { _ in ref.removeObserver(withHandle: handle) }
        }
    }

    func createFind(groupId: String, targetUid: String, fromToken: String) async throws {
        guard let uid = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        let node = db.reference(withPath: "finds/\(groupId)/\(targetUid)")
        _ = try? await node.removeValue()                          // clears one of mine left over; someone else's stays and blocks us
        try await node.setValue(["from": uid, "status": FindStatus.requested.rawValue,
                                 "fromToken": fromToken, "updatedAt": ServerValue.timestamp()] as [String: Any])
    }

    func answerFind(groupId: String, targetUid: String, accept: Bool, toToken: String?) async throws {
        var fields: [String: Any] = ["status": (accept ? FindStatus.accepted : FindStatus.declined).rawValue,
                                     "updatedAt": ServerValue.timestamp()]
        if accept, let toToken { fields["toToken"] = toToken }
        try await db.reference(withPath: "finds/\(groupId)/\(targetUid)").updateChildValues(fields)
    }

    func endFind(groupId: String, targetUid: String) async throws {
        write(db.reference(withPath: "finds/\(groupId)/\(targetUid)"), nil)
    }

    // MARK: Schedule

    func groupPlan(groupId: String) -> AsyncStream<[String: PlanItem]> {
        AsyncStream { continuation in
            let ref = db.reference(withPath: "groupPlan/\(groupId)")
            let handle = ref.observe(.value) { snapshot in
                var result: [String: PlanItem] = [:]
                for case let child as DataSnapshot in snapshot.children {
                    if let value = child.value, let item = Self.decode(PlanItem.self, from: value) { result[child.key] = item }
                }
                continuation.yield(result)
            }
            continuation.onTermination = { _ in ref.removeObserver(withHandle: handle) }
        }
    }

    func memberPlans(groupId: String) -> AsyncStream<[String: [String: PlanItem]]> {
        AsyncStream { continuation in
            let ref = db.reference(withPath: "memberPlans/\(groupId)")
            let handle = ref.observe(.value) { snapshot in
                var result: [String: [String: PlanItem]] = [:]
                for case let byUser as DataSnapshot in snapshot.children {
                    for case let child as DataSnapshot in byUser.children {
                        if let value = child.value, let item = Self.decode(PlanItem.self, from: value) {
                            result[byUser.key, default: [:]][child.key] = item
                        }
                    }
                }
                continuation.yield(result)
            }
            continuation.onTermination = { _ in ref.removeObserver(withHandle: handle) }
        }
    }

    func savePlan(_ item: PlanItem, id: String?, mine: Bool, groupId: String) async throws -> String {
        guard let uid = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        let parent = db.reference(withPath: mine ? "memberPlans/\(groupId)/\(uid)" : "groupPlan/\(groupId)")
        let node = id.map { parent.child($0) } ?? parent.childByAutoId()
        guard let planId = node.key else { throw CrewError.notSignedIn }
        // The author is set on create and kept on edit; on my own plans it is always me.
        let author = mine || id == nil ? uid : item.createdBy
        var dict: [String: Any] = ["title": item.title, "startAt": item.startAt, "createdBy": author,
                                   "updatedAt": ServerValue.timestamp()]
        if let endAt = item.endAt { dict["endAt"] = endAt }
        if let target = item.targetRef { dict["targetRef"] = target }
        if let setId = item.setId { dict["setId"] = setId }
        write(node, dict)
        return planId
    }

    func deletePlan(id: String, mine: Bool, groupId: String) async throws {
        guard let uid = auth.currentUser?.uid else { throw CrewError.notSignedIn }
        write(db.reference(withPath: mine ? "memberPlans/\(groupId)/\(uid)/\(id)" : "groupPlan/\(groupId)/\(id)"), nil)
    }

    // MARK: Decoding

    private static func decode<T: Decodable>(_ type: T.Type, from value: Any) -> T? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
