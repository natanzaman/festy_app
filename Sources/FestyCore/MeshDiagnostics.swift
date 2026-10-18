import Foundation

/// The mesh lines festy writes to its on-phone diagnostics log, so a real-phone test away from the Mac can be read back
/// afterwards (`docs/mesh-acceptance.md`). Plain values in, one line out: FestyCore does not see MeshKit. A line never
/// carries a secret, free text from the node, a full node id or a coordinate; a node is only its 16-bit tag.
public enum MeshDiagnostics {
    /// The low 16 bits of a node number, 4 lowercase hex digits: enough to tell crew nodes apart, not a full id.
    public static func nodeTag(_ nodeNum: UInt32) -> String {
        let hex = String(nodeNum & 0xffff, radix: 16)
        return String(repeating: "0", count: 4 - hex.count) + hex
    }

    /// `mesh link state=reconnecting attempt=2 down=37s`.
    public static func linkLine(state: String, attempt: Int?, downForMs: Int64?) -> String {
        var line = "mesh link state=\(state)"
        if let attempt { line += " attempt=\(attempt)" }
        if let downForMs { line += " down=\(seconds(downForMs))s" }
        return line
    }

    /// `mesh handshake node=5e95 first=0 down=41s`.
    public static func handshakeLine(nodeNum: UInt32, downForMs: Int64?, first: Bool) -> String {
        var line = "mesh handshake node=\(nodeTag(nodeNum)) first=\(flag(first))"
        if let downForMs { line += " down=\(seconds(downForMs))s" }
        return line
    }

    /// `mesh note code=link_down node=5e95 error=<code>`; `error` is a MeshKit `DiagnosticCode`, never an error message.
    public static func noteLine(code: String, nodeNum: UInt32?, error: String?) -> String {
        var line = "mesh note code=\(code)"
        if let nodeNum { line += " node=\(nodeTag(nodeNum))" }
        if let error { line += " error=\(error)" }
        return line
    }

    /// `mesh pos node=5e95 own=1 origin=packet fix=3s gps=3s rx=0s prec=32 sats=7`; `none` for a time of 0 or nil. Ages are against the phone clock and
    /// kept negative when the node's clock runs ahead: the skew is what F1/F2 look for.
    public static func positionLine(nodeNum: UInt32, own: Bool, origin: String, fixTimeMs: Int64, gpsTimestampMs: Int64?,
                                    receivedAtMs: Int64, nowMs: Int64, precisionBits: UInt32, sats: UInt32?) -> String {
        let fix = fixTimeMs == 0 ? "none" : "\(seconds(nowMs - fixTimeMs))s"
        let gps = gpsTimestampMs.map { "\(seconds(nowMs - $0))s" } ?? "none"
        let rx = receivedAtMs == 0 ? "none" : "\(seconds(nowMs - receivedAtMs))s"
        var line = "mesh pos node=\(nodeTag(nodeNum)) own=\(flag(own)) origin=\(origin) fix=\(fix) gps=\(gps)"
            + " rx=\(rx) prec=\(precisionBits)"
        if let sats { line += " sats=\(sats)" }
        return line
    }

    /// `mesh restore adopted=1 waited=1.2s`: whether iOS handed back a held link after a relaunch, and how long that took.
    public static func restoreLine(adopted: Bool, waitedMs: Int64) -> String {
        let tenths = (max(0, waitedMs) + 50) / 100
        return "mesh restore adopted=\(flag(adopted)) waited=\(tenths / 10).\(tenths % 10)s"
    }

    /// `mesh radio_clock <outcome>`, outcome a fixed word (`wait_restart`, `wait_reread`, `failed`).
    public static func radioClockLine(_ outcome: String) -> String {
        "mesh radio_clock \(outcome)"
    }

    /// Whole seconds, truncated toward zero, sign kept.
    private static func seconds(_ ms: Int64) -> Int64 { ms / 1000 }

    private static func flag(_ value: Bool) -> String { value ? "1" : "0" }
}
