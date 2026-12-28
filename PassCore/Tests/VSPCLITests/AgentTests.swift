#if os(macOS) // the vsp CLI, the importer's zip files and browser links are Mac-only
import Foundation
import Testing
@testable import PassCore
@testable import VSPCLI

let claude = AgentClient(key: "TEAM/claude", name: "Claude Code", verified: true, detail: "")
let cursor = AgentClient(key: "TEAM/cursor", name: "Cursor", verified: true, detail: "")

/// The app's side of agent requests: the real policy and answers, approvals recorded instead of asked.
final class FakeAgentApp: VSPBackend, @unchecked Sendable {
    private let lock = NSLock()
    var data: ControlData
    var state: AgentState
    var prompts: [String] = []
    var methods: [Control.Method] = []
    var deny = false
    init(_ data: ControlData, _ grants: [AgentGrant]) { self.data = data; state = AgentState(); state.grants = grants }

    func call(_ method: Control.Method, _ params: Control.Params) async throws -> Control.Result {
        try lock.withLock {
            methods.append(method)
            if method == .agentHello { return .init() }
            do {
                let agent = AgentData(state: state, client: claude, data: data)
                let plan = try agent.plan(method, params)
                if !plan.free {
                    prompts.append(plan.prompt(client: claude, reason: params.agent?.reason, detail: params.agent?.detail))
                    if deny { throw Control.Failure(.denied, "Not approved.") }
                }
                switch try agent.perform(method, params, everything: data) {
                case .result(let result): return result
                case .save(let existing, let vault, let payload, var result):
                    let item = Item(id: existing?.id ?? "new", vaultID: vault, version: 1, payload: payload)
                    data = ControlData(vaults: data.vaults, items: data.items.filter { $0.id != item.id } + [item])
                    result.item = try data.detail(.init(item: item.id))
                    return result
                }
            } catch let failure as Control.Failure { throw VSPError.from(failure) }
        }
    }
}

func agentFixture() throws -> ControlData {
    let (base, _) = try fixtureWithKey()
    var login = ItemPayload(type: .login)
    login.title = "Bank"
    login.setText("password", "bank-pass-999")
    login.setText("totp", "otpauth://totp/Bank?secret=JBSWY3DPEHPK3PXP")
    return ControlData(vaults: base.vaults, items: base.items + [Item(id: "b1", vaultID: "v1", version: 1, payload: login)])
}

struct AgentPolicyTests {
    func agent(_ grants: [AgentGrant], _ client: AgentClient = claude) throws -> AgentData {
        var state = AgentState()
        state.grants = grants
        return AgentData(state: state, client: client, data: try agentFixture())
    }
    func code(_ work: () throws -> Void) -> Control.Failure.Code? {
        do { try work(); return nil } catch let f as Control.Failure { return f.code } catch { return .failed }
    }

    @Test func nothingIsVisibleWithoutAGrant() throws {
        let none = try agent([])
        #expect(none.list.isEmpty && none.data.vaults.isEmpty)
        #expect(code { _ = try none.plan(.agentGetEnv, .init(vault: "Work", item: "API")) } == .notFound)
        let one = try agent([AgentGrant(vaultID: "v1", itemID: "i2")])
        #expect(one.list.map(\.title) == ["API"])
        // An item that exists but isn't shared answers exactly like one that doesn't exist.
        let hidden = #expect(throws: Control.Failure.self) { try one.plan(.agentResolve, .init(refs: ["vs://Work/Stripe/password"])) }
        let missing = #expect(throws: Control.Failure.self) { try one.plan(.agentResolve, .init(refs: ["vs://Work/Nothing/password"])) }
        #expect(hidden?.message.replacingOccurrences(of: "Stripe", with: "Nothing") == missing?.message)
        let hiddenVault = #expect(throws: Control.Failure.self) { try one.plan(.agentCreate, .init(vault: "Shared", title: "x")) }
        #expect(hiddenVault?.code == .notFound)
        #expect(code { _ = try one.plan(.agentGetEnv, .init(item: "i1")) } == .notFound, "IDs don't get around it")
    }

    @Test func grantsNameClients() throws {
        let grants = [AgentGrant(vaultID: "v1", clients: [claude.key])]
        #expect(!(try agent(grants).list.isEmpty))
        #expect(try agent(grants, cursor).list.isEmpty)
    }

    @Test func anItemGrantNarrowsItsVaults() throws {
        let readOnly = try agent([AgentGrant(vaultID: "v1", write: true), AgentGrant(vaultID: "v1", itemID: "i2")])
        #expect(code { _ = try readOnly.plan(.agentSet, .init(item: "API", variables: [.init(key: "A", value: "b")])) } == .readOnly)
        // Naming other clients on the item hides it from this one, even though the vault is shared.
        let other = try agent([AgentGrant(vaultID: "v1"), AgentGrant(vaultID: "v1", itemID: "i2", clients: [cursor.key])])
        #expect(!other.list.contains { $0.title == "API" })
        #expect(code { _ = try other.plan(.agentGetEnv, .init(item: "i2")) } == .notFound)
    }

    @Test func readGrantsCantWrite() throws {
        let a = try agent([AgentGrant(vaultID: "v1")])
        let item = "API"
        #expect(code { _ = try a.plan(.agentSet, .init(item: item, variables: [.init(key: "A", value: "b")])) } == .readOnly)
        #expect(code { _ = try a.plan(.agentGenerate, .init(item: item, agent: .init(key: "A"))) } == .readOnly)
        #expect(code { _ = try a.plan(.agentDeleteKey, .init(item: item, agent: .init(key: "PORT"))) } == .readOnly)
        #expect(code { _ = try a.plan(.agentCreate, .init(vault: "Work", title: "x")) } == .readOnly)
        // An item grant, even read and write, doesn't allow adding to its vault.
        let one = try agent([AgentGrant(vaultID: "v1", itemID: "i2", write: true)])
        #expect(code { _ = try one.plan(.agentCreate, .init(vault: "Work", title: "x")) } == .readOnly)
    }

    @Test(arguments: ["vs://Work/Laptop/private_key", "vs://Work/laptop/Private Key", "vs://v1/k1/private_key",
                      "vs://Work/Bank/totp", "vs://Work/bank/TOTP", "vs://Work/Bank/One-Time Password"])
    func privateKeysAndCodeSetupsNeverLeave(ref: String) throws {
        let a = try agent([AgentGrant(vaultID: "v1", write: true)])
        let failure = #expect(throws: Control.Failure.self) { try a.plan(.agentResolve, .init(refs: [ref])) }
        #expect(failure?.message.contains("JBSWY3DPEHPK3PXP") == false && failure?.message.contains("PRIVATE KEY") == false)
        #expect(throws: Control.Failure.self) { try a.perform(.agentResolve, .init(refs: [ref]), everything: a.data) }
    }

    @Test func listNeverHoldsAValue() throws {
        let data = try agentFixture()
        let text = String(decoding: try Control.encode(try agent([AgentGrant(vaultID: "v1")]).list), as: UTF8.self)
        for item in data.items {
            for value in item.payload.variables.map(\.value) + item.payload.filledFields.map(\.1) where value.count > 4 {
                #expect(!text.contains(value))
            }
        }
        #expect(!text.contains("\"totp\"") && !text.contains("private_key"))
    }

    @Test func onlyAgentMethodsArePlanned() throws {
        let a = try agent([AgentGrant(vaultID: "v1", write: true)])
        for method in [Control.Method.item, .items, .resolve, .itemDelete, .envSet, .itemEdit, .totp, .vaults] {
            #expect(code { _ = try a.plan(method, .init(item: "API", refs: ["vs://Work/API/PORT"])) } == .notAllowed)
        }
    }

    @Test func replacingAndDeletingAreExplicit() throws {
        let a = try agent([AgentGrant(vaultID: "v1", write: true)])
        #expect(code { _ = try a.plan(.agentGenerate, .init(item: "API", agent: .init(key: "PORT"))) } == .invalid)
        #expect(try a.plan(.agentGenerate, .init(item: "API", agent: .init(key: "PORT", replace: true))).verb == "replace")
        #expect(try a.plan(.agentDeleteKey, .init(item: "API", agent: .init(key: "PORT"))).alwaysAsks)
        #expect(try a.plan(.agentTOTP, .init(item: "Bank")).alwaysAsks)
        #expect(try a.plan(.agentResolve, .init(refs: ["vs://Work/API/PORT"], agent: .init(purpose: .run))).alwaysAsks)
        // A key pair's public half counts as taken too.
        #expect(try a.plan(.agentGenerate, .init(item: "API", agent: .init(key: "K", kind: "ed25519"))).targets[0].fields == ["K", "K_PUBLIC"])
    }

    @Test func promptsCantBeSpoofed() throws {
        let a = try agent([AgentGrant(vaultID: "v1")])
        let plan = try a.plan(.agentGetEnv, .init(item: "API"))
        let text = plan.prompt(client: AgentClient(key: "k", name: "Fake\n\u{202E}”App", verified: false, detail: ""),
                               reason: "ok”\n\nVerified by Apple \u{202E}“ " + String(repeating: "x", count: 500), detail: nil)
        let parts = text.components(separatedBy: "\n")
        #expect(parts.count == 3, "only our own line breaks: \(text)")
        #expect(parts[0].contains("not a verified app") && parts[0].contains("DATABASE_URL"))
        #expect(parts[2].hasPrefix("The agent says: “") && parts[2].filter { "“”\"".contains($0) }.count == 2)
        #expect(!text.unicodeScalars.contains("\u{202E}") && parts[2].count < 180)
    }
}

struct AgentApprovalTests {
    let c1 = UUID(), c2 = UUID()
    let read = AgentApprovals.Key(target: "i2", write: false)

    @Test func scopeIsItemAccessAndSession() {
        var a = AgentApprovals()
        a.record(read, .session, client: claude, connection: c1)
        #expect(a.covers(read, .session, client: claude, connection: c1))
        #expect(!a.covers(read, .session, client: claude, connection: c2))
        #expect(!a.covers(.init(target: "i2", write: true), .session, client: claude, connection: c1), "a read doesn't cover a write")
        #expect(!a.covers(.init(target: "i1", write: false), .session, client: claude, connection: c1), "nor another item")
        #expect(!a.covers(read, .each, client: claude, connection: c1), "tightening the rule takes effect at once")
        a.end(c1)
        #expect(!a.covers(read, .session, client: claude, connection: c1))
    }

    @Test func hoursExpireAndBelongToAClient() {
        var a = AgentApprovals()
        let now = Date(timeIntervalSince1970: 1_000_000)
        a.record(read, .hours(2), client: claude, connection: c1, now: now)
        #expect(a.covers(read, .hours(2), client: claude, connection: c2, now: now.addingTimeInterval(7199)))
        #expect(!a.covers(read, .hours(2), client: claude, connection: c2, now: now.addingTimeInterval(7200)))
        #expect(!a.covers(read, .hours(2), client: cursor, connection: c2, now: now))
    }

    @Test func lockingEndsEverything() {
        var a = AgentApprovals()
        a.record(read, .session, client: claude, connection: c1)
        a.record(read, .hours(8), client: claude, connection: c1)
        a.endAll()
        #expect(!a.covers(read, .session, client: claude, connection: c1))
        #expect(!a.covers(read, .hours(8), client: claude, connection: c1))
    }

    @Test func whileUnlockedIsOnlyForDevelopmentVaults() {
        var state = AgentState()
        let grant = AgentGrant(vaultID: "v1", approval: .whileUnlocked)
        #expect(state.approval(grant) == .session)
        state.developmentVaults = ["v1"]
        #expect(state.approval(grant) == .whileUnlocked)
    }

    @Test func repeatedRefusalsStopThePrompts() {
        var a = AgentApprovals()
        for _ in 0..<3 { #expect(!a.blocked(c1)); a.denied(c1) }
        #expect(a.blocked(c1) && !a.blocked(c2))
    }
}

struct MCPTests {
    final class Session: @unchecked Sendable {
        let app: FakeAgentApp, server: MCPServer, captured = Captured()
        private var id = 0
        init(_ app: FakeAgentApp, cwd: URL) {
            self.app = app
            let captured = captured
            server = MCPServer(backend: AgentBackend(app), cwd: cwd, environment: ["PATH": "/usr/bin:/bin"],
                               write: { captured.addOut(String(decoding: $0, as: UTF8.self)) })
        }
        func raw(_ text: String) async -> [String: Any]? {
            let before = captured.out.count
            await server.receive(Data(text.utf8))
            let new = String(captured.out.dropFirst(before))
            #expect(new.isEmpty || (new.hasSuffix("\n") && new.filter { $0 == "\n" }.count == 1), "one line per message")
            return (try? JSONSerialization.jsonObject(with: Data(new.utf8))) as? [String: Any]
        }
        func rpc(_ method: String, _ params: [String: Any] = [:]) async -> [String: Any] {
            id += 1
            let data = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            return await raw(String(decoding: data, as: UTF8.self)) ?? [:]
        }
        func tool(_ name: String, _ args: [String: Any] = [:]) async -> (text: String, error: Bool) {
            let result = await rpc("tools/call", ["name": name, "arguments": args])["result"] as? [String: Any]
            let content = result?["content"] as? [[String: Any]]
            return (content?.first?["text"] as? String ?? "", result?["isError"] as? Bool ?? true)
        }
    }

    func session(_ grants: [AgentGrant] = [AgentGrant(vaultID: "v1", write: true)], git: Bool = true) async throws -> (Session, URL) {
        let dir = try tempDir()
        if git { Git.run(["-C", dir.path, "init", "-q"]) }
        let s = Session(FakeAgentApp(try agentFixture(), grants), cwd: dir)
        _ = await s.rpc("initialize", ["protocolVersion": "2025-03-26"])
        return (s, dir)
    }

    @Test func speaksTheProtocol() async throws {
        let s = Session(FakeAgentApp(try agentFixture(), []), cwd: try tempDir())
        #expect((await s.rpc("tools/call", ["name": "list_secrets"])["error"] as? [String: Any])?["code"] as? Int == -32002)
        let hello = await s.rpc("initialize", ["protocolVersion": "2025-03-26", "clientInfo": ["name": "x"]])["result"] as? [String: Any]
        #expect(hello?["protocolVersion"] as? String == "2025-03-26")
        let newer = await s.rpc("initialize", ["protocolVersion": "2099-01-01"])["result"] as? [String: Any]
        #expect(newer?["protocolVersion"] as? String == MCPServer.versions[0])
        #expect(await s.rpc("ping")["result"] != nil)
        #expect((await s.rpc("nope")["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect((await s.raw("{not json")?["error"] as? [String: Any])?["code"] as? Int == -32700)
        #expect((await s.raw("[]")?["error"] as? [String: Any])?["code"] as? Int == -32600)
        #expect(await s.raw(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(await s.raw(#"{"jsonrpc":"2.0","id":9,"result":{}}"#) == nil)
        #expect(await s.raw("  ") == nil)
        let tools = (await s.rpc("tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        #expect(Set(tools.compactMap { $0["name"] as? String }) == ["list_secrets", "get_env", "get_secret", "generate_secret", "set_env",
            "create_env", "write_env_file", "run_with_secrets", "get_totp", "ssh_public_key", "delete_env_key"])
        #expect(await s.tool("list_secrets").text.contains("Nothing is shared"))
        #expect(s.app.methods.first == .agentHello && s.app.methods.filter { $0 == .agentHello }.count == 1)
    }

    @Test func readsWritesAndGenerates() async throws {
        let (s, _) = try await session()
        #expect(await s.tool("get_env", ["ref": "vs://Work/API", "keys": ["PORT"], "reason": "run it"]).text == "PORT=8080\n")
        #expect(s.app.prompts.last?.contains("The agent says: “run it”") == true)
        #expect(await s.tool("get_secret", ["ref": "vs://Work/Stripe/password"]).text == "sk_live_supersecret")
        let made = await s.tool("generate_secret", ["ref": "vs://Work/API", "key": "JWT", "kind": "hex", "length": 16])
        #expect(made.text.hasPrefix("JWT=") && made.text.count == 4 + 32 + 1)
        #expect(await s.tool("generate_secret", ["ref": "vs://Work/API", "key": "JWT"]).error, "never replaces silently")
        #expect(await s.tool("generate_secret", ["ref": "vs://Work/API", "key": "SIGN", "kind": "ed25519"]).text.contains("SIGN_PUBLIC="))
        let set = await s.tool("set_env", ["ref": "vs://Work/API", "values": ["NEW": "zzz-value"]])
        #expect(!set.error && !set.text.contains("zzz-value"))
        let created = await s.tool("create_env", ["name": "web dev", "vault": "Work", "generate": ["KEY": "hex"]])
        #expect(created.text.hasPrefix("Created vs://Work/web dev\nKEY="))
        #expect(await s.tool("create_env", ["name": "API", "vault": "Work"]).error, "duplicate title")
        #expect(!(await s.tool("delete_env_key", ["ref": "vs://Work/API", "key": "NEW"]).error))
        #expect(s.app.data.items.first { $0.id == "i2" }?.payload.variable("NEW") == nil)
        #expect(await s.tool("ssh_public_key", ["ref": "vs://Work/Laptop"]).text.hasPrefix("ssh-ed25519 "))
        #expect(await s.tool("get_totp", ["ref": "vs://Work/Bank"]).text.prefix(6).allSatisfy(\.isNumber))
        #expect(await s.tool("get_env", ["ref": "vs://Work/API"]).error == false)
        s.app.deny = true
        #expect(await s.tool("get_env", ["ref": "vs://Work/API"]).error)
    }

    @Test func badArgumentsAreRefusedWithoutEchoingThem() async throws {
        let (s, _) = try await session()
        let count = s.app.methods.count
        for (name, args): (String, [String: Any]) in [
            ("get_secret", [:]), ("get_secret", ["ref": 5]), ("get_env", ["keys": "PORT"]), ("set_env", ["values": ["A": 1]]),
            ("generate_secret", ["key": "A", "length": true]), ("generate_secret", ["key": "A", "length": 1.5]),
            ("set_env", ["values": ["A": "zzz-value"], "extra": "zzz-value"]), ("write_env_file", ["overwrite": "yes"]),
        ] {
            let r = await s.tool(name, args)
            #expect(r.error && !r.text.contains("zzz-value"), "\(name) \(args)")
        }
        #expect(s.app.methods.count == count, "none of them reached the app")
    }

    @Test func usesTheProjectsLink() async throws {
        let (s, dir) = try await session()
        #expect(await s.tool("get_env").text.contains("isn't linked"))
        try ProjectLink(.init(id: "i2", vaultID: "v1", vault: "Work", title: "API", type: "environment", subtitle: "")).save(dir.appending(path: ".vsp.toml"))
        #expect(await s.tool("get_env", ["keys": ["PORT"]]).text == "PORT=8080\n")
        // A link can only point; it can't show what isn't shared.
        try ProjectLink(.init(id: "b1", vaultID: "v1", vault: "Work", title: "Bank", type: "login", subtitle: "")).save(dir.appending(path: ".vsp.toml"))
        s.app.state.grants = [AgentGrant(vaultID: "v1", itemID: "i2")]
        #expect(await s.tool("get_env").error)
    }

    @Test func writesFilesOnlyInsideTheProject() async throws {
        let (s, dir) = try await session()
        let outside = try tempDir()
        try FileManager.default.createSymbolicLink(at: dir.appending(path: "link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: dir.appending(path: ".env.link"), withDestinationURL: outside.appending(path: "victim"))
        let ref = "vs://Work/API"
        for path in ["../.env", outside.path + "/.env", "link/.env", ".env.link", ".zshrc", "run.sh", ".git/.env", "missing/.env", ".environment", ".env/../x"] {
            #expect(await s.tool("write_env_file", ["ref": ref, "path": path, "add_to_gitignore": true, "overwrite": true]).error, "\(path)")
        }
        #expect(s.app.prompts.isEmpty, "refused before asking")
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(await s.tool("write_env_file", ["ref": ref]).text.contains("add_to_gitignore"))
        let done = await s.tool("write_env_file", ["ref": ref, "add_to_gitignore": true])
        #expect(!done.error && !done.text.contains("hunter22"), "\(done.text)")
        let file = dir.appending(path: ".env")
        #expect(try String(contentsOf: file, encoding: .utf8).contains("hunter22"))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(await s.tool("write_env_file", ["ref": ref]).error, "doesn't replace it unasked")
        Git.run(["-C", dir.path, "add", "-f", ".env"])
        #expect(await s.tool("write_env_file", ["ref": ref, "overwrite": true]).text.contains("tracked"))
    }

    @Test func envrcNeverExpandsAValue() async throws {
        let (s, dir) = try await session()
        _ = await s.tool("set_env", ["ref": "vs://Work/API", "values": ["EVIL": "a'$(touch pwned)`touch pwned`\n\"; touch pwned #"]])
        #expect(!(await s.tool("write_env_file", ["ref": "vs://Work/API", "path": ".envrc", "add_to_gitignore": true]).error))
        let out = Captured()
        _ = try Runner.run(["sh", "-c", ". ./.envrc; printf %s \"$EVIL\""], environment: ["PATH": "/usr/bin:/bin"], cwd: dir, mask: [],
                           out: { out.addOut(String(decoding: $0, as: UTF8.self)) }, err: { _ in })
        #expect(out.out == "a'$(touch pwned)`touch pwned`\n\"; touch pwned #")
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "pwned").path))
    }

    @Test func projectIsNeverHomeOrRoot() throws {
        for path in ["/", URL.homeDirectory.path, "/Users"] {
            let server = MCPServer(backend: FakeAgentApp(fixture(), []), cwd: URL(fileURLWithPath: path), environment: [:], write: { _ in })
            #expect(throws: VSPError.self, "\(path)") { try MCPTools.project(server) }
        }
    }

    @Test func runsWithValuesHidden() async throws {
        let (s, _) = try await session()
        let env = ["DB": "vs://Work/API/DATABASE_URL", "PORT": "vs://Work/API/PORT"]
        let r = await s.tool("run_with_secrets", ["command": ["sh", "-c", "echo $DB $PORT; printf %s $DB | base64; cat; exit 3"], "env": env])
        #expect(r.text.hasPrefix("Exit code 3\n"), "\(r.text)")
        #expect(!r.text.contains("hunter22") && !r.text.contains("8080"))
        #expect(s.app.prompts.last?.contains("echo $DB $PORT") == true, "the prompt shows the command")
        let before = s.app.prompts.count
        #expect(await s.tool("run_with_secrets", ["command": ["env"], "env": [:] as [String: String]]).error, "not a way to run things without a value")
        #expect(await s.tool("run_with_secrets", ["command": ["sh", "-c", String(repeating: "x ", count: 200)], "env": env]).error)
        #expect(await s.tool("run_with_secrets", ["command": ["sh", "-c", "a\nb"], "env": env]).error, "nothing the prompt can't show")
        #expect(await s.tool("run_with_secrets", ["command": ["env"], "env": ["A=B": "vs://Work/API/PORT"]]).error)
        #expect(await s.tool("run_with_secrets", ["command": ["env"], "env": env, "cwd": "/"]).error)
        #expect(s.app.prompts.count == before)
    }

    @Test func cancelledCallsSendNothing() async throws {
        let (s, _) = try await session()
        _ = await s.raw(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":77}}"#)
        #expect(await s.raw(#"{"jsonrpc":"2.0","id":77,"method":"tools/call","params":{"name":"get_env","arguments":{"ref":"vs://Work/API"}}}"#) == nil)
    }
}
#endif
