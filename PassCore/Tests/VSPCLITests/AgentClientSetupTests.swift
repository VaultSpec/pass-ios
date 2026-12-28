#if os(macOS) // the vsp CLI, the importer's zip files and browser links are Mac-only
import Foundation
import Testing
@testable import PassCore

/// All in throwaway home folders: never the real ones.
struct AgentClientSetupTests {
    let vsp = "/Applications/VaultSpec Pass.app/Contents/MacOS/vsp"
    typealias S = AgentClientSetup

    func home(_ app: S.App, _ text: String?) throws -> (URL, URL) {
        let home = try tempDir()
        let file = home.appending(path: app.path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let text { try text.write(to: file, atomically: true, encoding: .utf8) }
        return (home, file)
    }

    @Test(arguments: S.App.allCases, [nil, "", "{}", "{\n}\n", "{\"a\": \"{\\\"mcpServers\\\": {\", \"b\": [1, {\"mcpServers\": {}}]}",
        "{\n  \"mcpServers\": {},\n  \"servers\": {}\n}", "{\"mcpServers\": {\"x\": {\"command\": \"y\"}}, \"servers\": {\"x\": {}}, \"z\": 1.50}"])
    func insertsAndKeepsEverythingElse(app: S.App, text: String?) throws {
        if app == .codex, text?.isEmpty == false { return }
        let (home, file) = try home(app, text)
        let change = try S.plan(app, home: home, vsp: vsp)
        #expect((try? String(contentsOf: file, encoding: .utf8)) == text, "planning writes nothing")
        try S.apply(change)
        #expect(S.status(app, home: home, vsp: vsp) == .connected)
        let after = try String(contentsOf: file, encoding: .utf8)
        // Only insertion: the old text is still there, in order, around what was added.
        var rest = after[...]
        for character in (text ?? "") { let i = try #require(rest.firstIndex(of: character)); rest = rest[rest.index(after: i)...] }
        #expect(after.contains("vaultspec"))
        #expect(throws: S.Failure.self) { try S.plan(app, home: home, vsp: vsp) }
    }

    @Test func codexKeepsItsTables() throws {
        let text = "model = \"x\"\n\n[mcp_servers.other]\ncommand = \"a\"\n"
        let (home, file) = try home(.codex, text)
        try S.apply(try S.plan(.codex, home: home, vsp: vsp))
        #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix(text))
        let (inline, _) = try self.home(.codex, "mcp_servers = { a = {} }\n")
        #expect(throws: S.Failure.self) { try S.plan(.codex, home: inline, vsp: vsp) }
    }

    @Test(arguments: ["// mine\n{}", "{\"mcpServers\": []}", "[]", "{\"mcpServers\": {\"vaultspec\": {\"command\": \"other\"}}}", "{"])
    func refusesWhatItDoesntUnderstand(text: String) throws {
        let (home, file) = try home(.cursor, text)
        #expect(throws: S.Failure.self) { try S.plan(.cursor, home: home, vsp: vsp) }
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
    }

    @Test func keepsLinksPermissionsAndNewerContents() throws {
        let (home, file) = try home(.cursor, nil)
        let target = home.appending(path: "dotfiles.json")
        try "{}".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        let stale = try S.plan(.cursor, home: home, vsp: vsp)
        try S.apply(try S.plan(.cursor, home: home, vsp: vsp))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == target.path)
        #expect(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o640)
        #expect(throws: S.Failure.self) { try S.apply(stale) }
        #expect(S.status(.cursor, home: try tempDir(), vsp: vsp) == .notInstalled)
    }
}
#endif
