#if os(macOS)
import Foundation
import PassCore

/// `vsp mcp`: a Model Context Protocol server over stdin and stdout, one JSON-RPC message per line. It holds no
/// secrets and decides nothing: every call goes to the Mac app, which applies your grants and asks you.
public final class MCPServer: @unchecked Sendable {
    static let versions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let maxLine = 4 << 20

    let backend: VSPBackend
    let cwd: URL
    let environment: [String: String]
    private let write: @Sendable (Data) -> Void
    private let lock = NSLock()
    private var initialized = false
    private var cancelled: Set<String> = []

    public init(backend: VSPBackend, cwd: URL, environment: [String: String], write: @escaping @Sendable (Data) -> Void) {
        self.backend = backend; self.cwd = cwd; self.environment = environment; self.write = write
    }

    struct RPCError: Error { let code: Int; let message: String }

    private func send(_ fields: [String: Any]) {
        var message = fields
        message["jsonrpc"] = "2.0"
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        lock.withLock { write(data) }
    }

    private func idKey(_ id: Any) -> String { id is String ? "s:\(id)" : "n:\(id)" }

    /// Handles one line. Tool calls can wait for an approval, so they run beside the reader; the app answers a
    /// connection's requests one at a time.
    public func receive(_ line: Data) async {
        guard line.contains(where: { !" \t\r".utf8.contains($0) }) else { return }
        guard let any = try? JSONSerialization.jsonObject(with: line) else {
            return send(["id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let message = any as? [String: Any], message["jsonrpc"] as? String == "2.0", let method = message["method"] as? String else {
            // A response to something we never asked, or not a request at all.
            if let dict = any as? [String: Any], dict["result"] != nil || dict["error"] != nil { return }
            return send(["id": NSNull(), "error": ["code": -32600, "message": "Invalid request"]])
        }
        let params = message["params"] as? [String: Any] ?? [:]
        guard let id = message["id"], id is String || id is NSNumber else {
            if method == "notifications/cancelled", let target = params["requestId"] { lock.withLock { _ = cancelled.insert(idKey(target)) } }
            return
        }
        do {
            let result = try await answer(method, params)
            // A cancelled call gets no answer, so its values aren't sent either.
            if lock.withLock({ cancelled.remove(idKey(id)) != nil }) { return }
            send(["id": id, "result": result])
        } catch let error as RPCError {
            send(["id": id, "error": ["code": error.code, "message": error.message]])
        } catch {
            send(["id": id, "error": ["code": -32603, "message": "Internal error"]])
        }
    }

    private func answer(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "initialize":
            let wanted = params["protocolVersion"] as? String ?? ""
            lock.withLock { initialized = true }
            return [
                "protocolVersion": Self.versions.contains(wanted) ? wanted : Self.versions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "vaultspec", "title": "VaultSpec Pass", "version": VSPCommand.version],
                "instructions": Self.instructions,
            ]
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": MCPTools.all.map(\.json)]
        case "tools/call":
            guard lock.withLock({ initialized }) else { throw RPCError(code: -32002, message: "Not initialized") }
            guard let name = params["name"] as? String, let tool = MCPTools.all.first(where: { $0.name == name }) else {
                throw RPCError(code: -32602, message: "Unknown tool")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            if let problem = tool.problem(with: args) { return Self.content(problem, error: true) }
            do {
                return Self.content(try await MCPTools.run(tool.name, args, self))
            } catch let error as VSPError {
                return Self.content(error.message, error: true)
            } catch {
                return Self.content(error.localizedDescription, error: true)
            }
        default:
            throw RPCError(code: -32601, message: "Method not found")
        }
    }

    static func content(_ text: String, error: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": error]
    }

    func call(_ method: Control.Method, _ params: Control.Params) async throws -> Control.Result {
        try await backend.call(method, params.with(command: "vsp mcp", cwd: cwd))
    }

    static let instructions = """
    VaultSpec Pass holds this project's environment values. Only items the user has shared with agents are visible; \
    list_secrets shows them. Reads and changes may ask the user to approve with Touch ID, so call a tool once and wait. \
    Pass `ref` as vs://Vault/Item, or leave it out to use the item linked in .vsp.toml. Prefer run_with_secrets when you \
    don't need to see a value, and write_env_file over writing values yourself. Never print values in chat or commit them.
    """
}

extension VSPCommand {
    func mcp(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: [])
        try a.expect(0...0, "vsp mcp (started by your agent, not by hand)")
        let console = console
        let server = MCPServer(backend: AgentBackend(backend), cwd: console.cwd, environment: console.environment, write: console.rawOut)
        await withTaskGroup(of: Void.self) { group in
            let lines = AsyncStream<Data> { continuation in
                let thread = Thread {
                    var buffer = Data()
                    // The raw bytes as they come: stdin stays open for the whole session.
                    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
                    reading: while true {
                        let n = Darwin.read(STDIN_FILENO, &chunk, chunk.count)
                        if n < 0, errno == EINTR { continue }
                        if n <= 0 { break }
                        buffer.append(contentsOf: chunk[0..<n])
                        while let end = buffer.firstIndex(of: 0x0A) {
                            continuation.yield(Data(buffer[buffer.startIndex..<end]))
                            buffer = Data(buffer[buffer.index(after: end)...])
                        }
                        if buffer.count > MCPServer.maxLine { break reading }
                    }
                    continuation.finish()
                }
                thread.name = "vsp mcp stdin"
                thread.start()
            }
            // initialize is answered before anything that follows it.
            for await line in lines {
                if line.range(of: Data("\"tools/call\"".utf8)) != nil {
                    group.addTask { await server.receive(line) }
                } else {
                    await server.receive(line)
                }
            }
            // The client has gone: pending approvals have nobody to answer.
            exit(ExitCode.ok)
        }
        return ExitCode.ok
    }
}

/// Says agentHello first on the connection, which limits it to agent requests from then on.
final class AgentBackend: VSPBackend, @unchecked Sendable {
    private let backend: VSPBackend
    private let hello: Once
    init(_ backend: VSPBackend) { self.backend = backend; hello = Once() }

    actor Once {
        private var task: Task<Void, Error>?
        func run(_ work: @escaping @Sendable () async throws -> Void) async throws {
            let task = task ?? Task { try await work() }
            self.task = task
            do { try await task.value } catch { self.task = nil; throw error }
        }
    }

    func call(_ method: Control.Method, _ params: Control.Params) async throws -> Control.Result {
        let backend = backend
        try await hello.run { _ = try await backend.call(.agentHello, Control.Params()) }
        return try await backend.call(method, params)
    }
}
#endif
