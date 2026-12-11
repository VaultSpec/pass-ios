import Foundation

extension Control {
    /// What an MCP tool asks the app for.
    public nonisolated struct AgentParams: Codable, Sendable, Equatable {
        /// The agent's stated reason: shown as a quote, never used to decide anything.
        public var reason: String?
        public var keys: [String]?
        public var key: String?
        public var kind: String?
        public var length: Int?
        public var replace: Bool?
        /// For create_env: keys to generate.
        public var generate: [String: String]?
        /// For run and file writes: what vsp will do with the values, shown in the prompt.
        public var purpose: Purpose?
        public var detail: String?
        public enum Purpose: String, Codable, Sendable { case read, file, run }
        public init(reason: String? = nil, keys: [String]? = nil, key: String? = nil, kind: String? = nil, length: Int? = nil,
                    replace: Bool? = nil, generate: [String: String]? = nil, purpose: Purpose? = nil, detail: String? = nil) {
            self.reason = reason; self.keys = keys; self.key = key; self.kind = kind; self.length = length
            self.replace = replace; self.generate = generate; self.purpose = purpose; self.detail = detail
        }
    }

    public nonisolated struct AgentItem: Codable, Sendable, Equatable {
        public var ref: String
        public var title: String
        public var vault: String
        public var type: String
        public var fields: [String]
        public var access: String
    }
}

/// What an agent's request would touch: the facts for the prompt, the grant check and the log.
public nonisolated struct AgentPlan: Sendable, Equatable {
    public struct Target: Sendable, Equatable {
        /// What approvals are kept by: an item ID, or "new:<vault>" for a new item.
        public let key: String
        public let name: String
        public let vault: String
        public let fields: [String]
        public let approval: AgentApproval
    }
    public let verb: String
    public let targets: [Target]
    public let write: Bool
    /// Asks whatever was approved before.
    public let alwaysAsks: Bool
    /// Needs no approval: names or public keys only.
    public let free: Bool

    /// The prompt: facts first, then the agent's words as a quote. Reads after "VaultSpec Pass wants to ".
    public func prompt(client: AgentClient, reason: String?, detail: String?) -> String {
        let what = targets.map { target in
            let names = target.fields.prefix(3).map { Self.clean($0, 40) }.joined(separator: ", ")
            let more = target.fields.count > 3 ? " and \(target.fields.count - 3) more" : ""
            return "\(names.isEmpty ? "" : "\(names)\(more) in ")“\(Self.clean(target.name, 50))” (\(Self.clean(target.vault, 30)))"
        }.joined(separator: "; ")
        var text = "let \(Self.clean(client.name, 40))\(client.verified ? "" : " (not a verified app)") \(verb) \(what)"
        if let detail, !detail.isEmpty { text += ": \(Self.clean(detail, 200))" }
        if let reason, !reason.isEmpty { text += ".\n\nThe agent says: “\(Self.clean(reason, 140))”" }
        return text
    }

    /// One line, no control or direction-changing characters, no quotes that could end ours early.
    public static func clean(_ text: String, _ limit: Int) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse: out.append(" ")
            default: out.append("“”\"".unicodeScalars.contains(scalar) ? "'" : scalar)
            }
        }
        let line = String(out).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}

/// Answers agent requests from what the client may see. Plans first (for the prompt), then, after approval,
/// is asked again against the vault as it is by then.
public nonisolated struct AgentData: Sendable {
    public let state: AgentState
    public let client: AgentClient
    public let data: ControlData

    public init(state: AgentState, client: AgentClient, data: ControlData) {
        self.state = state
        self.client = client
        self.data = state.visible(data, to: client)
    }

    /// Values that never leave Pass this way, whatever the grant: SSH private keys and one-time-code setups.
    static func withheld(_ item: Item, field: String) -> Bool {
        let p = item.payload
        if p.type == .sshKey { return field != "public_key" }
        if let spec = p.type.fields.first(where: { $0.key == field }) { return spec.kind == .totp }
        return p.customFields.contains { ($0.label == field || $0.id == field) && $0.kind == .totp }
    }

    private func grant(_ item: Item, write: Bool) throws(Control.Failure) -> AgentGrant {
        guard let grant = state.grant(for: item, client) else { throw Control.Failure(.notFound, "No item like that is shared with this agent.") }
        guard !write || grant.write else {
            throw Control.Failure(.readOnly, "Agents can only read “\(item.payload.displayTitle)”. Allow changes in Pass ▸ Settings ▸ Developer.")
        }
        return grant
    }

    private func target(_ item: Item, _ fields: [String], write: Bool) throws(Control.Failure) -> AgentPlan.Target {
        let grant = try grant(item, write: write)
        return AgentPlan.Target(key: item.id, name: item.payload.displayTitle, vault: vaultName(item.vaultID), fields: fields,
                                approval: state.approval(grant))
    }

    private func vaultName(_ id: String) -> String { data.vaults.first { $0.id == id }?.name ?? id }

    private func item(_ params: Control.Params) throws(Control.Failure) -> Item {
        guard let name = params.item else { throw Control.Failure(.invalid, "Name an item: vs://vault/item.") }
        return try data.item(vault: params.vault, item: name)
    }

    private func environment(_ params: Control.Params) throws(Control.Failure) -> Item {
        let item = try item(params)
        guard item.payload.type == .environment else {
            throw Control.Failure(.invalid, "“\(item.payload.displayTitle)” isn't an Environment item. Use get_secret for it.")
        }
        return item
    }

    public var list: [Control.AgentItem] {
        data.items.map { item in
            let p = item.payload
            var names = p.type == .environment ? p.variables.map(\.key) : []
            names += p.filledFields.map(\.0.key) + p.customFields.map { $0.label.isEmpty ? $0.id : $0.label }
            if !p.notes.isEmpty { names.append("notes") }
            let base = SecretReference(vault: vaultName(item.vaultID), item: p.title, field: "x").description
            return Control.AgentItem(ref: String(base.dropLast(2)), title: p.displayTitle, vault: vaultName(item.vaultID),
                                     type: p.typeWire.isEmpty ? "item" : p.typeWire,
                                     fields: names.filter { !Self.withheld(item, field: $0) },
                                     access: state.grant(for: item, client)?.write == true ? "read-write" : "read")
        }
        .sorted { ($0.vault, $0.title.lowercased()) < ($1.vault, $1.title.lowercased()) }
    }

    /// Exactly the items the references name, with the fields. Withheld fields are refused here.
    private func locate(_ refs: [String]) throws(Control.Failure) -> [(item: Item, field: String, ref: String, value: SecretReference.Resolved)] {
        var out: [(Item, String, String, SecretReference.Resolved)] = []
        for text in refs {
            let found: SecretReference.Resolved
            do {
                found = try SecretReference(parsing: text).resolve(vaults: data.vaults.map { .init(id: $0.id, name: $0.name) },
                                                                  items: data.items.map { .init(id: $0.id, vaultID: $0.vaultID, payload: $0.payload) })
            } catch let error as SecretReference.ResolveError {
                throw ControlData.failure(error)
            } catch {
                throw Control.Failure(.invalid, "“\(text)” isn't a reference like vs://vault/item/field.")
            }
            guard let item = data.items.first(where: { $0.id == found.itemID }) else { throw Control.Failure(.notFound, "No such item.") }
            // Checked by the name the field resolved to, and against the stored seed, however it was asked for.
            guard !Self.withheld(item, field: found.fieldName), found.value != item.payload.oneTimeSetup else {
                throw Control.Failure(.notAllowed, "Pass never gives agents SSH private keys or one-time code setups. Use ssh_public_key or get_totp.")
            }
            out.append((item, found.fieldName, text, found))
        }
        return out
    }

    // MARK: Planning

    public func plan(_ method: Control.Method, _ params: Control.Params) throws(Control.Failure) -> AgentPlan {
        let agent = params.agent ?? .init()
        func plan(_ verb: String, _ targets: [AgentPlan.Target], write: Bool = false, always: Bool = false, free: Bool = false) -> AgentPlan {
            AgentPlan(verb: verb, targets: targets, write: write, alwaysAsks: always, free: free)
        }
        switch method {
        case .agentList:
            return plan("list", [], free: true)
        case .agentGetEnv:
            let item = try environment(params)
            let keys = try Self.keys(item, agent.keys)
            let verb = agent.purpose == .file ? "write to a file" : "read"
            return plan(verb, [try target(item, keys, write: false)])
        case .agentResolve:
            let refs = params.refs ?? []
            guard !refs.isEmpty else { throw Control.Failure(.invalid, "Give at least one reference.") }
            var order: [String] = [], byItem: [String: (Item, [String])] = [:]
            for found in try locate(refs) {
                if byItem[found.item.id] == nil { order.append(found.item.id); byItem[found.item.id] = (found.item, []) }
                byItem[found.item.id]!.1.append(found.field)
            }
            var targets: [AgentPlan.Target] = []
            for id in order { targets.append(try target(byItem[id]!.0, byItem[id]!.1, write: false)) }
            let run = agent.purpose == .run
            return plan(run ? "run a command with" : "read", targets, always: run)
        case .agentTOTP:
            let item = try item(params)
            _ = try data.totp(params)
            return plan("get a one-time code for", [try target(item, [], write: false)], always: true)
        case .agentSSHKey:
            let item = try item(params)
            guard item.payload.type == .sshKey else { throw Control.Failure(.invalid, "That isn't an SSH key.") }
            return plan("read the public key of", [try target(item, [], write: false)], free: true)
        case .agentSet:
            let (item, _) = try data.envSet(params)
            return plan("change", [try target(item, (params.variables ?? []).map(\.key), write: true)], write: true)
        case .agentGenerate:
            let item = try environment(params)
            let keys = try Self.generatedKeys(agent)
            let taken = keys.filter { item.payload.variable($0) != nil }
            guard taken.isEmpty || agent.replace == true else {
                throw Control.Failure(.invalid, "\(taken.joined(separator: ", ")) already has a value. Pass replace: true to replace it.")
            }
            _ = try data.envSet(Control.Params(vault: item.vaultID, item: item.id, variables: keys.map { .init(key: $0, value: "x") }))
            return plan(taken.isEmpty ? "generate" : "replace", [try target(item, keys, write: true)], write: true)
        case .agentDeleteKey:
            let item = try environment(params)
            let key = agent.key ?? ""
            _ = try Self.keys(item, [key])
            _ = try data.envSet(Control.Params(vault: item.vaultID, item: item.id, variables: [.init(key: key, value: "x")]))
            return plan("delete", [try target(item, [key], write: true)], write: true, always: true)
        case .agentCreate:
            guard let name = params.vault else { throw Control.Failure(.invalid, "Name the vault to create it in.") }
            let vault = try data.vault(name)
            guard let grant = state.grant(forVault: vault.id, client), grant.write else {
                throw Control.Failure(.readOnly, "Agents can't add items to “\(vault.name)”. Allow it in Pass ▸ Settings ▸ Developer.")
            }
            // Checked against what's visible; `create` checks titles against everything in the vault.
            let keys = (agent.generate ?? [:]).keys.sorted()
            let dry = try data.envCreate(Control.Params(vault: vault.id, variables: keys.map { .init(key: $0, value: "x") }, title: params.title,
                                                        project: params.project, stage: params.stage))
            for kind in (agent.generate ?? [:]).values { _ = try Self.kind(kind) }
            return plan("create", [.init(key: "new:\(vault.id)", name: dry.payload.title, vault: vault.name, fields: keys,
                                         approval: state.approval(grant))], write: true)
        default:
            throw Control.Failure(.notAllowed, "Agents can't do that.")
        }
    }

    private static func keys(_ item: Item, _ wanted: [String]?) throws(Control.Failure) -> [String] {
        let all = item.payload.variables.map(\.key)
        guard let wanted, !wanted.isEmpty else { return all }
        let missing = wanted.filter { !all.contains($0) }
        guard missing.isEmpty else { throw Control.Failure(.notFound, "“\(item.payload.displayTitle)” has no \(missing.joined(separator: ", ")).") }
        return all.filter(wanted.contains)
    }

    static let keyPairKinds: [String: SSHKeys.Algorithm] = [
        "ed25519": .ed25519, "ecdsa": .ecdsaP256, "ecdsa-p384": .ecdsaP384, "ecdsa-p521": .ecdsaP521, "rsa": .rsa4096,
    ]

    private static func kind(_ name: String?) throws(Control.Failure) -> SecretKind {
        guard let kind = SecretKind(rawValue: (name ?? "password").lowercased()) else {
            throw Control.Failure(.invalid, "Unknown kind. Use \((SecretKind.allCases.map(\.rawValue) + keyPairKinds.keys.sorted()).joined(separator: ", ")).")
        }
        return kind
    }

    /// A key pair also stores its public key, under KEY_PUBLIC.
    private static func generatedKeys(_ agent: Control.AgentParams) throws(Control.Failure) -> [String] {
        guard let key = agent.key, EnvVariable.isValidKey(key) else { throw Control.Failure(.invalid, "Give a valid key name.") }
        if let kind = agent.kind?.lowercased(), keyPairKinds[kind] != nil { return [key, key + "_PUBLIC"] }
        _ = try kind(agent.kind)
        return [key]
    }

    // MARK: Answering (after approval)

    public enum Outcome: Sendable {
        case result(Control.Result)
        /// Save this, then return the result with the saved item.
        case save(existing: Item?, vaultID: String, payload: ItemPayload, result: Control.Result)
    }

    /// `everything` is the whole vault, only for rules that must hold across it (duplicate titles).
    public func perform(_ method: Control.Method, _ params: Control.Params, everything: ControlData) throws(Control.Failure) -> Outcome {
        _ = try plan(method, params)
        let agent = params.agent ?? .init()
        switch method {
        case .agentList:
            let query = params.query?.lowercased() ?? ""
            return .result(.init(agentItems: list.filter { item in
                query.isEmpty || ([item.title, item.vault, item.type] + item.fields).contains { $0.lowercased().contains(query) }
            }))
        case .agentGetEnv:
            let item = try environment(params)
            let keys = try Self.keys(item, agent.keys)
            return .result(.init(variables: keys.compactMap { key in
                item.payload.variable(key).map { .init(key: key, value: $0.value, secret: $0.secret) }
            }))
        case .agentResolve:
            return .result(.init(resolved: try locate(params.refs ?? []).map { .init(ref: $0.ref, value: $0.value.value, secret: $0.value.secret) }))
        case .agentTOTP:
            return .result(.init(totp: try data.totp(params)))
        case .agentSSHKey:
            let item = try item(params)
            return .result(.init(sshKeys: data.sshKeys.filter { $0.row.id == item.id }))
        case .agentSet:
            let (existing, payload) = try data.envSet(params)
            return .save(existing: existing, vaultID: existing.vaultID, payload: payload, result: .init())
        case .agentGenerate:
            let item = try environment(params)
            let keys = try Self.generatedKeys(agent)
            var values: [Control.Variable]
            if let algorithm = agent.kind.flatMap({ Self.keyPairKinds[$0.lowercased()] }) {
                guard let pair = try? SSHKeys.generate(algorithm, comment: item.payload.displayTitle) else {
                    throw Control.Failure(.failed, "Couldn't generate the key.")
                }
                values = [.init(key: keys[0], value: pair.privateKey, secret: true), .init(key: keys[1], value: pair.publicKey, secret: false)]
            } else {
                values = [.init(key: keys[0], value: try Self.kind(agent.kind).generate(length: agent.length), secret: true)]
            }
            let (existing, payload) = try data.envSet(Control.Params(vault: item.vaultID, item: item.id, variables: values))
            return .save(existing: existing, vaultID: existing.vaultID, payload: payload, result: .init(variables: values))
        case .agentDeleteKey:
            let item = try environment(params)
            var payload = item.payload
            payload.variables = payload.variables.filter { $0.key != agent.key }
            return .save(existing: item, vaultID: item.vaultID, payload: payload, result: .init())
        case .agentCreate:
            let vault = try data.vault(params.vault ?? "")
            var values: [Control.Variable] = []
            for (key, kind) in (agent.generate ?? [:]).sorted(by: { $0.key < $1.key }) {
                values.append(.init(key: key, value: try Self.kind(kind).generate(), secret: true))
            }
            let (id, payload) = try everything.envCreate(Control.Params(vault: vault.id, variables: values, title: params.title,
                                                                       project: params.project, stage: params.stage))
            return .save(existing: nil, vaultID: id, payload: payload, result: .init(variables: values))
        default:
            throw Control.Failure(.notAllowed, "Agents can't do that.")
        }
    }
}
