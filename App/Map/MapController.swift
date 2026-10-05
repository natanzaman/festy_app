import MapKit

/// Imperative camera commands for the map (the SwiftUI `Map` had `MapCameraPosition` for this).
@MainActor
final class MapController {
    weak var mapView: MKMapView?

    func setFollow(headingUp: Bool) {
        mapView?.setUserTrackingMode(headingUp ? .followWithHeading : .follow, animated: true)
    }

    /// Frames a rectangle, leaving the tracking mode so the map doesn't snap back to me.
    func show(_ rect: MKMapRect, edgePadding: UIEdgeInsets, attempt: Int = 0) {
        guard let mapView else { return }
        // Right after the screen appears the map has no size yet and would ignore the request: try again shortly.
        guard mapView.bounds.width > 0, mapView.bounds.height > 0 else {
            guard attempt < 20 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.show(rect, edgePadding: edgePadding, attempt: attempt + 1)
            }
            return
        }
        mapView.setUserTrackingMode(.none, animated: false)
        mapView.setVisibleMapRect(rect, edgePadding: edgePadding, animated: true)
    }

    var cameraHeading: Double { mapView?.camera.heading ?? 0 }
}
