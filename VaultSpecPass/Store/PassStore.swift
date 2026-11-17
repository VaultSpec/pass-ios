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
        /// The emailed code of a VaultSpec account sign-in or sign-up.
        case verifyEmail(String)
        /// First use of Pass by this account: keys are made, the recovery key is shown.
        case recoveryKit
        /// Signed in, but the account password doesn't open the vault: `previous` = it was reset; else a second password is on.
        case unlockPassword(previous: Bool)
        case locked
        case unlocked
    }

    nonisolated enum Failure: LocalizedError {
        case wrongPassword, passwordTooShort, passwordsDiffer, conflict
        case message(String)

        var errorDescription: String? {
            switch self {
            case .message(let text): text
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
    /// Email and account password between the password step and the emailed code.
    private var pendingCredentials: (email: String, password: String)?
    private var pendingCloudAccess: String?
    private var pendingSession: APIClient.Session?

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

    // MARK: VaultSpec account: email + account password + emailed code

    /// A new VaultSpec account (the same account the authenticator uses). Cloud emails a code.
    func signUp(email: String, password: String, confirmation: String) async throws {
        guard password.count >= Self.minimumPasswordLength else { throw Failure.passwordTooShort }
        guard password == confirmation else { throw Failure.passwordsDiffer }
        let email = email.trimmingCharacters(in: .whitespaces).lowercased()
        try await api.cloudRegister(email: email, password: password)
        startCode(email: email, password: password)
    }

    /// Password step of signing in: Cloud checks it and emails a code.
    func signIn(email: String, password: String) async throws {
        let email = email.trimmingCharacters(in: .whitespaces).lowercased()
        try await api.cloudLogin(email: email, password: password)
        startCode(email: email, password: password)
    }

    private func startCode(email: String, password: String) {
        self.email = email
        pendingCredentials = (email, password)
        phase = .verifyEmail(email)
    }

    func resendCode() async throws {
        guard let pendingCredentials else { return }
        try await api.cloudLogin(email: pendingCredentials.email, password: pendingCredentials.password)
    }

    /// The emailed code: signs in to Cloud, then to Pass; unlocks, or sets Pass up the first time.
    func verify(code: String) async throws {
        guard let (email, password) = pendingCredentials else { return }
        let cloud = try await api.cloudVerify(email: email, password: password, code: code)
        try? Keychain.save(Data(cloud.refreshToken.utf8), as: .cloudRefreshToken)
        let result = try await api.signIn(cloudToken: cloud.accessToken, device: deviceName)
        self.email = result.email
        guard let session = result.session else {
            // First time this account uses Pass: make the keys with the account password
            let accountEmail = result.email
            let created = try await Task.detached(priority: .userInitiated) {
                try VSP.createAccount(email: accountEmail, password: password)
            }.value
            pendingSignUp = created
            pendingCloudAccess = cloud.accessToken
            pendingRecoveryKey = VSP.recoveryKeyText(created.recoveryKey)
            phase = .recoveryKit
            return
        }
        await api.adopt(session)
        if session.account.usesSecondPassword {
            pendingSession = session
            phase = .unlockPassword(previous: false)
            return
        }
        let master = try await masterKey(password: password, salt: session.account.salt, params: session.account.kdf)
        do {
            try unlock(session.account, masterKey: master)
        } catch {
            // The account password was reset by email since the vault was last sealed with it
            pendingSession = session
            phase = .unlockPassword(previous: true)
            return
        }
        pendingCredentials = nil
        await syncAndPrepare()
    }

    /// After the recovery kit: creates the Pass account and opens it.
    func finishSignUp() async throws {
        guard let pendingSignUp else { return }
        let access = try await freshCloudAccess(pendingCloudAccess)
        let session = try await api.setup(cloudToken: access, device: deviceName, registration: pendingSignUp.registration)
        await api.adopt(session)
        try open(session.account, accountKey: pendingSignUp.accountKey, keys: pendingSignUp.privateKeys)
        self.pendingSignUp = nil
        pendingRecoveryKey = nil
        pendingCloudAccess = nil
        pendingCredentials = nil
        await syncAndPrepare()
    }

    /// Unlocks a fresh sign-in with the second password, or with the previous account password after
    /// a reset (and then re-seals the vault with the current account password).
    func unlockSignedIn(password: String) async throws {
        guard let session = pendingSession else { return }
        var keys = session.account
        let master = try await masterKey(password: password, salt: keys.salt, params: keys.kdf)
        guard let (accountKey, _) = try? VSP.unlock(masterKey: master, accountKeyPassword: keys.account_key_password,
                                                    privateKeys: keys.private_keys)
        else { throw Failure.wrongPassword }
        if phase == .unlockPassword(previous: true), let accountPassword = pendingCredentials?.password {
            let credentials = try await Task.detached(priority: .userInitiated) {
                try VSP.credentials(password: accountPassword, accountKey: accountKey)
            }.value
            try await api.changePassword(currentAuthKey: VSP.authKey(master), new: credentials, unlockMode: "account")
            keys.kdf = credentials.kdf
            keys.salt = credentials.salt
            keys.account_key_password = credentials.account_key_password
            keys.unlock_mode = "account"
            try unlock(keys, masterKey: try await masterKey(password: accountPassword, salt: keys.salt, params: keys.kdf))
        } else {
            try unlock(keys, masterKey: master)
        }
        pendingSession = nil
        pendingCredentials = nil
        await syncAndPrepare()
    }

    func cancelSignUp() {
        pendingSignUp = nil
        pendingRecoveryKey = nil
        pendingCredentials = nil
        pendingCloudAccess = nil
        if pendingSession != nil {
            pendingSession = nil
            Task { await api.clearTokens() }
        }
        phase = account == nil ? .welcome : .locked
    }

    /// A Cloud access token: `candidate` if given, else one from the saved Cloud refresh token.
    private func freshCloudAccess(_ candidate: String? = nil) async throws -> String {
        guard let saved = Keychain.read(.cloudRefreshToken).flatMap({ String(data: $0, encoding: .utf8) }) else {
            if let candidate { return candidate }
            throw APIClient.Failure.signedOut
        }
        do {
            let tokens = try await api.cloudRefresh(saved)
            try? Keychain.save(Data(tokens.refreshToken.utf8), as: .cloudRefreshToken)
            return tokens.accessToken
        } catch let failure as APIClient.Failure where failure.status == 401 {
            throw Failure.message("Your VaultSpec sign-in has expired. Sign out and sign in again to change it.")
        }
    }

    // MARK: Lock, unlock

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
        if let cloud = Keychain.read(.cloudRefreshToken).flatMap({ String(data: $0, encoding: .utf8) }) {
            await api.cloudLogout(cloud)
        }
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

    var usesSecondPassword: Bool { account?.keys.usesSecondPassword == true }

    private func checkNew(_ new: String, _ confirmation: String) throws {
        guard new.count >= Self.minimumPasswordLength else { throw Failure.passwordTooShort }
        guard new == confirmation else { throw Failure.passwordsDiffer }
    }

    /// The master key of `password` if it opens the account key; else `error`.
    private func verifyUnlockPassword(_ password: String, error: Failure = .wrongPassword) async throws -> Data {
        guard let account else { throw error }
        let master = try await masterKey(password: password, salt: account.keys.salt, params: account.keys.kdf)
        guard (try? VSP.unlock(masterKey: master, accountKeyPassword: account.keys.account_key_password,
                               privateKeys: account.keys.private_keys)) != nil
        else { throw error }
        return master
    }

    private func reseal(currentMaster: Data, password: String, mode: String) async throws {
        guard var updated = account, let accountKey else { return }
        let credentials = try await Task.detached(priority: .userInitiated) {
            try VSP.credentials(password: password, accountKey: accountKey)
        }.value
        try await api.changePassword(currentAuthKey: VSP.authKey(currentMaster), new: credentials, unlockMode: mode)
        updated.keys.kdf = credentials.kdf
        updated.keys.salt = credentials.salt
        updated.keys.account_key_password = credentials.account_key_password
        updated.keys.unlock_mode = mode
        try LocalStore.save(account: updated)
        account = updated
    }

    /// The VaultSpec account password (also the authenticator's). Re-seals the vault too when it unlocks it.
    func changeAccountPassword(current: String, new: String, confirmation: String) async throws {
        guard new.count >= 8 else { throw Failure.message("Use at least 8 characters.") }
        guard new == confirmation else { throw Failure.passwordsDiffer }
        // Check before changing anything, so the vault never ends up sealed with a password it doesn't know
        let currentMaster = usesSecondPassword ? nil
            : try await verifyUnlockPassword(current, error: .message("Incorrect account password."))
        let tokens = try await api.cloudChangePassword(accessToken: try await freshCloudAccess(), current: current, new: new)
        try? Keychain.save(Data(tokens.refreshToken.utf8), as: .cloudRefreshToken)
        if let currentMaster { try await reseal(currentMaster: currentMaster, password: new, mode: "account") }
    }

    /// Extra security: from now on a second password, not the account password, unlocks the vault.
    func addSecondPassword(accountPassword: String, new: String, confirmation: String) async throws {
        guard !usesSecondPassword else { return }
        try checkNew(new, confirmation)
        let master = try await verifyUnlockPassword(accountPassword, error: .message("Incorrect account password."))
        guard new != accountPassword else { throw Failure.message("Use a different password from your account password.") }
        try await reseal(currentMaster: master, password: new, mode: "second_password")
    }

    func changeSecondPassword(current: String, new: String, confirmation: String) async throws {
        try checkNew(new, confirmation)
        let master = try await verifyUnlockPassword(current, error: .message("Incorrect second password."))
        try await reseal(currentMaster: master, password: new, mode: "second_password")
    }

    /// Back to unlocking with the account password, which VaultSpec confirms first.
    func removeSecondPassword(secondPassword: String, accountPassword: String) async throws {
        let master = try await verifyUnlockPassword(secondPassword, error: .message("Incorrect second password."))
        do {
            try await api.cloudVerifyPassword(accessToken: try await freshCloudAccess(), password: accountPassword)
        } catch let failure as APIClient.Failure where failure.code == "invalid_credentials" {
            throw Failure.message("Incorrect account password.")
        }
        try await reseal(currentMaster: master, password: accountPassword, mode: "account")
    }

    func deleteAccount(password: String) async throws {
        guard let account else { return }
        let master = try await masterKey(password: password, salt: account.keys.salt, params: account.keys.kdf)
        try await api.deleteAccount(authKey: VSP.authKey(master))
        await signOut()
    }

    var fingerprint: String { account?.keys.public_keys.fingerprint ?? "" }
}
