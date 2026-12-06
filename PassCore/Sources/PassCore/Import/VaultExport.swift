import Foundation

/// Unencrypted exports, in the same formats as the web app (FE/web/src/lib/export.ts): VaultSpec JSON, which
/// keeps every item type and field and imports back into VaultSpec, and a flat CSV most password managers read.
public nonisolated enum VaultExport {
    public static let format = "vaultspec-pass-export"

    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case json, csv
        public var id: String { rawValue }
        public var fileExtension: String { rawValue }
    }

    /// "vaultspec-pass-2026-12-06.json"
    public static func fileName(_ kind: Kind, date: Date = .now) -> String {
        "vaultspec-pass-\(date.formatted(.iso8601.year().month().day())).\(kind.fileExtension)"
    }

    public static func data(_ kind: Kind, vaults: [VaultInfo], items: [Item], date: Date = .now) throws -> Data {
        switch kind {
        case .json: try json(vaults: vaults, items: items, date: date)
        case .csv: Data(csv(vaults: vaults, items: items).utf8)
        }
    }

    /// Items grouped by vault. Attachments are listed without their keys, which mean nothing outside VaultSpec;
    /// the files themselves aren't included.
    public static func json(vaults: [VaultInfo], items: [Item], date: Date = .now) throws -> Data {
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let list: [JSONValue] = vaults.map { vault in
            var v: [String: JSONValue] = ["name": .string(vault.name)]
            if !vault.icon.isEmpty { v["icon"] = .string(vault.icon) }
            v["items"] = .array(items.filter { $0.vaultID == vault.id }.map { item in
                var p = item.payload.fields
                if let files = p["attachments"]?.array, !files.isEmpty {
                    p["attachments"] = .array(files.map { file in
                        guard case .object(var f) = file else { return file }
                        f["key"] = nil
                        return .object(f)
                    })
                }
                return .object(p)
            })
            return .object(v)
        }
        let export: JSONValue = .object([
            "format": .string(format), "version": .number(1), "exported_at": .string(stamp.string(from: date)), "vaults": .array(list),
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(export)
    }

    /// One row per item: folder, type, name, url, username, password, totp, notes, fields, favorite. Other built-in
    /// and custom fields go in "fields" as "Label: value" lines.
    public static func csv(vaults: [VaultInfo], items: [Item]) -> String {
        let names = Dictionary(vaults.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let header = ["folder", "type", "name", "url", "username", "password", "totp", "notes", "fields", "favorite"]
        let rows = items.compactMap { item -> String? in
            guard let folder = names[item.vaultID] else { return nil }
            let p = item.payload
            let builtin = p.type.fields.filter { !["username", "password", "totp"].contains($0.key) }.map { ($0.label, p.text($0.key)) }
            let custom = p.customFields.map { ($0.section.isEmpty ? $0.label : "\($0.section) / \($0.label)", $0.value) }
            let extra = (builtin + custom).filter { !$0.1.isEmpty }.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
            return [folder, p.typeWire, p.displayTitle, p.urls.joined(separator: ","), p.text("username"), p.text("password"),
                    p.text("totp"), p.notes, extra, p.favorite ? "1" : ""].map(cell).joined(separator: ",")
        }
        return ([header.joined(separator: ",")] + rows).joined(separator: "\r\n") + "\r\n"
    }

    private static func cell(_ v: String) -> String {
        v.contains(where: { $0 == "\"" || $0 == "," || $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
            ? "\"\(v.replacingOccurrences(of: "\"", with: "\"\""))\"" : v
    }
}
