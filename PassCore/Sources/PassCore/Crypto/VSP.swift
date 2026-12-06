import CryptoKit
import Foundation

/// VaultSpec Pass protocol v1, as specified in FE/spec/protocol.md.
///
/// Mirrors the reference implementation (BE/shared/vaultspec_shared/protocol.py) step by step;
/// VaultSpecPassTests checks every value in FE/spec/test-vectors.json and the official X-Wing vectors.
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

    /// Unicode NFC, then UTF-8, so a password gives the same bytes on every platform.
    public static func normalize(_ password: String) -> Data {
        Data(password.precomposedStringWithCanonicalMapping.utf8)
    }

    /// Argon2id. Slow and memory-hard on purpose: call off the main thread.
    public static func masterKey(password: String, salt: Data, params: KdfParams) throws -> Data {
        guard params.alg == "argon2id" else { throw Failure.unsupported }
        return try Argon2.id(password: normalize(password), salt: salt, iterations: params.t,
                             memoryKiB: params.m, parallelism: params.p)
    }

    /// HKDF-SHA256 with an empty salt (RFC 5869 then uses 32 zero bytes).
    public static func hkdf(_ ikm: Data, info: String, length: Int = 32) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), info: Data(info.utf8),
                               outputByteCount: length).withUnsafeBytes { Data($0) }
    }

    public static func authKey(_ masterKey: Data) -> Data { hkdf(masterKey, info: "vsp:v1:auth") }
    public static func encKey(_ masterKey: Data) -> Data { hkdf(masterKey, info: "vsp:v1:enc") }
    public static func recoveryAuthKey(_ recoveryKey: Data) -> Data { hkdf(recoveryKey, info: "vsp:v1:recovery-auth") }

    // MARK: Envelopes (AES-256-GCM)

    public struct Envelope: Codable, Equatable, Sendable {
        public var v: Int
        public var n: String
        public var c: String
    }

    public static func seal(_ key: Data, _ plaintext: Data, aad: String, nonce: Data? = nil) throws -> Envelope {
        let nonce = try AES.GCM.Nonce(data: nonce ?? Data.random(12))
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: nonce, authenticating: Data(aad.utf8))
        return Envelope(v: version, n: Data(nonce).base64URL, c: (box.ciphertext + box.tag).base64URL)
    }

    public static func open(_ key: Data, _ envelope: Envelope, aad: String) throws -> Data {
        guard envelope.v == version else { throw Failure.unsupported }
        guard let nonceData = Data(base64URL: envelope.n), let combined = Data(base64URL: envelope.c),
              combined.count >= 16, let nonce = try? AES.GCM.Nonce(data: nonceData),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: combined.dropLast(16), tag: combined.suffix(16)),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data(aad.utf8))
        else { throw Failure.decryption }
        return plain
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
        let nonce = try AES.GCM.Nonce(data: nonce ?? Data.random(12))
        let box = try AES.GCM.seal(data, using: SymmetricKey(data: fileKey), nonce: nonce, authenticating: Data(AAD.attachment(id).utf8))
        return Data([1]) + Data(nonce) + box.ciphertext + box.tag
    }

    public static func decryptAttachment(_ fileKey: Data, _ blob: Data, id: String) throws -> Data {
        let bytes = Data(blob)
        guard bytes.count >= attachmentOverhead, bytes.first == 1 else { throw Failure.unsupported }
        guard let nonce = try? AES.GCM.Nonce(data: bytes.subdata(in: 1..<13)),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: bytes.subdata(in: 13..<(bytes.count - 16)),
                                               tag: bytes.suffix(16)),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: fileKey), authenticating: Data(AAD.attachment(id).utf8))
        else { throw Failure.decryption }
        return plain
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

        public func xwingKey() throws -> XWingMLKEM768X25519.PrivateKey {
            try XWingMLKEM768X25519.PrivateKey(seedRepresentation: xwing, publicKey: nil)
        }

        public func publicKeys() throws -> PublicKeys {
            PublicKeys(
                xwing: try xwingKey().publicKey.rawRepresentation,
                ed25519: try Curve25519.Signing.PrivateKey(rawRepresentation: ed25519).publicKey.rawRepresentation,
                mldsa65: try MLDSA65.PrivateKey(seedRepresentation: mldsa65, publicKey: nil).publicKey.rawRepresentation
            )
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

        /// Fixed-length concatenation used inside signed messages.
        public var encoded: Data { xwing + ed25519 + mldsa65 }

        /// First 16 bytes of SHA-256, as 32 hex characters in groups of 4.
        public var fingerprint: String {
            let hex = Data(SHA256.hash(data: encoded)).prefix(16).hex
            return stride(from: 0, to: 32, by: 4).map { i in
                String(hex[hex.index(hex.startIndex, offsetBy: i)..<hex.index(hex.startIndex, offsetBy: i + 4)])
            }.joined(separator: " ")
        }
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
    }

    /// Hybrid signature: Ed25519 and ML-DSA-65 (empty context) over the same message.
    public static func sign(_ keys: PrivateKeys, _ message: Data) throws -> Signature {
        let ed = try Curve25519.Signing.PrivateKey(rawRepresentation: keys.ed25519).signature(for: message)
        let ml = try MLDSA65.PrivateKey(seedRepresentation: keys.mldsa65, publicKey: nil).signature(for: message)
        return Signature(v: version, ed25519: ed.base64URL, mldsa65: ml.base64URL)
    }

    /// True only when BOTH signatures are valid.
    public static func verify(_ keys: PublicKeys, _ message: Data, _ signature: Signature) -> Bool {
        guard signature.v == version, let ed = Data(base64URL: signature.ed25519),
              let ml = Data(base64URL: signature.mldsa65),
              let edKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keys.ed25519),
              let mlKey = try? MLDSA65.PublicKey(rawRepresentation: keys.mldsa65)
        else { return false }
        return edKey.isValidSignature(ed, for: message) && mlKey.isValidSignature(ml, for: message)
    }

    // MARK: Vault keys

    public struct WrappedKey: Codable, Equatable, Sendable {
        public var v: Int
        public var kem: String
        public var n: String
        public var c: String
    }

    /// X-Wing to the recipient, then AES-GCM under HKDF(shared secret), bound to vault and user.
    public static func wrapVaultKey(_ vaultKey: Data, for recipient: PublicKeys, vault: String, user: String) throws -> WrappedKey {
        let result = try XWingMLKEM768X25519.PublicKey(rawRepresentation: recipient.xwing).encapsulate()
        let kek = hkdf(result.sharedSecret.withUnsafeBytes { Data($0) }, info: "vsp:v1:vault-key")
        let sealed = try seal(kek, vaultKey, aad: AAD.vaultKey(vault: vault, user: user))
        return WrappedKey(v: version, kem: result.encapsulated.base64URL, n: sealed.n, c: sealed.c)
    }

    public static func unwrapVaultKey(_ wrapped: WrappedKey, with keys: PrivateKeys, vault: String, user: String) throws -> Data {
        guard let kem = Data(base64URL: wrapped.kem) else { throw Failure.decryption }
        let secret: SymmetricKey
        do { secret = try keys.xwingKey().decapsulate(kem) } catch { throw Failure.decryption }
        let kek = hkdf(secret.withUnsafeBytes { Data($0) }, info: "vsp:v1:vault-key")
        return try open(kek, Envelope(v: wrapped.v, n: wrapped.n, c: wrapped.c), aad: AAD.vaultKey(vault: vault, user: user))
    }

    // MARK: Recovery key

    private static let base32 = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    /// 32 bytes → 52 base32 characters in groups of 4, e.g. "ABCD-EFGH-…".
    public static func recoveryKeyText(_ key: Data) -> String {
        precondition(key.count == 32)
        var bits = [UInt8]()
        for byte in key { for i in (0..<8).reversed() { bits.append((byte >> i) & 1) } }
        bits += [0, 0, 0, 0]
        let chars = stride(from: 0, to: 260, by: 5).map { i in
            base32[Int(bits[i..<i + 5].reduce(0) { $0 << 1 | $1 })]
        }
        return stride(from: 0, to: 52, by: 4).map { String(chars[$0..<$0 + 4]) }.joined(separator: "-")
    }

    /// Accepts any case, spaces or dashes; rejects anything that isn't exactly 52 base32 characters.
    public static func recoveryKey(fromText text: String) throws -> Data {
        let chars = text.uppercased().filter { $0 != " " && $0 != "-" && $0 != "\n" }
        guard chars.count == 52 else { throw Failure.invalidRecoveryKey }
        var bits = [UInt8]()
        for c in chars {
            guard let value = base32.firstIndex(of: c) else { throw Failure.invalidRecoveryKey }
            for i in (0..<5).reversed() { bits.append(UInt8((value >> i) & 1)) }
        }
        guard bits.suffix(4).allSatisfy({ $0 == 0 }) else { throw Failure.invalidRecoveryKey }
        var bytes = [UInt8]()
        for i in stride(from: 0, to: 256, by: 8) { bytes.append(bits[i..<i + 8].reduce(0) { $0 << 1 | $1 }) }
        return Data(bytes)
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
