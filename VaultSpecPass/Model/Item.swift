import CryptoKit
import Foundation

/// Any JSON value. Items keep fields this version doesn't know, so a newer app's data survives an edit here.
nonisolated enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    var string: String? { if case .string(let v) = self { v } else { nil } }
    var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    var strings: [String] { if case .array(let v) = self { v.compactMap(\.string) } else { [] } }
}

/// The decrypted contents of an item (FE/spec/protocol.md §6).
nonisolated struct ItemPayload: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, CaseIterable, Sendable { case login, note }

    private(set) var fields: [String: JSONValue]

    init(kind: Kind) {
        fields = ["type": .string(kind.rawValue), "title": .string(""), "favorite": .bool(false)]
    }

    init(from decoder: Decoder) throws { fields = try [String: JSONValue](from: decoder) }
    func encode(to encoder: Encoder) throws { try fields.encode(to: encoder) }

    private func text(_ key: String) -> String { fields[key]?.string ?? "" }

    private mutating func set(_ key: String, _ value: String) {
        fields[key] = value.isEmpty && key != "title" ? nil : .string(value)
    }

    var kind: Kind { Kind(rawValue: text("type")) ?? .note }
    var title: String { get { text("title") } set { set("title", newValue) } }
    var username: String { get { text("username") } set { set("username", newValue) } }
    var password: String { get { text("password") } set { set("password", newValue) } }
    var notes: String { get { text("notes") } set { set("notes", newValue) } }
    var totp: String { get { text("totp") } set { set("totp", newValue) } }
    var favorite: Bool {
        get { fields["favorite"]?.bool ?? false }
        set { fields["favorite"] = .bool(newValue) }
    }
    var urls: [String] {
        get { fields["urls"]?.strings ?? [] }
        set {
            let cleaned = newValue.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            fields["urls"] = cleaned.isEmpty ? nil : .array(cleaned.map(JSONValue.string))
        }
    }

    /// Shown in lists: the title, or the first website's host.
    var displayTitle: String {
        if !title.isEmpty { return title }
        return urls.first.flatMap { URL(string: $0)?.host() } ?? "Untitled"
    }

    var subtitle: String {
        switch kind {
        case .login: username.isEmpty ? (urls.first.flatMap { URL(string: $0)?.host() } ?? "") : username
        case .note: String(notes.prefix(60)).replacingOccurrences(of: "\n", with: " ")
        }
    }
}

/// An item with its server bookkeeping, decrypted.
nonisolated struct Item: Identifiable, Hashable, Sendable {
    let id: String
    let vaultID: String
    var version: Int
    var payload: ItemPayload
}

/// A vault with its key, decrypted.
nonisolated struct VaultInfo: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var role: String
    let key: Data

    var canEdit: Bool { ["editor", "admin", "owner"].contains(role) }
}

/// Time-based codes for the item's "totp" field, which holds an otpauth:// link or a bare secret.
nonisolated struct OneTimeCode: Sendable {
    enum Algorithm: String, Sendable { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

    let secret: Data
    var digits = 6
    var period = 30
    var algorithm = Algorithm.sha1

    init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: text), components.scheme?.lowercased() == "otpauth" {
            let query = Dictionary((components.queryItems ?? []).compactMap { i in i.value.map { (i.name.lowercased(), $0) } },
                                   uniquingKeysWith: { a, _ in a })
            guard let raw = query["secret"], let key = Base32.decode(Base32.normalize(raw)) else { return nil }
            secret = key
            if let d = query["digits"].flatMap(Int.init), [6, 7, 8].contains(d) { digits = d }
            if let p = query["period"].flatMap(Int.init), p > 0 { period = p }
            if let a = query["algorithm"].flatMap({ Algorithm(rawValue: $0.uppercased()) }) { algorithm = a }
        } else {
            guard let key = Base32.decode(Base32.normalize(text)), !key.isEmpty else { return nil }
            secret = key
        }
    }

    func code(at date: Date = .now) -> String {
        let counter = UInt64(max(0, date.timeIntervalSince1970) / Double(period))
        let message = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        let key = SymmetricKey(data: secret)
        let mac: Data = switch algorithm {
        case .sha1: Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: Data(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(mac[mac.count - 1] & 0x0F)
        let binary = (UInt32(mac[offset] & 0x7F) << 24) | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8) | UInt32(mac[offset + 3])
        let value = String(binary % UInt32(pow(10, Double(digits))))
        return String(repeating: "0", count: max(0, digits - value.count)) + value
    }

    func secondsRemaining(at date: Date = .now) -> Int { period - Int(date.timeIntervalSince1970) % period }

    static func formatted(_ code: String) -> String {
        guard code.count >= 6 else { return code }
        let middle = code.index(code.startIndex, offsetBy: code.count / 2)
        return code[..<middle] + " " + code[middle...]
    }
}
