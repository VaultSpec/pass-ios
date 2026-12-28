import Foundation
import LocalAuthentication
import Security

/// Small wrapper over the Keychain for the session token and the biometric unlock key.
public nonisolated enum Keychain {
    public enum Item: String {
        /// Refresh token for the signed-in session.
        case refreshToken = "session.refresh-token"
        /// VaultSpec Cloud refresh token: needed to change the account password from Settings.
        case cloudRefreshToken = "cloud.refresh-token"
        /// accountKey, readable only after Face ID / Touch ID (quick unlock).
        case biometricAccountKey = "account.biometric-key"
        /// Mac: what agents may see (AgentState).
        case agentState = "agent.state"
        /// Mac: encrypts the agent activity log.
        case agentLogKey = "agent.log-key"
        /// Mac: which keys the SSH agent offers, and how long approvals last (SSHAgentSettings).
        case sshAgentSettings = "ssh-agent.settings"
    }

    public enum KeychainError: LocalizedError {
        case status(OSStatus)
        case cancelled

        public var errorDescription: String? {
            switch self {
            case .cancelled: "Authentication was cancelled."
            case .status(let status): SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
            }
        }
    }

    private static let service = "com.vaultspec.pass"

    /// Items written before the shared keychain group existed are in the app's own group, which the AutoFill
    /// extension can't read. Re-saving puts them in the default group: the shared one (first in the entitlements).
    public static func migrateToSharedGroup() {
        for item in [Item.refreshToken, .cloudRefreshToken] {
            if let data = read(item) { try? save(data, as: item) }
        }
    }

    private static func baseQuery(_ item: Item) -> [CFString: Any] { baseQuery(named: item.rawValue) }

    private static func baseQuery(named name: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: name,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    public static func save(_ data: Data, as item: Item) throws { try save(data, named: item.rawValue) }
    public static func read(_ item: Item) -> Data? { read(named: item.rawValue) }
    @discardableResult
    public static func delete(_ item: Item) -> Bool { delete(named: item.rawValue) }

    /// An entry by name: pass-core's keyring (CoreHost) keeps its secrets as `core.<name>`.
    static func save(_ data: Data, named name: String) throws {
        delete(named: name)
        var query = baseQuery(named: name)
        query[kSecValueData] = data
        query[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    static func read(named name: String) -> Data? {
        var query = baseQuery(named: name)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    static func delete(named name: String) -> Bool {
        SecItemDelete(baseQuery(named: name) as CFDictionary) == errSecSuccess
    }

    /// Stores [data] so that reading it requires the currently enrolled biometrics.
    public static func saveBiometricProtected(_ data: Data, as item: Item) throws {
        delete(item)
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, &error
        ) else { throw error!.takeRetainedValue() as Error }
        var query = baseQuery(item)
        query[kSecValueData] = data
        query[kSecAttrAccessControl] = access
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    /// Shows the biometric prompt and returns the item. Blocks: call off the main thread.
    public static func readBiometricProtected(_ item: Item, reason: String) throws -> Data {
        let context = LAContext()
        context.localizedReason = reason
        context.localizedFallbackTitle = "Use Password"
        var query = baseQuery(item)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext] = context
        var result: AnyObject?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecInteractionNotAllowed {
            // An AutoFill extension can't have the keychain show the prompt itself: ask for Face ID first,
            // then read the item with the context that already passed
            let done = DispatchSemaphore(value: 0)
            final class Outcome: @unchecked Sendable { var passed = false }
            let outcome = Outcome()
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { ok, _ in
                outcome.passed = ok
                done.signal()
            }
            done.wait()
            guard outcome.passed else { throw KeychainError.cancelled }
            context.interactionNotAllowed = true
            status = SecItemCopyMatching(query as CFDictionary, &result)
        }
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw KeychainError.status(errSecDecode) }
            return data
        case errSecUserCanceled, errSecAuthFailed:
            throw KeychainError.cancelled
        default:
            throw KeychainError.status(status)
        }
    }
}
