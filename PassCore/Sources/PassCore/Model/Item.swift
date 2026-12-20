import CryptoKit
import Foundation

/// Any JSON value. Items keep fields this version doesn't know, so a newer app's data survives an edit here.
public nonisolated enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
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

    public var string: String? { if case .string(let v) = self { v } else { nil } }
    public var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    public var object: [String: JSONValue]? { if case .object(let v) = self { v } else { nil } }
    public var array: [JSONValue]? { if case .array(let v) = self { v } else { nil } }
    public var strings: [String] { array?.compactMap(\.string) ?? [] }
}

/// How a value is entered, shown and copied. Custom fields store `wire` as their "kind".
public nonisolated enum FieldKind: String, CaseIterable, Sendable {
    case text, concealed, totp, url, email, phone, date, monthYear = "month_year", multiline
    case number, concealedMultiline = "concealed_multiline"

    public var label: String {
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

    public var secret: Bool { self == .concealed || self == .concealedMultiline }

    /// What "Add Field" offers.
    public static let custom: [FieldKind] = [.text, .concealed, .totp, .url, .email, .phone, .date, .monthYear, .multiline]

    public static func of(_ wire: String) -> FieldKind { FieldKind(rawValue: wire) ?? .text }

    public var symbol: String {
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
public nonisolated struct FieldSpec: Hashable, Sendable {
    public let key: String
    public let label: String
    public let kind: FieldKind
}

/// Item types (protocol §6). Logins also have websites; every type has title, notes and custom fields.
public nonisolated enum ItemType: String, CaseIterable, Identifiable, Sendable {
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
    case aadhaar, pan
    case membership
    case oneTimeCode = "one_time_code"
    case environment
    /// A type from a newer app. Shown with notes and custom fields; its "type" is kept as it was.
    case other = ""

    public var id: String { rawValue.isEmpty ? "other" : rawValue }
    public var wire: String { rawValue }

    public var label: String {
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
        case .aadhaar: "Aadhaar"
        case .pan: "PAN Card"
        case .membership: "Membership"
        case .oneTimeCode: "One-Time Code"
        case .environment: "Environment"
        case .other: "Item"
        }
    }

    public var fields: [FieldSpec] {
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
            FieldSpec(key: "card_type", label: "Card Type", kind: .text),
            FieldSpec(key: "bank_name", label: "Bank", kind: .text),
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
        case .aadhaar: [
            FieldSpec(key: "full_name", label: "Full Name", kind: .text),
            FieldSpec(key: "aadhaar_number", label: "Aadhaar Number", kind: .concealed),
            FieldSpec(key: "vid", label: "Virtual ID (VID)", kind: .concealed),
            FieldSpec(key: "birthday", label: "Date of Birth", kind: .date),
            FieldSpec(key: "address", label: "Address", kind: .multiline),
        ]
        case .pan: [
            FieldSpec(key: "full_name", label: "Full Name", kind: .text),
            FieldSpec(key: "pan_number", label: "PAN", kind: .text),
            FieldSpec(key: "father_name", label: "Father's Name", kind: .text),
            FieldSpec(key: "birthday", label: "Date of Birth", kind: .date),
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
        case .environment: [
            FieldSpec(key: "project", label: "Project", kind: .text),
            FieldSpec(key: "stage", label: "Stage", kind: .text),
        ]
        case .other: []
        }
    }

    public static var creatable: [ItemType] { allCases.filter { $0 != .other } }

    public static func of(_ wire: String) -> ItemType {
        ItemType(rawValue: wire).flatMap { $0 == .other ? nil : $0 } ?? .other
    }

}

/// How the "New Item" sheet groups the types.
public nonisolated let newItemGroups: [(String, [ItemType])] = [
    ("Popular", [.login, .password, .note, .oneTimeCode, .apiCredential]),
    ("Finance", [.card, .bankAccount, .cryptoWallet]),
    ("Identity", [.identity, .aadhaar, .pan, .passport, .driverLicense, .membership]),
    ("Infrastructure", [.server, .database, .sshKey, .environment, .wifi, .emailAccount, .softwareLicense]),
]

/// A field the user added. Keys this version doesn't know are kept in `raw`.
public nonisolated struct CustomField: Equatable, Hashable, Identifiable, Sendable {
    public var raw: [String: JSONValue]

    public var id: String { text("id") }
    public var label: String { get { text("label") } set { set("label", newValue) } }
    public var kind: FieldKind { FieldKind.of(text("kind")) }
    public var value: String { get { text("value") } set { set("value", newValue) } }
    /// Named group; blank for none.
    public var section: String { get { text("section") } set { setSection(newValue) } }

    private func text(_ key: String) -> String { raw[key]?.string ?? "" }

    private mutating func set(_ key: String, _ value: String) {
        raw[key] = .string(value)
    }

    private mutating func setSection(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { raw["section"] = nil } else { raw["section"] = .string(trimmed) }
    }

    public func with(label: String? = nil, value: String? = nil, section: String? = nil) -> CustomField {
        var copy = self
        if let label { copy.label = label }
        if let value { copy.value = value }
        if let section { copy.section = section }
        return copy
    }

    public static func new(kind: FieldKind, section: String = "") -> CustomField {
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
public nonisolated struct ItemPayload: Codable, Equatable, Hashable, Sendable {
    public private(set) var fields: [String: JSONValue]

    /// Kept so older call sites that used `Kind` still compile during the migration.
    public typealias Kind = ItemType

    public init(type: ItemType) {
        fields = ["type": .string(type.wire), "title": .string(""), "favorite": .bool(false)]
    }

    public init(kind: ItemType) { self.init(type: kind) }

    public init(fields: [String: JSONValue]) { self.fields = fields }

    public init(from decoder: Decoder) throws { fields = try [String: JSONValue](from: decoder) }
    public func encode(to encoder: Encoder) throws { try fields.encode(to: encoder) }

    public func text(_ key: String) -> String { fields[key]?.string ?? "" }

    /// Sets or removes a raw value, for the typed accessors in other files.
    mutating func setRaw(_ key: String, _ value: JSONValue?) { fields[key] = value }

    public mutating func setText(_ key: String, _ value: String) {
        fields[key] = value.isEmpty && key != "title" ? nil : .string(value)
    }

    public var type: ItemType {
        let wire = text("type")
        return ItemType.of(wire)
    }

    /// Wire type string as stored (preserved for unknown types).
    public var typeWire: String { text("type") }

    public var kind: ItemType { type }

    public var title: String {
        get { text("title") }
        set { fields["title"] = .string(newValue) }
    }
    public var username: String { get { text("username") } set { setText("username", newValue) } }
    public var password: String { get { text("password") } set { setText("password", newValue) } }
    public var notes: String { get { text("notes") } set { setText("notes", newValue) } }
    public var totp: String { get { text("totp") } set { setText("totp", newValue) } }
    public var favorite: Bool {
        get { fields["favorite"]?.bool ?? false }
        set { fields["favorite"] = .bool(newValue) }
    }
    public var urls: [String] {
        get { fields["urls"]?.strings ?? [] }
        set {
            let cleaned = newValue.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            fields["urls"] = cleaned.isEmpty ? nil : .array(cleaned.map(JSONValue.string))
        }
    }

    /// Passkeys on a login (protocol §6, Passkeys).
    public var passkeys: [Passkey] {
        get { fields["passkeys"]?.array?.compactMap { $0.object.flatMap(Passkey.init(raw:)) } ?? [] }
        set { fields["passkeys"] = newValue.isEmpty ? nil : .array(newValue.map { .object($0.raw) }) }
    }

    /// Every one-time code the item holds that works: the built-in one, then custom fields.
    public var oneTimeCodes: [(id: String, label: String, code: OneTimeCode)] {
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
    public var attachments: [Attachment] {
        get { fields["attachments"]?.array?.compactMap { $0.object.flatMap(Attachment.init(raw:)) } ?? [] }
        set { fields["attachments"] = newValue.isEmpty ? nil : .array(newValue.map { .object($0.raw) }) }
    }

    public var customFields: [CustomField] {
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
    public var filledFields: [(FieldSpec, String)] {
        type.fields.compactMap { spec in
            let value = text(spec.key)
            return value.isEmpty ? nil : (spec, value)
        }
    }

    /// Custom fields grouped by section; unsectioned first under "".
    public var customSections: [(String, [CustomField])] {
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
    public var primarySecret: (FieldSpec, String)? {
        filledFields.first { $0.0.kind.secret }
    }

    /// One-time setup from built-in totp or first custom TOTP field.
    public var oneTimeSetup: String? {
        let builtIn = text("totp")
        if !builtIn.isEmpty { return builtIn }
        return customFields.first { $0.kind == .totp && !$0.value.isEmpty }?.value
    }

    /// Shown in lists: the title, or the first website's host, or the type label.
    public var displayTitle: String {
        if !title.isEmpty { return title }
        if type == .oneTimeCode, !text("issuer").isEmpty { return text("issuer") }
        return Self.host(urls.first ?? "") ?? type.label
    }

    public var subtitle: String {
        let specific: String = switch type {
        case .login: username.isEmpty ? (Self.host(urls.first ?? "") ?? "") : username
        case .password: password.isEmpty ? "" : "••••••••"
        case .apiCredential:
            text("username").isEmpty ? (Self.host(text("hostname")) ?? text("hostname")) : text("username")
        case .card:
            [cardNetwork?.shortName, Self.last4(text("number"))].compactMap { $0 }.joined(separator: " ")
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
        case .aadhaar: [text("full_name"), Self.last4(text("aadhaar_number")) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        case .pan: [text("full_name"), text("pan_number")].filter { !$0.isEmpty }.joined(separator: " · ")
        case .membership: [text("organization"), text("member_id")].filter { !$0.isEmpty }.joined(separator: " · ")
        case .oneTimeCode: username.isEmpty ? text("issuer") : username
        case .environment:
            [text("stage"), variables.isEmpty ? "" : "\(variables.count) variable\(variables.count == 1 ? "" : "s")"]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        case .note, .other: ""
        }
        if !specific.isEmpty { return specific }
        return String(notes.prefix(60)).replacingOccurrences(of: "\n", with: " ")
    }

    /// Whether query appears in title or any non-secret value.
    public func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        var visible = [title, notes, type.label] + urls + attachments.map(\.name)
        visible += type.fields.filter { !$0.kind.secret }.map { text($0.key) }
        visible += customFields.filter { !$0.kind.secret && $0.kind != .totp }.flatMap { [$0.label, $0.value] }
        visible += customFields.map(\.section)
        return visible.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    /// Copy with these changes; blank optional values are removed.
    public func edited(title: String, values: [String: String], urls: [String], notes: String, favorite: Bool,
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

    public func withFavorite(_ favorite: Bool) -> ItemPayload {
        var copy = self
        copy.favorite = favorite
        return copy
    }

    public static func host(_ url: String) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let host = URL(string: withScheme)?.host() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    public static func last4(_ number: String) -> String? {
        let digits = number.filter(\.isNumber)
        guard digits.count >= 4 else { return nil }
        return "•••• \(digits.suffix(4))"
    }

    public static func shortAddress(_ address: String) -> String {
        let t = address.trimmingCharacters(in: .whitespaces)
        return t.count > 16 ? "\(t.prefix(6))…\(t.suffix(4))" : t
    }

    /// The network's short name from a card number's prefix (see `CardNetwork.detect`).
    public static func cardBrand(_ number: String) -> String? {
        CardNetwork.detect(number: number)?.shortName
    }

    public static func groupCardNumber(_ number: String) -> String {
        String(number.filter(\.isNumber)).chunked(into: 4).joined(separator: " ")
    }

    /// SHA256 fingerprint for an OpenSSH public key line, as `ssh-keygen -l` prints it.
    public static func sshFingerprint(_ publicKey: String) -> String? {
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
public nonisolated struct Item: Identifiable, Hashable, Sendable {
    public let id: String
    public let vaultID: String
    public var version: Int
    public var payload: ItemPayload
}

/// A vault with its key, decrypted.
public nonisolated struct VaultInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var role: String
    public let key: Data
    /// One of `VaultIcon` names, from the vault's encrypted metadata. Empty: the default folder.
    public var icon: String = ""
    /// The vault key's version (protocol §8.1).
    public var epoch: Int = 1
    /// Who gave you access; nil for your own vaults.
    public var addedBy: String? = nil
    /// Invited people who now have Pass and are waiting for you to share the key (admins only).
    public var invitesReady: Int = 0
    /// The organisation it belongs to; nil for personal vaults.
    public var orgID: String? = nil
    /// Your private work vault: never shared, but the organisation's owners can open it with the recovery key.
    public var isPrivateWork: Bool = false
    /// Personal vaults: the owner. Work vaults: its admins who are also the organisation's owners or admins.
    public var canDelete: Bool = false
    /// Names of the teams you can open it through.
    public var through: [String] = []
    /// Shared with you yourself, not only through a team.
    public var isDirect: Bool = true
    /// Someone lost access, so this app changes its key after the next sync; `keyProblem` says why it couldn't.
    public var needsNewKey: Bool = false
    public var keyProblem: String? = nil
    /// Its organisation's plan isn't paid for, so nobody can change it.
    public var isReadOnly: Bool = false

    /// Whether your role lets you change items, paid for or not: those people's apps check and change its key.
    var writes: Bool { ["editor", "admin", "owner"].contains(role) }
    private var manages: Bool { ["admin", "owner"].contains(role) }
    public var canEdit: Bool { writes && !isReadOnly }
    public var canRename: Bool { manages && !isReadOnly }
    /// Admins and the owner add, change and remove members. Taking access away works in a read-only vault too.
    public var canShare: Bool { manages && !isPrivateWork }
    public var isOwner: Bool { role == "owner" }
    public var canLeave: Bool { !isOwner && !isPrivateWork && isDirect && through.isEmpty }
    /// Your role, as the vault lists say it.
    public var roleLabel: String {
        if isPrivateWork { return "Private to you at work" }
        return switch role {
        case "owner": "Yours"
        case "admin": "Shared · admin"
        case "editor": "Shared · can edit"
        default: "Shared · view only"
        }
    }
}

/// A file in an item. `size` is before encryption; `key` (base64url) is the file's own key.
public nonisolated struct Attachment: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var mime: String
    public var size: Int
    public var key: String

    public init(id: String, name: String, mime: String, size: Int, key: String) {
        self.id = id; self.name = name; self.mime = mime; self.size = size; self.key = key
    }

    public init?(raw: [String: JSONValue]) {
        guard let id = raw["id"]?.string, let key = raw["key"]?.string else { return nil }
        self.id = id
        self.key = key
        name = raw["name"]?.string ?? "File"
        mime = raw["mime"]?.string ?? "application/octet-stream"
        if case .number(let n) = raw["size"] { size = Int(n) } else { size = 0 }
    }

    public var raw: [String: JSONValue] {
        ["id": .string(id), "name": .string(name), "mime": .string(mime), "size": .number(Double(size)), "key": .string(key)]
    }
}

/// "1.2 MB"
public nonisolated func formatBytes(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

/// Time-based codes for the item's "totp" field, which holds an otpauth:// link or a bare secret.
public nonisolated struct OneTimeCode: Sendable {
    public enum Algorithm: String, Sendable { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

    public let secret: Data
    public var digits = 6
    public var period = 30
    public var algorithm = Algorithm.sha1

    public init?(_ text: String) {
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

    public func code(at date: Date = .now) -> String {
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

    public func secondsRemaining(at date: Date = .now) -> Int { period - Int(date.timeIntervalSince1970) % period }

    /// Why `text` can't be used, or nil when it can (or is blank).
    public static func problem(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.isEmpty { return nil }
        if t.hasPrefix("otpauth-migration://") { return "This is a Google Authenticator export. Export the accounts one at a time instead." }
        if t.hasPrefix("otpauth://hotp") { return "Counter-based (HOTP) codes aren't supported. Only time-based codes are." }
        return OneTimeCode(text) == nil ? "This isn't a setup key or otpauth:// link." : nil
    }

    /// Issuer and account name from an otpauth:// link's label and parameters.
    public static func label(of link: String) -> (issuer: String, account: String) {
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

    public static func formatted(_ code: String) -> String {
        guard code.count >= 6 else { return code }
        let middle = code.index(code.startIndex, offsetBy: code.count / 2)
        return code[..<middle] + " " + code[middle...]
    }
}

/// A passkey stored on a login (protocol §6, Passkeys). Keys this version doesn't know are kept in `raw`.
public nonisolated struct Passkey: Identifiable, Hashable, Sendable {
    public var raw: [String: JSONValue]

    public var id: String { raw["id"]?.string ?? credentialID }
    public var credentialID: String { raw["credential_id"]?.string ?? "" }
    public var rpID: String { raw["rp_id"]?.string ?? "" }
    public var rpName: String { raw["rp_name"]?.string ?? "" }
    public var userHandle: String { raw["user_handle"]?.string ?? "" }
    public var userName: String { raw["user_name"]?.string ?? "" }
    public var userDisplayName: String { raw["user_display_name"]?.string ?? "" }
    /// base64url PKCS#8 DER of the P-256 private key.
    public var key: String { raw["key"]?.string ?? "" }
    public var created: Date? { raw["created"]?.string.flatMap { try? Date($0, strategy: .iso8601) } }

    public init?(raw: [String: JSONValue]) {
        guard raw["credential_id"]?.string != nil, raw["rp_id"]?.string != nil, raw["key"]?.string != nil else { return nil }
        self.raw = raw
    }

    public init(credentialID: Data, rpID: String, rpName: String, userHandle: Data, userName: String, userDisplayName: String,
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
