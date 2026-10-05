import Foundation
import CoreLocation

/// A spot that can flip "going" to "here": a crew pin or a festival venue, with its own arrival radius.
public struct ArrivalTarget: Sendable {
    public let ref: String
    public let coordinate: CLLocationCoordinate2D
    public let radius: Double

    public init(ref: String, coordinate: CLLocationCoordinate2D, radius: Double) {
        self.ref = ref; self.coordinate = coordinate; self.radius = radius
    }
}

/// "I'm going there" flips to "here" when my fix lands within the spot's radius (25 m for crew pins; a stage can be wider).
public enum Arrival {
    public static let radiusMeters: Double = 25

    /// Refs of targets I marked "going" that this fix puts me at, and that are not already "here".
    public static func arrivedRefs(fix: CLLocationCoordinate2D, accuracy: Double?, targets: [ArrivalTarget],
                                   myIntents: [String: Intent]) -> [String] {
        // A very inaccurate fix could be hundreds of metres off; don't claim arrival on it.
        if let accuracy, accuracy > 50 { return [] }
        let here = CLLocation(latitude: fix.latitude, longitude: fix.longitude)
        return targets.compactMap { target in
            guard myIntents[target.ref]?.status == .going else { return nil }
            let distance = here.distance(from: CLLocation(latitude: target.coordinate.latitude, longitude: target.coordinate.longitude))
            return distance <= target.radius ? target.ref : nil
        }
    }

    /// Crew pins only, each with the standard radius.
    public static func arrivedRefs(fix: CLLocationCoordinate2D, accuracy: Double?, pins: [String: Pin],
                                   myIntents: [String: Intent]) -> [String] {
        let targets = pins.map { ArrivalTarget(ref: Pin.ref($0.key), coordinate: $0.value.coordinate, radius: radiusMeters) }
        return arrivedRefs(fix: fix, accuracy: accuracy, targets: targets, myIntents: myIntents)
    }
}
