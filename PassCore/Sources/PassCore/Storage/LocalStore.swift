import Foundation

/// The folder in the App Group container where pass-core keeps the account and the sealed vault (CoreHost), and the
/// app keeps a few files of its own beside them. Erased when signing out.
public nonisolated enum LocalStore {
    /// In the App Group container, so the AutoFill extension can read it.
    static var directory: URL {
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

    /// Where a file of the app's own lives beside these, erased with them.
    public static func file(_ name: String) -> URL { directory.appending(path: name) }

    /// Signing out removes everything this device stored.
    public static func eraseAll() {
        try? FileManager.default.removeItem(at: directory)
        CoreKeyring.eraseAll()
        Keychain.delete(.refreshToken)
        Keychain.delete(.cloudRefreshToken)
        Keychain.delete(.biometricAccountKey)
        Keychain.delete(.agentState)
        Keychain.delete(.agentLogKey)
        Keychain.delete(.sshAgentSettings)
    }
}
