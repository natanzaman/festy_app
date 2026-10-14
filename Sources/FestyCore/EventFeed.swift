import Foundation

/// One feed row ready for display. The sender's name is looked up by the UI from `uid`.
public struct FeedItem: Identifiable, Equatable, Sendable {
    public var id: String               // the feed entry key, uid_at
    public var uid: String
    public var code: Int
    public var ref: String?
    public var at: Int64
    public var text: String

    public init(id: String, uid: String, code: Int, ref: String? = nil, at: Int64, text: String) {
        self.id = id; self.uid = uid; self.code = code; self.ref = ref; self.at = at; self.text = text
    }
}

public enum EventFeed {
    public static let defaultCap = 200

    /// Cloud `feed/` plus entries heard or sent locally, deduped on `uid_at` (a message relayed by several phones),
    /// newest first, equal times ordered by key so the list never reshuffles. On a duplicate the cloud copy stays.
    public static func merge(cloud: [String: FeedEntry], local: [FeedEntry], cap: Int = defaultCap) -> [FeedEntry] {
        var byKey: [String: FeedEntry] = [:]
        for entry in local { byKey[entry.key] = byKey[entry.key] ?? entry }
        for entry in cloud.values { byKey[entry.key] = entry }
        let sorted = byKey.values.sorted { $0.at != $1.at ? $0.at > $1.at : $0.key < $1.key }
        return Array(sorted.prefix(max(cap, 0)))
    }

    /// `names` is accepted for the UI's convenience; the text is the catalogue's alone.
    public static func render(_ entry: FeedEntry, catalogue: PremadeCatalogue, names: [String: String]) -> FeedItem {
        FeedItem(id: entry.key, uid: entry.uid, code: entry.code, ref: entry.ref, at: entry.at,
                 text: catalogue.text(for: entry.code))
    }
}
