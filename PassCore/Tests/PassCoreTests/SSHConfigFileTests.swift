#if os(macOS)
import Foundation
import Testing
@testable import PassCore

struct SSHConfigFileTests {
    private func file(_ text: String?) throws -> SSHConfigFile {
        let dir = URL(fileURLWithPath: "/tmp").appending(path: "vsp-sshcfg-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "config")
        if let text { try text.write(to: url, atomically: true, encoding: .utf8) }
        return SSHConfigFile(url: url, socketDisplayPath: "~/.vaultspec/agent.sock")
    }

    private let onePassword = """
    Host *
    \tIdentityAgent "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"

    Host build
      HostName build.example.com
      User deploy
    """

    @Test func findsTheAgentSshUsesNow() throws {
        let config = try file(onePassword)
        #expect(config.otherAgent == "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock")
        #expect(SSHConfigFile.agentName(config.otherAgent!) == "1Password")
        #expect(!config.usesPass)
        #expect(try file(nil).otherAgent == nil)
        #expect(try file("Host *\n  IdentityAgent none\n").otherAgent == nil)
    }

    @Test func addsAtTheTopAndRemovesCleanly() throws {
        let config = try file(onePassword)
        try config.addBlock()
        try config.addBlock() // once only
        let added = try String(contentsOf: config.url, encoding: .utf8)
        #expect(added.hasPrefix(config.block + "\n\n"))
        #expect(added.components(separatedBy: "agent.sock\"").count == 3) // ours and 1Password's
        #expect(config.usesPass)
        #expect(try String(contentsOf: config.backupURL, encoding: .utf8) == onePassword)
        // The other agent is still found, after ours
        #expect(config.otherAgent?.contains("1password") == true)

        try config.removeBlock()
        #expect(try String(contentsOf: config.url, encoding: .utf8) == onePassword)
        #expect(!config.usesPass)
    }

    @Test func removesTheBlockOlderVersionsWrote() throws {
        let config = try file("# VaultSpec Pass SSH agent\nHost *\n  IdentityAgent \"~/.vaultspec/agent.sock\"\n\n" + onePassword)
        try config.removeBlock()
        #expect(try String(contentsOf: config.url, encoding: .utf8) == onePassword)
    }

    @Test func createsTheFileWhenThereIsNone() throws {
        let config = try file(nil)
        try config.addBlock()
        #expect(config.usesPass)
        let mode = try FileManager.default.attributesOfItem(atPath: config.url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}
#endif
