import MapKit

/// Imperative camera commands for the map (the SwiftUI `Map` had `MapCameraPosition` for this).
@MainActor
final class MapController {
    weak var mapView: MKMapView?

    func setFollow(headingUp: Bool) {
        mapView?.setUserTrackingMode(headingUp ? .followWithHeading : .follow, animated: true)
    }

    /// Frames a rectangle, leaving the tracking mode so the map doesn't snap back to me.
    func show(_ rect: MKMapRect, edgePadding: UIEdgeInsets) {
        guard let mapView else { return }
        mapView.setUserTrackingMode(.none, animated: false)
        mapView.setVisibleMapRect(rect, edgePadding: edgePadding, animated: true)
    }

    var cameraHeading: Double { mapView?.camera.heading ?? 0 }
}
