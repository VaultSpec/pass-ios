#if os(macOS)
import Foundation
import Testing
@testable import PassCore

/// The agent's checks against a real sshd and ssh, and the rules on approvals.
@Suite(.serialized)
struct SSHAgentPolicyTests {
    private func tool(_ path: String, _ args: [String], env: [String: String] = [:]) throws -> (Int32, String) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, text)
    }

    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/tmp/vsp-host-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    @Test(arguments: [["ed25519"], ["rsa", "-b", "2048"], ["ecdsa", "-b", "256"], ["ecdsa", "-b", "384"], ["ecdsa", "-b", "521"]])
    func aRealServerIsNamedOnlyForItsOwnSession(_ type: [String]) throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, args) in [("host", type), ("user", ["ed25519"])] {
            _ = try tool("/usr/bin/ssh-keygen", ["-q", "-N", "", "-f", dir.appending(path: name).path, "-t"] + args)
        }
        try FileManager.default.copyItem(at: dir.appending(path: "user.pub"), to: dir.appending(path: "authorized"))
        let port = Int.random(in: 40000...60000)
        try """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(dir.path)/host
        AuthorizedKeysFile \(dir.path)/authorized
        PidFile none
        StrictModes no
        UsePAM no
        PasswordAuthentication no
        """.write(to: dir.appending(path: "sshd_config"), atomically: true, encoding: .utf8)
        let sshd = Process()
        sshd.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        sshd.arguments = ["-D", "-f", dir.appending(path: "sshd_config").path]
        sshd.standardError = FileHandle.nullDevice
        try sshd.run()
        defer { sshd.terminate() }
        usleep(400_000)

        let key = try SSHSigningKey(privateKey: String(contentsOf: dir.appending(path: "user"), encoding: .utf8))
        let seen = Seen()
        let socket = dir.appending(path: "a.sock").path
        let server = SSHAgentServer(path: socket) { request, client in
            await SSHAgentProtocol.respond(to: request, client: client, identities: { [.init(key: key, name: "k", itemID: "k")] }) { _, purpose, client in
                seen.add(client.signingFor, purpose, client.isForwarded)
                return true
            }
        }
        try server.start()
        defer { server.stop() }
        for forward in [false, true] {
            let (_, text) = try tool("/usr/bin/ssh", ["-F", "none", "-p", "\(port)", "-o", "StrictHostKeyChecking=no", "-o", "BatchMode=yes",
                                                     "-o", "UserKnownHostsFile=\(dir.path)/known", "-o", "IdentityFile=none",
                                                     forward ? "-A" : "-a", "127.0.0.1", "true"], env: ["SSH_AUTH_SOCK": socket])
            let last = try #require(seen.all.last, "ssh never asked: \(text)")
            let parts = try String(contentsOf: dir.appending(path: "host.pub"), encoding: .utf8).split(separator: " ")
            let host = try #require(Data(base64Encoded: String(parts[1])))
            #expect(last.0 == host, "the host that signed the session is the one named")
            #expect(last.1 == .login(user: NSUserName()))
            let known = try String(contentsOf: dir.appending(path: "known"), encoding: .utf8)
            #expect(SSHHostKey.name(of: host, knownHosts: known) == "[127.0.0.1]:\(port)")
        }
    }

    private func signed(_ type: [String] = ["ed25519"]) throws -> (SSHSigningKey, Data, Data) {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try tool("/usr/bin/ssh-keygen", ["-q", "-N", "", "-f", dir.appending(path: "k").path, "-t"] + type)
        let key = try SSHSigningKey(privateKey: String(contentsOf: dir.appending(path: "k"), encoding: .utf8))
        let session = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        return (key, session, try key.sign(session, flags: type[0] == "rsa" ? 4 : 0))
    }

    @Test(arguments: [["ed25519"], ["rsa", "-b", "2048"], ["ecdsa", "-b", "256"], ["ecdsa", "-b", "384"], ["ecdsa", "-b", "521"]])
    func aHostKeyNeedsItsOwnSignature(_ type: [String]) throws {
        let (key, session, signature) = try signed(type)
        #expect(SSHHostKey.verify(hostKey: key.publicBlob, sessionID: session, signature: signature))
        #expect(!SSHHostKey.verify(hostKey: key.publicBlob, sessionID: session + [1], signature: signature))
        let (other, _, _) = try signed(type)
        #expect(!SSHHostKey.verify(hostKey: other.publicBlob, sessionID: session, signature: signature))
        var broken = signature
        broken[broken.count - 1] ^= 1
        #expect(!SSHHostKey.verify(hostKey: key.publicBlob, sessionID: session, signature: broken))
        #expect(!SSHHostKey.verify(hostKey: key.publicBlob, sessionID: session, signature: Data()))
    }

    /// What a client says about a host counts only with proof, and only for that session's login.
    @Test func anUnprovenOrOtherSessionHostIsNotNamed() async throws {
        let (key, session, signature) = try signed()
        func bind(_ sig: Data, forwarded: UInt8 = 0) -> Data {
            Data([27]) + SSHKeys.string("session-bind@openssh.com") + SSHKeys.string(key.publicBlob) + SSHKeys.string(session)
                + SSHKeys.string(sig) + Data([forwarded])
        }
        func login(_ id: Data) -> Data {
            let data = SSHKeys.string(id) + Data([50]) + SSHKeys.string("git") + SSHKeys.string("ssh-connection")
            return Data([13]) + SSHKeys.string(key.publicBlob) + SSHKeys.string(data) + SSHKeys.uint32(0)
        }
        func named(_ messages: [Data]) async -> (Data?, Bool) {
            let client = SSHAgentClient(pid: 0, name: "x"), seen = Seen()
            for message in messages {
                _ = await SSHAgentProtocol.respond(to: message, client: client, identities: { [.init(key: key, name: "k", itemID: "k")] }) { _, p, c in
                    seen.add(c.signingFor, p, c.isForwarded); return true
                }
            }
            return (seen.all.last?.0, seen.all.last?.2 ?? false)
        }
        #expect(await named([bind(signature), login(session)]).0 == key.publicBlob)
        #expect(await named([bind(Data("no".utf8)), login(session)]).0 == nil)
        #expect(await named([bind(signature), login(Data("other".utf8))]).0 == nil)
        #expect(await named([login(session)]).0 == nil)
        // An earlier login's host doesn't carry over to what's asked for next.
        #expect(await named([bind(signature), login(session), login(Data("other".utf8))]).0 == nil)
        // Forwarding can't be taken back.
        #expect(await named([bind(signature, forwarded: 1), bind(signature), login(session)]).1)
    }

    @Test func knownHostsNamesAreReadSafely() throws {
        let (key, _, _) = try signed()
        let b64 = key.publicBlob.base64EncodedString()
        func name(_ line: String) -> String { SSHHostKey.name(of: key.publicBlob, knownHosts: line) }
        #expect(name("github.com,140.82.112.3 ssh-ed25519 \(b64)") == "github.com")
        #expect(name("*.example.com,real.example.com ssh-ed25519 \(b64)") == "real.example.com")
        for line in ["|1|abc=|def= ssh-ed25519 \(b64)", "@revoked github.com ssh-ed25519 \(b64)", "#github.com ssh-ed25519 \(b64)",
                     "git”hub.com ssh-ed25519 \(b64)", "github.com ssh-ed25519 AAAA", ""] {
            #expect(name(line).hasPrefix("an unnamed host (SHA256:"), "\(line)")
        }
    }

    @Test func approvalsLastAsLongAsChosen() {
        let app = SSHApprovals.App(name: "Terminal", pid: 5, started: 100)
        var a = SSHApprovals()
        let now = Date()
        // Each check records the approval for as long as the prompt said, then asks.
        func covers(_ rule: SSHApproval, key: String = "k", forwarded: Bool = false, after: Double = 0, running: Bool = true) -> Bool {
            a.record("k", app, lasting: rule, now: now)
            return a.covers(key, app, forwarded: forwarded, now: now.addingTimeInterval(after)) { _ in running }
        }
        #expect(covers(.untilLocked) && covers(.untilAppQuits) && covers(.minutes(5), after: 299))
        #expect(!covers(.minutes(5), after: 300) && !covers(.minutes(5), after: -1) && !covers(.everyTime))
        #expect(!covers(.untilLocked, key: "other") && !covers(.untilLocked, forwarded: true) && !covers(.untilAppQuits, running: false))
        // The same name, or a reused PID, is another program.
        a.record("k", app, lasting: .untilLocked, now: now)
        let otherPID = SSHApprovals.App(name: "Terminal", pid: 6, started: 100)
        let reusedPID = SSHApprovals.App(name: "Terminal", pid: 5, started: 101)
        #expect(otherPID != app && reusedPID != app)
        #expect(!a.covers("k", otherPID, forwarded: false, now: now) { _ in true })
        #expect(!a.covers("k", reusedPID, forwarded: false, now: now) { _ in true })
        a.record("k", app, lasting: .untilLocked, now: now)
        a.endAll()
        #expect(!a.covers("k", app, forwarded: false, now: now) { _ in true })
        // "Every time" from the prompt replaces a longer approval.
        a.record("k", app, lasting: .minutes(30), now: now)
        a.record("k", app, lasting: .everyTime, now: now)
        #expect(!a.covers("k", app, forwarded: false, now: now) { _ in true })
        #expect(SSHAgentServer.isRunning(.init(name: "", pid: getpid(), started: SSHAgentServer.started(getpid()))))
        #expect(!SSHAgentServer.isRunning(.init(name: "", pid: getpid(), started: 1)) && !SSHAgentServer.isRunning(.init(name: "", pid: 0, started: 0)))
        // An app that has ended, whose start was never known.
        #expect(!SSHAgentServer.isRunning(.init(name: "", pid: 99_999_999, started: 0)))
    }

    @Test func settingsDecideWhichKeysAreOffered() throws {
        var s = SSHAgentSettings()
        #expect(s.offers(item: "a", vault: "v"))
        s.hiddenVaults = ["v"]
        #expect(!s.offers(item: "a", vault: "v") && s.offers(item: "a", vault: "w"))
        s.keys["a"] = .init(off: true, approval: .minutes(5))
        #expect(!s.offers(item: "a", vault: "w") && s.approval(for: "a") == .minutes(5) && s.approval(for: "b") == .untilLocked)
        #expect(try JSONDecoder().decode(SSHAgentSettings.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func aCodingAgentIsNotTheTerminalItRunsIn() {
        func p(_ pid: pid_t, _ name: String, _ path: String? = nil) -> ControlPeer.Ancestor { .init(pid: pid, name: name, path: path) }
        let terminal = [p(30, "zsh", "/bin/zsh"), p(20, "login", "/usr/bin/login"), p(10, "Terminal", "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")]
        let claude = p(40, "2.1.0", "/Users/me/.local/share/claude/versions/2.1.0")
        #expect(SSHAgentServer.app(in: [p(50, "ssh")] + terminal).pid == 10)
        let agent = SSHAgentServer.app(in: [p(50, "ssh"), p(45, "zsh"), claude] + terminal)
        #expect(agent.pid == 40 && agent.name == "claude")
        #expect(SSHAgentServer.app(in: []).started == 0)
        // A bare program is named with the app responsible for it; one inside an app keeps its name.
        let code = "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)"
        #expect(SSHAgentServer.app(in: [p(50, "ssh"), p(45, "node", "/opt/homebrew/bin/node")], responsible: { _ in code }).name
                == "node (Visual Studio Code)")
        #expect(SSHAgentServer.app(in: [p(50, "ssh"), p(45, "node", "/opt/homebrew/bin/node")]).name == "node")
        #expect(SSHAgentServer.app(in: [p(50, "ssh")] + terminal, responsible: { _ in code }).name == "Terminal")

        // vsp's approvals: yours at the prompt, but not an agent's, nor a program cut off from the shell.
        #expect(ControlPeer.mayReuseApproval(ancestors: terminal, pid: 60, session: 30))
        #expect(!ControlPeer.mayReuseApproval(ancestors: [p(45, "zsh"), claude] + terminal, pid: 60, session: 30))
        #expect(!ControlPeer.mayReuseApproval(ancestors: [p(45, "node", "/x/node")] + terminal, pid: 60, session: 30, agentPIDs: [45]))
        #expect(!ControlPeer.mayReuseApproval(ancestors: [], pid: 60, session: 30))
        #expect(ControlPeer.mayReuseApproval(ancestors: [], pid: 60, session: 60))
        for name in ["codex", "gemini", "Aider", "opencode", "goose"] { #expect(ControlPeer.agent(in: [p(1, name)]) != nil) }
        // A folder that happens to be called claude isn't Claude Code.
        #expect(ControlPeer.agent(in: [p(1, "node", "/Users/me/claude/bin/node"), p(2, "Code", nil)]) == nil)
        #expect(ControlPeer.agent(in: [p(1, "claude.exe", "/opt/claude")]) == "claude")
        // Claude Code inside the Claude desktop app: a per-version app bundle whose program is "claude".
        let desktop = p(5105, "claude", "/Users/me/Library/Application Support/Claude/claude-code/2.1.335/b86f1352acdc/claude.app/Contents/MacOS/claude")
        let chain = [p(6005, "zsh", "/bin/zsh"), desktop, p(4725, "Claude", "/Applications/Claude.app/Contents/MacOS/Claude")]
        #expect(ControlPeer.agent(in: chain) == "claude")
        #expect(!ControlPeer.mayReuseApproval(ancestors: chain, pid: 7000, session: 6005))

        // An editor's extensions run under its extension host; its terminal doesn't.
        let codeApp = "/Applications/Visual Studio Code.app/Contents/Frameworks"
        let plugin = p(300, "Code Helper (Plu", "\(codeApp)/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)")
        let pty = p(310, "Code Helper", "\(codeApp)/Code Helper.app/Contents/MacOS/Code Helper")
        let electron = p(100, "Electron", "/Applications/Visual Studio Code.app/Contents/MacOS/Electron")
        #expect(ControlPeer.agent(in: [p(400, "node", "/opt/homebrew/bin/node"), plugin, electron]) == "Visual Studio Code extension")
        #expect(ControlPeer.agent(in: [p(410, "zsh", "/bin/zsh"), pty, electron]) == nil)
        let cursor = p(500, "Cursor Helper (", "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)")
        #expect(ControlPeer.agent(in: [cursor]) == "Cursor extension")
        #expect(!ControlPeer.mayReuseApproval(ancestors: [p(400, "node", nil), plugin, electron], pid: 401, session: 400))
        #expect(SSHAgentServer.app(in: [p(50, "ssh"), p(400, "node", "/opt/homebrew/bin/node"), plugin, electron]).name == "Visual Studio Code extension")

        // Names added in Settings count too, in any case.
        #expect(ControlPeer.agent(in: [p(600, "myagent", "/usr/local/bin/myagent")]) == nil)
        ControlPeer.extraAgentNames = ["MyAgent", ""]
        defer { ControlPeer.extraAgentNames = [] }
        #expect(ControlPeer.agent(in: [p(600, "myagent", "/usr/local/bin/myagent")]) == "myagent")
    }

    /// Whatever is sent, the agent answers and never signs.
    @Test func survivesBrokenRequests() async throws {
        let (key, session, signature) = try signed()
        let blob = SSHKeys.string(key.publicBlob), id = SSHKeys.string(session)
        var sign = Data([13]); sign += blob; sign += id; sign += SSHKeys.uint32(0)
        var bind = Data([27]); bind += SSHKeys.string("session-bind@openssh.com"); bind += blob; bind += id
        bind += SSHKeys.string(signature); bind += Data([0])
        let good: [Data] = [Data([11]), sign, bind]
        var random = SystemRandomNumberGenerator()
        // CI runs more rounds (VSP_FUZZ_ROUNDS); 4000 keeps local runs quick.
        let rounds = Int(ProcessInfo.processInfo.environment["VSP_FUZZ_ROUNDS"] ?? "") ?? 4000
        for round in 0..<rounds {
            var request = good[round % good.count]
            switch round % 3 {
            case 0: request = request.prefix(Int.random(in: 0...request.count, using: &random))
            case 1: for _ in 0..<3 { request[Int.random(in: 0..<request.count, using: &random)] = UInt8.random(in: 0...255, using: &random) }
            default:
                request = Data()
                for _ in 0..<Int.random(in: 0...200) { request.append(UInt8.random(in: 0...255)) }
            }
            let reply = await SSHAgentProtocol.respond(to: request, client: SSHAgentClient(pid: 0, name: "fuzz"),
                                                       identities: { [.init(key: key, name: "k", itemID: "k")] }, approve: { _, _, _ in false })
            #expect(!reply.isEmpty && reply.first != 14)
            _ = SSHHostKey.verify(hostKey: request, sessionID: session, signature: request)
        }
    }

    @Test func savedPublicKeysAreOneSafeLine() throws {
        let (key, _, _) = try signed()
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try SSHPublicKeyFile.save(title: "../../Work: GitHub\n", publicKey: key.publicKeyLine + "\nssh-rsa AAAA evil", in: dir)
        #expect(url.deletingLastPathComponent().path == dir.path && url.lastPathComponent.hasPrefix("work-github-"))
        #expect(try String(contentsOf: url, encoding: .utf8) == key.publicKeyLine + "\n")
        #expect(SSHPublicKeyFile.name(title: "", publicKey: key.publicKeyLine).hasPrefix("key-"))
        #expect(SSHPublicKeyFile.snippet(host: "github.com", file: "a.pub", socket: "~/s")?.contains("IdentitiesOnly yes") == true)
        for host in ["", "a b", "a\nProxyCommand evil", "a\"b"] { #expect(SSHPublicKeyFile.snippet(host: host, file: "a", socket: "s") == nil) }
    }
}

private nonisolated final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(Data?, SSHSignPurpose, Bool)] = []
    func add(_ host: Data?, _ purpose: SSHSignPurpose, _ forwarded: Bool) { lock.withLock { entries.append((host, purpose, forwarded)) } }
    var all: [(Data?, SSHSignPurpose, Bool)] { lock.withLock { entries } }
}
#endif
