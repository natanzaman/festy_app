import Foundation

/// 6-character crew codes over 32 symbols (A–Z and 2–9, minus the look-alikes O and I),
/// about 1.07 billion combinations.
public enum JoinCodeGenerator {
    public static let alphabet: [Character] = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    public static let length = 6

    public static func generate<G: RandomNumberGenerator>(using rng: inout G) -> String {
        String((0..<length).map { _ in alphabet.randomElement(using: &rng)! })
    }

    public static func generate() -> String {
        var rng = SystemRandomNumberGenerator()
        return generate(using: &rng)
    }

    public static func isValid(_ code: String) -> Bool {
        code.count == length && code.allSatisfy { alphabet.contains($0) }
    }
}
