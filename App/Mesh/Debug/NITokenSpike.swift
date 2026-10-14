#if DEBUG
import Foundation
import NearbyInteraction

/// Phase 9 spike, read-only: how many bytes an archived `NIDiscoveryToken` takes, to judge whether a precise-finder
/// request could ride the mesh (an envelope carries at most 212 bytes and the spec forbids chunking). Only the byte
/// count is logged, never the token. `-niTokenSpike` runs it when the crew opens; the Mesh sheet's Debug section too.
@MainActor
enum NITokenSpike {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("-niTokenSpike") }

    /// The archived size in bytes, or nil where Nearby Interaction is unavailable (the simulator, older phones).
    @discardableResult
    static func run() -> Int? {
        guard NISession.deviceCapabilities.supportsPreciseDistanceMeasurement else {
            DiagnosticsLog.write("NI token spike: unavailable on this device")
            return nil
        }
        let session = NISession()
        defer { session.invalidate() }
        guard let token = session.discoveryToken,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true) else {
            DiagnosticsLog.write("NI token spike: no discovery token")
            return nil
        }
        DiagnosticsLog.write("NI token spike: archived discoveryToken is \(data.count) bytes")
        return data.count
    }

    static func text(_ bytes: Int?) -> String {
        bytes.map { "Archived NI token: \($0) bytes" } ?? "Nearby Interaction unavailable here"
    }
}
#endif
