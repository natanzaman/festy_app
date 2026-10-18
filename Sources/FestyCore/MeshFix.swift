import Foundation

/// Where a position came from: the friend's own phone (live/), another phone relaying their node (relayed/),
/// or this phone's own node hearing theirs over LoRa.
public enum FixSource: String, Codable, Sendable { case cloud, relayed, mesh }

/// A position heard over the mesh, before it is attributed to a uid.
public struct MeshFix: Codable, Equatable, Sendable {
    public var nodeNum: UInt32
    public var lat: Double
    public var lng: Double
    public var altitudeM: Double?
    public var fixTimeMs: Int64         // the node's own stamp on the position packet
    public var gpsTimestampMs: Int64?   // the GPS fix time inside the packet, when the node sent one
    public var receivedAtMs: Int64      // this phone's clock when the packet arrived
    /// Meshtastic position precision: the bits of lat/lng the node kept (0: unspecified, 32: all). `MeshAccuracy` turns
    /// it into an error radius.
    public var precisionBits: UInt32
    /// MeshKit's rule 10 time (`NodePosition.checkedFixTimeMs(nowMs:)`), taken when the position arrived. When set it is
    /// the fix's time: an old GPS stamp keeps its real age instead of reading "just now". Nil for fixes made without it.
    public var checkedTimeMs: Int64?

    public init(nodeNum: UInt32, lat: Double, lng: Double, altitudeM: Double? = nil, fixTimeMs: Int64,
                gpsTimestampMs: Int64? = nil, receivedAtMs: Int64, precisionBits: UInt32 = 0, checkedTimeMs: Int64? = nil) {
        self.nodeNum = nodeNum; self.lat = lat; self.lng = lng; self.altitudeM = altitudeM
        self.fixTimeMs = fixTimeMs; self.gpsTimestampMs = gpsTimestampMs; self.receivedAtMs = receivedAtMs
        self.precisionBits = precisionBits; self.checkedTimeMs = checkedTimeMs
    }

    /// Fixes persisted before `precisionBits` (or `checkedTimeMs`) existed have no such key: they read as unspecified.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nodeNum = try c.decode(UInt32.self, forKey: .nodeNum)
        lat = try c.decode(Double.self, forKey: .lat)
        lng = try c.decode(Double.self, forKey: .lng)
        altitudeM = try c.decodeIfPresent(Double.self, forKey: .altitudeM)
        fixTimeMs = try c.decode(Int64.self, forKey: .fixTimeMs)
        gpsTimestampMs = try c.decodeIfPresent(Int64.self, forKey: .gpsTimestampMs)
        receivedAtMs = try c.decode(Int64.self, forKey: .receivedAtMs)
        precisionBits = try c.decodeIfPresent(UInt32.self, forKey: .precisionBits) ?? 0
        checkedTimeMs = try c.decodeIfPresent(Int64.self, forKey: .checkedTimeMs)
    }

    /// The time this fix competes with under newest-fix-wins: the checked time when there is one.
    public func resolvedTimeMs(nowMs: Int64) -> Int64 {
        if let checkedTimeMs { return checkedTimeMs }
        return MeshFixTime.resolve(fixTimeMs: fixTimeMs, gpsTimestampMs: gpsTimestampMs, receivedAtMs: receivedAtMs, nowMs: nowMs)
    }
}

/// Picks the time of a mesh fix. Node clocks drift (no network time without GPS lock), so a stamp is trusted only when it
/// sits plausibly near the moment the packet arrived; otherwise the arrival time is the best we have.
public enum MeshFixTime {
    public static let pastToleranceMs: Int64 = 15 * 60_000
    public static let futureToleranceMs: Int64 = 60_000

    public static func resolve(fixTimeMs: Int64, gpsTimestampMs: Int64?, receivedAtMs: Int64, nowMs: Int64) -> Int64 {
        // A stamp can be stale (a store-and-forward hop) but never ahead of both the arrival and the phone's clock.
        let upper = min(receivedAtMs, nowMs) + futureToleranceMs
        let lower = receivedAtMs - pastToleranceMs
        func plausible(_ t: Int64) -> Bool { t >= lower && t <= upper }
        if let gps = gpsTimestampMs, gps > 0, plausible(gps) { return gps }
        if fixTimeMs > 0, plausible(fixTimeMs) { return fixTimeMs }
        return receivedAtMs
    }
}
