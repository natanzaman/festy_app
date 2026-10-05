import Foundation

/// Whether the distance has been shrinking or growing over the last couple of seconds.
public struct DistanceTrend: Sendable {
    public enum Direction: Equatable, Sendable { case closer, farther, steady }

    /// How far back to look, and the speed (metres per second) below which you count as standing still.
    public var window: TimeInterval = 2
    public var steadyBelow = 0.2

    private var samples: [(time: TimeInterval, distance: Double)] = []

    public init() {}

    public mutating func add(_ distance: Double, at time: TimeInterval) {
        samples.append((time, distance))
        samples.removeAll { time - $0.time > window }
    }

    public mutating func reset() { samples.removeAll() }

    /// nil until there are enough readings spread over enough time to say anything.
    public func direction() -> Direction? {
        guard samples.count >= 5, let first = samples.first, let last = samples.last, last.time - first.time >= 0.8 else { return nil }
        // Least-squares slope of distance against time, so one noisy reading cannot flip the answer.
        let n = Double(samples.count)
        let meanT = samples.map(\.time).reduce(0, +) / n
        let meanD = samples.map(\.distance).reduce(0, +) / n
        let numerator = samples.reduce(0) { $0 + ($1.time - meanT) * ($1.distance - meanD) }
        let denominator = samples.reduce(0) { $0 + ($1.time - meanT) * ($1.time - meanT) }
        guard denominator > 0 else { return nil }
        let slope = numerator / denominator
        if slope < -steadyBelow { return .closer }
        if slope > steadyBelow { return .farther }
        return .steady
    }
}
