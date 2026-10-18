import CoreLocation
import MeshKit
import FestyCore

/// The phone's GPS as MeshKit's `PhoneLocationProvider`, for ONE location selector. `start`/`stop` turn festy's
/// `LocationManager` on and off through `setRunning`; the fixes come from `CrewModel`, which still publishes every phone
/// fix itself (speed and course are not in a `LocationFix`). Main actor, like `CLLocationManager`.
///
/// `detach()` is the teardown: from then on a late `start`/`stop` from the old selector does nothing and its fix
/// streams end, so a selector that was replaced can never switch the phone's GPS for the next one.
@MainActor
final class PhoneLocationAdapter: PhoneLocationProvider {
    private var setRunning: ((Bool) -> Void)?
    private var outputs: [Int: AsyncStream<LocationFix>.Continuation] = [:]
    private var nextId = 0

    init(setRunning: @escaping (Bool) -> Void) {
        self.setRunning = setRunning
    }

    var isAttached: Bool { setRunning != nil }

    func start() async { setRunning?(true) }

    func stop() async { setRunning?(false) }

    func fixes() async -> AsyncStream<LocationFix> {
        var continuation: AsyncStream<LocationFix>.Continuation!
        let stream = AsyncStream<LocationFix> { continuation = $0 }
        guard isAttached else {
            continuation.finish()
            return stream
        }
        let id = nextId
        nextId += 1
        outputs[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.outputs[id] = nil }
        }
        return stream
    }

    /// A phone fix as the selector reads it: source phone, no node, accuracy nil when Core Location says invalid.
    func deliver(_ location: CLLocation, nowMs: Int64) {
        guard isAttached, !outputs.isEmpty else { return }
        let fix = LocationFix(
            lat: location.coordinate.latitude, lng: location.coordinate.longitude,
            altitudeM: location.verticalAccuracy >= 0 ? location.altitude : nil,
            accuracyM: PhoneFixFields.accuracyM(horizontalAccuracy: location.horizontalAccuracy),
            fixTimeMs: PhoneFixFields.fixTimeMs(timestampMs: Int64(location.timestamp.timeIntervalSince1970 * 1000), nowMs: nowMs),
            source: .phone)
        for output in outputs.values { output.yield(fix) }
    }

    /// Synchronous, before the old selector's async `stop()`: that stop must not turn off a GPS someone else now owns.
    func detach() {
        setRunning = nil
        let ending = outputs.values
        outputs.removeAll()
        for output in ending { output.finish() }
    }
}
