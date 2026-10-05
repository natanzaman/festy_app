import Foundation

/// Anything the crew can go to, plan around or meet at. The string form matches the intents/$gid/$ref keys.
public enum PlaceRef: Hashable, Sendable {
    case pin(String)
    case poi(eventId: String, poiId: String)

    /// Same charset the database rules allow in refs (no "." or "/" that Firebase keys forbid).
    public static func isValidId(_ id: String) -> Bool {
        guard (1...40).contains(id.utf8.count) else { return false }
        return id.utf8.allSatisfy {
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F || $0 == 0x2D
        }
    }

    /// Parses "pin:<id>" or "poi:<eventId>:<poiId>"; nil for anything else.
    public init?(_ string: String) {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch (parts.first, parts.count) {
        case ("pin", 2) where Self.isValidId(parts[1]):
            self = .pin(parts[1])
        case ("poi", 3) where Self.isValidId(parts[1]) && Self.isValidId(parts[2]):
            self = .poi(eventId: parts[1], poiId: parts[2])
        default:
            return nil
        }
    }

    public var string: String {
        switch self {
        case .pin(let id): "pin:\(id)"
        case .poi(let eventId, let poiId): "poi:\(eventId):\(poiId)"
        }
    }

    public var pinId: String? { if case .pin(let id) = self { id } else { nil } }
}
