#if os(macOS)
import Foundation
import Testing
@testable import PassCore

/// Git signing against real git and OpenSSH, in a throwaway HOME, global config and repository, with
/// the Pass agent on a temporary socket. Nothing touches the real ~/.gitconfig.
@Suite(.serialized)
// Off the main actor: these wait for ssh, ssh-keygen and git, which talk to an agent served from this
// process. Blocking the main actor while they do could starve the agent and hang the run.
nonisolated struct GitSigningTests {
    private let root: URL
    private let home: URL
    private let config: URL
    private let repo: URL
    private let socket: String
    private let support: URL

    init() throws {
        root = URL(fileURLWithPath: "/tmp").appending(path: "vsp-git-\(UUID().uuidString.prefix(8))")
        home = root.appending(path: "home")
        config = home.appending(path: ".gitconfig")
        repo = root.appending(path: "repo")
        socket = root.appending(path: "a.sock").path
        // A space, like ~/Library/Application Support
        support = home.appending(path: "Library/Application Support/VaultSpec Pass")
        for url in [home, repo] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try "[user]\n\tname = Test User\n\temail = test@example.com\n[init]\n\tdefaultBranch = main\n"
            .write(to: config, atomically: true, encoding: .utf8)
    }

    private var environment: [String: String] {
        ["HOME": home.path, "GIT_CONFIG_GLOBAL": config.path, "GIT_CONFIG_NOSYSTEM": "1"]
    }

    private var signing: GitSigning { GitSigning(socketPath: socket, supportDirectory: support, environment: environment) }

    @discardableResult
    private func git(_ arguments: [String]) async throws -> (Int32, String) {
        // ssh and git talk to the agent in this process: wait on a thread of our own.
        try await Blocking.run { [self] in try self.gitBlocking(arguments) }
    }

    private func gitBlocking(_ arguments: [String]) throws -> (Int32, String) {
        var env = environment
        env["SSH_AUTH_SOCK"] = "/nonexistent" // signing must not depend on the shell's agent
        return try GitSigning.run(GitSigning.gitURL!, ["-C", repo.path] + arguments, environment: env)
    }

    private func makeKey() throws -> (SSHSigningKey, String) {
        let path = root.appending(path: "id").path
        _ = try GitSigning.run(URL(fileURLWithPath: "/usr/bin/ssh-keygen"),
                               ["-q", "-t", "ed25519", "-N", "", "-C", "pass@test", "-f", path])
        return (try SSHSigningKey(privateKey: try String(contentsOfFile: path, encoding: .utf8)),
                try String(contentsOfFile: path + ".pub", encoding: .utf8))
    }

    private func agent(_ key: SSHSigningKey, allow: Bool = true) throws -> SSHAgentServer {
        let identity = SSHAgentProtocol.Identity(key: key, name: "Signing key", itemID: "k")
        let server = SSHAgentServer(path: socket) { request, client in
            await SSHAgentProtocol.respond(to: request, client: client, identities: { [identity] }) { _, _, _ in allow }
        }
        try server.start()
        return server
    }

    @Test func signsRealCommitsAndUndoesOnlyItsOwnSettings() async throws {
        let (key, publicKey) = try makeKey()
        let server = try agent(key)
        defer { server.stop() }

        try signing.enable(publicKey: publicKey, signTags: true)
        let status = try signing.status()
        #expect(status.enabled && status.signsTags && status.otherSetup == nil)
        #expect(status.publicKey == publicKey.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(FileManager.default.fileExists(atPath: config.path + ".before-vaultspec"))

        try await git(["init", "-q"])
        let (committed, commitOutput) = try await git(["commit", "-q", "--allow-empty", "-m", "Signed by Pass"])
        #expect(committed == 0, "\(commitOutput)")
        let (verified, verifyOutput) = try await git(["verify-commit", "HEAD"])
        #expect(verified == 0, "\(verifyOutput)")
        #expect(verifyOutput.contains("Good \"git\" signature for test@example.com"))
        let (tagged, tagOutput) = try await git(["tag", "-m", "Release", "v1"])
        #expect(tagged == 0, "\(tagOutput)")
        #expect(try await git(["verify-tag", "v1"]).0 == 0)

        try signing.disable()
        let after = try signing.status()
        #expect(!after.enabled && !after.signsTags && after.publicKey == nil)
        #expect(try signing.get("user.name") == "Test User")
        #expect(try signing.get("gpg.ssh.allowedSignersFile") == nil)
        try await git(["commit", "-q", "--allow-empty", "-m", "Unsigned"])
        #expect(try await git(["log", "-1", "--format=%G?"]).1.trimmingCharacters(in: .whitespacesAndNewlines) == "N")
    }

    @Test func addsToTheUsersOwnAllowedSignersFile() throws {
        let (_, publicKey) = try makeKey()
        let theirs = home.appending(path: ".ssh/allowed_signers")
        try FileManager.default.createDirectory(at: theirs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "someone@example.com ssh-ed25519 AAAAexisting\n".write(to: theirs, atomically: true, encoding: .utf8)
        try signing.set("gpg.ssh.allowedSignersFile", theirs.path)

        try signing.enable(publicKey: publicKey, signTags: false)
        try signing.enable(publicKey: publicKey, signTags: false) // again: no duplicate line
        let text = try String(contentsOf: theirs, encoding: .utf8)
        #expect(text.hasPrefix("someone@example.com ssh-ed25519 AAAAexisting\n"))
        #expect(text.components(separatedBy: publicKey.split(separator: " ")[1]).count == 2)
        #expect(try signing.get("gpg.ssh.allowedSignersFile") == theirs.path)
        #expect(try signing.status().signsTags == false)

        try signing.disable()
        #expect(try signing.get("gpg.ssh.allowedSignersFile") == theirs.path)
    }

    @Test func leavesAnotherSigningSetupAlone() throws {
        try signing.set("commit.gpgsign", "true")
        try signing.set("user.signingkey", "ABCDEF12")
        let status = try signing.status()
        #expect(!status.enabled)
        #expect(status.otherSetup == "Git signs commits with GPG.")
        try signing.disable()
        #expect(try signing.get("commit.gpgsign") == "true")
        #expect(try signing.get("user.signingkey") == "ABCDEF12")
    }

    @Test func takesOverFrom1PasswordAndGivesItBack() throws {
        let (_, publicKey) = try makeKey()
        try signing.set("gpg.format", "ssh")
        try signing.set("user.signingkey", "ssh-ed25519 AAAAonepassword")
        try signing.set("gpg.ssh.program", "/Applications/1Password.app/Contents/MacOS/op-ssh-sign")
        try signing.set("commit.gpgsign", "true")
        #expect(try signing.status().otherSetup == "Git signs commits with 1Password.")

        try signing.enable(publicKey: publicKey, signTags: true)
        try signing.enable(publicKey: publicKey, signTags: false) // switching keys/options keeps the first backup
        let status = try signing.status()
        #expect(status.enabled && status.restoresPrevious && status.otherSetup == nil)

        try signing.disable()
        #expect(try signing.get("gpg.ssh.program") == "/Applications/1Password.app/Contents/MacOS/op-ssh-sign")
        #expect(try signing.get("user.signingkey") == "ssh-ed25519 AAAAonepassword")
        #expect(try signing.get("commit.gpgsign") == "true")
        #expect(try signing.get("gpg.format") == "ssh")
        #expect(try signing.get("tag.gpgsign") == nil)
        #expect(try !signing.status().restoresPrevious)
    }

    @Test func testSignatureNeedsApproval() async throws {
        let (key, publicKey) = try makeKey()
        let allowed = try agent(key)
        try await signing.test(publicKey: publicKey)
        allowed.stop()

        let denied = try agent(key, allow: false)
        defer { denied.stop() }
        await #expect(throws: GitSigning.Failure.signing("The signature wasn't approved.")) {
            try await signing.test(publicKey: publicKey)
        }
    }

    @Test func refusesSomethingThatIsntAKey() {
        #expect(throws: GitSigning.Failure.self) { try signing.enable(publicKey: "hello", signTags: false) }
    }
}
#endif
