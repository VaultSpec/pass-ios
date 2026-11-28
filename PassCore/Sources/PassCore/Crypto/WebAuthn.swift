import CryptoKit
import Foundation

/// Passkeys as VaultSpec Pass makes and uses them (protocol §6, Passkeys; vectors: `passkeys` in test-vectors.json).
///
/// ES256 only. Attestation is always "none" and the signature counter always 0, as for every synced passkey.
public nonisolated enum WebAuthn {
    /// VaultSpec Pass's authenticator id.
    public static let aaguid = Data([0x4a, 0xe8, 0x48, 0xf4, 0xc6, 0x45, 0x46, 0x95, 0xbe, 0xb7, 0x91, 0xd3, 0x58, 0x93, 0xe6, 0x3e])
    public static let aaguidUUID = UUID(uuidString: "4ae848f4-c645-4695-beb7-91d35893e63e")!

    /// User present, user verified, backup eligible, backed up.
    public static let assertionFlags: UInt8 = 0x1D
    /// The same, plus attested credential data.
    public static let registrationFlags: UInt8 = 0x5D
    public static let es256: Int = -7

    public enum Failure: Error { case badKey }

    // MARK: CBOR (the subset WebAuthn needs, CTAP2 canonical)

    public indirect enum CBOR: Sendable {
        case int(Int), bytes(Data), text(String), array([CBOR]), map([(CBOR, CBOR)])

        public var encoded: Data {
            switch self {
            case .int(let n): n >= 0 ? Self.head(0, UInt64(n)) : Self.head(1, UInt64(-1 - n))
            case .bytes(let d): Self.head(2, UInt64(d.count)) + d
            case .text(let s): Self.head(3, UInt64(s.utf8.count)) + Data(s.utf8)
            case .array(let a): a.reduce(Self.head(4, UInt64(a.count))) { $0 + $1.encoded }
            case .map(let pairs):
                // Canonical order: shorter encoded key first, then bytewise
                pairs.map { ($0.0.encoded, $0.1.encoded) }
                    .sorted { $0.0.count != $1.0.count ? $0.0.count < $1.0.count : $0.0.lexicographicallyPrecedes($1.0) }
                    .reduce(Self.head(5, UInt64(pairs.count))) { $0 + $1.0 + $1.1 }
            }
        }

        private static func head(_ major: UInt8, _ n: UInt64) -> Data {
            let m = major << 5
            switch n {
            case ..<24: return Data([m | UInt8(n)])
            case ..<0x100: return Data([m | 24, UInt8(n)])
            case ..<0x10000: return Data([m | 25]) + withUnsafeBytes(of: UInt16(n).bigEndian) { Data($0) }
            case ..<0x1_0000_0000: return Data([m | 26]) + withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) }
            default: return Data([m | 27]) + withUnsafeBytes(of: n.bigEndian) { Data($0) }
            }
        }
    }

    // MARK: Keys

    /// A new passkey key, as PKCS#8 DER (what the login stores).
    public static func newPrivateKey() -> Data { P256.Signing.PrivateKey().derRepresentation }

    public static func newCredentialID() -> Data { Data.random(16) }

    public static func privateKey(_ pkcs8: Data) throws -> P256.Signing.PrivateKey {
        do { return try P256.Signing.PrivateKey(derRepresentation: pkcs8) } catch { throw Failure.badKey }
    }

    /// COSE_Key: {1: 2 (EC2), 3: -7 (ES256), -1: 1 (P-256), -2: x, -3: y}.
    public static func cosePublicKey(_ key: P256.Signing.PublicKey) -> Data {
        let raw = key.rawRepresentation
        return CBOR.map([
            (.int(1), .int(2)), (.int(3), .int(es256)), (.int(-1), .int(1)),
            (.int(-2), .bytes(raw.prefix(32))), (.int(-3), .bytes(raw.suffix(32))),
        ]).encoded
    }

    // MARK: Registration and assertion

    public static func rpIDHash(_ rpID: String) -> Data { Data(SHA256.hash(data: Data(rpID.utf8))) }

    public static func registrationAuthData(rpID: String, credentialID: Data, publicKey: P256.Signing.PublicKey) -> Data {
        var data = rpIDHash(rpID)
        data.append(registrationFlags)
        data.append(contentsOf: [0, 0, 0, 0])
        data.append(aaguid)
        data.append(contentsOf: [UInt8(credentialID.count >> 8), UInt8(credentialID.count & 0xFF)])
        data.append(credentialID)
        data.append(cosePublicKey(publicKey))
        return data
    }

    public static func attestationObject(authData: Data) -> Data {
        CBOR.map([(.text("fmt"), .text("none")), (.text("attStmt"), .map([])), (.text("authData"), .bytes(authData))]).encoded
    }

    public static func assertionAuthData(rpID: String) -> Data {
        rpIDHash(rpID) + Data([assertionFlags, 0, 0, 0, 0])
    }

    /// DER ECDSA signature over authData ‖ clientDataHash.
    public static func sign(_ key: P256.Signing.PrivateKey, authData: Data, clientDataHash: Data) throws -> Data {
        try key.signature(for: authData + clientDataHash).derRepresentation
    }

    public static func verify(_ key: P256.Signing.PublicKey, authData: Data, clientDataHash: Data, signature: Data) -> Bool {
        guard let sig = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return key.isValidSignature(sig, for: authData + clientDataHash)
    }
}
