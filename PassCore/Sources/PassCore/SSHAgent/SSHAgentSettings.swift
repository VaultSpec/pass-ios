#if os(macOS)
import Foundation

/// How long approving a key for an app lasts.
public nonisolated enum SSHApproval: Codable, Sendable, Hashable {
    case everyTime
    case minutes(Int)
    /// Until the app that asked quits.
    case untilAppQuits
    case untilLocked
}

/// What you've decided about the SSH agent's keys.
public nonisolated struct SSHAgentSettings: Codable, Sendable, Equatable {
    public struct Key: Codable, Sendable, Equatable {
        public var off = false
        /// nil: as for every other key.
        public var approval: SSHApproval?
        public init(off: Bool = false, approval: SSHApproval? = nil) { self.off = off; self.approval = approval }
    }

    public var approval: SSHApproval = .untilLocked
    public var keys: [String: Key] = [:]
    /// Vaults whose keys the agent doesn't offer.
    public var hiddenVaults: Set<String> = []
    public init() {}

    public func offers(item id: String, vault: String) -> Bool { !hiddenVaults.contains(vault) && keys[id]?.off != true }
    public func approval(for id: String) -> SSHApproval { keys[id]?.approval ?? approval }
}
#endif
