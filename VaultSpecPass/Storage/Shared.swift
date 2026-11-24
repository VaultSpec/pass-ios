import Foundation

/// What the app and its AutoFill extension share: an App Group container and preferences.
nonisolated enum Shared {
    static let appGroup = "group.com.vaultspec.pass"

    /// The App Group container, or the app's own Application Support when the group isn't available.
    static var container: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? URL.applicationSupportDirectory
    }

    /// Preferences both processes read: whether biometric unlock is on, the selected vault.
    nonisolated(unsafe) static let defaults: UserDefaults = UserDefaults(suiteName: appGroup) ?? .standard

    /// Moves preferences the app kept in its own defaults before it had a group.
    static func migrateDefaults(_ keys: [String]) {
        guard defaults !== UserDefaults.standard else { return }
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = UserDefaults.standard.object(forKey: key) {
                defaults.set(value, forKey: key)
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    /// Runs `body` holding a lock both processes respect, so they never refresh the session at the same time
    /// (the server ends a session when an old refresh token is reused).
    static func withLock<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
        let path = container.appending(path: "\(name).lock").path
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        return try await body()
    }
}
