#if os(macOS)
import Foundation
import PassCore

/// `vsp env …`: Environment items, a project's KEY=value set kept in the vault.
extension VSPCommand {
    func env(_ args: [String]) async throws -> Int32 {
        guard let sub = args.first else { throw VSPError.usage("vsp env import|link|get|set|generate|write …") }
        let rest = Array(args.dropFirst())
        switch sub {
        case "import": return try await envImport(rest)
        case "get", "show": return try await envGet(rest)
        case "set": return try await envSet(rest)
        case "generate", "gen": return try await envGenerate(rest)
        case "write", "export": return try await envWrite(rest)
        case "link": return try await envLink(rest)
        default: throw VSPError.usage("vsp env import|link|get|set|generate|write …")
        }
    }

    /// Reads a .env file into a new Environment item and writes a `.env.vsp` of references beside it, which
    /// is safe to commit and works with `vsp run --env-file .env.vsp`.
    private func envImport(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: ["title", "vault", "project", "stage", "refs-out"], flags: ["no-refs", "force", "json"])
        try a.expect(1...1, "vsp env import <.env> --title T [--vault V] [--project P] [--stage S] [--refs-out .env.vsp] [--json]")
        let file = a.positional[0]
        let url = console.path(file)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw VSPError.failed("Can't read \(file).") }
        let parsed = DotEnv.parse(text)
        guard !parsed.variables.isEmpty else { throw VSPError.failed("\(file) has no variables.") }
        if !parsed.invalidLines.isEmpty {
            console.warn("Skipped line\(parsed.invalidLines.count == 1 ? "" : "s") \(parsed.invalidLines.map(String.init).joined(separator: ", ")) of \(file): not KEY=value.")
        }
        let project = a.value("project") ?? url.deletingLastPathComponent().lastPathComponent
        let stage = a.value("stage") ?? Self.stage(fromFileName: url.lastPathComponent)
        let title = a.value("title") ?? [project, stage].filter { !$0.isEmpty }.joined(separator: " ")

        let refsURL = console.path(a.value("refs-out") ?? url.deletingLastPathComponent().appending(path: ".env.vsp").path)
        let writeRefs = !a.flag("no-refs")
        if writeRefs, FileManager.default.fileExists(atPath: refsURL.path), !a.flag("force") {
            throw VSPError.failed("\(refsURL.lastPathComponent) already exists. Add --force to replace it, --refs-out to pick another name, or --no-refs.")
        }

        let variables = parsed.variables.map {
            Control.Variable(key: $0.key, value: $0.value, secret: DotEnv.looksSecret(key: $0.key, value: $0.value))
        }
        let result = try await call(.envCreate, Control.Params(vault: a.value("vault"), variables: variables, title: title,
                                                               project: project, stage: stage))
        guard let row = result.item?.row else { throw VSPError.failed("VaultSpec Pass didn't return the new item.") }
        let hidden = variables.filter { $0.secret ?? true }.count
        func say(_ text: String) { if !a.flag("json") { console.line(text) } }
        say("Saved \(variables.count) variable\(variables.count == 1 ? "" : "s") to “\(row.title)” in \(row.vault) (\(hidden) hidden).")

        if writeRefs {
            let lines = parsed.variables.map { ($0.key, SecretReference(vault: row.vault, item: row.title, field: $0.key).description) }
            let body = DotEnv.write(lines.map { (key: $0.0, value: $0.1) }, header: [
                "References to “\(row.title)” in VaultSpec Pass. Safe to commit: there are no values here.",
                "Run with: vsp run --env-file \(refsURL.lastPathComponent) -- <command>",
            ])
            try SecretFile.write(body, to: refsURL, mode: 0o644)
            say("Wrote \(refsURL.lastPathComponent). Try: vsp run --env-file \(refsURL.lastPathComponent) -- env")
        }
        if a.flag("json") {
            struct Key: Encodable { var key: String; var secret: Bool }
            struct Out: Encodable { var item: Control.ItemRow; var variables: [Key]; var refsFile: String?; var skippedLines: [Int] }
            try printJSON(Out(item: row, variables: variables.map { Key(key: $0.key, secret: $0.secret ?? true) },
                              refsFile: writeRefs ? refsURL.path : nil, skippedLines: parsed.invalidLines))
        }
        say("You can delete \(file) now, or keep it ignored by git.")
        return ExitCode.ok
    }

    /// ".env.staging" → "staging", ".env.production.local" → "production", ".env" → "development".
    static func stage(fromFileName name: String) -> String {
        let parts = name.split(separator: ".").map(String.init).filter { $0 != "env" && $0 != "local" }
        return parts.first ?? "development"
    }

    func envItem(_ params: Control.Params) async throws -> Control.ItemDetail {
        guard let detail = try await call(.item, params).item else { throw VSPError.failed("No item.") }
        guard detail.variables != nil else {
            throw VSPError.failed("“\(detail.row.title)” isn't an Environment item.")
        }
        return detail
    }

    private func envGet(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: ["json", "refs"])
        let detail = try await envItem(try envParams(a.positional.first))
        let keys = Array(a.positional.dropFirst())
        var variables = detail.variables ?? []
        if !keys.isEmpty {
            let missing = keys.filter { key in !variables.contains { $0.key == key } }
            if !missing.isEmpty { throw VSPError.failed("“\(detail.row.title)” has no \(missing.joined(separator: ", ")).") }
            variables = keys.compactMap { key in variables.first { $0.key == key } }
        }
        if a.flag("refs") {
            variables = variables.map {
                Control.Variable(key: $0.key, value: SecretReference(vault: detail.row.vault, item: detail.row.title, field: $0.key).description,
                                 secret: false)
            }
        }
        if a.flag("json") { try printJSON(variables); return ExitCode.ok }
        if keys.count == 1, !a.flag("refs") { console.line(variables[0].value); return ExitCode.ok }
        console.out(DotEnv.write(variables.map { (key: $0.key, value: $0.value) }))
        return ExitCode.ok
    }

    private func envSet(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: ["secret", "plain", "json"])
        guard a.positional.count >= 2 else { throw VSPError.usage("Usage: vsp env set <vault>/<item> KEY=VALUE… [--secret | --plain] [--json] (. is the linked item)") }
        guard !(a.flag("secret") && a.flag("plain")) else { throw VSPError.usage("Use --secret or --plain, not both.") }
        let secret: Bool? = a.flag("secret") ? true : a.flag("plain") ? false : nil
        var variables: [Control.Variable] = []
        var usedInput = false
        for pair in a.positional.dropFirst() {
            guard let eq = pair.firstIndex(of: "=") else { throw VSPError.usage("“\(pair)” isn't KEY=VALUE.") }
            let key = String(pair[..<eq])
            var value = String(pair[pair.index(after: eq)...])
            guard EnvVariable.isValidKey(key) else {
                throw VSPError.usage("“\(key)” isn't a valid name: letters, digits, _ . - and not starting with a digit.")
            }
            if value == "-" {
                guard !usedInput else { throw VSPError.usage("Only one value can come from standard input.") }
                usedInput = true
                value = String(decoding: console.readInput(), as: UTF8.self)
                if value.hasSuffix("\r\n") { value.removeLast() } else if value.hasSuffix("\n") { value.removeLast() }
            }
            variables.append(Control.Variable(key: key, value: value, secret: secret))
        }
        let params = try envParams(a.positional[0])
        let result = try await call(.envSet, Control.Params(vault: params.vault, item: params.item, variables: variables))
        if a.flag("json") {
            struct Out: Encodable { var item: Control.ItemRow?; var keys: [String] }
            try printJSON(Out(item: result.item?.row, keys: variables.map(\.key)))
            return ExitCode.ok
        }
        let title = result.item?.row.title ?? a.positional[0]
        console.line("Updated \(variables.map(\.key).joined(separator: ", ")) in “\(title)”.")
        return ExitCode.ok
    }

    private func envGenerate(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: ["kind", "length"], flags: ["print", "json"])
        try a.expect(1...2, "vsp env generate [<vault>/<item>] KEY [--kind K] [--length N] [--print] [--json]")
        let key = a.positional[a.positional.count - 1]
        let locator = a.positional.count == 2 ? a.positional[0] : nil
        guard EnvVariable.isValidKey(key) else { throw VSPError.usage("“\(key)” isn't a valid name.") }
        let kind = try Self.kind(a.value("kind"))
        let value = kind.generate(length: try a.int("length"))
        let params = try envParams(locator)
        let result = try await call(.envSet, Control.Params(vault: params.vault, item: params.item,
                                                            variables: [Control.Variable(key: key, value: value, secret: true)]))
        let row = result.item?.row
        if a.flag("json") {
            struct Out: Encodable { var item: Control.ItemRow?; var key: String; var kind: String; var reference: String?; var value: String? }
            try printJSON(Out(item: row, key: key, kind: kind.rawValue,
                              reference: row.map { SecretReference(vault: $0.vault, item: $0.title, field: key).description },
                              value: a.flag("print") ? value : nil))
            return ExitCode.ok
        }
        if a.flag("print") { console.line(value) } else {
            console.line("Saved a new \(kind.rawValue) as \(key) in “\(row?.title ?? locator ?? "the linked item")”.")
            if let row { console.line("Reference: \(SecretReference(vault: row.vault, item: row.title, field: key))") }
        }
        return ExitCode.ok
    }

    /// Writes the values to a real .env file, for tools that can't use `vsp run`. Refuses a path git would
    /// commit.
    private func envWrite(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: ["path"], flags: ["force", "add-gitignore", "json"])
        try a.expect(0...1, "vsp env write [<vault>/<item>] [--path .env] [--force] [--add-gitignore] [--json]")
        let params = try envParams(a.positional.first)
        let path = a.value("path") ?? ".env"
        let url = console.path(path)
        if FileManager.default.fileExists(atPath: url.path), !a.flag("force") {
            throw VSPError.failed("\(path) already exists. Add --force to replace it.")
        }
        var gitignoreUpdated = false
        switch Git.ignoreStatus(url) {
        case .notRepository, .ignored: break
        case .tracked:
            throw VSPError.failed("\(path) is tracked by git, so its values would be committed. Pick another --path.")
        case .notIgnored:
            guard a.flag("add-gitignore") else {
                throw VSPError.failed("git doesn't ignore \(path), so its values could be committed. Add it to .gitignore, or run again with --add-gitignore.")
            }
            try Git.addToGitignore(url)
            gitignoreUpdated = true
            console.err("Added \(url.lastPathComponent) to \(url.deletingLastPathComponent().appending(path: ".gitignore").path).\n")
        }
        let detail = try await envItem(params)
        let variables = detail.variables ?? []
        let body = DotEnv.write(variables.map { (key: $0.key, value: $0.value) }, header: [
            "From “\(detail.row.title)” in VaultSpec Pass (\(detail.row.vault)). Don't commit this file.",
        ])
        try SecretFile.write(body, to: url)
        if a.flag("json") {
            struct Out: Encodable { var item: Control.ItemRow; var path: String; var keys: [String]; var gitignoreUpdated: Bool }
            try printJSON(Out(item: detail.row, path: url.path, keys: variables.map(\.key), gitignoreUpdated: gitignoreUpdated))
            return ExitCode.ok
        }
        console.line("Wrote \(variables.count) variable\(variables.count == 1 ? "" : "s") to \(path) (readable only by you).")
        return ExitCode.ok
    }
}

enum Git {
    enum IgnoreStatus: Equatable { case notRepository, ignored, notIgnored, tracked }

    static func ignoreStatus(_ url: URL) -> IgnoreStatus {
        let dir = url.deletingLastPathComponent().path
        guard run(["-C", dir, "rev-parse", "--is-inside-work-tree"]) == 0 else { return .notRepository }
        if run(["-C", dir, "ls-files", "--error-unmatch", "--", url.lastPathComponent]) == 0 { return .tracked }
        return run(["-C", dir, "check-ignore", "-q", "--", url.lastPathComponent]) == 0 ? .ignored : .notIgnored
    }

    static func addToGitignore(_ url: URL) throws {
        let ignore = url.deletingLastPathComponent().appending(path: ".gitignore")
        var text = (try? String(contentsOf: ignore, encoding: .utf8)) ?? ""
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += "/\(url.lastPathComponent)\n"
        do { try text.write(to: ignore, atomically: true, encoding: .utf8) } catch {
            throw VSPError.failed("Can't update \(ignore.path): \(error.localizedDescription)")
        }
    }

    @discardableResult
    static func run(_ args: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
#endif
