import Foundation
import LocalAuthentication
import Observation
import VaultSpecAccount
#if canImport(UIKit)
import UIKit
#endif

/// The account library's domains (its module name is shadowed by its VaultSpecAccount type here).
private nonisolated let versionTwoDomains = accountDomains

/// The app's state: who is signed in, whether the vault is unlocked, and the decrypted items.
///
/// Keys exist in memory only while unlocked. On disk there is only ciphertext (LocalStore) and, if
/// enabled, accountKey behind Face ID / Touch ID in the Keychain.
@Observable
public final class PassStore {
    public enum Phase: Equatable {
        case welcome
        /// The emailed code of a VaultSpec account sign-in or sign-up.
        case verifyEmail(String)
        /// Sign-in to an account with two-step sign-in on: its authenticator app's code, or a recovery code.
        case verifyAuthenticator(String)
        /// Sign-in waiting for the user's phone (VaultSpec Authenticator) to approve it.
        case approveSignIn(SignInApproval)
        /// First use of Pass by this account: keys are made, the recovery key is shown.
        case recoveryKit
        /// Signed in, but the account password doesn't open the vault: `previous` = it was reset; else a second password is on.
        case unlockPassword(previous: Bool)
        case locked
        case unlocked
    }

    public nonisolated enum Failure: LocalizedError {
        case wrongPassword, passwordTooShort, passwordsDiffer, conflict, readOnly, keyChanged
        case message(String)

        public var errorDescription: String? {
            switch self {
            case .message(let text): text
            case .wrongPassword: "Incorrect password."
            case .passwordTooShort: "Use at least \(PassStore.minimumPasswordLength) characters."
            case .passwordsDiffer: "The passwords don't match."
            case .conflict: "This item was changed on another device. Your copy has been updated; make your edit again."
            case .readOnly: "You can view this vault but not change it."
            case .keyChanged: "This vault's key is being changed. Try again in a moment."
            }
        }
    }

    public nonisolated static let minimumPasswordLength = 10

    public private(set) var phase: Phase
    public private(set) var email = ""
    /// The VaultSpec account's main address once it has a username, kept for the next launch.
    private var address: String?
    /// The account as its owner sees it. `email` stays what Pass, organisations and the browser extension know it by.
    public var shownEmail: String { address ?? email }
    public private(set) var vaults: [VaultInfo] = []
    public private(set) var items: [Item] = []
    public private(set) var isSyncing = false
    public private(set) var lastSyncError: String?
    /// Debug builds only: a made-up vault loaded with `-demo`; nothing syncs.
    public private(set) var isDemo = false
    public private(set) var biometricsEnabled: Bool
    /// The vault the list shows, or nil for all vaults.
    public private(set) var selectedVaultID: String? = Shared.defaults.string(forKey: PassStore.selectedVaultKey)
    /// Items in the selected vault (all items when none is selected).
    public var visibleItems: [Item] { selectedVaultID.map { id in items.filter { $0.vaultID == id } } ?? items }
    /// An otpauth:// link the app was opened with, waiting for the vault to be unlocked to become a new item.
    public var pendingCodeSetup: String?
    public var lastCodeSetupError: String?
    /// The new account's recovery key, shown once before the account is registered.
    public private(set) var pendingRecoveryKey: String?

    public let api = APIClient()
    // Internal, not private: PassStore+Sharing.swift uses them
    var account: LocalStore.Account?
    var cache = LocalStore.Cache.empty
    var accountKey: Data?
    var privateKeys: VSP.PrivateKeys?
    /// Sharing: what this device remembers about people's keys, and keys fetched this session.
    var keyPins: [String: KeyPin]?
    var fetchedKeys: [String: Person] = [:]
    /// Organisations: what this device remembers of their signed records, and what's wrong with them.
    var orgPins: [String: OrgPin]?
    var orgProblems: [String: String] = [:]
    /// Vault keys this device checked, why one couldn't be changed, and your teams' keys (PassStore+Keys.swift).
    var vaultPins: [String: VaultKeys.Pin]?
    var keyProblems: [String: String] = [:]
    var teamSeeds: [String: Data] = [:]
    var changingKeys = false
    /// Tells organisations about copies, reveals and exports from their vaults.
    private let reporter = ActivityReporter()
    /// The app, not the AutoFill extension, which only reads vaults and has little time.
    private let isApp: Bool
    /// Organisations you're in (not those you were removed from), and invitations to answer.
    public private(set) var orgs: [OrgInfo] = []
    public internal(set) var orgInvites: [APIClient.OrgInvite] = []
    /// Your links to single items, and vaults other people can open too (PassStore+Links.swift).
    public internal(set) var links: [ItemLink] = []
    public internal(set) var sharedVaults: [APIClient.SharedVault] = []
    /// The last breach check: how often each item's password was seen, and the item versions it looked at.
    var breachCheck: (found: [String: Int], versions: [String: Int])?
    private var pendingSignUp: VSP.NewAccount?
    /// Email and account password between the password step and the emailed code.
    private var pendingCredentials: (email: String, password: String)?
    private var pendingCloudAccess: String?
    private var pendingSession: APIClient.Session?
    /// VaultSpec accounts, version 2 (OPAQUE sign-in, keys made on the device): the Rust core through vaultspec-account.
    @ObservationIgnored private let accounts = AccountClient(baseURL: APIClient.defaultCloudURL, app: "pass", device: PassStore.accountDevice)
    @ObservationIgnored private var v2Check: Task<Bool, Never>?
    /// The version 2 sign-in of this session: its account key opens Pass's key when the vault was sealed with an older password.
    @ObservationIgnored private var v2: SignedIn?
    @ObservationIgnored private var pendingTwoFactor: TwoFactorPending?
    /// What Continue on the recovery kit does when it isn't Pass's own sign-up (the account's kit, after sign-up or the upgrade).
    @ObservationIgnored private var afterKit: (() async throws -> Void)?
    /// Whose recovery key the kit shows: the VaultSpec account's (true) or, for older accounts, Pass's own.
    public private(set) var pendingKitIsAccount = false
    /// Nil until checked: whether Cloud has version 2 accounts on (sign-up then takes a username).
    public private(set) var accountsV2: Bool?
    private static let accountV2Flag = "accountV2"
    /// The VaultSpec account is version 2: its password is proved with OPAQUE, never sent.
    private var accountV2: Bool {
        get { Shared.defaults.bool(forKey: Self.accountV2Flag) }
        set { Shared.defaults.set(newValue, forKey: Self.accountV2Flag) }
    }
    private nonisolated static var accountDevice: String {
        #if os(macOS)
        "mac"
        #else
        "ios"
        #endif
    }

    private static let biometricsFlag = "biometricsEnabled"
    private static let addressKey = "accountAddress"
    private static let selectedVaultKey = "selectedVault"
    /// Decrypted copies of attachments, so Quick Look and the share sheet can use them. Emptied whenever the vault locks.
    public nonisolated static let openedFiles = FileManager.default.temporaryDirectory.appendingPathComponent("attachments", isDirectory: true)

    /// A file picked to attach, not yet encrypted or uploaded.
    public struct NewFile: Identifiable, Sendable {
        public let id = UUID()
        public let name: String
        public let mime: String
        public let data: Data

        public init(name: String, mime: String, data: Data) {
            self.name = name; self.mime = mime; self.data = data
        }
    }

    /// - Parameter migrate: the app moves older data where the AutoFill extension can reach it.
    public init(migrate: Bool = true) {
        isApp = migrate
        if migrate {
            Shared.migrateDefaults([Self.biometricsFlag, Self.selectedVaultKey])
            Keychain.migrateToSharedGroup()
        }
        let saved = LocalStore.loadAccount()
        biometricsEnabled = Shared.defaults.bool(forKey: Self.biometricsFlag)
        phase = saved == nil ? .welcome : .locked
        try? FileManager.default.removeItem(at: Self.openedFiles)
        account = saved
        email = saved?.keys.email ?? ""
        address = saved == nil ? nil : Shared.defaults.string(forKey: Self.addressKey)
        let api = self.api
        reporter.send = { org, events in try await api.report(events, to: org) }
        Task {
            await api.configure(refreshToken: Keychain.read(.refreshToken).flatMap { String(data: $0, encoding: .utf8) },
                                saved: { Keychain.read(.refreshToken).flatMap { String(data: $0, encoding: .utf8) } }) { token in
                if let token { try? Keychain.save(Data(token.utf8), as: .refreshToken) } else { Keychain.delete(.refreshToken) }
            }
        }
    }

    private var deviceName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }

    // MARK: Biometrics

    public var biometryName: String? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        return switch context.biometryType {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        default: nil
        }
    }

    public var biometrySymbol: String { LAContext().biometryType == .touchID ? "touchid" : "faceid" }

    public func setBiometrics(enabled: Bool) throws {
        if enabled {
            guard let accountKey else { return }
            try Keychain.saveBiometricProtected(accountKey, as: .biometricAccountKey)
        } else {
            Keychain.delete(.biometricAccountKey)
        }
        biometricsEnabled = enabled
        Shared.defaults.set(enabled, forKey: Self.biometricsFlag)
    }

    // MARK: VaultSpec account: email + account password + emailed code

    /// A new VaultSpec account (the same account the authenticator uses). Cloud emails a code.
    public func signUp(email: String, password: String, confirmation: String) async throws {
        guard password.count >= Self.minimumPasswordLength else { throw Failure.passwordTooShort }
        guard password == confirmation else { throw Failure.passwordsDiffer }
        let email = email.trimmingCharacters(in: .whitespaces).lowercased()
        try await api.cloudRegister(email: email, password: password)
        startCode(email: email, password: password)
    }

    /// A sign-in waiting for approval on the user's phone, which shows `number` among two others.
    public struct SignInApproval: Equatable, Sendable {
        public let email: String
        public let number: Int
        public let requestId: String
        let pollToken: String
        public let expiresAt: Date
    }

    /// Checks once whether Cloud has version 2 accounts on.
    @discardableResult
    public func checkAccounts() async -> Bool {
        let check = v2Check ?? Task { [accounts] in await accounts.available() }
        v2Check = check
        let on = await check.value
        accountsV2 = on
        return on
    }

    /// The domains a version 2 account's username can be at.
    public nonisolated static let accountDomains = versionTwoDomains

    /// For the sign-up form: whether `name` can be taken at `domain`, and what to say about it. Nil if it couldn't be checked.
    public func checkName(_ name: String, domain: String) async -> (available: Bool, note: String)? {
        switch try? await accounts.checkName(name) {
        case .available(let name): (true, "\(name)@\(domain) is yours to take.")
        case .taken: (false, "That name is taken.")
        case .unavailable(let problem): (false, Self.nameProblems[problem] ?? "That name isn't available.")
        case nil: nil
        }
    }

    private nonisolated static let nameProblems = [
        "too_short": "Use at least 3 characters.",
        "too_long": "Use 40 characters or fewer.",
        "bad_character": "Use letters, numbers, dots, dashes and underscores.",
        "bad_start": "Start with a letter or number.",
        "bad_end": "End with a letter or number.",
        "double_separator": "Don't put two dots, dashes or underscores together.",
        "reserved": "That name isn't available.",
    ]

    /// A version 2 account: a username, and keys made on this device. Shows the account's recovery key next.
    public func createAccount(name: String, domain: String, password: String, confirmation: String) async throws {
        guard password.count >= Self.minimumPasswordLength else { throw Failure.passwordTooShort }
        guard password == confirmation else { throw Failure.passwordsDiffer }
        let made: (signedIn: SignedIn, recoveryKey: String)
        do {
            made = try await accounts.signUp(name: name.trimmingCharacters(in: .whitespaces), domain: domain, password: password)
        } catch AccountClientError.server(_, _, let message) {
            throw Failure.message(message)
        }
        email = made.signedIn.account.mainAddress ?? name
        showAccountKit(made.recoveryKey) { [weak self] in try await self?.finishSignInV2(made.signedIn, password: password) }
    }

    private func showAccountKit(_ recoveryKey: String, then: @escaping () async throws -> Void) {
        afterKit = then
        pendingRecoveryKey = recoveryKey
        pendingKitIsAccount = true
        phase = .recoveryKit
    }

    /// A username, address or (older accounts) email, and the password. Version 2 accounts sign in with OPAQUE, so the
    /// password never leaves the device; version 1 accounts sign in the old way, then move to version 2.
    public func signIn(email: String, password: String) async throws {
        if await checkAccounts() {
            let name = email.trimmingCharacters(in: .whitespaces)
            let result: SignInResult
            do {
                result = try await accounts.signIn(name: name, password: password)
            } catch AccountClientError.server(_, _, let message) {
                throw Failure.message(message)
            }
            switch result {
            case .signedIn(let signedIn): return try await finishSignInV2(signedIn, password: password)
            case .twoFactorRequired(let pending):
                pendingTwoFactor = pending
                self.email = name
                pendingCredentials = (name, password)
                phase = .verifyAuthenticator(name)
                return
            case .failed(let legacy):
                if !legacy { throw Failure.message("Wrong username or password.") }
            }
        }
        try await signInV1(email: email, password: password)
    }

    private func finishSignInV2(_ signedIn: SignedIn, password: String) async throws {
        v2 = signedIn
        accountV2 = true
        try await finishSignIn(APIClient.CloudTokens(accessToken: signedIn.session.accessToken, refreshToken: signedIn.session.refreshToken),
                               password: password)
    }

    /// Password step of the old sign-in: Cloud checks it, then asks the user's phone to approve when they
    /// have one set up, or emails a code, or asks for the authenticator app's.
    private func signInV1(email: String, password: String) async throws {
        let email = email.trimmingCharacters(in: .whitespaces).lowercased()
        let login = try await api.cloudLogin(email: email, password: password, approval: true)
        startSignIn(login, email: email, password: password)
    }

    private func startSignIn(_ login: APIClient.CloudLogin, email: String, password: String) {
        switch login {
        case .approvalPending(let requestId, let number, let pollToken, let expiresAt):
            self.email = email
            pendingCredentials = (email, password)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let expires = formatter.date(from: expiresAt) ?? ISO8601DateFormatter().date(from: expiresAt) ?? .now.addingTimeInterval(120)
            phase = .approveSignIn(SignInApproval(email: email, number: number, requestId: requestId,
                                                  pollToken: pollToken, expiresAt: expires))
        case .totpRequired: startCode(email: email, password: password, totp: true)
        case .codeSent: startCode(email: email, password: password)
        }
    }

    /// Sends a fresh request to the phone.
    public func requestApprovalAgain() async throws {
        guard let (email, password) = pendingCredentials else { return cancelSignUp() }
        startSignIn(try await api.cloudLogin(email: email, password: password, approval: true), email: email, password: password)
    }

    /// From the approval screen: an emailed or authenticator code instead.
    public func useCodeInstead() async throws {
        guard let (email, password) = pendingCredentials else { return cancelSignUp() }
        startSignIn(try await api.cloudLogin(email: email, password: password), email: email, password: password)
    }

    /// Asks whether the phone has answered. True once signed in; throws if it was denied or expired.
    public func checkApproval() async throws -> Bool {
        guard case .approveSignIn(let approval) = phase, let (_, password) = pendingCredentials else { return false }
        guard let cloud = try await api.cloudApproval(id: approval.requestId, pollToken: approval.pollToken) else { return false }
        // The phone may have been answered after this screen moved on
        guard case .approveSignIn(let current) = phase, current.requestId == approval.requestId else { return false }
        try await afterOldSignIn(cloud, password: password)
        return true
    }

    private func startCode(email: String, password: String, totp: Bool = false) {
        self.email = email
        pendingCredentials = (email, password)
        phase = totp ? .verifyAuthenticator(email) : .verifyEmail(email)
    }

    public func resendCode() async throws {
        guard let pendingCredentials else { return }
        try await api.cloudLogin(email: pendingCredentials.email, password: pendingCredentials.password)
    }

    /// The emailed, authenticator or recovery code: signs in to Cloud, then to Pass; unlocks, or sets Pass up the first time.
    public func verify(code: String) async throws {
        guard let (email, password) = pendingCredentials else { return }
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pending = pendingTwoFactor {
            let signedIn: SignedIn
            do {
                signedIn = try await accounts.completeTwoFactor(pending, code: code)
            } catch AccountClientError.server(_, _, let message) {
                throw Failure.message(message)
            }
            pendingTwoFactor = nil
            return try await finishSignInV2(signedIn, password: password)
        }
        try await afterOldSignIn(try await api.cloudVerify(email: email, password: password, code: code), password: password)
    }

    /// The old sign-in is done. With version 2 on, the account moves to it now, with the password just checked.
    private func afterOldSignIn(_ cloud: APIClient.CloudTokens, password: String) async throws {
        guard await checkAccounts() else { return try await finishSignIn(cloud, password: password) }
        let session = AccountSession(accessToken: cloud.accessToken, refreshToken: cloud.refreshToken)
        let up = try await accounts.upgrade(session: session, password: password)
        accountV2 = true
        v2 = SignedIn(session: session, account: up.account, accountKey: up.accountKey)
        showAccountKit(up.recoveryKey) { [weak self] in try await self?.finishSignIn(cloud, password: password) }
    }

    /// After the second step (a code or the phone's approval): a Pass session, then the vault.
    private func finishSignIn(_ cloud: APIClient.CloudTokens, password: String) async throws {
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
            // The account's recovery key reaches the vault (its key is sealed under the account key), so no second kit
            if v2 != nil { return try await finishSignUp() }
            pendingRecoveryKey = VSP.recoveryKeyText(created.recoveryKey)
            pendingKitIsAccount = false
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
        guard let (accountKey, privateKeys) = try? VSP.unlock(
            masterKey: master, accountKeyPassword: session.account.account_key_password,
            privateKeys: session.account.private_keys
        ) else {
            // The account password changed (or was recovered) since the vault was last sealed with it
            if (try? await resealFromAccountKey(session.account, password: password)) == true {
                pendingCredentials = nil
                return await syncAndPrepare()
            }
            pendingSession = session
            phase = .unlockPassword(previous: true)
            return
        }
        // Errors from here on (saving to this device) are shown as they are, not as a wrong password
        try open(session.account, accountKey: accountKey, keys: privateKeys)
        pendingCredentials = nil
        await syncAndPrepare()
    }

    /// Version 2: Pass's account key, sealed under the VaultSpec account key, so the account's recovery key (and a
    /// password changed elsewhere) can still open the vault. Stored once per account key.
    private func linkPassKey() async {
        guard let signedIn = v2, let accountKey else { return }
        if let stored = try? accounts.productKey(signedIn, product: "pass"), stored == accountKey { return }
        do {
            try await accounts.setProductKey(signedIn, product: "pass", key: accountKey)
            v2 = SignedIn(session: signedIn.session, account: try await accounts.account(session: signedIn.session), accountKey: signedIn.accountKey)
        } catch {}                              // tried again at the next sign-in
    }

    /// The vault was sealed with an earlier account password. With a version 2 sign-in, Pass's key comes from the
    /// account key instead, and the vault is sealed again with the current password. False if that isn't possible.
    private func resealFromAccountKey(_ keys: APIClient.AccountKeys, password: String) async throws -> Bool {
        guard let signedIn = v2, let key = try accounts.productKey(signedIn, product: "pass") else { return false }
        let privates = try VSP.decryptJSON(VSP.PrivateKeys.self, key, keys.private_keys, aad: VSP.AAD.privateKeys)
        let credentials = try await Task.detached(priority: .userInitiated) {
            try VSP.credentials(password: password, accountKey: key)
        }.value
        guard let salt = Data(base64URL: credentials.salt), let authKey = Data(base64URL: credentials.auth_key) else { return false }
        let signature = try VSP.sign(privates, VSP.resetUnlockMessage(userID: keys.user_id, salt: salt, authKey: authKey))
        let reauth = try await accounts.reauth(session: signedIn.session, password: password)
        try await api.resetSecondPassword(cloudToken: signedIn.session.accessToken, proof: .reauthToken(reauth), new: credentials,
                                          signature: signature, unlockMode: "account")
        var updated = keys
        updated.kdf = credentials.kdf
        updated.salt = credentials.salt
        updated.account_key_password = credentials.account_key_password
        updated.unlock_mode = "account"
        try open(updated, accountKey: key, keys: privates)
        return true
    }

    /// After the recovery kit: creates the Pass account and opens it.
    public func finishSignUp() async throws {
        // Kept until it works, so Continue can be pressed again after a failure
        if let then = afterKit {
            afterKit = nil
            do { try await then() } catch { if afterKit == nil { afterKit = then }; throw error }
            return
        }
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
    public func unlockSignedIn(password: String) async throws {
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

    public func cancelSignUp() {
        afterKit = nil
        pendingTwoFactor = nil
        v2 = nil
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
    func freshCloudAccess(_ candidate: String? = nil) async throws -> String {
        guard let saved = Keychain.read(.cloudRefreshToken).flatMap({ String(data: $0, encoding: .utf8) }) else {
            if let candidate { return candidate }
            throw APIClient.Failure.signedOut
        }
        do {
            // Not cancellable, for the same reason as Pass's own refresh: the swapped token must be saved
            let api = api
            return try await Task {
                let tokens = try await api.cloudRefresh(saved)
                try? Keychain.save(Data(tokens.refreshToken.utf8), as: .cloudRefreshToken)
                return tokens.accessToken
            }.value
        } catch let failure as APIClient.Failure where failure.status == 401 {
            throw Failure.message("Your VaultSpec sign-in has expired. Sign out and sign in again to change it.")
        }
    }

    // MARK: Lock, unlock

    /// Works offline: the password opens the account key saved on this device.
    public func unlock(password: String) async throws {
        guard let account else { phase = .welcome; return }
        let master = try await masterKey(password: password, salt: account.keys.salt, params: account.keys.kdf)
        guard let (accountKey, privateKeys) = try? VSP.unlock(
            masterKey: master, accountKeyPassword: account.keys.account_key_password, privateKeys: account.keys.private_keys
        ) else { throw Failure.wrongPassword }
        try open(account.keys, accountKey: accountKey, keys: privateKeys)
        await syncAndPrepare()
    }

    /// - Parameter reason: completes "… is trying to": what the Touch ID prompt says the unlock is for.
    public func unlockWithBiometrics(reason: String = "Unlock VaultSpec Pass") async throws {
        guard let account else { return }
        let key = try await Task.detached(priority: .userInitiated) {
            try Keychain.readBiometricProtected(.biometricAccountKey, reason: reason)
        }.value
        let keys = try VSP.decryptJSON(VSP.PrivateKeys.self, key, account.keys.private_keys, aad: VSP.AAD.privateKeys)
        try open(account.keys, accountKey: key, keys: keys)
        await syncAndPrepare()
    }

    /// The account key, sealed to a paired browser extension's X-Wing key (BrowserLink): the only way the key
    /// leaves the store. The caller checks pairing and gets the user's approval first.
    public func sealAccountKeyForBrowser(publicKey: Data, email: String, nonce: String) throws -> (ciphertext: Data, sealed: VSP.Envelope) {
        guard phase == .unlocked, let accountKey else { throw Failure.message("VaultSpec Pass is locked.") }
        return try BrowserLink.seal(accountKey: accountKey, to: publicKey, email: email, nonce: nonce)
    }

    public func lock() {
        guard phase == .unlocked, !isDemo else { return }
        v2 = nil
        accountKey = nil
        privateKeys = nil
        keyPins = nil
        fetchedKeys = [:]
        orgPins = nil
        orgProblems = [:]
        askedTwoStep = false
        forgetKeys()
        orgs = []
        orgInvites = []
        links = []
        sharedVaults = []
        breachCheck = nil
        vaults = []
        items = []
        try? FileManager.default.removeItem(at: Self.openedFiles)
        phase = .locked
    }

    public func signOut() async {
        v2 = nil
        accountV2 = false
        await reporter.flush()
        reporter.clear()
        await api.logout()
        if let cloud = Keychain.read(.cloudRefreshToken).flatMap({ String(data: $0, encoding: .utf8) }) {
            await api.cloudLogout(cloud)
        }
        LocalStore.eraseAll()
        try? FileManager.default.removeItem(at: Self.openedFiles)
        selectVault(nil)
        Shared.defaults.removeObject(forKey: Self.biometricsFlag)
        CredentialIdentities.clear()
        biometricsEnabled = false
        account = nil
        cache = .empty
        accountKey = nil
        privateKeys = nil
        forgetKeys()
        vaults = []
        items = []
        email = ""
        keepAddress(nil)
        askedAddress = false
        twoFactorToken = nil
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

    #if DEBUG
    /// Opens `DemoVault` without an account or a server, for screenshots and screen recordings.
    public func loadDemo() {
        struct Demo: Decodable {
            struct Vault: Decodable { let id, name, icon, role: String }
            struct Entry: Decodable { let vault: String; let payload: ItemPayload }
            let email: String
            let vaults: [Vault]
            let items: [Entry]
        }
        guard let demo = try? JSONDecoder().decode(Demo.self, from: Data(DemoVault.json.utf8)) else { return }
        isDemo = true
        email = demo.email
        vaults = demo.vaults.map { VaultInfo(id: $0.id, name: $0.name, role: $0.role, key: Data(count: 32), icon: $0.icon) }
        items = demo.items.enumerated().map { Item(id: "demo-\($0.offset)", vaultID: $0.element.vault, version: 1, payload: $0.element.payload) }
            .sorted { $0.payload.displayTitle.localizedCaseInsensitiveCompare($1.payload.displayTitle) == .orderedAscending }
        selectVault(nil)
        let day = 86_400.0
        func link(_ title: String, _ emails: [String], once: Bool, views: Int, days: Double, _ status: ItemLink.Status = .active) -> ItemLink? {
            items.first { $0.payload.title == title }.map {
                ItemLink(id: "link-\(title)", itemID: $0.id, title: title, type: $0.payload.type, url: ItemLinkCrypto.url("demo", "demo"), emails: emails,
                         once: once, views: views, expires: .now.addingTimeInterval(days * day), status: status)
            }
        }
        links = [link("Home Wi-Fi", [], once: false, views: 3, days: 14), link("Netflix", ["maya@example.com"], once: false, views: 0, days: 7),
                 link("GitHub", [], once: true, views: 1, days: 30, .opened)].compactMap { $0 }
        sharedVaults = [.init(id: "v-family", people: 2, invites: 0), .init(id: "v-work", people: 1, invites: 1)]
        phase = .unlocked
    }
    #endif

    // MARK: Sync

    /// Runs on its own, not as part of the screen that unlocked: that screen goes away as the vault opens, and
    /// would cancel the first sync with it.
    private func syncAndPrepare() async {
        await Task { await prepare() }.value
    }

    private func prepare() async {
        await linkPassKey()
        await loadAddress()
        await sync()
        // Every account starts with one vault
        if lastSyncError == nil, !vaults.contains(where: { $0.orgID == nil }) {
            try? await createVault(named: "Personal")
        }
    }

    /// Asked Cloud for the account's address since the app started.
    @ObservationIgnored private var askedAddress = false

    private func keepAddress(_ main: String?) {
        address = main
        if let main { Shared.defaults.set(main, forKey: Self.addressKey) } else { Shared.defaults.removeObject(forKey: Self.addressKey) }
    }

    /// The account's main address, from this sign-in when there was one, else from Cloud, once each launch.
    private func loadAddress() async {
        guard isApp, accountV2, !isDemo, v2 != nil || !askedAddress else { return }
        do {
            let main: String?
            if let signedIn = v2 {
                main = signedIn.account.username == nil ? nil : signedIn.account.mainAddress
            } else {
                let account = try await accounts.account(session: AccountSession(accessToken: try await twoFactorAccess(), refreshToken: ""))
                main = account.username == nil ? nil : account.mainAddress
            }
            guard phase == .unlocked else { return }
            askedAddress = true
            keepAddress(main)
        } catch {}                              // what's known stays shown
    }

    /// Asked Cloud about two-step sign-in since unlocking.
    @ObservationIgnored var askedTwoStep = false

    public func sync() async {
        guard phase == .unlocked, !isSyncing, !isDemo else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            try await fetchChanges()
            lastSyncError = nil
            guard isApp else { return }
            if await twoStepIsOn() { try await fetchChanges() }
            // Neither may hold up or fail the vault itself
            await checkOrgs()
            rebuild()
            if let invites = try? await api.orgInvites(), phase == .unlocked { orgInvites = invites }
            if await makePrivateVaults() { try await fetchChanges() }
            Task { await changeStaleKeys() }
            Task { try? await loadShared() }
        } catch let failure as APIClient.Failure where failure.code == "unauthorized" {
            lastSyncError = failure.message
        } catch is CancellationError {
            // Whoever asked went away; the next sync picks up from here
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    private func fetchChanges() async throws {
        let result = try await api.sync(since: cache.revision)
        guard phase == .unlocked else { return }
        cache.apply(result)
        try? LocalStore.save(cache: cache)
        rebuild()
    }

    /// A sync already under way may have asked before the change: wait for it, then sync again.
    func syncAfterChange() async {
        while isSyncing { try? await Task.sleep(for: .milliseconds(50)) }
        await sync()
    }

    /// Decrypts the cache into vaults and items. Anything that doesn't open is skipped, not fatal.
    func rebuild() {
        guard privateKeys != nil else { return }
        orgs = (cache.orgs ?? []).filter { $0.status != "removed" }.map { OrgInfo(remote: $0, problem: orgProblems[$0.id]) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        var opened: [VaultInfo] = []
        for vault in cache.vaults.values {
            guard let key = openKey(vault) else { continue }
            struct Metadata: Decodable { let name: String?; let icon: String? }
            let meta = vault.metadata.flatMap { try? VSP.decryptJSON(Metadata.self, key, $0, aad: VSP.AAD.vault(vault.id)) }
            let routes = vault.teams ?? [], myTeams = cache.orgs?.first { $0.id == vault.org_id }?.teams ?? []
            let role = VaultKeys.highest([vault.role] + routes.map(\.role))
            let manager = role == "owner" || role == "admin"
            let readOnly = orgs.first { $0.id == vault.org_id }?.isReadOnly ?? false
            opened.append(VaultInfo(id: vault.id, name: meta?.name ?? "Vault", role: role, key: key, icon: meta?.icon ?? "",
                                    epoch: vault.key_epoch ?? 1, addedBy: vault.role == "owner" ? nil : vault.wrapped_key == nil ? routes.first?.added_by : vault.added_by,
                                    invitesReady: manager ? vault.invites_ready ?? 0 : 0, orgID: vault.org_id,
                                    isPrivateWork: vault.kind == "private",
                                    canDelete: vault.org_id == nil ? vault.role == "owner" : manager && !readOnly && vault.kind != "private"
                                        && orgs.contains { $0.id == vault.org_id && ["owner", "admin"].contains($0.remote.role) },
                                    through: routes.map { r in myTeams.first { $0.id == r.team_id }?.name ?? "A team" },
                                    isDirect: vault.wrapped_key != nil, needsNewKey: vault.needs_new_key ?? false,
                                    keyProblem: vault.needs_new_key == true ? keyProblems[vault.id] : nil, isReadOnly: readOnly))
        }
        // Personal vaults first, yours before others'; then each organisation's, your private work vault first
        let place = Dictionary(uniqueKeysWithValues: orgs.enumerated().map { ($1.id, $0 + 1) })
        func order(_ v: VaultInfo) -> (Int, Int, String) {
            (v.orgID.map { place[$0] ?? .max } ?? 0, (v.orgID == nil ? v.isOwner : v.isPrivateWork) ? 0 : 1, v.name)
        }
        vaults = opened.sorted { order($0) < order($1) }
        if let selectedVaultID, !vaults.contains(where: { $0.id == selectedVaultID }) { selectVault(nil) }
        let byID = Dictionary(uniqueKeysWithValues: vaults.map { ($0.id, $0) })
        items = cache.items.values.compactMap { remote in
            // Both item formats (protocol §8.2); version 1 only while the vault is at epoch 1
            guard let vault = byID[remote.vault_id], let data = remote.data,
                  let plaintext = try? VSPOrg.openItem(data, vaultKey: vault.key, epoch: vault.epoch, vault: vault.id, item: remote.id),
                  let payload = try? JSONDecoder().decode(ItemPayload.self, from: plaintext)
            else { return nil }
            return Item(id: remote.id, vaultID: remote.vault_id, version: remote.version, payload: payload)
        }
        .sorted { $0.payload.displayTitle.localizedCaseInsensitiveCompare($1.payload.displayTitle) == .orderedAscending }
        CredentialIdentities.update(items)
    }

    /// Forgets a vault on this device at once (you left it); the next sync confirms.
    func dropVault(_ id: String) {
        cache.vaults[id] = nil
        cache.items = cache.items.filter { $0.value.vault_id != id }
        try? LocalStore.save(cache: cache)
        if selectedVaultID == id { selectVault(nil) }
        rebuild()
    }

    // MARK: Editing

    // MARK: Vaults

    public func selectVault(_ id: String?) {
        selectedVaultID = id
        Shared.defaults.set(id, forKey: Self.selectedVaultKey)
    }

    func vaultMetadata(_ key: Data, id: String, name: String, icon: String) throws -> VSP.Envelope {
        var fields = ["name": name.trimmingCharacters(in: .whitespacesAndNewlines)]
        if !icon.isEmpty { fields["icon"] = icon }
        return try VSP.encryptJSON(key, fields, aad: VSP.AAD.vault(id))
    }

    /// A new vault owned by this account. Returns its id.
    @discardableResult
    public func createVault(named name: String, icon: String = "", org: OrgInfo? = nil) async throws -> String {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure.message("Give the vault a name.") }
        if let org {
            let id = UUID().uuidString.lowercased()
            try await postOrgVault(id, org: org.id, kind: "shared", name: name, icon: icon)
            await syncAfterChange()
            return id
        }
        guard let privateKeys, let account else { throw Failure.message("Unlock first.") }
        let id = UUID().uuidString.lowercased()
        let key = Data.random(32)
        try await api.createVault(
            id: id,
            metadata: try vaultMetadata(key, id: id, name: name, icon: icon),
            wrappedKey: try VSP.wrapVaultKey(key, for: try privateKeys.publicKeys(), vault: id, user: account.keys.user_id)
        )
        await sync()
        return id
    }

    public func updateVault(_ vault: VaultInfo, name: String, icon: String) async throws {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure.message("Give the vault a name.") }
        try await withKey(vault.id) { v in
            try await api.updateVault(id: v.id, metadata: try vaultMetadata(v.key, id: v.id, name: name, icon: icon), keyEpoch: v.epoch)
        }
        await sync()
    }

    /// Deletes the vault and everything in it, for everyone it's shared with. Owner only.
    public func deleteVault(_ vault: VaultInfo) async throws {
        if vault.isOwner, vaults.filter(\.isOwner).count <= 1 { throw Failure.message("You need at least one vault of your own.") }
        try await api.deleteVault(id: vault.id)
        if selectedVaultID == vault.id { selectVault(nil) }
        await sync()
    }

    /// Moves an item to another vault, with its files. It gets a new id there.
    @discardableResult
    public func move(_ item: Item, to vaultID: String) async throws -> Item {
        guard vaults.contains(where: { $0.id == vaultID && $0.canEdit }) else {
            throw Failure.message("Choose a vault you can edit.")
        }
        guard vaults.first(where: { $0.id == item.vaultID })?.canEdit == true else { throw readOnly(item.vaultID) }
        let newID = UUID().uuidString.lowercased()
        do {
            let remote = try await sealAndSend(item.payload, vault: vaultID, id: newID) { target, data in
                try await api.moveItem(vault: item.vaultID, item: item.id, expectedVersion: item.version,
                                       toVault: vaultID, toItem: newID, data: data, toKeyEpoch: target.epoch)
            }
            cache.items[item.id] = nil
            cache.items[newID] = remote
            try? LocalStore.save(cache: cache)
            rebuild()
            return Item(id: newID, vaultID: vaultID, version: remote.version, payload: item.payload)
        } catch let failure as APIClient.Failure where failure.code == "version_conflict" {
            await sync()
            throw Failure.conflict
        } catch let failure as APIClient.Failure where Self.lostAccess.contains(failure.code) {
            await sync()
            throw Failure.readOnly
        }
    }

    /// Why a vault can't be changed: its organisation's plan, or your own role.
    func readOnly(_ vaultID: String) -> Failure {
        guard let vault = vaults.first(where: { $0.id == vaultID }), vault.isReadOnly, let org = org(of: vault) else { return .readOnly }
        return .message(org.readOnlyReason)
    }

    /// The server refused a change because the plan ran out since the last sync: sync, so the vault looks read-only too.
    func noticeReadOnly(_ error: Error, _ vaultID: String) async {
        guard (error as? APIClient.Failure)?.code == "read_only", vaults.first(where: { $0.id == vaultID })?.canEdit == true else { return }
        await syncAfterChange()
    }

    /// Answers that mean you lost access to a vault.
    static let lostAccess: Set<String> = ["forbidden", "not_found"]

    // MARK: Activity

    /// Tells a work vault's organisation that a secret of this item was shown, copied or used. Nothing for personal vaults.
    public func report(_ what: Reported, _ item: Item) {
        guard !isDemo, let org = vaults.first(where: { $0.id == item.vaultID })?.orgID else { return }
        reporter.add(.init(type: what.rawValue, vault_id: item.vaultID, item_id: item.id), org: org)
    }

    public func reportExport(_ exported: [VaultInfo]) {
        guard !isDemo else { return }
        for vault in exported { if let org = vault.orgID { reporter.add(.init(type: "vault.exported", vault_id: vault.id, item_id: nil), org: org) } }
    }

    // MARK: Items

    /// Creates or updates an item. `newFiles` are encrypted and uploaded first, then listed in the item;
    /// `removed` files are deleted once the item no longer lists them. A stale version syncs and throws `.conflict`.
    @discardableResult
    public func save(_ payload: ItemPayload, existing: Item?, vaultID: String, newFiles: [NewFile] = [],
              removed: [Attachment] = []) async throws -> Item {
        guard let vault = vaults.first(where: { $0.id == vaultID }) else { throw VSP.Failure.badKey }
        // Every write comes through here (the app, AutoFill, vsp, MCP): viewers can't change anything
        guard vault.canEdit else { throw readOnly(vaultID) }
        let id = existing?.id ?? UUID().uuidString.lowercased()
        #if DEBUG
        // The demo vault stays in memory: it must never reach the server with a real session's token.
        if isDemo {
            let item = Item(id: id, vaultID: vaultID, version: (existing?.version ?? 0) + 1, payload: payload)
            items = items.filter { $0.id != id } + [item]
            return item
        }
        #endif
        try await checkKey(vault)   // before uploading any files
        var uploaded: [Attachment] = []
        do {
            for file in newFiles { uploaded.append(try await upload(file, vault: vaultID, item: id)) }
        } catch {
            await discard(uploaded, vault: vaultID)
            await noticeReadOnly(error, vaultID)
            throw error
        }
        var final = payload
        if !newFiles.isEmpty || !removed.isEmpty {
            final.attachments = payload.attachments.filter { kept in !removed.contains { $0.id == kept.id } } + uploaded
        }
        do {
            let remote = try await sealAndSend(final, vault: vaultID, id: id) { vault, data in
                try await api.putItem(vault: vaultID, item: id, data: data, expectedVersion: existing?.version ?? 0, keyEpoch: vault.epoch)
            }
            cache.items[id] = remote
            try? LocalStore.save(cache: cache)
            rebuild()
            await discard(removed, vault: vaultID)
            return Item(id: id, vaultID: vaultID, version: remote.version, payload: final)
        } catch let failure as APIClient.Failure where failure.code == "version_conflict" {
            await discard(uploaded, vault: vaultID)
            await sync()
            throw Failure.conflict
        } catch let failure as APIClient.Failure where Self.lostAccess.contains(failure.code) {
            await discard(uploaded, vault: vaultID)
            await sync()
            throw Failure.readOnly
        } catch {
            await discard(uploaded, vault: vaultID)
            throw error
        }
    }

    /// Encrypts and uploads many new items, six at a time (import). `progress` gets the count done so far.
    /// Returns how many couldn't be saved.
    public func importItems(_ payloads: [ItemPayload], into vaultID: String, progress: (Int) -> Void = { _ in }) async throws -> Int {
        guard let vault = vaults.first(where: { $0.id == vaultID && $0.canEdit }) else {
            throw Failure.message("Choose a vault you can edit.")
        }
        #if DEBUG
        if isDemo {
            items += payloads.map { Item(id: UUID().uuidString.lowercased(), vaultID: vaultID, version: 1, payload: $0) }
            progress(payloads.count)
            return 0
        }
        #endif
        try await checkKey(vault)
        let api = api
        var failed = 0, done = 0, next = 0
        await withTaskGroup(of: (String, APIClient.RemoteItem?).self) { group in
            func start() {
                guard next < payloads.count else { return }
                let payload = payloads[next]
                next += 1
                group.addTask { [self] in
                    let id = UUID().uuidString.lowercased()
                    return (id, try? await sealAndSend(payload, vault: vaultID, id: id) { vault, data in
                        try await api.putItem(vault: vaultID, item: id, data: data, expectedVersion: 0, keyEpoch: vault.epoch)
                    })
                }
            }
            for _ in 0..<6 { start() }
            while let (id, remote) = await group.next() {
                if let remote { cache.items[id] = remote } else { failed += 1 }
                done += 1
                progress(done)
                start()
            }
        }
        try? LocalStore.save(cache: cache)
        rebuild()
        return failed
    }

    private func discard(_ files: [Attachment], vault: String) async {
        for file in files { try? await api.deleteAttachment(vault: vault, id: file.id) }
    }

    /// Encrypts the file with a new key of its own and uploads it straight to storage.
    private func upload(_ file: NewFile, vault: String, item: String) async throws -> Attachment {
        guard file.data.count <= VSP.attachmentMaxBytes else { throw Failure.message("“\(file.name)” is over 25 MB.") }
        let id = UUID().uuidString.lowercased()
        let key = Data.random(32)
        let data = file.data
        let blob = try await Task.detached(priority: .userInitiated) { try VSP.encryptAttachment(key, data, id: id) }.value
        let slot = try await api.newAttachment(vault: vault, item: item, id: id, size: blob.count)
        try await api.upload(to: slot.upload_url, headers: slot.upload_headers ?? [:], blob: blob)
        do {
            try await api.completeAttachment(vault: vault, id: id)
        } catch let failure as APIClient.Failure where failure.code == "upload_missing" {
            try await Task.sleep(for: .milliseconds(1500))
            try await api.completeAttachment(vault: vault, id: id)
        }
        return Attachment(id: id, name: file.name, mime: file.mime, size: file.data.count, key: key.base64URL)
    }

    /// Downloads and decrypts a file to a temporary folder, for Quick Look or sharing. Deleted on lock.
    public func open(_ file: Attachment, in item: Item) async throws -> URL {
        let folder = Self.openedFiles.appendingPathComponent(file.id, isDirectory: true)
        let name = String(file.name.map { "/:\0".contains($0) ? "_" : $0 }.prefix(120))
        let target = folder.appendingPathComponent(name.isEmpty ? "file" : name)
        if let size = try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int, size == file.size { return target }
        let link = try await api.attachmentDownload(vault: item.vaultID, id: file.id)
        let blob = try await api.download(from: link.download_url)
        guard let key = Data(base64URL: file.key) else { throw Failure.message("“\(file.name)” couldn't be decrypted.") }
        let plain: Data
        do {
            plain = try await Task.detached(priority: .userInitiated) { try VSP.decryptAttachment(key, blob, id: file.id) }.value
        } catch {
            throw Failure.message("“\(file.name)” couldn't be decrypted.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try plain.write(to: target, options: [.atomic, .completeFileProtection])
        return target
    }

    public func storageUsage() async throws -> APIClient.StorageUsage { try await api.storageUsage() }

    public func delete(_ item: Item) async throws {
        #if DEBUG
        if isDemo { items.removeAll { $0.id == item.id }; return }
        #endif
        guard vaults.first(where: { $0.id == item.vaultID })?.canEdit == true else { throw readOnly(item.vaultID) }
        do {
            try await api.deleteItem(vault: item.vaultID, item: item.id, expectedVersion: item.version)
            cache.items[item.id] = nil
            try? LocalStore.save(cache: cache)
            rebuild()
        } catch let failure as APIClient.Failure where failure.code == "version_conflict" {
            await sync()
            throw Failure.conflict
        } catch {
            await noticeReadOnly(error, item.vaultID)
            throw error
        }
    }

    // MARK: Account

    public var usesSecondPassword: Bool { account?.keys.usesSecondPassword == true }

    private func checkNew(_ new: String, _ confirmation: String) throws {
        guard new.count >= Self.minimumPasswordLength else { throw Failure.passwordTooShort }
        guard new == confirmation else { throw Failure.passwordsDiffer }
    }

    private func checkNewSecond(_ new: String, _ confirmation: String) throws {
        let least = rules.secondPasswordLength
        guard new.count >= least else { throw Failure.message("Use at least \(least) characters.") }
        try checkNew(new, confirmation)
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

    /// Checks the VaultSpec account password; throws if it's wrong. Version 1 accounts send it to Cloud; version 2
    /// accounts prove it with OPAQUE (/v2/reauth), and the reauth token stands in for it at Pass.
    private func accountPasswordProof(_ password: String, access: String) async throws -> APIClient.AccountProof {
        if accountV2 {
            do {
                return .reauthToken(try await accounts.reauth(session: AccountSession(accessToken: access, refreshToken: ""), password: password))
            } catch AccountError.WrongPassword {
                throw Failure.message("Incorrect account password.")
            }
        }
        do {
            try await api.cloudVerifyPassword(accessToken: access, password: password)
        } catch let failure as APIClient.Failure where failure.code == "invalid_credentials" {
            throw Failure.message("Incorrect account password.")
        }
        return .password(password)
    }

    /// The VaultSpec account password (also the authenticator's). Re-seals the vault too when it unlocks it.
    public func changeAccountPassword(current: String, new: String, confirmation: String) async throws {
        let least = accountV2 ? Self.minimumPasswordLength : 8
        guard new.count >= least else { throw Failure.message("Use at least \(least) characters.") }
        guard new == confirmation else { throw Failure.passwordsDiffer }
        // Check before changing anything, so the vault never ends up sealed with a password it doesn't know
        let currentMaster = usesSecondPassword ? nil
            : try await verifyUnlockPassword(current, error: .message("Incorrect account password."))
        if accountV2 {
            let refresh = Keychain.read(.cloudRefreshToken).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let session = AccountSession(accessToken: try await freshCloudAccess(), refreshToken: refresh)
            let next: AccountSession
            do {
                next = try await accounts.changePassword(session: session, account: try await accounts.account(session: session),
                                                         current: current, new: new)
            } catch AccountError.WrongPassword {
                throw Failure.message("Incorrect account password.")
            }
            try? Keychain.save(Data(next.refreshToken.utf8), as: .cloudRefreshToken)
        } else {
            let tokens = try await api.cloudChangePassword(accessToken: try await freshCloudAccess(), current: current, new: new)
            try? Keychain.save(Data(tokens.refreshToken.utf8), as: .cloudRefreshToken)
        }
        if let currentMaster { try await reseal(currentMaster: currentMaster, password: new, mode: "account") }
    }

    // MARK: Two-step sign-in (VaultSpec account)

    /// A Cloud access token shared by the two-step sign-in calls for a few minutes (refresh tokens work once).
    @ObservationIgnored private var twoFactorToken: (value: Task<String, Error>, until: Date)?

    private func twoFactorAccess() async throws -> String {
        if let token = twoFactorToken, token.until > .now { return try await token.value.value }
        let task = Task { try await freshCloudAccess() }
        twoFactorToken = (task, .now.addingTimeInterval(600))
        do { return try await task.value } catch { twoFactorToken = nil; throw error }
    }

    public func twoFactor() async throws -> APIClient.TwoFactorState {
        try await api.cloudTwoFactor(accessToken: try await twoFactorAccess())
    }

    public func totpSetup(password: String, method: String) async throws -> APIClient.TotpSetup {
        guard !password.isEmpty else { throw Failure.message("Enter your account password.") }
        return try await api.cloudTotpSetup(accessToken: try await twoFactorAccess(), password: password, method: method)
    }

    public func totpSetupClaimed() async throws -> Bool {
        try await api.cloudTotpSetupClaimed(accessToken: try await twoFactorAccess())
    }

    public func totpEnable(code: String? = nil) async throws -> APIClient.TwoFactorState {
        let digits = code?.filter { !$0.isWhitespace }
        let state = try await api.cloudTotpEnable(accessToken: try await twoFactorAccess(), code: digits?.isEmpty == false ? digits : nil)
        askedTwoStep = false            // an organisation may have been waiting for this
        Task { await syncAfterChange() }
        return state
    }

    public func totpDisable(password: String, code: String) async throws -> APIClient.TwoFactorState {
        try await api.cloudTotpDisable(accessToken: try await twoFactorAccess(), password: password,
                                       code: code.trimmingCharacters(in: .whitespaces))
    }

    public func newRecoveryCodes(password: String, code: String) async throws -> APIClient.TwoFactorState {
        try await api.cloudNewRecoveryCodes(accessToken: try await twoFactorAccess(), password: password,
                                            code: code.trimmingCharacters(in: .whitespaces))
    }

    /// Extra security: from now on a second password, not the account password, unlocks the vault.
    public func addSecondPassword(accountPassword: String, new: String, confirmation: String) async throws {
        guard !usesSecondPassword else { return }
        try checkNewSecond(new, confirmation)
        let master = try await verifyUnlockPassword(accountPassword, error: .message("Incorrect account password."))
        guard new != accountPassword else { throw Failure.message("Use a different password from your account password.") }
        try await reseal(currentMaster: master, password: new, mode: "second_password")
        Task { await syncAfterChange() }            // an organisation may have been waiting for this
    }

    public func changeSecondPassword(current: String, new: String, confirmation: String) async throws {
        try checkNewSecond(new, confirmation)
        let master = try await verifyUnlockPassword(current, error: .message("Incorrect second password."))
        try await reseal(currentMaster: master, password: new, mode: "second_password")
    }

    /// Forgot the second password: sets a new one from here, where the vault is open, with the account password.
    /// Signed with the account's keys, so only a device with the open vault can do it. There's no email reset.
    public func resetSecondPassword(accountPassword: String, new: String, confirmation: String) async throws {
        guard usesSecondPassword, var updated = account, let accountKey, let privateKeys else {
            throw Failure.message("Unlock your vault first.")
        }
        try checkNewSecond(new, confirmation)
        guard new != accountPassword else { throw Failure.message("Use a different password from your account password.") }
        let credentials = try await Task.detached(priority: .userInitiated) {
            try VSP.credentials(password: new, accountKey: accountKey)
        }.value
        guard let salt = Data(base64URL: credentials.salt), let authKey = Data(base64URL: credentials.auth_key) else {
            throw Failure.message("Couldn't set the new password. Try again.")
        }
        let signature = try VSP.sign(privateKeys, VSP.resetUnlockMessage(userID: updated.keys.user_id, salt: salt, authKey: authKey))
        let access = try await freshCloudAccess()
        let proof = try await accountPasswordProof(accountPassword, access: access)
        do {
            try await api.resetSecondPassword(cloudToken: access, proof: proof, new: credentials, signature: signature)
        } catch let failure as APIClient.Failure where failure.code == "invalid_credentials" {
            throw Failure.message("Incorrect account password.")
        }
        updated.keys.kdf = credentials.kdf
        updated.keys.salt = credentials.salt
        updated.keys.account_key_password = credentials.account_key_password
        try LocalStore.save(account: updated)
        account = updated
    }

    /// What to do about a forgotten unlock password. It never reaches VaultSpec, so it can't be reset by email.
    public static func forgotUnlockHelp(previous: Bool) -> String {
        previous
            ? "Use your recovery key at pass.vaultspec.me. Without it, your vault can't be opened with your new password, and no one at VaultSpec can open it for you. You can start again there with new keys: personal vaults are erased, and vaults at work come back once an admin confirms you."
            : "We can't reset a second password: it never reaches VaultSpec. If your vault is open on another device, or opens there with Face ID, Touch ID or your fingerprint, set a new one there in Settings ▸ Extra Security ▸ Forgot It (you'll need your account password). Otherwise use your recovery key at pass.vaultspec.me. Without either, your vault can't be opened, and no one at VaultSpec can open it for you. You can start again there with new keys: personal vaults are erased, and vaults at work come back once an admin confirms you."
    }

    /// Back to unlocking with the account password, which VaultSpec confirms first.
    public func removeSecondPassword(secondPassword: String, accountPassword: String) async throws {
        let master = try await verifyUnlockPassword(secondPassword, error: .message("Incorrect second password."))
        _ = try await accountPasswordProof(accountPassword, access: try await freshCloudAccess())
        try await reseal(currentMaster: master, password: accountPassword, mode: "account")
    }

    public func deleteAccount(password: String) async throws {
        guard let account else { return }
        let master = try await masterKey(password: password, salt: account.keys.salt, params: account.keys.kdf)
        try await api.deleteAccount(authKey: VSP.authKey(master))
        await signOut()
    }

    public var fingerprint: String { account?.keys.public_keys.fingerprint ?? "" }
}
