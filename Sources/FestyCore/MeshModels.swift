import Foundation

// Mirrors the mesh paths in festy_schema.md. Path keys ($gid, $uid, $ref, $key) are not stored as fields.

// meshNodes/$gid/$uid: which LoRa node a member carries.
public struct MeshNodeEntry: Codable, Equatable, Sendable {
    public var nodeNum: UInt32
    public var updatedAt: Int64         // server timestamp

    public init(nodeNum: UInt32, updatedAt: Int64 = 0) {
        self.nodeNum = nodeNum; self.updatedAt = updatedAt
    }
}

// relayed/$gid/$uid: a friend's node position, uploaded by whichever phone heard it and had service.
public struct RelayedFix: Codable, Equatable, Sendable {
    public var lat: Double
    public var lng: Double
    public var acc: Double?
    public var fixTs: Int64             // the resolved mesh fix time
    public var src: String              // "node"; room for other radios later
    public var relayedBy: String        // uid of the uploader (set by the store)
    public var ts: Int64                // server timestamp (set by the store)

    public init(lat: Double, lng: Double, acc: Double? = nil, fixTs: Int64, src: String = "node",
                relayedBy: String = "", ts: Int64 = 0) {
        self.lat = lat; self.lng = lng; self.acc = acc; self.fixTs = fixTs; self.src = src
        self.relayedBy = relayedBy; self.ts = ts
    }
}

// relayedIntents/$gid/$ref/$uid: a status event heard over the mesh and uploaded for the owner.
public struct RelayedIntent: Codable, Equatable, Sendable {
    public var status: IntentStatus
    public var at: Int64                // the owner's phone time of the event
    public var etaAt: Int64?
    public var relayedBy: String
    public var ts: Int64

    public init(status: IntentStatus, at: Int64, etaAt: Int64? = nil, relayedBy: String = "", ts: Int64 = 0) {
        self.status = status; self.at = at; self.etaAt = etaAt; self.relayedBy = relayedBy; self.ts = ts
    }
}

// feed/$gid/$uid_$at: a premade message, written by the sender or a relayer.
public struct FeedEntry: Codable, Equatable, Sendable {
    public var uid: String
    public var code: Int                // premade message id 1...65535
    public var ref: String?
    public var at: Int64
    public var relayedBy: String
    public var ts: Int64

    public init(uid: String, code: Int, ref: String? = nil, at: Int64, relayedBy: String = "", ts: Int64 = 0) {
        self.uid = uid; self.code = code; self.ref = ref; self.at = at; self.relayedBy = relayedBy; self.ts = ts
    }

    /// The database key: dedupes a message relayed by several phones.
    public var key: String { "\(uid)_\(at)" }
}
