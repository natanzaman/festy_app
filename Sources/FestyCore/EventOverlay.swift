import Foundation

/// What this phone heard over the mesh (and what it sent itself) before the cloud echoes it: statuses per (ref, uid),
/// who paused sharing, and premade messages. Merged on top of the cloud by `IntentMerge` / `EventFeed`; pruned so a
/// day-old event cannot outlive the cloud's own windows.
public struct EventOverlay: Equatable, Sendable {
    public static let maxAgeMs: Int64 = 24 * 3600_000
    public static let feedCap = EventFeed.defaultCap

    public var statuses: [String: [String: RelayedIntent]]   // ref -> uid
    public var paused: [String: Int64]                       // uid -> when they paused (their phone time)
    public var feed: [FeedEntry]

    public init(statuses: [String: [String: RelayedIntent]] = [:], paused: [String: Int64] = [:], feed: [FeedEntry] = []) {
        self.statuses = statuses; self.paused = paused; self.feed = feed
    }

    /// Keeps the newest `at` per (ref, uid); on an equal `at` the higher status rank (spec "App-level ordering").
    /// Returns whether anything changed.
    @discardableResult
    public mutating func applyStatus(uid: String, ref: String, _ intent: RelayedIntent) -> Bool {
        if let old = statuses[ref]?[uid] {
            let new = IntentMerge.Candidate(status: intent.status, at: intent.at, etaAt: intent.etaAt)
            guard new.beats(IntentMerge.Candidate(status: old.status, at: old.at, etaAt: old.etaAt)) else { return false }
        }
        statuses[ref, default: [:]][uid] = intent
        return true
    }

    /// A `sharingPaused`: the newest pause wins. A resume (`applyResume`) at or after it lifts it.
    @discardableResult
    public mutating func applyPause(uid: String, at: Int64) -> Bool {
        if let old = paused[uid], old >= at { return false }
        paused[uid] = at
        return true
    }

    @discardableResult
    public mutating func applyResume(uid: String, at: Int64) -> Bool {
        guard let old = paused[uid], at >= old else { return false }
        paused[uid] = nil
        return true
    }

    /// Deduped on the feed key (`uid_at`), newest first, at most `feedCap` entries.
    @discardableResult
    public mutating func applyFeed(_ entry: FeedEntry) -> Bool {
        guard !feed.contains(where: { $0.key == entry.key }) else { return false }
        feed.append(entry)
        feed.sort { $0.at != $1.at ? $0.at > $1.at : $0.key < $1.key }
        if feed.count > Self.feedCap { feed.removeLast(feed.count - Self.feedCap) }
        return true
    }

    /// Drops everything older than 24 h (the cloud's `relayedIntents` and `feed` windows), refs left empty included.
    public mutating func prune(nowMs: Int64) {
        let cutoff = nowMs - Self.maxAgeMs
        statuses = statuses.compactMapValues { byUid in
            let kept = byUid.filter { $0.value.at >= cutoff }
            return kept.isEmpty ? nil : kept
        }
        paused = paused.filter { $0.value >= cutoff }
        feed.removeAll { $0.at < cutoff }
    }

    /// The members whose mesh and relayed fixes must not be shown: paused over the mesh, and the cloud has nothing
    /// newer than the pause that says otherwise (an unpaused cloud entry after the pause is their phone back online).
    public func pausedUids(cloud: [String: LiveLocation]) -> Set<String> {
        Set(paused.compactMap { uid, pausedAt in
            if let entry = cloud[uid], entry.sharing != .paused, (entry.fixTs ?? entry.lastSeen ?? 0) > pausedAt { return nil }
            return uid
        })
    }

    /// After the position merge: what is left for a paused member (an older cloud fix) is shown as paused, no coordinates,
    /// exactly as their own phone would have written it.
    public static func hidePaused(_ merged: [String: LiveLocation], uids: Set<String>) -> [String: LiveLocation] {
        var out = merged
        for uid in uids {
            guard let entry = out[uid], entry.sharing != .paused else { continue }
            out[uid] = LiveLocation(sharing: .paused, online: entry.online, lastSeen: entry.lastSeen ?? entry.fixTs, source: .cloud)
        }
        return out
    }
}
