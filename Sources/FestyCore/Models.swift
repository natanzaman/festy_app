import Foundation
import CoreLocation

// Mirrors festy_schema.md. Path keys ($uid, $gid, ...) are not stored as fields;
// attach them when reading a snapshot. Timestamps are ms since epoch.

// users/$uid
public struct UserProfile: Codable, Equatable, Sendable {
    public var displayName: String
    public var avatarColor: String      // hex, tints the map marker
    public var photoURL: String?
    public var createdAt: Int64         // server timestamp

    public init(displayName: String, avatarColor: String, photoURL: String? = nil, createdAt: Int64) {
        self.displayName = displayName
        self.avatarColor = avatarColor
        self.photoURL = photoURL
        self.createdAt = createdAt
    }
}

// groups/$gid/meta
public struct GroupMeta: Codable, Equatable, Sendable {
    public var name: String
    public var createdBy: String
    public var createdAt: Int64
    public var joinCode: String
    public var eventId: String?
    public var expiresAt: Int64

    public init(name: String, createdBy: String, createdAt: Int64, joinCode: String,
                eventId: String? = nil, expiresAt: Int64) {
        self.name = name
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.joinCode = joinCode
        self.eventId = eventId
        self.expiresAt = expiresAt
    }
}

public enum MemberRole: String, Codable, Sendable { case owner, member }

// groups/$gid/members/$uid
public struct Membership: Codable, Equatable, Sendable {
    public var role: MemberRole
    public var joinedAt: Int64
    public var joinedWith: String?      // join code used; checked by the rules

    public init(role: MemberRole, joinedAt: Int64, joinedWith: String? = nil) {
        self.role = role
        self.joinedAt = joinedAt
        self.joinedWith = joinedWith
    }
}

// joinCodes/$code
public struct JoinCode: Codable, Equatable, Sendable {
    public var groupId: String
    public var expiresAt: Int64

    public init(groupId: String, expiresAt: Int64) {
        self.groupId = groupId
        self.expiresAt = expiresAt
    }
}

public enum SharingState: String, Codable, Sendable { case live, paused }

// live/$gid/$uid
public struct LiveLocation: Codable, Equatable, Sendable {
    public var lat: Double?
    public var lng: Double?
    public var acc: Double?             // metres
    public var heading: Double?         // degrees
    public var speed: Double?           // m/s
    public var fixTs: Int64?            // device time of the fix
    public var ts: Int64?               // server time of the write
    public var battery: Double?         // 0...1
    public var zoneId: String?          // phase 3
    public var sharing: SharingState
    public var online: Bool
    public var lastSeen: Int64?
    public var foreground: Bool?        // the app is open on screen (needed for precise finding)
    public var navTo: String?           // uid of the friend I'm navigating to; they speed up their updates
    /// Where this entry came from after the merge (cloud live/, a relayed fix, or the local mesh). In-memory only:
    /// it is never written to the database, so it is left out of the coding keys.
    public var source: FixSource = .cloud

    enum CodingKeys: String, CodingKey {
        case lat, lng, acc, heading, speed, fixTs, ts, battery, zoneId, sharing, online, lastSeen, foreground, navTo
    }

    public init(lat: Double? = nil, lng: Double? = nil, acc: Double? = nil, heading: Double? = nil,
                speed: Double? = nil, fixTs: Int64? = nil, ts: Int64? = nil, battery: Double? = nil,
                zoneId: String? = nil, sharing: SharingState = .live, online: Bool = true,
                lastSeen: Int64? = nil, foreground: Bool? = nil, navTo: String? = nil, source: FixSource = .cloud) {
        self.foreground = foreground; self.navTo = navTo
        self.lat = lat; self.lng = lng; self.acc = acc; self.heading = heading
        self.speed = speed; self.fixTs = fixTs; self.ts = ts; self.battery = battery
        self.zoneId = zoneId; self.sharing = sharing; self.online = online; self.lastSeen = lastSeen
        self.source = source
    }

    public var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    /// The 60 s "still here" write: presence is refreshed, the fix keeps its true time. Restamping `fixTs` would let a
    /// stale coordinate beat a newer mesh fix under newest-fix-wins.
    public func heartbeat(nowMs: Int64) -> LiveLocation {
        var copy = self
        copy.lastSeen = nowMs
        copy.ts = nowMs
        copy.online = true
        return copy
    }
}

public enum PinKind: String, Codable, Sendable { case custom, meetup }

// pins/$gid/$pinId
public struct Pin: Codable, Equatable, Sendable {
    public var kind: PinKind
    public var title: String
    public var note: String?
    public var lat: Double
    public var lng: Double
    public var icon: String?            // SF Symbol name
    public var anchorRef: String?       // "pin:<id>" or "poi:<eventId>:<poiId>"
    public var meetAt: Int64?           // meetups only
    public var createdBy: String
    public var createdAt: Int64
    public var expiresAt: Int64?

    public init(kind: PinKind, title: String, note: String? = nil, lat: Double, lng: Double, icon: String? = nil,
                anchorRef: String? = nil, meetAt: Int64? = nil, createdBy: String, createdAt: Int64 = 0,
                expiresAt: Int64? = nil) {
        self.kind = kind; self.title = title; self.note = note; self.lat = lat; self.lng = lng; self.icon = icon
        self.anchorRef = anchorRef; self.meetAt = meetAt; self.createdBy = createdBy; self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    public var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }

    /// Pins can wear a festival's icon: `icon` is then "fest:<kindId>" (40 characters at most, which the database allows).
    public static let festivalIconPrefix = "fest:"

    public var festivalKindId: String? {
        guard let icon, icon.hasPrefix(Self.festivalIconPrefix), icon.count > Self.festivalIconPrefix.count else { return nil }
        return String(icon.dropFirst(Self.festivalIconPrefix.count))
    }

    /// The SF Symbol to draw: the chosen one, or a default. A festival icon is not a symbol, so it falls back to a plain pin.
    public var symbolName: String {
        if festivalKindId != nil { return "mappin" }
        return icon ?? (kind == .meetup ? "flag.fill" : "mappin")
    }

    /// Key used by intents and plans to point at this pin: "pin:<id>".
    public static func ref(_ pinId: String) -> String { PlaceRef.pin(pinId).string }
}

/// `cleared` is a tombstone: it keeps the time a status was removed so an older relayed status can't bring it back.
/// The UI never sees it.
public enum IntentStatus: String, Codable, Sendable { case going, maybe, here, checkedIn, cleared }

// intents/$gid/$ref/$uid
public struct Intent: Codable, Equatable, Sendable {
    public var status: IntentStatus
    public var etaAt: Int64?
    public var updatedAt: Int64         // server time of the write
    public var at: Int64?               // when it happened on the phone; a queued offline write lands later with the true time

    public init(status: IntentStatus, etaAt: Int64? = nil, updatedAt: Int64 = 0, at: Int64? = nil) {
        self.status = status; self.etaAt = etaAt; self.updatedAt = updatedAt; self.at = at
    }

    /// The time to reconcile on: entries written before `at` existed fall back to the server time.
    public var eventTime: Int64 { at ?? updatedAt }
}

// groupPlan/$gid/$itemId and memberPlans/$gid/$uid/$itemId
public struct PlanItem: Codable, Equatable, Sendable {
    public var title: String
    public var startAt: Int64
    public var endAt: Int64?
    public var targetRef: String?       // "pin:" or "poi:" ref
    public var setId: String?           // phase 3
    public var createdBy: String
    public var updatedAt: Int64

    public init(title: String, startAt: Int64, endAt: Int64? = nil, targetRef: String? = nil, setId: String? = nil,
                createdBy: String, updatedAt: Int64 = 0) {
        self.title = title; self.startAt = startAt; self.endAt = endAt; self.targetRef = targetRef
        self.setId = setId; self.createdBy = createdBy; self.updatedAt = updatedAt
    }
}

public enum FindStatus: String, Codable, Sendable { case requested, accepted, declined, ended }

// finds/$gid/$targetUid: one person asking to find another with ultra-wideband.
// The Nearby Interaction discovery tokens live here (not under niTokens) so only the two people involved can read them,
// and a token can never be stale: each request carries fresh ones.
public struct FindRequest: Codable, Equatable, Sendable {
    public var from: String
    public var status: FindStatus
    public var fromToken: String?       // base64 NIDiscoveryToken of the requester
    public var toToken: String?         // base64 NIDiscoveryToken of the target, set on accept
    public var updatedAt: Int64

    public init(from: String, status: FindStatus, fromToken: String? = nil, toToken: String? = nil, updatedAt: Int64 = 0) {
        self.from = from; self.status = status; self.fromToken = fromToken; self.toToken = toToken; self.updatedAt = updatedAt
    }

    /// A request left over from earlier must not pop up later.
    public static let freshWindowMs: Int64 = 60_000
    public func isFresh(nowMs: Int64) -> Bool { abs(nowMs - updatedAt) <= Self.freshWindowMs }
}
