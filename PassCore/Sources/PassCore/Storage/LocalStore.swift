import Foundation

/// Files in Application Support, with complete data protection.
///
/// Nothing here is readable without the vault password or biometric unlock: the account file holds
/// the server's encrypted key envelopes, and the cache holds the server's sync data, whose items and
/// vault names are encrypted with vault keys.
public nonisolated enum LocalStore {
    /// What the device remembers about the signed-in account, so it can unlock offline.
    public struct Account: Codable, Sendable {
        public var keys: APIClient.AccountKeys
    }

    /// The last sync, still encrypted.
    public struct Cache: Codable, Sendable {
        public var revision: Int
        public var vaults: [String: APIClient.RemoteVault]
        public var items: [String: APIClient.RemoteItem]
        /// Optional, so caches from before organisations still open.
        public var orgs: [APIClient.RemoteOrg]? = nil
        public var personal_key_changes: Bool? = nil

        public static let empty = Cache(revision: 0, vaults: [:], items: [:])

        public mutating func apply(_ result: APIClient.SyncResult) {
            if result.full {
                vaults = [:]
                items = [:]
            }
            for vault in result.vaults {
                if vault.deleted {
                    vaults[vault.id] = nil
                    items = items.filter { $0.value.vault_id != vault.id }
                } else {
                    vaults[vault.id] = vault
                }
            }
            for item in result.items {
                items[item.id] = item.deleted ? nil : item
            }
            orgs = result.orgs
            personal_key_changes = result.personal_key_changes
            revision = result.revision
        }
    }

    /// In the App Group container, so the AutoFill extension can read it.
    private static var directory: URL {
        let url = Shared.container.appending(path: "VaultSpecPass", directoryHint: .isDirectory)
        let fm = FileManager.default
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        // Files kept in the app's own Application Support (before the App Group, or when it wasn't usable) move
        // over one by one, so it works even if the AutoFill extension made the folder first
        let old = URL.applicationSupportDirectory.appending(path: "VaultSpecPass", directoryHint: .isDirectory)
        if old != url, let names = try? fm.contentsOfDirectory(atPath: old.path) {
            for name in names where !fm.fileExists(atPath: url.appending(path: name).path) {
                try? fm.moveItem(at: old.appending(path: name), to: url.appending(path: name))
            }
            if (try? fm.contentsOfDirectory(atPath: old.path))?.isEmpty == true { try? fm.removeItem(at: old) }
        }
        return url
    }

    private static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appending(path: name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func save(_ value: some Encodable, _ name: String) throws {
        try JSONEncoder().encode(value).write(to: directory.appending(path: name), options: [.atomic, .completeFileProtection])
    }

    /// Where a file of the app's own lives beside these, erased with them.
    public static func file(_ name: String) -> URL { directory.appending(path: name) }

    public static func loadAccount() -> Account? { load(Account.self, "account.json") }
    public static func save(account: Account) throws { try save(account, "account.json") }

    public static func loadCache() -> Cache { load(Cache.self, "cache.json") ?? .empty }
    public static func save(cache: Cache) throws { try save(cache, "cache.json") }

    /// Signing out removes everything this device stored.
    public static func eraseAll() {
        try? FileManager.default.removeItem(at: directory)
        Keychain.delete(.refreshToken)
        Keychain.delete(.cloudRefreshToken)
        Keychain.delete(.biometricAccountKey)
        Keychain.delete(.agentState)
        Keychain.delete(.agentLogKey)
        Keychain.delete(.sshAgentSettings)
    }
}
