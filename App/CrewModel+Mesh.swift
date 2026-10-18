import Foundation
import MeshKit
import FestyCore

// The LoRa mesh in the crew model: config → runtime lifecycle, the cloud roster, and the three-way position merge.

extension CrewModel {
    /// The Keychain service of the crew invite and node PINs. MeshKit's `SystemKeychainSecretStore` makes the same
    /// queries festy's own store did, so items saved under this service before MeshKit 0.3.0 still read. Never call
    /// its `removeEverything()` on this service.
    static let keychainService = "com.enzee.festy.mesh"

    /// The runtime, the roster and the relay stream for this crew. The runtime is only built once the resolved config
    /// says the mesh is on, and goes when it says off.
    func startMesh(_ crew: CrewInfo) {
        stopMesh()
        let gid = crew.groupId
        // The event side (the cloud feed, relayed statuses, my own overlay) lives with the crew, runtime or not: a
        // premade message is a cloud write first, and a relayed status is read even by a phone without a node.
        let events = MeshEvents(store: store, groupId: gid, myUid: myUid, nowMs: Self.nowMs,
                                roster: { [unowned self] in meshRoster }, config: { [unowned self] in meshConfig })
        events.onChanged = { [weak self] overlay in self?.overlayChanged(overlay) }
        meshEvents = events
        lastSeenFeedAt = UserDefaults.standard.object(forKey: Self.feedSeenKey(gid)) as? Int64 ?? 0
        #if DEBUG
        if NITokenSpike.requested { NITokenSpike.run() }
        #endif
        meshTasks = [
            Task { [store] in
                for await byRef in store.relayedIntents(groupId: gid) {
                    self.relayedIntents = byRef
                    self.remergeIntents()
                }
            },
            Task { [store] in
                for await entries in store.feed(groupId: gid) { self.cloudFeed = entries }
            },
        ]
        #if DEBUG
        let mock = MockMeshWorld.isEnabled
        if store is MockLocationStore, !mock { return }          // `-mock -mockCrew` alone: no mesh, no Bluetooth
        #else
        let mock = false
        #endif
        let storage = MeshStorage.standard(mock: mock)
        if mock { storage.wipe() }
        try? storage.prepare()
        meshStorage = storage
        meshAvailable = true
        meshRoster = Self.loadRoster(storage.rosterURL)
        meshCrewConfig = MeshConfigCache.load(Self.configKey(gid))
        meshGlobalConfig = MeshConfigCache.load(Self.globalConfigKey)
        resolveMeshConfig(crew)
        meshTasks += [
            Task { [store] in
                for await config in store.meshConfig(groupId: gid) {
                    MeshConfigCache.store(config, Self.configKey(gid))
                    self.meshCrewConfig = config
                    self.resolveMeshConfig(crew)
                }
            },
            Task { [store] in
                for await config in store.globalMeshConfig() {
                    MeshConfigCache.store(config, Self.globalConfigKey)
                    self.meshGlobalConfig = config
                    self.resolveMeshConfig(crew)
                }
            },
            Task { [store] in
                for await nodes in store.meshNodes(groupId: gid) {
                    guard MeshRosterSync.applyCloud(nodes, to: &self.meshRoster) else { continue }
                    Self.saveRoster(self.meshRoster, to: storage.rosterURL)
                    self.rosterChanged()
                }
            },
            Task { [store] in
                for await fixes in store.relayedFixes(groupId: gid) {
                    self.relayedFixes = fixes
                    self.remergeLocations()
                }
            },
            Task { [store] in
                for await up in store.connected() {
                    self.cloudConnected = up
                    self.meshRelay?.fixesChanged()
                }
            },
        ]
    }

    /// Every source of `locations` goes before the runtime does, and nothing re-merges: a merge here would recreate
    /// the profile listeners `stopCrewTasks` has just cancelled from the old cloud roster.
    func stopMesh() {
        meshTasks.forEach { $0.cancel() }
        meshTasks = []
        cloudLocations = [:]
        relayedFixes = [:]
        relayedIntents = [:]
        cloudFeed = [:]
        meshOverlay = EventOverlay()
        meshEvents = nil
        meshRoster = MeshRoster()
        cloudConnected = true
        teardownRuntime(remerge: false)
        meshStorage = nil
        meshAvailable = false
        meshCrewConfig = nil
        meshGlobalConfig = nil
    }

    /// The crew owner (`meta/createdBy`), the only member the rules let write `meshConfig` and `meshKey`.
    var isOwner: Bool {
        if case .inCrew(let crew) = phase { return isOwner(of: crew) }
        return false
    }

    /// `-mockMesh` (DEBUG): the mock crew is always created by me, so the owner side of the mesh is opt-in with
    /// `-mockMeshOwner` and a plain `-mockMesh` run shows the member side (read-only settings, no minting).
    func isOwner(of crew: CrewInfo) -> Bool {
        #if DEBUG
        if MockMeshWorld.isEnabled { return MockMeshWorld.ownerIsMe }
        #endif
        return crew.meta.createdBy == myUid
    }

    /// Owner only: writes the crew's settings. Awaited, so the screen can stay disabled until the server answers; the
    /// resolver runs again from the stream's echo, which also refreshes the cache. A failure also sets the map's
    /// status line, worded like every other refused write, even one that comes after the wait gave up.
    /// False: no answer within `saveDeadline` (offline); the SDK keeps the write queued and it applies when the phone
    /// is back online.
    @discardableResult
    func saveMeshConfig(_ config: MeshConfig) async throws -> Bool {
        guard let gid = groupId, isOwner else { throw CrewError.notSupported }
        let outcome = try await MeshSaveDeadline.race(seconds: Self.saveDeadline) { [store] in
            do {
                try await store.setMeshConfig(config, groupId: gid)
            } catch {
                await MainActor.run { NotificationCenter.default.post(name: .festyWriteFailed, object: error) }
                throw error
            }
            return true
        }
        return outcome != .timedOut
    }

    static let saveDeadline: Double = 10

    private func resolveMeshConfig(_ crew: CrewInfo) {
        let relayWasOn = meshConfig.relay
        meshConfig = MeshConfigResolver.resolve(crew: meshCrewConfig, global: meshGlobalConfig)
        mesh?.chatLevel = meshConfig.chat
        if meshConfig.enabled {
            if mesh == nil, meshKeys == nil { Task { await buildRuntime(crew) } }
            if meshConfig.relay, !relayWasOn { meshRelay?.fixesChanged() }       // what is held now goes up, not at the next packet
        } else {
            teardownRuntime(remerge: true)
        }
    }

    private func buildRuntime(_ crew: CrewInfo) async {
        guard let storage = meshStorage, mesh == nil, meshKeys == nil else { return }
        // The key service is set first, so a second resolve while the services are built can't build twice.
        #if DEBUG
        let keys = MeshKeyService(groupKey: MockMeshWorld.isEnabled ? MockMeshWorld.groupKey : MeshKeyService.defaultGroupKey)
        #else
        let keys = MeshKeyService()
        #endif
        meshKeys = keys
        let services: MeshRuntime.Services
        #if DEBUG
        if MockMeshWorld.isEnabled {
            let (made, world) = await MockMeshWorld.makeServices(storage: storage)
            services = made
            mockMeshWorld = world
            world.startWalking()
        } else {
            services = Self.realServices(storage)
        }
        #else
        services = Self.realServices(storage)
        #endif
        guard meshKeys === keys else { return }                 // torn down while the services were made
        let gid = crew.groupId
        // The group check first: an invite left by another crew is dropped before the runtime can attach it.
        await keys.loadLocal(secrets: services.secrets, groupId: gid)
        guard meshKeys === keys else { return }
        let runtime = MeshRuntime(services: services)
        runtime.onCrewReady = { [store, weak self] num in
            Task { try? await store.setMyMeshNode(nodeNum: num, groupId: gid) }
            if let self, self.sharing == .paused { self.announceSharing(.paused) }
        }
        runtime.onUnpaired = { [store] in Task { try? await store.setMyMeshNode(nodeNum: nil, groupId: gid) } }
        runtime.onNodeFixesChanged = { [weak self] in self?.remergeLocations() }
        runtime.onRosterAnnounce = { [weak self] node, uid, at in self?.applyMeshRosterAnnounce(node: node, uid: uid, at: at) }
        runtime.onIncomingEvent = { [weak self] node, incoming in self?.meshEvents?.receive(fromNode: node, incoming) }
        runtime.chatLevel = meshConfig.chat
        runtime.announceIdentity = (uid: myUid, displayName: MeshMemberName.forAnnounce(profiles[myUid]?.displayName ?? displayName))
        runtime.setKnownNodes(Set(meshRoster.entries.map(\.nodeNum)))
        mesh = runtime
        meshRelay = MeshRelay(store: store, groupId: gid) { [weak self] in self?.relayInputs() }
        // Before `start()`: the runtime reports its session (a reconnect at launch) through `onSessionChanged`.
        myLocationDirector = MyLocationDirector(
            runtime: runtime, navigatingInForeground: navigatingInForeground, phoneDenied: locationDenied,
            setPhoneGPS: { [weak self] on in self?.setPhoneGPS(on) },
            onNodeFix: { [weak self] fix in self?.publishNodeFix(fix) })
        await runtime.start()
        // Torn down while the runtime started (its restore wait can take 5 s): stop again, which is safe twice, and
        // never start the key service on a stopped pair.
        guard mesh === runtime, meshKeys === keys else { await runtime.stop(); return }
        keys.start(store: store, groupId: gid, isOwner: isOwner(of: crew), crewName: crew.meta.name,
                   secrets: services.secrets) { [weak runtime] invite in await runtime?.adoptInvite(invite) }
        #if DEBUG
        if MockMeshWorld.autoPairs, let world = mockMeshWorld { Task { await world.autoPair(runtime) } }
        #endif
    }

    private static func realServices(_ storage: MeshStorage) -> MeshRuntime.Services {
        MeshRuntime.Services(storage: storage, secrets: AppSecrets(store: SystemKeychainSecretStore(service: keychainService)),
                             discovery: LazyBLENodeDiscovery(), clock: SystemClock(), isSimulated: false)
    }

    /// `remerge`: the mesh fixes leave the map (config turned off). False from `stopMesh`, which empties every source.
    private func teardownRuntime(remerge: Bool) {
        meshKeys?.stop()
        meshKeys = nil
        meshRelay?.stop()
        meshRelay = nil
        if let director = myLocationDirector {
            director.stop()                                 // first: the old selector can no longer stop the GPS
            myLocationDirector = nil
            setPhoneGPS(true)                               // the node can no longer stand in for the phone's GPS
        }
        if let runtime = mesh {
            mesh = nil
            Task { await runtime.stop() }
        }
        #if DEBUG
        mockMeshWorld?.stop()
        mockMeshWorld = nil
        #endif
        if remerge { remergeLocations() }
    }

    // MARK: Positions

    /// `locations` from the newest of each friend's cloud entry, relayed fix and the fix this phone's node heard; a
    /// relayed or heard fix for someone not in the crew is dropped. Every source change is also the relay's cue: what it
    /// should upload depends on all three.
    func remergeLocations() {
        let now = Self.nowMs()
        // A member who said `sharingPaused` over the mesh: their node still beacons, so its fixes (heard or relayed)
        // are dropped and what the cloud has from before the pause is shown as paused, until the cloud says otherwise.
        let paused = meshOverlay.pausedUids(cloud: cloudLocations)
        let meshByUid = MeshFixAttribution.attribute(mesh?.nodeFixes ?? [:], roster: meshRoster, nowMs: now)
            .filter { !paused.contains($0.key) }
        let merged = LocationMerge.merge(cloud: cloudLocations, relayed: relayedFixes.filter { !paused.contains($0.key) },
                                         mesh: meshByUid, myUid: myUid, nowMs: now, members: crewMemberUids)
        locations = EventOverlay.hidePaused(merged, uids: paused)
        updateRate()
        watchProfiles(locations.keys)
        meshRelay?.fixesChanged()
    }

    /// The relay's snapshot; nil once the runtime is gone. `lastUploadMs` is the relay's own. Nobody outside the crew
    /// is relayed.
    private func relayInputs() -> RelayPlanner.Inputs? {
        guard let runtime = mesh else { return nil }
        let now = Self.nowMs()
        let fixes = MeshFixAttribution.attribute(runtime.nodeFixes, roster: meshRoster, nowMs: now)
        return RelayPlanner.Inputs(fixes: CrewMembership.keep(fixes, members: crewMemberUids),
                                   cloud: cloudLocations, relayed: CrewMembership.keep(relayedFixes, members: crewMemberUids),
                                   myUid: myUid, nowMs: now,
                                   relayEnabled: meshConfig.relay, cloudConnected: cloudConnected,
                                   pausedUids: meshOverlay.pausedUids(cloud: cloudLocations))
    }

    // MARK: Events

    /// `MeshEvents` heard or sent something: the statuses, the feed and (a pause) the positions follow.
    private func overlayChanged(_ overlay: EventOverlay) {
        let pausedBefore = meshOverlay.paused
        meshOverlay = overlay
        remergeIntents()
        if overlay.paused != pausedBefore { remergeLocations() }
    }

    /// `intents` from the cloud, the relayed copies (crew members only) and what this phone heard, tombstones dropped.
    func remergeIntents() {
        intents = IntentMerge.visible(IntentMerge.merge(cloud: cloudIntents, relayed: CrewMembership.keep(byRef: relayedIntents, members: crewMemberUids),
                                                        overlay: meshOverlay.statuses, nowMs: Self.nowMs()))
    }

    /// The feed as shown: cloud and local entries deduped, newest first, premade codes rendered.
    var feedItems: [FeedItem] {
        let names = profiles.mapValues(\.displayName)
        return EventFeed.merge(cloud: cloudFeed, local: meshOverlay.feed).map { EventFeed.render($0, catalogue: .starter, names: names) }
    }

    /// Feed entries newer than the last time the feed was open on this phone, for the badge.
    var unreadFeedCount: Int { feedItems.filter { $0.at > lastSeenFeedAt && $0.uid != myUid }.count }

    func markFeedSeen() {
        guard let gid = groupId else { return }
        // Never past now: an entry with a skewed future `at` would otherwise hide real ones for up to 10 min.
        lastSeenFeedAt = max(lastSeenFeedAt, min(feedItems.first?.at ?? 0, Self.nowMs()))
        UserDefaults.standard.set(lastSeenFeedAt, forKey: Self.feedSeenKey(gid))
    }

    private static func feedSeenKey(_ groupId: String) -> String { "feedSeenAt.\(groupId)" }

    /// The one fan-out for a change of my status: the cloud write (queued offline by the SDK), the local overlay (so
    /// the screens show it before the echo) and, when the crew carries chat and the node is ready, the mesh event with
    /// the same `at`. The phone's wall clock, never a server time: every copy must reconcile on one clock.
    func applyStatusChange(_ change: StatusChange) {
        guard let gid = groupId else { return }
        let write = change.cloudWrite
        meshEvents?.noteMine(change)
        Task { [store] in
            do { try await store.setIntent(groupId: gid, ref: change.ref, status: write.status, etaAt: write.etaAt, at: write.at) }
            catch { NSLog("[Festy] setIntent failed: %@", Self.describe(error)) }
        }
        if let plan = change.meshEvent(chat: meshConfig.chat, meshReady: mesh?.isCrewReady == true), let mesh {
            Task { await mesh.sendEvent(plan, sentAtMs: change.at) }
        }
    }

    /// Sharing paused or resumed, told to the crew over the mesh (the cloud learns it from my `live/` entry).
    /// Not gated on the node being ready: the engine queues it (paused and resumed supersede each other, so a
    /// toggle costs nothing) and `onCrewReady` sends the current pause again, so friends never keep showing a paused
    /// member because the link happened to be down at the tap.
    func announceSharing(_ state: SharingState) {
        guard meshConfig.chat != .off, let mesh else { return }
        Task { await mesh.sendSharing(paused: state == .paused, sentAtMs: Self.nowMs()) }
    }

    /// Whether a premade message can go now (one per 30 s, and the ref must be sendable).
    func quickMessageAllowed(nowMs: Int64) -> Bool { MessageSend.allowed(lastSentMs: lastMessageSentMs, nowMs: nowMs) }

    /// A premade message: my own `feed/` write (the record, whether or not a node is ready), the local feed, and the
    /// MESSAGE event when the mesh can carry it.
    func sendQuickMessage(code: Int, ref: String?) {
        guard let gid = groupId, meshConfig.enabled, meshConfig.chat != .off else { return }
        let now = Self.nowMs()
        let send = MessageSend(code: code, ref: ref, at: now)
        guard send.isSendable, quickMessageAllowed(nowMs: now) else { return }
        lastMessageSentMs = now
        let entry = send.feedEntry(uid: myUid)
        meshEvents?.noteMine(entry)
        Task { [store] in
            do { try await store.publishFeed(entry, key: entry.key, groupId: gid) }
            catch { NSLog("[Festy] feed write failed: %@", Self.describe(error)) }
        }
        if let mesh, mesh.isCrewReady { Task { await mesh.sendMessage(code: code, ref: ref, sentAtMs: now) } }
    }

    // MARK: Roster

    /// An announce heard over the air claims `node` for `uid`. The cloud's claim for a node still wins (`MeshRoster`).
    private func applyMeshRosterAnnounce(node: UInt32, uid: String, at: Int64) {
        // The uid becomes a Firebase path segment (relayed fixes, statuses, the feed, profiles): an insider's
        // announce with `.`, `/` or `#` in it would throw in the SDK or write under someone else, so it is dropped here.
        guard MeshUid.isValid(uid), let storage = meshStorage else { return }
        let before = meshRoster
        meshRoster.apply(uid: uid, nodeNum: node, at: at, source: .mesh)
        guard meshRoster != before else { return }
        Self.saveRoster(meshRoster, to: storage.rosterURL)
        rosterChanged()
    }

    /// The roster decides both who the mesh fixes belong to and which nodes are strangers to the announce rule.
    private func rosterChanged() {
        mesh?.setKnownNodes(Set(meshRoster.entries.map(\.nodeNum)))
        remergeLocations()
        meshEvents?.rosterChanged()
    }

    /// `-mockMesh`: the friends' phones publish once and then lose service, so the mesh fixes that follow are the
    /// newer ones and the merge shows them (source `.mesh`); without the flag the cloud simulation runs as before.
    func startMockSimulation(_ mock: MockLocationStore, groupId: String) {
        #if DEBUG
        if MockMeshWorld.isEnabled {
            MockMeshWorld.seed(store: mock, groupId: groupId)
            return
        }
        #endif
        mock.startSimulation(groupId: groupId)
    }

    // MARK: Roster and config on disk

    /// A file that does not decode is moved aside as `roster.json.corrupt-<ms>` (so it is kept, not silently
    /// overwritten later) and the roster starts empty. A file that exists but cannot be read (a locked device) may be
    /// fine later, so it is left in place; the roster also starts empty, and the next roster change still saves over it.
    private static func loadRoster(_ url: URL) -> MeshRoster {
        let file = AtomicJSONFile(url: url)
        let data: Data?
        do {
            data = try file.read()
        } catch {
            NSLog("[Festy] mesh roster file unreadable, starting empty: %@", String(describing: error))
            return MeshRoster()
        }
        guard let data else { return MeshRoster() }
        if let roster = try? JSONDecoder().decode(MeshRoster.self, from: data) { return roster }
        file.quarantine()
        return MeshRoster()
    }

    /// 0600, atomic, data protection until first unlock: `AtomicJSONFile` sets all three.
    private static func saveRoster(_ roster: MeshRoster, to url: URL) {
        guard let data = try? JSONEncoder().encode(roster) else { return }
        try? AtomicJSONFile(url: url).write(data)
    }

    private static func configKey(_ groupId: String) -> String { "meshConfig.\(groupId)" }
    private static let globalConfigKey = "meshConfig.global"
}

/// The last `meshConfig` / `config/mesh` values, as JSON in `UserDefaults`, so an offline launch applies what the
/// owner last decided rather than the fallback.
enum MeshConfigCache {
    static func load(_ key: String) -> MeshConfig? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(MeshConfig.self, from: $0) }
    }

    static func store(_ config: MeshConfig?, _ key: String) {
        if let config, let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
