import CoreLocation
import FestyCore

/// Core Location wrapper: best accuracy, 5 m distance filter (schema starting values).
/// Uses When In Use plus the location background mode: a crew that started sharing while the app was open
/// keeps updating with the screen locked (iOS shows the blue status-bar indicator). This is the schema's
/// "When In Use + background mode" option, chosen over Always because it is a far lighter permission ask.
final class LocationManager: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var onFix: ((CLLocation) -> Void)?
    var onAuthorizationChange: ((CLAuthorizationStatus) -> Void)?
    var onHeading: ((Double?) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
    }

    /// How Core Location runs (`PhoneGPSMode`): `.low` keeps the session alive in the background while the node feeds.
    private(set) var mode: PhoneGPSMode = .off
    /// Set when the mode goes low → full, cleared by the first fix after it: fixes stamped earlier are low mode's.
    private var fullSinceMs: Int64?
    private var highRate = false

    /// Full accuracy, asking for permission: the first start after sign-in, and any switch from off.
    func start() {
        mode = .full
        fullSinceMs = nil
        applyAccuracy()
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        onAuthorizationChange?(manager.authorizationStatus)
    }

    /// Stops position updates (heading is untouched: the compass is the phone's either way).
    func stop() {
        mode = .off
        fullSinceMs = nil
        manager.stopUpdatingLocation()
    }

    /// Moves to `new`. Low ↔ full only changes accuracy and the filter, so Core Location's session is never broken
    /// in the background. Starting `.low` from `.off` happens as the app goes to the background; whether a start at
    /// exactly that moment holds the session is UNVERIFIED on hardware (check B).
    func setMode(_ new: PhoneGPSMode) {
        guard new != mode else { return }
        switch new {
        case .off:
            stop()
        case .full where mode == .off:
            start()
        case .full, .low:
            let wasOff = mode == .off
            fullSinceMs = new == .full ? Int64(Date().timeIntervalSince1970 * 1000) : nil
            mode = new
            applyAccuracy()
            if wasOff { manager.startUpdatingLocation() }
        }
    }

    /// While someone is navigating to or from this phone, updates every second or two beat saving battery.
    func setHighRate(_ on: Bool) {
        highRate = on
        applyAccuracy()
    }

    private func applyAccuracy() {
        if mode == .low {
            manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
            manager.distanceFilter = PhoneGPSMode.lowDistanceFilterM
        } else {
            manager.desiredAccuracy = kCLLocationAccuracyBest
            manager.distanceFilter = highRate ? kCLDistanceFilterNone : 5
        }
    }

    /// Compass heading is only needed while the app is on screen, so it is switched off in the background to save battery.
    func setHeadingEnabled(_ on: Bool) {
        guard CLLocationManager.headingAvailable() else { onHeading?(nil); return }
        if on {
            manager.headingFilter = 2                       // degrees of change before an update
            manager.startUpdatingHeading()
        } else {
            manager.stopUpdatingHeading()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { onHeading?(nil); return }
        onHeading?(newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading)
    }

    func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool { true }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        let stampMs = Int64(last.timestamp.timeIntervalSince1970 * 1000)
        let accuracyM = last.horizontalAccuracy >= 0 ? last.horizontalAccuracy : nil
        guard PhoneGPSMode.accepts(fixTimestampMs: stampMs, accuracyM: accuracyM, fullSinceMs: fullSinceMs) else { return }
        if mode == .full { fullSinceMs = nil }
        onFix?(last)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorizationChange?(manager.authorizationStatus)
        if mode.updating, manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }

    /// Core Location reports a refusal here too (not only through the authorization callback): treat `.denied` as a
    /// denial so the location-off state shows. `locationUnknown` is transient and ignored.
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard (error as? CLError)?.code == .denied else { return }
        // Only a real denial: a `.denied` error can arrive while access is still granted.
        let s = manager.authorizationStatus
        guard LocationAuth.deniedOnError(isDeniedError: true, isDeniedStatus: s == .denied || s == .restricted) else { return }
        onAuthorizationChange?(s)
        manager.stopUpdatingLocation()
    }
}
