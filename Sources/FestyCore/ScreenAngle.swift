import Foundation

/// A 3D vector in the phone's own frame: x to the right of the screen, y toward the top edge, z out of the screen toward you.
public struct Vector3: Equatable, Sendable {
    public var x: Double, y: Double, z: Double
    public init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }

    static func + (a: Vector3, b: Vector3) -> Vector3 { Vector3(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: Vector3, b: Vector3) -> Vector3 { Vector3(a.x - b.x, a.y - b.y, a.z - b.z) }
    static func * (a: Vector3, k: Double) -> Vector3 { Vector3(a.x * k, a.y * k, a.z * k) }
    func dot(_ b: Vector3) -> Double { x * b.x + y * b.y + z * b.z }
    func cross(_ b: Vector3) -> Vector3 { Vector3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x) }
    var length: Double { dot(self).squareRoot() }
}

extension Navigation {
    /// The angle to turn an on-screen arrow, clockwise from straight ahead, so it points at a target whose direction is
    /// `direction` in the phone's frame. "Ahead" depends on how the phone is held: along the top edge when it lies flat
    /// like a tray, out of the back when it is upright. `gravity` (also in the phone's frame, pointing down) tells which, and
    /// everything is measured in the horizontal plane. The older shortcut, atan2(x, -z), was only right for an upright phone.
    /// Returns nil when the target is straight above or below, where there is no left or right to show.
    public static func screenAngle(direction d: Vector3, gravity: Vector3?) -> Double? {
        guard let gravity, gravity.length > 0.5 else {
            return normalize(atan2(d.x, -d.z) * 180 / .pi)                 // no tilt information: assume upright
        }
        let up = gravity * (-1 / gravity.length)
        func horizontal(_ v: Vector3) -> Vector3 { v - up * v.dot(up) }
        // Both the top edge and the camera direction point forward when the phone is held with its screen toward you,
        // so their horizontal projections add up to "ahead" at any tilt between flat and upright.
        let ahead = horizontal(Vector3(0, 1, 0)) + horizontal(Vector3(0, 0, -1))
        let target = horizontal(d)
        guard ahead.length > 1e-3, target.length > 1e-3 else { return nil }
        // Viewed from above, a clockwise turn from `ahead` to `target` is a negative rotation about `up`.
        let clockwise = -up.dot(ahead.cross(target))
        return normalize(atan2(clockwise, ahead.dot(target)) * 180 / .pi)
    }
}
