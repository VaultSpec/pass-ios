import Foundation

/// Client for the VaultSpec Pass API (FE/spec/api.md). Refreshes the access token once on 401.
actor APIClient {
    nonisolated struct Failure: LocalizedError, Sendable {
        let status: Int
        let code: String
        let message: String
        var currentVersion: Int?

        var errorDescription: String? { message }

        static let offline = Failure(status: 0, code: "offline",
                                     message: "Can't reach VaultSpec Pass. Check your connection and try again.")
        static let signedOut = Failure(status: 401, code: "unauthorized", message: "Your session has ended. Sign in again.")
    }

    // MARK: Response bodies

    nonisolated struct Prelogin: Decodable, Sendable { let kdf: VSP.KdfParams; let salt: String }

    nonisolated struct AccountKeys: Codable, Sendable {
        let user_id: String
        let email: String
        let kdf: VSP.KdfParams
        let salt: String
        let public_keys: VSP.PublicKeys
        let account_key_password: VSP.Envelope
        let private_keys: VSP.Envelope
        let key_version: Int
    }

    nonisolated struct Session: Decodable, Sendable {
        let access_token: String
        let refresh_token: String
        let account: AccountKeys
    }

    nonisolated struct Tokens: Decodable, Sendable { let access_token: String; let refresh_token: String }

    nonisolated struct UserKeys: Decodable, Sendable {
        let user_id: String
        let email: String
        let public_keys: VSP.PublicKeys
        let public_keys_signature: VSP.Signature
    }

    nonisolated struct RemoteVault: Codable, Sendable {
        let id: String
        let role: String
        let metadata: VSP.Envelope?
        let wrapped_key: VSP.WrappedKey?
        let revision: Int
        let deleted: Bool
    }

    nonisolated struct RemoteItem: Codable, Sendable {
        let id: String
        let vault_id: String
        let data: VSP.Envelope?
        let version: Int
        let revision: Int
        let deleted: Bool
    }

    nonisolated struct SyncResult: Codable, Sendable {
        let revision: Int
        let full: Bool
        let vaults: [RemoteVault]
        let items: [RemoteItem]
    }

    // MARK: State

    nonisolated static let defaultBaseURL: URL = {
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: "apiBaseURL"), let url = URL(string: override) {
            return url
        }
        // Set per build in Config/Debug-Info.plist (VSP_API_BASE_URL), so a real device can reach the Mac
        if let value = Bundle.main.object(forInfoDictionaryKey: "VSPAPIBaseURL") as? String,
           !value.isEmpty, let url = URL(string: value) {
            return url
        }
        return URL(string: "http://127.0.0.1:8000")!
        #else
        return URL(string: "https://pass-api.vaultspec.in")!
        #endif
    }()

    private let baseURL: URL
    private let urlSession: URLSession
    private var accessToken: String?
    private var refreshToken: String?
    /// Called with the new refresh token whenever it rotates, so it can be saved to the Keychain.
    private var onRefreshTokenChange: (@Sendable (String?) -> Void)?

    init(baseURL: URL = APIClient.defaultBaseURL) {
        self.baseURL = baseURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        urlSession = URLSession(configuration: configuration)
    }

    func configure(refreshToken: String?, onChange: @escaping @Sendable (String?) -> Void) {
        self.refreshToken = refreshToken
        onRefreshTokenChange = onChange
    }

    func adopt(_ session: Session) {
        accessToken = session.access_token
        setRefresh(session.refresh_token)
    }

    func clearTokens() {
        accessToken = nil
        setRefresh(nil)
    }

    var hasSession: Bool { refreshToken != nil }

    private func setRefresh(_ token: String?) {
        refreshToken = token
        onRefreshTokenChange?(token)
    }

    // MARK: Accounts

    func prelogin(email: String) async throws -> Prelogin {
        try await call("POST", "/auth/prelogin", body: ["email": email])
    }

    func register(_ registration: VSP.Registration) async throws {
        let _: Empty = try await call("POST", "/auth/register", body: registration)
    }

    func resendCode(email: String) async throws {
        let _: Empty = try await call("POST", "/auth/resend-code", body: ["email": email])
    }

    func verifyEmail(email: String, code: String, device: String) async throws -> Session {
        try await call("POST", "/auth/verify-email", body: ["email": email, "code": code, "device_name": device])
    }

    func login(email: String, authKey: Data, device: String) async throws -> Session {
        try await call("POST", "/auth/login", body: ["email": email, "auth_key": authKey.base64URL, "device_name": device])
    }

    func logout() async {
        _ = try? await (authorized("POST", "/auth/logout") as Empty)
        clearTokens()
    }

    func changePassword(currentAuthKey: Data, new: VSP.NewCredentials) async throws {
        struct Body: Encodable { let current_auth_key: String; let new: VSP.NewCredentials }
        let _: Empty = try await authorized("POST", "/auth/password", body: Body(current_auth_key: currentAuthKey.base64URL, new: new))
    }

    func deleteAccount(authKey: Data) async throws {
        let _: Empty = try await authorized("DELETE", "/auth/account", body: ["auth_key": authKey.base64URL])
        clearTokens()
    }

    // MARK: Vaults

    func sync(since: Int) async throws -> SyncResult {
        try await authorized("GET", "/sync?since=\(since)")
    }

    func createVault(id: String, metadata: VSP.Envelope, wrappedKey: VSP.WrappedKey) async throws {
        struct Body: Encodable { let id: String; let metadata: VSP.Envelope; let wrapped_key: VSP.WrappedKey }
        let _: Empty = try await authorized("POST", "/vaults", body: Body(id: id, metadata: metadata, wrapped_key: wrappedKey))
    }

    func putItem(vault: String, item: String, data: VSP.Envelope, expectedVersion: Int) async throws -> RemoteItem {
        struct Body: Encodable { let data: VSP.Envelope; let expected_version: Int }
        return try await authorized("PUT", "/vaults/\(vault)/items/\(item)", body: Body(data: data, expected_version: expectedVersion))
    }

    func deleteItem(vault: String, item: String, expectedVersion: Int) async throws {
        let _: Empty = try await authorized("DELETE", "/vaults/\(vault)/items/\(item)?expected_version=\(expectedVersion)")
    }

    // MARK: Transport

    private struct Empty: Decodable {}
    private struct ErrorBody: Decodable { let error: String; let message: String }

    private func json(_ body: some Encodable) throws -> Data { try JSONEncoder().encode(body) }

    private func call<T: Decodable>(_ method: String, _ path: String, body: some Encodable) async throws -> T {
        try await send(method, path, json: try json(body), token: nil)
    }

    private func authorized<T: Decodable>(_ method: String, _ path: String) async throws -> T {
        try await authorizedSend(method, path, json: nil)
    }

    private func authorized<T: Decodable>(_ method: String, _ path: String, body: some Encodable) async throws -> T {
        try await authorizedSend(method, path, json: try json(body))
    }

    private func authorizedSend<T: Decodable>(_ method: String, _ path: String, json: Data?) async throws -> T {
        if accessToken == nil { try await refresh() }
        do {
            return try await send(method, path, json: json, token: accessToken)
        } catch let failure as Failure where failure.code == "unauthorized" {
            try await refresh()
            return try await send(method, path, json: json, token: accessToken)
        }
    }

    private func refresh() async throws {
        guard let refreshToken else { throw Failure.signedOut }
        do {
            let tokens: Tokens = try await call("POST", "/auth/refresh", body: ["refresh_token": refreshToken])
            accessToken = tokens.access_token
            setRefresh(tokens.refresh_token)
        } catch let failure as Failure where failure.status == 401 {
            clearTokens()
            throw Failure.signedOut
        }
    }

    private func send<T: Decodable>(_ method: String, _ path: String, json: Data?, token: String?) async throws -> T {
        var request = URLRequest(url: URL(string: path, relativeTo: baseURL)!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = json
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await urlSession.data(for: request) } catch { throw Failure.offline }

        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let parsed = try? JSONDecoder().decode(ErrorBody.self, from: data)
            throw Failure(status: status, code: parsed?.error ?? "http_\(status)",
                          message: parsed?.message ?? "Something went wrong (\(status)). Try again.",
                          currentVersion: http?.value(forHTTPHeaderField: "X-Current-Version").flatMap(Int.init))
        }
        if T.self == Empty.self { return Empty() as! T }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw Failure(status: status, code: "bad_response", message: "VaultSpec Pass sent a response this version can't read.")
        }
    }
}
