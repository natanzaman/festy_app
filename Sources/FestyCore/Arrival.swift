import Foundation
import CoreLocation

/// "I'm going there" flips to "here" when my fix lands within about 25 m of the spot (schema starting value).
public enum Arrival {
    public static let radiusMeters: Double = 25

    /// Refs of pins I marked "going" that this fix puts me at, and that are not already "here".
    public static func arrivedRefs(fix: CLLocationCoordinate2D, accuracy: Double?, pins: [String: Pin],
                                   myIntents: [String: Intent]) -> [String] {
        // A very inaccurate fix could be hundreds of metres off; don't claim arrival on it.
        if let accuracy, accuracy > 50 { return [] }
        let here = CLLocation(latitude: fix.latitude, longitude: fix.longitude)
        return pins.compactMap { id, pin in
            let ref = Pin.ref(id)
            guard myIntents[ref]?.status == .going else { return nil }
            let distance = here.distance(from: CLLocation(latitude: pin.lat, longitude: pin.lng))
            return distance <= radiusMeters ? ref : nil
        }
    }
}
