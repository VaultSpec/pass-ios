#if os(macOS)
import Foundation
import Testing
@testable import PassCore

/// The agent against real OpenSSH: keys made by ssh-keygen, listed by ssh-add, and signatures from
/// `ssh-keygen -Y sign` (through the agent) checked by `ssh-keygen -Y check-novalidate`.
@Suite(.serialized)
// Off the main actor: these wait for ssh, ssh-keygen and git, which talk to an agent served from this
// process. Blocking the main actor while they do could starve the agent and hang the run.
nonisolated struct SSHAgentTests {
    private let dir: URL = {
        let url = URL(fileURLWithPath: "/tmp").appending(path: "vsp-agent-\(UUID().uuidString.prefix(8))")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    @discardableResult
    private func run(_ arguments: [String], socket: String? = nil, input: Data? = nil) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        if let socket { env["SSH_AUTH_SOCK"] = socket } else { env.removeValue(forKey: "SSH_AUTH_SOCK") }
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        if let input {
            let pipe = Pipe()
            process.standardInput = pipe
            try process.run()
            pipe.fileHandleForWriting.write(input)
            try pipe.fileHandleForWriting.close()
        } else {
            try process.run()
        }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, text)
    }

    /// `run`, for programs that talk to the agent in this process: waited on from a thread of our own, so the
    /// agent always has a Swift concurrency thread to answer on.
    private func agentRun(_ arguments: [String], socket: String, input: Data? = nil) async throws -> (Int32, String) {
        try await Blocking.run { [self] in try self.run(arguments, socket: socket, input: input) }
    }

    private func makeKey(_ name: String, _ args: [String]) throws -> (privateKey: String, publicKey: String) {
        let path = dir.appending(path: name).path
        try run(["ssh-keygen", "-q", "-N", "", "-C", "\(name)@test", "-f", path] + args)
        return (try String(contentsOfFile: path, encoding: .utf8), try String(contentsOfFile: path + ".pub", encoding: .utf8))
    }

    private func privateFile(_ name: String, _ text: String) throws -> String {
        let path = dir.appending(path: name).path
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        return path
    }

    @Test func readsEveryKindOfKeyLikeSshKeygen() throws {
        for (name, args) in [("ed", ["-t", "ed25519"]), ("rsa", ["-t", "rsa", "-b", "2048"]),
                             ("p256", ["-t", "ecdsa", "-b", "256"]), ("p384", ["-t", "ecdsa", "-b", "384"]),
                             ("p521", ["-t", "ecdsa", "-b", "521"])] {
            let (privateKey, publicKey) = try makeKey(name, args)
            let key = try SSHSigningKey(privateKey: privateKey)
            #expect(key.publicBlob == SSHKeys.publicBlob(publicKey), "\(name)")
            #expect(key.comment == "\(name)@test")
        }
    }

    @Test func refusesPassphraseKeys() throws {
        let path = dir.appending(path: "locked").path
        try run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "secret", "-f", path])
        #expect(throws: SSHSigningKey.LoadError.encrypted) {
            try SSHSigningKey(privateKey: try String(contentsOfFile: path, encoding: .utf8))
        }
    }

    @Test func crtExponentsMatchOpenSSL() {
        // d mod (p-1) for small numbers: 2753 mod 60 = 53
        #expect(BigBytes.mod(Data([0x0A, 0xC1]), Data([60])) == Data([53]))
        #expect(BigBytes.minusOne(Data([0x01, 0x00])) == Data([0x00, 0xFF]))
    }

    @Test func sshAddAndSshKeygenWorkThroughTheAgent() async throws {
        var identities: [SSHAgentProtocol.Identity] = []
        var publics: [String: String] = [:]
        for (name, args) in [("ed", ["-t", "ed25519"]), ("rsa", ["-t", "rsa", "-b", "2048"]),
                             ("p256", ["-t", "ecdsa", "-b", "256"]), ("p384", ["-t", "ecdsa", "-b", "384"]),
                             ("p521", ["-t", "ecdsa", "-b", "521"])] {
            let (privateKey, publicKey) = try makeKey(name, args)
            identities.append(.init(key: try SSHSigningKey(privateKey: privateKey), name: "Key \(name)", itemID: name))
            publics[name] = publicKey
        }
        // PKCS#1 PEM, as older tools write RSA keys
        let pem = dir.appending(path: "pem").path
        try run(["ssh-keygen", "-q", "-t", "rsa", "-b", "2048", "-m", "PEM", "-N", "", "-f", pem])
        identities.append(.init(key: try SSHSigningKey(privateKey: try String(contentsOfFile: pem, encoding: .utf8)),
                                name: "Key pem", itemID: "pem"))
        publics["pem"] = try String(contentsOfFile: pem + ".pub", encoding: .utf8)

        // Every kind of key the app generates: ssh-keygen reads the file and finds the same public key
        for algorithm in SSHKeys.Algorithm.allCases {
            let name = "gen-" + algorithm.id.lowercased().replacingOccurrences(of: " ", with: "-")
            let pair = try SSHKeys.generate(algorithm, comment: name)
            let path = try privateFile(name, pair.privateKey)
            let (read, derived) = try run(["ssh-keygen", "-y", "-f", path])
            #expect(read == 0, "\(name): \(derived)")
            #expect(SSHKeys.publicBlob(derived) == SSHKeys.publicBlob(pair.publicKey), "\(name)")
            #expect(SSHKeys.keyType(pair.publicKey) == algorithm.keyType)
            identities.append(.init(key: try SSHSigningKey(privateKey: pair.privateKey), name: "Key \(name)", itemID: name))
            publics[name] = pair.publicKey
        }

        // ECDSA keys as OpenSSL writes them: SEC1 (BEGIN EC PRIVATE KEY) and PKCS#8 (BEGIN PRIVATE KEY)
        for (name, args) in [("sec1-p384", ["ecparam", "-name", "secp384r1", "-genkey", "-noout"]),
                             ("pkcs8-p256", ["genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256", "-pkeyopt", "ec_param_enc:named_curve"]),
                             ("pkcs8-p521", ["genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-521", "-pkeyopt", "ec_param_enc:named_curve"])] {
            let path = dir.appending(path: name).path
            try run(["openssl"] + args + ["-out", path])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            let text = try String(contentsOfFile: path, encoding: .utf8)
            let (read, derived) = try run(["ssh-keygen", "-y", "-f", path])
            #expect(read == 0, "\(name): \(derived)")
            let parsed = try SSHKeys.parse(text)
            #expect(parsed.publicKey.flatMap(SSHKeys.publicBlob) == SSHKeys.publicBlob(derived), "\(name)")
            identities.append(.init(key: try SSHSigningKey(privateKey: text), name: "Key \(name)", itemID: name))
            publics[name] = derived.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let offered = identities
        let approvals = Approvals()
        let socket = dir.appending(path: "agent.sock").path
        let server = SSHAgentServer(path: socket) { request, client in
            await SSHAgentProtocol.respond(to: request, client: client, identities: { offered }) { identity, purpose, client in
                approvals.record(identity.name, purpose, client.name)
                return true
            }
        }
        try server.start()
        defer { server.stop() }

        let (listed, list) = try await agentRun(["ssh-add", "-L"], socket: socket)
        #expect(listed == 0)
        for (name, line) in publics {
            let blob = line.split(separator: " ")[1]
            #expect(list.contains(blob), "\(name) not listed")
        }

        let message = Data("tree 1234\nauthor test\n\nA commit\n".utf8)
        let messagePath = dir.appending(path: "message").path
        try message.write(to: URL(fileURLWithPath: messagePath))
        for (name, line) in publics {
            let pub = dir.appending(path: "\(name)-only.pub").path
            try line.write(toFile: pub, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: messagePath + ".sig")
            let (signed, output) = try await agentRun(["ssh-keygen", "-Y", "sign", "-f", pub, "-n", "git", messagePath], socket: socket)
            #expect(signed == 0, "\(name): \(output)")
            let (checked, result) = try run(["ssh-keygen", "-Y", "check-novalidate", "-n", "git", "-f", pub,
                                             "-s", messagePath + ".sig"], input: message)
            #expect(checked == 0, "\(name): \(result)")
        }
        #expect(approvals.purposes.allSatisfy { $0 == .signature(namespace: "git") })
        #expect(approvals.clients.allSatisfy { $0.hasSuffix("ssh-keygen") })
    }

    @Test func readsLoginRequests() {
        // string session_id, byte 50, string user, string service, string "publickey", …
        let data = SSHKeys.string(Data([1, 2, 3])) + Data([50]) + SSHKeys.string("git") + SSHKeys.string("ssh-connection")
            + SSHKeys.string("publickey")
        #expect(SSHSignPurpose(data) == .login(user: "git"))
        #expect(SSHSignPurpose(Data("SSHSIG".utf8) + SSHKeys.string("git")) == .signature(namespace: "git"))
    }
}

nonisolated final class Approvals: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(String, SSHSignPurpose, String)] = []
    func record(_ name: String, _ purpose: SSHSignPurpose, _ client: String) { lock.withLock { entries.append((name, purpose, client)) } }
    var purposes: [SSHSignPurpose] { lock.withLock { entries.map(\.1) } }
    var clients: [String] { lock.withLock { entries.map(\.2) } }
}
#endif
