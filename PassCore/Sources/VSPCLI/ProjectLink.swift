#if os(macOS)
import Foundation
import PassCore

/// Which Environment item belongs to a project: the `[environment]` table of `.vsp.toml`, safe to commit.
/// It holds names for people to read and the IDs that are used, so renaming the item or vault keeps the link.
struct ProjectLink: Equatable {
    static let fileName = ".vsp.toml"
    static let table = "environment"

    var vault: String
    var item: String
    var vaultID: String
    var itemID: String

    init(_ row: Control.ItemRow) { vault = row.vault; item = row.title; vaultID = row.vaultID; itemID = row.id }

    /// Reads the `[environment]` table; nil if there is none. Other tables and keys are ignored.
    init?(parsing text: String) throws {
        guard let range = Self.section(of: Self.lines(text)) else { return nil }
        var found: [String: String] = [:]
        for line in Self.lines(text)[range].dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eq = trimmed.firstIndex(of: "=") else { throw Self.malformed }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
            guard ["vault", "item", "vault_id", "item_id"].contains(key) else { continue }
            guard found[key] == nil else { throw Self.malformed }
            found[key] = try Self.unquote(trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces))
        }
        guard let itemID = found["item_id"], !itemID.isEmpty, let vaultID = found["vault_id"], !vaultID.isEmpty else { throw Self.malformed }
        self.itemID = itemID
        self.vaultID = vaultID
        vault = found["vault"] ?? ""
        item = found["item"] ?? ""
    }

    /// `text` with its `[environment]` table replaced or added; everything else is kept.
    func written(into text: String) -> String {
        let table = ["[\(Self.table)]", "vault = \(Self.quote(vault))", "item = \(Self.quote(item))",
                     "vault_id = \(Self.quote(vaultID))", "item_id = \(Self.quote(itemID))"]
        var lines = Self.lines(text)
        if let range = Self.section(of: lines) {
            // Keep the blank lines and comments that end the table: they belong to the next one.
            var end = range.upperBound
            while end - 1 > range.lowerBound, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty
                || lines[end - 1].trimmingCharacters(in: .whitespaces).hasPrefix("#") { end -= 1 }
            lines.replaceSubrange(range.lowerBound..<end, with: table)
            return lines.joined(separator: "\n")
        }
        if text.isEmpty {
            return "# VaultSpec Pass: this project's Environment item. Safe to commit: there are no values here.\n"
                + table.joined(separator: "\n") + "\n"
        }
        return text + (text.hasSuffix("\n") ? "\n" : "\n\n") + table.joined(separator: "\n") + "\n"
    }

    private static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    /// The table's lines: its header up to the next header or the end.
    private static func section(of lines: [String]) -> Range<Int>? {
        func header(_ line: String) -> String? {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("["), let close = trimmed.lastIndex(of: "]") else { return nil }
            return trimmed[...close].replacingOccurrences(of: " ", with: "")
        }
        guard let start = lines.firstIndex(where: { header($0) == "[\(table)]" }) else { return nil }
        let end = lines[(start + 1)...].firstIndex { header($0) != nil } ?? lines.count
        return start..<end
    }

    private static let malformed = VSPError.failed("\(fileName) can't be read. Link again with: vsp env link <vault>/<item> --force")

    private static func quote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F: out += String(format: "\\u%04X", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    private static func unquote(_ text: String) throws -> String {
        let scalars = Array(text.unicodeScalars)
        guard let mark = scalars.first, mark == "\"" || mark == "'" else { throw malformed }
        var out = String.UnicodeScalarView()
        var i = 1
        while i < scalars.count, scalars[i] != mark {
            if mark == "\"", scalars[i] == "\\" {
                i += 1
                guard i < scalars.count else { throw malformed }
                switch scalars[i] {
                case "\"", "\\": out.append(scalars[i])
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                case "u":
                    guard i + 4 < scalars.count else { throw malformed }
                    let hex = String(String.UnicodeScalarView(scalars[(i + 1)...(i + 4)]))
                    guard let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) else { throw malformed }
                    out.append(scalar)
                    i += 4
                default: throw malformed
                }
            } else { out.append(scalars[i]) }
            i += 1
        }
        guard i < scalars.count else { throw malformed }
        let tail = String(String.UnicodeScalarView(scalars[(i + 1)...])).trimmingCharacters(in: .whitespaces)
        guard tail.isEmpty || tail.hasPrefix("#") else { throw malformed }
        return String(out)
    }

    // MARK: Files

    /// The top of the git checkout (or worktree) containing `dir`, if any.
    static func gitRoot(_ dir: URL) -> URL? {
        var at = dir.standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: at.appending(path: ".git").path) { return at }
            let parent = at.deletingLastPathComponent().standardizedFileURL
            if parent.path == at.path || at.path == "/" { return nil }
            at = parent
        }
    }

    /// The nearest `.vsp.toml` from `dir` up to the top of its git checkout. Outside git, only `dir` itself.
    static func find(from dir: URL) -> URL? {
        let root = (gitRoot(dir) ?? dir).standardizedFileURL
        var at = dir.standardizedFileURL
        while true {
            let file = at.appending(path: fileName)
            if FileManager.default.fileExists(atPath: file.path) { return file }
            if at.path == root.path || at.path == "/" { return nil }
            at = at.deletingLastPathComponent().standardizedFileURL
        }
    }

    static func load(_ file: URL) throws -> ProjectLink? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { throw VSPError.failed("Can't read \(file.path).") }
        return try ProjectLink(parsing: text)
    }

    /// Never writes through a symlink, which could point outside the project.
    func save(_ file: URL) throws {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil {
            throw VSPError.failed("\(file.path) is a symbolic link. Replace it with a file first.")
        }
        var text = ""
        if FileManager.default.fileExists(atPath: file.path) {
            guard let current = try? String(contentsOf: file, encoding: .utf8) else { throw VSPError.failed("Can't read \(file.path).") }
            text = current
        }
        try SecretFile.write(written(into: text), to: file, mode: 0o644)
    }
}

extension VSPCommand {
    /// The item a command names; `.` or nothing is the project's linked Environment item.
    func envParams(_ locator: String?) throws -> Control.Params {
        if let locator, locator != "." { return try ItemLocator(locator).params }
        guard let file = ProjectLink.find(from: console.cwd), let link = try ProjectLink.load(file) else {
            throw VSPError.usage("This project isn't linked to an Environment item. Name one, or run: vsp env link <vault>/<item>")
        }
        return Control.Params(vault: link.vaultID, item: link.itemID)
    }

    /// `vsp env link`: records the project's Environment item in `.vsp.toml`, or shows it.
    func envLink(_ args: [String]) async throws -> Int32 {
        struct Out: Encodable { var file: String; var vault: String; var item: String; var vaultId: String; var itemId: String }
        func show(_ link: ProjectLink, _ file: URL) throws {
            try printJSON(Out(file: file.path, vault: link.vault, item: link.item, vaultId: link.vaultID, itemId: link.itemID))
        }
        let a = try Arguments(args, valued: ["dir"], flags: ["force", "json"])
        try a.expect(0...1, "vsp env link [<vault>/<item>] [--dir D] [--force] [--json]")
        let dir = a.value("dir").map(console.path)
        guard let locator = a.positional.first else {
            guard let file = ProjectLink.find(from: dir ?? console.cwd), let link = try ProjectLink.load(file) else {
                throw VSPError.failed("This project isn't linked. Run: vsp env link <vault>/<item>")
            }
            if a.flag("json") { try show(link, file) } else { console.line("Linked to “\(link.item)” in \(link.vault) (\(file.path)).") }
            return ExitCode.ok
        }
        let file = (dir ?? ProjectLink.gitRoot(console.cwd) ?? console.cwd).appending(path: ProjectLink.fileName)
        let link = ProjectLink(try await envItem(try ItemLocator(locator).params).row)
        if FileManager.default.fileExists(atPath: file.path), !a.flag("force"),
           let current = try ProjectLink.load(file), current.itemID != link.itemID {
            throw VSPError.failed("\(file.path) links to “\(current.item)” in \(current.vault). Add --force to change it.")
        }
        try link.save(file)
        if a.flag("json") { try show(link, file); return ExitCode.ok }
        console.line("Linked this project to “\(link.item)” in \(link.vault). \(file.path) is safe to commit.")
        console.line("Now: vsp env get, vsp env write, vsp env set . KEY=VALUE")
        return ExitCode.ok
    }
}
#endif
