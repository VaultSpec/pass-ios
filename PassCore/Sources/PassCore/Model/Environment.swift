import Foundation

// Environment items, .env files and secret references (FE/spec/protocol.md §6, Environments).
// Vectors: FE/spec/env-vectors.json.

/// One `KEY=value` pair of an Environment item.
public nonisolated struct EnvVariable: Equatable, Hashable, Sendable, Identifiable {
    public var key: String
    public var value: String
    public var secret: Bool
    /// Properties from newer apps, kept as they were.
    public var extra: [String: JSONValue] = [:]

    public var id: String { key }

    public init(key: String, value: String, secret: Bool? = nil) {
        self.key = key
        self.value = value
        self.secret = secret ?? DotEnv.looksSecret(key: key, value: value)
    }

    init?(raw: [String: JSONValue]) {
        guard let key = raw["key"]?.string else { return nil }
        self.key = key
        value = raw["value"]?.string ?? ""
        secret = raw["secret"]?.bool ?? true
        extra = raw.filter { !["key", "value", "secret"].contains($0.key) }
    }

    var raw: [String: JSONValue] {
        extra.merging(["key": .string(key), "value": .string(value), "secret": .bool(secret)]) { $1 }
    }

    /// `[A-Za-z_][A-Za-z0-9_.-]*`
    public static func isValidKey(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first, first == "_" || first.isASCIILetter else { return false }
        return key.unicodeScalars.allSatisfy { $0.isASCIILetter || $0.isASCIIDigit || "_.-".unicodeScalars.contains($0) }
    }
}

nonisolated extension ItemPayload {
    /// An Environment item's variables, in order. Setting it drops later duplicates of a key.
    public var variables: [EnvVariable] {
        get { fields["variables"]?.array?.compactMap { $0.object.flatMap(EnvVariable.init(raw:)) } ?? [] }
        set {
            var seen = Set<String>()
            let unique = newValue.filter { !$0.key.isEmpty && seen.insert($0.key).inserted }
            setRaw("variables", unique.isEmpty ? nil : .array(unique.map { .object($0.raw) }))
        }
    }

    /// The value of one variable, by exact key.
    public func variable(_ key: String) -> EnvVariable? { variables.first { $0.key == key } }

    /// Adds or replaces variables, keeping the position of keys that were already there.
    public mutating func setVariables(_ updates: [EnvVariable]) {
        var list = variables
        for update in updates {
            if let index = list.firstIndex(where: { $0.key == update.key }) {
                var merged = update
                merged.extra = list[index].extra
                list[index] = merged
            } else {
                list.append(update)
            }
        }
        variables = list
    }
}

private nonisolated extension Unicode.Scalar {
    var isASCIILetter: Bool { ("a"..."z").contains(self) || ("A"..."Z").contains(self) }
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

// MARK: - .env files

public nonisolated enum DotEnv {
    public struct Parsed: Equatable, Sendable {
        public var variables: [(key: String, value: String)]
        /// 1-based numbers of lines that couldn't be read.
        public var invalidLines: [Int]

        public static func == (a: Parsed, b: Parsed) -> Bool {
            a.invalidLines == b.invalidLines && a.variables.map { [$0.key, $0.value] } == b.variables.map { [$0.key, $0.value] }
        }
    }

    /// Reads a .env file (protocol §6, `.env` files).
    public static func parse(_ text: String) -> Parsed {
        let lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        var variables: [(key: String, value: String)] = []
        var invalid: [Int] = []
        var index = 0

        func put(_ key: String, _ value: String) {
            if let existing = variables.firstIndex(where: { $0.key == key }) { variables[existing].value = value }
            else { variables.append((key, value)) }
        }

        while index < lines.count {
            let number = index + 1
            var line = Substring(lines[index])
            index += 1
            line = line.drop { $0 == " " || $0 == "\t" }
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = line.dropFirst(7).drop { $0 == " " || $0 == "\t" } }
            guard let equals = line.firstIndex(of: "=") else { invalid.append(number); continue }
            let key = line[..<equals].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard EnvVariable.isValidKey(key) else { invalid.append(number); continue }
            var rest = line[line.index(after: equals)...].drop { $0 == " " || $0 == "\t" }

            guard let quote = rest.first, quote == "\"" || quote == "'" else {
                put(key, unquoted(rest))
                continue
            }
            // A quoted value, which may continue on the following lines.
            rest = rest.dropFirst()
            var value = ""
            var closed = false
            var after = Substring("")
            var startLine = number
            scan: while true {
                var chars = rest.makeIterator()
                var consumed = rest.startIndex
                while let c = chars.next() {
                    consumed = rest.index(after: consumed)
                    if c == quote {
                        closed = true
                        after = rest[consumed...]
                        break scan
                    }
                    if quote == "\"", c == "\\" {
                        guard let next = chars.next() else { value.append("\\"); break }
                        consumed = rest.index(after: consumed)
                        switch next {
                        case "n": value.append("\n")
                        case "r": value.append("\r")
                        case "t": value.append("\t")
                        case "\"": value.append("\"")
                        case "\\": value.append("\\")
                        case "$": value.append("$")
                        default: value.append("\\"); value.append(next)
                        }
                    } else {
                        value.append(c)
                    }
                }
                guard index < lines.count else { break }
                value.append("\n")
                rest = Substring(lines[index])
                index += 1
            }
            startLine = number
            let tail = after.drop { $0 == " " || $0 == "\t" }
            if closed, tail.isEmpty || tail.hasPrefix("#") {
                put(key, value)
            } else {
                invalid.append(startLine)
                if !closed { break }
            }
        }
        return Parsed(variables: variables, invalidLines: invalid)
    }

    private static func unquoted(_ rest: Substring) -> String {
        var end = rest.endIndex
        var previous: Character?
        for i in rest.indices {
            if rest[i] == "#", previous == " " || previous == "\t" { end = i; break }
            previous = rest[i]
        }
        var value = rest[..<end]
        while let last = value.last, last == " " || last == "\t" { value = value.dropLast() }
        return String(value)
    }

    private static let plain = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_./:@%+,=-")

    /// Writes variables as a .env file that `parse` reads back unchanged.
    public static func write(_ variables: [(key: String, value: String)], header: [String] = []) -> String {
        var out = header.map { "# " + $0 + "\n" }.joined()
        for (key, value) in variables { out += "\(key)=\(quoted(value))\n" }
        return out
    }

    public static func quoted(_ value: String) -> String {
        if value.unicodeScalars.allSatisfy(plain.contains) { return value }
        var out = "\""
        for c in value {
            switch c {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\r\n": out += "\\r\\n"
            case "$": out += "\\$"
            default: out.append(c)
            }
        }
        return out + "\""
    }

    /// Whether an imported variable should be hidden until revealed.
    public static func looksSecret(key: String, value: String) -> Bool {
        let upper = key.uppercased()
        let words = ["SECRET", "TOKEN", "PASSWORD", "PASS", "KEY", "PRIVATE", "CREDENTIAL", "AUTH", "DSN"]
        if words.contains(where: upper.contains) { return true }
        // A URL with a password in it: scheme://user:password@host
        if upper.hasSuffix("_URL") || upper.hasSuffix("URI"),
           let url = URL(string: value), url.password?.isEmpty == false { return true }
        return false
    }
}

// MARK: - Secret references

/// `vs://<vault>/<item>/<field>` (protocol §6, Secret references).
public nonisolated struct SecretReference: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let vault: String
    public let item: String
    public let field: String

    public static let scheme = "vs://"

    public init(vault: String, item: String, field: String) {
        self.vault = vault
        self.item = item
        self.field = field
    }

    public enum ParseError: Error, Equatable { case notAReference, wrongShape, badEncoding }

    public init(parsing text: String) throws(ParseError) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix(Self.scheme) else { throw .notAReference }
        let parts = trimmed.dropFirst(Self.scheme.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { throw .wrongShape }
        var decoded: [String] = []
        for part in parts {
            guard let value = String(part).removingPercentEncoding, !value.isEmpty else { throw .badEncoding }
            decoded.append(value)
        }
        self.init(vault: decoded[0], item: decoded[1], field: decoded[2])
    }

    public static func isReference(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix(scheme)
    }

    private static let encodeSet = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "%/?#"))
        .union(.init(charactersIn: " "))

    private static func encode(_ part: String) -> String {
        part.addingPercentEncoding(withAllowedCharacters: encodeSet) ?? part
    }

    public var description: String { Self.scheme + [vault, item, field].map(Self.encode).joined(separator: "/") }

    // MARK: Resolving

    public struct Vault: Sendable {
        public let id: String
        public let name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    public struct Entry: Sendable {
        public let id: String
        public let vaultID: String
        public let payload: ItemPayload
        public init(id: String, vaultID: String, payload: ItemPayload) {
            self.id = id; self.vaultID = vaultID; self.payload = payload
        }
    }

    public struct Resolved: Equatable, Sendable {
        public let vaultID: String
        public let itemID: String
        /// How the field is named in the item: the variable key, the built-in key or the custom field's label.
        public let fieldName: String
        public let value: String
        public let secret: Bool
    }

    public enum ResolveError: LocalizedError, Equatable {
        case vaultNotFound(String), itemNotFound(String), fieldNotFound(String)
        case ambiguous(what: String, name: String, ids: [String])

        public var errorDescription: String? {
            switch self {
            case .vaultNotFound(let name): "No vault named “\(name)”."
            case .itemNotFound(let name): "No item named “\(name)” in that vault."
            case .fieldNotFound(let name): "The item has no field “\(name)”."
            case .ambiguous(let what, let name, let ids):
                "More than one \(what) is named “\(name)”. Use an ID instead: \(ids.joined(separator: ", "))."
            }
        }

        /// A short code for JSON output and vectors.
        public var code: String {
            switch self {
            case .vaultNotFound: "vault_not_found"
            case .itemNotFound: "item_not_found"
            case .fieldNotFound: "field_not_found"
            case .ambiguous: "ambiguous"
            }
        }
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: .caseInsensitive) == .orderedSame }

    /// The first candidate list with any match: exactly one wins, more is ambiguous.
    private static func pick<T>(_ stages: [[T]], id: (T) -> String, what: String, name: String,
                                missing: ResolveError) throws(ResolveError) -> T {
        for stage in stages where !stage.isEmpty {
            guard stage.count == 1 else { throw .ambiguous(what: what, name: name, ids: stage.map(id)) }
            return stage[0]
        }
        throw missing
    }

    public func resolve(vaults: [Vault], items: [Entry]) throws(ResolveError) -> Resolved {
        let v = try Self.pick([vaults.filter { $0.id == vault }, vaults.filter { Self.same($0.name, vault) }],
                              id: \.id, what: "vault", name: vault, missing: .vaultNotFound(vault))
        let inVault = items.filter { $0.vaultID == v.id }
        let entry = try Self.pick([inVault.filter { $0.id == item }, inVault.filter { Self.same($0.payload.title, item) }],
                                  id: \.id, what: "item", name: item, missing: .itemNotFound(item))
        let p = entry.payload
        typealias Candidate = (id: String, name: String, value: String, secret: Bool)
        let variables: [Candidate] = p.variables.map { ($0.key, $0.key, $0.value, $0.secret) }
        let builtIns = p.type.fields + [FieldSpec(key: "notes", label: "Notes", kind: .text)]
        // Spelled out step by step: Xcode 26's compiler crashes on the one-line form.
        let builtInValues: [(FieldSpec, Candidate)] = builtIns.compactMap { (spec: FieldSpec) -> (FieldSpec, Candidate)? in
            let value = p.text(spec.key)
            if value.isEmpty { return nil }
            let candidate: Candidate = (id: spec.key, name: spec.key, value: value, secret: spec.kind.secret)
            return (spec, candidate)
        }
        let custom: [(CustomField, Candidate)] = p.customFields.map { ($0, ($0.id, $0.label, $0.value, $0.kind.secret)) }
        let stages: [[Candidate]] = [
            variables.filter { $0.name == field },
            variables.filter { Self.same($0.name, field) },
            builtInValues.filter { $0.0.key == field }.map(\.1),
            builtInValues.filter { Self.same($0.0.label, field) }.map(\.1),
            custom.filter { $0.0.id == field }.map(\.1),
            custom.filter { Self.same($0.0.label, field) }.map(\.1),
        ]
        let found = try Self.pick(stages, id: \.id, what: "field", name: field, missing: .fieldNotFound(field))
        return Resolved(vaultID: v.id, itemID: entry.id, fieldName: found.name, value: found.value, secret: found.secret)
    }
}
