import Foundation
import CoreLocation

/// Straight-line guidance to a friend or a pin: how far, which way, and which way to turn the arrow.
public enum Navigation {
    /// Closer than this counts as having arrived.
    public static let arrivedMeters: Double = 15

    /// Close to their shown position AND that position is not old. Past `LastSeen.afterMs` the fix reads
    /// "last seen", so being on it cannot mean they are here. A nil age (a pin) lets distance decide.
    public static func arrived(distance: Double?, theirFixAgeMs: Int64?) -> Bool {
        guard let distance, distance <= arrivedMeters else { return false }
        return theirFixAgeMs.map { $0 <= LastSeen.afterMs } ?? true
    }

    /// Standing on where they were, long ago: shown as "They were here", never "You're here".
    public static func nearOldFix(distance: Double?, theirFixAgeMs: Int64?) -> Bool {
        guard let distance, distance <= arrivedMeters, let age = theirFixAgeMs else { return false }
        return age > LastSeen.afterMs
    }

    /// How old their shown position feels. Same freshness rule as `MarkerState.of`: a cloud phone standing still
    /// sends no fixes but heartbeats `lastSeen`; mesh and relayed entries have only the fix time.
    public static func freshnessAgeMs(for loc: LiveLocation, nowMs: Int64) -> Int64? {
        guard let fixTs = loc.fixTs else { return nil }
        if loc.source == .cloud { return nowMs - max(fixTs, loc.lastSeen ?? 0) }
        return nowMs - fixTs
    }

    public static func distance(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: from.latitude, longitude: from.longitude)
            .distance(from: CLLocation(latitude: to.latitude, longitude: to.longitude))
    }

    /// Initial great-circle bearing from `from` to `to`, in degrees clockwise from true north (0..<360).
    public static func bearing(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Double {
        let lat1 = from.latitude * .pi / 180, lat2 = to.latitude * .pi / 180
        let dLng = (to.longitude - from.longitude) * .pi / 180
        let y = sin(dLng) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLng)
        return normalize(atan2(y, x) * 180 / .pi)
    }

    /// How far to rotate an arrow, clockwise from straight up, so it points at the target while the phone faces `heading`.
    /// Without a compass heading the arrow can only point relative to north.
    public static func arrowAngle(bearing: Double, heading: Double?) -> Double {
        normalize(bearing - (heading ?? 0))
    }

    /// "N", "NE", … for a bearing.
    public static func compassPoint(_ bearing: Double) -> String {
        let points = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return points[Int((normalize(bearing) + 22.5) / 45) % 8]
    }

    /// GPS error from both phones adds up (they are independent), so the distance between two people is only as good as this.
    public static func combinedAccuracy(mine: Double?, theirs: Double?) -> Double? {
        guard let mine, let theirs, mine >= 0, theirs >= 0 else { return mine.flatMap { $0 >= 0 ? $0 : nil } ?? theirs }
        return (mine * mine + theirs * theirs).squareRoot()
    }

    /// Below roughly twice the combined error, the bearing between two noisy positions is more guess than guidance.
    public static func isDirectionReliable(distance: Double, accuracy: Double?) -> Bool {
        guard let accuracy else { return distance > 30 }
        return distance > max(2 * accuracy, 15)
    }

    public static func normalize(_ degrees: Double) -> Double {
        let d = degrees.truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }
}
