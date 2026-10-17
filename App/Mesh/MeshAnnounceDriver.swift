import Foundation
import MeshKit
import FestyCore

/// Runs `RosterAnnouncePolicy` for the runtime: my uid and name go out on every ready with the crew match, every
/// 30 min ±20 % while connected (polled each minute), and 2-10 s after an unknown node is heard (at most once per
/// 5 min). The policy is pure; this owns the timers and hands the announce to the engine. Named apart from
/// FestyCore's `MeshRosterSync` (the cloud roster fold).
@MainActor
final class MeshAnnounceDriver {
    /// Who I am on the mesh; nil (no crew profile yet) means nothing is announced.
    var identity: (uid: String, displayName: String)?

    private var policy = RosterAnnouncePolicy()
    private var tick: Task<Void, Never>?
    private var stranger: Task<Void, Never>?
    private let nowMs: () -> Int64
    /// The engine's `announce`; nil while there is no engine (no crew key) or the runtime is gone.
    private let send: (String, String) async -> AnnounceResult?

    init(nowMs: @escaping () -> Int64, send: @escaping (String, String) async -> AnnounceResult?) {
        self.nowMs = nowMs
        self.send = send
    }

    /// The nodes the roster attributes, from the cloud and from announces; a node in it is never a stranger.
    func setKnownNodes(_ nodes: Set<UInt32>) { policy.knownNodes = nodes }
    func recordKnown(node: UInt32) { policy.recordKnown(node: node) }

    /// The session is ready and the crew match holds; called on every status refresh that sees it. True (announce sent,
    /// periodic timer armed) only for the first call of a connection, false on repeats until `disconnect()`: the
    /// runtime's once-per-connection signal for `onCrewReady`. A repeat leaves the timer and the tick loop alone.
    @discardableResult
    func ready() -> Bool {
        guard policy.onReadyIfNeeded(nowMs: nowMs()) else { return false }
        Task { await announce() }
        tick?.cancel()
        tick = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.policy.onTick(nowMs: self.nowMs()) { await self.announce() }
            }
        }
        return true
    }

    /// The link left ready (or the crew / the runtime went): no periodic or pending announce survives it, and the next
    /// `ready()` counts as a new connection.
    func disconnect() {
        policy.onDisconnect()
        tick?.cancel(); tick = nil
        stranger?.cancel(); stranger = nil
    }

    /// An authentic envelope from `node`, before its own update is applied: a stranger makes me announce soon.
    func heard(node: UInt32) {
        guard let delay = policy.onStranger(node: node, nowMs: nowMs()) else { return }
        stranger?.cancel()
        stranger = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay)) * 1_000_000)
            guard let self, !Task.isCancelled else { return }
            if case .sent = await self.announce() {
                self.policy.strangerAnnounceWritten(nowMs: self.nowMs())
            } else {
                self.policy.strangerAnnounceDropped()
            }
        }
    }

    @discardableResult
    private func announce() async -> AnnounceResult? {
        guard let identity else { return nil }
        return await send(identity.uid, identity.displayName)
    }
}
