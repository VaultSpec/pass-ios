#if os(macOS)
import Foundation
import Testing
@testable import PassCore

/// The agent end to end with real OpenSSH and git: `ssh` signing in to a throwaway `sshd` on localhost, a denied
/// request failing cleanly, and a commit signed through the agent that `git verify-commit` accepts.
/// Nothing here reads or writes your own ~/.ssh or git config: every file is in a temporary folder.
@Suite(.serialized)
// Off the main actor: these wait for ssh, ssh-keygen and git, which talk to an agent served from this
// process. Blocking the main actor while they do could starve the agent and hang the run.
nonisolated struct SSHRoundTripTests {
    private let dir: URL = {
        // Short: sshd and ssh limit the length of socket and control paths.
        let url = URL(fileURLWithPath: "/tmp").appending(path: "vsp-rt-\(UUID().uuidString.prefix(6))")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    @discardableResult
    private func run(_ arguments: [String], env extra: [String: String] = [:], cwd: URL? = nil) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "SSH_AUTH_SOCK")
        // No user or system git configuration: only what each test sets.
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env.merge(extra) { $1 }
        process.environment = env
        if let cwd { process.currentDirectoryURL = cwd }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, text)
    }

    /// `run`, for programs that talk to the agent in this process: waited on from a thread of our own, so the
    /// agent always has a Swift concurrency thread to answer on.
    private func agentRun(_ arguments: [String], env extra: [String: String] = [:], cwd: URL? = nil) async throws -> (Int32, String) {
        try await Blocking.run { [self] in try self.run(arguments, env: extra, cwd: cwd) }
    }

    private func path(_ name: String) -> String { dir.appending(path: name).path }

    private func makeKey(_ name: String) throws -> (key: SSHSigningKey, publicKey: String) {
        try run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "\(name)@test", "-f", path(name)])
        return (try SSHSigningKey(privateKey: try String(contentsOfFile: path(name), encoding: .utf8)),
                try String(contentsOfFile: path(name) + ".pub", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// An agent offering `key`, answering every request with `allow`, recording what was asked.
    private func agent(_ key: SSHSigningKey, allow: Bool) throws -> (SSHAgentServer, Approvals, String) {
        let approvals = Approvals()
        let socket = path("a.sock")
        let server = SSHAgentServer(path: socket) { request, client in
            await SSHAgentProtocol.respond(to: request, client: client,
                                           identities: { [.init(key: key, name: "Test key", itemID: "k")] }) { identity, purpose, client in
                approvals.record(identity.name, purpose, client.name)
                return allow
            }
        }
        try server.start()
        return (server, approvals, socket)
    }

    private static func freePort() -> Int { Int.random(in: 20_000...40_000) }

    /// A throwaway sshd on 127.0.0.1 that lets `publicKey` in as the current user. Nil where sshd can't run.
    private func sshd(allowing publicKey: String) throws -> (Process, Int)? {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd") else { return nil }
        try run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", path("host")])
        try (publicKey + "\n").write(toFile: path("authorized_keys"), atomically: true, encoding: .utf8)
        for attempt in 0..<5 {
            let port = Self.freePort()
            let config = """
            Port \(port)
            ListenAddress 127.0.0.1
            HostKey \(path("host"))
            PidFile \(path("sshd.pid"))
            AuthorizedKeysFile \(path("authorized_keys"))
            StrictModes no
            UsePAM no
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            PubkeyAuthentication yes
            LogLevel ERROR
            """
            try config.write(toFile: path("sshd_config"), atomically: true, encoding: .utf8)
            let server = Process()
            server.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
            server.arguments = ["-D", "-e", "-f", path("sshd_config")]
            let log = Pipe()
            server.standardError = log
            server.standardOutput = log
            try server.run()
            // Wait until it accepts connections.
            for _ in 0..<50 {
                let (open, _) = try run(["nc", "-z", "127.0.0.1", "\(port)"])
                if open == 0 { return (server, port) }
                if !server.isRunning { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            server.terminate()
            if attempt == 4 { Issue.record("sshd didn't start: \(String(decoding: log.fileHandleForReading.availableData, as: UTF8.self))") }
        }
        return nil
    }

    /// CI sets VSP_REQUIRE_SSHD, so a missing sshd fails there instead of quietly skipping.
    private func requireSSHD() {
        if ProcessInfo.processInfo.environment["VSP_REQUIRE_SSHD"] != nil { Issue.record("sshd isn't available") }
    }

    private func ssh(_ port: Int, publicKeyFile: String, socket: String) async throws -> (Int32, String) {
        try await agentRun(["ssh", "-F", "/dev/null", "-p", "\(port)",
                      "-o", "IdentityAgent=\(socket)", "-o", "IdentityFile=\(publicKeyFile)", "-o", "IdentitiesOnly=yes",
                      "-o", "UserKnownHostsFile=\(path("known_hosts"))", "-o", "StrictHostKeyChecking=accept-new",
                      "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
                      "\(NSUserName())@127.0.0.1", "echo signed-in"])
    }

    @Test func sshSignsInToARealServerThroughTheAgent() async throws {
        let (key, publicKey) = try makeKey("user")
        guard let (server, port) = try sshd(allowing: publicKey) else { requireSSHD(); return }
        defer { server.terminate() }
        let (agent, approvals, socket) = try agent(key, allow: true)
        defer { agent.stop() }

        let (status, output) = try await ssh(port, publicKeyFile: path("user.pub"), socket: socket)
        #expect(status == 0, "\(output)")
        #expect(output.contains("signed-in"))
        #expect(approvals.purposes == [.login(user: NSUserName())])
        #expect(approvals.clients.allSatisfy { $0.hasSuffix("ssh") })
    }

    @Test func aDeniedRequestFailsCleanly() async throws {
        let (key, publicKey) = try makeKey("user")
        guard let (server, port) = try sshd(allowing: publicKey) else { requireSSHD(); return }
        defer { server.terminate() }
        let (agent, approvals, socket) = try agent(key, allow: false)
        defer { agent.stop() }

        let started = Date.now
        let (status, output) = try await ssh(port, publicKeyFile: path("user.pub"), socket: socket)
        #expect(status != 0)
        #expect(!output.contains("signed-in"))
        #expect(output.contains("Permission denied"), "\(output)")
        #expect(approvals.purposes.count == 1)
        #expect(Date.now.timeIntervalSince(started) < 15, "a denial must not hang")
    }

    @Test func gitSignsAndVerifiesACommitThroughTheAgent() async throws {
        let (key, publicKey) = try makeKey("signer")
        let (agent, approvals, socket) = try agent(key, allow: true)
        defer { agent.stop() }

        let repo = dir.appending(path: "repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try "test@example.com namespaces=\"git\" \(publicKey)\n".write(toFile: path("allowed_signers"), atomically: true, encoding: .utf8)
        let env = ["SSH_AUTH_SOCK": socket]
        for args in [["init", "-q"], ["config", "user.name", "Test"], ["config", "user.email", "test@example.com"],
                     ["config", "gpg.format", "ssh"], ["config", "user.signingkey", path("signer.pub")],
                     ["config", "gpg.ssh.allowedSignersFile", path("allowed_signers")]] {
            let (status, output) = try run(["git"] + args, env: env, cwd: repo)
            #expect(status == 0, "\(args): \(output)")
        }
        let (committed, commitOutput) = try await agentRun(["git", "commit", "-q", "-S", "--allow-empty", "-m", "Signed through the agent"],
                                                           env: env, cwd: repo)
        #expect(committed == 0, "\(commitOutput)")
        let (verified, verifyOutput) = try await agentRun(["git", "verify-commit", "HEAD"], env: env, cwd: repo)
        #expect(verified == 0, "\(verifyOutput)")
        #expect(verifyOutput.contains("Good \"git\" signature for test@example.com"))
        #expect(approvals.purposes == [.signature(namespace: "git")])
    }
}
#endif
