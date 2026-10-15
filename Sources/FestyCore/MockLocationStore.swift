import Foundation

/// In-memory `LocationStore` that keeps the schema's live/$gid/$uid entries and
/// simulates a few friends walking around, so the app runs with no backend.
public final class MockLocationStore: LocationStore, @unchecked Sendable {
    public struct Friend: Sendable {
        public let uid: String
        public let name: String
        public let colorHex: String
        fileprivate var lat: Double
        fileprivate var lng: Double
        fileprivate var heading: Double
    }

    private let lock = NSLock()
    private var live: [String: [String: LiveLocation]] = [:]          // gid -> uid -> fix
    private var continuations: [String: [UUID: AsyncStream<[String: LiveLocation]>.Continuation]] = [:]
    private var friends: [Friend]
    private var pinsByGroup: [String: [String: Pin]] = [:]
    private var intentsByGroup: [String: [String: [String: Intent]]] = [:]
    private var pinWatchers: [String: [UUID: AsyncStream<[String: Pin]>.Continuation]] = [:]
    private var intentWatchers: [String: [UUID: AsyncStream<[String: [String: Intent]]>.Continuation]] = [:]
    private var groupPlanFeeds: [String: Feed<[String: PlanItem]>] = [:]
    private var memberPlanFeeds: [String: Feed<[String: [String: PlanItem]]>] = [:]
    private var meshKeyFeeds: [String: Feed<String?>] = [:]
    private var meshConfigFeeds: [String: Feed<MeshConfig?>] = [:]
    private let globalMeshConfigFeed = Feed<MeshConfig?>(nil)
    private var meshNodeFeeds: [String: Feed<[String: MeshNodeEntry]>] = [:]
    private var relayedFeeds: [String: Feed<[String: RelayedFix]>] = [:]
    private var relayedIntentFeeds: [String: Feed<[String: [String: RelayedIntent]]>] = [:]
    private var feedFeeds: [String: Feed<[String: FeedEntry]>] = [:]
    private let connectedFeed = Feed<Bool>(true)
    private var connectedNow = true
    private var crewsById: [String: (meta: GroupMeta, members: Set<String>)] = [:]
    private var memberFeeds: [String: Feed<Set<String>>] = [:]
    private var simulation: Task<Void, Never>?
    private let now: @Sendable () -> Int64
    private let center: (lat: Double, lng: Double)

    public static let defaultFriends: [(uid: String, name: String, color: String)] = [
        ("friend-ava", "Ava", "#FF6B6B"),
        ("friend-milo", "Milo", "#4ECDC4"),
        ("friend-zoe", "Zoe", "#FFD93D"),
    ]

    /// - Parameters:
    ///   - center: where the simulated friends start (lat, lng).
    ///   - now: clock in ms since epoch; injectable for tests.
    public init(center: (lat: Double, lng: Double) = (37.7694, -122.4862),
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.now = now
        self.center = center
        self.friends = Self.defaultFriends.enumerated().map { i, f in
            Friend(uid: f.uid, name: f.name, colorHex: f.color,
                   lat: center.lat + Double(i - 1) * 0.0008,
                   lng: center.lng + Double(i) * 0.0006,
                   heading: Double(i) * 120)
        }
    }

    public var friendProfiles: [String: UserProfile] {
        Dictionary(uniqueKeysWithValues: friends.map {
            ($0.uid, UserProfile(displayName: $0.name, avatarColor: $0.colorHex, createdAt: now()))
        })
    }

    // MARK: LocationStore

    public func restoreSession() -> String? { Self.meUid }
    public func sendPhoneCode(to phone: String) async throws -> String { "mock-verification" }
    public func verifyPhoneCode(_ code: String, verificationID: String) async throws -> String { Self.meUid }
    public func signOut(groupId: String?) async throws {}

    public func saveProfile(_ profile: UserProfile, uid: String) async throws {}

    public func profiles(uid: String) -> AsyncStream<UserProfile> {
        let friend = lock.withLock { friends.first(where: { $0.uid == uid }) }
        return AsyncStream { continuation in
            if let f = friend {
                continuation.yield(UserProfile(displayName: f.name, avatarColor: f.colorHex, createdAt: now()))
            }
            continuation.finish()
        }
    }

    public func pins(groupId: String) -> AsyncStream<[String: Pin]> {
        AsyncStream { continuation in
            let id = UUID()
            let snapshot = lock.withLock { () -> [String: Pin] in
                pinWatchers[groupId, default: [:]][id] = continuation
                return pinsByGroup[groupId] ?? [:]
            }
            continuation.yield(snapshot)
            continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.pinWatchers[groupId]?[id] = nil } }
        }
    }

    public func createPin(_ pin: Pin, groupId: String) async throws -> String {
        var pin = pin
        pin.createdBy = Self.meUid
        pin.createdAt = now()
        let id = UUID().uuidString
        let (snapshot, targets) = lock.withLock { () -> ([String: Pin], [AsyncStream<[String: Pin]>.Continuation]) in
            pinsByGroup[groupId, default: [:]][id] = pin
            return (pinsByGroup[groupId] ?? [:], Array((pinWatchers[groupId] ?? [:]).values))
        }
        targets.forEach { $0.yield(snapshot) }
        return id
    }

    public func updatePin(_ pin: Pin, pinId: String, groupId: String) async throws {
        let (snapshot, targets) = lock.withLock { () -> ([String: Pin], [AsyncStream<[String: Pin]>.Continuation]) in
            if var existing = pinsByGroup[groupId]?[pinId] {
                existing.kind = pin.kind; existing.title = pin.title; existing.note = pin.note; existing.icon = pin.icon
                existing.lat = pin.lat; existing.lng = pin.lng; existing.meetAt = pin.meetAt
                pinsByGroup[groupId]?[pinId] = existing
            }
            return (pinsByGroup[groupId] ?? [:], Array((pinWatchers[groupId] ?? [:]).values))
        }
        targets.forEach { $0.yield(snapshot) }
    }

    public func deletePin(groupId: String, pinId: String) async throws {
        let (snapshot, targets) = lock.withLock { () -> ([String: Pin], [AsyncStream<[String: Pin]>.Continuation]) in
            pinsByGroup[groupId]?[pinId] = nil
            return (pinsByGroup[groupId] ?? [:], Array((pinWatchers[groupId] ?? [:]).values))
        }
        targets.forEach { $0.yield(snapshot) }
    }

    public func intents(groupId: String) -> AsyncStream<[String: [String: Intent]]> {
        AsyncStream { continuation in
            let id = UUID()
            let snapshot = lock.withLock { () -> [String: [String: Intent]] in
                intentWatchers[groupId, default: [:]][id] = continuation
                return intentsByGroup[groupId] ?? [:]
            }
            continuation.yield(snapshot)
            continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.intentWatchers[groupId]?[id] = nil } }
        }
    }

    public func setIntent(groupId: String, ref: String, status: IntentStatus?, etaAt: Int64?, at: Int64) async throws {
        let t = now()
        // Clearing leaves a tombstone, as the database does, so the time of the clear survives for reconciliation.
        let intent = Intent(status: status ?? .cleared, etaAt: status == nil ? nil : etaAt, updatedAt: t, at: at)
        let (snapshot, targets) = lock.withLock { () -> ([String: [String: Intent]], [AsyncStream<[String: [String: Intent]]>.Continuation]) in
            intentsByGroup[groupId, default: [:]][ref, default: [:]][Self.meUid] = intent
            return (intentsByGroup[groupId] ?? [:], Array((intentWatchers[groupId] ?? [:]).values))
        }
        targets.forEach { $0.yield(snapshot) }
    }

    private func groupFeed(_ gid: String) -> Feed<[String: PlanItem]> {
        lock.withLock { groupPlanFeeds[gid] ?? { let f = Feed<[String: PlanItem]>([:]); groupPlanFeeds[gid] = f; return f }() }
    }

    private func memberFeed(_ gid: String) -> Feed<[String: [String: PlanItem]]> {
        lock.withLock { memberPlanFeeds[gid] ?? { let f = Feed<[String: [String: PlanItem]]>([:]); memberPlanFeeds[gid] = f; return f }() }
    }

    /// For demos and tests: puts plans straight onto a simulated friend's schedule (they can't write their own).
    public func seedMemberPlans(groupId: String, member uid: String, _ plans: [String: PlanItem]) {
        memberFeed(groupId).mutate { $0[uid, default: [:]].merge(plans) { _, new in new } }
    }

    /// For demos and tests: puts plans on the shared crew schedule.
    public func seedCrewPlans(groupId: String, _ plans: [String: PlanItem]) {
        groupFeed(groupId).mutate { $0.merge(plans) { _, new in new } }
    }

    public func groupPlan(groupId: String) -> AsyncStream<[String: PlanItem]> { groupFeed(groupId).stream() }
    public func memberPlans(groupId: String) -> AsyncStream<[String: [String: PlanItem]]> { memberFeed(groupId).stream() }

    public func savePlan(_ item: PlanItem, id: String?, mine: Bool, groupId: String) async throws -> String {
        let planId = id ?? UUID().uuidString
        var plan = item
        plan.updatedAt = now()
        if id == nil { plan.createdBy = Self.meUid }
        if mine {
            memberFeed(groupId).mutate { $0[Self.meUid, default: [:]][planId] = plan }
        } else {
            groupFeed(groupId).mutate { $0[planId] = plan }
        }
        return planId
    }

    public func deletePlan(id: String, mine: Bool, groupId: String) async throws {
        if mine { memberFeed(groupId).mutate { $0[Self.meUid]?[id] = nil } }
        else { groupFeed(groupId).mutate { $0[id] = nil } }
    }

    // Crews live in memory only; a fresh launch starts with none.
    public func myCrew(uid: String) async -> CrewInfo? {
        lock.withLock { crewsById.first(where: { $0.value.members.contains(uid) }).map { CrewInfo(groupId: $0.key, meta: $0.value.meta) } }
    }

    public func createCrew(name: String, uid: String, expiresAt: Int64, eventId: String?) async throws -> CrewInfo {
        let code = JoinCodeGenerator.generate()
        let gid = UUID().uuidString
        let meta = GroupMeta(name: name, createdBy: uid, createdAt: now(), joinCode: code, eventId: eventId, expiresAt: expiresAt)
        lock.withLock { crewsById[gid] = (meta, [uid]) }
        refreshMembers()
        return CrewInfo(groupId: gid, meta: meta)
    }

    public func joinCrew(code: String, uid: String) async throws -> CrewInfo {
        let code = code.trimmingCharacters(in: .whitespaces).uppercased()
        guard JoinCodeGenerator.isValid(code) else { throw CrewError.invalidCode }
        let nowMs = now()
        let info = try lock.withLock {
            guard let (gid, crew) = crewsById.first(where: { $0.value.meta.joinCode == code }) else { throw CrewError.codeNotFound }
            guard crew.meta.expiresAt > nowMs else { throw CrewError.codeExpired }
            crewsById[gid]?.members.insert(uid)
            return CrewInfo(groupId: gid, meta: crew.meta)
        }
        refreshMembers()
        return info
    }

    public func leaveCrew(groupId: String, uid: String) async throws {
        lock.withLock { _ = crewsById[groupId]?.members.remove(uid) }
        refreshMembers()
        lock.withLock { _ = live[groupId]?.removeValue(forKey: uid) }
        meshNodeFeed(groupId).mutate { $0[uid] = nil }
    }

    public func setForeground(groupId: String, foreground: Bool) async throws {
        let existing = lock.withLock { live[groupId]?[Self.meUid] }
        guard var loc = existing else { return }
        loc.foreground = foreground
        write(loc, uid: Self.meUid, groupId: groupId)
    }

    // Ultra-wideband needs two real phones, so the mock never has a find request.
    public func watchFind(groupId: String, targetUid: String) -> AsyncStream<FindRequest?> {
        AsyncStream { $0.yield(nil) }
    }
    public func createFind(groupId: String, targetUid: String, fromToken: String) async throws {}
    public func answerFind(groupId: String, targetUid: String, accept: Bool, toToken: String?) async throws {}
    public func endFind(groupId: String, targetUid: String) async throws {}

    public func announcePresence(groupId: String, sharing: SharingState, foreground: Bool) async throws {
        let existing = lock.withLock { live[groupId]?[Self.meUid] }
        var loc = existing ?? LiveLocation()
        loc.sharing = sharing
        loc.foreground = foreground
        loc.online = true
        loc.lastSeen = now()
        write(loc, uid: Self.meUid, groupId: groupId)
    }

    public func publish(_ location: LiveLocation, groupId: String) async throws {
        write(location, uid: Self.meUid, groupId: groupId)
    }

    public func crewLocations(groupId: String) -> AsyncStream<[String: LiveLocation]> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock()
            continuations[groupId, default: [:]][id] = continuation
            let snapshot = live[groupId] ?? [:]
            lock.unlock()
            continuation.yield(snapshot)
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.continuations[groupId]?[id] = nil
                self.lock.unlock()
            }
        }
    }

    // MARK: Mesh

    private func feed<V>(_ gid: String, in table: inout [String: Feed<V>], initial: V) -> Feed<V> {
        if let f = table[gid] { return f }
        let f = Feed<V>(initial); table[gid] = f; return f
    }
    private func meshKeyFeed(_ gid: String) -> Feed<String?> { lock.withLock { feed(gid, in: &meshKeyFeeds, initial: nil) } }
    private func meshConfigFeed(_ gid: String) -> Feed<MeshConfig?> { lock.withLock { feed(gid, in: &meshConfigFeeds, initial: nil) } }
    private func meshNodeFeed(_ gid: String) -> Feed<[String: MeshNodeEntry]> { lock.withLock { feed(gid, in: &meshNodeFeeds, initial: [:]) } }
    private func relayedFeed(_ gid: String) -> Feed<[String: RelayedFix]> { lock.withLock { feed(gid, in: &relayedFeeds, initial: [:]) } }
    private func relayedIntentFeed(_ gid: String) -> Feed<[String: [String: RelayedIntent]]> { lock.withLock { feed(gid, in: &relayedIntentFeeds, initial: [:]) } }
    private func feedFeed(_ gid: String) -> Feed<[String: FeedEntry]> { lock.withLock { feed(gid, in: &feedFeeds, initial: [:]) } }

    public func meshKey(groupId: String) -> AsyncStream<String?> { meshKeyFeed(groupId).stream() }
    public func setMeshKey(_ invite: String?, groupId: String) async throws { meshKeyFeed(groupId).mutate { $0 = invite } }

    public func meshConfig(groupId: String) -> AsyncStream<MeshConfig?> { meshConfigFeed(groupId).stream() }
    public func setMeshConfig(_ config: MeshConfig, groupId: String) async throws {
        var stamped = config
        stamped.updatedAt = now()
        meshConfigFeed(groupId).mutate { $0 = stamped }
    }
    public func globalMeshConfig() -> AsyncStream<MeshConfig?> { globalMeshConfigFeed.stream() }

    public func meshNodes(groupId: String) -> AsyncStream<[String: MeshNodeEntry]> { meshNodeFeed(groupId).stream() }
    public func setMyMeshNode(nodeNum: UInt32?, groupId: String) async throws {
        let entry = nodeNum.map { MeshNodeEntry(nodeNum: $0, updatedAt: now()) }
        meshNodeFeed(groupId).mutate { $0[Self.meUid] = entry }
    }

    public func relayedFixes(groupId: String) -> AsyncStream<[String: RelayedFix]> { relayedFeed(groupId).stream() }
    public func publishRelayed(_ fix: RelayedFix, for uid: String, groupId: String) async throws {
        var stamped = fix
        stamped.relayedBy = Self.meUid
        stamped.ts = now()
        relayedFeed(groupId).mutate { $0[uid] = stamped }
    }

    public func relayedIntents(groupId: String) -> AsyncStream<[String: [String: RelayedIntent]]> { relayedIntentFeed(groupId).stream() }
    public func publishRelayedIntent(_ intent: RelayedIntent, ref: String, for uid: String, groupId: String) async throws {
        var stamped = intent
        stamped.relayedBy = Self.meUid
        stamped.ts = now()
        relayedIntentFeed(groupId).mutate { $0[ref, default: [:]][uid] = stamped }
    }

    public func feed(groupId: String) -> AsyncStream<[String: FeedEntry]> { feedFeed(groupId).stream() }
    public func publishFeed(_ entry: FeedEntry, key: String, groupId: String) async throws {
        var stamped = entry
        stamped.relayedBy = Self.meUid
        stamped.ts = now()
        feedFeed(groupId).mutate { $0[key] = stamped }
    }

    public func connected() -> AsyncStream<Bool> { connectedFeed.stream() }

    /// The crew's members plus the simulated friends: they stand in for members who joined on their own phones.
    public func crewMembers(groupId: String) -> AsyncStream<Set<String>> {
        lock.withLock { () -> Feed<Set<String>> in
            if let f = memberFeeds[groupId] { return f }
            let f = Feed<Set<String>>(memberSet(groupId)); memberFeeds[groupId] = f; return f
        }.stream()
    }

    /// Call with `lock` held.
    private func memberSet(_ gid: String) -> Set<String> {
        guard let crew = crewsById[gid] else { return [] }
        return crew.members.union(friends.map(\.uid))
    }

    private func refreshMembers() {
        let updates = lock.withLock { memberFeeds.map { ($0.value, memberSet($0.key)) } }
        for (feed, members) in updates { feed.mutate { $0 = members } }
    }

    /// For demos and tests: whether the mock "has service"; `connected()` follows it.
    public var isConnected: Bool {
        get { lock.withLock { connectedNow } }
        set {
            lock.withLock { connectedNow = newValue }
            connectedFeed.mutate { $0 = newValue }
        }
    }

    /// For demos and tests: one more member with a profile, placed `offset` degrees from the centre; from the next
    /// step on they walk and publish like the default friends.
    public func addFriend(uid: String, name: String, colorHex: String, offset: (lat: Double, lng: Double) = (0, 0)) {
        lock.withLock {
            guard !friends.contains(where: { $0.uid == uid }) else { return }
            friends.append(Friend(uid: uid, name: name, colorHex: colorHex, lat: center.lat + offset.lat,
                                  lng: center.lng + offset.lng, heading: 90))
        }
        refreshMembers()
    }

    /// For demos and tests: a member's cloud entry as their own phone would have left it (offline, stale, paused).
    public func seedLive(groupId: String, uid: String, _ location: LiveLocation) {
        write(location, uid: uid, groupId: groupId)
    }

    /// For demos and tests: a fix another phone relayed for `uid` (simulated friends can't upload their own).
    public func seedRelayed(groupId: String, uid: String, _ fix: RelayedFix) {
        relayedFeed(groupId).mutate { $0[uid] = fix }
    }

    /// For demos and tests: which node each simulated friend carries.
    public func seedMeshNodes(groupId: String, _ nodes: [String: MeshNodeEntry]) {
        meshNodeFeed(groupId).mutate { $0.merge(nodes) { _, new in new } }
    }

    /// For demos and tests: the crew's config as if the owner had written it (nil clears it).
    public func seedMeshConfig(groupId: String, _ config: MeshConfig?) {
        meshConfigFeed(groupId).mutate { $0 = config }
    }

    /// For demos and tests: the console-written global default.
    public func seedGlobalMeshConfig(_ config: MeshConfig?) {
        globalMeshConfigFeed.mutate { $0 = config }
    }

    // MARK: Simulation

    public static let meUid = "me"

    /// Advances every simulated friend one step and publishes their fix.
    public func simulateStep(groupId: String) {
        lock.lock()
        for i in friends.indices {
            friends[i].heading += Double.random(in: -25...25)
            let rad = friends[i].heading * .pi / 180
            let step = 0.00004                                 // ~4 m per tick
            friends[i].lat += cos(rad) * step
            friends[i].lng += sin(rad) * step
        }
        let moved = friends
        lock.unlock()

        let t = now()
        for f in moved {
            write(LiveLocation(lat: f.lat, lng: f.lng, acc: 8, heading: (f.heading.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360),
                               speed: 1.3, fixTs: t, ts: t, battery: 0.8,
                               sharing: .live, online: true, lastSeen: t),
                  uid: f.uid, groupId: groupId)
        }
    }

    public func startSimulation(groupId: String, interval: Duration = .seconds(2)) {
        stopSimulation()
        simulateStep(groupId: groupId)
        simulation = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                self?.simulateStep(groupId: groupId)
            }
        }
    }

    public func stopSimulation() {
        simulation?.cancel()
        simulation = nil
    }

    // MARK: Internals

    private func write(_ location: LiveLocation, uid: String, groupId: String) {
        var loc = location
        let t = now()
        loc.ts = t                                             // server timestamp stand-in
        lock.lock()
        live[groupId, default: [:]][uid] = loc
        let snapshot = live[groupId] ?? [:]
        let targets = Array((continuations[groupId] ?? [:]).values)
        lock.unlock()
        targets.forEach { $0.yield(snapshot) }
    }
}
