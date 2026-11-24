import Foundation

/// Client for the VaultSpec Pass API (FE/spec/api.md), plus the VaultSpec Cloud calls Pass needs
/// (accounts live there). Refreshes the Pass access token once on 401.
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

    nonisolated struct AccountKeys: Codable, Sendable {
        let user_id: String
        let email: String
        var kdf: VSP.KdfParams
        var salt: String
        let public_keys: VSP.PublicKeys
        var account_key_password: VSP.Envelope
        let private_keys: VSP.Envelope
        let key_version: Int
        /// "account": the VaultSpec account password unlocks the vault; "second_password": a separate one does.
        var unlock_mode: String? = "account"

        var usesSecondPassword: Bool { unlock_mode == "second_password" }
    }

    nonisolated struct Session: Decodable, Sendable {
        let access_token: String
        let refresh_token: String
        let account: AccountKeys
    }

    nonisolated struct Tokens: Decodable, Sendable { let access_token: String; let refresh_token: String }

    /// A VaultSpec Cloud sign-in (email + account password + emailed code).
    nonisolated struct CloudTokens: Decodable, Sendable { let accessToken: String; let refreshToken: String }

    /// Pass's answer to a Cloud sign-in: a session, or "setup_required" the first time this account uses Pass.
    nonisolated struct CloudSignIn: Decodable, Sendable {
        let status: String
        let email: String
        let session: Session?
    }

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

    nonisolated struct AttachmentUpload: Decodable, Sendable {
        let id: String
        let upload_url: String
        let upload_headers: [String: String]?
        let expires_in: Int
    }

    nonisolated struct AttachmentDownload: Decodable, Sendable {
        let id: String
        let download_url: String
        let size: Int
        let expires_in: Int
    }

    nonisolated struct StorageUsage: Decodable, Sendable {
        let used: Int
        let limit: Int
        let max_file_size: Int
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
        #endif
        return URL(string: "https://pass-api.vaultspec.in")!
    }()

    /// VaultSpec Cloud, where accounts live. Debug builds: `-cloudBaseURL`; with only `-apiBaseURL`, port 8080 on
    /// that host; else `VSP_CLOUD_BASE_URL`. Production otherwise.
    nonisolated static let defaultCloudURL: URL = {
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
    private let urlSession: URLSession
    /// Files go straight to and from the storage bucket; they can take a while on a phone connection.
    private let fileSession: URLSession
    private var accessToken: String?
    private var refreshToken: String?
    /// Called with the new refresh token whenever it rotates, so it can be saved to the Keychain.
    private var onRefreshTokenChange: (@Sendable (String?) -> Void)?
    /// The saved refresh token, read just before refreshing: the AutoFill extension may have rotated it.
    private var savedRefreshToken: (@Sendable () -> String?)?

    init(baseURL: URL = APIClient.defaultBaseURL, cloudURL: URL = APIClient.defaultCloudURL) {
        self.baseURL = baseURL
        self.cloudURL = cloudURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        urlSession = URLSession(configuration: configuration)
        let files = URLSessionConfiguration.ephemeral
        files.timeoutIntervalForRequest = 60
        files.timeoutIntervalForResource = 300
        fileSession = URLSession(configuration: files)
    }

    func configure(refreshToken: String?, saved: (@Sendable () -> String?)? = nil, onChange: @escaping @Sendable (String?) -> Void) {
        self.refreshToken = refreshToken
        savedRefreshToken = saved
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

    // MARK: VaultSpec Cloud (accounts)

    func cloudRegister(email: String, password: String) async throws {
        let _: Empty = try await cloud("POST", "/v1/auth/register", body: ["email": email, "password": password])
    }

    /// Checks the account password and emails a code.
    func cloudLogin(email: String, password: String) async throws {
        let _: Empty = try await cloud("POST", "/v1/auth/login", body: ["email": email, "password": password])
    }

    func cloudVerify(email: String, password: String, code: String) async throws -> CloudTokens {
        try await cloud("POST", "/v1/auth/login/verify", body: ["email": email, "password": password, "code": code])
    }

    func cloudRefresh(_ refreshToken: String) async throws -> CloudTokens {
        try await cloud("POST", "/v1/auth/refresh", body: ["refreshToken": refreshToken])
    }

    func cloudLogout(_ refreshToken: String) async {
        _ = try? await (cloud("POST", "/v1/auth/logout", body: ["refreshToken": refreshToken]) as Empty)
    }

    func cloudVerifyPassword(accessToken: String, password: String) async throws {
        let _: Empty = try await cloud("POST", "/v1/account/verify-password", body: ["password": password], token: accessToken)
    }

    func cloudChangePassword(accessToken: String, current: String, new: String) async throws -> CloudTokens {
        try await cloud("POST", "/v1/account/password", body: ["currentPassword": current, "newPassword": new], token: accessToken)
    }

    private func cloud<T: Decodable>(_ method: String, _ path: String, body: some Encodable, token: String? = nil) async throws -> T {
        try await send(method, path, json: try json(body), token: token, base: cloudURL)
    }

    // MARK: Pass accounts

    /// Exchanges a Cloud access token for a Pass session (or "setup_required").
    func signIn(cloudToken: String, device: String) async throws -> CloudSignIn {
        try await call("POST", "/auth/cloud", body: ["cloud_token": cloudToken, "device_name": device])
    }

    /// First use of Pass by a Cloud account: uploads the keys made on this device.
    func setup(cloudToken: String, device: String, registration r: VSP.Registration) async throws -> Session {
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

    func logout() async {
        _ = try? await (authorized("POST", "/auth/logout") as Empty)
        clearTokens()
    }

    /// Re-seals the account key under a new unlock password; `unlockMode` says which password that is.
    func changePassword(currentAuthKey: Data, new: VSP.NewCredentials, unlockMode: String) async throws {
        struct Body: Encodable { let current_auth_key: String; let new: VSP.NewCredentials; let unlock_mode: String }
        let _: Empty = try await authorized("POST", "/auth/password",
                                            body: Body(current_auth_key: currentAuthKey.base64URL, new: new, unlock_mode: unlockMode))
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

    func updateVault(id: String, metadata: VSP.Envelope) async throws {
        struct Body: Encodable { let metadata: VSP.Envelope }
        let _: Empty = try await authorized("PATCH", "/vaults/\(id)", body: Body(metadata: metadata))
    }

    func deleteVault(id: String) async throws {
        let _: Empty = try await authorized("DELETE", "/vaults/\(id)")
    }

    /// Moves an item to another vault: deleted here, created there as `toItem` (sealed for that vault).
    func moveItem(vault: String, item: String, expectedVersion: Int, toVault: String, toItem: String,
                  data: VSP.Envelope) async throws -> RemoteItem {
        struct Body: Encodable { let expected_version: Int; let to_vault_id: String; let to_item_id: String; let data: VSP.Envelope }
        return try await authorized("POST", "/vaults/\(vault)/items/\(item)/move",
                                    body: Body(expected_version: expectedVersion, to_vault_id: toVault, to_item_id: toItem, data: data))
    }

    // MARK: Attachments

    func newAttachment(vault: String, item: String, id: String, size: Int) async throws -> AttachmentUpload {
        struct Body: Encodable { let id: String; let size: Int }
        return try await authorized("POST", "/vaults/\(vault)/items/\(item)/attachments", body: Body(id: id, size: size))
    }

    func completeAttachment(vault: String, id: String) async throws {
        let _: Empty = try await authorized("POST", "/vaults/\(vault)/attachments/\(id)/complete")
    }

    func attachmentDownload(vault: String, id: String) async throws -> AttachmentDownload {
        try await authorized("GET", "/vaults/\(vault)/attachments/\(id)")
    }

    func deleteAttachment(vault: String, id: String) async throws {
        let _: Empty = try await authorized("DELETE", "/vaults/\(vault)/attachments/\(id)")
    }

    func storageUsage() async throws -> StorageUsage {
        try await authorized("GET", "/attachments/usage")
    }

    /// PUTs encrypted bytes to a presigned bucket URL with exactly the headers the API gave. No Authorization.
    func upload(to url: String, headers: [String: String], blob: Data) async throws {
        guard let target = URL(string: url) else { throw Failure(status: 0, code: "bad_response", message: "Bad upload address.") }
        var request = URLRequest(url: target)
        request.httpMethod = "PUT"
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let response: URLResponse
        do { (_, response) = try await fileSession.upload(for: request, from: blob) } catch { throw Failure.offline }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw Failure(status: status, code: "upload_failed", message: "The file couldn't be uploaded (\(status)). Try again.")
        }
    }

    func download(from url: String) async throws -> Data {
        guard let target = URL(string: url) else { throw Failure(status: 0, code: "bad_response", message: "Bad download address.") }
        let data: Data, response: URLResponse
        do { (data, response) = try await fileSession.data(from: target) } catch { throw Failure.offline }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw Failure(status: status, code: "download_failed", message: "The file couldn't be downloaded (\(status)). Try again.")
        }
        return data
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
        try await Shared.withLock("session") {
            if let latest = savedRefreshToken?() { refreshToken = latest }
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
    }

    private func send<T: Decodable>(_ method: String, _ path: String, json: Data?, token: String?, base: URL? = nil) async throws -> T {
        var request = URLRequest(url: URL(string: path, relativeTo: base ?? baseURL)!)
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
