import CryptoKit
import Foundation

/// What needs attention in a vault: weak and reused passwords, credentials about to expire, and breached passwords.
public nonisolated struct VaultHealth: Sendable {
    public struct Expiry: Identifiable, Sendable, Equatable {
        public let id: String
        public let title: String
        public let date: Date
    }

    public var weak: [String] = []
    /// Items that share a password, by group.
    public var reused: [[String]] = []
    public var expiring: [Expiry] = []

    /// Item IDs only: no password is kept.
    public init(_ items: [Item], now: Date = .now, within days: Int = 30, calendar: Calendar = .current) {
        var byPassword: [String: [String]] = [:]
        for item in items {
            if !Self.passwords(item).isEmpty { checked += 1; order.append(item.id) }
            for password in Set(Self.passwords(item)) {
                byPassword[password, default: []].append(item.id)
                if Strength(password) == .weak, !weak.contains(item.id) { weak.append(item.id) }
            }
            // Cards and passports say when they end too, but there's nothing to rotate.
            if item.payload.type == .apiCredential || item.payload.type == .softwareLicense,
               let date = Self.date(item.payload.text("expires"), calendar: calendar),
               let limit = calendar.date(byAdding: .day, value: days, to: now), date <= limit {
                expiring.append(Expiry(id: item.id, title: item.payload.displayTitle, date: date))
            }
        }
        reused = byPassword.values.filter { $0.count > 1 }.map { $0.sorted() }.sorted { $0[0] < $1[0] }
        expiring.sort { $0.date < $1.date }
    }

    /// Something to change, and why.
    public struct Problem: Identifiable, Sendable, Equatable {
        public let id: String
        /// How often its password was seen in breaches; 0 if it wasn't, or wasn't checked.
        public var breached = 0
        public var reusedWith: [String] = []
        public var weak = false

        public init(id: String) { self.id = id }
    }

    /// Items with a password.
    public private(set) var checked = 0
    private var order: [String] = []

    /// Items to change, worst first: found in a breach, then reused, then weak.
    public func problems(breached: [String: Int] = [:]) -> [Problem] {
        var found: [String: Problem] = [:]
        for id in weak { found[id, default: .init(id: id)].weak = true }
        for group in reused { for id in group { found[id, default: .init(id: id)].reusedWith = group.filter { $0 != id } } }
        for (id, times) in breached where times > 0 && order.contains(id) { found[id, default: .init(id: id)].breached = times }
        func rank(_ p: Problem) -> Int { p.breached > 0 ? 0 : p.reusedWith.isEmpty ? 2 : 1 }
        let list = order.compactMap { found[$0] }
        return (0...2).flatMap { r in list.filter { rank($0) == r } }
    }

    /// Share of passwords that need nothing, 0–100; nil with none to check.
    public func score(_ problems: [Problem]) -> Int? { checked == 0 ? nil : (checked - problems.count) * 100 / checked }

    public static func word(_ score: Int) -> String { score == 100 ? "Excellent" : score >= 80 ? "Good" : score >= 50 ? "Needs work" : "At risk" }

    public var count: Int { Set(weak + reused.flatMap { $0 } + expiring.map(\.id)).count }

    /// Passwords people choose. Keys and tokens are made by services.
    public static func passwords(_ item: Item) -> [String] {
        guard [.login, .password, .emailAccount, .wifi, .database, .server].contains(item.payload.type) else { return [] }
        return [item.payload.text("password")].filter { !$0.isEmpty }
    }

    public static func date(_ text: String, calendar: Calendar = .current) -> Date? {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]), parts[0] > 1900 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// Checks passwords against Have I Been Pwned without sending them: only the first five characters of each
/// password's SHA-1 leave the device, and the answer, padded to hide its size, is compared here.
public nonisolated enum BreachCheck {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    public enum Failure: LocalizedError {
        case unavailable
        public var errorDescription: String? { "Have I Been Pwned couldn't be reached. Try again later." }
    }

    public static func request(prefix: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.pwnedpasswords.com/range/\(prefix)")!)
        request.setValue("true", forHTTPHeaderField: "Add-Padding")
        request.setValue("password-manager", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        return request
    }

    /// Item ID → how many times its password has been seen in breaches.
    public static func run(_ items: [Item], fetch: Fetch? = nil, progress: @Sendable (Double) async -> Void = { _ in }) async throws -> [String: Int] {
        let session = URLSession(configuration: .ephemeral)
        let fetch: Fetch = fetch ?? { try await session.data(for: $0) }
        var byPrefix: [String: [(suffix: String, item: String)]] = [:]
        for item in items {
            for password in VaultHealth.passwords(item) {
                let hash = Insecure.SHA1.hash(data: Data(password.utf8)).map { String(format: "%02X", $0) }.joined()
                byPrefix[String(hash.prefix(5)), default: []].append((String(hash.dropFirst(5)), item.id))
            }
        }
        var found: [String: Int] = [:]
        // Shuffled, so the order doesn't follow the vault's.
        for (index, entry) in byPrefix.shuffled().enumerated() {
            try Task.checkCancellation()
            let (data, response) = try await fetch(request(prefix: entry.key))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.unavailable }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: ":")
                // A count of 0 is padding.
                guard parts.count == 2, let count = Int(parts[1]), count > 0 else { continue }
                for want in entry.value where want.suffix == parts[0].uppercased() { found[want.item] = max(found[want.item] ?? 0, count) }
            }
            await progress(Double(index + 1) / Double(byPrefix.count))
        }
        return found
    }
}
