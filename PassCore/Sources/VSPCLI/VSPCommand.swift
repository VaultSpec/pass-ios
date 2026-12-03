#if os(macOS)
import Foundation
import PassCore

/// The `vsp` command line. Every command that touches the vault goes through the Mac app, which asks for
/// Touch ID once per terminal session.
public struct VSPCommand: Sendable {
    public static let version = "0.1.0"

    let backend: VSPBackend
    let console: Console
    /// Git signing as the Mac app sets it up: the agent socket and the signing script's folder.
    let signing: GitSigning

    public init(backend: VSPBackend, console: Console = .standard, signing: GitSigning? = nil) {
        self.backend = backend
        self.console = console
        self.signing = signing ?? GitSigning(
            socketPath: URL.homeDirectory.appending(path: ".vaultspec/agent.sock").path,
            supportDirectory: URL.applicationSupportDirectory.appending(path: "VaultSpec Pass", directoryHint: .isDirectory)
        )
    }

    /// Runs one command line (without the program name) and returns the exit code.
    public func main(_ args: [String]) async -> Int32 {
        // Started by a browser for the extension (BrowserLink): no command line of ours.
        if NativeMessaging.isInvocation(args) {
            guard let transport = backend as? BrowserTransport else { return ExitCode.unavailable }
            return await NativeHost(transport: transport, caller: args, write: console.rawOut).run(readingFrom: STDIN_FILENO)
        }
        do {
            return try await dispatch(args)
        } catch let error as VSPError {
            if !error.message.isEmpty { console.warn(error.message) }
            return error.code
        } catch {
            console.warn(error.localizedDescription)
            return ExitCode.failure
        }
    }

    private var commandLine: [String] = []

    private func dispatch(_ args: [String]) async throws -> Int32 {
        var me = self
        me.commandLine = args
        guard let command = args.first else { me.console.out(Self.help); return ExitCode.usage }
        let rest = Array(args.dropFirst())
        switch command {
        case "help", "-h", "--help": me.console.out(Self.help); return ExitCode.ok
        case "version", "--version":
            let a = try Arguments(rest, valued: [], flags: ["json"])
            try a.expect(0...0, "vsp version [--json]")
            if a.flag("json") { try me.printJSON(["version": Self.version]) } else { me.console.line("vsp \(Self.version)") }
            return ExitCode.ok
        case "signin": return try await me.signin(rest)
        case "signout": return try await me.signout(rest)
        case "status", "whoami": return try await me.status(rest)
        case "read": return try await me.read(rest)
        case "run": return try await me.run(rest)
        case "inject": return try await me.inject(rest)
        case "item": return try await me.item(rest)
        case "totp": return try await me.totp(rest)
        case "generate": return try me.generate(rest)
        case "env": return try await me.env(rest)
        case "ssh": return try await me.ssh(rest)
        case "git": return try await me.git(rest)
        case "mcp": return try await me.mcp(rest)
        case "scan": return try me.scan(rest)
        case "completion", "completions": return try me.completion(rest)
        default: throw VSPError.usage("Unknown command “\(command)”. See `vsp help`.")
        }
    }

    // MARK: Talking to the app

    func call(_ method: Control.Method, _ params: Control.Params = Control.Params()) async throws -> Control.Result {
        let shown = (["vsp"] + commandLine).joined(separator: " ")
        return try await backend.call(method, params.with(command: String(shown.prefix(300)), cwd: console.cwd))
    }

    /// Values for references, or an error that lists every one that failed.
    func resolve(_ refs: [String]) async throws -> [String: Control.Resolved] {
        guard !refs.isEmpty else { return [:] }
        let unique = Array(Set(refs)).sorted()
        let answers = try await call(.resolve, Control.Params(refs: unique)).resolved ?? []
        let failed = answers.filter { $0.error != nil }
        if !failed.isEmpty {
            let lines = failed.map { "  \($0.ref): \($0.error!.message)" }.joined(separator: "\n")
            throw VSPError.failed("Couldn't resolve \(failed.count == 1 ? "a reference" : "\(failed.count) references"):\n\(lines)")
        }
        return Dictionary(answers.map { ($0.ref, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        console.line(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    // MARK: Session

    private func signin(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: ["json"])
        let status = try await call(.signin).status
        if a.flag("json"), let status { try printJSON(status); return ExitCode.ok }
        if let until = status?.sessionExpires {
            console.line("Approved for this terminal until \(until.formatted(date: .omitted, time: .shortened)).")
        } else {
            console.line("Approved.")
        }
        return ExitCode.ok
    }

    private func signout(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: ["json"])
        _ = try await call(.signout)
        if a.flag("json") { try printJSON(["ended": true]); return ExitCode.ok }
        console.line("This terminal's approval has ended. The next command asks again.")
        return ExitCode.ok
    }

    private func status(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: ["json"])
        guard let status = try await call(.status).status else { throw VSPError.failed("No answer.") }
        if a.flag("json") { try printJSON(status); return ExitCode.ok }
        guard status.signedIn else { console.line("VaultSpec Pass is running but not signed in."); return ExitCode.denied }
        console.line("Signed in as \(status.email ?? "unknown")\(status.unlocked ? "" : " · locked")")
        if let until = status.sessionExpires {
            console.line("This terminal is approved until \(until.formatted(date: .omitted, time: .shortened)).")
        } else {
            console.line("This terminal isn't approved yet. The next command asks for Touch ID (or run `vsp signin`).")
        }
        return ExitCode.ok
    }

    // MARK: Reading

    private func read(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: ["n", "no-newline", "json"])
        try a.expect(1...1, "vsp read vs://<vault>/<item>/<field> [-n] [--json]")
        let ref = a.positional[0]
        do { _ = try SecretReference(parsing: ref) } catch {
            throw VSPError.usage("“\(ref)” isn't a reference. They look like vs://Work/Stripe/credential.")
        }
        guard let found = try await resolve([ref])[ref], let value = found.value else { throw VSPError.failed("No value.") }
        if a.flag("json") {
            struct Out: Encodable { var reference: String; var value: String; var secret: Bool }
            try printJSON(Out(reference: ref, value: value, secret: found.secret ?? true))
            return ExitCode.ok
        }
        console.out(value + (a.flag("n") || a.flag("no-newline") ? "" : "\n"))
        return ExitCode.ok
    }

    private func totp(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: ["json"])
        try a.expect(1...1, "vsp totp <vault>/<item>")
        guard let totp = try await call(.totp, try ItemLocator(a.positional[0]).params).totp else { throw VSPError.failed("No code.") }
        if a.flag("json") { try printJSON(totp) } else { console.line(totp.code) }
        return ExitCode.ok
    }

    // MARK: run

    private func run(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: ["env-file"], flags: ["no-masking"])
        guard let command = a.rest, !command.isEmpty else {
            throw VSPError.usage("vsp run [--env-file .env.vsp]… [--no-masking] -- <command> [args…]")
        }
        guard a.positional.isEmpty else { throw VSPError.usage("Put the command after --: vsp run -- \(a.positional.joined(separator: " "))") }

        // Values from env files (later files win), then references already in the environment.
        var environment = console.environment
        var fromFiles: [(String, String)] = []
        for file in a.values("env-file") {
            let url = console.path(file)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw VSPError.failed("Can't read \(file).") }
            let parsed = DotEnv.parse(text)
            if !parsed.invalidLines.isEmpty {
                throw VSPError.failed("\(file): line\(parsed.invalidLines.count == 1 ? "" : "s") \(parsed.invalidLines.map(String.init).joined(separator: ", ")) can't be read.")
            }
            fromFiles += parsed.variables.map { ($0.key, $0.value) }
        }
        for (key, value) in fromFiles { environment[key] = value }
        let refs = environment.values.filter(SecretReference.isReference)
        let values = try await resolve(Array(refs))
        var secrets: [String] = []
        for (key, value) in environment where SecretReference.isReference(value) {
            guard let found = values[value], let resolved = found.value else { continue }
            environment[key] = resolved
            if found.secret ?? true { secrets.append(resolved) }
        }
        let status = try Runner.run(command, environment: environment, cwd: console.cwd,
                                    mask: a.flag("no-masking") ? nil : secrets,
                                    out: console.rawOut, err: console.rawErr)
        return status
    }

    // MARK: inject

    /// `{{ vs://vault/item/field }}`, spaces inside the braces allowed.
    static let placeholder = try! NSRegularExpression(pattern: #"\{\{\s*(vs://.+?)\s*\}\}"#, options: [.caseInsensitive])

    static func placeholders(in text: String) -> [(range: Range<String.Index>, ref: String)] {
        placeholder.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text), let ref = Range(match.range(at: 1), in: text) else { return nil }
            return (range, String(text[ref]))
        }
    }

    private func inject(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: ["in-file", "out-file"], flags: ["force"], aliases: ["i": "in-file", "o": "out-file"])
        try a.expect(0...0, "vsp inject [-i template] [-o output] [--force]")
        let template: String
        if let input = a.value("in-file") {
            guard let text = try? String(contentsOf: console.path(input), encoding: .utf8) else { throw VSPError.failed("Can't read \(input).") }
            template = text
        } else {
            template = String(decoding: console.readInput(), as: UTF8.self)
        }
        let found = Self.placeholders(in: template)
        let values = try await resolve(found.map(\.ref))
        var output = template
        for (range, ref) in found.reversed() {
            output.replaceSubrange(range, with: values[ref]?.value ?? "")
        }
        if let path = a.value("out-file") {
            let url = console.path(path)
            if FileManager.default.fileExists(atPath: url.path), !a.flag("force") {
                throw VSPError.failed("\(path) already exists. Add --force to replace it.")
            }
            try SecretFile.write(output, to: url)
            console.err("Wrote \(path) with \(found.count) value\(found.count == 1 ? "" : "s") (readable only by you).\n")
        } else {
            console.out(output)
        }
        return ExitCode.ok
    }

    // MARK: item

    private func item(_ args: [String]) async throws -> Int32 {
        guard let sub = args.first else { throw VSPError.usage("vsp item list|get|create|edit|delete|types …") }
        let rest = Array(args.dropFirst())
        switch sub {
        case "list", "ls":
            let a = try Arguments(rest, valued: ["vault", "type", "query"], flags: ["json"])
            try a.expect(0...0, "vsp item list [--vault V] [--type T] [--query Q] [--json]")
            let rows = try await call(.items, Control.Params(vault: a.value("vault"), type: a.value("type"), query: a.value("query"))).items ?? []
            if a.flag("json") { try printJSON(rows); return ExitCode.ok }
            table(["VAULT", "TITLE", "TYPE", "ID"], rows.map { [$0.vault, $0.title, $0.type, $0.id] })
            return ExitCode.ok
        case "get", "show":
            let a = try Arguments(rest, valued: ["field"], flags: ["json", "reveal"])
            try a.expect(1...1, "vsp item get <vault>/<item> [--field NAME] [--reveal] [--json]")
            guard let detail = try await call(.item, try ItemLocator(a.positional[0]).params).item else { throw VSPError.failed("No item.") }
            if let name = a.value("field") {
                let matches = detail.fields.filter { $0.name == name || $0.label.compare(name, options: .caseInsensitive) == .orderedSame }
                    + (detail.variables ?? []).filter { $0.key == name }.map { Control.Field(name: $0.key, label: $0.key, value: $0.value, secret: $0.secret ?? true, kind: "") }
                guard let field = matches.first else { throw VSPError.failed("“\(detail.row.title)” has no field “\(name)”.") }
                if a.flag("json") { try printJSON(field) } else { console.line(field.value) }
                return ExitCode.ok
            }
            if a.flag("json") { try printJSON(detail); return ExitCode.ok }
            let reveal = a.flag("reveal")
            func shown(_ value: String, _ secret: Bool) -> String { secret && !reveal ? "••••••••" : value }
            console.line("\(detail.row.title)  (\(detail.row.type), \(detail.row.vault))")
            console.line("ID: \(detail.row.id)")
            var rows = detail.fields.map { [$0.label.isEmpty ? $0.name : $0.label, shown($0.value, $0.secret)] }
            rows += detail.urls.map { ["Website", $0] }
            rows += (detail.variables ?? []).map { [$0.key, shown($0.value, $0.secret ?? true)] }
            table(nil, rows)
            if !reveal, detail.fields.contains(where: \.secret) || (detail.variables ?? []).contains(where: { $0.secret ?? true }) {
                console.err("Hidden values: add --reveal, or read one with vsp read vs://\(detail.row.vault)/\(detail.row.title)/<field>.\n")
            }
            return ExitCode.ok
        case "create", "new": return try await itemCreate(rest)
        case "edit", "set": return try await itemEdit(rest)
        case "delete", "rm": return try await itemDelete(rest)
        case "types": return try itemTypes(rest)
        default:
            throw VSPError.usage("vsp item list|get|create|edit|delete|types …")
        }
    }

    func table(_ header: [String]?, _ rows: [[String]]) {
        let all = (header.map { [$0] } ?? []) + rows.map { $0.map { $0.replacingOccurrences(of: "\n", with: " ") } }
        guard let columns = all.map(\.count).max(), columns > 0 else { return }
        var widths = [Int](repeating: 0, count: columns)
        for row in all { for (i, cell) in row.enumerated() { widths[i] = min(max(widths[i], cell.count), 48) } }
        for row in all {
            let cells = row.enumerated().map { i, cell in
                let clipped = cell.count > 48 ? String(cell.prefix(47)) + "…" : cell
                return i == row.count - 1 ? clipped : clipped.padding(toLength: widths[i], withPad: " ", startingAt: 0)
            }
            console.line(cells.joined(separator: "  "))
        }
    }

    // MARK: generate

    private func generate(_ args: [String]) throws -> Int32 {
        let a = try Arguments(args, valued: ["kind", "length"], flags: ["list-kinds", "json"])
        if a.flag("list-kinds") {
            struct Kind: Encodable { var kind: String; var summary: String }
            if a.flag("json") { try printJSON(SecretKind.allCases.map { Kind(kind: $0.rawValue, summary: $0.summary) }); return ExitCode.ok }
            for kind in SecretKind.allCases { console.line("\(kind.rawValue.padding(toLength: 13, withPad: " ", startingAt: 0)) \(kind.summary)") }
            return ExitCode.ok
        }
        let kind = try Self.kind(a.value("kind"))
        let value = kind.generate(length: try a.int("length"))
        if a.flag("json") { try printJSON(["kind": kind.rawValue, "value": value]) } else { console.line(value) }
        return ExitCode.ok
    }

    static func kind(_ name: String?) throws -> SecretKind {
        guard let name else { return .password }
        guard let kind = SecretKind(rawValue: name.lowercased()) else {
            throw VSPError.usage("Unknown kind “\(name)”. Kinds: \(SecretKind.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return kind
    }

    // MARK: Help

    public static let help = """
    vsp \(version) · VaultSpec Pass on the command line

    Every command that reads or changes your vault goes through the Pass app on this Mac and asks for Touch ID
    once per terminal session (10 minutes).

    Secret references look like vs://<vault>/<item>/<field>, for example vs://Work/Stripe/credential.
    Names ignore case; IDs work too. For an Environment item the field is the variable's name.

    Every command takes --json, except run, inject, completion and help.

    Commands
      signin                         Approve this terminal now
      signout                        End this terminal's approval
      status                         Signed in, locked, approved?
      read <ref> [-n]                Print one value
      run [--env-file F]… -- <cmd>   Run a command with references resolved into its environment.
                                     Values in env files and in the current environment that are references
                                     are replaced; secret values are masked in the output (--no-masking to keep a TTY).
      inject [-i in] [-o out]        Fill {{ vs://… }} placeholders in a template (stdin → stdout by default)
      item list [--vault V] [--type T] [--query Q] [--json]
      item get <vault>/<item> [--field NAME] [--reveal] [--json]
      item create --type T --title X [--vault V] [--url U]… [KEY=VALUE…]   (VALUE "-" reads stdin)
      item edit <vault>/<item> [--title X] [--url U]… [KEY=VALUE…]      (empty VALUE clears a field)
      item delete <vault>/<item>     Asks for Touch ID every time
      item types [TYPE]              Item types and their field names
      totp <vault>/<item>            The current one-time code
      generate [--kind K] [--length N]   A new random value (--list-kinds)

    SSH and git
      ssh list [--json]              SSH keys in your vault, with fingerprints
      git signing status|setup|off   setup [--key NAME] [--tags]: sign commits with a key from Pass

      completion zsh|bash|fish       Shell completions, e.g. vsp completion zsh > ~/.zsh/completions/_vsp

    Environments (projects' KEY=value sets)
      env import <.env> --title T [--vault V] [--project P] [--stage S] [--refs-out .env.vsp]
      env link [<vault>/<item>] [--dir D] [--force]   Record this project's item in .vsp.toml, or show it.
                                     The commands below then take . for it, or no item where that's clear.
      env get [<vault>/<item>] [KEY…] [--refs]
      env set <vault>/<item> KEY=VALUE… [--secret | --plain]     (VALUE "-" reads it from stdin)
      env generate [<vault>/<item>] KEY [--kind K] [--length N] [--print]
      env write [<vault>/<item>] [--path .env] [--force] [--add-gitignore]

    Checking a project
      scan [folder] [--json]         Finds secrets written in plain text. Nothing leaves this Mac.
                                     Exits 1 if it finds any.

    For coding agents
      mcp                            The MCP server, started by Claude Code, Cursor and others.
                                     Set it up in Pass ▸ Settings ▸ Developer.

    Exit codes: 0 ok, 1 failed, 2 usage, 3 Pass not available, 4 declined, locked or signed out.

    """
}

/// Files with values in them: written atomically, readable only by you unless `mode` says otherwise.
enum SecretFile {
    static func write(_ text: String, to url: URL, mode: Int = 0o600) throws {
        let data = Data(text.utf8)
        let temp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).vsp-\(UUID().uuidString.prefix(6))")
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: mode]) else {
            throw VSPError.failed("Can't write \(url.path).")
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            } else {
                try FileManager.default.moveItem(at: temp, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw VSPError.failed("Can't write \(url.path): \(error.localizedDescription)")
        }
    }
}
#endif
