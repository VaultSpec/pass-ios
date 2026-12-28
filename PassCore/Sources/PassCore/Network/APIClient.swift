import Foundation
import VaultSpecPassCore

/// Client for the VaultSpec Pass API (FE/spec/api.md), plus the VaultSpec Cloud calls Pass needs
/// (accounts live there). The calls are typed here; pass-core carries them (HTTPS, the session's tokens, refreshing
/// once on 401, reading errors), as it does for the other apps.
public actor APIClient {
    public nonisolated struct Failure: LocalizedError, Sendable {
        public let status: Int
        public let code: String
        public let message: String
        public var currentVersion: Int?

        public var errorDescription: String? { message }

        public static let offline = Failure(status: 0, code: "offline",
                                     message: "Can't reach VaultSpec Pass. Check your connection and try again.")
        public static let signedOut = Failure(status: 401, code: "unauthorized", message: "Your session has ended. Sign in again.")
    }

    // MARK: Response bodies

    public nonisolated struct AccountKeys: Codable, Sendable {
        public let user_id: String
        public let email: String
        public var kdf: VSP.KdfParams
        public var salt: String
        public let public_keys: VSP.PublicKeys
        public var account_key_password: VSP.Envelope
        public let private_keys: VSP.Envelope
        public let key_version: Int
        /// "account": the VaultSpec account password unlocks the vault; "second_password": a separate one does.
        public var unlock_mode: String? = "account"

        public var usesSecondPassword: Bool { unlock_mode == "second_password" }
    }

    public nonisolated struct Session: Decodable, Sendable {
        public let access_token: String
        public let refresh_token: String
        public let account: AccountKeys
    }

    public nonisolated struct Tokens: Decodable, Sendable { let access_token: String; let refresh_token: String }

    /// A VaultSpec Cloud sign-in (email + account password + emailed code).
    public nonisolated struct CloudTokens: Decodable, Sendable { let accessToken: String; let refreshToken: String }

    /// Pass's answer to a Cloud sign-in: a session, or "setup_required" the first time this account uses Pass.
    public nonisolated struct CloudSignIn: Decodable, Sendable {
        public let status: String
        public let email: String
        public let session: Session?
    }

    public nonisolated struct UserKeys: Decodable, Sendable {
        public let user_id: String
        public let email: String
        public let public_keys: VSP.PublicKeys
        public let public_keys_signature: VSP.Signature
        /// Goes up each time they replace their keys. Missing from older servers: 1.
        public let key_version: Int?
    }

    public nonisolated struct RemoteVault: Codable, Sendable {
        public let id: String
        public let role: String
        public let metadata: VSP.Envelope?
        public let wrapped_key: VSP.WrappedKey?
        public let revision: Int
        public let deleted: Bool
        /// The vault key's version (protocol §8.1); missing (older servers and caches) means 1.
        public var key_epoch: Int? = nil
        /// Who gave you access, and their signature over the grant (§8.3).
        public var added_by: String? = nil
        public var grant_signature: VSP.Signature? = nil
        /// Admins only: invited people who now have Pass and are waiting for the vault key.
        public var invites_ready: Int? = nil
        /// Set for an organisation's vault; `kind` is then "shared" or "private".
        public var org_id: String? = nil
        public var kind: String? = nil
        /// Someone lost access and you can change its key (api.md "Changing a vault's key").
        public var needs_new_key: Bool? = nil
        /// Your teams that can open it. With no `wrapped_key` of your own, that's the only way in.
        public var teams: [TeamRoute]? = nil
    }

    public nonisolated struct TeamRoute: Codable, Sendable {
        public let team_id: String
        public let team_epoch: Int
        public let role: String
        public let wrapped_key: VSP.WrappedKey
        public let added_by: String
        public let grant_signature: VSP.Signature?
    }

    /// A team you're in. `keys`: each version of its key still in use, wrapped for you.
    public nonisolated struct MyTeam: Codable, Sendable {
        public let id: String
        public let name: String
        public let role: String
        public let epoch: Int
        public let keys: [String: VSP.WrappedKey]
    }

    public nonisolated struct RemoteTeam: Decodable, Identifiable, Sendable {
        public nonisolated struct Member: Decodable, Sendable { public let user_id: String; public let email: String; public let role: String }
        public let id: String
        public let name: String
        public let epoch: Int
        public let `public`: [String: String]
        public let members: [Member]
    }

    /// A team a vault is shared with.
    public nonisolated struct RemoteVaultTeam: Decodable, Sendable {
        public let team_id: String
        public let name: String
        public let role: String
        public let team_epoch: Int
        public let added_by: String
        public let grant_signature: VSP.Signature?
    }

    nonisolated struct TeamVaultKey: Encodable, Sendable { let wrapped_key: VSP.WrappedKey; let team_epoch: Int; let grant_signature: VSP.Signature }

    /// Everything that used a vault's key, under a new one.
    nonisolated struct VaultKeyChange: Encodable, Sendable {
        struct Member: Encodable, Sendable { let wrapped_key: VSP.WrappedKey; let key_version: Int; let grant_signature: VSP.Signature }
        struct Item: Encodable, Sendable { let version: Int; let k: VSPOrg.SealedItem.Key?; let data: VSPOrg.SealedItem? }
        let from_epoch: Int
        let metadata: VSP.Envelope
        var members: [String: Member] = [:]
        var teams: [String: TeamVaultKey] = [:]
        var recovery_key: OrgVaultFields.Recovery?
        var items: [String: Item] = [:]
    }

    nonisolated struct TeamKeyChange: Encodable, Sendable {
        struct Member: Encodable, Sendable { let wrapped: VSP.WrappedKey; let key_version: Int }
        struct Recovery: Encodable, Sendable { let wrapped: VSP.WrappedKey; let epoch: Int }
        let entry: VSPOrg.Entry
        let `public`: String
        let recovery: Recovery
        let members: [String: Member]
    }

    public nonisolated struct RemoteMember: Decodable, Sendable {
        public let user_id: String
        public let email: String
        public let role: String
        public let added_by: String
        public let grant_signature: VSP.Signature?
    }

    public nonisolated struct RemoteInvite: Decodable, Sendable, Identifiable, Hashable {
        public let id: String
        public let email: String
        public let role: String
        public let invited_by: String
        public let expires_at: String
        /// Set once they've set up Pass.
        public let user_id: String?
    }

    public nonisolated struct Members: Decodable, Sendable {
        public let members: [RemoteMember]
        public let invites: [RemoteInvite]
        public let teams: [RemoteVaultTeam]?
    }

    public nonisolated struct RemoteItem: Codable, Sendable {
        public let id: String
        public let vault_id: String
        /// Version 1 (sealed with the vault key) or version 2 (its own key; protocol §8.2).
        public let data: VSPOrg.SealedItem?
        public let version: Int
        public let revision: Int
        public let deleted: Bool
    }

    public nonisolated struct AttachmentUpload: Decodable, Sendable {
        public let id: String
        public let upload_url: String
        public let upload_headers: [String: String]?
        public let expires_in: Int
    }

    public nonisolated struct AttachmentDownload: Decodable, Sendable {
        public let id: String
        public let download_url: String
        public let size: Int
        public let expires_in: Int
    }

    public nonisolated struct StorageUsage: Decodable, Sendable {
        public let used: Int
        public let limit: Int
        public let max_file_size: Int
    }

    public nonisolated struct SyncResult: Codable, Sendable {
        public let revision: Int
        public let full: Bool
        public let vaults: [RemoteVault]
        public var items: [RemoteItem]
        /// Every organisation you're in, each time (api.md "Organisations"); missing from older servers.
        public var orgs: [RemoteOrg]? = nil
        /// Everyone's apps can read version 2 items, so personal vaults use them too.
        public var personal_key_changes: Bool? = nil
        /// Where the next page of items starts; nil on the last.
        public var next: String? = nil
    }

    // MARK: Organisation types

    public nonisolated struct RemoteOrg: Codable, Sendable {
        public let id: String
        public let name: String
        public let logo: String?
        public let domains: [String]
        /// owner, admin, billing, auditor or member.
        public let role: String
        /// waiting, active, suspended or removed.
        public let status: String
        public let log_seq: Int
        public let log_head: String
        public let recovery_epoch: Int
        public let recovery_public: String?
        public let frozen: Bool
        /// The teams you're in.
        public var teams: [MyTeam]? = nil
        /// Missing from servers without policies.
        public var policies: Policies? = nil
        /// Why this device gets none of its vaults: "two_step", "second_password" or "app".
        public var withheld: [String]? = nil
        /// When its vaults become (or became) read-only, because the plan isn't paid for; nil while it is.
        public var read_only_at: String? = nil
        /// When it's deleted for good, because an owner asked.
        public var delete_at: String? = nil
    }

    /// Something only this app sees, for the activity log (api.md "Activity").
    public nonisolated struct ReportedEvent: Encodable, Equatable, Sendable {
        public let type: String
        public let vault_id: String
        public let item_id: String?
    }

    /// The policies apps follow themselves; the server enforces the rest (api.md "Policies").
    public nonisolated struct Policies: Codable, Equatable, Sendable {
        public var second_password: Bool? = nil
        public var create_vaults: String? = nil
        public var second_password_length: Int? = nil
        public var auto_lock: Int? = nil
        public var clear_clipboard: Int? = nil
        public var export: Bool? = nil
        /// Who may take items out of work vaults: "everyone" or "admins".
        public var move_out: String? = nil
    }

    /// A link to one item, as its sharer sees it (api.md "Links to one item").
    nonisolated struct RemoteLink: Decodable, Sendable {
        let id, item_id: String
        let owner: VSP.Envelope
        let emails: [String]
        let once: Bool
        let views: Int
        let expires_at, status: String
    }

    /// A vault you can open that other people can too, or are invited to.
    public nonisolated struct SharedVault: Decodable, Identifiable, Equatable, Sendable {
        public let id: String
        public let people: Int
        public let invites: Int
    }

    nonisolated struct SharedList: Decodable, Sendable { let links: [RemoteLink]; let vaults: [SharedVault] }

    nonisolated struct NewLink: Encodable, Sendable {
        let id, vault_id, item_id, access_hash: String
        let data, owner: VSP.Envelope
        let once: Bool
        let expires_at: String
        let emails: [String]
    }

    /// An invitation to you.
    public nonisolated struct OrgInvite: Decodable, Identifiable, Hashable, Sendable {
        public let id: String
        public let org_id: String
        public let org_name: String
        public let logo: String?
        public let role: String
        public let invited_by: String
        public let expires_at: String
        /// The hash of the organisation's first log entry.
        public let log_hash: String
    }

    public nonisolated struct OrgPerson: Decodable, Identifiable, Hashable, Sendable {
        public var id: String { user_id }
        public let user_id: String
        public let email: String
        public let role: String
        public let status: String
    }

    public nonisolated struct OrgLog: Decodable, Sendable {
        public let entries: [VSPOrg.Entry]
        public let keys: [String: VSP.PublicKeys]
    }

    /// What an organisation's vault needs besides a personal one's fields.
    public nonisolated struct OrgVaultFields: Encodable, Sendable {
        struct Recovery: Encodable, Sendable { let wrapped: VSP.WrappedKey; let epoch: Int; let grant_signature: VSP.Signature }
        let org_id: String
        let kind: String
        let grant_signature: VSP.Signature
        let recovery_key: Recovery
    }

    // MARK: State

    public nonisolated static let defaultBaseURL: URL = {
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: "apiBaseURL"), let url = URL(string: override) {
            return url
        }
        // Set per build in Config/Debug-Info.plist (VSP_API_BASE_URL), so a real device can reach the Mac
        if let value = Bundle.main.object(forInfoDictionaryKey: "VSPAPIBaseURL") as? String,
           !value.isEmpty, let url = URL(string: value) {
            return url
        }
        #endif
        return URL(string: "https://pass-api.vaultspec.in")!
    }()

    /// VaultSpec Cloud, where accounts live. Debug builds: `-cloudBaseURL`; with only `-apiBaseURL`, port 8080 on
    /// that host; else `VSP_CLOUD_BASE_URL`. Production otherwise.
    public nonisolated static let defaultCloudURL: URL = {
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: "cloudBaseURL"), let url = URL(string: override) {
            return url
        }
        if let api = UserDefaults.standard.string(forKey: "apiBaseURL"), var parts = URLComponents(string: api) {
            parts.port = 8080
            parts.path = ""
            if let url = parts.url { return url }
        }
        if let value = Bundle.main.object(forInfoDictionaryKey: "VSPCloudBaseURL") as? String,
           !value.isEmpty, let url = URL(string: value) {
            return url
        }
        #endif
        return URL(string: "https://api.vaultspec.in")!
    }()

    private let baseURL: URL
    private let cloudURL: URL
    /// pass-core's transport. Replaced by `configure`, which brings the saved session.
    private var core: PassApi

    public init(baseURL: URL = APIClient.defaultBaseURL, cloudURL: URL = APIClient.defaultCloudURL) {
        self.baseURL = baseURL
        self.cloudURL = cloudURL
        core = Self.transport(baseURL, cloudURL, refreshToken: nil, saved: nil, onChange: nil)
    }

    private nonisolated static func transport(_ base: URL, _ cloud: URL, refreshToken: String?, saved: (@Sendable () -> String?)?,
                                  onChange: (@Sendable (String?) -> Void)?) -> PassApi {
        let pass = base.absoluteString, cloudBase = cloud.absoluteString, keeper = Keeper(onChange)
        guard let saved else {
            return PassApi(passApi: pass, cloudApi: cloudBase, deviceName: "", refreshToken: refreshToken, keeper: keeper)
        }
        return PassApi.shared(passApi: pass, cloudApi: cloudBase, deviceName: "", refreshToken: refreshToken, keeper: keeper,
                              shared: SessionLock(saved: saved))
    }

    /// `saved` reads the refresh token as saved for every process: the AutoFill extension may have replaced it. With
    /// it, every refresh happens under a lock the processes share, with the newest token.
    public func configure(refreshToken: String?, saved: (@Sendable () -> String?)? = nil, onChange: @escaping @Sendable (String?) -> Void) {
        core = Self.transport(baseURL, cloudURL, refreshToken: refreshToken, saved: saved, onChange: onChange)
    }

    public func adopt(_ session: Session) {
        core.adopt(accessToken: session.access_token, refreshToken: session.refresh_token)
    }

    public func clearTokens() {
        core.clear()
    }

    public var hasSession: Bool { core.refreshToken() != nil }

    // MARK: VaultSpec Cloud (accounts)

    public func cloudRegister(email: String, password: String) async throws {
        let _: Empty = try await cloud("POST", "/v1/auth/register", body: ["email": email, "password": password])
    }

    /// What Cloud wants after the account password.
    public nonisolated enum CloudLogin: Sendable {
        /// A code was emailed.
        case codeSent
        /// Two-step sign-in is on: the code is the authenticator app's, or a recovery code. Nothing was emailed.
        case totpRequired
        /// The user's phone (VaultSpec Authenticator) was asked to approve; it shows `number` among others.
        case approvalPending(requestId: String, number: Int, pollToken: String, expiresAt: String)
    }

    /// Checks the account password. With `approval`, Cloud asks the user's phone to approve first when
    /// they have one set up; otherwise (or without one) it emails a code, or asks for the
    /// authenticator app's when two-step sign-in is on.
    @discardableResult
    public func cloudLogin(email: String, password: String, approval: Bool = false) async throws -> CloudLogin {
        struct Body: Encodable { let email: String; let password: String; let app = "pass"; let approval: Bool?; let device: String? }
        struct Reply: Decodable { let status: String?; let requestId: String?; let number: Int?; let pollToken: String?; let expiresAt: String? }
        #if os(macOS)
        let device = "mac"
        #else
        let device = "ios"
        #endif
        let reply: Reply = try await cloud("POST", "/v1/auth/login", body: Body(
            email: email, password: password, approval: approval ? true : nil, device: approval ? device : nil))
        switch reply.status {
        case "approval_pending":
            guard let id = reply.requestId, let number = reply.number, let token = reply.pollToken, let expires = reply.expiresAt else {
                throw Failure(status: 200, code: "bad_response", message: "VaultSpec Cloud sent a response this version can't read.")
            }
            return .approvalPending(requestId: id, number: number, pollToken: token, expiresAt: expires)
        case "totp_required": return .totpRequired
        default: return .codeSent
        }
    }

    /// Whether the phone has answered a sign-in approval: nil while waiting, the tokens once approved.
    /// Throws "approval_denied" (401) or "approval_expired" (410).
    public func cloudApproval(id: String, pollToken: String) async throws -> CloudTokens? {
        struct Reply: Decodable { let status: String; let accessToken: String?; let refreshToken: String? }
        let reply: Reply = try await cloud("POST", "/v1/auth/approval", body: ["id": id, "pollToken": pollToken])
        guard reply.status == "approved", let access = reply.accessToken, let refresh = reply.refreshToken else { return nil }
        return CloudTokens(accessToken: access, refreshToken: refresh)
    }

    public func cloudVerify(email: String, password: String, code: String) async throws -> CloudTokens {
        #if os(macOS)
        let device = "mac"
        #else
        let device = "ios"
        #endif
        // The device goes in the "new sign-in" email Cloud sends
        return try await cloud("POST", "/v1/auth/login/verify", body: ["email": email, "password": password, "code": code, "device": device])
    }

    public func cloudRefresh(_ refreshToken: String) async throws -> CloudTokens {
        try await cloud("POST", "/v1/auth/refresh", body: ["refreshToken": refreshToken])
    }

    public func cloudLogout(_ refreshToken: String) async {
        _ = try? await (cloud("POST", "/v1/auth/logout", body: ["refreshToken": refreshToken]) as Empty)
    }

    public func cloudVerifyPassword(accessToken: String, password: String) async throws {
        let _: Empty = try await cloud("POST", "/v1/account/verify-password", body: ["password": password], token: accessToken)
    }

    public func cloudChangePassword(accessToken: String, current: String, new: String) async throws -> CloudTokens {
        try await cloud("POST", "/v1/account/password", body: ["currentPassword": current, "newPassword": new], token: accessToken)
    }

    // MARK: Two-step sign-in on the VaultSpec account

    /// With `totp` on, sign-in asks for an authenticator code instead of an emailed one.
    public nonisolated struct TwoFactorState: Decodable, Sendable, Equatable {
        public let totp: Bool
        public let enabledAt: String?
        public let recoveryCodesLeft: Int
        /// Phones with VaultSpec Authenticator that approve sign-ins with a tap.
        public let approvers: Int?
        /// Only after turning it on or asking for new ones; shown once.
        public let recoveryCodes: [String]?
    }

    /// A new authenticator secret, before it's turned on. `uri` is the otpauth:// link in the QR.
    public nonisolated struct TotpSetup: Decodable, Sendable, Equatable {
        public let secret: String
        public let uri: String
        public let method: String?
    }

    public func cloudTwoFactor(accessToken: String) async throws -> TwoFactorState {
        try await cloudSend("GET", "/v1/account/2fa", json: nil, token: accessToken)
    }

    /// `method` "vaultspec" puts a claim in the QR so VaultSpec Authenticator (signed in as the same account) can approve sign-ins.
    public func cloudTotpSetup(accessToken: String, password: String, method: String) async throws -> TotpSetup {
        try await cloud("POST", "/v1/account/2fa/totp/setup", body: ["password": password, "method": method], token: accessToken)
    }

    /// Whether VaultSpec Authenticator has scanned the setup QR.
    public func cloudTotpSetupClaimed(accessToken: String) async throws -> Bool {
        struct Reply: Decodable { let claimed: Bool }
        let reply: Reply = try await cloudSend("GET", "/v1/account/2fa/totp/setup", json: nil, token: accessToken)
        return reply.claimed
    }

    /// Without a code, works once VaultSpec Authenticator has scanned the QR.
    public func cloudTotpEnable(accessToken: String, code: String?) async throws -> TwoFactorState {
        try await cloud("POST", "/v1/account/2fa/totp/enable", body: code.map { ["code": $0] } ?? [:], token: accessToken)
    }

    public func cloudTotpDisable(accessToken: String, password: String, code: String) async throws -> TwoFactorState {
        try await cloud("POST", "/v1/account/2fa/totp/disable", body: ["password": password, "code": code], token: accessToken)
    }

    public func cloudNewRecoveryCodes(accessToken: String, password: String, code: String) async throws -> TwoFactorState {
        try await cloud("POST", "/v1/account/2fa/recovery-codes", body: ["password": password, "code": code], token: accessToken)
    }

    private func cloud<T: Decodable>(_ method: String, _ path: String, body: some Encodable, token: String? = nil) async throws -> T {
        try await cloudSend(method, path, json: try json(body), token: token)
    }

    private func cloudSend<T: Decodable>(_ method: String, _ path: String, json: String?, token: String?) async throws -> T {
        let core = self.core
        return try decode(try await Self.run { try core.cloudCall(method: method, path: path, body: json, token: token) })
    }

    // MARK: Pass accounts

    /// Exchanges a Cloud access token for a Pass session (or "setup_required").
    public func signIn(cloudToken: String, device: String) async throws -> CloudSignIn {
        try await call("POST", "/auth/cloud", body: ["cloud_token": cloudToken, "device_name": device])
    }

    /// First use of Pass by a Cloud account: uploads the keys made on this device.
    public func setup(cloudToken: String, device: String, registration r: VSP.Registration) async throws -> Session {
        struct Body: Encodable {
            let cloud_token: String, device_name: String, kdf: VSP.KdfParams, salt: String, auth_key: String
            let recovery_auth_key: String, public_keys: VSP.PublicKeys, public_keys_signature: VSP.Signature
            let account_key_password: VSP.Envelope, account_key_recovery: VSP.Envelope, private_keys: VSP.Envelope
        }
        return try await call("POST", "/auth/setup", body: Body(
            cloud_token: cloudToken, device_name: device, kdf: r.kdf, salt: r.salt, auth_key: r.auth_key,
            recovery_auth_key: r.recovery_auth_key, public_keys: r.public_keys, public_keys_signature: r.public_keys_signature,
            account_key_password: r.account_key_password, account_key_recovery: r.account_key_recovery, private_keys: r.private_keys))
    }

    /// Whether the account has two-step sign-in on now: it may have been turned on after this device signed in.
    func checkTwoStep(cloudToken: String) async throws -> Bool {
        struct Answer: Decodable { let two_step: Bool }
        let answer: Answer = try await authorized("POST", "/auth/two-step", body: ["cloud_token": cloudToken])
        return answer.two_step
    }

    public func logout() async {
        _ = try? await (authorized("POST", "/auth/logout") as Empty)
        clearTokens()
    }

    /// Re-seals the account key under a new unlock password; `unlockMode` says which password that is.
    public func changePassword(currentAuthKey: Data, new: VSP.NewCredentials, unlockMode: String) async throws {
        struct Body: Encodable { let current_auth_key: String; let new: VSP.NewCredentials; let unlock_mode: String }
        let _: Empty = try await authorized("POST", "/auth/password",
                                            body: Body(current_auth_key: currentAuthKey.base64URL, new: new, unlock_mode: unlockMode))
    }

    /// How Pass checks the VaultSpec account password: the password (version 1 accounts) or a reauth token (version 2).
    public nonisolated enum AccountProof: Sendable {
        case password(String)
        case reauthToken(String)
    }

    /// Forgot the second password: replaces it from this device, where the vault is open. With `unlockMode` "account",
    /// re-seals the vault under an account password changed elsewhere (version 2: Pass's key came from the account key).
    public func resetSecondPassword(cloudToken: String, proof: AccountProof, new: VSP.NewCredentials,
                                    signature: VSP.Signature, unlockMode: String = "second_password") async throws {
        struct Body: Encodable {
            let cloud_token: String; let account_password: String?; let account_reauth_token: String?
            let new: VSP.NewCredentials; let unlock_mode: String; let signature: VSP.Signature
        }
        let body: Body = switch proof {
        case .password(let password):
            Body(cloud_token: cloudToken, account_password: password, account_reauth_token: nil, new: new, unlock_mode: unlockMode, signature: signature)
        case .reauthToken(let token):
            Body(cloud_token: cloudToken, account_password: nil, account_reauth_token: token, new: new, unlock_mode: unlockMode, signature: signature)
        }
        let _: Empty = try await authorized("POST", "/auth/second-password/reset", body: body)
    }

    public func deleteAccount(authKey: Data) async throws {
        let _: Empty = try await authorized("DELETE", "/auth/account", body: ["auth_key": authKey.base64URL])
        clearTokens()
    }

    // MARK: Vaults

    public func sync(since: Int) async throws -> SyncResult {
        // A page at a time, so a large vault never has to fit in one answer. app=4: this app follows policies
        let path = "/sync?since=\(since)&page=1000&app=4"
        var result: SyncResult = try await authorized("GET", path)
        var next = result.next
        while let cursor = next {
            let more: SyncResult = try await authorized(
                "GET", path + "&cursor=" + (cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? cursor))
            result.items += more.items
            next = more.next
        }
        return result
    }

    public func createVault(id: String, metadata: VSP.Envelope, wrappedKey: VSP.WrappedKey, org: OrgVaultFields? = nil) async throws {
        struct Body: Encodable {
            let id: String; let metadata: VSP.Envelope; let wrapped_key: VSP.WrappedKey
            let org_id: String?; let kind: String?; let grant_signature: VSP.Signature?; let recovery_key: OrgVaultFields.Recovery?
        }
        let _: Empty = try await authorized("POST", "/vaults", body: Body(
            id: id, metadata: metadata, wrapped_key: wrappedKey,
            org_id: org?.org_id, kind: org?.kind, grant_signature: org?.grant_signature, recovery_key: org?.recovery_key))
    }

    public func putItem(vault: String, item: String, data: VSPOrg.SealedItem, expectedVersion: Int, keyEpoch: Int = 1) async throws -> RemoteItem {
        struct Body: Encodable { let data: VSPOrg.SealedItem; let expected_version: Int; let key_epoch: Int }
        return try await authorized("PUT", "/vaults/\(vault)/items/\(item)",
                                    body: Body(data: data, expected_version: expectedVersion, key_epoch: keyEpoch))
    }

    public func deleteItem(vault: String, item: String, expectedVersion: Int) async throws {
        let _: Empty = try await authorized("DELETE", "/vaults/\(vault)/items/\(item)?expected_version=\(expectedVersion)")
    }

    /// Servers from before key changes don't know `key_epoch`, so it's sent only once a key has changed.
    private func sent(_ epoch: Int) -> Int? { epoch > 1 ? epoch : nil }

    public func updateVault(id: String, metadata: VSP.Envelope, keyEpoch: Int = 1) async throws {
        struct Body: Encodable { let metadata: VSP.Envelope; let key_epoch: Int? }
        let _: Empty = try await authorized("PATCH", "/vaults/\(id)", body: Body(metadata: metadata, key_epoch: sent(keyEpoch)))
    }

    func changeVaultKey(_ vault: String, _ body: VaultKeyChange) async throws {
        let _: Empty = try await authorized("POST", "/vaults/\(vault)/rotate-key", body: body)
    }

    public func deleteVault(id: String) async throws {
        let _: Empty = try await authorized("DELETE", "/vaults/\(id)")
    }

    /// Moves an item to another vault: deleted here, created there as `toItem` (sealed for that vault).
    public func moveItem(vault: String, item: String, expectedVersion: Int, toVault: String, toItem: String,
                  data: VSPOrg.SealedItem, toKeyEpoch: Int = 1) async throws -> RemoteItem {
        struct Body: Encodable {
            let expected_version: Int; let to_vault_id: String; let to_item_id: String; let data: VSPOrg.SealedItem; let to_key_epoch: Int
        }
        return try await authorized("POST", "/vaults/\(vault)/items/\(item)/move",
                                    body: Body(expected_version: expectedVersion, to_vault_id: toVault, to_item_id: toItem, data: data,
                                               to_key_epoch: toKeyEpoch))
    }

    // MARK: Sharing (api.md "Sharing")

    public func lookup(email: String) async throws -> UserKeys {
        try await authorized("POST", "/users/lookup", body: ["email": email])
    }

    public func userKeys(_ userID: String) async throws -> UserKeys {
        try await authorized("GET", "/auth/keys/\(userID)")
    }

    public func members(vault: String) async throws -> Members {
        try await authorized("GET", "/vaults/\(vault)/members")
    }

    public func addMember(vault: String, user: String, role: String, wrappedKey: VSP.WrappedKey, grantSignature: VSP.Signature,
                          keyEpoch: Int = 1) async throws {
        struct Body: Encodable {
            let user_id: String; let role: String; let wrapped_key: VSP.WrappedKey; let grant_signature: VSP.Signature; let key_epoch: Int?
        }
        let _: Empty = try await authorized("POST", "/vaults/\(vault)/members",
                                            body: Body(user_id: user, role: role, wrapped_key: wrappedKey, grant_signature: grantSignature,
                                                       key_epoch: sent(keyEpoch)))
    }

    public func updateMember(vault: String, user: String, role: String, grantSignature: VSP.Signature, keyEpoch: Int = 1) async throws {
        struct Body: Encodable { let role: String; let grant_signature: VSP.Signature; let key_epoch: Int? }
        let _: Empty = try await authorized("PATCH", "/vaults/\(vault)/members/\(user)",
                                            body: Body(role: role, grant_signature: grantSignature, key_epoch: sent(keyEpoch)))
    }

    public func removeMember(vault: String, user: String) async throws {
        let _: Empty = try await authorized("DELETE", "/vaults/\(vault)/members/\(user)")
    }

    public func invite(vault: String, email: String, role: String) async throws -> RemoteInvite {
        try await authorized("POST", "/vaults/\(vault)/invites", body: ["email": email, "role": role])
    }

    public func cancelInvite(vault: String, id: String) async throws {
        let _: Empty = try await authorized("DELETE", "/vaults/\(vault)/invites/\(id)")
    }

    // MARK: Links to one item

    func shared() async throws -> SharedList { try await authorized("GET", "/shared") }

    func createLink(_ link: NewLink) async throws -> RemoteLink { try await authorized("POST", "/item-links", body: link) }

    func updateLink(_ id: String, once: Bool, expiresAt: String) async throws -> RemoteLink {
        struct Body: Encodable { let once: Bool; let expires_at: String }
        return try await authorized("PATCH", "/item-links/\(id)", body: Body(once: once, expires_at: expiresAt))
    }

    func revokeLink(_ id: String) async throws { let _: Empty = try await authorized("DELETE", "/item-links/\(id)") }

    // MARK: Organisations (api.md "Organisations")

    public func orgInvites() async throws -> [OrgInvite] { try await authorized("GET", "/org-invites") }

    public func answerOrgInvite(_ id: String, accept: Bool) async throws {
        let _: Empty = try await authorized("POST", "/org-invites/\(id)/\(accept ? "accept" : "decline")")
    }

    func report(_ events: [ReportedEvent], to org: String) async throws {
        struct Body: Encodable { let events: [ReportedEvent] }
        let _: Empty = try await authorized("POST", "/orgs/\(org)/events", body: Body(events: events))
    }

    public func orgLog(_ org: String, after seq: Int) async throws -> OrgLog { try await authorized("GET", "/orgs/\(org)/log?after=\(seq)") }

    public func orgPeople(_ org: String) async throws -> [OrgPerson] { try await authorized("GET", "/orgs/\(org)/people") }

    // MARK: Teams (api.md "Teams")

    public func orgTeams(_ org: String) async throws -> [RemoteTeam] { try await authorized("GET", "/orgs/\(org)/teams") }

    func changeTeamKey(_ org: String, team: String, _ body: TeamKeyChange) async throws {
        let _: Empty = try await authorized("POST", "/orgs/\(org)/teams/\(team)/rotate-key", body: body)
    }

    func shareWithTeam(vault: String, team: String, role: String, key: TeamVaultKey, keyEpoch: Int) async throws {
        struct Body: Encodable {
            let role: String; let wrapped_key: VSP.WrappedKey; let team_epoch: Int; let grant_signature: VSP.Signature; let key_epoch: Int
        }
        let _: Empty = try await authorized("PUT", "/vaults/\(vault)/teams/\(team)", body: Body(
            role: role, wrapped_key: key.wrapped_key, team_epoch: key.team_epoch, grant_signature: key.grant_signature, key_epoch: keyEpoch))
    }

    func unshareWithTeam(vault: String, team: String) async throws {
        let _: Empty = try await authorized("DELETE", "/vaults/\(vault)/teams/\(team)")
    }

    // MARK: Attachments

    public func newAttachment(vault: String, item: String, id: String, size: Int) async throws -> AttachmentUpload {
        struct Body: Encodable { let id: String; let size: Int }
        return try await authorized("POST", "/vaults/\(vault)/items/\(item)/attachments", body: Body(id: id, size: size))
    }

    public func completeAttachment(vault: String, id: String) async throws {
        let _: Empty = try await authorized("POST", "/vaults/\(vault)/attachments/\(id)/complete")
    }

    public func attachmentDownload(vault: String, id: String) async throws -> AttachmentDownload {
        try await authorized("GET", "/vaults/\(vault)/attachments/\(id)")
    }

    public func deleteAttachment(vault: String, id: String) async throws {
        let _: Empty = try await authorized("DELETE", "/vaults/\(vault)/attachments/\(id)")
    }

    public func storageUsage() async throws -> StorageUsage {
        try await authorized("GET", "/attachments/usage")
    }

    /// PUTs encrypted bytes to a presigned bucket URL with exactly the headers the API gave. No Authorization.
    public func upload(to url: String, headers: [String: String], blob: Data) async throws {
        let core = self.core
        do {
            try await Self.run { try core.upload(url: url, headers: headers, blob: blob) }
        } catch let failure as Failure where failure.status >= 300 {
            throw Failure(status: failure.status, code: "upload_failed", message: "The file couldn't be uploaded (\(failure.status)). Try again.")
        }
    }

    /// An attachment from its presigned address: at most the largest one there can be.
    public func download(from url: String) async throws -> Data {
        let core = self.core, max = UInt64(VSP.attachmentMaxBytes + VSP.attachmentOverhead)
        do {
            return try await Self.run { try core.download(url: url, headers: [:], max: max) }
        } catch let failure as Failure where failure.status >= 300 {
            throw Failure(status: failure.status, code: "download_failed", message: "The file couldn't be downloaded (\(failure.status)). Try again.")
        }
    }

    // MARK: Transport

    private struct Empty: Decodable {}

    private func json(_ body: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(body), as: UTF8.self) }

    private func decode<T: Decodable>(_ text: String) throws -> T {
        if T.self == Empty.self { return Empty() as! T }
        do {
            return try JSONDecoder().decode(T.self, from: Data(text.utf8))
        } catch {
            throw Failure(status: 200, code: "bad_response", message: "VaultSpec Pass sent a response this version can't read.")
        }
    }

    /// A Pass API call without the session (sign-in, setup).
    private func call<T: Decodable>(_ method: String, _ path: String, body: some Encodable) async throws -> T {
        let core = self.core, body = try json(body)
        return try decode(try await Self.run { try core.openCall(method: method, path: path, body: body) })
    }

    private func authorized<T: Decodable>(_ method: String, _ path: String) async throws -> T {
        try await authorizedSend(method, path, json: nil)
    }

    private func authorized<T: Decodable>(_ method: String, _ path: String, body: some Encodable) async throws -> T {
        try await authorizedSend(method, path, json: try json(body))
    }

    /// Refreshes once on 401 (under the lock shared with the AutoFill extension); if the session can't be refreshed,
    /// it's forgotten, `onChange` hears nil, and this throws `signedOut`.
    private func authorizedSend<T: Decodable>(_ method: String, _ path: String, json: String?) async throws -> T {
        let core = self.core
        return try decode(try await Self.run { try core.call(method: method, path: path, body: json) })
    }

    /// The core's calls block until answered, so they run on a thread of their own rather than one of Swift
    /// concurrency's. Not cancellable: a refresh under way must still save its new token. A caller that went away
    /// meanwhile gets CancellationError, not a connection problem.
    private nonisolated static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let result: Result<T, Error> = await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: Result { try work() })
            }
        }
        switch result {
        case .success(let value): return value
        case .failure(let error as ApiCallError):
            if Task.isCancelled { throw CancellationError() }
            throw Failure(error)
        case .failure(let error): throw error
        }
    }

    /// Hears each new refresh token from the core, to save for the next launch and the other processes.
    private nonisolated final class Keeper: SessionKeeper, @unchecked Sendable {
        let onChange: (@Sendable (String?) -> Void)?
        init(_ onChange: (@Sendable (String?) -> Void)?) { self.onChange = onChange }
        func refreshTokenChanged(token: String?) { onChange?(token) }
    }

    /// The lock every process that shares the session (the app, its AutoFill extension) takes to refresh: a file lock in
    /// the shared container, held on the core's thread, with the token as saved when it's taken.
    private nonisolated final class SessionLock: SharedSession, @unchecked Sendable {
        let saved: @Sendable () -> String?
        private let lock = NSLock()
        private var fd: Int32 = -1
        init(saved: @escaping @Sendable () -> String?) { self.saved = saved }

        func acquire() -> String? {
            let fd = open(Shared.container.appending(path: "session.lock").path, O_CREAT | O_RDWR, 0o600)
            if fd >= 0 { flock(fd, LOCK_EX) }
            lock.withLock { self.fd = fd }
            return saved()
        }

        func release() {
            let fd = lock.withLock { () -> Int32 in let fd = self.fd; self.fd = -1; return fd }
            if fd >= 0 { flock(fd, LOCK_UN); close(fd) }
        }
    }
}

nonisolated extension APIClient.Failure {
    init(_ error: ApiCallError) {
        switch error {
        case .Offline: self = .offline
        case .SignedOut: self = .signedOut
        case let .Server(status, code, reason, currentVersion, _, _):
            self.init(status: Int(status), code: code, message: reason, currentVersion: currentVersion.map { Int($0) })
        case .BadResponse:
            self.init(status: 200, code: "bad_response", message: "VaultSpec Pass sent a response this version can't read.")
        }
    }
}
