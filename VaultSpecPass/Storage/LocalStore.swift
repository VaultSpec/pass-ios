import Foundation

/// Files in Application Support, with complete data protection.
///
/// Nothing here is readable without the vault password or biometric unlock: the account file holds
/// the server's encrypted key envelopes, and the cache holds the server's sync data, whose items and
/// vault names are encrypted with vault keys.
nonisolated enum LocalStore {
    /// What the device remembers about the signed-in account, so it can unlock offline.
    struct Account: Codable, Sendable {
        var keys: APIClient.AccountKeys
    }

    /// The last sync, still encrypted.
    struct Cache: Codable, Sendable {
        var revision: Int
        var vaults: [String: APIClient.RemoteVault]
        var items: [String: APIClient.RemoteItem]

        static let empty = Cache(revision: 0, vaults: [:], items: [:])

        mutating func apply(_ result: APIClient.SyncResult) {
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
            revision = result.revision
        }
    }

    /// In the App Group container, so the AutoFill extension can read it.
    private static var directory: URL {
        let url = Shared.container.appending(path: "VaultSpecPass", directoryHint: .isDirectory)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            // Before the App Group, these files lived in the app's own Application Support
            let old = URL.applicationSupportDirectory.appending(path: "VaultSpecPass", directoryHint: .isDirectory)
            if old != url, fm.fileExists(atPath: old.path) {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: old, to: url)
            }
        }
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appending(path: name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func save(_ value: some Encodable, _ name: String) throws {
        try JSONEncoder().encode(value).write(to: directory.appending(path: name), options: [.atomic, .completeFileProtection])
    }

    static func loadAccount() -> Account? { load(Account.self, "account.json") }
    static func save(account: Account) throws { try save(account, "account.json") }

    static func loadCache() -> Cache { load(Cache.self, "cache.json") ?? .empty }
    static func save(cache: Cache) throws { try save(cache, "cache.json") }

    /// Signing out removes everything this device stored.
    static func eraseAll() {
        try? FileManager.default.removeItem(at: directory)
        Keychain.delete(.refreshToken)
        Keychain.delete(.cloudRefreshToken)
        Keychain.delete(.biometricAccountKey)
    }
}
