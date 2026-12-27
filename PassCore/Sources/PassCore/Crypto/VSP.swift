import Foundation
import VaultSpecPassCore

/// VaultSpec Pass protocol v1, as specified in FE/spec/protocol.md.
///
/// The protocol itself is pass-core's (github.com/VaultSpec/pass-core), the same Rust code as the Android, Linux and
/// Windows apps; this is its Swift shape for the apps. VaultSpecPassTests checks every value in
/// FE/spec/test-vectors.json and the official X-Wing vectors through it.
public nonisolated enum VSP {
    public enum Failure: LocalizedError {
        case decryption, badKey, unsupported, invalidRecoveryKey

        public var errorDescription: String? {
            switch self {
            case .decryption: "This data couldn't be decrypted."
            case .badKey: "A key has the wrong format."
            case .unsupported: "This data was made by a newer version of VaultSpec Pass."
            case .invalidRecoveryKey: "That recovery key isn't valid. Check each group of four characters."
            }
        }
    }

    /// The core's error as one of ours.
    static func core<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let error as ProtocolError {
            switch error {
            case .Decrypt: throw Failure.decryption
            case .Unsupported: throw Failure.unsupported
            case .InvalidRecoveryKey: throw Failure.invalidRecoveryKey
            case .Invalid, .Log: throw Failure.badKey
            }
        }
    }

    public static let version = 1
    public static let saltBytes = 16

    // MARK: Password → keys

    public struct KdfParams: Codable, Equatable, Sendable {
        public var alg = "argon2id"
        public var m: Int
        public var t: Int
        public var p: Int

        public static let `default` = KdfParams(m: 65536, t: 3, p: 4)
    }

    /// Unicode NFC, then UTF-8, so a password gives the same bytes on every platform. (The core does the same before
    /// Argon2id; this is for showing and checking it.)
    public static func normalize(_ password: String) -> Data {
        Data(password.precomposedStringWithCanonicalMapping.utf8)
    }

    /// Argon2id. Slow and memory-hard on purpose: call off the main thread.
    public static func masterKey(password: String, salt: Data, params: KdfParams) throws -> Data {
        guard params.alg == "argon2id" else { throw Failure.unsupported }
        guard let m = UInt32(exactly: params.m), let t = UInt32(exactly: params.t), let p = UInt32(exactly: params.p)
        else { throw Failure.unsupported }
        return try core { try vspMasterKey(password: password, salt: salt, m: m, t: t, p: p) }
    }

    /// HKDF-SHA256 with an empty salt (RFC 5869 then uses 32 zero bytes). The protocol only uses 32 bytes.
    public static func hkdf(_ ikm: Data, info: String, length: Int = 32) -> Data {
        precondition(length == 32, "the protocol's HKDF outputs are 32 bytes")
        return vspHkdf(ikm: ikm, info: info)
    }

    public static func authKey(_ masterKey: Data) -> Data { hkdf(masterKey, info: "vsp:v1:auth") }
    public static func encKey(_ masterKey: Data) -> Data { hkdf(masterKey, info: "vsp:v1:enc") }
    public static func recoveryAuthKey(_ recoveryKey: Data) -> Data { hkdf(recoveryKey, info: "vsp:v1:recovery-auth") }

    // MARK: Envelopes (AES-256-GCM)

    public struct Envelope: Codable, Equatable, Sendable {
        public var v: Int
        public var n: String
        public var c: String

        init(v: Int, n: String, c: String) { self.v = v; self.n = n; self.c = c }
        init(_ e: VspEnvelope) { self.init(v: Int(e.v), n: e.n, c: e.c) }

        func forCore() throws -> VspEnvelope {
            guard let v = UInt32(exactly: v) else { throw Failure.unsupported }
            return VspEnvelope(v: v, n: n, c: c)
        }
    }

    public static func seal(_ key: Data, _ plaintext: Data, aad: String, nonce: Data? = nil) throws -> Envelope {
        Envelope(try core { try vspSeal(key: key, plaintext: plaintext, aad: aad, nonce: nonce) })
    }

    public static func open(_ key: Data, _ envelope: Envelope, aad: String) throws -> Data {
        guard envelope.v == version else { throw Failure.unsupported }
        let sealed = try envelope.forCore()
        do { return try core { try vspOpen(key: key, envelope: sealed, aad: aad) } } catch Failure.badKey { throw Failure.decryption }
    }

    public static func encryptJSON<T: Encodable>(_ key: Data, _ value: T, aad: String) throws -> Envelope {
        try seal(key, JSONEncoder().encode(value), aad: aad)
    }

    public static func decryptJSON<T: Decodable>(_ type: T.Type, _ key: Data, _ envelope: Envelope, aad: String) throws -> T {
        try JSONDecoder().decode(type, from: open(key, envelope, aad: aad))
    }

    public enum AAD {
        public static let accountKeyPassword = "vsp:v1:account-key:password"
        public static let accountKeyRecovery = "vsp:v1:account-key:recovery"
        public static let privateKeys = "vsp:v1:private-keys"
        public static func vaultKey(vault: String, user: String) -> String { "vsp:v1:vault-key:\(vault):\(user)" }
        public static func vault(_ id: String) -> String { "vsp:v1:vault:\(id)" }
        public static func item(vault: String, item: String) -> String { "vsp:v1:item:\(vault):\(item)" }
        public static func attachment(_ id: String) -> String { "vsp:v1:attachment:\(id)" }
    }

    // MARK: Attachments (protocol §6): 0x01 ‖ nonce ‖ AES-256-GCM(fileKey, bytes, "vsp:v1:attachment:<id>")

    public static let attachmentOverhead = 1 + 12 + 16
    public static let attachmentMaxBytes = 25 * 1024 * 1024

    public static func encryptAttachment(_ fileKey: Data, _ data: Data, id: String, nonce: Data? = nil) throws -> Data {
        try core { try vspEncryptAttachment(fileKey: fileKey, data: data, id: id, nonce: nonce) }
    }

    public static func decryptAttachment(_ fileKey: Data, _ blob: Data, id: String) throws -> Data {
        guard blob.count >= attachmentOverhead, blob.first == 1 else { throw Failure.unsupported }
        do { return try core { try vspDecryptAttachment(fileKey: fileKey, blob: Data(blob), id: id) } } catch Failure.badKey {
            throw Failure.decryption
        }
    }

    // MARK: User keys

    /// Every private key is a 32-byte seed.
    public struct PrivateKeys: Codable, Equatable, Sendable {
        public var xwing: Data
        public var ed25519: Data
        public var mldsa65: Data

        public static func generate() -> PrivateKeys {
            PrivateKeys(xwing: .random(32), ed25519: .random(32), mldsa65: .random(32))
        }

        private enum CodingKeys: String, CodingKey { case v, xwing, ed25519, mldsa65 }

        public init(xwing: Data, ed25519: Data, mldsa65: Data) {
            self.xwing = xwing; self.ed25519 = ed25519; self.mldsa65 = mldsa65
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard try c.decode(Int.self, forKey: .v) == VSP.version else { throw Failure.unsupported }
            func seed(_ key: CodingKeys) throws -> Data {
                guard let data = Data(base64URL: try c.decode(String.self, forKey: key)), data.count == 32 else {
                    throw Failure.badKey
                }
                return data
            }
            xwing = try seed(.xwing); ed25519 = try seed(.ed25519); mldsa65 = try seed(.mldsa65)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(VSP.version, forKey: .v)
            try c.encode(xwing.base64URL, forKey: .xwing)
            try c.encode(ed25519.base64URL, forKey: .ed25519)
            try c.encode(mldsa65.base64URL, forKey: .mldsa65)
        }

        var forCore: VspPrivateKeys { VspPrivateKeys(xwing: xwing, ed25519: ed25519, mldsa65: mldsa65) }

        public func publicKeys() throws -> PublicKeys {
            PublicKeys(try VSP.core { try vspPublicKeys(keys: forCore) })
        }
    }

    public struct PublicKeys: Codable, Equatable, Sendable {
        public var xwing: Data     // 1216 bytes
        public var ed25519: Data   // 32
        public var mldsa65: Data   // 1952

        private enum CodingKeys: String, CodingKey { case v, xwing, ed25519, mldsa65 }

        public init(xwing: Data, ed25519: Data, mldsa65: Data) {
            self.xwing = xwing; self.ed25519 = ed25519; self.mldsa65 = mldsa65
        }

        init(_ k: VspPublicKeys) { self.init(xwing: k.xwing, ed25519: k.ed25519, mldsa65: k.mldsa65) }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard try c.decode(Int.self, forKey: .v) == VSP.version else { throw Failure.unsupported }
            guard let x = Data(base64URL: try c.decode(String.self, forKey: .xwing)), x.count == 1216,
                  let e = Data(base64URL: try c.decode(String.self, forKey: .ed25519)), e.count == 32,
                  let m = Data(base64URL: try c.decode(String.self, forKey: .mldsa65)), m.count == 1952
            else { throw Failure.badKey }
            xwing = x; ed25519 = e; mldsa65 = m
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(VSP.version, forKey: .v)
            try c.encode(xwing.base64URL, forKey: .xwing)
            try c.encode(ed25519.base64URL, forKey: .ed25519)
            try c.encode(mldsa65.base64URL, forKey: .mldsa65)
        }

        var forCore: VspPublicKeys { VspPublicKeys(xwing: xwing, ed25519: ed25519, mldsa65: mldsa65) }

        /// Fixed-length concatenation used inside signed messages.
        public var encoded: Data { xwing + ed25519 + mldsa65 }

        /// First 16 bytes of SHA-256, as 32 hex characters in groups of 4.
        public var fingerprint: String { (try? vspFingerprint(keys: forCore)) ?? "" }
    }

    public static func bundleMessage(_ keys: PublicKeys) -> Data { Data("vsp:v1:public-keys:".utf8) + keys.encoded }

    public static func rotationMessage(userID: String, newKeys: PublicKeys) -> Data {
        Data("vsp:v1:rotate:\(userID):".utf8) + newKeys.encoded
    }

    /// Signed to replace a forgotten second password from a device where the vault is open (protocol §5).
    public static func resetUnlockMessage(userID: String, salt: Data, authKey: Data) -> Data {
        Data("vsp:v1:reset-unlock:\(userID):".utf8) + salt + authKey
    }

    public struct Signature: Codable, Equatable, Sendable {
        public var v: Int
        public var ed25519: String
        public var mldsa65: String

        init(v: Int, ed25519: String, mldsa65: String) { self.v = v; self.ed25519 = ed25519; self.mldsa65 = mldsa65 }
        init(_ s: VspSignature) { self.init(v: Int(s.v), ed25519: s.ed25519, mldsa65: s.mldsa65) }
        var forCore: VspSignature? { UInt32(exactly: v).map { VspSignature(v: $0, ed25519: ed25519, mldsa65: mldsa65) } }
    }

    /// Hybrid signature: Ed25519 and ML-DSA-65 (empty context) over the same message.
    public static func sign(_ keys: PrivateKeys, _ message: Data) throws -> Signature {
        Signature(try core { try vspSign(keys: keys.forCore, message: message) })
    }

    /// True only when BOTH signatures are valid.
    public static func verify(_ keys: PublicKeys, _ message: Data, _ signature: Signature) -> Bool {
        guard signature.v == version, let signature = signature.forCore else { return false }
        return vspVerify(keys: keys.forCore, message: message, signature: signature)
    }

    // MARK: Vault keys

    public struct WrappedKey: Codable, Equatable, Sendable {
        public var v: Int
        public var kem: String
        public var n: String
        public var c: String

        init(v: Int, kem: String, n: String, c: String) { self.v = v; self.kem = kem; self.n = n; self.c = c }
        init(_ w: VspWrappedKey) { self.init(v: Int(w.v), kem: w.kem, n: w.n, c: w.c) }

        func forCore() throws -> VspWrappedKey {
            guard let v = UInt32(exactly: v) else { throw Failure.decryption }
            return VspWrappedKey(v: v, kem: kem, n: n, c: c)
        }
    }

    /// X-Wing to the recipient, then AES-GCM under HKDF(shared secret), bound to vault and user.
    public static func wrapVaultKey(_ vaultKey: Data, for recipient: PublicKeys, vault: String, user: String) throws -> WrappedKey {
        WrappedKey(try core { try vspWrapVaultKey(recipientXwing: recipient.xwing, vaultKey: vaultKey, vault: vault, user: user) })
    }

    public static func unwrapVaultKey(_ wrapped: WrappedKey, with keys: PrivateKeys, vault: String, user: String) throws -> Data {
        let sealed = try wrapped.forCore()
        do {
            return try core { try vspUnwrapVaultKey(keys: keys.forCore, wrapped: sealed, vault: vault, user: user) }
        } catch Failure.badKey { throw Failure.decryption }
    }

    // MARK: Recovery key

    /// 32 bytes → 52 base32 characters in groups of 4, e.g. "ABCD-EFGH-…".
    public static func recoveryKeyText(_ key: Data) -> String {
        precondition(key.count == 32)
        return try! vspRecoveryKeyText(key: key)
    }

    /// Accepts any case, spaces or dashes; rejects anything that isn't exactly 52 base32 characters.
    public static func recoveryKey(fromText text: String) throws -> Data {
        do { return try vspRecoveryKeyFromText(text: text) } catch { throw Failure.invalidRecoveryKey }
    }

    // MARK: Accounts

    public struct Registration: Encodable, Sendable {
        public var email: String
        public var kdf: KdfParams
        public var salt: String
        public var auth_key: String
        public var recovery_auth_key: String
        public var public_keys: PublicKeys
        public var public_keys_signature: Signature
        public var account_key_password: Envelope
        public var account_key_recovery: Envelope
        public var private_keys: Envelope
    }

    public struct NewAccount: Sendable {
        public var accountKey: Data
        public var recoveryKey: Data
        public var privateKeys: PrivateKeys
        public var registration: Registration
    }

    /// Everything a new account needs. Slow (Argon2id): call off the main thread.
    public static func createAccount(email: String, password: String, params: KdfParams = .default) throws -> NewAccount {
        let salt = Data.random(saltBytes)
        let master = try masterKey(password: password, salt: salt, params: params)
        let accountKey = Data.random(32), recoveryKey = Data.random(32)
        let privateKeys = PrivateKeys.generate()
        let publicKeys = try privateKeys.publicKeys()
        let registration = Registration(
            email: email, kdf: params, salt: salt.base64URL,
            auth_key: authKey(master).base64URL,
            recovery_auth_key: recoveryAuthKey(recoveryKey).base64URL,
            public_keys: publicKeys,
            public_keys_signature: try sign(privateKeys, bundleMessage(publicKeys)),
            account_key_password: try seal(encKey(master), accountKey, aad: AAD.accountKeyPassword),
            account_key_recovery: try seal(recoveryKey, accountKey, aad: AAD.accountKeyRecovery),
            private_keys: try encryptJSON(accountKey, privateKeys, aad: AAD.privateKeys)
        )
        return NewAccount(accountKey: accountKey, recoveryKey: recoveryKey, privateKeys: privateKeys,
                          registration: registration)
    }

    /// The password slot for a new password, around the same accountKey (password change, recovery).
    public struct NewCredentials: Encodable, Sendable {
        public var kdf: KdfParams
        public var salt: String
        public var auth_key: String
        public var account_key_password: Envelope
    }

    public static func credentials(password: String, accountKey: Data, params: KdfParams = .default) throws -> NewCredentials {
        let salt = Data.random(saltBytes)
        let master = try masterKey(password: password, salt: salt, params: params)
        return NewCredentials(kdf: params, salt: salt.base64URL, auth_key: authKey(master).base64URL,
                              account_key_password: try seal(encKey(master), accountKey, aad: AAD.accountKeyPassword))
    }

    /// After login: password → accountKey → private keys.
    public static func unlock(masterKey: Data, accountKeyPassword: Envelope, privateKeys: Envelope) throws -> (Data, PrivateKeys) {
        let accountKey = try open(encKey(masterKey), accountKeyPassword, aad: AAD.accountKeyPassword)
        let keys = try decryptJSON(PrivateKeys.self, accountKey, privateKeys, aad: AAD.privateKeys)
        return (accountKey, keys)
    }
}
