#if os(macOS) // the vsp CLI, the importer's zip files and browser links are Mac-only
import Foundation
import Testing
@testable import PassCore
@testable import VSPCLI

// MARK: - Helpers

final class Captured: @unchecked Sendable {
    private let lock = NSLock()
    private var _out = "", _err = ""
    var out: String { lock.withLock { _out } }
    var err: String { lock.withLock { _err } }
    func addOut(_ s: String) { lock.withLock { _out += s } }
    func addErr(_ s: String) { lock.withLock { _err += s } }
}

/// Answers from a fixed set of vaults and items, like the app would; records every call.
final class FakeBackend: VSPBackend, @unchecked Sendable {
    private let lock = NSLock()
    var data: ControlData
    var calls: [(Control.Method, Control.Params)] = []
    var failure: Control.Failure?

    init(data: ControlData) { self.data = data }

    func call(_ method: Control.Method, _ params: Control.Params) async throws -> Control.Result {
        try lock.withLock {
            calls.append((method, params))
            if let failure { throw VSPError.from(failure) }
            do {
                switch method {
                case .status: return Control.Result(status: .init(signedIn: true, unlocked: true, email: "me@example.com", sessionExpires: nil))
                case .signin, .signout: return Control.Result(status: .init(signedIn: true, unlocked: true, email: nil, sessionExpires: nil))
                case .vaults: return Control.Result(vaults: data.vaultRows)
                case .items: return Control.Result(items: try data.itemRows(params))
                case .item: return Control.Result(item: try data.detail(params))
                case .resolve: return Control.Result(resolved: data.resolve(params.refs ?? []))
                case .totp: return Control.Result(totp: try data.totp(params, at: Date()))
                case .envSet:
                    let (existing, payload) = try data.envSet(params)
                    var updated = existing
                    updated.payload = payload
                    data = ControlData(vaults: data.vaults, items: data.items.map { $0.id == existing.id ? updated : $0 })
                    return Control.Result(item: try data.detail(Control.Params(item: existing.id)))
                case .envCreate, .itemCreate:
                    let (vaultID, payload) = method == .envCreate ? try data.envCreate(params) : try data.itemCreate(params)
                    let item = Item(id: "new-\(data.items.count)", vaultID: vaultID, version: 1, payload: payload)
                    data = ControlData(vaults: data.vaults, items: data.items + [item])
                    return Control.Result(item: try data.detail(Control.Params(item: item.id)))
                case .itemEdit:
                    let (existing, payload) = try data.itemEdit(params)
                    var updated = existing
                    updated.payload = payload
                    data = ControlData(vaults: data.vaults, items: data.items.map { $0.id == existing.id ? updated : $0 })
                    return Control.Result(item: try data.detail(Control.Params(item: existing.id)))
                case .itemDelete:
                    let item = try data.itemDelete(params)
                    let row = data.rowOf(item)
                    data = ControlData(vaults: data.vaults, items: data.items.filter { $0.id != item.id })
                    return Control.Result(deleted: row)
                case .sshKeys:
                    return Control.Result(sshKeys: data.sshKeys)
                default:
                    throw Control.Failure(.notAllowed, "Only vsp mcp.")
                }
            } catch let failure as Control.Failure {
                throw VSPError.from(failure)
            }
        }
    }
}

func fixture() -> ControlData {
    var login = ItemPayload(type: .login)
    login.title = "Stripe"
    login.setText("username", "ops@example.com")
    login.setText("password", "sk_live_supersecret")
    var env = ItemPayload(type: .environment)
    env.title = "API"
    env.setText("stage", "dev")
    env.variables = [
        EnvVariable(key: "DATABASE_URL", value: "postgres://u:hunter22@db/app", secret: true),
        EnvVariable(key: "PORT", value: "8080", secret: false),
    ]
    return ControlData(
        vaults: [VaultInfo(id: "v1", name: "Work", role: "owner", key: Data()), VaultInfo(id: "v2", name: "Shared", role: "viewer", key: Data())],
        items: [Item(id: "i1", vaultID: "v1", version: 1, payload: login), Item(id: "i2", vaultID: "v1", version: 1, payload: env)]
    )
}

func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "vsp-tests-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func cli(_ backend: VSPBackend, cwd: URL? = nil, input: String = "", env: [String: String] = [:]) -> (VSPCommand, Captured) {
    let captured = Captured()
    let console = Console(out: { captured.addOut($0) }, err: { captured.addErr($0) }, readInput: { Data(input.utf8) },
                          environment: env, cwd: cwd ?? FileManager.default.temporaryDirectory, outIsTerminal: false)
    return (VSPCommand(backend: backend, console: console), captured)
}

// MARK: - Masking

struct MaskerTests {
    @Test func masksValueSplitAcrossReads() {
        let masker = Masker(secrets: ["hunter22"])
        var out = masker.feed(Data("password is hun".utf8))
        out += masker.feed(Data("ter22, ok".utf8))
        out += masker.finish()
        #expect(String(decoding: out, as: UTF8.self) == "password is <concealed by VaultSpec>, ok")
    }

    @Test func masksEncodedForms() {
        let secret = "s3cr3t/value+x"
        let masker = Masker(secrets: [secret])
        let base64 = Data(secret.utf8).base64EncodedString()
        let percent = secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let out = masker.feed(Data("a \(base64) b \(percent) c".utf8)) + masker.finish()
        #expect(String(decoding: out, as: UTF8.self) == "a <concealed by VaultSpec> b <concealed by VaultSpec> c")
    }

    @Test func heldBackPrefixIsReleasedOrMaskedAtEnd() {
        let masker = Masker(secrets: ["hunter22"])
        let out = masker.feed(Data("ends with hunt".utf8)) + masker.finish()
        #expect(String(decoding: out, as: UTF8.self) == "ends with hunt")
    }

    @Test func shortValuesArentMasked() {
        let masker = Masker(secrets: ["ab"])
        #expect(masker.isEmpty)
        #expect(String(decoding: masker.feed(Data("ab cd".utf8)), as: UTF8.self) == "ab cd")
    }
}

// MARK: - Running commands

struct RunnerTests {
    let path = ["PATH": "/usr/bin:/bin"]

    func run(_ script: String, env: [String: String] = [:], mask: [String]? = []) throws -> (Int32, String, String) {
        let out = Captured()
        let status = try Runner.run(["sh", "-c", script], environment: path.merging(env) { $1 },
                                    cwd: FileManager.default.temporaryDirectory, mask: mask,
                                    out: { out.addOut(String(decoding: $0, as: UTF8.self)) },
                                    err: { out.addErr(String(decoding: $0, as: UTF8.self)) })
        return (status, out.out, out.err)
    }

    @Test func passesExitCodeAndEnvironment() throws {
        let (status, out, _) = try run("echo \"$GREETING\"; exit 7", env: ["GREETING": "hello"])
        #expect(status == 7)
        #expect(out == "hello\n")
    }

    @Test func killedChildGives128PlusSignal() throws {
        let (status, _, _) = try run("kill -TERM $$")
        #expect(status == 128 + SIGTERM)
    }

    @Test func masksStdoutAndStderr() throws {
        let (_, out, err) = try run("printf 'v=%s\\n' \"$TOKEN\"; printf '%s' \"$TOKEN\" >&2", env: ["TOKEN": "tok_123456"], mask: ["tok_123456"])
        #expect(out == "v=<concealed by VaultSpec>\n")
        #expect(err == "<concealed by VaultSpec>")
    }

    @Test func missingProgramFails() {
        #expect(throws: VSPError.self) {
            _ = try Runner.run(["no-such-program-vsp"], environment: path, cwd: FileManager.default.temporaryDirectory,
                               mask: nil, out: { _ in }, err: { _ in })
        }
    }
}

// MARK: - Commands

struct CommandTests {
    @Test func readsReference() async {
        let backend = FakeBackend(data: fixture())
        let (vsp, io) = cli(backend)
        #expect(await vsp.main(["read", "vs://work/stripe/password"]) == 0)
        #expect(io.out == "sk_live_supersecret\n")
        #expect(backend.calls.first?.1.command == "vsp read vs://work/stripe/password")
    }

    @Test func readReportsMissingField() async {
        let (vsp, io) = cli(FakeBackend(data: fixture()))
        #expect(await vsp.main(["read", "vs://Work/Stripe/nope"]) == ExitCode.failure)
        #expect(io.err.contains("vs://Work/Stripe/nope"))
        #expect(io.out.isEmpty)
    }

    @Test func notAReferenceIsUsageError() async {
        let (vsp, _) = cli(FakeBackend(data: fixture()))
        #expect(await vsp.main(["read", "Work/Stripe/password"]) == ExitCode.usage)
    }

    @Test func refusalsMapToDenied() async {
        let backend = FakeBackend(data: fixture())
        backend.failure = Control.Failure(.denied, "You declined.")
        let (vsp, io) = cli(backend)
        #expect(await vsp.main(["read", "vs://Work/Stripe/password"]) == ExitCode.denied)
        #expect(io.err == "vsp: You declined.\n")
    }

    @Test func injectsTemplate() async throws {
        let dir = try tempDir()
        let (vsp, io) = cli(FakeBackend(data: fixture()), cwd: dir,
                            input: "db: {{ vs://Work/API/DATABASE_URL }}\nport: {{vs://Work/API/PORT}}\n")
        #expect(await vsp.main(["inject", "-o", "config.yml"]) == 0)
        let url = dir.appending(path: "config.yml")
        #expect(try String(contentsOf: url, encoding: .utf8) == "db: postgres://u:hunter22@db/app\nport: 8080\n")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(io.out.isEmpty)
        // Doesn't replace without --force.
        #expect(await vsp.main(["inject", "-o", "config.yml"]) == ExitCode.failure)
    }

    @Test func listsAndShowsItemsWithoutRevealing() async {
        let (vsp, io) = cli(FakeBackend(data: fixture()))
        #expect(await vsp.main(["item", "list", "--vault", "Work"]) == 0)
        #expect(io.out.contains("Stripe") && io.out.contains("API"))
        #expect(await vsp.main(["item", "get", "Work/Stripe"]) == 0)
        #expect(!io.out.contains("sk_live_supersecret"))
        #expect(await vsp.main(["item", "get", "Work/Stripe", "--field", "password"]) == 0)
        #expect(io.out.hasSuffix("sk_live_supersecret\n"))
    }

    @Test func generates() async {
        let (vsp, io) = cli(FakeBackend(data: fixture()))
        #expect(await vsp.main(["generate", "--kind", "hex", "--length", "16"]) == 0)
        #expect(io.out.count == 33)
        #expect(await vsp.main(["generate", "--kind", "nope"]) == ExitCode.usage)
    }

    @Test func runResolvesEnvFileAndMasks() async throws {
        let dir = try tempDir()
        try "DATABASE_URL=vs://Work/API/DATABASE_URL\nPORT=vs://Work/API/PORT\nPLAIN=hello\n"
            .write(to: dir.appending(path: ".env.vsp"), atomically: true, encoding: .utf8)
        let backend = FakeBackend(data: fixture())
        let (vsp, io) = cli(backend, cwd: dir, env: ["PATH": "/usr/bin:/bin", "TOKEN": "vs://Work/Stripe/password"])
        let code = await vsp.main(["run", "--env-file", ".env.vsp", "--", "sh", "-c",
                                   "echo \"$DATABASE_URL $PORT $PLAIN\"; echo \"$TOKEN\" >&2; exit 3"])
        #expect(code == 3)
        // Secret values are masked; PORT isn't secret, so it shows.
        #expect(io.out == "<concealed by VaultSpec> 8080 hello\n")
        #expect(io.err == "<concealed by VaultSpec>\n")
        #expect(backend.calls.filter { $0.0 == .resolve }.count == 1, "one approval round trip for all references")
    }

    @Test func runNeedsDoubleDash() async {
        let (vsp, _) = cli(FakeBackend(data: fixture()))
        #expect(await vsp.main(["run", "env"]) == ExitCode.usage)
    }
}

// MARK: - Environments

struct EnvCommandTests {
    @Test func importsDotEnvAndWritesReferences() async throws {
        let dir = try tempDir().appending(path: "shop")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "STRIPE_SECRET_KEY=sk_test_abc\nPORT=3000\n".write(to: dir.appending(path: ".env.staging"), atomically: true, encoding: .utf8)
        let backend = FakeBackend(data: fixture())
        let (vsp, io) = cli(backend, cwd: dir)
        #expect(await vsp.main(["env", "import", ".env.staging"]) == 0, "\(io.err)")

        let created = try #require(backend.data.items.last)
        #expect(created.payload.title == "shop staging")
        #expect(created.payload.variables.map(\.key) == ["STRIPE_SECRET_KEY", "PORT"])
        #expect(created.payload.variable("STRIPE_SECRET_KEY")?.secret == true)
        #expect(created.payload.variable("PORT")?.secret == false)

        let refs = try String(contentsOf: dir.appending(path: ".env.vsp"), encoding: .utf8)
        #expect(!refs.contains("sk_test_abc"))
        let parsed = DotEnv.parse(refs).variables
        #expect(parsed.map(\.value) == ["vs://Work/shop staging/STRIPE_SECRET_KEY", "vs://Work/shop staging/PORT"])

        // The references resolve back to the values.
        let (reader, out) = cli(backend, cwd: dir)
        #expect(await reader.main(["read", parsed[0].value]) == 0)
        #expect(out.out == "sk_test_abc\n")
    }

    @Test func setsAndGetsVariables() async throws {
        let backend = FakeBackend(data: fixture())
        let (vsp, io) = cli(backend, input: "from-stdin\n")
        #expect(await vsp.main(["env", "set", "Work/API", "PORT=9090", "API_KEY=-"]) == 0, "\(io.err)")
        let env = try #require(backend.data.items.first { $0.id == "i2" })
        #expect(env.payload.variables.map(\.key) == ["DATABASE_URL", "PORT", "API_KEY"])
        #expect(env.payload.variable("PORT")?.value == "9090")
        #expect(env.payload.variable("PORT")?.secret == false, "changing a value keeps it plain")
        #expect(env.payload.variable("API_KEY")?.value == "from-stdin")

        let (getter, out) = cli(backend)
        #expect(await getter.main(["env", "get", "Work/API", "PORT"]) == 0)
        #expect(out.out == "9090\n")
        #expect(await getter.main(["env", "set", "Work/API", "1BAD=x"]) == ExitCode.usage)
        #expect(await getter.main(["env", "set", "Shared/Nothing", "A=b"]) == ExitCode.failure)
    }

    @Test func generateSavesWithoutPrinting() async throws {
        let backend = FakeBackend(data: fixture())
        let (vsp, io) = cli(backend)
        #expect(await vsp.main(["env", "generate", "Work/API", "SESSION_SECRET", "--kind", "hex"]) == 0)
        let value = try #require(backend.data.items.first { $0.id == "i2" }?.payload.variable("SESSION_SECRET")?.value)
        #expect(value.count == 64)
        #expect(!io.out.contains(value))
        #expect(io.out.contains("vs://Work/API/SESSION_SECRET"))
    }

    @Test func writeRefusesPathGitWouldCommit() async throws {
        let dir = try tempDir()
        Git.run(["-C", dir.path, "init", "-q"])
        let (vsp, io) = cli(FakeBackend(data: fixture()), cwd: dir)
        #expect(await vsp.main(["env", "write", "Work/API"]) == ExitCode.failure)
        #expect(io.err.contains("--add-gitignore"))
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: ".env").path))

        #expect(await vsp.main(["env", "write", "Work/API", "--add-gitignore"]) == 0, "\(io.err)")
        #expect(try String(contentsOf: dir.appending(path: ".gitignore"), encoding: .utf8) == "/.env\n")
        let written = DotEnv.parse(try String(contentsOf: dir.appending(path: ".env"), encoding: .utf8)).variables
        #expect(written.map(\.key) == ["DATABASE_URL", "PORT"])
        #expect(Git.ignoreStatus(dir.appending(path: ".env")) == .ignored)
    }

    @Test func stageFromFileName() {
        #expect(VSPCommand.stage(fromFileName: ".env") == "development")
        #expect(VSPCommand.stage(fromFileName: ".env.production.local") == "production")
        #expect(VSPCommand.stage(fromFileName: "staging.env") == "staging")
    }
}

// MARK: - Over the socket

struct SocketTests {
    @Test func serverAndBackendRoundTrip() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "vsp-\(UUID().uuidString.prefix(6)).sock").path
        let data = fixture()
        let server = ControlServer(path: path, accept: { $0.pid == getpid() }) { request, peer in
            switch request.method {
            case .resolve: Control.Response(id: request.id, result: Control.Result(resolved: data.resolve(request.params.refs ?? [])))
            default: Control.Response(id: request.id, error: .init(.invalid, "nope \(peer.session.sessionID)"))
            }
        }
        try server.start()
        defer { server.stop() }

        let backend = SocketBackend(path: path, bundleID: "com.vaultspec.invalid.test")
        let result = try await backend.call(.resolve, Control.Params(refs: ["vs://Work/Stripe/password"]))
        #expect(result.resolved?.first?.value == "sk_live_supersecret")
        // Same connection, second request; errors come back as VSPError.
        await #expect(throws: VSPError.self) { try await backend.call(.vaults, Control.Params()) }
    }

    @Test func refusedPeerGetsNotAllowed() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "vsp-\(UUID().uuidString.prefix(6)).sock").path
        let server = ControlServer(path: path, accept: { _ in false }) { request, _ in
            Control.Response(id: request.id, result: Control.Result())
        }
        try server.start()
        defer { server.stop() }
        let backend = SocketBackend(path: path, bundleID: "com.vaultspec.invalid.test")
        do {
            _ = try await backend.call(.status, Control.Params())
            Issue.record("should have been refused")
        } catch let error as VSPError {
            #expect(error.code == ExitCode.denied)
        }
    }

    /// The app can refuse and hang up before vsp has sent anything: the refusal is still what vsp reports.
    @Test func refusedBeforeSending() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "vsp-\(UUID().uuidString.prefix(6)).sock").path
        let server = ControlServer(path: path, accept: { _ in false }) { request, _ in
            Control.Response(id: request.id, result: Control.Result())
        }
        try server.start()
        defer { server.stop() }
        let fd = try #require(SocketBackend.connect(path))
        defer { close(fd) }
        // Until the app has hung up; the refusal arrives just before that.
        var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let deadline = ContinuousClock.now + .seconds(30)
        while Int32(waiting.revents) & POLLHUP == 0, ContinuousClock.now < deadline { poll(&waiting, 1, 1_000) }
        try #require(Int32(waiting.revents) & POLLHUP != 0)
        let response = try SocketBackend.exchange(fd, Control.Request(id: 1, method: .status, params: Control.Params()))
        #expect(response.error?.code == .notAllowed)
    }

    /// And after vsp has sent its request, which the app then never reads.
    @Test func refusedAfterSending() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "vsp-\(UUID().uuidString.prefix(6)).sock").path
        let sent = DispatchSemaphore(value: 0)
        let server = ControlServer(path: path, accept: { _ in sent.wait(); return false }) { request, _ in
            Control.Response(id: request.id, result: Control.Result())
        }
        try server.start()
        defer { server.stop() }
        let fd = try #require(SocketBackend.connect(path))
        defer { close(fd) }
        let request = try Control.encode(Control.Request(id: 1, method: .status, params: Control.Params()))
        let wrote = SocketBackend.write(fd, request)
        sent.signal()
        #expect(wrote)
        let line = try #require(SocketBackend.readLine(fd))
        #expect(try Control.decode(Control.Response.self, from: line).error?.code == .notAllowed)
    }

    /// Hanging up without an answer is a lost connection, not a refusal.
    @Test func hangingUpWithoutAnAnswerIsALostConnection() throws {
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { close(pair[0]) }
        var nosigpipe: Int32 = 1
        setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        close(pair[1])
        let error = #expect(throws: VSPError.self) {
            try SocketBackend.exchange(pair[0], Control.Request(id: 1, method: .status, params: Control.Params()))
        }
        #expect(error?.code == ExitCode.unavailable)
    }
}

// MARK: - Items, SSH, git signing, completions

func fixtureWithKey() throws -> (ControlData, SSHKeys.KeyPair) {
    let base = fixture()
    let pair = try SSHKeys.generate(.ed25519, comment: "work laptop")
    var key = ItemPayload(type: .sshKey)
    key.title = "Laptop"
    key.setText("private_key", pair.privateKey)
    key.setText("public_key", pair.publicKey)
    return (ControlData(vaults: base.vaults, items: base.items + [Item(id: "k1", vaultID: "v1", version: 1, payload: key)]), pair)
}

struct ItemCommandTests {
    @Test func createsEditsAndDeletes() async throws {
        let backend = FakeBackend(data: fixture())
        let (vsp, io) = cli(backend, input: "s3cret-from-stdin\n")
        #expect(await vsp.main(["item", "create", "--type", "login", "--title", "GitHub", "--url", "github.com",
                                "username=me", "password=-"]) == 0, "\(io.err)")
        let created = try #require(backend.data.items.first { $0.payload.title == "GitHub" })
        #expect(created.payload.text("password") == "s3cret-from-stdin")
        #expect(created.payload.urls == ["github.com"])
        #expect(io.err.isEmpty, "a value read from stdin doesn't warn about history")

        #expect(await vsp.main(["item", "edit", "Work/GitHub", "username=", "--title", "GitHub (work)"]) == 0, "\(io.err)")
        let edited = try #require(backend.data.items.first { $0.id == created.id })
        #expect(edited.payload.title == "GitHub (work)")
        #expect(edited.payload.text("username").isEmpty)

        #expect(await vsp.main(["item", "edit", "Work/Stripe", "password=typed-here"]) == 0)
        #expect(io.err.contains("shell history"))

        #expect(await vsp.main(["item", "delete", "Work/GitHub (work)"]) == 0)
        #expect(!backend.data.items.contains { $0.id == created.id })
    }

    @Test func rejectsUnknownFieldsAndTypes() async {
        let (vsp, io) = cli(FakeBackend(data: fixture()))
        #expect(await vsp.main(["item", "create", "--type", "login", "--title", "X", "colour=blue"]) == ExitCode.usage)
        #expect(io.err.contains("username"), "lists the fields it does have")
        #expect(await vsp.main(["item", "create", "--type", "spaceship", "--title", "X"]) == ExitCode.usage)
        #expect(await vsp.main(["item", "create", "--type", "login", "--title", "Stripe"]) == ExitCode.usage, "duplicate title")
        #expect(await vsp.main(["item", "edit", "Shared/Anything", "username=x"]) == ExitCode.failure)
        #expect(await vsp.main(["item", "types", "login"]) == 0)
    }

    @Test func listsSSHKeysWithoutPrivateKeys() async throws {
        let (data, pair) = try fixtureWithKey()
        let (vsp, io) = cli(FakeBackend(data: data))
        #expect(await vsp.main(["ssh", "list", "--json"]) == 0)
        #expect(io.out.contains(pair.fingerprint))
        #expect(io.out.contains(pair.publicKey.split(separator: " ")[1]))
        #expect(!io.out.contains("PRIVATE KEY"))
    }

    @Test func setsUpGitSigningInThrowawayConfig() async throws {
        let (data, pair) = try fixtureWithKey()
        let home = try tempDir()
        let config = home.appending(path: "gitconfig")
        FileManager.default.createFile(atPath: config.path, contents: Data())
        let env = ["HOME": home.path, "GIT_CONFIG_GLOBAL": config.path, "GIT_CONFIG_NOSYSTEM": "1"]
        let signing = GitSigning(socketPath: home.appending(path: "agent.sock").path,
                                 supportDirectory: home.appending(path: "support"), environment: env)
        let captured = Captured()
        let console = Console(out: { captured.addOut($0) }, err: { captured.addErr($0) }, readInput: { Data() },
                              environment: env, cwd: home, outIsTerminal: false)
        let vsp = VSPCommand(backend: FakeBackend(data: data), console: console, signing: signing)

        #expect(await vsp.main(["git", "signing", "setup", "--key", "Laptop"]) == 0, "\(captured.err)")
        let status = try signing.status()
        #expect(status.enabled)
        #expect(status.publicKey == pair.publicKey)
        #expect(captured.err.contains("SSH agent isn't on"))
        #expect(await vsp.main(["git", "signing", "off"]) == 0)
        #expect(try signing.status().enabled == false)
    }

    @Test func pickingAKeyNeedsANameWhenThereAreSeveral() throws {
        let row = Control.ItemRow(id: "a", vaultID: "v", vault: "Work", title: "A", type: "ssh_key", subtitle: "")
        let keys = [Control.SSHKeyRow(row: row, publicKey: "", fingerprint: "SHA256:a", keyType: ""),
                    Control.SSHKeyRow(row: .init(id: "b", vaultID: "v", vault: "Work", title: "B", type: "ssh_key", subtitle: ""),
                                      publicKey: "", fingerprint: "SHA256:b", keyType: "")]
        #expect(throws: VSPError.self) { try VSPCommand.pick(keys, nil) }
        #expect(try VSPCommand.pick(keys, "b").row.id == "b")
        #expect(try VSPCommand.pick(keys, "SHA256:a").row.id == "a")
    }

    @Test func completionScriptsParse() throws {
        for (shell, check) in [("bash", ["/bin/bash", "-n"]), ("zsh", ["/bin/zsh", "-n"])] {
            let script = try #require(VSPCommand.completionScript(shell))
            let file = try tempDir().appending(path: "vsp.\(shell)")
            try script.write(to: file, atomically: true, encoding: .utf8)
            let (status, output) = try GitSigning.run(URL(fileURLWithPath: check[0]), [check[1], file.path])
            #expect(status == 0, "\(shell): \(output)")
            #expect(script.contains("signin") && script.contains("jwt-secret"))
        }
        #expect(VSPCommand.completionScript("fish")?.contains("__fish_seen_subcommand_from env") == true)
        #expect(VSPCommand.completionScript("tcsh") == nil)
    }
}

// MARK: - Project links

struct LinkTests {
    @Test func linksAndUsesTheProjectsItem() async throws {
        let dir = try tempDir()
        Git.run(["-C", dir.path, "init", "-q"])
        let sub = dir.appending(path: "packages/api")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let backend = FakeBackend(data: fixture())
        let (vsp, io) = cli(backend, cwd: sub)
        #expect(await vsp.main(["env", "link"]) == ExitCode.failure)
        #expect(await vsp.main(["env", "get"]) == ExitCode.usage)
        #expect(await vsp.main(["env", "link", "Work/Stripe"]) == ExitCode.failure, "not an Environment item")
        #expect(await vsp.main(["env", "link", "Work/API"]) == 0, "\(io.err)")

        let text = try String(contentsOf: dir.appending(path: ".vsp.toml"), encoding: .utf8)
        #expect(text.contains("item_id = \"i2\"") && !text.contains("hunter22"), "written at the top of the repo, with no values")

        #expect(await vsp.main(["env", "set", ".", "PORT=9090"]) == 0, "\(io.err)")
        #expect(await vsp.main(["env", "generate", "SESSION"]) == 0, "\(io.err)")
        let env = try #require(backend.data.items.first { $0.id == "i2" })
        #expect(env.payload.variable("PORT")?.value == "9090")
        #expect(env.payload.variable("SESSION") != nil)
        let (getter, out) = cli(backend, cwd: sub)
        #expect(await getter.main(["env", "get", ".", "PORT"]) == 0)
        #expect(out.out == "9090\n")
        #expect(await getter.main(["env", "get"]) == 0)
        #expect(out.out.contains("SESSION="))
        #expect(await getter.main(["env", "write", "--add-gitignore"]) == 0, "\(out.err)")
        #expect(FileManager.default.fileExists(atPath: sub.appending(path: ".env").path))
    }

    @Test func followsRenamesAndRefusesToRelink() async throws {
        let dir = try tempDir()
        let base = fixture()
        var other = ItemPayload(type: .environment)
        other.title = "Other"
        other.variables = [EnvVariable(key: "A", value: "b", secret: false)]
        let backend = FakeBackend(data: ControlData(vaults: base.vaults, items: base.items + [Item(id: "i3", vaultID: "v1", version: 1, payload: other)]))
        let (vsp, io) = cli(backend, cwd: dir)
        #expect(await vsp.main(["env", "link", "Work/API"]) == 0)
        #expect(await vsp.main(["env", "link", "Work/Other"]) == ExitCode.failure)
        #expect(io.err.contains("--force"))
        #expect(await vsp.main(["item", "edit", "Work/API", "--title", "Renamed"]) == 0)
        #expect(await vsp.main(["env", "get", ".", "PORT"]) == 0, "\(io.err)")
        #expect(await vsp.main(["env", "link", "Work/Other", "--force"]) == 0)
        #expect(try ProjectLink.load(dir.appending(path: ".vsp.toml"))?.itemID == "i3")
    }

    @Test func keepsOtherTablesAndEscapes() throws {
        let row = Control.ItemRow(id: "x1", vaultID: "v9", vault: "A \"b\" \\ c", title: "tab\there", type: "environment", subtitle: "")
        let link = ProjectLink(row)
        let text = "# mine\n[tool]\na = 1\n\n[environment]\nitem_id = 'old'\nvault_id = \"v\" # note\n\n# after\n[[last]]\nz = 2\n"
        #expect(try ProjectLink(parsing: text)?.itemID == "old")
        let new = link.written(into: text)
        #expect(try ProjectLink(parsing: new) == link)
        #expect(new.hasPrefix("# mine\n[tool]\na = 1\n\n[environment]\n"))
        #expect(new.hasSuffix("\n\n# after\n[[last]]\nz = 2\n"))
        #expect(link.written(into: new) == new)
        #expect(try ProjectLink(parsing: "[tool]\na = 1\n") == nil)
        #expect(try ProjectLink(parsing: link.written(into: "[tool]\na = 1")) == link)
        #expect(throws: VSPError.self) { try ProjectLink(parsing: "[environment]\nitem_id = oops\n") }
        #expect(throws: VSPError.self) { try ProjectLink(parsing: "[environment]\nitem = \"no id\"\n") }
    }

    @Test func staysInsideTheProjectAndOffSymlinks() async throws {
        let outer = try tempDir()
        let link = ProjectLink(Control.ItemRow(id: "i2", vaultID: "v1", vault: "Work", title: "API", type: "environment", subtitle: ""))
        try link.save(outer.appending(path: ".vsp.toml"))
        let repo = outer.appending(path: "repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        #expect(ProjectLink.find(from: repo) == nil, "outside git, only the folder itself")
        Git.run(["-C", repo.path, "init", "-q"])
        #expect(ProjectLink.find(from: repo) == nil, "never above the checkout")
        let target = outer.appending(path: "target")
        try "keep".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: repo.appending(path: ".vsp.toml"), withDestinationURL: target)
        let (vsp, _) = cli(FakeBackend(data: fixture()), cwd: repo)
        #expect(await vsp.main(["env", "link", "Work/API", "--force"]) == ExitCode.failure)
        #expect(try String(contentsOf: target, encoding: .utf8) == "keep")
    }
}

// MARK: - --json

struct JSONTests {
    @Test func everyCommandPrintsOnlyJSON() async throws {
        let dir = try tempDir()
        try "SECRET_TOKEN=zzz-hidden\nnot a line\n".write(to: dir.appending(path: ".env.in"), atomically: true, encoding: .utf8)
        let (data, _) = try fixtureWithKey()
        let backend = FakeBackend(data: data)
        let config = dir.appending(path: "gitconfig")
        FileManager.default.createFile(atPath: config.path, contents: Data())
        let env = ["HOME": dir.path, "GIT_CONFIG_GLOBAL": config.path, "GIT_CONFIG_NOSYSTEM": "1"]
        let signing = GitSigning(socketPath: dir.appending(path: "agent.sock").path, supportDirectory: dir.appending(path: "s"), environment: env)
        let commands: [[String]] = [
            ["version"], ["signin"], ["status"], ["read", "vs://Work/API/PORT"], ["generate"], ["generate", "--list-kinds"],
            ["item", "list"], ["item", "get", "Work/API"], ["item", "get", "Work/Stripe", "--field", "username"],
            ["item", "types"], ["item", "types", "login"], ["item", "create", "--type", "login", "--title", "New"],
            ["item", "edit", "Work/New", "username=x"], ["item", "delete", "Work/New"], ["ssh", "list"],
            ["git", "signing"], ["git", "signing", "setup"], ["git", "signing", "status"], ["git", "signing", "off"],
            ["env", "import", ".env.in", "--title", "Imported"], ["env", "link", "Work/API"], ["env", "link"], ["env", "get"],
            ["env", "set", ".", "A=zzz-set"], ["env", "generate", "B"], ["env", "generate", "C", "--print"],
            ["env", "write", "--path", "out.env"], ["signout"],
        ]
        for command in commands {
            let captured = Captured()
            let console = Console(out: { captured.addOut($0) }, err: { captured.addErr($0) }, readInput: { Data() },
                                  environment: env, cwd: dir, outIsTerminal: false)
            let code = await VSPCommand(backend: backend, console: console, signing: signing).main(command + ["--json"])
            #expect(code == 0, "\(command): \(captured.err)")
            #expect((try? JSONSerialization.jsonObject(with: Data(captured.out.utf8))) != nil, "\(command): \(captured.out)")
            if ["import", "set", "write"].contains(command.dropFirst().first) {
                #expect(!captured.out.contains("zzz-") && !captured.out.contains("hunter22"), "no values from \(command)")
            }
            if command == ["env", "generate", "B"] {
                let value = try #require(backend.data.items.first { $0.id == "i2" }?.payload.variable("B")?.value)
                #expect(!captured.out.contains(value), "the new value only shows with --print")
            }
        }
    }
}

// MARK: - The wire

/// The fake backend skips the socket, so everything that crosses it is checked here against the real coding.
struct WireTests {
    @Test func everyMessageSurvivesTheWire() throws {
        let row = Control.ItemRow(id: "i", vaultID: "v", vault: "Work", title: "T", type: "login", subtitle: "s")
        let state = BrowserLink.State(signedIn: true, unlocked: false, email: "a@b.c")
        let browserResult = BrowserLink.Result(app: "a", version: "1", paired: true, state: state, email: "a@b.c", ciphertext: "c",
                                               sealed: try JSONDecoder().decode(VSP.Envelope.self, from: Data(#"{"v":1,"n":"n","c":"c"}"#.utf8)))
        let browserParams = BrowserLink.Params(browser: "Chrome", publicKey: "k", email: "a@b.c", nonce: "n", since: state)
        let variable = Control.Variable(key: "K", value: "V", secret: true)
        let result = Control.Result(
            status: .init(signedIn: true, unlocked: true, email: "a", sessionExpires: Date(timeIntervalSince1970: 1_000_000)),
            vaults: [.init(id: "v", name: "Work", canEdit: true)], items: [row],
            item: .init(row: row, fields: [.init(name: "n", label: "l", value: "v", secret: true, kind: "text")], variables: [variable], urls: ["u"]),
            resolved: [.init(ref: "r", value: "v", secret: true), .init(ref: "r", error: .init(.notFound, "m"))],
            totp: .init(code: "1", secondsLeft: 2), sshKeys: [.init(row: row, publicKey: "p", fingerprint: "f", keyType: "k")], deleted: row,
            agentItems: [.init(ref: "r", title: "t", vault: "v", type: "login", fields: ["a"], access: "read")], variables: [variable],
            browser: browserResult)
        let back = try Control.decode(Control.Response.self, from: try Control.encode(Control.Response(id: 1, result: result)))
        #expect(back.result == result)
        let agent = Control.AgentParams(reason: "r", keys: ["k"], key: "k", kind: "hex", length: 1, replace: true, generate: ["MY_KEY": "hex"],
                                        purpose: .run, detail: "d")
        let params = Control.Params(vault: "v", item: "i", type: "t", query: "q", refs: ["r"], variables: [variable], title: "t", project: "p",
                                    stage: "s", fields: ["public_key": "x", "myField": "y"], urls: ["u"], command: "c", cwd: "d", agent: agent,
                                    browser: browserParams)
        #expect(try Control.decode(Control.Request.self, from: try Control.encode(Control.Request(id: 1, method: .item, params: params))).params == params)
        // Every optional is filled in above, so a new field can't be left out of this test unnoticed.
        for value in [Mirror(reflecting: result), Mirror(reflecting: params), Mirror(reflecting: agent),
                      Mirror(reflecting: browserResult), Mirror(reflecting: browserParams)] {
            for child in value.children {
                let mirror = Mirror(reflecting: child.value)
                #expect(!(mirror.displayStyle == .optional && mirror.children.isEmpty), "\(child.label ?? "") isn't covered")
            }
        }
    }

    @Test func commandsWorkOverTheRealSocket() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "vsp-\(UUID().uuidString.prefix(6)).sock").path
        let (data, _) = try fixtureWithKey()
        let fake = FakeBackend(data: data)
        let server = ControlServer(path: path, accept: { $0.pid == getpid() }) { request, _ in
            do { return Control.Response(id: request.id, result: try await fake.call(request.method, request.params)) }
            catch { return Control.Response(id: request.id, error: .init(.failed, "\(error)")) }
        }
        try server.start()
        defer { server.stop() }
        let dir = try tempDir()
        for command in [["status"], ["item", "list"], ["item", "get", "Work/Stripe"], ["item", "create", "--type", "login", "--title", "N"],
                        ["item", "edit", "Work/N", "username=x"], ["item", "delete", "Work/N"], ["ssh", "list"], ["env", "link", "Work/API"],
                        ["env", "get"], ["env", "set", ".", "A=b"], ["env", "generate", "B"], ["env", "write"], ["read", "vs://Work/API/PORT"]] {
            let (vsp, io) = cli(SocketBackend(path: path, bundleID: "com.vaultspec.invalid.test"), cwd: dir)
            #expect(await vsp.main(command) == 0, "\(command): \(io.err)")
        }
    }
}
#endif
