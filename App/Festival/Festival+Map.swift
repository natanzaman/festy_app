import MapKit
import FestyCore

extension Festival {
    /// The festival's bounds as a map rectangle, with a little air around it.
    var mapRect: MKMapRect {
        let b = bounds
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: b.north, longitude: b.west))
        let c = MKMapPoint(CLLocationCoordinate2D(latitude: b.south, longitude: b.east))
        let rect = MKMapRect(x: min(a.x, c.x), y: min(a.y, c.y), width: abs(a.x - c.x), height: abs(a.y - c.y))
        return rect.insetBy(dx: -rect.width * 0.08, dy: -rect.height * 0.08)
    }

    /// Metres from a point to the nearest part of the festival (0 inside it).
    func distance(from c: CLLocationCoordinate2D) -> CLLocationDistance {
        let b = bounds
        let clamped = CLLocation(latitude: min(max(c.latitude, b.south), b.north), longitude: min(max(c.longitude, b.west), b.east))
        return clamped.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
    }
}
