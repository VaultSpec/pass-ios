#if os(macOS)
import Foundation

/// Connecting a coding agent: adds `vaultspec` to its MCP configuration. These files belong to other apps, so it
/// only ever inserts text, checks that nothing else changed, and refuses anything it doesn't fully understand.
public nonisolated enum AgentClientSetup {
    public enum App: String, CaseIterable, Identifiable, Sendable {
        case claudeCode = "Claude Code", claudeDesktop = "Claude Desktop", cursor = "Cursor", vsCode = "VS Code"
        case codex = "Codex", windsurf = "Windsurf"
        public var id: String { rawValue }

        /// Relative to the home folder.
        public var path: String {
            switch self {
            case .claudeCode: ".claude.json"
            case .claudeDesktop: "Library/Application Support/Claude/claude_desktop_config.json"
            case .cursor: ".cursor/mcp.json"
            case .vsCode: "Library/Application Support/Code/User/mcp.json"
            case .codex: ".codex/config.toml"
            case .windsurf: ".codeium/windsurf/mcp_config.json"
            }
        }
        var key: String { self == .vsCode ? "servers" : "mcpServers" }
    }

    public enum Status: Equatable, Sendable { case notInstalled, notConnected, connected, other, unreadable(String) }

    public struct Change: Equatable, Sendable {
        public let file: URL
        /// The lines that will be added, for showing before anything is written.
        public let added: String
        let before: Data?
        let after: String
    }

    public struct Failure: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The entry to add by hand, when a file can't be edited safely.
    public static func snippet(_ app: App, vsp: String) -> String {
        if app == .codex { return "[mcp_servers.vaultspec]\ncommand = \(quote(vsp))\nargs = [\"mcp\"]\n" }
        return "\"vaultspec\": \(entry(app, vsp))"
    }

    private static func entry(_ app: App, _ vsp: String) -> String {
        let type = app == .vsCode || app == .claudeCode ? "\"type\": \"stdio\", " : ""
        return "{ \(type)\"command\": \(quote(vsp)), \"args\": [\"mcp\"] }"
    }

    /// A JSON string, which is also a TOML basic string.
    static func quote(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [text], options: .withoutEscapingSlashes)
        return String(String(decoding: data ?? Data("[\"\"]".utf8), as: UTF8.self).dropFirst().dropLast())
    }

    private static func file(_ app: App, _ home: URL) -> URL {
        let url = home.appending(path: app.path)
        // A dotfiles manager may link it: edit what it points to, and keep the link.
        guard let real = realpath(url.path, nil) else { return url }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real))
    }

    public static func status(_ app: App, home: URL, vsp: String) -> Status {
        let url = file(app, home)
        guard let data = FileManager.default.contents(atPath: url.path) else {
            let folder = app == .claudeCode ? home.appending(path: ".claude") : url.deletingLastPathComponent()
            return FileManager.default.fileExists(atPath: folder.path) ? .notConnected : .notInstalled
        }
        let text = String(decoding: data, as: UTF8.self)
        if app == .codex {
            guard let range = text.range(of: #"(?m)^\s*\[\s*mcp_servers\s*\.\s*"?vaultspec"?\s*\]"#, options: .regularExpression) else { return .notConnected }
            let rest = text[range.upperBound...]
            let table = rest.range(of: #"(?m)^\s*\["#, options: .regularExpression).map { rest[..<$0.lowerBound] } ?? rest
            return table.contains("command = \(quote(vsp))") ? .connected : .other
        }
        if text.allSatisfy(\.isWhitespace) { return .notConnected }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .unreadable("It has comments or isn't plain JSON, so add the entry by hand.")
        }
        guard let existing = (root[app.key] as? [String: Any])?["vaultspec"] else { return .notConnected }
        return (existing as? [String: Any])?["command"] as? String == vsp ? .connected : .other
    }

    /// What connecting would change. Nothing is written.
    public static func plan(_ app: App, home: URL, vsp: String) throws(Failure) -> Change {
        let url = file(app, home)
        switch status(app, home: home, vsp: vsp) {
        case .connected: throw Failure(message: "Already connected.")
        case .other: throw Failure(message: "It already has a different “vaultspec” entry. Remove that first.")
        case .unreadable(let why): throw Failure(message: why)
        case .notInstalled, .notConnected: break
        }
        let before = FileManager.default.contents(atPath: url.path)
        guard let text = before.map({ String(data: $0, encoding: .utf8) }) ?? "" else { throw Failure(message: "The file isn't text.") }
        if app == .codex {
            let added = snippet(app, vsp: vsp)
            // A dotted or inline mcp_servers would clash with a table of our own.
            if text.range(of: #"(?m)^\s*mcp_servers\s*[=.]"#, options: .regularExpression) != nil {
                throw Failure(message: "Its servers are written in a way Pass can't edit, so add the entry by hand.")
            }
            let gap = text.isEmpty ? "" : text.hasSuffix("\n") ? "\n" : "\n\n"
            return Change(file: url, added: added, before: before, after: text + gap + added)
        }
        let line = "\"vaultspec\": \(entry(app, vsp))"
        let after: String, added: String
        if text.allSatisfy(\.isWhitespace) {
            added = "{\n  \"\(app.key)\": {\n    \(line)\n  }\n}\n"
            after = added
        } else {
            let bytes = Array(text.utf8)
            guard let root = openBrace(bytes, at: 0) else { throw Failure(message: "Pass couldn't find where to add it, so add the entry by hand.") }
            let at: Int, insert: String
            if let servers = valueStart(bytes, object: root, key: app.key) {
                guard bytes[servers] == UInt8(ascii: "{") else { throw Failure(message: "Its “\(app.key)” isn't an object, so add the entry by hand.") }
                at = servers + 1
                insert = "\n    \(line)" + (isEmptyObject(bytes, servers) ? "\n  " : ",")
            } else {
                at = root + 1
                insert = "\n  \"\(app.key)\": {\n    \(line)\n  }" + (isEmptyObject(bytes, root) ? "\n" : ",")
            }
            added = insert.trimmingCharacters(in: CharacterSet(charactersIn: "\n ,"))
            after = String(decoding: bytes[..<at], as: UTF8.self) + insert + String(decoding: bytes[at...], as: UTF8.self)
        }
        // Parsed again, it must be exactly the old contents plus our entry.
        var expected = (before.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        var servers = expected[app.key] as? [String: Any] ?? [:]
        servers["vaultspec"] = try? JSONSerialization.jsonObject(with: Data(entry(app, vsp).utf8))
        expected[app.key] = servers
        guard let got = try? JSONSerialization.jsonObject(with: Data(after.utf8)) as? NSDictionary, got.isEqual(to: expected) else {
            throw Failure(message: "Pass couldn't edit it safely, so add the entry by hand.")
        }
        return Change(file: url, added: added, before: before, after: after)
    }

    /// Writes the change, unless the file has changed since it was planned.
    public static func apply(_ change: Change) throws(Failure) {
        let fm = FileManager.default
        guard fm.contents(atPath: change.file.path) == change.before else { throw Failure(message: "The file changed meanwhile. Try again.") }
        do {
            try fm.createDirectory(at: change.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            // These files can hold other servers' tokens: keep the permissions, and a new one is yours only.
            let mode = (try? fm.attributesOfItem(atPath: change.file.path))?[.posixPermissions] as? Int ?? 0o600
            let temp = change.file.deletingLastPathComponent().appending(path: ".\(change.file.lastPathComponent).vaultspec-\(UUID().uuidString.prefix(6))")
            guard fm.createFile(atPath: temp.path, contents: Data(change.after.utf8), attributes: [.posixPermissions: mode]) else {
                throw Failure(message: "Can't write \(change.file.path).")
            }
            guard rename(temp.path, change.file.path) == 0 else {
                try? fm.removeItem(at: temp)
                throw Failure(message: "Can't write \(change.file.path).")
            }
        } catch let failure as Failure { throw failure } catch { throw Failure(message: error.localizedDescription) }
    }

    // MARK: Finding a place in JSON that has already parsed

    private static func skipSpace(_ b: [UInt8], _ i: Int) -> Int {
        var i = i
        while i < b.count, [0x20, 0x09, 0x0A, 0x0D].contains(b[i]) { i += 1 }
        return i
    }

    private static func openBrace(_ b: [UInt8], at start: Int) -> Int? {
        let i = skipSpace(b, start)
        return i < b.count && b[i] == UInt8(ascii: "{") ? i : nil
    }

    private static func isEmptyObject(_ b: [UInt8], _ open: Int) -> Bool {
        let i = skipSpace(b, open + 1)
        return i < b.count && b[i] == UInt8(ascii: "}")
    }

    /// The end (exclusive) of the string that starts at `i`.
    private static func stringEnd(_ b: [UInt8], _ i: Int) -> Int? {
        var i = i + 1
        while i < b.count {
            if b[i] == UInt8(ascii: "\\") { i += 2; continue }
            if b[i] == UInt8(ascii: "\"") { return i + 1 }
            i += 1
        }
        return nil
    }

    /// Where the value of a direct key of the object starts.
    private static func valueStart(_ b: [UInt8], object: Int, key: String) -> Int? {
        var i = object + 1, depth = 0, found: Int?
        while i < b.count {
            switch b[i] {
            case UInt8(ascii: "\""):
                guard let end = stringEnd(b, i) else { return nil }
                let next = skipSpace(b, end)
                if depth == 0, next < b.count, b[next] == UInt8(ascii: ":"),
                   let name = try? JSONSerialization.jsonObject(with: Data(b[i..<end]), options: .fragmentsAllowed) as? String, name == key {
                    found = skipSpace(b, next + 1)
                }
                i = end
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return found }
                depth -= 1
            default: break
            }
            i += 1
        }
        return found
    }
}
#endif
