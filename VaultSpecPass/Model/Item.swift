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
    var object: [String: JSONValue]? { if case .object(let v) = self { v } else { nil } }
    var array: [JSONValue]? { if case .array(let v) = self { v } else { nil } }
    var strings: [String] { array?.compactMap(\.string) ?? [] }
}

/// How a value is entered, shown and copied. Custom fields store `wire` as their "kind".
nonisolated enum FieldKind: String, CaseIterable, Sendable {
    case text, concealed, totp, url, email, phone, date, monthYear = "month_year", multiline
    case number, concealedMultiline = "concealed_multiline"

    var label: String {
        switch self {
        case .text: "Text"
        case .concealed: "Password"
        case .totp: "One-Time Password"
        case .url: "Website"
        case .email: "Email"
        case .phone: "Phone"
        case .date: "Date"
        case .monthYear: "Month & Year"
        case .multiline: "Multi-line Text"
        case .number: "Number"
        case .concealedMultiline: "Secret Text"
        }
    }

    var secret: Bool { self == .concealed || self == .concealedMultiline }

    /// What "Add Field" offers.
    static let custom: [FieldKind] = [.text, .concealed, .totp, .url, .email, .phone, .date, .monthYear, .multiline]

    static func of(_ wire: String) -> FieldKind { FieldKind(rawValue: wire) ?? .text }

    var symbol: String {
        switch self {
        case .concealed, .concealedMultiline: "key.fill"
        case .totp: "clock"
        case .url: "link"
        case .email: "envelope"
        case .phone: "phone"
        case .date: "calendar"
        case .monthYear: "calendar.badge.clock"
        case .multiline: "text.alignleft"
        case .text, .number: "textformat"
        }
    }
}

/// A built-in field of an item type, stored as a top-level string key (protocol §6).
nonisolated struct FieldSpec: Hashable, Sendable {
    let key: String
    let label: String
    let kind: FieldKind
}

/// Item types (protocol §6). Logins also have websites; every type has title, notes and custom fields.
nonisolated enum ItemType: String, CaseIterable, Identifiable, Sendable {
    case login, password, note
    case apiCredential = "api_credential"
    case card, identity
    case bankAccount = "bank_account"
    case wifi
    case sshKey = "ssh_key"
    case database, server
    case softwareLicense = "software_license"
    case cryptoWallet = "crypto_wallet"
    case emailAccount = "email_account"
    case passport
    case driverLicense = "driver_license"
    case membership
    case oneTimeCode = "one_time_code"
    /// A type from a newer app. Shown with notes and custom fields; its "type" is kept as it was.
    case other = ""

    var id: String { rawValue.isEmpty ? "other" : rawValue }
    var wire: String { rawValue }

    var label: String {
        switch self {
        case .login: "Login"
        case .password: "Password"
        case .note: "Secure Note"
        case .apiCredential: "API Credential"
        case .card: "Credit Card"
        case .identity: "Identity"
        case .bankAccount: "Bank Account"
        case .wifi: "Wi-Fi"
        case .sshKey: "SSH Key"
        case .database: "Database"
        case .server: "Server"
        case .softwareLicense: "Software License"
        case .cryptoWallet: "Crypto Wallet"
        case .emailAccount: "Email Account"
        case .passport: "Passport"
        case .driverLicense: "Driver License"
        case .membership: "Membership"
        case .oneTimeCode: "One-Time Code"
        case .other: "Item"
        }
    }

    var fields: [FieldSpec] {
        switch self {
        case .login: [
            FieldSpec(key: "username", label: "Username", kind: .text),
            FieldSpec(key: "password", label: "Password", kind: .concealed),
            FieldSpec(key: "totp", label: "One-Time Password", kind: .totp),
        ]
        case .password: [FieldSpec(key: "password", label: "Password", kind: .concealed)]
        case .note: []
        case .apiCredential: [
            FieldSpec(key: "username", label: "Username", kind: .text),
            FieldSpec(key: "credential", label: "Credential", kind: .concealed),
            FieldSpec(key: "key_type", label: "Type", kind: .text),
            FieldSpec(key: "hostname", label: "Hostname", kind: .url),
            FieldSpec(key: "expires", label: "Expires", kind: .date),
        ]
        case .card: [
            FieldSpec(key: "cardholder", label: "Cardholder Name", kind: .text),
            FieldSpec(key: "number", label: "Card Number", kind: .concealed),
            FieldSpec(key: "expiry", label: "Expiry (MM/YY)", kind: .text),
            FieldSpec(key: "cvv", label: "Security Code", kind: .concealed),
            FieldSpec(key: "pin", label: "PIN", kind: .concealed),
        ]
        case .identity: [
            FieldSpec(key: "full_name", label: "Full Name", kind: .text),
            FieldSpec(key: "email", label: "Email", kind: .email),
            FieldSpec(key: "phone", label: "Phone", kind: .phone),
            FieldSpec(key: "company", label: "Company", kind: .text),
            FieldSpec(key: "address", label: "Address", kind: .multiline),
            FieldSpec(key: "birthday", label: "Birthday", kind: .date),
        ]
        case .bankAccount: [
            FieldSpec(key: "bank_name", label: "Bank", kind: .text),
            FieldSpec(key: "account_holder", label: "Account Holder", kind: .text),
            FieldSpec(key: "account_number", label: "Account Number", kind: .concealed),
            FieldSpec(key: "routing_code", label: "IFSC / Routing Number", kind: .text),
            FieldSpec(key: "swift", label: "SWIFT / BIC", kind: .text),
            FieldSpec(key: "pin", label: "PIN", kind: .concealed),
        ]
        case .wifi: [
            FieldSpec(key: "ssid", label: "Network Name", kind: .text),
            FieldSpec(key: "password", label: "Password", kind: .concealed),
            FieldSpec(key: "security", label: "Security", kind: .text),
        ]
        case .sshKey: [
            FieldSpec(key: "private_key", label: "Private Key", kind: .concealedMultiline),
            FieldSpec(key: "public_key", label: "Public Key", kind: .multiline),
            FieldSpec(key: "passphrase", label: "Passphrase", kind: .concealed),
        ]
        case .database: [
            FieldSpec(key: "db_type", label: "Type", kind: .text),
            FieldSpec(key: "hostname", label: "Server", kind: .text),
            FieldSpec(key: "port", label: "Port", kind: .number),
            FieldSpec(key: "database", label: "Database", kind: .text),
            FieldSpec(key: "username", label: "Username", kind: .text),
            FieldSpec(key: "password", label: "Password", kind: .concealed),
        ]
        case .server: [
            FieldSpec(key: "url", label: "URL", kind: .url),
            FieldSpec(key: "username", label: "Username", kind: .text),
            FieldSpec(key: "password", label: "Password", kind: .concealed),
        ]
        case .softwareLicense: [
            FieldSpec(key: "license_key", label: "License Key", kind: .concealedMultiline),
            FieldSpec(key: "version", label: "Version", kind: .text),
            FieldSpec(key: "licensed_to", label: "Licensed To", kind: .text),
            FieldSpec(key: "registered_email", label: "Registered Email", kind: .email),
            FieldSpec(key: "expires", label: "Expires", kind: .date),
        ]
        case .cryptoWallet: [
            FieldSpec(key: "network", label: "Network", kind: .text),
            FieldSpec(key: "address", label: "Wallet Address", kind: .text),
            FieldSpec(key: "recovery_phrase", label: "Recovery Phrase", kind: .concealedMultiline),
            FieldSpec(key: "password", label: "Password", kind: .concealed),
        ]
        case .emailAccount: [
            FieldSpec(key: "email", label: "Email", kind: .email),
            FieldSpec(key: "password", label: "Password", kind: .concealed),
            FieldSpec(key: "imap_server", label: "IMAP Server", kind: .text),
            FieldSpec(key: "smtp_server", label: "SMTP Server", kind: .text),
        ]
        case .passport: [
            FieldSpec(key: "full_name", label: "Full Name", kind: .text),
            FieldSpec(key: "passport_number", label: "Passport Number", kind: .text),
            FieldSpec(key: "nationality", label: "Nationality", kind: .text),
            FieldSpec(key: "issued", label: "Issued", kind: .date),
            FieldSpec(key: "expires", label: "Expires", kind: .date),
        ]
        case .driverLicense: [
            FieldSpec(key: "full_name", label: "Full Name", kind: .text),
            FieldSpec(key: "license_number", label: "License Number", kind: .text),
            FieldSpec(key: "license_class", label: "Class", kind: .text),
            FieldSpec(key: "authority", label: "Issuing Authority", kind: .text),
            FieldSpec(key: "expires", label: "Expires", kind: .date),
        ]
        case .membership: [
            FieldSpec(key: "organization", label: "Organization", kind: .text),
            FieldSpec(key: "member_name", label: "Member Name", kind: .text),
            FieldSpec(key: "member_id", label: "Member ID", kind: .text),
            FieldSpec(key: "pin", label: "PIN", kind: .concealed),
            FieldSpec(key: "expires", label: "Expires", kind: .date),
        ]
        case .oneTimeCode: [
            FieldSpec(key: "issuer", label: "Issuer", kind: .text),
            FieldSpec(key: "username", label: "Account", kind: .text),
            FieldSpec(key: "totp", label: "One-Time Password", kind: .totp),
        ]
        case .other: []
        }
    }

    static var creatable: [ItemType] { allCases.filter { $0 != .other } }

    static func of(_ wire: String) -> ItemType {
        ItemType(rawValue: wire).flatMap { $0 == .other ? nil : $0 } ?? .other
    }

}

/// How the "New Item" sheet groups the types.
nonisolated let newItemGroups: [(String, [ItemType])] = [
    ("Popular", [.login, .password, .note, .oneTimeCode, .apiCredential]),
    ("Finance", [.card, .bankAccount, .cryptoWallet]),
    ("Identity", [.identity, .passport, .driverLicense, .membership]),
    ("Infrastructure", [.server, .database, .sshKey, .wifi, .emailAccount, .softwareLicense]),
]

/// A field the user added. Keys this version doesn't know are kept in `raw`.
nonisolated struct CustomField: Equatable, Hashable, Identifiable, Sendable {
    var raw: [String: JSONValue]

    var id: String { text("id") }
    var label: String { get { text("label") } set { set("label", newValue) } }
    var kind: FieldKind { FieldKind.of(text("kind")) }
    var value: String { get { text("value") } set { set("value", newValue) } }
    /// Named group; blank for none.
    var section: String { get { text("section") } set { setSection(newValue) } }

    private func text(_ key: String) -> String { raw[key]?.string ?? "" }

    private mutating func set(_ key: String, _ value: String) {
        raw[key] = .string(value)
    }

    private mutating func setSection(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { raw["section"] = nil } else { raw["section"] = .string(trimmed) }
    }

    func with(label: String? = nil, value: String? = nil, section: String? = nil) -> CustomField {
        var copy = self
        if let label { copy.label = label }
        if let value { copy.value = value }
        if let section { copy.section = section }
        return copy
    }

    static func new(kind: FieldKind, section: String = "") -> CustomField {
        var field = CustomField(raw: [
            "id": .string(UUID().uuidString),
            "label": .string(kind.label),
            "kind": .string(kind.rawValue),
            "value": .string(""),
        ])
        field.section = section
        return field
    }
}

/// The decrypted contents of an item (FE/spec/protocol.md §6).
nonisolated struct ItemPayload: Codable, Equatable, Hashable, Sendable {
    private(set) var fields: [String: JSONValue]

    /// Kept so older call sites that used `Kind` still compile during the migration.
    typealias Kind = ItemType

    init(type: ItemType) {
        fields = ["type": .string(type.wire), "title": .string(""), "favorite": .bool(false)]
    }

    init(kind: ItemType) { self.init(type: kind) }

    init(fields: [String: JSONValue]) { self.fields = fields }

    init(from decoder: Decoder) throws { fields = try [String: JSONValue](from: decoder) }
    func encode(to encoder: Encoder) throws { try fields.encode(to: encoder) }

    func text(_ key: String) -> String { fields[key]?.string ?? "" }

    mutating func setText(_ key: String, _ value: String) {
        fields[key] = value.isEmpty && key != "title" ? nil : .string(value)
    }

    var type: ItemType {
        let wire = text("type")
        return ItemType.of(wire)
    }

    /// Wire type string as stored (preserved for unknown types).
    var typeWire: String { text("type") }

    var kind: ItemType { type }

    var title: String {
        get { text("title") }
        set { fields["title"] = .string(newValue) }
    }
    var username: String { get { text("username") } set { setText("username", newValue) } }
    var password: String { get { text("password") } set { setText("password", newValue) } }
    var notes: String { get { text("notes") } set { setText("notes", newValue) } }
    var totp: String { get { text("totp") } set { setText("totp", newValue) } }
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

    /// Passkeys on a login (protocol §6, Passkeys).
    var passkeys: [Passkey] {
        get { fields["passkeys"]?.array?.compactMap { $0.object.flatMap(Passkey.init(raw:)) } ?? [] }
        set { fields["passkeys"] = newValue.isEmpty ? nil : .array(newValue.map { .object($0.raw) }) }
    }

    /// Every one-time code the item holds that works: the built-in one, then custom fields.
    var oneTimeCodes: [(id: String, label: String, code: OneTimeCode)] {
        var out: [(id: String, label: String, code: OneTimeCode)] = []
        if type.fields.contains(where: { $0.key == "totp" }), let code = OneTimeCode(totp) {
            out.append(("totp", "One-Time Password", code))
        }
        for field in customFields where field.kind == .totp {
            if let code = OneTimeCode(field.value) { out.append((field.id, field.label.isEmpty ? "One-Time Password" : field.label, code)) }
        }
        return out
    }

    /// Files in the item (protocol §6), each with its own key.
    var attachments: [Attachment] {
        get { fields["attachments"]?.array?.compactMap { $0.object.flatMap(Attachment.init(raw:)) } ?? [] }
        set { fields["attachments"] = newValue.isEmpty ? nil : .array(newValue.map { .object($0.raw) }) }
    }

    var customFields: [CustomField] {
        get {
            fields["fields"]?.array?.compactMap { value in
                value.object.map(CustomField.init(raw:))
            } ?? []
        }
        set {
            let clean = newValue.filter { !$0.value.isEmpty || !$0.label.isEmpty }
            fields["fields"] = clean.isEmpty ? nil : .array(clean.map { .object($0.raw) })
        }
    }

    /// Built-in fields with a value, in template order.
    var filledFields: [(FieldSpec, String)] {
        type.fields.compactMap { spec in
            let value = text(spec.key)
            return value.isEmpty ? nil : (spec, value)
        }
    }

    /// Custom fields grouped by section; unsectioned first under "".
    var customSections: [(String, [CustomField])] {
        var order: [String] = [""]
        var groups: [String: [CustomField]] = [:]
        for field in customFields {
            let name = field.section
            if groups[name] == nil {
                groups[name] = []
                if !name.isEmpty { order.append(name) }
            }
            groups[name, default: []].append(field)
        }
        return order.compactMap { name in groups[name].map { (name, $0) } }
    }

    /// First secret with a value, for list quick-copy.
    var primarySecret: (FieldSpec, String)? {
        filledFields.first { $0.0.kind.secret }
    }

    /// One-time setup from built-in totp or first custom TOTP field.
    var oneTimeSetup: String? {
        let builtIn = text("totp")
        if !builtIn.isEmpty { return builtIn }
        return customFields.first { $0.kind == .totp && !$0.value.isEmpty }?.value
    }

    /// Shown in lists: the title, or the first website's host, or the type label.
    var displayTitle: String {
        if !title.isEmpty { return title }
        if type == .oneTimeCode, !text("issuer").isEmpty { return text("issuer") }
        return Self.host(urls.first ?? "") ?? type.label
    }

    var subtitle: String {
        let specific: String = switch type {
        case .login: username.isEmpty ? (Self.host(urls.first ?? "") ?? "") : username
        case .password: password.isEmpty ? "" : "••••••••"
        case .apiCredential:
            text("username").isEmpty ? (Self.host(text("hostname")) ?? text("hostname")) : text("username")
        case .card:
            [Self.cardBrand(text("number")), Self.last4(text("number"))].compactMap { $0 }.joined(separator: " ")
        case .identity: text("full_name").isEmpty ? text("email") : text("full_name")
        case .bankAccount:
            [text("bank_name"), Self.last4(text("account_number")) ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        case .wifi: text("ssid")
        case .sshKey: Self.sshFingerprint(text("public_key")) ?? String(text("public_key").prefix(while: { $0 != " " }))
        case .database: [text("db_type"), text("hostname")].filter { !$0.isEmpty }.joined(separator: " · ")
        case .server: Self.host(text("url")) ?? text("url")
        case .softwareLicense: [text("licensed_to"), text("version")].filter { !$0.isEmpty }.joined(separator: " · ")
        case .cryptoWallet: [text("network"), Self.shortAddress(text("address"))].filter { !$0.isEmpty }.joined(separator: " · ")
        case .emailAccount: text("email")
        case .passport: [text("full_name"), text("nationality")].filter { !$0.isEmpty }.joined(separator: " · ")
        case .driverLicense: [text("full_name"), text("license_class")].filter { !$0.isEmpty }.joined(separator: " · ")
        case .membership: [text("organization"), text("member_id")].filter { !$0.isEmpty }.joined(separator: " · ")
        case .oneTimeCode: username.isEmpty ? text("issuer") : username
        case .note, .other: ""
        }
        if !specific.isEmpty { return specific }
        return String(notes.prefix(60)).replacingOccurrences(of: "\n", with: " ")
    }

    /// Whether query appears in title or any non-secret value.
    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        var visible = [title, notes, type.label] + urls + attachments.map(\.name)
        visible += type.fields.filter { !$0.kind.secret }.map { text($0.key) }
        visible += customFields.filter { !$0.kind.secret && $0.kind != .totp }.flatMap { [$0.label, $0.value] }
        visible += customFields.map(\.section)
        return visible.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    /// Copy with these changes; blank optional values are removed.
    func edited(title: String, values: [String: String], urls: [String], notes: String, favorite: Bool,
                customFields: [CustomField]) -> ItemPayload {
        var map = fields
        func put(_ key: String, _ value: String) {
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { map[key] = nil }
            else { map[key] = .string(value) }
        }
        map["title"] = .string(title.trimmingCharacters(in: .whitespaces))
        for (key, value) in values { put(key, value) }
        put("notes", notes)
        map["favorite"] = .bool(favorite)
        let cleanUrls = urls.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        map["urls"] = cleanUrls.isEmpty ? nil : .array(cleanUrls.map(JSONValue.string))
        let cleanFields = customFields.filter { !$0.value.isEmpty || !$0.label.isEmpty }
        map["fields"] = cleanFields.isEmpty ? nil : .array(cleanFields.map { .object($0.raw) })
        return ItemPayload(fields: map)
    }

    func withFavorite(_ favorite: Bool) -> ItemPayload {
        var copy = self
        copy.favorite = favorite
        return copy
    }

    static func host(_ url: String) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let host = URL(string: withScheme)?.host() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func last4(_ number: String) -> String? {
        let digits = number.filter(\.isNumber)
        guard digits.count >= 4 else { return nil }
        return "•••• \(digits.suffix(4))"
    }

    static func shortAddress(_ address: String) -> String {
        let t = address.trimmingCharacters(in: .whitespaces)
        return t.count > 16 ? "\(t.prefix(6))…\(t.suffix(4))" : t
    }

    static func cardBrand(_ number: String) -> String? {
        let d = String(number.filter(\.isNumber))
        guard !d.isEmpty else { return nil }
        if d.hasPrefix("4") { return "Visa" }
        if let two = Int(d.prefix(2)), (51...55).contains(two) { return "Mastercard" }
        if let four = Int(d.prefix(4)), (2221...2720).contains(four) { return "Mastercard" }
        if d.hasPrefix("34") || d.hasPrefix("37") { return "Amex" }
        if d.hasPrefix("60") || d.hasPrefix("65") || d.hasPrefix("81") || d.hasPrefix("82") || d.hasPrefix("508") { return "RuPay" }
        if d.hasPrefix("35") { return "JCB" }
        if d.hasPrefix("36") || d.hasPrefix("38") { return "Diners" }
        return nil
    }

    static func groupCardNumber(_ number: String) -> String {
        String(number.filter(\.isNumber)).chunked(into: 4).joined(separator: " ")
    }

    /// SHA256 fingerprint for an OpenSSH public key line, as `ssh-keygen -l` prints it.
    static func sshFingerprint(_ publicKey: String) -> String? {
        let parts = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        let digest = SHA256.hash(data: blob)
        return "SHA256:" + Data(digest).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }
}

private extension String {
    nonisolated func chunked(into size: Int) -> [String] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        var result: [String] = []
        var i = startIndex
        while i < endIndex {
            let j = index(i, offsetBy: size, limitedBy: endIndex) ?? endIndex
            result.append(String(self[i..<j]))
            i = j
        }
        return result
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
    /// One of `VaultIcon` names, from the vault's encrypted metadata. Empty: the default folder.
    var icon: String = ""

    var canEdit: Bool { ["editor", "admin", "owner"].contains(role) }
    var canRename: Bool { ["admin", "owner"].contains(role) }
    var isOwner: Bool { role == "owner" }
}

/// A file in an item. `size` is before encryption; `key` (base64url) is the file's own key.
nonisolated struct Attachment: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var mime: String
    var size: Int
    var key: String

    init(id: String, name: String, mime: String, size: Int, key: String) {
        self.id = id; self.name = name; self.mime = mime; self.size = size; self.key = key
    }

    init?(raw: [String: JSONValue]) {
        guard let id = raw["id"]?.string, let key = raw["key"]?.string else { return nil }
        self.id = id
        self.key = key
        name = raw["name"]?.string ?? "File"
        mime = raw["mime"]?.string ?? "application/octet-stream"
        if case .number(let n) = raw["size"] { size = Int(n) } else { size = 0 }
    }

    var raw: [String: JSONValue] {
        ["id": .string(id), "name": .string(name), "mime": .string(mime), "size": .number(Double(size)), "key": .string(key)]
    }
}

/// "1.2 MB"
nonisolated func formatBytes(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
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
            guard components.host?.lowercased() == "totp" else { return nil }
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

    /// Why `text` can't be used, or nil when it can (or is blank).
    static func problem(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.isEmpty { return nil }
        if t.hasPrefix("otpauth-migration://") { return "This is a Google Authenticator export. Export the accounts one at a time instead." }
        if t.hasPrefix("otpauth://hotp") { return "Counter-based (HOTP) codes aren't supported. Only time-based codes are." }
        return OneTimeCode(text) == nil ? "This isn't a setup key or otpauth:// link." : nil
    }

    /// Issuer and account name from an otpauth:// link's label and parameters.
    static func label(of link: String) -> (issuer: String, account: String) {
        guard let parts = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)) else { return ("", "") }
        var label = parts.path
        while label.hasPrefix("/") { label.removeFirst() }
        let issuerParam = parts.queryItems?.first { $0.name.lowercased() == "issuer" }?.value
        if let colon = label.firstIndex(of: ":") {
            let account = label[label.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return ((issuerParam ?? String(label[..<colon])).trimmingCharacters(in: .whitespaces), account)
        }
        return ((issuerParam ?? "").trimmingCharacters(in: .whitespaces), label.trimmingCharacters(in: .whitespaces))
    }

    static func formatted(_ code: String) -> String {
        guard code.count >= 6 else { return code }
        let middle = code.index(code.startIndex, offsetBy: code.count / 2)
        return code[..<middle] + " " + code[middle...]
    }
}

/// A passkey stored on a login (protocol §6, Passkeys). Keys this version doesn't know are kept in `raw`.
nonisolated struct Passkey: Identifiable, Hashable, Sendable {
    var raw: [String: JSONValue]

    var id: String { raw["id"]?.string ?? credentialID }
    var credentialID: String { raw["credential_id"]?.string ?? "" }
    var rpID: String { raw["rp_id"]?.string ?? "" }
    var rpName: String { raw["rp_name"]?.string ?? "" }
    var userHandle: String { raw["user_handle"]?.string ?? "" }
    var userName: String { raw["user_name"]?.string ?? "" }
    var userDisplayName: String { raw["user_display_name"]?.string ?? "" }
    /// base64url PKCS#8 DER of the P-256 private key.
    var key: String { raw["key"]?.string ?? "" }
    var created: Date? { raw["created"]?.string.flatMap { try? Date($0, strategy: .iso8601) } }

    init?(raw: [String: JSONValue]) {
        guard raw["credential_id"]?.string != nil, raw["rp_id"]?.string != nil, raw["key"]?.string != nil else { return nil }
        self.raw = raw
    }

    init(credentialID: Data, rpID: String, rpName: String, userHandle: Data, userName: String, userDisplayName: String,
         privateKey: Data, created: Date = .now) {
        var raw: [String: JSONValue] = [
            "id": .string(UUID().uuidString.lowercased()),
            "credential_id": .string(credentialID.base64URL),
            "rp_id": .string(rpID),
            "user_handle": .string(userHandle.base64URL),
            "user_name": .string(userName),
            "key": .string(privateKey.base64URL),
            "created": .string(created.formatted(.iso8601)),
        ]
        if !rpName.isEmpty { raw["rp_name"] = .string(rpName) }
        if !userDisplayName.isEmpty { raw["user_display_name"] = .string(userDisplayName) }
        self.raw = raw
    }
}
