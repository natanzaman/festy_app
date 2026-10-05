import Foundation
import CoreMotion
import NearbyInteraction
import FestyCore

/// Precise finding with ultra-wideband: two phones that both have Festy open measure the distance and direction between
/// them to within a step or two. The request and each phone's discovery token travel through the database; after that the
/// phones talk directly.
@MainActor
@Observable
final class PreciseFinder: NSObject, NISessionDelegate {
    enum Phase: Equatable {
        case idle
        case asking(String)        // I asked this uid; waiting for them to accept
        case incoming(String)      // this uid is asking to find me; waiting for me to answer
        case ranging(String)       // measuring against this uid
    }

    private(set) var phase: Phase = .idle
    private(set) var distance: Float?
    private(set) var direction: SIMD3<Float>?
    private(set) var message: String?
    private(set) var horizontalAngle: Float?          // radians to the right of straight ahead, from camera assistance
    private(set) var convergenceHint: String?          // what to do so the camera can work out direction
    private(set) var isConverged = false
    private(set) var trend: DistanceTrend.Direction?        // closer / farther / steady over the last couple of seconds
    private(set) var convergenceReasons: [String] = []     // which calibration steps the camera is still waiting for
    private(set) var signalLost = false              // no measurements for a few seconds while ranging
    private(set) var updates = 0                       // how many measurements have arrived this session
    private(set) var lastEvent = ""                   // the latest thing the session reported, for diagnosing a stuck connection

    /// The 16 Pro-class phones cannot measure direction with the radios alone, so their arrow comes from the camera,
    /// which has to be calibrated by moving the phone first.
    static var needsCamera: Bool { !NISession.deviceCapabilities.supportsDirectionMeasurement }

    /// False on the simulator and on phones without a UWB chip.
    static var isSupported: Bool { NISession.deviceCapabilities.supportsPreciseDistanceMeasurement }

    @ObservationIgnored private var store: LocationStore?
    @ObservationIgnored private var groupId = ""
    @ObservationIgnored private var myUid = ""
    @ObservationIgnored private var session: NISession?
    @ObservationIgnored private var incomingRequest: FindRequest?
    @ObservationIgnored private var peerToken: NIDiscoveryToken?
    @ObservationIgnored private var isAnswering = false
    @ObservationIgnored private var held = HeldArrow()
    @ObservationIgnored private var distanceTrend = DistanceTrend()
    @ObservationIgnored private var latestGravity: Vector3?
    @ObservationIgnored private var lastMotionTime: TimeInterval?
    @ObservationIgnored private var lastUpdateAt = Date()
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var convergenceText = "unknown"
    @ObservationIgnored private var hintSetAt = Date.distantPast
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var lastPublish = Date.distantPast
    @ObservationIgnored private var publishCount = 0
    @ObservationIgnored private let motion = CMMotionManager()      // tells how the phone is held (flat, upright, tilted)
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var sessionNode: String?            // whose finds/ node this session lives at
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var outgoingTask: Task<Void, Never>?
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?

    var isActive: Bool { phase != .idle }

    /// The steadied arrow angle (degrees clockwise from straight ahead) and whether it is an old one being held.
    /// The camera hint, kept on screen for a couple of seconds so it doesn't flicker as the algorithm's state flips.
    func hint(at date: Date) -> String? {
        date.timeIntervalSince(hintSetAt) <= 2.5 ? convergenceHint : nil
    }

    /// The arrow angle (degrees clockwise from straight ahead) and how long ago a reading last confirmed it. It is kept
    /// when readings stop, and turned with the phone, so the screen can fade it by age rather than lose it.
    func arrow(at date: Date) -> (angle: Double, age: TimeInterval)? { held.value(at: date.timeIntervalSinceReferenceDate) }

    private func note(_ text: String) {
        lastEvent = text
        DiagnosticsLog.write("NI " + text)
    }

    // MARK: Lifecycle

    func attach(store: LocationStore, groupId: String, myUid: String) {
        detach()
        self.store = store; self.groupId = groupId; self.myUid = myUid
        watchTask = Task { [weak self] in
            for await request in store.watchFind(groupId: groupId, targetUid: myUid) { self?.handleIncoming(request) }
        }
    }

    func detach() {
        reset(notify: true)
        watchTask?.cancel(); watchTask = nil
    }

    // MARK: I am looking for someone

    func start(target: String) async {
        guard phase == .idle, !isStarting, let store else { return }
        isStarting = true
        defer { isStarting = false }
        let caps = NISession.deviceCapabilities
        note("start target=\(target.prefix(6)) preciseDistance=\(caps.supportsPreciseDistanceMeasurement) direction=\(caps.supportsDirectionMeasurement) camera=\(caps.supportsCameraAssistance)")
        guard Self.isSupported else { message = "This iPhone can't do precise finding."; return }
        guard let (session, token) = makeSession() else { message = "Couldn't start precise finding."; return }
        self.session = session
        sessionNode = target
        message = nil
        phase = .asking(target)
        do {
            try await store.createFind(groupId: groupId, targetUid: target, fromToken: token)
        } catch {
            finish("Couldn't ask them: " + error.localizedDescription)
            return
        }
        outgoingTask = Task { [weak self] in
            for await request in store.watchFind(groupId: self?.groupId ?? "", targetUid: target) { self?.handleOutgoing(request, target: target) }
        }
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if case .asking = self?.phase { self?.finish("No answer. They may have Festy closed.") }
        }
    }

    private func handleOutgoing(_ request: FindRequest?, target: String) {
        note("requester sees \(request.map { "status=\($0.status.rawValue) toToken=\($0.toToken != nil)" } ?? "no request") phase=\(phase)")
        guard sessionNode == target, phase == .asking(target) || phase == .ranging(target) else { return }
        guard let request else { finish(phase == .ranging(target) ? "They stopped." : "The request was cancelled."); return }
        switch request.status {
        case .accepted:
            guard phase == .asking(target), let encoded = request.toToken else { return }
            guard let peer = Self.decode(encoded) else { note("requester: couldn't decode the target's token"); return }
            timeoutTask?.cancel()
            peerToken = peer
            note("requester: accepted, running session (peer token \(encoded.count) chars)")
            session?.run(configuration(peer: peer))
            phase = .ranging(target)
            startWatchdog(peer: peer)
        case .declined: finish("They declined.")
        case .ended: finish("They stopped.")
        case .requested: break
        }
    }

    // MARK: Someone is looking for me

    private func handleIncoming(_ request: FindRequest?) {
        note("incoming \(request.map { "from=\($0.from.prefix(6)) status=\($0.status.rawValue)" } ?? "none") phase=\(phase)")
        guard let request else {
            incomingRequest = nil
            switch phase {
            case .incoming: phase = .idle                                           // they withdrew
            case .ranging where sessionNode == myUid: finish("They stopped.")
            default: break
            }
            return
        }
        switch request.status {
        case .requested:
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            guard phase == .idle, request.isFresh(nowMs: now) else { return }
            incomingRequest = request
            message = nil
            phase = .incoming(request.from)
        case .ended, .declined:
            if sessionNode == myUid, phase != .idle { finish("They stopped.") }
        case .accepted: break
        }
    }

    func accept() async {
        // A double tap, or a second event, must not start a second session and answer twice.
        guard !isAnswering, case .incoming(let from) = phase, let store, let encoded = incomingRequest?.fromToken,
              let peer = Self.decode(encoded) else { return }
        isAnswering = true
        defer { isAnswering = false }
        guard Self.isSupported else {
            try? await store.answerFind(groupId: groupId, targetUid: myUid, accept: false, toToken: nil)
            finish("This iPhone can't do precise finding.", keepNode: true)
            return
        }
        guard let (session, token) = makeSession() else { return }
        self.session = session
        sessionNode = myUid
        do {
            try await store.answerFind(groupId: groupId, targetUid: myUid, accept: true, toToken: token)
        } catch {
            finish("Couldn't answer: " + error.localizedDescription, keepNode: true)
            return
        }
        peerToken = peer
        note("target: answered, running session")
        session.run(configuration(peer: peer))
        phase = .ranging(from)
        startWatchdog(peer: peer)
    }

    func decline() async {
        guard case .incoming = phase, let store else { return }
        try? await store.answerFind(groupId: groupId, targetUid: myUid, accept: false, toToken: nil)
        incomingRequest = nil
        phase = .idle
    }

    /// Either side stops: the session ends and the request is removed so the other phone sees it.
    func stop() { finish(nil) }

    // MARK: Internals

    /// While ranging: logs a heartbeat, and if measurements stop for a few seconds, says so and restarts the session once
    /// every few seconds. (One phone was seen to stall while the other carried on.)
    private func startWatchdog(peer: NIDiscoveryToken) {
        if motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive {
            motion.deviceMotionUpdateInterval = 0.05
            lastMotionTime = nil
            motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
                guard let self, let data else { return }
                let gravity = Vector3(data.gravity.x, data.gravity.y, data.gravity.z)
                self.latestGravity = gravity
                // Turn the held arrow with the phone, so it keeps pointing at the same spot while readings are missing.
                if let last = self.lastMotionTime, data.timestamp - last < 0.5 {
                    let rate = Vector3(data.rotationRate.x, data.rotationRate.y, data.rotationRate.z)
                    self.held.turn(counterclockwise: Navigation.yawChange(rotationRate: rate, gravity: gravity, dt: data.timestamp - last))
                }
                self.lastMotionTime = data.timestamp
            }
        }
        watchdog?.cancel()
        lastUpdateAt = Date()
        watchdog = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, case .ranging = self.phase else { return }
                if self.isSuspended { self.lastUpdateAt = Date(); continue }      // nothing arrives while Festy is off screen
                tick += 1
                let gap = Date().timeIntervalSince(self.lastUpdateAt)
                if tick % 3 == 0 {
                    self.note(String(format: "ranging: updates=%d gap=%.1fs distance=%@ direction=%@ angle=%@ convergence=%@ thermal=%d",
                                     self.updates, gap, self.distance.map { String(format: "%.2f", $0) } ?? "nil",
                                     self.direction == nil ? "nil" : "yes", self.horizontalAngle == nil ? "nil" : "yes",
                                     self.convergenceText, ProcessInfo.processInfo.thermalState.rawValue))
                }
                if gap > 4 {
                    if !self.signalLost { self.note("no measurements for \(Int(gap))s; restarting the session") }
                    self.signalLost = true
                    if tick % 4 == 0 { self.session?.run(self.configuration(peer: peer)) }
                }
            }
        }
    }

    private func makeSession() -> (NISession, String)? {
        let session = NISession()
        session.delegate = self
        guard let token = session.discoveryToken,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true) else { return nil }
        return (session, data.base64EncodedString())
    }

    /// Camera assistance lets a phone work out direction with its camera. The 16 Pro cannot measure direction with the
    /// ultra-wideband radios alone, so without it the arrow never appears there.
    private func configuration(peer: NIDiscoveryToken) -> NINearbyPeerConfiguration {
        let configuration = NINearbyPeerConfiguration(peerToken: peer)
        configuration.isCameraAssistanceEnabled = NISession.deviceCapabilities.supportsCameraAssistance
        return configuration
    }

    private static func decode(_ base64: String) -> NIDiscoveryToken? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: NIDiscoveryToken.self, from: data)
    }

    private func finish(_ text: String?, keepNode: Bool = false) {
        if let node = sessionNode, !keepNode, let store {
            let group = groupId
            Task { try? await store.endFind(groupId: group, targetUid: node) }
        }
        reset(notify: false)
        message = text
    }

    private func reset(notify: Bool) {
        if notify, let node = sessionNode, let store {
            let group = groupId
            Task { try? await store.endFind(groupId: group, targetUid: node) }
        }
        session?.invalidate(); session = nil
        motion.stopDeviceMotionUpdates()
        watchdog?.cancel(); watchdog = nil; signalLost = false; isSuspended = false; isConverged = false; convergenceReasons = []; trend = nil; distanceTrend.reset(); held.reset(); latestGravity = nil
        outgoingTask?.cancel(); outgoingTask = nil
        timeoutTask?.cancel(); timeoutTask = nil
        sessionNode = nil; incomingRequest = nil; peerToken = nil
        distance = nil; direction = nil; horizontalAngle = nil; convergenceHint = nil; updates = 0
        phase = .idle
    }

    // MARK: NISessionDelegate

    nonisolated func session(_ session: NISession, didUpdate nearbyObjects: [NINearbyObject]) {
        guard let object = nearbyObjects.first else {
            Task { @MainActor in self.note("update with no objects") }
            return
        }
        let distance = object.distance, direction = object.direction, angle = object.horizontalAngle
        Task { @MainActor in
            var raw: Double?
            let gravity = self.latestGravity
            if let direction {
                // Turned into a screen angle using how the phone is held; the old x/z shortcut only worked upright.
                raw = Navigation.screenAngle(direction: Vector3(Double(direction.x), Double(direction.y), Double(direction.z)), gravity: gravity)
            } else if let angle { raw = Double(angle) * 180 / .pi }
            let now = Date()
            if let raw { self.held.add(raw, at: now.timeIntervalSinceReferenceDate, closeRange: (distance ?? 99) < 2) }
            self.lastUpdateAt = now
            self.signalLost = false
            self.updates += 1
            if self.updates <= 3 || self.updates % 100 == 0 {
                self.note("update #\(self.updates) distance=\(distance.map { String(format: "%.2f", $0) } ?? "nil") direction=\(direction == nil ? "nil" : "yes") angle=\(angle == nil ? "nil" : "yes")")
            }
            // About 45 readings arrive each second; redrawing the screen that often only burns battery and CPU.
            if now.timeIntervalSince(self.lastPublish) >= 0.1 {
                self.lastPublish = now
                self.publishCount += 1
                if self.publishCount % 10 == 0 {                      // once a second: the raw values, for checking the arrow's maths
                    let v = direction.map { String(format: "(%.2f, %.2f, %.2f)", $0.x, $0.y, $0.z) } ?? "nil"
                    let a = angle.map { String(format: "%.0f", Double($0) * 180 / .pi) } ?? "nil"
                    let g = gravity.map { String(format: "(%.2f, %.2f, %.2f)", $0.x, $0.y, $0.z) } ?? "nil"
                    self.note("raw direction=\(v) gravity=\(g) cameraAngle=\(a)deg distance=\(distance.map { String(format: "%.2f", $0) } ?? "nil") arrow=\(self.held.value(at: now.timeIntervalSinceReferenceDate).map { String(format: "%.0f", $0.angle) } ?? "nil")deg")
                }
                self.horizontalAngle = angle
                self.distance = distance; self.direction = direction
                if let distance {
                    self.distanceTrend.add(Double(distance), at: now.timeIntervalSinceReferenceDate)
                    self.trend = self.distanceTrend.direction()
                }
            }
        }
    }

    nonisolated func session(_ session: NISession, didRemove nearbyObjects: [NINearbyObject], reason: NINearbyObject.RemovalReason) {
        Task { @MainActor in
            self.note("removed, reason=\(reason == .peerEnded ? "peerEnded" : "timeout")")
            if reason == .peerEnded { self.finish("They stopped.") }
            else { self.distance = nil; self.direction = nil; self.message = "Lost the signal. Stay in sight of each other." }
        }
    }

    nonisolated func session(_ session: NISession, didInvalidateWith error: Error) {
        Task { @MainActor in
            guard self.session === session else { return }
            let code = (error as NSError).code
            self.note("invalidated: \(error.localizedDescription) (code \(code))")
            self.finish("Precise finding stopped: " + error.localizedDescription + " (code \(code))")
        }
    }

    nonisolated func session(_ session: NISession, didUpdateAlgorithmConvergence convergence: NIAlgorithmConvergence, for object: NINearbyObject?) {
        var hint: String?
        var names: [String] = []
        var converged = false
        switch convergence.status {
        case .converged: converged = true
        case .notConverged(let reasons):
            if reasons.contains(.insufficientLighting) { names.append("lighting"); hint = "Too dark for the camera to help." }
            if reasons.contains(.insufficientHorizontalSweep) { names.append("horizontalSweep"); hint = hint ?? "Sweep your phone slowly left and right." }
            if reasons.contains(.insufficientVerticalSweep) { names.append("verticalSweep"); hint = hint ?? "Tilt your phone slowly up and down." }
            if reasons.contains(.insufficientMovement) { names.append("movement"); hint = hint ?? "Move a little (walk or sway) so the camera can lock on." }
        default: break
        }
        let text = converged ? "converged" : "notConverged[\(names.joined(separator: ","))]"
        Task { @MainActor in
            if self.convergenceText != text { self.note("convergence \(self.convergenceText) -> \(text)") }
            self.convergenceText = text
            self.isConverged = converged
            self.convergenceReasons = names
            if let hint { self.convergenceHint = hint; self.hintSetAt = Date() }
        }
    }

    nonisolated func sessionWasSuspended(_ session: NISession) {
        Task { @MainActor in self.isSuspended = true; self.note("suspended"); self.message = "Paused. Keep Festy open on your screen." }
    }

    nonisolated func sessionSuspensionEnded(_ session: NISession) {
        Task { @MainActor in
            self.isSuspended = false
            self.note("suspension ended")
            self.message = nil
            // After a suspension the same configuration has to be run again.
            if case .ranging = self.phase, let peer = self.peerToken { self.session?.run(self.configuration(peer: peer)) }
        }
    }
}
