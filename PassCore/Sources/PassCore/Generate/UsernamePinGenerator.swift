import Foundation

/// Memorable usernames like NeonFalcon42 or silent_quantum_otter, from the system CSPRNG.
/// Same word lists and shape as the web app.
public nonisolated struct UsernameGenerator: Equatable, Sendable {
    public enum Separator: String, CaseIterable, Sendable {
        case none = "", underscore = "_", dot = ".", dash = "-"
        public var label: String { self == .none ? "None" : rawValue }
    }

    /// 2 or 3 words.
    public var words = 2
    public var separator = Separator.none
    public var capitalize = true
    public var digits = true

    public init(words: Int = 2, separator: Separator = .none, capitalize: Bool = true, digits: Bool = true) {
        self.words = words == 3 ? 3 : 2; self.separator = separator; self.capitalize = capitalize; self.digits = digits
    }

    public static let adjectives = [
        "amber", "arctic", "astral", "atomic", "azure", "blazing", "bold", "brave", "brisk", "cobalt", "cosmic", "crimson", "crystal", "cyber",
        "dapper", "daring", "dusky", "electric", "ember", "epic", "feral", "fierce", "frosty", "fuzzy", "galactic", "gilded", "glitchy", "golden",
        "hidden", "hyper", "icy", "indigo", "iron", "jade", "jolly", "kinetic", "lucky", "lunar", "magnetic", "mellow", "midnight", "mighty",
        "mystic", "neon", "nimble", "noble", "nova", "obsidian", "orbital", "pixel", "plasma", "polar", "prism", "quantum", "quiet", "radiant",
        "rapid", "retro", "rogue", "royal", "rusty", "savage", "scarlet", "shadow", "silent", "silver", "sly", "solar", "sonic", "spicy",
        "stellar", "stormy", "swift", "teal", "thunder", "turbo", "twilight", "ultra", "velvet", "vivid", "wild", "wired", "witty", "zen", "zesty",
    ]
    public static let nouns = [
        "alpaca", "anchor", "arrow", "badger", "beacon", "bison", "blade", "bolt", "cactus", "cipher", "comet", "condor", "coyote", "cobra",
        "dragon", "drift", "echo", "falcon", "ferret", "fox", "galaxy", "gecko", "ghost", "glacier", "griffin", "harbor", "hawk", "heron",
        "jaguar", "jet", "koala", "kraken", "lynx", "mango", "meteor", "monk", "moose", "nebula", "ninja", "nomad", "octopus", "orbit", "otter",
        "owl", "panda", "panther", "parrot", "phoenix", "pilot", "pixel", "puma", "quasar", "raccoon", "ranger", "raven", "rocket", "ronin",
        "sage", "samurai", "shark", "sparrow", "specter", "sphinx", "squid", "storm", "tiger", "titan", "toucan", "vertex", "viper", "voyager",
        "walrus", "wizard", "wolf", "yeti", "zebra", "zephyr",
    ]

    public func generate() -> String {
        var rng = SystemRandomNumberGenerator()
        while true {
            let picked = words == 3
                ? [Self.adjectives.randomElement(using: &rng)!, Self.adjectives.randomElement(using: &rng)!, Self.nouns.randomElement(using: &rng)!]
                : [Self.adjectives.randomElement(using: &rng)!, Self.nouns.randomElement(using: &rng)!]
            guard Set(picked).count == picked.count else { continue }
            let cased = picked.map { capitalize ? $0.prefix(1).uppercased() + $0.dropFirst() : $0 }
            var name = cased.joined(separator: separator.rawValue)
            if digits {
                let number = words == 3 ? Int.random(in: 10...99, using: &rng) : Int.random(in: 100...999, using: &rng)
                if separator != .none && !capitalize { name += separator.rawValue }
                name += String(number)
            }
            return name
        }
    }
}

/// Random numeric PINs that skip the ones people guess first.
public nonisolated enum PinGenerator {
    public static let lengths = 3...16

    static let common: Set<String> = [
        "1212", "1004", "2000", "6969", "1122", "1313", "2001", "1010", "2580", "0852", "1379", "9731", "5683",
        "121212", "112233", "123123", "159753", "147258", "258369", "102030", "696969", "131313", "252525", "520520", "789456", "000007",
    ]

    /// True for repeats (0000), runs (1234, 9876, 8901), repeated halves (4545), common PINs and 4-digit years.
    public static func isWeak(_ pin: String) -> Bool {
        let d = pin.compactMap(\.wholeNumberValue)
        guard d.count == pin.count, !d.isEmpty else { return true }
        if Set(d).count <= max(1, pin.count / 3) { return true }
        let steps = zip(d.dropFirst(), d).map { ($0 - $1 + 10) % 10 }
        if steps.allSatisfy({ $0 == 1 }) || steps.allSatisfy({ $0 == 9 }) { return true }
        if common.contains(pin) { return true }
        if pin.count % 2 == 0, pin.prefix(pin.count / 2) == pin.suffix(pin.count / 2) { return true }
        if pin.count == 4, pin.hasPrefix("19") || pin.hasPrefix("20") { return true }
        return false
    }

    public static func generate(length: Int) -> String {
        let n = min(max(length, lengths.lowerBound), lengths.upperBound)
        var rng = SystemRandomNumberGenerator()
        while true {
            let pin = String((0..<n).map { _ in Character(String(Int.random(in: 0...9, using: &rng))) })
            if n < 4 || !isWeak(pin) { return pin }
        }
    }
}
