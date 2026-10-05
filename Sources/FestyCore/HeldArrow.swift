import Foundation

/// A pointing arrow that stays pointed at the friend between readings.
///
/// Readings of the direction wobble and sometimes stop for a while (the camera loses its lock, a reading has no
/// direction). So each reading is blended with what is already held, and the held angle is kept, never dropped. While
/// no reading arrives it is turned by the phone's own rotation (from the gyroscope), so it keeps pointing at the same
/// spot in the world as you turn, instead of staying fixed on the screen and pointing the wrong way.
public struct HeldArrow: Sendable {
    /// How much of each new reading to take: small ignores wobble, large follows quickly.
    public var smoothing = 0.35
    /// Used inside a couple of metres, where the reading is noisier because small height differences dominate.
    public var closeSmoothing = 0.18
    /// Used instead when the new reading is far from the held angle, so a real turn does not lag.
    public var fastSmoothing = 0.7
    public var jumpThreshold = 80.0

    private var angle: Double?
    private var lastReading: TimeInterval = 0

    public init() {}

    /// Adds a reading, in degrees clockwise from the phone's "ahead".
    public mutating func add(_ raw: Double, at time: TimeInterval, closeRange: Bool = false) {
        let target = Navigation.normalize(raw)
        if let current = angle {
            let delta = Self.shortestDelta(from: current, to: target)
            let k = abs(delta) > jumpThreshold ? fastSmoothing : (closeRange ? closeSmoothing : smoothing)
            angle = Navigation.normalize(current + k * delta)
        } else {
            angle = target
        }
        lastReading = time
    }

    /// The phone turned. Positive is counterclockwise as seen from above; the target then moves clockwise on the screen.
    public mutating func turn(counterclockwise degrees: Double) {
        guard let angle else { return }
        self.angle = Navigation.normalize(angle + degrees)
    }

    /// The angle to draw, and how long ago it was last confirmed by a reading (use that to fade it). nil before the first reading.
    public func value(at time: TimeInterval) -> (angle: Double, age: TimeInterval)? {
        guard let angle else { return nil }
        return (angle, max(0, time - lastReading))
    }

    public mutating func reset() { angle = nil; lastReading = 0 }

    /// Signed shortest rotation from one angle to another, in -180...180.
    static func shortestDelta(from a: Double, to b: Double) -> Double {
        (b - a + 540).truncatingRemainder(dividingBy: 360) - 180
    }
}

extension Navigation {
    /// How far the phone turned about the vertical during `dt` seconds, in degrees, counterclockwise from above.
    /// `rotationRate` is the gyroscope (radians per second, in the phone's frame) and `gravity` points down in that frame.
    public static func yawChange(rotationRate: Vector3, gravity: Vector3, dt: Double) -> Double {
        guard gravity.length > 0.5 else { return 0 }
        let up = gravity * (-1 / gravity.length)
        return rotationRate.dot(up) * dt * 180 / .pi
    }
}
