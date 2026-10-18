import Foundation
import LocalAuthentication
import Observation
import UIKit

/// The app's state: who is signed in, whether the vault is unlocked, and the decrypted items.
///
/// Keys exist in memory only while unlocked. On disk there is only ciphertext (LocalStore) and, if
/// enabled, accountKey behind Face ID / Touch ID in the Keychain.
@Observable
final class PassStore {
    enum Phase: Equatable {
        case welcome
        case recoveryKit
        case verifyEmail(String)
        case locked
        case unlocked
    }

    nonisolated enum Failure: LocalizedError {
        case wrongPassword, passwordTooShort, passwordsDiffer, conflict

        var errorDescription: String? {
            switch self {
            case .wrongPassword: "Incorrect password."
            case .passwordTooShort: "Use at least \(PassStore.minimumPasswordLength) characters."
            case .passwordsDiffer: "The passwords don't match."
            case .conflict: "This item was changed on another device. Your copy has been updated; make your edit again."
            }
        }
    }

    nonisolated static let minimumPasswordLength = 10

    private(set) var phase: Phase
    private(set) var email = ""
    private(set) var vaults: [VaultInfo] = []
    private(set) var items: [Item] = []
    private(set) var isSyncing = false
    private(set) var lastSyncError: String?
    private(set) var biometricsEnabled: Bool
    /// The new account's recovery key, shown once before the account is registered.
    private(set) var pendingRecoveryKey: String?

    let api = APIClient()
    private var account: LocalStore.Account?
    private var cache = LocalStore.Cache.empty
    private var accountKey: Data?
    private var privateKeys: VSP.PrivateKeys?
    private var pendingSignUp: VSP.NewAccount?
    /// Kept between a login that needs email verification and the code being entered.
    private var pendingMasterKey: Data?

    private static let biometricsFlag = "biometricsEnabled"

    init() {
        let saved = LocalStore.loadAccount()
        biometricsEnabled = UserDefaults.standard.bool(forKey: Self.biometricsFlag)
        phase = saved == nil ? .welcome : .locked
        account = saved
        email = saved?.keys.email ?? ""
        let api = self.api
        Task {
            await api.configure(refreshToken: Keychain.read(.refreshToken).flatMap { String(data: $0, encoding: .utf8) }) { token in
                if let token { try? Keychain.save(Data(token.utf8), as: .refreshToken) } else { Keychain.delete(.refreshToken) }
            }
        }
    }

    private var deviceName: String { UIDevice.current.name }

    // MARK: Biometrics

    var biometryName: String? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        return switch context.biometryType {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        default: nil
        }
    }

    var biometrySymbol: String { LAContext().biometryType == .touchID ? "touchid" : "faceid" }

    func setBiometrics(enabled: Bool) throws {
        if enabled {
            guard let accountKey else { return }
            try Keychain.saveBiometricProtected(accountKey, as: .biometricAccountKey)
        } else {
            Keychain.delete(.biometricAccountKey)
        }
        biometricsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.biometricsFlag)
    }

    // MARK: Sign up

    /// Makes the keys on this device and shows the recovery kit; nothing is sent yet.
    func beginSignUp(email: String, password: String, confirmation: String) async throws {
        guard password.count >= Self.minimumPasswordLength else { throw Failure.passwordTooShort }
        guard password == confirmation else { throw Failure.passwordsDiffer }
        let email = email.trimmingCharacters(in: .whitespaces).lowercased()
        let account = try await Task.detached(priority: .userInitiated) {
            try VSP.createAccount(email: email, password: password)
        }.value
        self.email = email
        pendingSignUp = account
        pendingRecoveryKey = VSP.recoveryKeyText(account.recoveryKey)
        phase = .recoveryKit
    }

    /// After the user saved the recovery key: register and wait for the emailed code.
    func finishSignUp() async throws {
        guard let pendingSignUp else { return }
        try await api.register(pendingSignUp.registration)
        pendingRecoveryKey = nil
        phase = .verifyEmail(email)
    }

    func cancelSignUp() {
        pendingSignUp = nil
        pendingRecoveryKey = nil
        pendingMasterKey = nil
        phase = account == nil ? .welcome : .locked
    }

    func resendCode() async throws { try await api.resendCode(email: email) }

    func verify(code: String) async throws {
        let session = try await api.verifyEmail(email: email, code: code, device: deviceName)
        await api.adopt(session)
        if let pendingSignUp {
            try open(session.account, accountKey: pendingSignUp.accountKey, keys: pendingSignUp.privateKeys)
            self.pendingSignUp = nil
        } else if let master = pendingMasterKey {
            try unlock(session.account, masterKey: master)
            pendingMasterKey = nil
        }
        await syncAndPrepare()
    }

    // MARK: Sign in, lock, unlock

    func signIn(email: String, password: String) async throws {
        let email = email.trimmingCharacters(in: .whitespaces).lowercased()
        let prelogin = try await api.prelogin(email: email)
        let master = try await masterKey(password: password, salt: prelogin.salt, params: prelogin.kdf)
        self.email = email
        do {
            let session = try await api.login(email: email, authKey: VSP.authKey(master), device: deviceName)
            await api.adopt(session)
            try unlock(session.account, masterKey: master)
        } catch let failure as APIClient.Failure where failure.code == "email_not_verified" {
            pendingMasterKey = master
            phase = .verifyEmail(email)
            return
        }
        await syncAndPrepare()
    }

    /// Works offline: the password opens the account key saved on this device.
    func unlock(password: String) async throws {
        guard let account else { phase = .welcome; return }
        let master = try await masterKey(password: password, salt: account.keys.salt, params: account.keys.kdf)
        do {
            try unlock(account.keys, masterKey: master)
        } catch {
            throw Failure.wrongPassword
        }
        await syncAndPrepare()
    }

    func unlockWithBiometrics() async throws {
        guard let account else { return }
        let reason = "Unlock VaultSpec Pass"
        let key = try await Task.detached(priority: .userInitiated) {
            try Keychain.readBiometricProtected(.biometricAccountKey, reason: reason)
        }.value
        let keys = try VSP.decryptJSON(VSP.PrivateKeys.self, key, account.keys.private_keys, aad: VSP.AAD.privateKeys)
        try open(account.keys, accountKey: key, keys: keys)
        await syncAndPrepare()
    }

    func lock() {
        guard phase == .unlocked else { return }
        accountKey = nil
        privateKeys = nil
        vaults = []
        items = []
        phase = .locked
    }

    func signOut() async {
        await api.logout()
        LocalStore.eraseAll()
        UserDefaults.standard.removeObject(forKey: Self.biometricsFlag)
        biometricsEnabled = false
        account = nil
        cache = .empty
        accountKey = nil
        privateKeys = nil
        vaults = []
        items = []
        email = ""
        phase = .welcome
    }

    private func masterKey(password: String, salt: String, params: VSP.KdfParams) async throws -> Data {
        guard let salt = Data(base64URL: salt) else { throw VSP.Failure.badKey }
        return try await Task.detached(priority: .userInitiated) {
            try VSP.masterKey(password: password, salt: salt, params: params)
        }.value
    }

    private func unlock(_ keys: APIClient.AccountKeys, masterKey: Data) throws {
        let (accountKey, privateKeys) = try VSP.unlock(masterKey: masterKey, accountKeyPassword: keys.account_key_password,
                                                      privateKeys: keys.private_keys)
        try open(keys, accountKey: accountKey, keys: privateKeys)
    }

    private func open(_ keys: APIClient.AccountKeys, accountKey: Data, keys privateKeys: VSP.PrivateKeys) throws {
        let saved = LocalStore.Account(keys: keys)
        try LocalStore.save(account: saved)
        if account?.keys.user_id != keys.user_id { cache = .empty }
        account = saved
        email = keys.email
        self.accountKey = accountKey
        self.privateKeys = privateKeys
        if biometricsEnabled { try? Keychain.saveBiometricProtected(accountKey, as: .biometricAccountKey) }
        if cache.revision == 0 { cache = LocalStore.loadCache() }
        rebuild()
        phase = .unlocked
    }

    // MARK: Sync

    private func syncAndPrepare() async {
        await sync()
        // Every account starts with one vault
        if lastSyncError == nil, vaults.isEmpty {
            try? await createVault(named: "Personal")
        }
    }

    func sync() async {
        guard phase == .unlocked, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let result = try await api.sync(since: cache.revision)
            cache.apply(result)
            try? LocalStore.save(cache: cache)
            lastSyncError = nil
            rebuild()
        } catch let failure as APIClient.Failure where failure.code == "unauthorized" {
            lastSyncError = failure.message
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    /// Decrypts the cache into vaults and items. Anything that doesn't open is skipped, not fatal.
    private func rebuild() {
        guard let privateKeys, let userID = account?.keys.user_id else { return }
        var opened: [VaultInfo] = []
        for vault in cache.vaults.values {
            guard let wrapped = vault.wrapped_key,
                  let key = try? VSP.unwrapVaultKey(wrapped, with: privateKeys, vault: vault.id, user: userID)
            else { continue }
            struct Metadata: Decodable { let name: String? }
            let name = vault.metadata.flatMap { try? VSP.decryptJSON(Metadata.self, key, $0, aad: VSP.AAD.vault(vault.id)) }?.name
            opened.append(VaultInfo(id: vault.id, name: name ?? "Vault", role: vault.role, key: key))
        }
        vaults = opened.sorted { ($0.role == "owner" ? 0 : 1, $0.name) < ($1.role == "owner" ? 0 : 1, $1.name) }
        let keys = Dictionary(uniqueKeysWithValues: vaults.map { ($0.id, $0.key) })
        items = cache.items.values.compactMap { remote in
            guard let key = keys[remote.vault_id], let data = remote.data,
                  let payload = try? VSP.decryptJSON(ItemPayload.self, key, data,
                                                     aad: VSP.AAD.item(vault: remote.vault_id, item: remote.id))
            else { return nil }
            return Item(id: remote.id, vaultID: remote.vault_id, version: remote.version, payload: payload)
        }
        .sorted { $0.payload.displayTitle.localizedCaseInsensitiveCompare($1.payload.displayTitle) == .orderedAscending }
    }

    // MARK: Editing

    func createVault(named name: String) async throws {
        guard let privateKeys, let account else { return }
        let id = UUID().uuidString.lowercased()
        let key = Data.random(32)
        try await api.createVault(
            id: id,
            metadata: try VSP.encryptJSON(key, ["name": name], aad: VSP.AAD.vault(id)),
            wrappedKey: try VSP.wrapVaultKey(key, for: try privateKeys.publicKeys(), vault: id, user: account.keys.user_id)
        )
        await sync()
    }

    /// Creates or updates an item. A stale version syncs and throws `.conflict`.
    @discardableResult
    func save(_ payload: ItemPayload, existing: Item?, vaultID: String) async throws -> Item {
        guard let vault = vaults.first(where: { $0.id == vaultID }) else { throw VSP.Failure.badKey }
        let id = existing?.id ?? UUID().uuidString.lowercased()
        let envelope = try VSP.encryptJSON(vault.key, payload, aad: VSP.AAD.item(vault: vaultID, item: id))
        do {
            let remote = try await api.putItem(vault: vaultID, item: id, data: envelope, expectedVersion: existing?.version ?? 0)
            cache.items[id] = remote
            try? LocalStore.save(cache: cache)
            rebuild()
            return Item(id: id, vaultID: vaultID, version: remote.version, payload: payload)
        } catch let failure as APIClient.Failure where failure.code == "version_conflict" {
            await sync()
            throw Failure.conflict
        }
    }

    func delete(_ item: Item) async throws {
        do {
            try await api.deleteItem(vault: item.vaultID, item: item.id, expectedVersion: item.version)
            cache.items[item.id] = nil
            try? LocalStore.save(cache: cache)
            rebuild()
        } catch let failure as APIClient.Failure where failure.code == "version_conflict" {
            await sync()
            throw Failure.conflict
        }
    }

    // MARK: Account

    func changePassword(current: String, new: String, confirmation: String) async throws {
        guard let account, let accountKey else { return }
        guard new.count >= Self.minimumPasswordLength else { throw Failure.passwordTooShort }
        guard new == confirmation else { throw Failure.passwordsDiffer }
        let currentMaster = try await masterKey(password: current, salt: account.keys.salt, params: account.keys.kdf)
        guard (try? VSP.unlock(masterKey: currentMaster, accountKeyPassword: account.keys.account_key_password,
                               privateKeys: account.keys.private_keys)) != nil
        else { throw Failure.wrongPassword }
        let credentials = try await Task.detached(priority: .userInitiated) {
            try VSP.credentials(password: new, accountKey: accountKey)
        }.value
        try await api.changePassword(currentAuthKey: VSP.authKey(currentMaster), new: credentials)
        var updated = account
        updated.keys = APIClient.AccountKeys(
            user_id: account.keys.user_id, email: account.keys.email, kdf: credentials.kdf, salt: credentials.salt,
            public_keys: account.keys.public_keys, account_key_password: credentials.account_key_password,
            private_keys: account.keys.private_keys, key_version: account.keys.key_version
        )
        try LocalStore.save(account: updated)
        self.account = updated
    }

    func deleteAccount(password: String) async throws {
        guard let account else { return }
        let master = try await masterKey(password: password, salt: account.keys.salt, params: account.keys.kdf)
        try await api.deleteAccount(authKey: VSP.authKey(master))
        await signOut()
    }

    var fingerprint: String { account?.keys.public_keys.fingerprint ?? "" }
}
