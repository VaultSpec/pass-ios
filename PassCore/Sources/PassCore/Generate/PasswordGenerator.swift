import Foundation

/// Random passwords from the system CSPRNG, with at least one character of each chosen kind.
public nonisolated struct PasswordGenerator: Equatable, Sendable {
    public var length = 20
    public var uppercase = true
    public var lowercase = true
    public var digits = true
    public var symbols = true
    public var avoidAmbiguous = true

    public init(length: Int = 20, uppercase: Bool = true, lowercase: Bool = true, digits: Bool = true,
                symbols: Bool = true, avoidAmbiguous: Bool = true) {
        self.length = length; self.uppercase = uppercase; self.lowercase = lowercase
        self.digits = digits; self.symbols = symbols; self.avoidAmbiguous = avoidAmbiguous
    }

    private func sets() -> [[Character]] {
        let ambiguous = Set("0O1lI|")
        let raw: [(Bool, String)] = [
            (uppercase, "ABCDEFGHIJKLMNOPQRSTUVWXYZ"), (lowercase, "abcdefghijklmnopqrstuvwxyz"),
            (digits, "0123456789"), (symbols, "!@#$%^&*()-_=+[]{};:,.?/"),
        ]
        return raw.filter(\.0).map { Array($0.1).filter { !avoidAmbiguous || !ambiguous.contains($0) } }
    }

    public func generate() -> String {
        var rng = SystemRandomNumberGenerator()
        let sets = sets().isEmpty ? [Array("abcdefghijklmnopqrstuvwxyz")] : sets()
        let all = sets.flatMap { $0 }
        var chars = sets.map { $0.randomElement(using: &rng)! }
        while chars.count < max(length, sets.count) { chars.append(all.randomElement(using: &rng)!) }
        return String(chars.shuffled(using: &rng))
    }

    /// Bits of entropy for this configuration.
    public var entropy: Double { Double(length) * log2(Double(max(sets().flatMap { $0 }.count, 2))) }
}

/// Rough strength from length and character variety, for the sign-up meter.
public nonisolated enum Strength: Int, Comparable, Sendable {
    case weak, fair, good, strong

    public static func < (a: Strength, b: Strength) -> Bool { a.rawValue < b.rawValue }

    public init(_ password: String) {
        var pool = 0
        if password.contains(where: \.isLowercase) { pool += 26 }
        if password.contains(where: \.isUppercase) { pool += 26 }
        if password.contains(where: \.isNumber) { pool += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { pool += 32 }
        let bits = Double(password.count) * log2(Double(max(pool, 1)))
        self = bits < 45 ? .weak : bits < 60 ? .fair : bits < 80 ? .good : .strong
    }

    public var label: String { ["Weak", "Fair", "Good", "Strong"][rawValue] }
}
