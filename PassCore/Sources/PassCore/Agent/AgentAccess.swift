import Foundation

/// The program that started `vsp mcp`, worked out by the app from the process and its code signature, never
/// from what it says about itself.
public nonisolated struct AgentClient: Codable, Sendable, Hashable, Identifiable {
    /// What a grant names: "team/identifier" for signed apps, else "path:…".
    public let key: String
    public let name: String
    /// Signed by an identified developer. Scripts and unsigned tools aren't.
    public let verified: Bool
    public let detail: String
    public var id: String { key }
    public init(key: String, name: String, verified: Bool, detail: String) {
        self.key = key; self.name = name; self.verified = verified; self.detail = detail
    }
}

/// How long an approval lasts.
public nonisolated enum AgentApproval: Codable, Sendable, Hashable {
    case each
    /// Until the MCP process ends, the default.
    case session
    case hours(Int)
    /// Never asks while Pass is unlocked. Only honoured in vaults marked as development.
    case whileUnlocked
}

/// Access you've given agents to one vault or one item.
public nonisolated struct AgentGrant: Codable, Sendable, Hashable, Identifiable {
    public var id = UUID()
    public var vaultID: String
    /// nil: every item in the vault.
    public var itemID: String?
    /// Client keys; nil is any client.
    public var clients: Set<String>?
    public var write = false
    public var approval: AgentApproval = .session

    public init(vaultID: String, itemID: String? = nil, clients: Set<String>? = nil, write: Bool = false,
                approval: AgentApproval = .session) {
        self.vaultID = vaultID; self.itemID = itemID; self.clients = clients; self.write = write; self.approval = approval
    }

    public func allows(_ client: AgentClient) -> Bool { clients.map { $0.contains(client.key) } ?? true }
}

/// Everything you've decided about agents. Nothing is visible until a grant says so.
public nonisolated struct AgentState: Codable, Sendable, Equatable {
    public var grants: [AgentGrant] = []
    public var developmentVaults: Set<String> = []
    /// Clients that have connected, so a grant can name them.
    public var clients: [AgentClient] = []
    public init() {}

    /// The grant that applies to an item. A grant for the item itself decides alone, so it can also narrow a
    /// vault's; otherwise the vault's does. With several, read and write wins.
    public func grant(for item: Item, _ client: AgentClient) -> AgentGrant? {
        // Any grant on the item takes over from the vault's, including for clients it leaves out.
        let own = grants.filter { $0.itemID == item.id && $0.vaultID == item.vaultID }
        if !own.isEmpty { return Self.best(own.filter { $0.allows(client) }) }
        return grant(forVault: item.vaultID, client)
    }

    public func grant(forVault id: String, _ client: AgentClient) -> AgentGrant? {
        Self.best(grants.filter { $0.itemID == nil && $0.vaultID == id && $0.allows(client) })
    }

    private static func best(_ grants: [AgentGrant]) -> AgentGrant? { grants.first(where: \.write) ?? grants.first }

    /// `whileUnlocked` outside a development vault falls back to once per session.
    public func approval(_ grant: AgentGrant) -> AgentApproval {
        grant.approval == .whileUnlocked && !developmentVaults.contains(grant.vaultID) ? .session : grant.approval
    }

    /// The vault as this client may see it: everything else is as if it didn't exist.
    public func visible(_ data: ControlData, to client: AgentClient) -> ControlData {
        let items = data.items.filter { grant(for: $0, client) != nil }
        let ids = Set(items.map(\.vaultID))
        let vaults = data.vaults.filter { ids.contains($0.id) || grant(forVault: $0.id, client) != nil }
        return ControlData(vaults: vaults, items: items)
    }
}

/// Approvals given so far, in memory only. Keyed by item and by read or write, so approving one item or a read
/// never covers another item or a write.
public nonisolated struct AgentApprovals: Sendable {
    public struct Key: Hashable, Sendable {
        public let target: String
        public let write: Bool
        public init(target: String, write: Bool) { self.target = target; self.write = write }
    }
    private struct SessionKey: Hashable { let connection: UUID; let key: Key }
    private struct ClientKey: Hashable { let client: String; let key: Key }
    private var sessions: Set<SessionKey> = []
    private var timed: [ClientKey: Date] = [:]
    private var denials: [UUID: Int] = [:]
    public static let maxDenials = 3

    public init() {}

    public func covers(_ key: Key, _ approval: AgentApproval, client: AgentClient, connection: UUID, now: Date = .now) -> Bool {
        switch approval {
        case .each: false
        case .session: sessions.contains(SessionKey(connection: connection, key: key))
        case .hours: timed[ClientKey(client: client.key, key: key)].map { $0 > now } ?? false
        case .whileUnlocked: true
        }
    }

    public mutating func record(_ key: Key, _ approval: AgentApproval, client: AgentClient, connection: UUID, now: Date = .now) {
        denials[connection] = nil
        switch approval {
        case .each, .whileUnlocked: break
        case .session: sessions.insert(SessionKey(connection: connection, key: key))
        case .hours(let n): timed[ClientKey(client: client.key, key: key)] = now.addingTimeInterval(Double(max(1, min(n, 24))) * 3600)
        }
    }

    /// After a few refusals in a row a connection can't prompt any more, so an agent can't wear you down.
    public mutating func denied(_ connection: UUID) { denials[connection, default: 0] += 1 }
    public func blocked(_ connection: UUID) -> Bool { (denials[connection] ?? 0) >= Self.maxDenials }

    public mutating func end(_ connection: UUID) {
        sessions = sessions.filter { $0.connection != connection }
        denials[connection] = nil
    }

    public mutating func endAll() { self = AgentApprovals() }
}

/// One line of the activity log. Names only, never a value.
public nonisolated struct AgentEvent: Codable, Sendable, Hashable, Identifiable {
    public var id = UUID()
    public var date: Date
    public var client: String
    public var action: String
    public var item: String
    public var fields: [String]
    public var allowed: Bool
    public init(date: Date = .now, client: String, action: String, item: String, fields: [String], allowed: Bool) {
        self.date = date; self.client = client; self.action = action; self.item = item; self.fields = fields; self.allowed = allowed
    }
}
