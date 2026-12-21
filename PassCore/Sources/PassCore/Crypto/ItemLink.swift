import CryptoKit
import Foundation

/// Links to one item (protocol §9). The secret after "#" makes the key and the proof; the server gets neither.
nonisolated enum ItemLinkCrypto {
    static func aad(_ id: String) -> String { "vsp:v1:item-link:\(id)" }
    static func ownerAAD(_ id: String) -> String { "vsp:v1:item-link-owner:\(id)" }
    static func key(_ secret: Data) -> Data { VSP.hkdf(secret, info: "vsp:v1:item-link:key") }
    static func ownerKey(_ accountKey: Data) -> Data { VSP.hkdf(accountKey, info: "vsp:v1:item-link:owner") }
    /// Shown to the server to open a link. It keeps only the hash.
    static func access(_ secret: Data) -> Data { VSP.hkdf(secret, info: "vsp:v1:item-link:access") }
    static func accessHash(_ secret: Data) -> Data { Data(SHA256.hash(data: access(secret))) }

    /// What the sharer's own devices need to list a link and copy it again.
    struct Owner: Codable, Equatable { let secret: String; let title: String; let type: String }

    static func url(_ id: String, _ secret: String, base: String = "https://pass.vaultspec.me") -> String { "\(base)/s/\(id)#\(secret)" }
}

public extension ItemPayload {
    /// Holds a one-time code setup key someone sharing may want to leave out. A code item is nothing without its own.
    nonisolated var asksAboutCodes: Bool { type != .oneTimeCode && !oneTimeCodes.isEmpty }

    /// The copy that goes into a link: no passkeys, files or favorite, and one-time codes only if asked.
    nonisolated func sharedCopy(codes: Bool) -> ItemPayload {
        var raw = fields
        for key in ["passkeys", "attachments", "favorite"] { raw[key] = nil }
        if !codes, type != .oneTimeCode {
            raw["totp"] = nil
            if let custom = raw["fields"]?.array { raw["fields"] = .array(custom.filter { $0.object?["kind"]?.string != "totp" }) }
        }
        return ItemPayload(fields: raw)
    }
}

/// How long a link lasts.
public nonisolated enum LinkPeriod: String, CaseIterable, Identifiable, Sendable {
    case once, week, twoWeeks, threeWeeks, custom
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .once: "View once"
        case .week: "7 days"
        case .twoWeeks: "2 weeks"
        case .threeWeeks: "3 weeks"
        case .custom: "Custom"
        }
    }

    public static let maxDays = 90
    /// A "view once" link nobody opens ends after this many days.
    public static let onceDays = 30

    /// When a link made now ends. `date` is the last day of a custom period.
    public func end(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> Date {
        let days: Int
        switch self {
        case .once: days = Self.onceDays
        case .week: days = 7
        case .twoWeeks: days = 14
        case .threeWeeks: days = 21
        case .custom:
            let last = calendar.date(byAdding: DateComponents(day: 1, second: -1), to: calendar.startOfDay(for: date)) ?? date
            return min(last, now.addingTimeInterval(Double(Self.maxDays) * 86_400))
        }
        return now.addingTimeInterval(Double(days) * 86_400)
    }

    /// "in 6 days", "in 5 hours": how long a link has left.
    public static func left(until end: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let seconds = end.timeIntervalSince(now)
        if seconds <= 0 { return "ended" }
        let hours = Int(seconds / 3600)
        if hours < 1 { return "in less than an hour" }
        if hours < 24 { return "in \(hours) hour\(hours == 1 ? "" : "s")" }
        let days = max(1, calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: end)).day ?? 1)
        return "in \(days) day\(days == 1 ? "" : "s")"
    }

    /// "a@x.com, b@y.com" as addresses; nil if one of them isn't an address.
    public static func emails(_ text: String) -> [String]? {
        var all: [String] = []
        for part in text.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }).map(String.init) where !all.contains(part) {
            guard part.wholeMatch(of: /[^@]+@[^@]+\.[^@]+/) != nil else { return nil }
            all.append(part)
        }
        return all
    }
}
