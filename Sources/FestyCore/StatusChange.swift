import Foundation

/// What the mesh engine is asked to send for one status change.
public struct MeshEventPlan: Codable, Equatable, Sendable {
    public var kind: MeshEventKind
    public var ref: String
    public var etaMin: Int?

    public init(kind: MeshEventKind, ref: String, etaMin: Int? = nil) {
        self.kind = kind; self.ref = ref; self.etaMin = etaMin
    }
}

/// One change of my status on a ref, fanned out to the cloud write and the mesh event with the same `at`, so the
/// copies reconcile on one clock. Used by setMyStatus, checkArrival and reconcileMovedPins.
public struct StatusChange: Codable, Equatable, Sendable {
    public var ref: String
    public var status: IntentStatus?    // nil removes the status
    public var etaAt: Int64?
    public var at: Int64

    public init(ref: String, status: IntentStatus?, etaAt: Int64? = nil, at: Int64) {
        self.ref = ref; self.status = status; self.etaAt = etaAt; self.at = at
    }

    /// The spec's `eta_min` bound (`MAX_EVENT_ETA_MIN`).
    public static let maxEtaMin = 1440

    /// Nil when the crew carries no event traffic or the mesh is not ready; `full` behaves like `quick` for now.
    public func meshEvent(chat: ChatLevel, meshReady: Bool) -> MeshEventPlan? {
        guard chat != .off, meshReady, MeshRef.isValid(ref), let kind = MeshEventKind(status: status) else { return nil }
        var etaMin: Int?
        if kind == .going, let etaAt, etaAt > at {
            // Rounded up so the arrival is never announced earlier than planned.
            let minutes = (etaAt - at + 59_999) / 60_000
            etaMin = Int(min(minutes, Int64(Self.maxEtaMin)))
        }
        return MeshEventPlan(kind: kind, ref: ref, etaMin: etaMin)
    }

    /// The arguments for `store.setIntent(..., at:)`: a nil status writes the cleared tombstone, which carries no ETA.
    public var cloudWrite: (status: IntentStatus?, etaAt: Int64?, at: Int64) {
        let removed = status == nil || status == .cleared
        return (status, removed ? nil : etaAt, at)
    }
}

/// A premade message I send: one MESSAGE event plus my own `feed/` write.
public struct MessageSend: Codable, Equatable, Sendable {
    public var code: Int
    public var ref: String?
    public var at: Int64

    public init(code: Int, ref: String? = nil, at: Int64) {
        self.code = code; self.ref = ref; self.at = at
    }

    /// Premade messages cost airtime and receipts on a shared channel, so one per 30 s.
    public static let minIntervalMs: Int64 = 30_000

    public static func allowed(lastSentMs: Int64?, nowMs: Int64) -> Bool {
        guard let lastSentMs else { return true }
        return nowMs - lastSentMs >= minIntervalMs
    }

    /// My own feed row; the store sets `ts` on write.
    public func feedEntry(uid: String) -> FeedEntry {
        FeedEntry(uid: uid, code: code, ref: ref, at: at, relayedBy: uid, ts: 0)
    }
}
