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

    /// One zoom step, like Apple Maps' + and −: halves or doubles the height of the camera over the same spot, keeping the heading
    /// and tilt. While the map follows me MapKit ignores `setCamera`, so the zoom range is squeezed to the new height for a moment
    /// (the camera obeys that even when following), then opened up again so pinching is free.
    func zoom(in zoomIn: Bool) {
        guard let mapView, let camera = mapView.camera.copy() as? MKMapCamera else { return }
        let target = min(max(camera.centerCoordinateDistance * (zoomIn ? 0.5 : 2), Self.nearest), Self.farthest)
        camera.centerCoordinateDistance = target
        reopenZoomRange?.cancel()
        if mapView.userTrackingMode != .none {
            if originalZoomRange == nil { originalZoomRange = mapView.cameraZoomRange }
            if let squeezed = MKMapView.CameraZoomRange(minCenterCoordinateDistance: target, maxCenterCoordinateDistance: target) {
                mapView.setCameraZoomRange(squeezed, animated: true)
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, let original = self.originalZoomRange else { return }
                self.mapView?.setCameraZoomRange(original, animated: false)
                self.originalZoomRange = nil
            }
            reopenZoomRange = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
        } else {
            mapView.setCamera(camera, animated: true)
        }
    }

    private var reopenZoomRange: DispatchWorkItem?
    private var originalZoomRange: MKMapView.CameraZoomRange?

    /// Camera heights in metres: about a building, and about a country.
    static let nearest = 60.0
    static let farthest = 3_000_000.0

    var cameraHeading: Double { mapView?.camera.heading ?? 0 }
}
