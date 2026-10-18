import Foundation
import Observation
import MeshKit
import FestyCore

/// Everything built for ONE paired node: transport, session, configuration executor, delivery engine and the
/// bookkeeping that goes with them. Thrown away and rebuilt on pair and unpair. A crew change keeps the session and
/// its link: the engine, the crew gate and the connect guard are attached to it or detached from it.
@MainActor
final class MeshContext {
    let nodeID: String
    let displayName: String?
    let session: Session
    let executor: NodeConfigExecutor
    /// nil while no crew key exists: nothing seals envelopes without the engine.
    var engine: DeliveryEngine?

    var tasks: [Task<Void, Never>] = []
    /// The readers of the engine's and the connect guard's streams: they end with the crew.
    var crewTasks: [Task<Void, Never>] = []
    var sessionState: SessionState = .stopped
    /// True from `pair()` until the first handshake: a failed first connect ends the attempt instead of retrying.
    var firstHandshakePending: Bool
    var lastLog: String?
    var myNum: UInt32?
    var executorStatus = NodeConfigStatus()
    var applyRunning = false
    /// Since when the link has been down: set when a lost link starts to reconnect, cleared when ready again.
    var linkDownSinceMs: Int64?
    var lastReconnectAttempt = 1

    init(nodeID: String, displayName: String?, session: Session, executor: NodeConfigExecutor, firstHandshakePending: Bool) {
        self.nodeID = nodeID; self.displayName = displayName; self.session = session
        self.executor = executor; self.firstHandshakePending = firstHandshakePending
    }
}

/// The LoRa node for this phone: pairing, setup and the positions it hears. A slim port of the MeshKit demo's
/// `MeshRuntime` (no texts, SOS or field tests; instead of the demo's diagnostics log, festy writes its own short,
/// secret-free `mesh` lines to `DiagnosticsLog`). Owned by `CrewModel` while a crew's mesh is enabled.
///
/// Isolation: `@MainActor`; everything it calls is an actor or async, so nothing blocks the UI.
/// Secrets: the crew invite is in the Keychain and in `invite` (never exposed to a view); a PIN is read from the
/// Keychain only to pass it to `NodeConfigOptions`. Nothing secret is logged, put in an error or a banner.
/// Background: the session keeps running when the scene goes to the background (`bluetooth-central`); whether iOS keeps
/// delivering packets with the screen locked is UNVERIFIED until hardware check A.
@MainActor
@Observable
final class MeshRuntime {
    struct Services {
        var storage: MeshStorage
        var secrets: AppSecrets
        var discovery: NodeDiscovery
        var clock: MeshClock
        var isSimulated: Bool
    }

    var link: MeshLinkState = .idle
    var scanList: [MeshNodeListing] = []
    var pairedNodeName: String?
    var pairedNodeNum: UInt32?
    /// nil until the node's channel has been compared with the crew key (or no key exists yet).
    var crewMatch: Bool?
    var setup: MeshSetupState = .idle
    var setupNote: String?
    var pinSaved = false
    /// My own node's newest position (the node's GPS; Phase 7 may publish it as my location).
    var myNodeFix: MeshFix?
    /// Every node's newest position, mine included, keyed by node number; `CrewModel` attributes them to uids.
    var nodeFixes: [UInt32: MeshFix] = [:]
    var bluetoothState: BLECentralState?
    var banners: [MeshBanner] = []
    /// The connect guard found the node on another channel: setup is needed before anything can be heard.
    var nodeNeedsSetup = false
    var hasCrewKey = false

    @ObservationIgnored let services: Services
    /// Festy reads only the pairing keys of `app-state.json`, so MeshKit's pairing store owns that file.
    @ObservationIgnored let stateStore: FilePairingStateStore
    /// One store for the runtime's reads and the executor's writes.
    @ObservationIgnored let markStore: FileNodeMarkStore
    @ObservationIgnored var pairing = PairingState()
    /// False when the stored state could not be read or is from a newer app: never save over it.
    @ObservationIgnored var stateWritable = true
    @ObservationIgnored var invite: CrewInvite?
    /// Every change of identity reports the new session (or nil) through `onSessionChanged`.
    @ObservationIgnored var context: MeshContext? {
        didSet { if oldValue !== context { onSessionChanged?(context?.session) } }
    }
    /// The node for which the "not configured" banner already offered Reconnect (once, before the node is blamed).
    @ObservationIgnored var reconnectOfferedFor: String?
    @ObservationIgnored private var started = false
    /// Set by `stop()` and never cleared: a runtime is used once. Every suspension in the launch path re-checks it,
    /// so a teardown during a 5 s restore wait cannot leave a started session behind.
    @ObservationIgnored private(set) var stopped = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var pruneTask: Task<Void, Never>?
    @ObservationIgnored private var heard: [String: (listing: MeshNodeListing, seenMs: Int64)] = [:]
    @ObservationIgnored private var saveTail: Task<Void, Never>?
    @ObservationIgnored private var bluetoothTask: Task<Void, Never>?

    /// My node reached ready with the crew match: `CrewModel` records the node number at `meshNodes/$gid/$me`.
    @ObservationIgnored var onCrewReady: ((UInt32) -> Void)?
    /// `nodeFixes` changed: `CrewModel` re-merges the map.
    @ObservationIgnored var onNodeFixesChanged: (() -> Void)?
    /// A paired node was forgotten: `CrewModel` clears `meshNodes/$gid/$me`.
    @ObservationIgnored var onUnpaired: (() -> Void)?
    /// An authentic roster announce was heard: `CrewModel` records (nodeNum, uid, sentAtMs) in its roster.
    @ObservationIgnored var onRosterAnnounce: ((UInt32, String, Int64) -> Void)?
    /// An event (status, premade message, sharing change) was heard: `MeshEvents` routes it to a member.
    @ObservationIgnored var onIncomingEvent: ((UInt32, IncomingEvent) -> Void)?
    /// The node's session was made (a pair, or a reconnect at launch) or let go of (unpair, a failed pairing, `stop()`):
    /// the location selector is single use and is rebuilt on it. Fired synchronously when `context` changes, so a new
    /// session is reported before it starts and nil before the old one is stopped. Never start or stop the session.
    @ObservationIgnored var onSessionChanged: ((Session?) -> Void)?
    /// The crew's chat level, set by `CrewModel` from the resolved config; shown on the status row only.
    var chatLevel: ChatLevel = .quick
    /// What my announces say (my uid and trimmed profile name); nil until `CrewModel` sets it, and then nothing is sent.
    @ObservationIgnored var announceIdentity: (uid: String, displayName: String)? {
        didSet { announcer.identity = announceIdentity }
    }
    /// Announces per `RosterAnnouncePolicy`; sends through whichever engine the current context has.
    @ObservationIgnored private(set) lazy var announcer = MeshAnnounceDriver(nowMs: { [clock] in clock.nowMs() }) { [weak self] uid, name in
        guard let engine = self?.context?.engine else { return nil }
        return await engine.announce(uid: uid, displayName: name)
    }
    /// Which GPS feeds my location (MeshKit's selector, through `MyLocationDirector`); the status row and the map show it.
    var myLocationSource: LocationSourceKind = .phone
    /// My location as the selector says to draw it (live, aging through a switch, or last seen); nil without a selector.
    var myShownFix: ShownLocationFix?

    init(services: Services) {
        self.services = services
        stateStore = FilePairingStateStore(url: services.storage.appStateURL, clock: services.clock)
        markStore = FileNodeMarkStore(url: services.storage.nodeMarksURL)
    }

    /// The nodes the roster attributes (cloud and mesh): the stranger rule never fires for them.
    func setKnownNodes(_ nodes: Set<UInt32>) { announcer.setKnownNodes(nodes) }

    var clock: MeshClock { services.clock }
    var secrets: AppSecrets { services.secrets }
    var storage: MeshStorage { services.storage }

    /// Bluetooth off, not allowed or unsupported, in words; nil while it is fine or unknown.
    var bluetoothProblem: Explanation? { bluetoothState.flatMap(MeshWording.bluetoothProblem) }

    var isPaired: Bool { pairing.pairedPeripheralId != nil }

    /// The current node's session (nil while unpaired or torn down), for the location selector. Only read from it:
    /// starting and stopping belong to the runtime.
    var currentSession: Session? { context?.session }

    /// The link is up on the crew channel and an engine exists: an event sent now goes on the air.
    var isCrewReady: Bool { link.isReady && crewMatch == true && context?.engine != nil }

    // MARK: Launch

    /// Loads what was saved and, if a node was paired, reconnects to it.
    func start() async {
        guard !started, !stopped else { return }
        started = true
        do { try storage.prepare() } catch { report(error, id: "storage.prepare", persistent: true) }
        await loadState()
        guard !stopped else { return }
        await refreshPinState()
        guard !stopped else { return }
        await loadInvite()
        guard !stopped else { return }
        // Only a paired node touches the radio at launch; otherwise the first scan does (permission prompt then).
        if let id = pairing.pairedPeripheralId {
            watchBluetooth()
            await resumePairing(id: id)
        }
    }

    private func loadState() async {
        do {
            if let stored = try await stateStore.load() { pairing = stored }
        } catch {
            // Unreadable, or written by a newer app: run on defaults and leave the file alone.
            stateWritable = false
            report(error, id: "state.load", persistent: true)
        }
        pairedNodeName = pairing.pairedNodeName
        pairedNodeNum = pairing.pairedNodeNum
    }

    private func loadInvite() async {
        do { invite = try await secrets.loadInvite() } catch { invite = nil; report(error, id: "invite.load", persistent: true) }
        hasCrewKey = invite != nil
        // The Keychain is the truth for "which crew"; the state file only mirrors its id. A different crew's queue must
        // not come back under the new one.
        if let invite, pairing.crewKeyId != invite.crewKey.keyId {
            if let stale = CrewSwitch.staleKeyId(stored: pairing.crewKeyId, inviteKeyId: invite.crewKey.keyId) {
                storage.remove(storage.deliveryURL(keyId: stale))
            }
            pairing.crewName = invite.crewName
            pairing.crewKeyId = invite.crewKey.keyId
            persistState()
        }
    }

    /// The crew key changed (minted, adopted from the cloud, or gone): the live session switches crews in place.
    func adoptInvite(_ newInvite: CrewInvite?) async {
        if newInvite?.crewKey.keyId == invite?.crewKey.keyId, (newInvite == nil) == (invite == nil) { return }
        if let ctx = context { await detachCrew(from: ctx) }
        if let old = pairing.crewKeyId, old != newInvite?.crewKey.keyId { storage.remove(storage.deliveryURL(keyId: old)) }
        invite = newInvite
        hasCrewKey = newInvite != nil
        pairing.crewName = newInvite?.crewName
        pairing.crewKeyId = newInvite?.crewKey.keyId
        persistState()
        reconnectOfferedFor = nil
        await attachCurrentCrew()
    }

    // MARK: Pairing

    /// Reconnects after a launch. After a relaunch by iOS (state restoration) the system may still hold the link: the
    /// restored transport adopts it, and only for the node we paired.
    func resumePairing(id: String) async {
        link = .connecting
        let transport: MeshTransport?
        let restoreStartMs = clock.nowMs()
        let restored = await services.discovery.restoredTransport(matching: id)
        DiagnosticsLog.write(MeshDiagnostics.restoreLine(adopted: restored != nil, waitedMs: clock.nowMs() - restoreStartMs))
        if let restored {
            transport = restored
        } else {
            transport = services.discovery.transport(for: id, crew: invite?.crewKey, firstPairing: false)
        }
        // Torn down, or forgotten / re-paired by the user, during the restore wait: another flow owns `link` now.
        guard !stopped, context == nil, pairing.pairedPeripheralId == id else { return }
        guard let transport else {
            link = .error(Explanation(title: "Node not found", detail: "The saved node is not known to this phone any more.",
                                      advice: ["Forget the node and pair again"]))
            return
        }
        await startContext(nodeID: id, name: pairing.pairedNodeName, transport: transport, firstPairing: false)
    }

    func pair(id: String, name: String?) async {
        guard !stopped else { return }
        if context != nil { await unpair() }
        reconnectOfferedFor = nil
        stopScan()
        link = .connecting
        guard let transport = services.discovery.transport(for: id, crew: invite?.crewKey, firstPairing: true) else {
            link = .error(Explanation(title: "Node not found", detail: "This node is not known to the phone any more.",
                                      advice: ["Scan again and pick it from the list"]))
            return
        }
        await startContext(nodeID: id, name: name, transport: transport, firstPairing: true)
    }

    /// Stops the session and forgets the node. The crew key and the node's PIN stay.
    func unpair() async {
        if let ctx = context {
            context = nil
            await stopContext(ctx)
        }
        reconnectOfferedFor = nil
        let wasPaired = pairing.pairedPeripheralId != nil
        pairing.pairedPeripheralId = nil
        pairing.pairedNodeName = nil
        pairing.pairedNodeNum = nil
        persistState()
        resetNodeDerivedState()
        link = .idle
        if wasPaired { onUnpaired?() }
    }

    /// Drops the link and connects again on the same session, for a fresh handshake (the Reconnect banner action).
    /// The session is kept, not rebuilt: a transport has one reader of its events.
    func reconnect() async {
        guard let ctx = context, !setup.isBusy else { return }
        await ctx.session.stop()
        guard context === ctx else { return }
        await ctx.session.start()
    }

    /// A stopped runtime refuses to start anything; a context the runtime let go of while this ran (`stop()`, or a
    /// new `pair()`) is abandoned before its session starts, or stopped right after if the teardown landed during it.
    func startContext(nodeID: String, name: String?, transport: MeshTransport, firstPairing: Bool) async {
        guard !stopped else { return }
        // The radio gets the phone's clock after every handshake (MeshKit location rule 17).
        let session = Session(transport: transport, clock: clock, config: SessionConfig(autoReconnect: true),
                              setsRadioClock: true)
        let executor = NodeConfigExecutor(session: session, clock: clock, markStore: markStore)
        let ctx = MeshContext(nodeID: nodeID, displayName: name, session: session, executor: executor,
                              firstHandshakePending: firstPairing)
        context = ctx
        link = .connecting

        // Subscribe before anything starts: the first state and the handshake must not be missed.
        let sessionEvents = await session.sessionEvents()
        let senderEvents = await session.events()
        let executorStatus = await executor.statusChanges()
        let positions = await session.positions()
        guard !stopped, context === ctx else { return }
        spawn(ctx) { rt, ctx in
            for await event in sessionEvents {
                if Task.isCancelled { break }
                await rt.handle(event, ctx)
            }
        }
        spawn(ctx) { _, _ in
            // Packet results are only needed for pings and texts, neither of which festy sends yet; drain the stream.
            for await _ in senderEvents { if Task.isCancelled { break } }
        }
        spawn(ctx) { rt, ctx in
            for await status in executorStatus {
                if Task.isCancelled { break }
                await rt.handle(executorStatus: status, ctx)
            }
        }
        spawn(ctx) { rt, ctx in
            for await position in positions {
                if Task.isCancelled { break }
                rt.handle(position: position, ctx)
            }
        }
        let engine = invite == nil ? nil : await attachCrew(to: ctx)
        guard !stopped, context === ctx else { await stopContext(ctx); return }
        await session.start()
        guard !stopped, context === ctx else { await stopContext(ctx); return }
        await startEngine(engine, ctx)
    }

    /// Gives the context the current crew (`invite`): the engine that seals its envelopes, the readers of its streams
    /// and the connect guard, which removes a leftover SOS channel on this crew's node after every connect and reports
    /// a node that is not this crew's. Returns the engine, to be started with `startEngine` once the session runs.
    func attachCrew(to ctx: MeshContext) async -> DeliveryEngine? {
        guard let invite, ctx.engine == nil else { return nil }
        let engine = DeliveryEngine(cipher: CrewCipher(crewKey: invite.crewKey), sender: ctx.session,
                                    store: FileDeliveryStore(url: storage.deliveryURL(keyId: invite.crewKey.keyId)), clock: clock)
        ctx.engine = engine
        // The gate first: no envelope of this crew may reach a node that is not this crew's (spec 13.5).
        await ctx.session.requireCrew(invite.crewKey)
        let received = await ctx.session.receivedPackets()
        let updates = await engine.updates()
        spawn(ctx, crew: true) { _, ctx in
            for await packet in received {
                if Task.isCancelled { break }
                await ctx.engine?.handleInbound(packet)
            }
        }
        spawn(ctx, crew: true) { rt, ctx in
            for await update in updates {
                if Task.isCancelled { break }
                rt.handle(update, ctx)
            }
        }
        let guardEvents = await ctx.executor.startConnectGuard(crewKey: invite.crewKey)
        spawn(ctx, crew: true) { rt, ctx in
            for await event in guardEvents {
                if Task.isCancelled { break }
                await rt.handle(guardEvent: event, ctx)
            }
        }
        return engine
    }

    func startEngine(_ engine: DeliveryEngine?, _ ctx: MeshContext) async {
        guard let engine else { return }
        await engine.start()
    }

    /// Takes the crew off the context: the engine and the guard stop (the engine saves its queue first) and the
    /// session stops acting for a crew. The link is not touched.
    func detachCrew(from ctx: MeshContext) async {
        announcer.disconnect()                           // a new crew on the live link announces when its match holds
        let engine = ctx.engine
        ctx.engine = nil
        for task in ctx.crewTasks { task.cancel() }
        ctx.crewTasks.removeAll()
        await ctx.executor.stopConnectGuard()
        await engine?.stop()
        await ctx.session.requireCrew(nil)
        services.discovery.crewChanged(id: ctx.nodeID, crew: nil)
    }

    /// The crew changed on a live session: attach the new one, or none. What the node showed for the old crew
    /// (setup state, "not configured") is dropped; the guard's check of the ready session brings back what holds.
    func attachCurrentCrew() async {
        guard let ctx = context else { return }
        setup = .idle
        setupNote = nil
        nodeNeedsSetup = false
        removeBanners(prefix: "node.")
        removeBanners(prefix: "guard.")
        services.discovery.crewChanged(id: ctx.nodeID, crew: invite?.crewKey)
        let engine = await attachCrew(to: ctx)
        await startEngine(engine, ctx)
        await refreshPinState()
        await refreshStatus()
    }

    func spawn(_ ctx: MeshContext, crew: Bool = false, _ body: @escaping @MainActor (MeshRuntime, MeshContext) async -> Void) {
        let task = Task { [weak self, weak ctx] in
            guard let self, let ctx else { return }
            await body(self, ctx)
        }
        if crew { ctx.crewTasks.append(task) } else { ctx.tasks.append(task) }
    }

    func stopContext(_ ctx: MeshContext) async {
        announcer.disconnect()
        for task in ctx.tasks + ctx.crewTasks { task.cancel() }
        ctx.tasks.removeAll()
        ctx.crewTasks.removeAll()
        await ctx.executor.stopConnectGuard()
        await ctx.engine?.stop()
        await ctx.session.stop()
        // A new context on the same node (an abandoned start) still uses it.
        if context?.nodeID != ctx.nodeID { services.discovery.release(id: ctx.nodeID) }
    }

    /// Mirrors the phone's Bluetooth state. A simulated run has no radio to watch.
    private func watchBluetooth() {
        guard bluetoothTask == nil, let states = services.discovery.bluetoothStates() else { return }
        bluetoothTask = Task { [weak self] in
            for await state in states {
                guard let self, !Task.isCancelled else { return }
                self.bluetoothState = state
            }
        }
    }

    /// Stops everything (leaving the crew, sign-out, mesh disabled). Idempotent, and final: nothing starts afterwards.
    func stop() async {
        guard !stopped else { await saveTail?.value; return }
        stopped = true
        bluetoothTask?.cancel()
        bluetoothTask = nil
        stopScan()
        if let ctx = context {
            context = nil
            await stopContext(ctx)
        }
        await saveTail?.value
    }

    /// What the sheet shows about a node, cleared when the node goes.
    func resetNodeDerivedState() {
        pairedNodeName = nil
        pairedNodeNum = nil
        crewMatch = nil
        setup = .idle
        setupNote = nil
        nodeNeedsSetup = false
        pinSaved = false
        myNodeFix = nil
        if !nodeFixes.isEmpty {
            nodeFixes = [:]
            onNodeFixesChanged?()
        }
        removeBanners(prefix: "node.")
        removeBanners(prefix: "guard.")
    }

    // MARK: Scanning

    func startScan() {
        guard context == nil, scanTask == nil else { return }
        watchBluetooth()
        link = .scanning
        let discovery = services.discovery
        scanTask = Task { [weak self] in
            do {
                try await discovery.waitUntilReady()
            } catch {
                self?.scanEnded(with: error)
                return
            }
            do {
                for try await found in discovery.scan() {
                    if Task.isCancelled { return }
                    self?.hear(found)
                }
            } catch {
                self?.scanEnded(with: error)
            }
        }
        pruneTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self?.pruneHeard()
            }
        }
    }

    func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        pruneTask?.cancel()
        pruneTask = nil
        heard.removeAll()
        scanList = []
        if link == .scanning { link = .idle }
    }

    private func scanEnded(with error: Error) {
        guard !(error is CancellationError) else { return }
        scanTask = nil
        pruneTask?.cancel()
        pruneTask = nil
        link = .error(MeshWording.explain(error))
    }

    private func hear(_ found: DiscoveredNode) {
        let listing = MeshNodeListing(id: found.id, name: Self.cleanName(found.name), rssi: found.rssi,
                                      signalBars: Self.bars(rssi: found.rssi), isSimulated: services.isSimulated)
        heard[found.id] = (listing, clock.nowMs())
        publishHeard()
    }

    /// Listings not heard for 15 s are dropped (a node that moved away or was switched off).
    private func pruneHeard() {
        let before = heard.count
        let now = clock.nowMs()
        heard = heard.filter { now - $0.value.seenMs < 15_000 }
        if heard.count != before { publishHeard() }
    }

    private func publishHeard() {
        scanList = heard.values.map(\.listing).sorted { a, b in
            if a.rssi != b.rssi { return (a.rssi ?? Int.min) > (b.rssi ?? Int.min) }
            return (a.name, a.id) < (b.name, b.id)
        }
    }

    /// Any device can advertise any name: no control characters, bounded length.
    static func cleanName(_ name: String?) -> String {
        let cleaned = String((name ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(40))
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Meshtastic node" : cleaned
    }

    static func bars(rssi: Int?) -> Int {
        guard let rssi else { return 0 }
        switch rssi {
        case (-55)...: return 4
        case (-65)...: return 3
        case (-75)...: return 2
        case (-85)...: return 1
        default: return 0
        }
    }

    // MARK: Persistence and banners

    func persistState() {
        guard stateWritable else { return }
        let snapshot = pairing
        let store = stateStore
        let previous = saveTail
        saveTail = Task { [weak self] in
            await previous?.value
            do { try await store.save(snapshot) } catch { self?.report(error, id: "state.save", persistent: false) }
        }
    }

    /// An error as a banner: the explainer's words, never the error's own text (a path or a value could be in it).
    func report(_ error: Error, id: String, persistent: Bool) {
        setBanner(MeshBanner(id: id, kind: .error, explanation: MeshWording.explain(error), persistent: persistent))
    }

    func setBanner(_ banner: MeshBanner) {
        banners.removeAll { $0.id == banner.id }
        banners.append(banner)
    }

    func removeBanner(id: String) { banners.removeAll { $0.id == id } }
    func removeBanners(prefix: String) { banners.removeAll { $0.id.hasPrefix(prefix) } }
}
