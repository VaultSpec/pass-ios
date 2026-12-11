#if os(macOS)
import Foundation
import PassCore

/// The tools `vsp mcp` offers, and what they do on this side: references, files in the project, and running commands.
struct MCPTool: Sendable {
    enum Kind: String, Sendable { case string, integer, boolean, strings, map }
    struct Param: Sendable { let name: String; let kind: Kind; let about: String; var required = false }
    let name: String
    let about: String
    var readOnly = false
    var destructive = false
    let params: [Param]

    var json: [String: Any] {
        var properties: [String: Any] = [:]
        for p in params {
            var schema: [String: Any] = ["description": p.about]
            switch p.kind {
            case .strings: schema["type"] = "array"; schema["items"] = ["type": "string"]
            case .map: schema["type"] = "object"; schema["additionalProperties"] = ["type": "string"]
            default: schema["type"] = p.kind.rawValue
            }
            properties[p.name] = schema
        }
        return ["name": name, "description": about,
                "inputSchema": ["type": "object", "properties": properties, "required": params.filter(\.required).map(\.name),
                                "additionalProperties": false] as [String: Any],
                "annotations": ["readOnlyHint": readOnly, "destructiveHint": destructive, "openWorldHint": false]]
    }

    /// What's wrong with the arguments, if anything. Names only, so a value can't end up in an error.
    func problem(with args: [String: Any]) -> String? {
        if let extra = args.keys.sorted().first(where: { key in !params.contains { $0.name == key } }) { return "\(name) has no argument “\(extra)”." }
        for p in params {
            guard let value = args[p.name], !(value is NSNull) else {
                if p.required { return "\(name) needs “\(p.name)”." }
                continue
            }
            let isBool = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
            let ok: Bool = switch p.kind {
            case .string: value is String
            case .boolean: isBool
            case .integer: !isBool && (value as? NSNumber).map { Double($0.intValue) == $0.doubleValue } ?? false
            case .strings: value is [String]
            case .map: value is [String: String]
            }
            if !ok { return "“\(p.name)” must be \(p.kind == .strings ? "a list of strings" : p.kind == .map ? "an object of strings" : "a \(p.kind.rawValue)")." }
        }
        return nil
    }
}

enum MCPTools {
    private static let ref = MCPTool.Param(name: "ref", kind: .string, about: "vs://Vault/Item. Leave out to use the item linked in .vsp.toml.")
    private static let reason = MCPTool.Param(name: "reason", kind: .string, about: "Why you need this, in a few words. Shown to the user.")
    private static let kinds = (SecretKind.allCases.map(\.rawValue) + ["ed25519", "ecdsa", "ecdsa-p384", "ecdsa-p521", "rsa"]).joined(separator: ", ")

    static let all: [MCPTool] = [
        MCPTool(name: "list_secrets", about: "Items the user has shared with agents: references, titles, types and field names. Never values.",
                readOnly: true, params: [.init(name: "query", kind: .string, about: "Only items matching this text.")]),
        MCPTool(name: "get_env", about: "KEY=value pairs of an Environment item, all or the keys named. The user may be asked to approve.",
                readOnly: true, params: [ref, .init(name: "keys", kind: .strings, about: "Only these keys."), reason]),
        MCPTool(name: "get_secret", about: "One field's value from any shared item: vs://Vault/Item/field. The user may be asked to approve.",
                readOnly: true, params: [.init(name: "ref", kind: .string, about: "vs://Vault/Item/field", required: true), reason]),
        MCPTool(name: "generate_secret", about: "Makes a new random value, stores it in an Environment item under key, and returns it.",
                params: [ref, .init(name: "key", kind: .string, about: "The variable's name.", required: true),
                         .init(name: "kind", kind: .string, about: "\(kinds). Default password. A key pair also stores KEY_PUBLIC."),
                         .init(name: "length", kind: .integer, about: "Characters or bytes, depending on kind."),
                         .init(name: "replace", kind: .boolean, about: "Replace a value that's already there."), reason]),
        MCPTool(name: "set_env", about: "Adds or updates values you got elsewhere, such as a key you just created with a provider.",
                destructive: true, params: [ref, .init(name: "values", kind: .map, about: "{KEY: value}", required: true), reason]),
        MCPTool(name: "create_env", about: "Makes a new Environment item for a project, optionally generating keys.",
                params: [.init(name: "name", kind: .string, about: "The item's title.", required: true),
                         .init(name: "vault", kind: .string, about: "The vault's name or ID.", required: true),
                         .init(name: "generate", kind: .map, about: "{KEY: kind} to generate. Kinds: \(SecretKind.allCases.map(\.rawValue).joined(separator: ", "))."),
                         .init(name: "project", kind: .string, about: "Project name."), .init(name: "stage", kind: .string, about: "development, staging…"), reason]),
        MCPTool(name: "write_env_file", about: "Writes an Environment item's values to a .env or .envrc file inside the project, without showing them to you. Refuses a path git doesn't ignore.",
                destructive: true, params: [ref, .init(name: "path", kind: .string, about: "Default .env. Must be a .env… or .envrc file in the project."),
                                            .init(name: "add_to_gitignore", kind: .boolean, about: "Add the file to .gitignore if it isn't ignored."),
                                            .init(name: "overwrite", kind: .boolean, about: "Replace the file if it exists."), reason]),
        MCPTool(name: "run_with_secrets", about: "Runs a command in the project with values in its environment, hidden from the output. Asks the user every time, showing the command.",
                destructive: true, params: [.init(name: "command", kind: .strings, about: "Program and arguments. No shell.", required: true),
                                            .init(name: "env", kind: .map, about: "{NAME: vs://Vault/Item/field}", required: true),
                                            .init(name: "cwd", kind: .string, about: "Folder inside the project. Default: the project."),
                                            .init(name: "timeout", kind: .integer, about: "Seconds before it's stopped, 1 to 3600. Default 300."), reason]),
        MCPTool(name: "get_totp", about: "The current one-time code of an item. Asks the user every time.", readOnly: true,
                params: [.init(name: "ref", kind: .string, about: "vs://Vault/Item", required: true), reason]),
        MCPTool(name: "ssh_public_key", about: "The public key of a shared SSH key item.", readOnly: true,
                params: [.init(name: "ref", kind: .string, about: "vs://Vault/Item", required: true)]),
        MCPTool(name: "delete_env_key", about: "Removes a key from an Environment item. Asks the user every time.", destructive: true,
                params: [ref, .init(name: "key", kind: .string, about: "The variable's name.", required: true), reason]),
    ]

    /// The item a call names, or the project's linked one.
    private static func item(_ args: [String: Any], _ server: MCPServer) throws -> Control.Params {
        if let ref = args["ref"] as? String, !ref.isEmpty, ref != "." { return try ItemLocator(ref).params }
        guard let file = ProjectLink.find(from: server.cwd), let link = try ProjectLink.load(file) else {
            throw VSPError.usage("This project isn't linked to an Environment item. Pass ref, or ask the user to run: vsp env link <vault>/<item>")
        }
        return Control.Params(vault: link.vaultID, item: link.itemID)
    }

    static func run(_ name: String, _ args: [String: Any], _ server: MCPServer) async throws -> String {
        let reason = args["reason"] as? String
        func json(_ value: Any) -> String {
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        func dotenv(_ variables: [Control.Variable]?) -> String { DotEnv.write((variables ?? []).map { (key: $0.key, value: $0.value) }) }
        switch name {
        case "list_secrets":
            let items = try await server.call(.agentList, Control.Params(query: args["query"] as? String)).agentItems ?? []
            if items.isEmpty { return "Nothing is shared with agents\(args["query"] == nil ? "" : " that matches"). The user can share a vault or item in Pass ▸ Settings ▸ Developer ▸ Agent Access." }
            return json(items.map { ["ref": $0.ref, "title": $0.title, "vault": $0.vault, "type": $0.type, "fields": $0.fields, "access": $0.access] as [String: Any] })
        case "get_env":
            var params = try item(args, server)
            params.agent = .init(reason: reason, keys: args["keys"] as? [String], purpose: .read)
            return dotenv(try await server.call(.agentGetEnv, params).variables)
        case "get_secret":
            let ref = args["ref"] as? String ?? ""
            let result = try await server.call(.agentResolve, Control.Params(refs: [ref], agent: .init(reason: reason, purpose: .read)))
            guard let value = result.resolved?.first?.value else { throw VSPError.failed("No value.") }
            return value
        case "generate_secret":
            var params = try item(args, server)
            params.agent = .init(reason: reason, key: args["key"] as? String, kind: args["kind"] as? String, length: args["length"] as? Int,
                                 replace: args["replace"] as? Bool)
            return dotenv(try await server.call(.agentGenerate, params).variables)
        case "set_env":
            var params = try item(args, server)
            let values = args["values"] as? [String: String] ?? [:]
            params.variables = values.sorted { $0.key < $1.key }.map { .init(key: $0.key, value: $0.value) }
            params.agent = .init(reason: reason)
            _ = try await server.call(.agentSet, params)
            return "Saved \(values.keys.sorted().joined(separator: ", "))."
        case "create_env":
            let result = try await server.call(.agentCreate, Control.Params(
                vault: args["vault"] as? String, title: args["name"] as? String, project: args["project"] as? String,
                stage: args["stage"] as? String, agent: .init(reason: reason, generate: args["generate"] as? [String: String])))
            guard let row = result.item?.row else { throw VSPError.failed("Pass didn't return the new item.") }
            let ref = String(SecretReference(vault: row.vault, item: row.title, field: "x").description.dropLast(2))
            return "Created \(ref)\n" + dotenv(result.variables)
        case "write_env_file":
            return try await writeFile(args, reason, server)
        case "run_with_secrets":
            return try await runCommand(args, reason, server)
        case "get_totp":
            var params = try item(args, server)
            params.agent = .init(reason: reason)
            guard let code = try await server.call(.agentTOTP, params).totp else { throw VSPError.failed("No code.") }
            return "\(code.code) (\(code.secondsLeft) seconds left)"
        case "ssh_public_key":
            guard let key = try await server.call(.agentSSHKey, try item(args, server)).sshKeys?.first else { throw VSPError.failed("No public key.") }
            return key.publicKey
        case "delete_env_key":
            var params = try item(args, server)
            params.agent = .init(reason: reason, key: args["key"] as? String)
            _ = try await server.call(.agentDeleteKey, params)
            return "Deleted \(args["key"] as? String ?? "")."
        default:
            throw VSPError.usage("Unknown tool.")
        }
    }

    // MARK: Files and commands

    /// The project: the git checkout, or the folder the client started vsp in. Never / or the home folder, where
    /// some clients start servers: vsp isn't in the agent's sandbox, so it mustn't write or run just anywhere.
    static func project(_ server: MCPServer) throws -> URL {
        let root = real(ProjectLink.gitRoot(server.cwd) ?? server.cwd)
        let home = real(URL.homeDirectory)
        guard root.path != "/", root.path != home.path, !home.path.hasPrefix(root.path + "/") else {
            throw VSPError.failed("The client started vsp outside a project, so it can't use files or run commands here.")
        }
        return root
    }

    private static func real(_ url: URL) -> URL {
        guard let path = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }

    /// An existing folder inside the project, with symlinks followed.
    static func folder(_ path: String, _ server: MCPServer) throws -> URL {
        let root = try project(server)
        let url = real(path.hasPrefix("/") ? URL(fileURLWithPath: path) : server.cwd.appending(path: path))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { throw VSPError.failed("That folder doesn't exist.") }
        guard url.path == root.path || url.path.hasPrefix(root.path + "/") else { throw VSPError.failed("That's outside the project.") }
        guard !url.pathComponents.contains(".git") else { throw VSPError.failed("Not inside .git.") }
        return url
    }

    private static func writeFile(_ args: [String: Any], _ reason: String?, _ server: MCPServer) async throws -> String {
        let path = args["path"] as? String ?? ".env"
        let name = (path as NSString).lastPathComponent
        guard name == ".envrc" || name == ".env" || name.hasPrefix(".env.") else { throw VSPError.usage("Only .env, .env.<name> and .envrc files can be written.") }
        let parent = (path as NSString).deletingLastPathComponent
        let url = try folder(parent.isEmpty ? "." : parent, server).appending(path: name)
        func check() throws {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil { throw VSPError.failed("\(path) is a symbolic link.") }
            if FileManager.default.fileExists(atPath: url.path), args["overwrite"] as? Bool != true {
                throw VSPError.failed("\(path) already exists. Pass overwrite: true to replace it.")
            }
        }
        try check()
        let status = Git.ignoreStatus(url)
        if status == .tracked { throw VSPError.failed("\(path) is tracked by git, so its values would be committed.") }
        if status == .notIgnored, args["add_to_gitignore"] as? Bool != true {
            throw VSPError.failed("git doesn't ignore \(path). Pass add_to_gitignore: true to add it.")
        }
        var params = try item(args, server)
        params.agent = .init(reason: reason, purpose: .file, detail: url.path)
        let variables = try await server.call(.agentGetEnv, params).variables ?? []
        try check()
        if status == .notIgnored {
            let ignore = url.deletingLastPathComponent().appending(path: ".gitignore")
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: ignore.path)) != nil { throw VSPError.failed(".gitignore is a symbolic link.") }
            try Git.addToGitignore(url)
            guard Git.ignoreStatus(url) == .ignored else { throw VSPError.failed("git still doesn't ignore \(path); nothing was written.") }
        }
        let body: String
        if name == ".envrc" {
            // direnv runs this as a shell script: single quotes, so nothing in a value is ever expanded.
            let bad = variables.filter { $0.key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) == nil }
            guard bad.isEmpty else { throw VSPError.failed(".envrc can't hold these names: \(bad.map(\.key).joined(separator: ", ")).") }
            body = "# From VaultSpec Pass. Don't commit this file.\n"
                + variables.map { "export \($0.key)='\($0.value.replacingOccurrences(of: "'", with: "'\\''"))'\n" }.joined()
        } else {
            body = DotEnv.write(variables.map { (key: $0.key, value: $0.value) }, header: ["From VaultSpec Pass. Don't commit this file."])
        }
        try SecretFile.write(body, to: url)
        return "Wrote \(variables.map(\.key).joined(separator: ", ")) to \(url.path)."
    }

    static let maxOutput = 200_000

    private static func runCommand(_ args: [String: Any], _ reason: String?, _ server: MCPServer) async throws -> String {
        let command = args["command"] as? [String] ?? []
        let env = args["env"] as? [String: String] ?? [:]
        guard let program = command.first, !program.isEmpty else { throw VSPError.usage("Give a command.") }
        guard !env.isEmpty else { throw VSPError.usage("Give at least one value in env. Without one, run the command yourself.") }
        for name in env.keys {
            guard name.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else { throw VSPError.usage("“\(name)” isn't a valid variable name.") }
        }
        let seconds = args["timeout"] as? Int ?? 300
        guard (1...3600).contains(seconds) else { throw VSPError.usage("timeout must be 1 to 3600 seconds.") }
        let cwd = try folder(args["cwd"] as? String ?? ".", server)
        let shown = command.map { $0.contains(where: \.isWhitespace) || $0.isEmpty ? "'\($0)'" : $0 }.joined(separator: " ")
        // The prompt has to show all of it: what you approve is what runs.
        guard shown.count <= 180, shown.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && $0.properties.generalCategory != .format }) else {
            throw VSPError.usage("That command is too long to show in the approval. Put it in a script in the project and run that.")
        }
        let refs = Array(Set(env.values)).sorted()
        let result = try await server.call(.agentResolve, Control.Params(refs: refs, agent: .init(reason: reason, purpose: .run, detail: shown)))
        let values = Dictionary((result.resolved ?? []).map { ($0.ref, $0) }, uniquingKeysWith: { a, _ in a })
        var environment = server.environment
        var secrets: [String] = []
        for (name, ref) in env {
            guard let value = values[ref]?.value else { throw VSPError.failed("No value for \(name).") }
            environment[name] = value
            // All of them are hidden, marked secret or not: the point is that the agent doesn't see them.
            secrets.append(value)
            secrets += value.split(separator: "\n").map(String.init).filter { $0.count >= 8 }
        }
        let full = environment, mask = secrets
        let output = Collected(limit: maxOutput)
        let status = try await Blocking.run {
            try Runner.run(command, environment: full, cwd: cwd, mask: mask, out: output.add, err: output.add, input: false, timeout: Double(seconds))
        }
        let ended = status == Runner.timedOut ? "Stopped after \(seconds) seconds (exit code \(status))" : "Exit code \(status)"
        return "\(ended)\n\(output.text)"
    }

    final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var cut = false
        let limit: Int
        init(limit: Int) { self.limit = limit }
        func add(_ more: Data) {
            lock.withLock {
                let room = limit - data.count
                if more.count > room { cut = true }
                data.append(more.prefix(max(0, room)))
            }
        }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) + (cut ? "\n[output cut]" : "") } }
    }
}
#endif
