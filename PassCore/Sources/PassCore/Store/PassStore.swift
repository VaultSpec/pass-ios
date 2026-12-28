import Foundation
import LocalAuthentication
import Observation
import VaultSpecAccount
import VaultSpecPassCore
#if canImport(UIKit)
import UIKit
#endif

/// The account library's domains (its module name is shadowed by its VaultSpecAccount type here).
private nonisolated let versionTwoDomains = accountDomains

/// The app's state: who is signed in, whether the vault is unlocked, and the decrypted items, as the screens see it.
///
/// pass-core (`PassApp`) does the work, as in the other apps: the session, keys (in memory only while unlocked), the
/// sealed cache, sync, sharing, organisations and links. This class keeps the screens' view of it, the VaultSpec account
/// sign-in that comes before Pass's own, and Face ID / Touch ID.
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
    /// The email Pass, organisations and the browser extension know the account by.
    public private(set) var email = ""
    /// The VaultSpec account's main address once it has a username.
    private var address: String?
    /// The account as its owner sees it.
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

    /// pass-core: everything about Pass itself.
    @ObservationIgnored let app: PassApp
    /// The older VaultSpec sign-in (email codes, the phone's approval) and Have I Been Pwned's ranges; no Pass session.
    public let api = APIClient()
    /// The app, not the AutoFill extension, which only reads vaults and has little time.
    let isApp: Bool
    /// Organisations you're in (not those you were removed from), and invitations to answer.
    public internal(set) var orgs: [OrgInfo] = []
    public internal(set) var orgInvites: [APIClient.OrgInvite] = []
    /// Your links to single items, and vaults other people can open too (PassStore+Links.swift).
    public internal(set) var links: [ItemLink] = []
    public internal(set) var sharedVaults: [APIClient.SharedVault] = []
    /// The last breach check: how often each item's password was seen, and the item versions it looked at.
    var breachCheck: (found: [String: Int], versions: [String: Int])?
    /// Your own key's fingerprint, for comparing with what others see; empty while locked.
    public private(set) var fingerprint = ""
    private var secondPassword = false
    /// Email and account password between the password step and the emailed code.
    private var pendingCredentials: (email: String, password: String)?
    /// VaultSpec accounts, version 2 (OPAQUE sign-in, keys made on the device): the Rust core through vaultspec-account.
    @ObservationIgnored private let accounts = AccountClient(baseURL: APIClient.defaultCloudURL, app: "pass", device: CoreHost.platform)
    @ObservationIgnored private var v2Check: Task<Bool, Never>?
    @ObservationIgnored private var pendingTwoFactor: TwoFactorPending?
    /// The phone approved and the account is signed in: what's left, kept so it can be tried again if the connection drops.
    @ObservationIgnored private var finishApproved: (() async throws -> Void)?
    /// What Continue on the recovery kit does when it isn't Pass's own sign-up (the account's kit, after sign-up or the upgrade).
    @ObservationIgnored private var afterKit: (() async throws -> Void)?
    /// pass-core is in the middle of a sign-in (a second password, the previous one, or Pass's recovery kit).
    @ObservationIgnored private var coreSignIn = false
    /// Whose recovery key the kit shows: the VaultSpec account's (true) or, for older accounts, Pass's own.
    public private(set) var pendingKitIsAccount = false
    /// Nil until checked: whether Cloud has version 2 accounts on (sign-up then takes a username).
    public private(set) var accountsV2: Bool?
    /// Asked Cloud about two-step sign-in since unlocking.
    @ObservationIgnored var askedTwoStep = false
    /// Invitations being finished: email → invitation, between confirming their key and sharing.
    @ObservationIgnored var invitedIDs: [String: String] = [:]

    private static let biometricsFlag = "biometricsEnabled"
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
        app = Self.openCore(deviceName: Self.deviceName)
        biometricsEnabled = Shared.defaults.bool(forKey: Self.biometricsFlag)
        try? FileManager.default.removeItem(at: Self.openedFiles)
        switch app.state() {
        case .signedOut:
            phase = .welcome
        case .locked(let shown, _, _, _), .unlocked(let shown):
            phase = .locked
            email = Self.savedAccount()?.email ?? shown
            address = shown == email ? nil : shown
        }
    }

    /// pass-core over this device's folder. A folder it can't read (a damaged account file) is cleared, which signs
    /// this device out rather than leaving the app unable to start.
    private static func openCore(deviceName: String) -> PassApp {
        if let app = try? CoreHost.open(deviceName: deviceName) { return app }
        LocalStore.eraseAll()
        // An empty folder always opens
        return try! CoreHost.open(deviceName: deviceName)
    }

    /// The account file pass-core keeps (readable while locked): who is signed in.
    private nonisolated struct SavedAccount: Decodable { let user_id: String; let email: String }

    private static func savedAccount() -> SavedAccount? {
        guard let data = try? Data(contentsOf: LocalStore.file("account.json")) else { return nil }
        return try? JSONDecoder().decode(SavedAccount.self, from: data)
    }

    private static var deviceName: String {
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

    /// The key that opens the vault, kept behind the enrolled biometrics in the Keychain.
    public func setBiometrics(enabled: Bool) throws {
        if enabled {
            guard let key = try? app.deviceUnlockKey() else { return }
            try Keychain.saveBiometricProtected(key, as: .biometricAccountKey)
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
                // The phone first, when one is set up for it; a code if not, or if it can't be asked
                if let asked = try? await accounts.askPhone(pending) {
                    showApproval(asked, email: name, password: password)
                } else {
                    try Task.checkCancellation()
                    startCode(email: name, password: password, totp: true)
                }
                return
            case .failed(let legacy):
                if !legacy { throw Failure.message("Wrong username or password.") }
            }
        }
        try await signInV1(email: email, password: password)
    }

    private func finishSignInV2(_ signedIn: SignedIn, password: String) async throws {
        // Pass's key as the account keeps it: opens the vault after the password was changed elsewhere
        let passKey = try? accounts.productKey(signedIn, product: "pass")
        try await finishSignIn(cloud: (signedIn.session.accessToken, signedIn.session.refreshToken), password: password,
                               keys: AccountKeys(accountId: signedIn.account.id, accountKey: signedIn.accountKey, passKey: passKey))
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
            finishApproved = nil
            let expires = Orgs.date(expiresAt) ?? .now.addingTimeInterval(120)
            phase = .approveSignIn(SignInApproval(email: email, number: number, requestId: requestId,
                                                  pollToken: pollToken, expiresAt: expires))
        case .totpRequired: startCode(email: email, password: password, totp: true)
        case .codeSent: startCode(email: email, password: password)
        }
    }

    /// A version 2 sign-in the phone was asked about. Counted from now, so a wrong clock here doesn't matter.
    private func showApproval(_ asked: PhoneApproval, email: String, password: String) {
        self.email = email
        pendingCredentials = (email, password)
        finishApproved = nil
        phase = .approveSignIn(SignInApproval(email: email, number: asked.number, requestId: asked.requestId, pollToken: asked.pollToken,
                                              expiresAt: .now.addingTimeInterval(TimeInterval(asked.expiresIn))))
    }

    /// Sends a fresh request to the phone.
    public func requestApprovalAgain() async throws {
        guard let (email, password) = pendingCredentials else { return cancelSignUp() }
        if let pending = pendingTwoFactor {
            do {
                if let asked = try await accounts.askPhone(pending) { return showApproval(asked, email: email, password: password) }
            } catch AccountClientError.server(_, _, let message) {
                throw Failure.message(message)
            } catch AccountClientError.offline {
                throw APIClient.Failure.offline
            }
            return startCode(email: email, password: password, totp: true)
        }
        startSignIn(try await api.cloudLogin(email: email, password: password, approval: true), email: email, password: password)
    }

    /// From the approval screen: an emailed or authenticator code instead.
    public func useCodeInstead() async throws {
        guard let (email, password) = pendingCredentials else { return cancelSignUp() }
        if pendingTwoFactor != nil { return startCode(email: email, password: password, totp: true) }
        startSignIn(try await api.cloudLogin(email: email, password: password), email: email, password: password)
    }

    /// Asks whether the phone has answered. True once signed in; throws if it was denied or expired. False means ask
    /// again: no answer yet, or VaultSpec couldn't be reached. That happens when the phone that approves is this one,
    /// because iOS suspends an app soon after another one opens.
    public func checkApproval() async throws -> Bool {
        do {
            var finish = finishApproved
            if finish == nil { finish = try await takeApproval() }
            guard let finish else { return false }
            try await finish()
            return true
        } catch where Self.isPassing(error) {
            return false
        } catch AccountClientError.server(_, _, let message) {
            throw Failure.message(message)
        }
    }

    /// What finishes the sign-in once the phone approved it; nil while it waits, or if the screen has moved on.
    private func takeApproval() async throws -> (() async throws -> Void)? {
        guard case .approveSignIn(let approval) = phase, let (_, password) = pendingCredentials else { return nil }
        let finish: () async throws -> Void
        if let pending = pendingTwoFactor {
            let asked = PhoneApproval(requestId: approval.requestId, number: approval.number, pollToken: approval.pollToken, expiresIn: 0)
            guard try await accounts.phoneApproved(pending, asked), isWaiting(for: approval) else { return nil }
            let signedIn = try await accounts.completeTwoFactor(pending, code: approval.pollToken)
            finish = { [weak self] in try await self?.finishSignInV2(signedIn, password: password) }
        } else {
            guard let cloud = try await api.cloudApproval(id: approval.requestId, pollToken: approval.pollToken) else { return nil }
            finish = { [weak self] in try await self?.afterOldSignIn(cloud, password: password) }
        }
        guard isWaiting(for: approval) else { return nil }
        finishApproved = finish
        return finish
    }

    private func isWaiting(for approval: SignInApproval) -> Bool {
        if case .approveSignIn(let current) = phase { current.requestId == approval.requestId } else { false }
    }

    /// A dropped connection or a busy server: worth trying again, unlike a refusal.
    nonisolated static func isPassing(_ error: Error) -> Bool {
        let status: Int
        switch error {
        case AccountClientError.offline: return true
        case AccountClientError.server(let code, _, _): status = code
        case let failure as APIClient.Failure:
            if failure.code == APIClient.Failure.offline.code { return true }
            status = failure.status
        default: return false
        }
        return status == 429 || status >= 500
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
        guard await checkAccounts() else {
            return try await finishSignIn(cloud: (cloud.accessToken, cloud.refreshToken), password: password, keys: nil)
        }
        let session = AccountSession(accessToken: cloud.accessToken, refreshToken: cloud.refreshToken)
        let up = try await accounts.upgrade(session: session, password: password)
        showAccountKit(up.recoveryKey) { [weak self] in
            try await self?.finishSignIn(cloud: (cloud.accessToken, cloud.refreshToken), password: password,
                                         keys: AccountKeys(accountId: up.account.id, accountKey: up.accountKey, passKey: nil))
        }
    }

    /// After the VaultSpec sign-in: pass-core does Pass's part, and says what it needs next.
    private func finishSignIn(cloud: (access: String, refresh: String), password: String, keys: AccountKeys?) async throws {
        let app = app
        let signedIn = CloudSignedIn(accessToken: cloud.access, refreshToken: cloud.refresh, account: keys)
        let step = try await core { try app.signInCloud(signedIn: signedIn, password: password) }
        coreSignIn = true
        switch step {
        case .done: await afterUnlock()
        case .secondPassword: phase = .unlockPassword(previous: false)
        case .previousPassword: phase = .unlockPassword(previous: true)
        case .recoveryKit(let recoveryKey):
            // First use of Pass by an older account: Pass's own recovery key, before anything is made
            pendingRecoveryKey = recoveryKey
            pendingKitIsAccount = false
            phase = .recoveryKit
        }
    }

    /// After the recovery kit: creates the Pass account and opens it.
    public func finishSignUp() async throws {
        // Kept until it works, so Continue can be pressed again after a failure
        if let then = afterKit {
            afterKit = nil
            do { try await then() } catch { if afterKit == nil { afterKit = then }; throw error }
            return
        }
        let app = app
        try await core { try app.finishSetup() }
        pendingRecoveryKey = nil
        await afterUnlock()
    }

    /// Unlocks a fresh sign-in with the second password, or with the previous account password after
    /// a reset (and then re-seals the vault with the current account password).
    public func unlockSignedIn(password: String) async throws {
        let app = app, previous = phase == .unlockPassword(previous: true)
        try await core { if previous { try app.unlockPrevious(previous: password) } else { try app.unlock(password: password) } }
        await afterUnlock()
    }

    public func cancelSignUp() {
        afterKit = nil
        finishApproved = nil
        pendingTwoFactor = nil
        pendingRecoveryKey = nil
        pendingCredentials = nil
        if coreSignIn {
            coreSignIn = false
            try? app.cancelSignIn()
        }
        phase = restingPhase
    }

    private var restingPhase: Phase { if case .signedOut = app.state() { .welcome } else { .locked } }

    // MARK: Lock, unlock

    /// Works offline: the password opens the account key saved on this device.
    public func unlock(password: String) async throws {
        if case .signedOut = app.state() { phase = .welcome; return }
        let app = app
        try await core { try app.unlock(password: password) }
        await afterUnlock()
    }

    /// - Parameter reason: completes "… is trying to": what the Touch ID prompt says the unlock is for.
    public func unlockWithBiometrics(reason: String = "Unlock VaultSpec Pass") async throws {
        if case .signedOut = app.state() { return }
        let key = try await Task.detached(priority: .userInitiated) {
            try Keychain.readBiometricProtected(.biometricAccountKey, reason: reason)
        }.value
        let app = app
        do {
            try await core { try app.unlockWithDeviceKey(key: key) }
        } catch Failure.wrongPassword {
            // The account was reset since: the key kept behind biometrics opens nothing now
            try? setBiometrics(enabled: false)
            throw Failure.message("Unlock with your password. Then turn on \(biometryName ?? "biometric unlock") again in Settings.")
        }
        await afterUnlock()
    }

    /// The account key, sealed to a paired browser extension's X-Wing key (BrowserLink): the only way the key
    /// leaves the store. The caller checks pairing and gets the user's approval first.
    public func sealAccountKeyForBrowser(publicKey: Data, email: String, nonce: String) throws -> (ciphertext: Data, sealed: VSP.Envelope) {
        guard phase == .unlocked, let accountKey = try? app.deviceUnlockKey() else { throw Failure.message("VaultSpec Pass is locked.") }
        return try BrowserLink.seal(accountKey: accountKey, to: publicKey, email: email, nonce: nonce)
    }

    /// The vault is open: what the screens show, then a sync.
    private func afterUnlock() async {
        coreSignIn = false
        pendingCredentials = nil
        pendingTwoFactor = nil
        finishApproved = nil
        pendingRecoveryKey = nil
        if let saved = Self.savedAccount() { email = saved.email }
        refreshAccount()
        // The key behind biometrics changes when the account is reset: keep the current one there
        if biometricsEnabled, let key = try? app.deviceUnlockKey() { try? Keychain.saveBiometricProtected(key, as: .biometricAccountKey) }
        if isApp { bringOverTrust() }
        rebuild()
        phase = .unlocked
        await syncAndPrepare()
    }

    private func refreshAccount() {
        guard let info = try? app.accountInfo() else { return }
        address = info.email == email ? nil : info.email
        fingerprint = info.fingerprint
        secondPassword = info.secondPassword
    }

    public func lock() {
        askedTwoStep = false
        guard phase == .unlocked, !isDemo else { return }
        app.lock()
        clearShown()
        phase = .locked
    }

    private func clearShown() {
        fingerprint = ""
        orgs = []
        orgInvites = []
        links = []
        sharedVaults = []
        breachCheck = nil
        vaults = []
        items = []
        try? FileManager.default.removeItem(at: Self.openedFiles)
    }

    public func signOut() async {
        coreSignIn = false
        let app = app
        _ = try? await core { app.sendReports() }
        if let kept = CoreKeyring().get(name: CoreHost.cloudSecret).flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }),
           let refresh = kept["refresh"] as? String {
            await api.cloudLogout(refresh)
        }
        _ = try? await core { try app.signOut() }
        LocalStore.eraseAll()
        Shared.defaults.removeObject(forKey: CoreHost.accountV2Flag)
        selectVault(nil)
        Shared.defaults.removeObject(forKey: Self.biometricsFlag)
        CredentialIdentities.clear()
        biometricsEnabled = false
        clearShown()
        email = ""
        address = nil
        phase = .welcome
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
                ItemLink(id: "link-\(title)", itemID: $0.id, title: title, type: $0.payload.type, url: "https://pass.vaultspec.me/s/demo#demo", emails: emails,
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
        await sync()
        // Every account starts with one vault
        if lastSyncError == nil, phase == .unlocked, !vaults.contains(where: { $0.orgID == nil }) {
            try? await createVault(named: "Personal")
        }
    }

    public func sync() async {
        guard phase == .unlocked, !isSyncing, !isDemo else { return }
        isSyncing = true
        defer { isSyncing = false }
        let app = app
        do {
            _ = try await core { try app.sync() }
            lastSyncError = nil
            // The first sync since an account moved finds its VaultSpec address, shown in place of the old email
            refreshAccount()
            rebuild()
            guard isApp else { return }
            if await twoStepIsOn() { _ = try await core { try app.sync() }; rebuild() }
            // Neither may hold up or fail the vault itself
            if let invites = try? await core({ try app.orgInvites() }), phase == .unlocked {
                orgInvites = invites.map { APIClient.OrgInvite(id: $0.id, org_id: $0.orgId, org_name: $0.orgName, logo: nil, role: $0.role,
                                                               invited_by: $0.invitedBy, expires_at: $0.expiresAt, log_hash: "") }
            }
            Task { if (try? await core({ try app.changeKeys() })) ?? 0 > 0 { rebuild() } }
            Task { try? await loadShared() }
        } catch let failure as APIClient.Failure where failure.code == "unauthorized" {
            lastSyncError = failure.message
        } catch is CancellationError {
            // Whoever asked went away; the next sync picks up from here
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    /// A sync already under way may have asked before the change: wait for it, then sync again.
    func syncAfterChange() async {
        while isSyncing { try? await Task.sleep(for: .milliseconds(50)) }
        await sync()
    }

    private static let orgsDecoder = JSONDecoder()

    /// What pass-core has open, as the screens show it. Anything that didn't open isn't there.
    func rebuild() {
        guard !isDemo, let opened = try? app.vaults(), let openedItems = try? app.openedItems() else { return }
        let problems = Dictionary(((try? app.organisations()) ?? []).map { ($0.id, $0.problem) }, uniquingKeysWith: { a, _ in a })
        let remote = (try? app.orgRecordsJson()).flatMap { try? Self.orgsDecoder.decode([APIClient.RemoteOrg].self, from: Data($0.utf8)) } ?? []
        orgs = remote.filter { $0.status != "removed" }.map { OrgInfo(remote: $0, problem: problems[$0.id] ?? nil) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let shown = opened.map { v in
            let role = v.role.wire, manager = role == "owner" || role == "admin"
            let org = orgs.first { $0.id == v.orgId }
            let readOnly = org?.isReadOnly ?? false
            return VaultInfo(id: v.id, name: v.name, role: role, key: Data(), icon: v.icon, epoch: Int(v.keyEpoch),
                             addedBy: v.isOwner ? nil : v.addedBy, invitesReady: manager ? Int(v.invitesReady) : 0, orgID: v.orgId,
                             isPrivateWork: v.kind == "private",
                             canDelete: v.orgId == nil ? v.isOwner
                                 : manager && !readOnly && v.kind != "private" && ["owner", "admin"].contains(org?.remote.role ?? ""),
                             through: v.teamIds.map { id in org?.remote.teams?.first { $0.id == id }?.name ?? "A team" },
                             isDirect: v.ownRole != nil, needsNewKey: v.needsNewKey, keyProblem: v.keyProblem, isReadOnly: readOnly)
        }
        // Personal vaults first, yours before others'; then each organisation's, your private work vault first
        let place = Dictionary(uniqueKeysWithValues: orgs.enumerated().map { ($1.id, $0 + 1) })
        func order(_ v: VaultInfo) -> (Int, Int, String) {
            (v.orgID.map { place[$0] ?? .max } ?? 0, (v.orgID == nil ? v.isOwner : v.isPrivateWork) ? 0 : 1, v.name)
        }
        vaults = shown.sorted { order($0) < order($1) }
        if let selectedVaultID, !vaults.contains(where: { $0.id == selectedVaultID }) { selectVault(nil) }
        let decoder = JSONDecoder()
        items = openedItems.compactMap { item in
            guard let payload = try? decoder.decode(ItemPayload.self, from: Data(item.payloadJson.utf8)) else { return nil }
            return Item(id: item.id, vaultID: item.vaultId, version: Int(item.version), payload: payload)
        }
        .sorted { $0.payload.displayTitle.localizedCaseInsensitiveCompare($1.payload.displayTitle) == .orderedAscending }
        CredentialIdentities.update(items)
    }

    // MARK: Vaults

    public func selectVault(_ id: String?) {
        selectedVaultID = id
        Shared.defaults.set(id, forKey: Self.selectedVaultKey)
    }

    /// A new vault, owned by this account or, with `org`, by that organisation. Returns its id.
    @discardableResult
    public func createVault(named name: String, icon: String = "", org: OrgInfo? = nil) async throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.message("Give the vault a name.") }
        let app = app, orgID = org?.id
        let id = try await core { try orgID.map { try app.createSharedVault(orgId: $0, name: name) } ?? app.createVault(name: name) }
        if !icon.isEmpty { _ = try? await core { try app.setVaultIcon(vaultId: id, icon: icon) } }
        rebuild()
        await syncAfterChange()
        return id
    }

    public func updateVault(_ vault: VaultInfo, name: String, icon: String) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.message("Give the vault a name.") }
        let app = app
        try await core {
            if name != vault.name { try app.renameVault(vaultId: vault.id, name: name) }
            if icon != vault.icon { try app.setVaultIcon(vaultId: vault.id, icon: icon) }
        }
        rebuild()
    }

    /// Deletes the vault and everything in it, for everyone it's shared with. Owner only.
    public func deleteVault(_ vault: VaultInfo) async throws {
        if vault.isOwner, vaults.filter(\.isOwner).count <= 1 { throw Failure.message("You need at least one vault of your own.") }
        let app = app
        try await core { try app.deleteVault(vaultId: vault.id) }
        if selectedVaultID == vault.id { selectVault(nil) }
        rebuild()
        await syncAfterChange()
    }

    /// Moves an item to another vault, with its files. It gets a new id there.
    @discardableResult
    public func move(_ item: Item, to vaultID: String) async throws -> Item {
        guard vaults.contains(where: { $0.id == vaultID && $0.canEdit }) else {
            throw Failure.message("Choose a vault you can edit.")
        }
        guard vaults.first(where: { $0.id == item.vaultID })?.canEdit == true else { throw readOnly(item.vaultID) }
        let app = app
        let newID = try await written(item.vaultID) { try await core { try app.moveItem(itemId: item.id, toVaultId: vaultID) } }
        rebuild()
        return items.first { $0.id == newID } ?? Item(id: newID, vaultID: vaultID, version: 1, payload: item.payload)
    }

    /// A write the server refused: a stale copy syncs and says so; lost access or an unpaid plan syncs first too.
    func written<T>(_ vaultID: String, _ write: () async throws -> T) async throws -> T {
        do {
            return try await write()
        } catch let failure as APIClient.Failure {
            switch failure.code {
            case "version_conflict": await syncAfterChange(); throw Failure.conflict
            case "forbidden", "not_found": await syncAfterChange(); throw Failure.readOnly
            case "key_changed": await syncAfterChange(); throw Failure.keyChanged
            case "read_only":
                if vaults.first(where: { $0.id == vaultID })?.canEdit == true { await syncAfterChange() }
                throw failure
            default: throw failure
            }
        }
    }

    /// Why a vault can't be changed: its organisation's plan, or your own role.
    func readOnly(_ vaultID: String) -> Failure {
        guard let vault = vaults.first(where: { $0.id == vaultID }), vault.isReadOnly, let org = org(of: vault) else { return .readOnly }
        return .message(org.readOnlyReason)
    }

    // MARK: Activity

    /// Tells a work vault's organisation that a secret of this item was shown, copied or used. Nothing for personal
    /// vaults. Sent at once: the app is often left right after copying.
    public func report(_ what: Reported, _ item: Item) {
        guard !isDemo, vaults.first(where: { $0.id == item.vaultID })?.orgID != nil else { return }
        let app = app, how: ItemUse = switch what { case .viewed: .viewed; case .copied: .copied; case .used: .filled }
        Task { _ = try? await core { app.reportItemUse(itemId: item.id, how: how); app.sendReports() } }
    }

    public func reportExport(_ exported: [VaultInfo]) {
        guard !isDemo else { return }
        let app = app, ids = exported.filter { $0.orgID != nil }.map(\.id)
        guard !ids.isEmpty else { return }
        Task { _ = try? await core { app.reportVaultsExported(vaultIds: ids); app.sendReports() } }
    }

    // MARK: Items

    /// Creates or updates an item. `newFiles` are encrypted and uploaded first, then listed in the item;
    /// `removed` files are deleted once the item no longer lists them. A stale version syncs and throws `.conflict`.
    @discardableResult
    public func save(_ payload: ItemPayload, existing: Item?, vaultID: String, newFiles: [NewFile] = [],
                     removed: [Attachment] = []) async throws -> Item {
        guard let vault = vaults.first(where: { $0.id == vaultID }) else { throw Failure.message("Choose a vault.") }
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
        var uploaded: [Attachment] = []
        do {
            for file in newFiles { uploaded.append(try await upload(file, vault: vaultID, item: id)) }
        } catch {
            await discard(uploaded, vault: vaultID)
            throw error
        }
        var final = payload
        if !newFiles.isEmpty || !removed.isEmpty {
            final.attachments = payload.attachments.filter { kept in !removed.contains { $0.id == kept.id } } + uploaded
        }
        let json = String(decoding: try JSONEncoder().encode(final), as: UTF8.self), app = app
        do {
            try await written(vaultID) {
                try await core {
                    if existing == nil { try app.saveNewItem(vaultId: vaultID, itemId: id, payloadJson: json) }
                    else { _ = try app.saveItem(vaultId: vaultID, itemId: id, payloadJson: json) }
                }
            }
        } catch {
            await discard(uploaded, vault: vaultID)
            throw error
        }
        rebuild()
        await discard(removed, vault: vaultID)
        return items.first { $0.id == id } ?? Item(id: id, vaultID: vaultID, version: (existing?.version ?? 0) + 1, payload: final)
    }

    /// Saves many new items (import). `progress` gets the count done so far. Returns how many couldn't be saved.
    public func importItems(_ payloads: [ItemPayload], into vaultID: String, progress: (Int) -> Void = { _ in }) async throws -> Int {
        guard vaults.contains(where: { $0.id == vaultID && $0.canEdit }) else {
            throw Failure.message("Choose a vault you can edit.")
        }
        #if DEBUG
        if isDemo {
            items += payloads.map { Item(id: UUID().uuidString.lowercased(), vaultID: vaultID, version: 1, payload: $0) }
            progress(payloads.count)
            return 0
        }
        #endif
        let app = app, encoder = JSONEncoder()
        var failed = 0
        for (done, payload) in payloads.enumerated() {
            let id = UUID().uuidString.lowercased()
            if let data = try? encoder.encode(payload) {
                let text = String(decoding: data, as: UTF8.self)
                do { try await core { try app.saveNewItem(vaultId: vaultID, itemId: id, payloadJson: text) } } catch { failed += 1 }
            } else {
                failed += 1
            }
            progress(done + 1)
        }
        rebuild()
        return failed
    }

    private func discard(_ files: [Attachment], vault: String) async {
        let app = app
        for file in files { _ = try? await core { try app.deleteFile(vaultId: vault, fileId: file.id) } }
    }

    /// Encrypted with a new key of its own by pass-core, and uploaded straight to storage.
    private func upload(_ file: NewFile, vault: String, item: String) async throws -> Attachment {
        guard file.data.count <= VSP.attachmentMaxBytes else { throw Failure.message("“\(file.name)” is over 25 MB.") }
        let staged = Self.openedFiles.appending(path: "upload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: Self.openedFiles, withIntermediateDirectories: true)
        try file.data.write(to: staged, options: [.atomic, .completeFileProtection])
        defer { try? FileManager.default.removeItem(at: staged) }
        let app = app, path = staged.path, name = file.name, mime = file.mime
        let json = try await written(vault) { try await core { try app.uploadFile(vaultId: vault, itemId: item, path: path, name: name, mime: mime) } }
        guard let attachment = Attachment(json: json) else { throw Failure.message("“\(file.name)” couldn't be uploaded.") }
        return attachment
    }

    /// Downloads and decrypts a file to a temporary folder, for Quick Look or sharing. Deleted on lock.
    public func open(_ file: Attachment, in item: Item) async throws -> URL {
        let folder = Self.openedFiles.appendingPathComponent(file.id, isDirectory: true)
        let name = String(file.name.map { "/:\0".contains($0) ? "_" : $0 }.prefix(120))
        let target = folder.appendingPathComponent(name.isEmpty ? "file" : name)
        if let size = try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int, size == file.size { return target }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = app, path = target.path
        do {
            try await core { try app.saveFile(itemId: item.id, fileId: file.id, path: path) }
        } catch Failure.message {
            throw Failure.message("“\(file.name)” couldn't be decrypted.")
        }
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: path)
        return target
    }

    public func storageUsage() async throws -> APIClient.StorageUsage {
        let app = app
        let usage = try await core { try app.storageUsage() }
        return APIClient.StorageUsage(used: Int(usage.used), limit: Int(usage.limit), max_file_size: Int(usage.maxFileSize))
    }

    public func delete(_ item: Item) async throws {
        #if DEBUG
        if isDemo { items.removeAll { $0.id == item.id }; return }
        #endif
        guard vaults.first(where: { $0.id == item.vaultID })?.canEdit == true else { throw readOnly(item.vaultID) }
        let app = app
        try await written(item.vaultID) { try await core { try app.deleteItem(itemId: item.id) } }
        rebuild()
    }

    // MARK: Account

    public var usesSecondPassword: Bool {
        if case .locked(_, let second, _, _) = app.state() { return second }
        return secondPassword
    }

    private func checkNewSecond(_ new: String, _ confirmation: String) throws {
        let least = max(Self.minimumPasswordLength, rules.secondPasswordLength)
        guard new.count >= least else { throw Failure.message("Use at least \(least) characters.") }
        guard new == confirmation else { throw Failure.passwordsDiffer }
    }

    /// The VaultSpec account password (also the authenticator's). Re-seals the vault too when it unlocks it.
    public func changeAccountPassword(current: String, new: String, confirmation: String) async throws {
        guard new == confirmation else { throw Failure.passwordsDiffer }
        let app = app
        try await core { try app.changeAccountPassword(current: current, new: new) }
    }

    /// Extra security: from now on a second password, not the account password, unlocks the vault.
    public func addSecondPassword(accountPassword: String, new: String, confirmation: String) async throws {
        guard !usesSecondPassword else { return }
        try checkNewSecond(new, confirmation)
        guard new != accountPassword else { throw Failure.message("Use a different password from your account password.") }
        let app = app
        try await core { try app.addSecondPassword(accountPassword: accountPassword, new: new) }
        refreshAccount()
        Task { await syncAfterChange() }            // an organisation may have been waiting for this
    }

    public func changeSecondPassword(current: String, new: String, confirmation: String) async throws {
        try checkNewSecond(new, confirmation)
        let app = app
        try await core { try app.changeSecondPassword(current: current, new: new) }
    }

    /// Forgot the second password: sets a new one from here, where the vault is open, with the account password.
    /// Signed with the account's keys, so only a device with the open vault can do it. There's no email reset.
    public func resetSecondPassword(accountPassword: String, new: String, confirmation: String) async throws {
        guard usesSecondPassword, phase == .unlocked else { throw Failure.message("Unlock your vault first.") }
        try checkNewSecond(new, confirmation)
        guard new != accountPassword else { throw Failure.message("Use a different password from your account password.") }
        let app = app
        try await core { try app.resetSecondPassword(accountPassword: accountPassword, new: new) }
    }

    /// What to do about a forgotten unlock password. It never reaches VaultSpec, so it can't be reset by email.
    public static func forgotUnlockHelp(previous: Bool) -> String {
        previous
            ? "Use your recovery key at pass.vaultspec.me. Without it, your vault can't be opened with your new password, and no one at VaultSpec can open it for you. You can start again there with new keys: personal vaults are erased, and vaults at work come back once an admin confirms you."
            : "We can't reset a second password: it never reaches VaultSpec. If your vault is open on another device, or opens there with Face ID, Touch ID or your fingerprint, set a new one there in Settings ▸ Extra Security ▸ Forgot It (you'll need your account password). Otherwise use your recovery key at pass.vaultspec.me. Without either, your vault can't be opened, and no one at VaultSpec can open it for you. You can start again there with new keys: personal vaults are erased, and vaults at work come back once an admin confirms you."
    }

    /// Back to unlocking with the account password, which VaultSpec confirms first.
    public func removeSecondPassword(secondPassword: String, accountPassword: String) async throws {
        let app = app
        try await core { try app.removeSecondPassword(second: secondPassword, accountPassword: accountPassword) }
        refreshAccount()
    }

    public func deleteAccount(password: String) async throws {
        let app = app
        try await core { try app.deletePassData(password: password) }
        await signOut()
    }

    // MARK: Two-step sign-in (VaultSpec account)

    public func twoFactor() async throws -> APIClient.TwoFactorState {
        let app = app
        return .init(try await core { try app.twoStep() })
    }

    public func totpSetup(password: String, method: String) async throws -> APIClient.TotpSetup {
        guard !password.isEmpty else { throw Failure.message("Enter your account password.") }
        let app = app
        let setup = try await core { try app.twoStepSetup(accountPassword: password, vaultspec: method == "vaultspec") }
        return APIClient.TotpSetup(secret: setup.secret, uri: setup.uri, method: setup.method)
    }

    public func totpSetupClaimed() async throws -> Bool {
        let app = app
        return try await core { try app.twoStepScanned() }
    }

    public func totpEnable(code: String? = nil) async throws -> APIClient.TwoFactorState {
        let digits = code?.filter { !$0.isWhitespace }, app = app
        let state = try await core { try app.twoStepEnable(code: digits?.isEmpty == false ? digits : nil) }
        askedTwoStep = false            // an organisation may have been waiting for this
        Task { await syncAfterChange() }
        return .init(state)
    }

    public func totpDisable(password: String, code: String) async throws -> APIClient.TwoFactorState {
        let app = app, code = code.trimmingCharacters(in: .whitespaces)
        return .init(try await core { try app.twoStepDisable(accountPassword: password, code: code) })
    }

    public func newRecoveryCodes(password: String, code: String) async throws -> APIClient.TwoFactorState {
        let app = app, code = code.trimmingCharacters(in: .whitespaces)
        return .init(try await core { try app.twoStepNewCodes(accountPassword: password, code: code) })
    }

    // MARK: Trust records kept by earlier versions

    /// Earlier versions kept people's key hashes, organisations' checked records and vaults' accepted key epochs
    /// themselves, sealed with the account key in the shared defaults. They move into pass-core's sealed cache once,
    /// so updating keeps every "this key changed" warning; then the old copies go.
    private func bringOverTrust() {
        guard let userID = Self.savedAccount()?.user_id, let accountKey = try? app.deviceUnlockKey() else { return }
        let names = (keys: "keyPins.\(userID)", orgs: "orgs.\(userID)", vaults: "vaultKeys.\(userID)")
        let defaults = Shared.defaults
        guard [names.keys, names.orgs, names.vaults].contains(where: { defaults.data(forKey: $0) != nil }) else { return }
        func open<T: Decodable>(_ type: T.Type, _ name: String, _ info: String) -> T? {
            guard let raw = defaults.data(forKey: name), let envelope = try? JSONDecoder().decode(VSP.Envelope.self, from: raw) else { return nil }
            return try? VSP.decryptJSON(type, VSP.hkdf(accountKey, info: info), envelope, aad: info)
        }
        struct KeyPin: Decodable { let hash: String }
        struct VaultPin: Decodable { let epoch: Int }
        var earlier: [String: Any] = [:]
        if let pins = open([String: KeyPin].self, names.keys, "vsp:apple:key-pins") { earlier["key_pins"] = pins.mapValues(\.hash) }
        if let raw = defaults.data(forKey: names.orgs), let envelope = try? JSONDecoder().decode(VSP.Envelope.self, from: raw),
           let plain = try? VSP.open(VSP.hkdf(accountKey, info: "vsp:apple:orgs"), envelope, aad: "vsp:apple:orgs"),
           let pins = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] {
            earlier["org_pins"] = pins
        }
        if let pins = open([String: VaultPin].self, names.vaults, "vsp:apple:vault-keys") { earlier["accepted_epochs"] = pins.mapValues(\.epoch) }
        guard let json = try? JSONSerialization.data(withJSONObject: earlier), (try? app.adoptTrust(json: String(decoding: json, as: UTF8.self))) != nil else { return }
        for name in [names.keys, names.orgs, names.vaults] { defaults.removeObject(forKey: name) }
    }
}

/// What only the app sees happen to a work vault's item (business plan B5; api.md "Activity").
public nonisolated enum Reported: String, Sendable {
    case viewed = "item.viewed", copied = "item.copied"
    /// Filled into an app or website, used to sign in, or handed to a program you allowed.
    case used = "item.filled"
}

nonisolated extension APIClient.TwoFactorState {
    init(_ step: TwoStep) {
        self.init(totp: step.on, enabledAt: step.since, recoveryCodesLeft: Int(step.recoveryCodesLeft), approvers: Int(step.approvers),
                  recoveryCodes: step.recoveryCodes.isEmpty ? nil : step.recoveryCodes)
    }
}

nonisolated extension Attachment {
    /// An attachment as pass-core lists it in an item (`{"id", "name", "mime", "size", "key"}`).
    init?(json: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let id = object["id"] as? String, let key = object["key"] as? String else { return nil }
        self.init(id: id, name: object["name"] as? String ?? "file", mime: object["mime"] as? String ?? "application/octet-stream",
                  size: (object["size"] as? NSNumber)?.intValue ?? 0, key: key)
    }
}

/// The wire name of a role: owner, admin, editor or viewer.
nonisolated extension VaultRole {
    var wire: String {
        switch self {
        case .owner: "owner"
        case .admin: "admin"
        case .editor: "editor"
        case .viewer: "viewer"
        }
    }

    init(wire: String) {
        switch wire {
        case "owner": self = .owner
        case "admin": self = .admin
        case "editor": self = .editor
        default: self = .viewer
        }
    }
}
