import Foundation

/// How much chat a crew's mesh carries: nothing, premade messages plus automated status events, or free text.
public enum ChatLevel: String, Codable, Sendable { case off, quick, full }

// groups/$gid/meshConfig (owner-written) and config/mesh (console-written global default).
public struct MeshConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var chat: ChatLevel
    public var relay: Bool
    /// Premade message codes this crew allows; nil means all of them.
    public var premade: Set<Int>?
    public var updatedAt: Int64

    public init(enabled: Bool = true, chat: ChatLevel = .quick, relay: Bool = true, premade: Set<Int>? = nil, updatedAt: Int64 = 0) {
        self.enabled = enabled; self.chat = chat; self.relay = relay; self.premade = premade; self.updatedAt = updatedAt
    }

    /// What applies when neither the crew nor the console has written a config.
    public static let fallback = MeshConfig(enabled: true, chat: .quick, relay: true, premade: nil, updatedAt: 0)

    private enum CodingKeys: String, CodingKey { case enabled, chat, relay, premade, updatedAt }

    // The database stores the set as premade/$code: true, so the rules can validate each key.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? Self.fallback.enabled
        chat = try c.decodeIfPresent(ChatLevel.self, forKey: .chat) ?? Self.fallback.chat
        relay = try c.decodeIfPresent(Bool.self, forKey: .relay) ?? Self.fallback.relay
        premade = try Self.decodePremade(from: c)
        updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
    }

    /// The RTDB iOS SDK hands an object whose keys are all small integers over as an array padded with nulls
    /// (`{"1": true}` arrives as `[null, true]`), so the index is the code in that form.
    private static func decodePremade(from c: KeyedDecodingContainer<CodingKeys>) throws -> Set<Int>? {
        do {
            guard let map = try c.decodeIfPresent([String: Bool].self, forKey: .premade) else { return nil }
            return Set(map.compactMap { $0.value ? Int($0.key) : nil })
        } catch DecodingError.typeMismatch {
            let list = try c.decode([Bool?].self, forKey: .premade)
            let codes = Set(list.enumerated().compactMap { $0.element == true ? $0.offset : nil })
            return codes.isEmpty ? nil : codes
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(chat, forKey: .chat)
        try c.encode(relay, forKey: .relay)
        if let premade {
            try c.encode(Dictionary(uniqueKeysWithValues: premade.map { (String($0), true) }), forKey: .premade)
        }
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    /// Whether a premade code may be sent or shown in this crew.
    public func allows(code: Int) -> Bool { premade?.contains(code) ?? true }
}

public enum MeshConfigResolver {
    /// Document-level precedence: a crew's own config replaces the global one whole (no per-field merge), and the
    /// hardcoded fallback applies when nothing was ever written.
    public static func resolve(crew: MeshConfig?, global: MeshConfig?) -> MeshConfig {
        crew ?? global ?? .fallback
    }
}
