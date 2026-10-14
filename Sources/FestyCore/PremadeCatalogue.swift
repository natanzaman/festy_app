import Foundation

/// Premade messages sent over the mesh by code, never by text. Codes are stable forever: a phone with an older
/// catalogue still has to show the same message for the same code.
public struct PremadeCatalogue: Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var code: Int
        public var text: String

        public init(code: Int, text: String) { self.code = code; self.text = text }
    }

    /// The protocol's range for `code` (spec section 5, `MAX_PREMADE_CODE`).
    public static let validCodes: ClosedRange<Int> = 1...65535

    public let all: [Entry]

    /// Keeps the given order; drops codes outside 1...65535 and repeats of a code (the first one stays).
    public init(_ entries: [Entry]) {
        var seen = Set<Int>()
        all = entries.filter { Self.validCodes.contains($0.code) && seen.insert($0.code).inserted }
    }

    public static let starter = PremadeCatalogue([
        Entry(code: 1, text: "On my way"),
        Entry(code: 2, text: "Running late"),
        Entry(code: 3, text: "Where are you?"),
        Entry(code: 4, text: "Meet at the pin"),
        Entry(code: 5, text: "I'm here"),
        Entry(code: 6, text: "Heading back to camp"),
        Entry(code: 7, text: "Need water"),
        Entry(code: 8, text: "Phone dying, going quiet"),
        Entry(code: 9, text: "Lost, send help"),
        Entry(code: 10, text: "All good"),
        Entry(code: 11, text: "Let's go"),
        Entry(code: 12, text: "Wait for me"),
    ])

    /// A code from a newer catalogue still shows something.
    public func text(for code: Int) -> String {
        all.first { $0.code == code }?.text ?? "Message #\(code)"
    }

    /// The entries a crew allows (`MeshConfig.premade`); nil allows all.
    public func entries(allowed: Set<Int>?) -> [Entry] {
        guard let allowed else { return all }
        return all.filter { allowed.contains($0.code) }
    }
}
