#if os(macOS)
import Foundation
import PassCore

/// `vsp item create/edit/delete/types`, `vsp ssh`, `vsp git signing` and `vsp completion`.
extension VSPCommand {
    // MARK: Items

    /// `KEY=VALUE` arguments. A value of `-` is read from standard input (once), which keeps it out of shell history.
    func assignments(_ args: some Sequence<String>) throws -> [String: String] {
        var out: [String: String] = [:]
        var usedInput = false
        for pair in args {
            guard let eq = pair.firstIndex(of: "="), eq != pair.startIndex else { throw VSPError.usage("“\(pair)” isn't KEY=VALUE.") }
            let key = String(pair[..<eq])
            var value = String(pair[pair.index(after: eq)...])
            if value == "-" {
                guard !usedInput else { throw VSPError.usage("Only one value can come from standard input.") }
                usedInput = true
                value = String(decoding: console.readInput(), as: UTF8.self)
                if value.hasSuffix("\r\n") { value.removeLast() } else if value.hasSuffix("\n") { value.removeLast() }
            }
            guard out[key] == nil else { throw VSPError.usage("\(key) is given twice.") }
            out[key] = value
        }
        return out
    }

    /// A reminder when a secret was typed on the command line.
    private func warnAboutHistory(_ fields: [String: String], type: ItemType?, raw: [String]) {
        let secretKeys = Set((type?.fields ?? []).filter(\.kind.secret).map(\.key))
        let typed = raw.compactMap { pair -> String? in
            guard let eq = pair.firstIndex(of: "=") else { return nil }
            let key = String(pair[..<eq])
            return secretKeys.contains(key) && pair[pair.index(after: eq)...] != "-" && !(fields[key] ?? "").isEmpty ? key : nil
        }
        if let key = typed.first {
            console.warn("\(key) is now in your shell history. Next time use \(key)=- and type or pipe it in.")
        }
    }

    func itemCreate(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: ["type", "title", "vault", "url"], flags: ["json"])
        guard let typeName = a.value("type") else {
            throw VSPError.usage("Usage: vsp item create --type T --title X [--vault V] [--url U]… [KEY=VALUE…]. See vsp item types.")
        }
        let fields = try assignments(a.positional)
        let urls = a.values("url")
        let result = try await call(.itemCreate, Control.Params(vault: a.value("vault"), type: typeName, title: a.value("title"),
                                                                fields: fields, urls: urls.isEmpty ? nil : urls))
        guard let detail = result.item else { throw VSPError.failed("VaultSpec Pass didn't return the new item.") }
        warnAboutHistory(fields, type: ItemType.of(detail.row.type), raw: a.positional)
        if a.flag("json") { try printJSON(detail.row); return ExitCode.ok }
        console.line("Added “\(detail.row.title)” (\(detail.row.type)) to \(detail.row.vault). ID: \(detail.row.id)")
        return ExitCode.ok
    }

    func itemEdit(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: ["title", "url"], flags: ["json", "clear-urls"])
        guard let locator = a.positional.first else {
            throw VSPError.usage("Usage: vsp item edit <vault>/<item> [--title X] [--url U]… [--clear-urls] [KEY=VALUE…]")
        }
        let fields = try assignments(a.positional.dropFirst())
        var urls: [String]? = a.values("url")
        if urls?.isEmpty == true { urls = a.flag("clear-urls") ? [] : nil }
        let target = try ItemLocator(locator).params
        let result = try await call(.itemEdit, Control.Params(vault: target.vault, item: target.item, title: a.value("title"),
                                                              fields: fields.isEmpty ? nil : fields, urls: urls))
        guard let detail = result.item else { throw VSPError.failed("VaultSpec Pass didn't return the item.") }
        warnAboutHistory(fields, type: ItemType.of(detail.row.type), raw: Array(a.positional.dropFirst()))
        if a.flag("json") { try printJSON(detail.row); return ExitCode.ok }
        let changed = fields.keys.sorted() + (a.value("title") == nil ? [] : ["title"]) + (urls == nil ? [] : ["websites"])
        console.line("Updated \(changed.joined(separator: ", ")) in “\(detail.row.title)”.")
        return ExitCode.ok
    }

    func itemDelete(_ args: [String]) async throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: ["json"])
        try a.expect(1...1, "vsp item delete <vault>/<item>")
        guard let row = try await call(.itemDelete, try ItemLocator(a.positional[0]).params).deleted else {
            throw VSPError.failed("VaultSpec Pass didn't confirm the deletion.")
        }
        if a.flag("json") { try printJSON(row); return ExitCode.ok }
        console.line("Deleted “\(row.title)” from \(row.vault).")
        return ExitCode.ok
    }

    func itemTypes(_ args: [String]) throws -> Int32 {
        struct FieldOut: Encodable { var key: String; var label: String; var secret: Bool }
        struct TypeOut: Encodable { var type: String; var name: String; var fields: [FieldOut] }
        func out(_ type: ItemType) -> TypeOut {
            TypeOut(type: type.wire, name: type.label, fields: type.fields.map { FieldOut(key: $0.key, label: $0.label, secret: $0.kind.secret) }
                + [FieldOut(key: "notes", label: "Notes", secret: false)])
        }
        let a = try Arguments(args, valued: [], flags: ["json"])
        try a.expect(0...1, "vsp item types [TYPE] [--json]")
        if let name = a.positional.first?.lowercased() {
            guard let type = ItemType.creatable.first(where: { $0.wire == name || $0.label.lowercased() == name }) else {
                throw VSPError.usage("Unknown type “\(name)”. See vsp item types.")
            }
            if a.flag("json") { try printJSON(out(type)); return ExitCode.ok }
            console.line("\(type.label) (\(type.wire))")
            var rows = type.fields.map { [$0.key, $0.label, $0.kind.secret ? "hidden" : ""] }
            rows.append(["notes", "Notes", ""])
            if type == .login { rows.append(["--url", "Website (repeat for more)", ""]) }
            if type == .environment { rows.append(["", "Variables: use vsp env set", ""]) }
            table(["FIELD", "LABEL", ""], rows)
        } else if a.flag("json") {
            try printJSON(ItemType.creatable.map(out))
        } else {
            table(["TYPE", "NAME", "FIELDS"], ItemType.creatable.map { type in
                [type.wire, type.label, type.fields.map(\.key).joined(separator: " ")]
            })
        }
        return ExitCode.ok
    }

    // MARK: SSH

    func ssh(_ args: [String]) async throws -> Int32 {
        guard let sub = args.first, ["list", "ls"].contains(sub) else { throw VSPError.usage("vsp ssh list [--json]") }
        let a = try Arguments(Array(args.dropFirst()), valued: [], flags: ["json"])
        try a.expect(0...0, "vsp ssh list [--json]")
        let keys = try await call(.sshKeys).sshKeys ?? []
        if a.flag("json") { try printJSON(keys); return ExitCode.ok }
        if keys.isEmpty { console.line("No SSH keys in your vault yet. Add an SSH Key item in Pass."); return ExitCode.ok }
        table(["VAULT", "TITLE", "TYPE", "FINGERPRINT"], keys.map { [$0.row.vault, $0.row.title, $0.keyType, $0.fingerprint] })
        return ExitCode.ok
    }

    // MARK: Git signing

    func git(_ args: [String]) async throws -> Int32 {
        guard args.first == "signing" else { throw VSPError.usage("vsp git signing status|setup|off") }
        var rest = Array(args.dropFirst())
        if rest.first?.hasPrefix("-") == true { rest.insert("status", at: 0) }
        struct Out: Encodable { var enabled: Bool; var signsTags: Bool; var publicKey: String?; var fingerprint: String?; var otherSetup: String? }
        func printStatus() throws {
            let status = try signing.status()
            try printJSON(Out(enabled: status.enabled, signsTags: status.signsTags, publicKey: status.publicKey,
                              fingerprint: status.publicKey.flatMap(SSHKeys.fingerprint), otherSetup: status.otherSetup))
        }
        switch rest.first ?? "status" {
        case "status":
            let a = try Arguments(Array(rest.dropFirst()), valued: [], flags: ["json"])
            if a.flag("json") { try printStatus(); return ExitCode.ok }
            let status = try signing.status()
            if status.enabled {
                console.line("Git signs \(status.signsTags ? "commits and tags" : "commits") with your key from VaultSpec Pass.")
                if let key = status.publicKey, let fingerprint = SSHKeys.fingerprint(key) { console.line("Key: \(fingerprint)") }
            } else {
                console.line(status.otherSetup ?? "Git doesn't sign commits with VaultSpec Pass. Turn it on with: vsp git signing setup")
            }
            return ExitCode.ok
        case "setup", "on":
            let a = try Arguments(Array(rest.dropFirst()), valued: ["key"], flags: ["tags", "json"])
            try a.expect(0...0, "vsp git signing setup [--key NAME] [--tags] [--json]")
            let keys = try await call(.sshKeys).sshKeys ?? []
            let key = try Self.pick(keys, a.value("key"))
            try signing.enable(publicKey: key.publicKey, signTags: a.flag("tags"))
            if !a.flag("json") { console.line("Git now signs \(a.flag("tags") ? "commits and tags" : "commits") with “\(key.row.title)” (\(key.fingerprint)).") }
            if !FileManager.default.fileExists(atPath: signing.socketPath) {
                console.warn("The SSH agent isn't on yet, so signing will fail. Turn it on in Pass ▸ Settings ▸ Developer.")
            }
            if a.flag("json") { try printStatus(); return ExitCode.ok }
            console.line("Upload the public key to GitHub as a signing key so commits show as Verified.")
            return ExitCode.ok
        case "off":
            let a = try Arguments(Array(rest.dropFirst()), valued: [], flags: ["json"])
            try signing.disable()
            if a.flag("json") { try printStatus(); return ExitCode.ok }
            console.line("Git no longer signs with VaultSpec Pass. Any earlier signing setup is back.")
            return ExitCode.ok
        default:
            throw VSPError.usage("vsp git signing status|setup|off")
        }
    }

    static func pick(_ keys: [Control.SSHKeyRow], _ name: String?) throws -> Control.SSHKeyRow {
        guard !keys.isEmpty else { throw VSPError.failed("There are no SSH keys in your vault. Add an SSH Key item in Pass first.") }
        if let name {
            let matches = keys.filter {
                $0.row.id == name || $0.fingerprint == name || $0.row.title.compare(name, options: .caseInsensitive) == .orderedSame
                    || "\($0.row.vault)/\($0.row.title)".compare(name, options: .caseInsensitive) == .orderedSame
            }
            guard matches.count == 1 else {
                throw VSPError.failed(matches.isEmpty ? "No SSH key “\(name)”. See vsp ssh list."
                                                      : "More than one key is named “\(name)”. Use Vault/Title or the ID.")
            }
            return matches[0]
        }
        guard keys.count == 1 else {
            let names = keys.map { "  \($0.row.vault)/\($0.row.title)" }.joined(separator: "\n")
            throw VSPError.usage("Choose a key with --key:\n\(names)")
        }
        return keys[0]
    }

    // MARK: Completions

    /// Commands and their subcommands, for completions.
    static let commandTree: [(String, [String])] = [
        ("signin", []), ("signout", []), ("status", []), ("read", []), ("run", []), ("inject", []),
        ("item", ["list", "get", "create", "edit", "delete", "types"]), ("totp", []), ("generate", []),
        ("env", ["import", "link", "get", "set", "generate", "write"]), ("ssh", ["list"]), ("mcp", []), ("scan", []), ("git", ["signing"]),
        ("completion", ["zsh", "bash", "fish"]), ("help", []), ("version", []),
    ]

    func completion(_ args: [String]) throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: [])
        try a.expect(1...1, "vsp completion zsh|bash|fish")
        guard let script = Self.completionScript(a.positional[0]) else { throw VSPError.usage("Shells: zsh, bash, fish.") }
        console.out(script)
        return ExitCode.ok
    }

    static func completionScript(_ shell: String) -> String? {
        let commands = commandTree.map(\.0).joined(separator: " ")
        let kinds = SecretKind.allCases.map(\.rawValue).joined(separator: " ")
        let types = ItemType.creatable.map(\.wire).joined(separator: " ")
        switch shell {
        case "bash":
            let cases = commandTree.filter { !$0.1.isEmpty }.map { "        \($0.0)) words=\"\($0.1.joined(separator: " "))\" ;;" }
                .joined(separator: "\n")
            return """
            # vsp completions for bash. Add to ~/.bashrc: eval "$(vsp completion bash)"
            _vsp() {
                local cur prev words
                cur="${COMP_WORDS[COMP_CWORD]}"
                prev="${COMP_WORDS[COMP_CWORD-1]}"
                case "$prev" in
                    --kind) COMPREPLY=($(compgen -W "\(kinds)" -- "$cur")); return ;;
                    --type) COMPREPLY=($(compgen -W "\(types)" -- "$cur")); return ;;
                    --env-file|-i|-o|--in-file|--out-file|--path|--refs-out) COMPREPLY=($(compgen -f -- "$cur")); return ;;
                esac
                if [ "$COMP_CWORD" -eq 1 ]; then
                    COMPREPLY=($(compgen -W "\(commands)" -- "$cur")); return
                fi
                if [ "$COMP_CWORD" -eq 2 ]; then
                    case "${COMP_WORDS[1]}" in
            \(cases)
                        *) words="" ;;
                    esac
                    COMPREPLY=($(compgen -W "$words" -- "$cur"))
                fi
            }
            complete -o default -F _vsp vsp

            """
        case "zsh":
            let cases = commandTree.filter { !$0.1.isEmpty }.map { "        \($0.0)) _values 'subcommand' \($0.1.joined(separator: " ")) ;;" }
                .joined(separator: "\n")
            return """
            #compdef vsp
            # vsp completions for zsh. Save as _vsp in a folder on your $fpath, or: source <(vsp completion zsh)
            _vsp() {
              case $words[CURRENT-1] in
                --kind) _values 'kind' \(kinds); return ;;
                --type) _values 'type' \(types); return ;;
                --env-file|-i|-o|--in-file|--out-file|--path|--refs-out) _files; return ;;
              esac
              if (( CURRENT == 2 )); then
                _values 'command' \(commands)
              elif (( CURRENT == 3 )); then
                case $words[2] in
            \(cases)
                  *) _files ;;
                esac
              else
                _files
              fi
            }
            if [[ $zsh_eval_context[-1] == loadautofunc ]]; then _vsp "$@"; else compdef _vsp vsp; fi

            """
        case "fish":
            var lines = ["# vsp completions for fish. Save as ~/.config/fish/completions/vsp.fish",
                         "complete -c vsp -f"]
            for (command, subs) in commandTree {
                lines.append("complete -c vsp -n '__fish_use_subcommand' -a \(command)")
                for sub in subs { lines.append("complete -c vsp -n '__fish_seen_subcommand_from \(command)' -a \(sub)") }
            }
            lines.append("complete -c vsp -l kind -x -a '\(kinds)'")
            lines.append("complete -c vsp -l type -x -a '\(types)'")
            lines.append("complete -c vsp -l env-file -r -F")
            return lines.joined(separator: "\n") + "\n"
        default:
            return nil
        }
    }
}
#endif
