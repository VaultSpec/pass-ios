import Compression
import Foundation

/// Shared pieces of the importers (a port of FE/web/src/import/util.ts): CSV, ZIP and JSON reading, and building
/// payloads the way the apps write them, with blanks left out.
public nonisolated enum ImportKit {
    public typealias Payload = [String: JSONValue]

    /// A file that can't be imported, with a message for the user.
    public struct Failure: LocalizedError, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    // MARK: CSV

    /// RFC 4180 CSV: quoted fields, doubled quotes, newlines inside quotes, CRLF or LF.
    public static func parseCSV(_ input: String, delimiter: Unicode.Scalar = ",") -> [[String]] {
        var scalars = Array(input.unicodeScalars)
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }
        var rows: [[String]] = [], row: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < scalars.count, scalars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"", field.isEmpty {
                quoted = true
            } else if c == delimiter {
                row.append(String(field)); field = .init()
            } else if c == "\n" || c == "\r" {
                if c == "\r", i + 1 < scalars.count, scalars[i + 1] == "\n" { i += 1 }
                row.append(String(field)); rows.append(row); row = []; field = .init()
            } else {
                field.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(String(field)); rows.append(row) }
        return rows.filter { $0.contains { !$0.trimmed.isEmpty } }
    }

    /// CSV with a header row → rows keyed by the lower-cased header.
    public static func csvRecords(_ input: String) -> [[String: String]] {
        let rows = parseCSV(input)
        guard let first = rows.first else { return [] }
        let header = first.map { $0.trimmed.lowercased() }
        return rows.dropFirst().map { r in
            var record: [String: String] = [:]
            for (i, h) in header.enumerated() where record[h] == nil { record[h] = (i < r.count ? r[i] : "").trimmed }
            return record
        }
    }

    public static func csvHeader(_ input: String) -> [String] {
        let head = input.components(separatedBy: "\n").prefix(5).joined(separator: "\n")
        return (parseCSV(head).first ?? []).map { $0.trimmed.lowercased() }
    }

    static func requireColumns(_ input: String, _ needed: [String], source: String) throws {
        let header = csvHeader(input)
        let missing = needed.filter { !header.contains($0) }
        if !missing.isEmpty {
            throw Failure("This doesn’t look like a \(source) CSV export (missing “\(missing.joined(separator: "”, “"))”). Check that you picked the right file.")
        }
    }

    // MARK: JSON

    static func parseJSON(_ text: String, source: String) throws -> Any {
        var text = text
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) else {
            throw Failure("This isn’t a valid \(source) JSON export.")
        }
        return value
    }

    /// JavaScript's `String(value ?? '')` for a JSON value: numbers without a trailing ".0".
    static func str(_ value: Any?) -> String {
        switch value {
        case nil, is NSNull: return ""
        case let s as String: return s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            let d = n.doubleValue
            if d.rounded() == d, abs(d) < 1e15 { return String(Int64(d)) }
            return n.stringValue
        default: return ""
        }
    }

    static func obj(_ value: Any?) -> [String: Any] { value as? [String: Any] ?? [:] }
    static func list(_ value: Any?) -> [[String: Any]] { (value as? [Any] ?? []).compactMap { $0 as? [String: Any] } }

    /// JavaScript truthiness for JSON: true, non-zero numbers and non-empty strings.
    static func flag(_ value: Any?) -> Bool {
        switch value {
        case let n as NSNumber: n.doubleValue != 0
        case let s as String: !s.isEmpty
        default: false
        }
    }

    // MARK: ZIP

    /// The files in a ZIP archive (stored or deflated; no ZIP64 or encryption), by path.
    public static func readZip(_ data: Data) throws -> [String: Data] {
        let bad = Failure("This file isn’t a readable ZIP archive.")
        let bytes = [UInt8](data)
        func u16(_ at: Int) -> Int { at + 2 <= bytes.count ? Int(bytes[at]) | Int(bytes[at + 1]) << 8 : 0 }
        func u32(_ at: Int) -> Int { at + 4 <= bytes.count ? u16(at) | u16(at + 2) << 16 : 0 }
        // The end-of-central-directory record is within the last 64 KiB + 22 bytes.
        var end = -1
        var at = bytes.count - 22
        while at >= max(0, bytes.count - 22 - 65_535) {
            if u32(at) == 0x0605_4B50 { end = at; break }
            at -= 1
        }
        guard end >= 0 else { throw bad }
        let count = u16(end + 10)
        var entry = u32(end + 16)
        var files: [String: Data] = [:]
        for _ in 0..<count {
            guard u32(entry) == 0x0201_4B50 else { throw bad }
            let method = u16(entry + 10), flags = u16(entry + 8)
            let packed = u32(entry + 20), size = u32(entry + 24)
            let nameLength = u16(entry + 28), extra = u16(entry + 30), comment = u16(entry + 32)
            let local = u32(entry + 42)
            guard entry + 46 + nameLength <= bytes.count, flags & 1 == 0 else { throw bad }
            let name = String(decoding: bytes[(entry + 46)..<(entry + 46 + nameLength)], as: UTF8.self)
            entry += 46 + nameLength + extra + comment
            if name.hasSuffix("/") { continue }
            guard u32(local) == 0x0403_4B50 else { throw bad }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + packed <= bytes.count else { throw bad }
            let body = Data(bytes[start..<(start + packed)])
            switch method {
            case 0: files[name] = body
            case 8: files[name] = try inflate(body, size: size)
            default: throw bad
            }
        }
        return files
    }

    private static func inflate(_ data: Data, size: Int) throws -> Data {
        if size == 0 { return Data() }
        guard size <= 512 * 1024 * 1024 else { throw Failure("This archive is too large to import.") }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Failure("This file isn’t a readable ZIP archive.") }
        return out
    }

    /// The text of the first file whose path passes `test`, leaving out macOS's resource-fork folder.
    static func zipText(_ files: [String: Data], _ test: (String) -> Bool) -> String? {
        guard let name = files.keys.sorted().first(where: { test($0) && !$0.hasPrefix("__MACOSX") }) else { return nil }
        return String(decoding: files[name]!, as: UTF8.self)
    }

    // MARK: Building payloads

    /// A custom field, or nil when the value is blank.
    static func field(_ label: String, _ value: Any?, _ kind: FieldKind = .text, section: String? = nil) -> JSONValue? {
        let v = str(value).trimmed
        guard !v.isEmpty else { return nil }
        let name = label.trimmed
        var raw: [String: JSONValue] = [
            "id": .string(UUID().uuidString.lowercased()), "label": .string(name.isEmpty ? "Field" : name),
            "kind": .string(kind.rawValue), "value": .string(v),
        ]
        if let section, !section.isEmpty { raw["section"] = .string(section) }
        return .object(raw)
    }

    static func looksLikeURL(_ s: String) -> Bool {
        s.range(of: "^[a-z][a-z0-9+.-]*://", options: [.regularExpression, .caseInsensitive]) != nil
            || s.range(of: #"^[\w-]+(\.[\w-]+)+(/|$)"#, options: .regularExpression) != nil
    }

    static func hostTitle(_ url: String) -> String {
        guard let host = URLComponents(string: url)?.host, url.contains("://") else { return url }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    struct Build {
        var title: String? = nil
        var notes: String? = nil
        var favorite: Bool = false
        var urls: [String?] = []
        var fields: [JSONValue?] = []
        var values: [String: String?] = [:]
    }

    /// A payload with blanks left out, as the apps write it.
    static func item(_ type: ItemType, _ b: Build) -> Payload {
        var p: Payload = ["type": .string(type.wire), "title": .string((b.title ?? "").trimmed), "favorite": .bool(b.favorite)]
        let notes = (b.notes ?? "").trimmed
        if !notes.isEmpty { p["notes"] = .string(notes) }
        for (k, v) in b.values {
            let s = (v ?? "").trimmed
            if !s.isEmpty { p[k] = .string(s) }
        }
        if type == .login {
            var seen = Set<String>()
            let urls = b.urls.map { ($0 ?? "").trimmed }
                .filter { !$0.isEmpty && $0 != "http://" && $0 != "https://" && seen.insert($0).inserted }
            if !urls.isEmpty { p["urls"] = .array(urls.map(JSONValue.string)) }
        }
        let fields = b.fields.compactMap { $0 }
        if !fields.isEmpty { p["fields"] = .array(fields) }
        return p
    }

    /// A login, or a note when there's no username, password, one-time password or website.
    static func loginOrNote(_ b: Build, username: String? = nil, password: String? = nil, totp: String? = nil) -> Payload {
        let has = ([username, password, totp] + b.urls).contains { !($0 ?? "").trimmed.isEmpty }
        guard has else { return item(.note, b) }
        var b = b
        b.values["username"] = username
        b.values["password"] = password
        b.values["totp"] = totp
        return item(.login, b)
    }

    /// "MM/YY" from a month and a year in any form.
    static func expiry(_ month: Any?, _ year: Any?) -> String {
        let m = str(month).trimmed, y = str(year).trimmed
        if m.isEmpty, y.isEmpty { return "" }
        let mm = m.count >= 2 ? m : String(repeating: "0", count: 2 - m.count) + m
        return "\(mm)/\(y.count == 4 ? String(y.suffix(2)) : y)"
    }

    static func truthy(_ value: String?) -> Bool {
        ["1", "true", "yes", "y", "x"].contains((value ?? "").trimmed.lowercased())
    }

    /// Items grouped by the vault or folder they came from, in the order first seen.
    final class Collector {
        private var names: [String] = []
        private var groups: [String: [Payload]] = [:]
        var skipped = 0
        var notes: [String] = []

        func add(_ group: String?, _ payload: Payload?) {
            guard let payload else { skipped += 1; return }
            let name = (group ?? "").trimmed
            if groups[name] == nil { names.append(name); groups[name] = [] }
            groups[name]!.append(payload)
        }

        func result() throws -> ImportResult {
            let list = names.map { ImportResult.Group(name: $0, items: groups[$0]!.map(ItemPayload.init(fields:))) }
            guard list.contains(where: { !$0.items.isEmpty }) else { throw Failure("No items were found in this file.") }
            var unique: [String] = []
            for note in notes where !unique.contains(note) { unique.append(note) }
            return ImportResult(groups: list, skipped: skipped, notes: unique)
        }
    }
}

/// What an importer read from a file.
public nonisolated struct ImportResult: Sendable {
    public struct Group: Sendable {
        public var name: String
        public var items: [ItemPayload]
    }
    public var groups: [Group]
    /// Entries of a kind VaultSpec can't hold.
    public var skipped: Int
    public var notes: [String]

    public var total: Int { groups.reduce(0) { $0 + $1.items.count } }
    /// Groups with a name: the vaults or folders of the source app.
    public var named: [Group] { groups.filter { !$0.name.isEmpty && !$0.items.isEmpty } }
}

extension String {
    nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
