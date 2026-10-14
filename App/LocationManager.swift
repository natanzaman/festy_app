import CoreLocation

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

    /// Whether the phone's GPS is on (false while the paired node stands in for it).
    private(set) var isRunning = false

    func start() {
        isRunning = true
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        onAuthorizationChange?(manager.authorizationStatus)
    }

    /// Stops position updates (heading is untouched: the compass is the phone's either way).
    func stop() {
        isRunning = false
        manager.stopUpdatingLocation()
    }

    /// While someone is navigating to or from this phone, updates every second or two beat saving battery.
    func setHighRate(_ on: Bool) {
        manager.distanceFilter = on ? kCLDistanceFilterNone : 5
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
        if isRunning, manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }
}
