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
    /// Whether the phone's GPS feeds my location (full accuracy); false while off or only kept alive at low accuracy.
    var isRunning: Bool { mode == .full }
    private var highRate = false

    /// Full accuracy, asking for permission: the first start after sign-in, and any switch from off.
    func start() {
        mode = .full
        applyAccuracy()
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        onAuthorizationChange?(manager.authorizationStatus)
    }

    /// Stops position updates (heading is untouched: the compass is the phone's either way).
    func stop() {
        mode = .off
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
        if let last = locations.last { onFix?(last) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorizationChange?(manager.authorizationStatus)
        if mode.updating, manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }
}
