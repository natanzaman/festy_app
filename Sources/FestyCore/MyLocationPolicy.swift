import Foundation

/// Which GPS publishes my own position: the paired node's (saves the phone's battery, works with the screen off) or the
/// phone's. Hysteresis keeps the source from flapping on every dropped packet.
public struct MyLocationPolicy: Equatable, Sendable {
    public enum Source: String, Equatable, Sendable { case node, phone }

    public struct Inputs: Equatable, Sendable {
        public var flagOn: Bool                 // the local "node is my location" flag (off until the field test passes)
        public var nodePaired: Bool
        public var nodeConnected: Bool
        public var crewMatch: Bool              // the node is set up for this crew's channel
        public var nodeFixAgeMs: Int64?         // nil: the node has no fix yet
        public var connectedForMs: Int64?       // nil: not connected
        public var navigatingInForeground: Bool // the arrow and finder want the phone's fast GPS
        public var lastSwitchAgoMs: Int64?      // nil: never switched

        public init(flagOn: Bool = false, nodePaired: Bool = false, nodeConnected: Bool = false, crewMatch: Bool = false,
                    nodeFixAgeMs: Int64? = nil, connectedForMs: Int64? = nil, navigatingInForeground: Bool = false,
                    lastSwitchAgoMs: Int64? = nil) {
            self.flagOn = flagOn; self.nodePaired = nodePaired; self.nodeConnected = nodeConnected; self.crewMatch = crewMatch
            self.nodeFixAgeMs = nodeFixAgeMs; self.connectedForMs = connectedForMs
            self.navigatingInForeground = navigatingInForeground; self.lastSwitchAgoMs = lastSwitchAgoMs
        }
    }

    /// A node fix older than this no longer stands in for the phone's.
    public static let freshFixMs: Int64 = 5 * 60_000
    /// Just after connecting the node may not have sent a position yet; give it a moment before falling back.
    public static let connectGraceMs: Int64 = 30_000
    /// Phone → node is never taken sooner than this after the last switch.
    public static let minSwitchIntervalMs: Int64 = 60_000

    public var current: Source

    public init(current: Source = .phone) { self.current = current }

    /// Applies the inputs and returns the source to use from now on.
    public mutating func decide(_ inputs: Inputs) -> Source {
        let freshFix = inputs.nodeFixAgeMs.map { $0 <= Self.freshFixMs } ?? false
        let justConnected = inputs.connectedForMs.map { $0 < Self.connectGraceMs } ?? false
        let eligible = inputs.flagOn && inputs.nodePaired && inputs.nodeConnected && inputs.crewMatch
            && !inputs.navigatingInForeground && (freshFix || justConnected)
        switch current {
        case .node:
            if !eligible { current = .phone }                   // losing the node is acted on at once: no gap in my position
        case .phone:
            let settled = inputs.lastSwitchAgoMs.map { $0 >= Self.minSwitchIntervalMs } ?? true
            if eligible, freshFix, settled { current = .node }  // the grace period alone is not enough to leave the phone's GPS
        }
        return current
    }
}
