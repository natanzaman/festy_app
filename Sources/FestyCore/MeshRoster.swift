import Foundation

/// Which crew member carries which LoRa node. Fed from the cloud (`meshNodes/`, written by each member) and from roster
/// announces heard over the air; persisted as JSON so attribution survives a relaunch with no service.
public struct MeshRoster: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case cloud, mesh }

    public struct Entry: Codable, Equatable, Sendable {
        public var nodeNum: UInt32
        public var uid: String
        public var at: Int64
        public var source: Source

        public init(nodeNum: UInt32, uid: String, at: Int64, source: Source) {
            self.nodeNum = nodeNum; self.uid = uid; self.at = at; self.source = source
        }
    }

    /// One entry per node number: a node belongs to one person.
    public private(set) var entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = []
        for e in entries { apply(uid: e.uid, nodeNum: e.nodeNum, at: e.at, source: e.source) }
    }

    /// Records that `uid` carries `nodeNum`. Per node the newest claim wins, except that a cloud entry (the member's own
    /// write) always beats an over-the-air announce, which anyone on the channel could have sent. A cloud claim also
    /// states the member's current node, so it drops their entries on other nodes; an announce only adds.
    public mutating func apply(uid: String, nodeNum: UInt32, at: Int64, source: Source) {
        if source == .cloud { entries.removeAll { $0.uid == uid && $0.nodeNum != nodeNum } }
        let new = Entry(nodeNum: nodeNum, uid: uid, at: at, source: source)
        if let i = entries.firstIndex(where: { $0.nodeNum == nodeNum }) {
            let old = entries[i]
            switch (old.source, source) {
            case (.cloud, .mesh): return
            case (.mesh, .cloud): entries[i] = new
            default: if at >= old.at { entries[i] = new }
            }
        } else {
            entries.append(new)
        }
    }

    public func uid(for nodeNum: UInt32) -> String? {
        entries.first { $0.nodeNum == nodeNum }?.uid
    }

    /// A member's current node is their newest claim (they may have swapped nodes); cloud breaks a tie.
    public func node(for uid: String) -> UInt32? {
        entries.filter { $0.uid == uid }
            .max { a, b in (a.at, a.source == .cloud ? 1 : 0) < (b.at, b.source == .cloud ? 1 : 0) }?
            .nodeNum
    }

    /// Forgets a member (they left the crew or deleted their node entry).
    public mutating func remove(uid: String) {
        entries.removeAll { $0.uid == uid }
    }

    public var isEmpty: Bool { entries.isEmpty }
}
