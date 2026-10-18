#if DEBUG
import Foundation
import MeshKit
import FestyCore

/// `-mockMesh`: one `SimulatedNode` behind a `MockTransport` stands in for the phone's LoRa node, and the three mock
/// friends (Ava, Milo, Zoe) walk around 37.7694,-122.4862 as nodes 0x1001-0x1003, so the map shows them from the mesh
/// with no Bluetooth and no backend. Two more members exercise Phase 7: Kai has no node (a phone-only member, the
/// "third phone" that only ever sees the cloud and `relayed/`), and Noah's node 0x1004 is not in the cloud roster and
/// his phone is offline, so he is known only from his roster announce (the stranger rule fires) and his fixes are the
/// ones this phone relays. Phase 8 scripts events over the same node: Zoe going to the seeded meetup pin (tick 3) and
/// here (tick 6), Milo's premade message 1 (tick 4), Noah pausing his sharing (tick 5), each 3 s apart from launch.
/// `-mockMeshUnpaired` starts with a factory node to pair and set up instead.
/// Phase 9: `-mockMeshOwner` makes me the crew owner for the mesh (otherwise a `-mockMesh` run is a member's);
/// `-mockOpenMeshSettings`, `-mockOpenMeshQR [show]` and `-mockMeshConflict` open the Mesh sheet at launch on the
/// settings page, the QR page (scan, or show) and the key conflict, from the usual paired start; `-mockMeshScan
/// demo|other` hands the QR page's scan path one of the two fake invites as if the camera had read it.
/// `-mockMeshOff` seeds the crew's `meshConfig` with the mesh off (with `-mockMeshOwner`, the owner's way back on).
/// Everything here is fake (a fixed demo key, a fixed PIN) and lives under `Mesh-Mock/` and an in-memory secret store.
final class MockMeshWorld: NodeDiscovery, @unchecked Sendable {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-mockMesh") }
    static var startsUnpaired: Bool { ProcessInfo.processInfo.arguments.contains("-mockMeshUnpaired") }
    /// The map opens the Mesh sheet at launch for an unpaired start and for every flag that lands on one of its pages.
    static var opensSheetAtLaunch: Bool { startsUnpaired || opensSettings || opensQR != nil || forcesConflict }
    static var startsOff: Bool { ProcessInfo.processInfo.arguments.contains("-mockMeshOff") }
    static var ownerIsMe: Bool { ProcessInfo.processInfo.arguments.contains("-mockMeshOwner") }
    static var opensSettings: Bool { ProcessInfo.processInfo.arguments.contains("-mockOpenMeshSettings") }
    /// `-mockOpenMeshQR` opens the scan page (the simulator has no camera); `-mockOpenMeshQR show` the show page, with
    /// the code still hidden: a headless run never performs the reveal.
    static var opensQR: MeshKeyQRView.Mode? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-mockOpenMeshQR") else { return nil }
        return args.indices.contains(i + 1) && args[i + 1] == "show" ? .show : .scan
    }
    /// The crew's key online is `otherInvite` while this phone keeps `demoInvite`.
    static var forcesConflict: Bool { ProcessInfo.processInfo.arguments.contains("-mockMeshConflict") }
    /// `-mockMeshScan <value>`: `demo` and `other` stand for the two fake mock invites, so a headless run never puts
    /// an invite on a command line; anything else is ignored.
    static var scannedInvite: CrewInvite? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-mockMeshScan"), args.indices.contains(i + 1) else { return nil }
        switch args[i + 1] {
        case "demo": return demoInvite
        case "other": return otherInvite
        default: return nil
        }
    }
    /// With `-mockMeshUnpaired`: scan, pair, save a PIN, check and apply by itself, pausing between steps so a
    /// headless run can screenshot each state of the sheet (the simulator has no tap tool).
    static var autoPairs: Bool { ProcessInfo.processInfo.arguments.contains("-mockMeshAutoPair") }

    static let nodeID = "5A000000-0000-4000-8000-00000000000A"
    static let nodeName = "Festy node (simulated)"
    static let demoPin = 246_810
    /// Deterministic, so the key seeded as the crew's `meshKey` and the one on the node agree across launches. Optional
    /// rather than `try!`: should MeshKit ever refuse these bytes, the mock run starts unpaired and keyless instead of
    /// crashing at launch.
    static let demoKey = try? CrewKey(bytes: Data(repeating: 7, count: CrewKey.byteCount))
    static let demoInvite = demoKey.map { CrewInvite(crewKey: $0, crewName: "Demo crew") }
    /// A second fake key: the crew's key online under `-mockMeshConflict`, and `-mockMeshScan other`.
    static let otherInvite = (try? CrewKey(bytes: Data(repeating: 9, count: CrewKey.byteCount)))
        .map { CrewInvite(crewKey: $0, crewName: "Demo crew") }
    static let center = (lat: 37.7694, lng: -122.4862)
    /// The mock key service remembers its crew under its own key: a later real run on the same install must not find
    /// the demo crew's id there and throw away the real invite.
    static let groupKey = "meshKey.mock.groupId"

    /// uid → node, matching `MockLocationStore.defaultFriends` so the cloud and the mesh name the same people.
    static let friends: [(uid: String, node: SimulatedNode.Friend)] = [
        ("friend-ava", .init(nodeNum: 0x1001, longName: "Ava", shortName: "AVA")),
        ("friend-milo", .init(nodeNum: 0x1002, longName: "Milo", shortName: "MIL")),
        ("friend-zoe", .init(nodeNum: 0x1003, longName: "Zoe", shortName: "ZOE")),
    ]
    /// The node-only friend: never in `meshNodes/`, announced over the air a few seconds in.
    static let stranded = (uid: "friend-noah", name: "Noah", color: "#A78BFA", node: SimulatedNode.Friend(nodeNum: 0x1004, longName: "Noah", shortName: "NOA"))
    /// The phone-only member.
    static let phoneOnly = (uid: "friend-kai", name: "Kai", color: "#34D399")
    /// The meetup pin the scripted events are about, created by `seed` (the mock store picks the id).
    static var meetupPinId: String?

    let node: SimulatedNode
    private let link: SimulatedLink
    private var walk: Task<Void, Never>?

    init(configured: Bool, clock: MeshClock) {
        if configured, let key = Self.demoKey {
            node = SimulatedNode(scenario: .configured(key, blePin: Self.demoPin), clock: clock)
        } else {
            node = SimulatedNode(scenario: .factory, clock: clock)
        }
        node.setFriends(Self.friends.map(\.node) + [Self.stranded.node])
        link = SimulatedLink(node: node)
    }

    /// Everything `MeshRuntime` needs for a mock run: a wiped `Mesh-Mock/` folder, in-memory secrets, and, unless
    /// `-mockMeshUnpaired`, the node already paired (state file, PIN and invite in place) so the map is the first screen.
    static func makeServices(storage: MeshStorage) async -> (MeshRuntime.Services, MockMeshWorld) {
        let clock = SystemClock()
        let unpaired = startsUnpaired || demoInvite == nil
        let world = MockMeshWorld(configured: !unpaired, clock: clock)
        let secrets = AppSecrets(store: InMemorySecretStore())
        // A conflict needs a key on this phone that differs from the cloud's, paired or not.
        if !unpaired || forcesConflict, let demoInvite { try? await secrets.saveInvite(demoInvite) }
        if !unpaired, let demoInvite {
            try? await secrets.savePIN(demoPin, forNode: SimulatedNode.ownNodeNum)
            let state = PairingState(crewName: demoInvite.crewName, crewKeyId: demoInvite.crewKey.keyId, pairedPeripheralId: nodeID,
                                     pairedNodeName: nodeName, pairedNodeNum: SimulatedNode.ownNodeNum)
            // The same store type the runtime reads with.
            try? await FilePairingStateStore(url: storage.appStateURL, clock: clock).save(state)
        }
        return (MeshRuntime.Services(storage: storage, secrets: secrets, discovery: world, clock: clock, isSimulated: true), world)
    }

    /// What the cloud would hold for this crew: the friends' node numbers and the crew key, every member's phone
    /// having published once (Noah's hours ago, then offline, so his node's fixes are worth relaying).
    static func seed(store: MockLocationStore, groupId: String) {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        store.addFriend(uid: phoneOnly.uid, name: phoneOnly.name, colorHex: phoneOnly.color, offset: (lat: -0.0012, lng: 0.0010))
        store.addFriend(uid: stranded.uid, name: stranded.name, colorHex: stranded.color, offset: (lat: 0.0010, lng: -0.0008))
        store.simulateStep(groupId: groupId)
        let stale = now - 2 * 3600_000
        store.seedLive(groupId: groupId, uid: stranded.uid, LiveLocation(lat: center.lat + 0.0010, lng: center.lng - 0.0008, acc: 12,
                                                                        fixTs: stale, online: false, lastSeen: stale))
        if startsOff { store.seedMeshConfig(groupId: groupId, MeshConfig(enabled: false)) }
        store.seedMeshNodes(groupId: groupId, Dictionary(uniqueKeysWithValues: friends.map { ($0.uid, MeshNodeEntry(nodeNum: $0.node.nodeNum, updatedAt: now)) }))
        if let invite = forcesConflict ? otherInvite : demoInvite, let encoded = try? invite.encoded() {
            Task { try? await store.setMeshKey(encoded, groupId: groupId) }
            // The invite in the (in-memory) secret store belongs to this crew.
            UserDefaults.standard.set(groupId, forKey: groupKey)
        }
        let pin = Pin(kind: .meetup, title: "Meet at the big tree", lat: center.lat + 0.0006, lng: center.lng + 0.0004,
                      icon: "tent.fill", meetAt: now + 30 * 60_000, createdBy: MockLocationStore.meUid)
        Task { meetupPinId = try? await store.createPin(pin, groupId: groupId) }
    }

    /// The friends stroll in slow circles (a few metres every tick) and the own node reports its fix, drifting a little
    /// so a node-sourced own dot can be told from the simulator's fixed location; packets sent while the link is down
    /// are dropped, as a node with no client does. Noah announces himself from the second tick on, again every 12 s
    /// (a sealed announce needs the crew set, and a packet sent before the link is up is dropped); until one lands
    /// his fixes belong to nobody.
    func startWalking() {
        walk?.cancel()
        let node = node
        walk = Task {
            var tick = 0
            while !Task.isCancelled {
                for (i, friend) in Self.friends.enumerated() {
                    let phase = Double(tick) / 12 * .pi + Double(i) * 2
                    // Same starting spots as the cloud friends, then a circle about 40 m across.
                    let lat = Self.center.lat + Double(i - 1) * 0.0008 + 0.0004 * sin(phase)
                    let lng = Self.center.lng + Double(i) * 0.0006 + 0.0005 * cos(phase)
                    node.moveFriend(friend.node.nodeNum, to: lat, lng)
                }
                let phase = Double(tick) / 10 * .pi
                node.moveFriend(Self.stranded.node.nodeNum, to: Self.center.lat + 0.0010 + 0.0003 * sin(phase),
                                Self.center.lng - 0.0008 + 0.0004 * cos(phase))
                if tick >= 2, tick % 4 == 2 {
                    _ = node.receiveRosterAnnounce(from: Self.stranded.node.nodeNum, uid: Self.stranded.uid, name: Self.stranded.name)
                }
                if tick % 5 == 0 {
                    let own = Double(tick) / 40 * .pi
                    node.setOwnPosition(lat: Self.center.lat + 0.0003 * sin(own), lng: Self.center.lng + 0.0004 * cos(own), satsInView: 8)
                }
                Self.scriptedEvent(tick: tick, node: node)
                tick += 1
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    func stop() {
        walk?.cancel()
        walk = nil
        node.stop()
    }

    /// The friends' events, as their phones would have sealed them (`sentAtMs` 0 is stamped with the node's clock).
    private static func scriptedEvent(tick: Int, node: SimulatedNode) {
        let zoe = friends[2].node.nodeNum, milo = friends[1].node.nodeNum
        switch tick {
        case 3:
            if let id = meetupPinId { node.receiveEvent(from: zoe, event: EventMessage(kind: .going, ref: MeshRef.pin(id), etaMin: 12)) }
        case 4:
            node.receiveEvent(from: milo, event: EventMessage(kind: .message, code: 1))
        case 5:
            node.receiveEvent(from: stranded.node.nodeNum, event: EventMessage(kind: .sharingPaused))
        case 6:
            if let id = meetupPinId { node.receiveEvent(from: zoe, event: EventMessage(kind: .here, ref: MeshRef.pin(id))) }
        default:
            break
        }
    }

    /// The same calls the sheet's buttons make, in the order a user would make them.
    @MainActor
    func autoPair(_ mesh: MeshRuntime) async {
        func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if condition() { return true }
                await pause(0.2)
            }
            return condition()
        }
        mesh.startScan()
        await pause(4)
        guard let listing = mesh.scanList.first else { return }
        await mesh.pair(id: listing.id, name: listing.name)
        guard await wait(30, until: { mesh.link.isReady && mesh.pairedNodeNum != nil && mesh.hasCrewKey }) else { return }
        await pause(5)
        _ = await mesh.savePIN(digits: String(Self.demoPin))
        await pause(3)
        await mesh.checkNode()
        await pause(6)
        if case .needsApply(let ids) = mesh.setup, !ids.isEmpty { await mesh.applyNode(confirmed: ids) }
    }

    // MARK: NodeDiscovery

    func waitUntilReady() async throws {}

    func scan() -> AsyncThrowingStream<DiscoveredNode, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var round = 0
                while !Task.isCancelled {
                    continuation.yield(DiscoveredNode(id: Self.nodeID, name: Self.nodeName, rssi: -58 + round % 3))
                    round += 1
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func transport(for id: String, crew: CrewKey?, firstPairing: Bool) -> MeshTransport? {
        guard id == Self.nodeID else { return nil }
        // The simulation needs the crew to seal its friends' envelopes; a real node never has it.
        node.setCrew(crew)
        return link.makeTransport()
    }

    /// The link hands out a fresh transport per pairing and retires the old one itself.
    func release(id: String) {}

    func crewChanged(id: String, crew: CrewKey?) { node.setCrew(crew) }

    func restoredTransport(matching id: String) async -> MeshTransport? { nil }
}
#endif
