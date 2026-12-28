import Foundation
import VaultSpecPassCore

/// pass-core on Apple devices: its keyring, its folder, the session it shares between processes, and bringing over
/// what earlier versions of the app kept.
///
/// The core keeps the vault sealed in the App Group folder (`LocalStore`'s, so the AutoFill extension reads the same
/// vault) and its few secrets (the session's refresh token, the VaultSpec session, PIN seals) in the shared Keychain
/// group. Face ID and Touch ID stay the app's: the key from `PassApp.deviceUnlockKey` behind biometrics in the Keychain.
nonisolated enum CoreHost {
    /// The keyring names pass-core uses (ffi/src/lib.rs).
    static let refreshSecret = "pass-refresh"
    static let cloudSecret = "pass-cloud"
    /// Set by earlier versions when the VaultSpec account had moved to version 2 (`PassStore.accountV2`).
    static let accountV2Flag = "accountV2"

    static var platform: String {
        #if os(macOS)
        "mac"
        #else
        "ios"
        #endif
    }

    /// Opens pass-core for this process. The first time after an update, what the app kept itself moves into the
    /// core's places; the old unsealed cache goes (the core syncs again into its own, sealed).
    static func open(deviceName: String, passAPI: URL = APIClient.defaultBaseURL, cloudAPI: URL = APIClient.defaultCloudURL) throws -> PassApp {
        let keyring = CoreKeyring()
        bringOver(into: keyring)
        let config = AppConfig(cloudApi: cloudAPI.absoluteString.trimmingTrailingSlash, passApi: passAPI.absoluteString.trimmingTrailingSlash,
                               deviceName: deviceName, dataDir: LocalStore.directory.path, breachApi: "")
        return try PassApp.newShared(config: config, keyring: keyring, platform: platform,
                                     shared: SessionLock { keyring.get(name: refreshSecret) })
    }

    /// Idempotent, and safe in both processes (whichever starts first after an update): only what's still in the old
    /// places moves, under the session lock, and the core's own entries are never overwritten.
    static func bringOver(into keyring: Keyring) {
        let lock = SessionLock { nil }
        _ = lock.acquire()
        defer { lock.release() }
        if let token = Keychain.read(.refreshToken).flatMap({ String(data: $0, encoding: .utf8) }) {
            if keyring.get(name: refreshSecret) == nil { try? keyring.set(name: refreshSecret, value: token) }
            Keychain.delete(.refreshToken)
        }
        if let token = Keychain.read(.cloudRefreshToken).flatMap({ String(data: $0, encoding: .utf8) }) {
            if keyring.get(name: cloudSecret) == nil {
                let kept: [String: Any] = ["refresh": token, "v2": Shared.defaults.bool(forKey: accountV2Flag)]
                if let json = try? JSONSerialization.data(withJSONObject: kept) {
                    try? keyring.set(name: cloudSecret, value: String(decoding: json, as: UTF8.self))
                }
            }
            Keychain.delete(.cloudRefreshToken)
        }
        unwrapAccount(at: LocalStore.directory.appending(path: "account.json"))
        try? FileManager.default.removeItem(at: LocalStore.directory.appending(path: "cache.json"))
    }

    /// Earlier versions kept `{"keys": <the account>}`; the core keeps the account itself, with its unlock mode.
    static func unwrapAccount(at url: URL) {
        guard let data = try? Data(contentsOf: url),
              let outer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var account = outer["keys"] as? [String: Any]
        else { return }
        if !(account["unlock_mode"] is String) { account["unlock_mode"] = "account" }
        guard let json = try? JSONSerialization.data(withJSONObject: account, options: [.sortedKeys]) else { return }
        try? json.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// The core's keyring: entries in the shared Keychain group, readable by the app and the AutoFill extension while the
/// device is unlocked, and never leaving it.
nonisolated final class CoreKeyring: Keyring, @unchecked Sendable {
    private static func entry(_ name: String) -> String { "core.\(name)" }

    func get(name: String) -> String? {
        Keychain.read(named: Self.entry(name)).map { String(decoding: $0, as: UTF8.self) }
    }

    func set(name: String, value: String) throws {
        do {
            try Keychain.save(Data(value.utf8), named: Self.entry(name))
        } catch {
            throw PassError.Failed(reason: "This device couldn't keep a secret safely: \(error.localizedDescription)")
        }
    }

    func delete(name: String) throws {
        Keychain.delete(named: Self.entry(name))
    }

    /// Signing out: everything the core kept here.
    static func eraseAll() {
        for name in [CoreHost.refreshSecret, CoreHost.cloudSecret] { Keychain.delete(named: entry(name)) }
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.vaultspec.pass",
                                      kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll,
                                      kSecUseDataProtectionKeychain: true]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let found = result as? [[CFString: Any]] else { return }
        for attributes in found {
            guard let account = attributes[kSecAttrAccount] as? String, account.hasPrefix("core.") else { continue }
            query = [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.vaultspec.pass", kSecAttrAccount: account,
                     kSecUseDataProtectionKeychain: true]
            SecItemDelete(query as CFDictionary)
        }
    }
}

/// The lock the iPhone app and its AutoFill extension (and the Mac app, its SSH agent and `vsp`) share around every
/// refresh of the session: a refresh token works once, and the server ends a session when an old one comes back.
/// `acquire` hands the core the newest token any of them saved.
///
/// Each acquire opens the lock file afresh, so it also keeps two clients in one process apart.
nonisolated final class SessionLock: SharedSession, @unchecked Sendable {
    private let saved: @Sendable () -> String?
    private let lock = NSLock()
    private var fd: Int32 = -1

    init(saved: @escaping @Sendable () -> String?) { self.saved = saved }

    func acquire() -> String? {
        let fd = Darwin.open(Shared.container.appending(path: "session.lock").path, O_CREAT | O_RDWR, 0o600)
        if fd >= 0 { flock(fd, LOCK_EX) }
        lock.withLock { self.fd = fd }
        return saved()
    }

    func release() {
        let fd = lock.withLock { () -> Int32 in let fd = self.fd; self.fd = -1; return fd }
        if fd >= 0 { flock(fd, LOCK_UN); close(fd) }
    }
}

/// Runs a pass-core call off the main actor, as `APIClient`'s calls run. The server's refusals arrive as
/// `APIClient.Failure` (with their codes, which the store branches on), the rest as a `PassStore.Failure` ready to show.
/// A call whose caller was cancelled still finishes (a refresh token it swapped must be saved), then reports the
/// cancellation.
nonisolated func core<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let result: Result<T, Error> = await withCheckedContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async {
            done.resume(returning: Result { try work() })
        }
    }
    try Task.checkCancellation()
    do {
        return try result.get()
    } catch let error as PassError {
        throw error.forApp
    }
}

nonisolated extension PassError {
    public var forApp: Error {
        switch self {
        case let .Server(status, code, text): APIClient.Failure(status: Int(status), code: code, message: text)
        case .Offline: APIClient.Failure.offline
        case .SignedOut: APIClient.Failure.signedOut
        case .WrongPassword: PassStore.Failure.wrongPassword
        case .Locked: PassStore.Failure.message("Unlock first.")
        case .NotFound(let what):
            PassStore.Failure.message(what == "vault" ? "You no longer have access to this vault." : "This \(what) isn't here any more. Sync and try again.")
        case .Forbidden: PassStore.Failure.readOnly
        case .Failed(let reason): PassStore.Failure.message(reason.prefix(1).uppercased() + reason.dropFirst())
        }
    }
}

private extension String {
    nonisolated var trimmingTrailingSlash: String { hasSuffix("/") ? String(dropLast()) : self }
}
