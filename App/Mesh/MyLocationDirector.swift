import CoreLocation
import Observation
import MeshKit
import FestyCore

/// Owns MeshKit's `LocationSourceSelector`, the location policy of record (rules 1-15): which GPS feeds my location,
/// the phone's or my node's. The selector is single use, so a NEW one is built for every session the runtime makes
/// (`onSessionChanged`); with no session (unpaired) there is none and the phone's GPS runs as always. This only feeds
/// the selector its inputs and acts on what it says: the phone's GPS runs while the phone feeds (`PhoneLocationAdapter`),
/// and every new fix of my node is published as mine while the node feeds. Owned by `CrewModel` while the runtime
/// exists. Default off: the flag stays off until hardware check B passes.
///
/// Races: everything an old selector's streams deliver is dropped once `generation` moved on (checked on the main actor
/// right before acting), and its phone adapter is detached synchronously before it is stopped.
@MainActor
final class MyLocationDirector {
    static let flagKey = "mesh.nodeIsPrimaryLocation"

    /// The local flag; `-meshNodePrimary` (DEBUG) turns it on for the run without touching the stored value.
    static var flagOn: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-meshNodePrimary") { return true }
        #endif
        return UserDefaults.standard.bool(forKey: flagKey)
    }

    /// The arrow and the finder want the phone's fast GPS (rule 8): set by `CrewModel` on navigation and scene changes.
    var navigatingInForeground = false {
        didSet {
            guard navigatingInForeground != oldValue else { return }
            let value = navigatingInForeground
            push { await $0.setNavigating(value) }
        }
    }
    /// The phone's location permission is denied or restricted (rule 14): set by `CrewModel`.
    var phoneDenied = false {
        didSet {
            guard phoneDenied != oldValue else { return }
            let value = phoneDenied
            push { await $0.setPhoneDenied(value) }
        }
    }

    private let runtime: MeshRuntime
    /// Turns the phone's GPS on or off (`CrewModel`); only the current selector's adapter reaches it.
    private let setPhoneGPS: (Bool) -> Void
    /// A new fix of my node while it feeds my location (`CrewModel.publishNodeFix`).
    private let onNodeFix: (LocationFix) -> Void

    private var selector: LocationSourceSelector?
    private var phone: PhoneLocationAdapter?
    /// Bumped on every session change and on `stop()`: work begun for an older selector does nothing after it.
    private var generation = 0
    private var tasks: [Task<Void, Never>] = []
    /// The input setters, one after another: separate tasks could reach the selector out of order.
    private var inputTail: Task<Void, Never>?
    private var lastCrewMatch = false
    private var stopped = false

    init(runtime: MeshRuntime, navigatingInForeground: Bool, phoneDenied: Bool,
         setPhoneGPS: @escaping (Bool) -> Void, onNodeFix: @escaping (LocationFix) -> Void) {
        self.runtime = runtime
        self.navigatingInForeground = navigatingInForeground
        self.phoneDenied = phoneDenied
        self.setPhoneGPS = setPhoneGPS
        self.onNodeFix = onNodeFix
        lastCrewMatch = runtime.crewMatch == true
        runtime.onSessionChanged = { [weak self] session in self?.sessionChanged(session) }
        observe()
        if let session = runtime.currentSession { sessionChanged(session) }
    }

    /// The runtime is going: the old selector can no longer touch the phone's GPS (the caller turns it back on).
    func stop() {
        guard !stopped else { return }
        stopped = true
        runtime.onSessionChanged = nil
        retire()
    }

    /// A phone fix from `LocationManager`, for the current selector (it decides what is shown; `CrewModel` publishes).
    func phoneFix(_ location: CLLocation) {
        phone?.deliver(location, nowMs: runtime.clock.nowMs())
    }

    // MARK: Selector lifecycle

    /// Fired synchronously by the runtime when its session changes: the old selector goes, a new one is built for the
    /// new session (not started yet: the selector starts on the phone and learns "connected" from the session).
    private func sessionChanged(_ session: Session?) {
        guard !stopped else { return }
        retire()
        setPhoneGPS(true)                                   // no selector, or a new one starting on the phone (rule 2)
        guard let session else { return }
        let gen = generation
        let adapter = PhoneLocationAdapter { [weak self] on in
            guard let self, !self.stopped, self.generation == gen else { return }
            self.setPhoneGPS(on)
        }
        phone = adapter
        let clock = runtime.clock
        tasks.append(Task { [weak self] in
            let availability = await LocationSourceSelector.availability(from: session)
            guard let self, self.generation == gen else { return }
            // My own node's NodeDB position seeds my location on connect (MeshKit drops an own seed over 10 min old).
            let node = NodeLocationSource(positions: { await session.positions(replayCurrent: true) },
                                          myNodeNum: { await session.myNode()?.nodeNum }, clock: clock)
            let selector = LocationSourceSelector(
                node: node, phone: PhoneLocationSource(provider: adapter), nodeAvailability: availability, clock: clock,
                allowed: Self.flagOn, nodePaired: true, crewMatch: self.lastCrewMatch,
                navigating: self.navigatingInForeground, phoneDenied: self.phoneDenied)
            self.selector = selector
            // Subscribe before it starts, so its first source and fix are not missed.
            let active = await selector.activeChanges()
            let shown = await selector.shownFixChanges()
            let fixes = await selector.myLocation()
            guard self.generation == gen else { return }
            self.read(active, gen) { $0.activeChanged($1) }
            self.read(shown, gen) { director, value in director.runtime.myShownFix = value }
            self.read(fixes, gen) { director, fix in if fix.source == .node { director.onNodeFix(fix) } }
            await selector.start()
            // Replaced while it started: `retire` may have stopped it before `start` ran.
            if self.generation != gen { await selector.stop() }
        })
    }

    /// Lets go of the current selector: nothing it says is acted on any more, its adapter is detached, and it is
    /// stopped in the background (its last `stop` of the phone source is a no-op).
    private func retire() {
        generation += 1
        for task in tasks { task.cancel() }
        tasks.removeAll()
        inputTail = nil
        phone?.detach()
        phone = nil
        runtime.myLocationSource = .phone
        runtime.myShownFix = nil
        if let old = selector {
            selector = nil
            Task { await old.stop() }
        }
    }

    private func read<T: Sendable>(_ stream: AsyncStream<T>, _ gen: Int, _ act: @escaping (MyLocationDirector, T) -> Void) {
        tasks.append(Task { [weak self] in
            for await value in stream {
                guard let self, self.generation == gen, !Task.isCancelled else { return }
                act(self, value)
            }
        })
    }

    private func activeChanged(_ active: LocationSourceSelector.Active) {
        let source: LocationSourceKind = active == .node ? .node : .phone
        guard source != runtime.myLocationSource else { return }
        runtime.myLocationSource = source
        DiagnosticsLog.write("my location source=\(source.rawValue)")
    }

    // MARK: Inputs

    /// Sends an input to the current selector, in order. A selector not built yet reads the current values when it is.
    private func push(_ op: @escaping @Sendable (LocationSourceSelector) async -> Void) {
        guard let selector else { return }
        let previous = inputTail
        inputTail = Task {
            await previous?.value
            await op(selector)
        }
    }

    /// Re-registers after every change: observation tracking fires once, before the value is written, so the value is
    /// read on the next turn of the main actor.
    private func observe() {
        guard !stopped else { return }
        withObservationTracking {
            _ = runtime.crewMatch
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.crewMatchChanged()
                self.observe()
            }
        }
    }

    private func crewMatchChanged() {
        let match = runtime.crewMatch == true
        guard match != lastCrewMatch else { return }
        lastCrewMatch = match
        push { await $0.setCrewMatch(match) }
    }
}
