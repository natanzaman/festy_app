import Foundation
import MeshKit

// Plain values the mesh views read. No MeshKit actors, no secrets (never an invite, key or PIN).

/// The link to the paired node, as one value for the Mesh sheet and the status row.
enum MeshLinkState: Equatable {
    /// No node paired (and no scan running).
    case idle
    /// No node paired; the scan list is live.
    case scanning
    case connecting
    case ready
    /// The link dropped after it had worked; the session retries with backoff (1-based attempt).
    case reconnecting(attempt: Int)
    /// A pairing attempt ended (wrong PIN, node used over USB, out of range, Bluetooth off) or the scan can't run.
    case error(Explanation)

    var summary: String {
        switch self {
        case .idle: "No node paired"
        case .scanning: "Looking for nodes"
        case .connecting: "Connecting…"
        case .ready: "Connected"
        case .reconnecting(let attempt): "Reconnecting (try \(attempt))…"
        case .error(let explanation): explanation.title
        }
    }

    var isReady: Bool { self == .ready }
}

/// One node in the scan list.
struct MeshNodeListing: Identifiable, Equatable {
    var id: String
    var name: String
    var rssi: Int?
    /// 0 to 4, from the RSSI (0: unknown).
    var signalBars: Int
    var isSimulated: Bool
}

/// The node setup flow (`checkNode`, `applyNode`). Setting ids only, never values.
enum MeshSetupState: Equatable {
    case idle
    case checking
    /// Setting ids that differ from the crew setup, in plan order. Empty: the node already matches.
    case needsApply([String])
    /// `restarting`: the node reboots after the save (about a minute); the link drops and comes back on its own.
    case applying(restarting: Bool)
    case done
    case failed(Explanation)

    var isBusy: Bool {
        switch self {
        case .checking, .applying: true
        default: false
        }
    }
}

/// A message the Mesh sheet shows above its sections. `persistent` ones go when their cause does.
struct MeshBanner: Identifiable, Equatable {
    enum Kind: Equatable { case info, warning, error }

    var id: String
    var kind: Kind
    var explanation: Explanation
    var persistent = false
}
