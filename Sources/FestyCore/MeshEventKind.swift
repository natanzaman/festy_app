import Foundation

/// Mirrors `EventKind` of the mesh protocol (spec section 5) so FestyCore stays free of MeshKit. The raw values are the
/// wire ints; the app asserts in DEBUG that they equal `MeshKit.EventKind`.
public enum MeshEventKind: Int, Codable, Sendable, CaseIterable {
    case going = 1, maybe = 2, here = 3, checkedIn = 4, cleared = 5, message = 6, sharingPaused = 7, sharingResumed = 8

    /// The status event for an intent change; a nil status (the intent was removed) is `.cleared`.
    public init(status: IntentStatus?) {
        switch status {
        case .going: self = .going
        case .maybe: self = .maybe
        case .here: self = .here
        case .checkedIn: self = .checkedIn
        case .cleared, nil: self = .cleared
        }
    }

    /// The intent status this event sets; nil for `.cleared` (no status) and for kinds that are not statuses.
    public var status: IntentStatus? {
        switch self {
        case .going: .going
        case .maybe: .maybe
        case .here: .here
        case .checkedIn: .checkedIn
        case .cleared, .message, .sharingPaused, .sharingResumed: nil
        }
    }

    /// Status kinds take part in the per-(sender, ref) ordering; messages and sharing changes do not.
    public var isStatus: Bool { (1...5).contains(rawValue) }

    /// Tie-break on an equal `at` (spec "App-level ordering"): checkedIn > here > going > maybe > cleared.
    public static let rank: [MeshEventKind: Int] = [.checkedIn: 4, .here: 3, .going: 2, .maybe: 1, .cleared: 0]
}

/// The festy grammar for an event's `ref`, which the protocol treats as opaque bytes.
/// A uid heard over the air (a roster announce) before it may name a Firebase path: `relayed/$gid/$uid`,
/// `relayedIntents/$gid/$ref/$uid`, `feed/$gid/$uid_$at`, `profiles/$uid`. The SDK throws on a key holding
/// `. # $ [ ]`, and `/` would split the path; the spec itself only bounds the uid at 1...64 UTF-8 bytes.
public enum MeshUid {
    public static let maxBytes = 64

    public static func isValid(_ uid: String) -> Bool {
        guard (1...maxBytes).contains(uid.utf8.count) else { return false }
        return uid.unicodeScalars.allSatisfy { s in
            s.value > 0x1F && s.value != 0x7F && !".#$[]/".unicodeScalars.contains(s)
        }
    }
}

public enum MeshRef {
    public static let maxBytes = 96

    /// The same strings the intents tree uses as keys (`PlaceRef.string`, `Pin.ref`), so a mesh ref needs no
    /// mapping. `isValid` is only the spec's byte check; an inbound ref that must become a Firebase key is parsed
    /// with `PlaceRef.init?` first (it rejects the characters Firebase keys forbid).
    public static func pin(_ id: String) -> String { PlaceRef.pin(id).string }
    public static func poi(eventId: String, poiId: String) -> String { PlaceRef.poi(eventId: eventId, poiId: poiId).string }

    /// The spec's limits: 1...96 UTF-8 bytes and no C0 control or DEL (C1 controls are allowed).
    public static func isValid(_ ref: String) -> Bool {
        guard (1...maxBytes).contains(ref.utf8.count) else { return false }
        return ref.unicodeScalars.allSatisfy { $0.value > 0x1F && $0.value != 0x7F }
    }
}
