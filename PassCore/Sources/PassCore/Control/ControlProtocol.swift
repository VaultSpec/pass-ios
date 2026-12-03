import Foundation

/// How `vsp` talks to the Mac app: one JSON object per line over `~/.vaultspec/control.sock`, a request and
/// then its response. Only the app's own `vsp` may connect (checked by the app), and nothing here goes over
/// a network. Values travel only in responses to an approved session.
public nonisolated enum Control {
    public static let socketPath = URL.homeDirectory.appending(path: ".vaultspec/control.sock").path

    public enum Method: String, Codable, Sendable {
        /// Signed in, unlocked, and whether this terminal has an approved session. Needs no approval.
        case status
        /// Asks for approval now (Touch ID), so later commands don't.
        case signin
        /// Ends this terminal's session.
        case signout
        case vaults
        /// Items without values: id, vault, title, type, field names.
        case items
        /// One item with its values.
        case item
        /// Values for secret references.
        case resolve
        /// The current one-time code of an item.
        case totp
        /// Adds or updates variables of an Environment item.
        case envSet = "env_set"
        /// Makes a new Environment item.
        case envCreate = "env_create"
        /// Makes a new item of any type from `type`, `title` and `fields`.
        case itemCreate = "item_create"
        /// Changes fields of an item (an empty value clears one), its title or its websites.
        case itemEdit = "item_edit"
        /// Deletes an item. Always asks for approval, whatever the session.
        case itemDelete = "item_delete"
        /// SSH key items: public keys and fingerprints only.
        case sshKeys = "ssh_keys"

        // For `vsp mcp`. A connection that says agentHello may only use these from then on, and no other
        // connection may; what each may touch is decided by the app from the grants you've given.
        case agentHello = "agent_hello", agentList = "agent_list", agentGetEnv = "agent_get_env"
        case agentResolve = "agent_resolve", agentTOTP = "agent_totp", agentSSHKey = "agent_ssh_key"
        case agentSet = "agent_set", agentGenerate = "agent_generate", agentCreate = "agent_create"
        case agentDeleteKey = "agent_delete_key"

        // For the browser extension (`vsp` as its native-messaging host, or the Safari extension), as in
        // BrowserLink. A connection that uses one of these may use nothing else, and no other connection may.
        case browserHello = "browser_hello", browserPair = "browser_pair", browserUnlock = "browser_unlock"
        case browserStatus = "browser_status", browserWatch = "browser_watch", browserUnpair = "browser_unpair"

        public var isAgent: Bool { rawValue.hasPrefix("agent_") }
        public var isBrowser: Bool { rawValue.hasPrefix("browser_") }
    }

    /// Which kind of client a connection has become, decided by its first request and fixed from then on:
    /// agents (after agentHello) and browsers may only make their own requests, and nobody else may make them.
    public struct Connections: Sendable {
        public enum Kind: Sendable, Equatable { case terminal, agent, browser }
        private var kinds: [UUID: Kind] = [:]

        public init() {}

        public func kind(of connection: UUID) -> Kind? { kinds[connection] }

        /// Records what `connection` is and throws if `method` isn't allowed on it.
        public mutating func admit(_ method: Method, on connection: UUID) throws {
            let wanted: Kind = method.isBrowser ? .browser : method.isAgent ? .agent : .terminal
            switch kinds[connection] {
            case nil:
                // Only agentHello makes a connection an agent's; its other requests need that first.
                guard wanted != .agent || method == .agentHello else { throw Failure(.notAllowed, "That isn't allowed on this connection.") }
                kinds[connection] = wanted
            case .agent where method == .agentHello:
                break
            case let kind?:
                guard kind == wanted else {
                    throw Failure(.notAllowed, method == .agentHello ? "Too late to be an agent." : "That isn't allowed on this connection.")
                }
            }
        }

        public mutating func remove(_ connection: UUID) { kinds[connection] = nil }
    }

    public struct Request: Codable, Sendable {
        public var id: Int
        public var method: Method
        public var params: Params

        public init(id: Int, method: Method, params: Params = Params()) {
            self.id = id
            self.method = method
            self.params = params
        }
    }

    public struct Params: Codable, Sendable, Equatable {
        /// A vault ID or name.
        public var vault: String?
        /// An item ID or title.
        public var item: String?
        public var type: String?
        public var query: String?
        public var refs: [String]?
        public var variables: [Variable]?
        public var title: String?
        public var project: String?
        public var stage: String?
        /// Built-in field values by key (`username`, `password`, `notes`…), for item_create and item_edit.
        public var fields: [String: String]?
        /// Websites, replacing the item's list.
        public var urls: [String]?
        /// What the terminal ran (`vsp run -- npm start`), shown in approval prompts.
        public var command: String?
        public var cwd: String?
        public var agent: AgentParams?
        public var browser: BrowserLink.Params?

        public init(vault: String? = nil, item: String? = nil, type: String? = nil, query: String? = nil,
                    refs: [String]? = nil, variables: [Variable]? = nil, title: String? = nil, project: String? = nil,
                    stage: String? = nil, fields: [String: String]? = nil, urls: [String]? = nil,
                    command: String? = nil, cwd: String? = nil, agent: AgentParams? = nil, browser: BrowserLink.Params? = nil) {
            self.vault = vault; self.item = item; self.type = type; self.query = query; self.refs = refs
            self.variables = variables; self.title = title; self.project = project; self.stage = stage
            self.fields = fields; self.urls = urls
            self.command = command; self.cwd = cwd; self.agent = agent; self.browser = browser
        }
    }

    public struct Variable: Codable, Sendable, Equatable {
        public var key: String
        public var value: String
        public var secret: Bool?
        public init(key: String, value: String, secret: Bool? = nil) { self.key = key; self.value = value; self.secret = secret }
    }

    public struct Response: Codable, Sendable {
        public var id: Int
        public var result: Result?
        public var error: Failure?

        public init(id: Int, result: Result) { self.id = id; self.result = result; error = nil }
        public init(id: Int, error: Failure) { self.id = id; result = nil; self.error = error }
    }

    public struct Result: Codable, Sendable, Equatable {
        public var status: Status?
        public var vaults: [VaultRow]?
        public var items: [ItemRow]?
        public var item: ItemDetail?
        public var resolved: [Resolved]?
        public var totp: TOTP?
        public var sshKeys: [SSHKeyRow]?
        /// The row of an item that was deleted.
        public var deleted: ItemRow?
        public var agentItems: [AgentItem]?
        public var variables: [Variable]?
        public var browser: BrowserLink.Result?
        public init(status: Status? = nil, vaults: [VaultRow]? = nil, items: [ItemRow]? = nil, item: ItemDetail? = nil,
                    resolved: [Resolved]? = nil, totp: TOTP? = nil, sshKeys: [SSHKeyRow]? = nil, deleted: ItemRow? = nil,
                    agentItems: [AgentItem]? = nil, variables: [Variable]? = nil, browser: BrowserLink.Result? = nil) {
            self.agentItems = agentItems; self.variables = variables; self.browser = browser
            self.status = status; self.vaults = vaults; self.items = items; self.item = item
            self.resolved = resolved; self.totp = totp; self.sshKeys = sshKeys; self.deleted = deleted
        }
    }

    public struct Status: Codable, Sendable, Equatable {
        public var signedIn: Bool
        public var unlocked: Bool
        public var email: String?
        /// When this terminal's approval ends, if it has one.
        public var sessionExpires: Date?
        public init(signedIn: Bool, unlocked: Bool, email: String?, sessionExpires: Date?) {
            self.signedIn = signedIn; self.unlocked = unlocked; self.email = email; self.sessionExpires = sessionExpires
        }
    }

    public struct VaultRow: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var canEdit: Bool
        public init(id: String, name: String, canEdit: Bool) { self.id = id; self.name = name; self.canEdit = canEdit }
    }

    public struct ItemRow: Codable, Sendable, Equatable {
        public var id: String
        public var vaultID: String
        public var vault: String
        public var title: String
        public var type: String
        public var subtitle: String
        // Decoding "vault_id" looks for "vaultId".
        enum CodingKeys: String, CodingKey { case id, vaultID = "vaultId", vault, title, type, subtitle }
        public init(id: String, vaultID: String, vault: String, title: String, type: String, subtitle: String) {
            self.id = id; self.vaultID = vaultID; self.vault = vault; self.title = title; self.type = type; self.subtitle = subtitle
        }
    }

    public struct Field: Codable, Sendable, Equatable {
        /// What a reference uses: the built-in key, a variable's key, or a custom field's label.
        public var name: String
        public var label: String
        public var value: String
        public var secret: Bool
        public var kind: String
        public init(name: String, label: String, value: String, secret: Bool, kind: String) {
            self.name = name; self.label = label; self.value = value; self.secret = secret; self.kind = kind
        }
    }

    public struct ItemDetail: Codable, Sendable, Equatable {
        public var row: ItemRow
        public var fields: [Field]
        public var variables: [Variable]?
        public var urls: [String]
        public init(row: ItemRow, fields: [Field], variables: [Variable]?, urls: [String]) {
            self.row = row; self.fields = fields; self.variables = variables; self.urls = urls
        }
    }

    public struct Resolved: Codable, Sendable, Equatable {
        public var ref: String
        public var value: String?
        public var secret: Bool?
        public var error: Failure?
        public init(ref: String, value: String? = nil, secret: Bool? = nil, error: Failure? = nil) {
            self.ref = ref; self.value = value; self.secret = secret; self.error = error
        }
    }

    public struct SSHKeyRow: Codable, Sendable, Equatable {
        public var row: ItemRow
        public var publicKey: String
        public var fingerprint: String
        /// "ED25519", "RSA 4096"…
        public var keyType: String
        public init(row: ItemRow, publicKey: String, fingerprint: String, keyType: String) {
            self.row = row; self.publicKey = publicKey; self.fingerprint = fingerprint; self.keyType = keyType
        }
    }

    public struct TOTP: Codable, Sendable, Equatable {
        public var code: String
        public var secondsLeft: Int
        public init(code: String, secondsLeft: Int) { self.code = code; self.secondsLeft = secondsLeft }
    }

    public struct Failure: Codable, Sendable, Equatable, LocalizedError {
        public enum Code: String, Codable, Sendable {
            case denied, locked, signedOut = "signed_out", notFound = "not_found", ambiguous, invalid, readOnly = "read_only"
            case notAllowed = "not_allowed", failed
            // The browser extension's (BrowserLink).
            case declined, disabled, notPaired = "not_paired", notSignedIn = "not_signed_in", otherAccount = "other_account"
            case unavailable
        }
        public var code: Code
        public var message: String
        public init(_ code: Code, _ message: String) { self.code = code; self.message = message }
        public var errorDescription: String? { message }
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// One line of JSON.
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }
}
