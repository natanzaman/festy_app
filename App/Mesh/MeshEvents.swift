import Foundation
import MeshKit
import FestyCore

/// Events in and out of the crew model: an `IncomingEvent` from the runtime is routed through the roster to a uid and
/// applied to the local `EventOverlay` (statuses, pauses, premade messages), then relayed to the cloud for the owner
/// when this phone has service and the crew relays. My own changes go into the overlay too, so the screens show them
/// before the cloud echoes. Owned by `CrewModel` for the crew's lifetime; `CrewModel` supplies the roster and config.
@MainActor
final class MeshEvents {
    /// Where an unknown node's event waits for a roster entry (an announce usually lands within seconds).
    static let pendingMaxAgeMs: Int64 = 60_000
    /// A burst from unknown nodes cannot grow the wait list past this; the oldest go first.
    static let pendingMax = 32

    private(set) var overlay = EventOverlay()
    private let store: LocationStore
    private let groupId: String
    private let myUid: String
    private let roster: () -> MeshRoster
    private let config: () -> MeshConfig
    private let nowMs: () -> Int64
    /// The overlay changed: `CrewModel` re-merges intents, the feed and (for pauses) the positions.
    var onChanged: ((EventOverlay) -> Void)?
    private var pending: [(node: UInt32, event: IncomingEvent, heardMs: Int64)] = []
    /// Never the same `(uid, ref, at)` or feed key twice per session (a retry heard twice, a second copy over a hop).
    private var relayedStatuses: Set<String> = []
    private var relayedFeed: Set<String> = []
    private var badRefsLogged: Set<String> = []
    private var lastPruneMs: Int64 = 0

    init(store: LocationStore, groupId: String, myUid: String, nowMs: @escaping () -> Int64,
         roster: @escaping () -> MeshRoster, config: @escaping () -> MeshConfig) {
        self.store = store; self.groupId = groupId; self.myUid = myUid; self.nowMs = nowMs
        self.roster = roster; self.config = config
    }

    // MARK: Inbound

    /// From `MeshRuntime.onIncomingEvent`. `off` means no event traffic at all: nothing is kept, not even for later.
    func receive(fromNode node: UInt32, _ incoming: IncomingEvent) {
        guard config().chat != .off else { return }
        let now = nowMs()
        pending.removeAll { now - $0.heardMs > Self.pendingMaxAgeMs }
        guard let uid = roster().uid(for: node) else {
            pending.append((node, incoming, now))
            if pending.count > Self.pendingMax { pending.removeFirst(pending.count - Self.pendingMax) }
            return
        }
        apply(uid: uid, incoming)
    }

    /// The roster changed (a cloud entry or an announce): events that waited for it are applied, stale ones dropped.
    func rosterChanged() {
        guard !pending.isEmpty else { return }
        let now = nowMs()
        let roster = roster()
        var kept: [(node: UInt32, event: IncomingEvent, heardMs: Int64)] = []
        for item in pending where now - item.heardMs <= Self.pendingMaxAgeMs {
            if let uid = roster.uid(for: item.node) { apply(uid: uid, item.event) } else { kept.append(item) }
        }
        pending = kept
    }

    private func apply(uid: String, _ incoming: IncomingEvent) {
        guard uid != myUid else { return }                       // my own event heard back through another node
        let event = incoming.event
        let at = incoming.sentAtMs
        guard let kind = MeshEventKind(rawValue: Int(event.kind.rawValue)) else { return }
        var changed = false
        switch kind {
        case .going, .maybe, .here, .checkedIn, .cleared:
            // The spec says these carry a ref; a body without one was refused by Open, but never trust the branch.
            guard let ref = event.ref else { return }
            let status = kind.status ?? .cleared
            let etaAt = event.etaMin.map { at + Int64($0) * 60_000 }
            let intent = RelayedIntent(status: status, at: at, etaAt: etaAt, relayedBy: myUid, ts: 0)
            changed = overlay.applyStatus(uid: uid, ref: ref, intent)
            if changed { relayStatus(intent, ref: ref, for: uid) }
        case .message:
            guard let code = event.code else { return }
            let entry = FeedEntry(uid: uid, code: Int(code), ref: event.ref, at: at, relayedBy: myUid, ts: 0)
            changed = overlay.applyFeed(entry)
            if changed { relayFeed(entry) }
        case .sharingPaused:
            changed = overlay.applyPause(uid: uid, at: at)
        case .sharingResumed:
            changed = overlay.applyResume(uid: uid, at: at)
        }
        if changed { publish() }
    }

    // MARK: Mine

    /// My own status change, before the cloud echoes it. `relayedBy` is me, as for anything heard; the cloud copy
    /// wins the tie once it lands.
    func noteMine(_ change: StatusChange) {
        let write = change.cloudWrite
        let intent = RelayedIntent(status: write.status ?? .cleared, at: write.at, etaAt: write.etaAt, relayedBy: myUid, ts: 0)
        if overlay.applyStatus(uid: myUid, ref: change.ref, intent) { publish() }
    }

    func noteMine(_ entry: FeedEntry) {
        if overlay.applyFeed(entry) { publish() }
    }

    private func publish() {
        let now = nowMs()
        if now - lastPruneMs > 60_000 {                          // once a minute is plenty for a 24 h window
            lastPruneMs = now
            overlay.prune(nowMs: now)
        }
        onChanged?(overlay)
    }

    // MARK: Relay

    /// A ref is a Firebase key under `relayedIntents/`: only the festy grammar may be written. Anything else stays local.
    private func relayableRef(_ ref: String) -> Bool {
        if PlaceRef(ref) != nil { return true }
        if badRefsLogged.insert(ref).inserted { NSLog("[Festy] mesh ref not relayed: not a festy ref") }
        return false
    }

    // No "has service" gate here, unlike positions: a status heard in a dead spot is still right when service
    // returns (the rules take an `at` up to 24 h old), so the SDK's own offline queue carries it.
    private func relayStatus(_ intent: RelayedIntent, ref: String, for uid: String) {
        let config = config()
        guard config.relay, MeshUid.isValid(uid), relayableRef(ref) else { return }
        guard relayedStatuses.insert("\(uid)|\(ref)|\(intent.at)").inserted else { return }
        Task { [store, groupId] in
            // The Firebase store's quiet writer swallows PERMISSION_DENIED (a stale `at`, or a member who left).
            do { try await store.publishRelayedIntent(intent, ref: ref, for: uid, groupId: groupId) }
            catch { NSLog("[Festy] relayed intent for %@ failed: %@", uid, error.localizedDescription) }
        }
    }

    private func relayFeed(_ entry: FeedEntry) {
        let config = config()
        guard config.relay, MeshUid.isValid(entry.uid) else { return }
        if let ref = entry.ref, !relayableRef(ref) { return }
        guard relayedFeed.insert(entry.key).inserted else { return }
        Task { [store, groupId] in
            // `feed/` is create-only: a copy another phone relayed first is a refused, silent duplicate.
            do { try await store.publishFeed(entry, key: entry.key, groupId: groupId) }
            catch { NSLog("[Festy] relayed feed entry failed: %@", error.localizedDescription) }
        }
    }
}
