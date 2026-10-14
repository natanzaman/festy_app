import Foundation
import Observation
import FestyCore

/// Feeds `MyLocationPolicy` and acts on its answer: with the node as my location the phone's GPS stops and every new
/// fix of my own node is published as mine; with the phone's it runs as always and node fixes stay on the mesh.
/// The switching rules (hysteresis) live in the policy; this only gathers the inputs, on every runtime change it can
/// observe, on navigation and foreground changes, and on a 15 s timer for the ages. Owned by `CrewModel` while the
/// runtime exists. Default off: the flag stays off until hardware check B passes.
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

    private(set) var source: MyLocationPolicy.Source = .phone
    /// The arrow and the finder want the phone's fast GPS: set by `CrewModel` on navigation and scene changes.
    var navigatingInForeground = false {
        didSet { if navigatingInForeground != oldValue { evaluate() } }
    }
    var onSourceChanged: ((MyLocationPolicy.Source) -> Void)?
    var onNodeFix: ((MeshFix) -> Void)?

    private let runtime: MeshRuntime
    private let nowMs: () -> Int64
    private var policy = MyLocationPolicy()
    private var readySinceMs: Int64?
    private var lastSwitchMs: Int64?
    private var lastPublished: MeshFix?
    private var timer: Task<Void, Never>?
    private var stopped = false

    init(runtime: MeshRuntime, nowMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.runtime = runtime
        self.nowMs = nowMs
        observe()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.evaluate()
            }
        }
    }

    /// The runtime is going: the phone's GPS is the source again (the caller restarts it).
    func stop() {
        stopped = true
        timer?.cancel()
        timer = nil
        runtime.myLocationSource = .phone
    }

    /// Re-registers after every change: observation tracking fires once, before the value is written, so the
    /// evaluation runs on the next turn of the main actor, where the new value is readable.
    private func observe() {
        guard !stopped else { return }
        withObservationTracking {
            _ = runtime.link
            _ = runtime.crewMatch
            _ = runtime.myNodeFix
            _ = runtime.pairedNodeNum
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.evaluate()
                self.observe()
            }
        }
    }

    func evaluate() {
        guard !stopped else { return }
        let now = nowMs()
        if runtime.link.isReady {
            if readySinceMs == nil { readySinceMs = now }
        } else {
            readySinceMs = nil
        }
        let inputs = MyLocationPolicy.Inputs(
            flagOn: Self.flagOn, nodePaired: runtime.isPaired, nodeConnected: runtime.link.isReady,
            crewMatch: runtime.crewMatch == true, nodeFixAgeMs: runtime.myNodeFixAgeMs(nowMs: now),
            connectedForMs: readySinceMs.map { now - $0 }, navigatingInForeground: navigatingInForeground,
            lastSwitchAgoMs: lastSwitchMs.map { now - $0 })
        let decided = policy.decide(inputs)
        if decided != source {
            source = decided
            lastSwitchMs = now
            runtime.myLocationSource = decided
            onSourceChanged?(decided)
        }
        if source == .node, let fix = runtime.myNodeFix, fix != lastPublished {
            lastPublished = fix
            onNodeFix?(fix)
        }
    }
}
