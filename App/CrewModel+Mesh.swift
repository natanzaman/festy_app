import Foundation
import MeshKit
import FestyCore

// The LoRa mesh in the crew model: config → runtime lifecycle, the cloud roster, and the three-way position merge.

extension CrewModel {
    static let keychainService = "com.enzee.festy.mesh"

    /// The runtime, the roster and the relay stream for this crew. The runtime is only built once the resolved config
    /// says the mesh is on, and goes when it says off.
    func startMesh(_ crew: CrewInfo) {
        stopMesh()
        let gid = crew.groupId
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
        meshRoster = Self.loadRoster(storage.rosterURL)
        meshCrewConfig = MeshConfigCache.load(Self.configKey(gid))
        meshGlobalConfig = MeshConfigCache.load(Self.globalConfigKey)
        resolveMeshConfig(crew)
        meshTasks = [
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
        meshRoster = MeshRoster()
        cloudConnected = true
        teardownRuntime(remerge: false)
        meshStorage = nil
        meshCrewConfig = nil
        meshGlobalConfig = nil
    }

    private func resolveMeshConfig(_ crew: CrewInfo) {
        let relayWasOn = meshConfig.relay
        meshConfig = MeshConfigResolver.resolve(crew: meshCrewConfig, global: meshGlobalConfig)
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
        runtime.onCrewReady = { [store] num in Task { try? await store.setMyMeshNode(nodeNum: num, groupId: gid) } }
        runtime.onUnpaired = { [store] in Task { try? await store.setMyMeshNode(nodeNum: nil, groupId: gid) } }
        runtime.onNodeFixesChanged = { [weak self] in self?.remergeLocations() }
        runtime.onRosterAnnounce = { [weak self] node, uid, at in self?.applyMeshRosterAnnounce(node: node, uid: uid, at: at) }
        runtime.announceIdentity = (uid: myUid, displayName: MeshMemberName.forAnnounce(profiles[myUid]?.displayName ?? displayName))
        runtime.setKnownNodes(Set(meshRoster.entries.map(\.nodeNum)))
        mesh = runtime
        meshRelay = MeshRelay(store: store, groupId: gid) { [weak self] in self?.relayInputs() }
        let director = MyLocationDirector(runtime: runtime)
        director.onSourceChanged = { [weak self] in self?.setLocationSource($0) }
        director.onNodeFix = { [weak self] in self?.publishNodeFix($0) }
        director.navigatingInForeground = navigatingInForeground
        myLocationDirector = director
        await runtime.start()
        // Torn down while the runtime started (its restore wait can take 5 s): stop again, which is safe twice, and
        // never start the key service on a stopped pair.
        guard mesh === runtime, meshKeys === keys else { await runtime.stop(); return }
        keys.start(store: store, groupId: gid, isOwner: crew.meta.createdBy == myUid, crewName: crew.meta.name,
                   secrets: services.secrets) { [weak runtime] invite in await runtime?.adoptInvite(invite) }
        #if DEBUG
        if MockMeshWorld.autoPairs, let world = mockMeshWorld { Task { await world.autoPair(runtime) } }
        #endif
    }

    private static func realServices(_ storage: MeshStorage) -> MeshRuntime.Services {
        MeshRuntime.Services(storage: storage, secrets: AppSecrets(store: KeychainSecretStore(service: keychainService)),
                             discovery: BLENodeDiscovery(), clock: SystemClock(), isSimulated: false)
    }

    /// `remerge`: the mesh fixes leave the map (config turned off). False from `stopMesh`, which empties every source.
    private func teardownRuntime(remerge: Bool) {
        meshKeys?.stop()
        meshKeys = nil
        meshRelay?.stop()
        meshRelay = nil
        if let director = myLocationDirector {
            director.stop()
            myLocationDirector = nil
            setLocationSource(.phone)                       // the node can no longer stand in for the phone's GPS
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

    /// `locations` from the newest of each friend's cloud entry, relayed fix and the fix this phone's node heard. Every
    /// source change is also the relay's cue: what it should upload depends on all three.
    func remergeLocations() {
        let now = Self.nowMs()
        let meshByUid = MeshFixAttribution.attribute(mesh?.nodeFixes ?? [:], roster: meshRoster, nowMs: now)
        locations = LocationMerge.merge(cloud: cloudLocations, relayed: relayedFixes, mesh: meshByUid, myUid: myUid, nowMs: now)
        updateRate()
        watchProfiles(locations.keys)
        meshRelay?.fixesChanged()
    }

    /// The relay's snapshot; nil once the runtime is gone. `lastUploadMs` is the relay's own.
    private func relayInputs() -> RelayPlanner.Inputs? {
        guard let runtime = mesh else { return nil }
        let now = Self.nowMs()
        return RelayPlanner.Inputs(fixes: MeshFixAttribution.attribute(runtime.nodeFixes, roster: meshRoster, nowMs: now),
                                   cloud: cloudLocations, relayed: relayedFixes, myUid: myUid, nowMs: now,
                                   relayEnabled: meshConfig.relay, cloudConnected: cloudConnected)
    }

    // MARK: Roster

    /// An announce heard over the air claims `node` for `uid`. The cloud's claim for a node still wins (`MeshRoster`).
    private func applyMeshRosterAnnounce(node: UInt32, uid: String, at: Int64) {
        guard let storage = meshStorage else { return }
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

    private static func loadRoster(_ url: URL) -> MeshRoster {
        guard let data = try? Data(contentsOf: url), let roster = try? JSONDecoder().decode(MeshRoster.self, from: data) else {
            return MeshRoster()
        }
        return roster
    }

    private static func saveRoster(_ roster: MeshRoster, to url: URL) {
        guard let data = try? JSONEncoder().encode(roster) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
