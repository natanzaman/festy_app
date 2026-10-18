import Foundation
import MeshKit

/// Real Bluetooth through MeshKit's `BLENodeDiscovery`, one per process (`shared(restoreIdentifier:)`). Festy only
/// delays making it: MeshKit's builds its `CoreBluetoothCentral` at once, and iOS shows the Bluetooth permission
/// prompt when a central is made, so entering a crew must not make one. The first call that needs the radio does (a
/// paired node at launch, with the restore identifier, because iOS hands the connected node back to that central when
/// it relaunches the app; otherwise the first scan). UNVERIFIED on a device until hardware check A.
final class LazyBLENodeDiscovery: NodeDiscovery, @unchecked Sendable {
    static let restoreIdentifier = "com.enzee.festy.mesh.central"

    private let lock = NSLock()
    private var made: BLENodeDiscovery?

    init() {}

    private var discovery: BLENodeDiscovery {
        lock.withLock {
            if let made { return made }
            let shared = BLENodeDiscovery.shared(restoreIdentifier: Self.restoreIdentifier)
            made = shared
            return shared
        }
    }

    func bluetoothStates() -> AsyncStream<BLECentralState>? { discovery.bluetoothStates() }
    func waitUntilReady() async throws { try await discovery.waitUntilReady() }
    func scan() -> AsyncThrowingStream<DiscoveredNode, Error> { discovery.scan() }

    func transport(for id: String, crew: CrewKey?, firstPairing: Bool) -> MeshTransport? {
        discovery.transport(for: id, crew: crew, firstPairing: firstPairing)
    }

    func restoredTransport(matching id: String) async -> MeshTransport? {
        await discovery.restoredTransport(matching: id)
    }

    /// Nothing to release or retune on a central that was never made; do not make one (it would ask for Bluetooth).
    private var existing: BLENodeDiscovery? { lock.withLock { made } }

    func release(id: String) { existing?.release(id: id) }
    func crewChanged(id: String, crew: CrewKey?) { existing?.crewChanged(id: id, crew: crew) }
}
