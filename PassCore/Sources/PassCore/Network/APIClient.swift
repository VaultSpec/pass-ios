import Foundation
import VaultSpecPassCore

/// The older VaultSpec Cloud sign-in (email, password, then an emailed code or the phone's approval) and the records the
/// screens show. pass-core carries the calls; its `PassApp` does everything else, Pass's own session included.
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

    /// A VaultSpec Cloud sign-in (email + account password + emailed code).
    public nonisolated struct CloudTokens: Decodable, Sendable { let accessToken: String; let refreshToken: String }

    public nonisolated struct RemoteTeam: Decodable, Identifiable, Sendable {
        public nonisolated struct Member: Decodable, Sendable { public let user_id: String; public let email: String; public let role: String }
        public let id: String
        public let name: String
        public let epoch: Int
        public let `public`: [String: String]
        public let members: [Member]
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

    public nonisolated struct StorageUsage: Decodable, Sendable {
        public let used: Int
        public let limit: Int
        public let max_file_size: Int
    }

    // MARK: Organisation types

    /// A team you're in. `keys`: each version of its key still in use, wrapped for you.
    public nonisolated struct MyTeam: Codable, Sendable {
        public let id: String
        public let name: String
        public let role: String
        public let epoch: Int
        public let keys: [String: VSP.WrappedKey]
    }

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

    /// A vault you can open that other people can too, or are invited to.
    public nonisolated struct SharedVault: Decodable, Identifiable, Equatable, Sendable {
        public let id: String
        public let people: Int
        public let invites: Int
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

    /// pass-core's transport, without a Pass session: the older VaultSpec sign-in only. pass-core's `PassApp` holds the session.
    private let core: PassApi

    public init(baseURL: URL = APIClient.defaultBaseURL, cloudURL: URL = APIClient.defaultCloudURL) {
        core = PassApi(passApi: baseURL.absoluteString, cloudApi: cloudURL.absoluteString, deviceName: "", refreshToken: nil, keeper: Keeper())
    }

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

    public func cloudLogout(_ refreshToken: String) async {
        _ = try? await (cloud("POST", "/v1/auth/logout", body: ["refreshToken": refreshToken]) as Empty)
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

    // MARK: Transport

    private func cloud<T: Decodable>(_ method: String, _ path: String, body: some Encodable, token: String? = nil) async throws -> T {
        try await cloudSend(method, path, json: try json(body), token: token)
    }

    private func cloudSend<T: Decodable>(_ method: String, _ path: String, json: String?, token: String?) async throws -> T {
        let core = self.core
        return try decode(try await Self.run { try core.cloudCall(method: method, path: path, body: json, token: token) })
    }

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

    /// The core's calls block until answered, so they run on a thread of their own rather than one of Swift
    /// concurrency's. A caller that went away meanwhile gets CancellationError, not a connection problem.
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

    /// There's no session to keep.
    private nonisolated final class Keeper: SessionKeeper {
        func refreshTokenChanged(token: String?) {}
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
