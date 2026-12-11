import CryptoKit
import Foundation
import Security

/// A private key from an `ssh_key` item, ready to sign for the SSH agent.
/// Reads unencrypted OpenSSH (Ed25519, RSA, ECDSA P-256/384/521), PKCS#1 RSA, SEC1 ECDSA and PKCS#8 RSA/ECDSA/Ed25519 keys.
public nonisolated struct SSHSigningKey: Sendable, Equatable {
    public enum LoadError: LocalizedError, Equatable {
        case missing, encrypted, unsupported(String), damaged

        public var errorDescription: String? {
            switch self {
            case .missing: "This item has no private key."
            case .encrypted: "Keys protected by a passphrase can't be used by the agent yet."
            case .unsupported(let type): "\(type) keys can't be used by the agent."
            case .damaged: "This private key couldn't be read."
            }
        }
    }

    enum Material: Sendable, Equatable {
        case ed25519(seed: Data)
        /// PKCS#1 RSAPrivateKey DER, as Security wants it.
        case rsa(der: Data)
        case ecdsa(curve: String, scalar: Data)
    }

    /// The key as SSH names it: `string type || …`, the same bytes as in an authorized_keys line.
    public let publicBlob: Data
    public let comment: String
    let material: Material

    public var keyType: String { (try? SSHKeys.typeOf(publicBlob)) ?? "" }
    public var fingerprint: String { SSHKeys.fingerprint(blob: publicBlob) }
    public var publicKeyLine: String {
        "\(keyType) \(publicBlob.base64EncodedString())" + (comment.isEmpty ? "" : " \(comment)")
    }

    public init(privateKey text: String, comment: String = "") throws {
        let trimmed = SSHKeys.normalize(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LoadError.missing }
        if trimmed.contains(SSHKeys.begin) {
            guard let (data, _) = try? SSHKeys.pemBody(trimmed, label: "OPENSSH PRIVATE KEY") else { throw LoadError.damaged }
            (publicBlob, material, self.comment) = try Self.openSSH(data, fallbackComment: comment)
            return
        }
        self.comment = comment
        if trimmed.contains("-----BEGIN ENCRYPTED PRIVATE KEY-----") || trimmed.contains("Proc-Type: 4,ENCRYPTED") {
            throw LoadError.encrypted
        }
        if let (der, _) = try? SSHKeys.pemBody(trimmed, label: "RSA PRIVATE KEY") {
            (publicBlob, material) = try Self.rsa(pkcs1: der)
        } else if let (der, _) = try? SSHKeys.pemBody(trimmed, label: "EC PRIVATE KEY") {
            (publicBlob, material) = try Self.ec(sec1: der, curve: nil)
        } else if let (der, _) = try? SSHKeys.pemBody(trimmed, label: "PRIVATE KEY") {
            (publicBlob, material) = try Self.pkcs8(der)
        } else {
            throw LoadError.damaged
        }
    }

    // MARK: Signing

    /// SSH_AGENT_RSA_SHA2_256 and _512 (draft-miller-ssh-agent §4.5.1).
    public static let rsaSHA256: UInt32 = 2
    public static let rsaSHA512: UInt32 = 4

    /// The signature blob for an SSH_AGENT_SIGN_RESPONSE: `string algorithm || string signature`.
    public func sign(_ data: Data, flags: UInt32 = 0) throws -> Data {
        switch material {
        case .ed25519(let seed):
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            return SSHKeys.string("ssh-ed25519") + SSHKeys.string(try key.signature(for: data))
        case .rsa(let der):
            let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
            var error: Unmanaged<CFError>?
            guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
                throw error!.takeRetainedValue() as Error
            }
            let (name, algorithm): (String, SecKeyAlgorithm) =
                flags & Self.rsaSHA512 != 0 ? ("rsa-sha2-512", .rsaSignatureMessagePKCS1v15SHA512)
                : flags & Self.rsaSHA256 != 0 ? ("rsa-sha2-256", .rsaSignatureMessagePKCS1v15SHA256)
                : ("ssh-rsa", .rsaSignatureMessagePKCS1v15SHA1)
            guard let signature = SecKeyCreateSignature(key, algorithm, data as CFData, &error) as Data? else {
                throw error!.takeRetainedValue() as Error
            }
            return SSHKeys.string(name) + SSHKeys.string(signature)
        case .ecdsa(let curve, let scalar):
            let raw: Data
            switch curve {
            case "nistp256": raw = try P256.Signing.PrivateKey(rawRepresentation: scalar).signature(for: data).rawRepresentation
            case "nistp384": raw = try P384.Signing.PrivateKey(rawRepresentation: scalar).signature(for: data).rawRepresentation
            case "nistp521": raw = try P521.Signing.PrivateKey(rawRepresentation: scalar).signature(for: data).rawRepresentation
            default: throw LoadError.unsupported(curve)
            }
            let half = raw.count / 2
            let rs = SSHKeys.mpint(raw.prefix(half)) + SSHKeys.mpint(raw.suffix(half))
            return SSHKeys.string("ecdsa-sha2-\(curve)") + SSHKeys.string(rs)
        }
    }

    // MARK: Reading keys

    private static func openSSH(_ data: Data, fallbackComment: String) throws -> (Data, Material, String) {
        do {
            var r = SSHKeys.Reader(data)
            guard try r.take(SSHKeys.magic.count) == SSHKeys.magic else { throw LoadError.damaged }
            let cipher = String(decoding: try r.string(), as: UTF8.self)
            _ = try r.string(); _ = try r.string()
            guard try r.uint32() == 1 else { throw LoadError.damaged }
            let blob = try r.string()
            let section = try r.string()
            guard cipher == "none" else { throw LoadError.encrypted }
            var p = SSHKeys.Reader(section)
            guard try p.uint32() == p.uint32() else { throw LoadError.damaged }
            let type = String(decoding: try p.string(), as: UTF8.self)
            let material: Material
            switch type {
            case "ssh-ed25519":
                _ = try p.string()
                let secret = try p.string()
                guard secret.count == 64 else { throw LoadError.damaged }
                material = .ed25519(seed: secret.prefix(32))
            case "ssh-rsa":
                let n = try p.string(), e = try p.string(), d = try p.string()
                let iqmp = try p.string(), pp = try p.string(), q = try p.string()
                material = .rsa(der: rsaDER(n: n, e: e, d: d, p: pp, q: q, iqmp: iqmp))
            case let t where t.hasPrefix("ecdsa-sha2-"):
                let curve = String(decoding: try p.string(), as: UTF8.self)
                _ = try p.string()
                let d = try p.string()
                material = .ecdsa(curve: curve, scalar: try scalar(d, curve: curve))
            default:
                throw LoadError.unsupported(type)
            }
            let comment = String(decoding: (try? p.string()) ?? Data(), as: UTF8.self)
            return (blob, material, comment.isEmpty ? fallbackComment : comment)
        } catch let error as LoadError {
            throw error
        } catch {
            throw LoadError.damaged
        }
    }

    private static func rsa(pkcs1 der: Data) throws -> (Data, Material) {
        guard let ints = SSHKeys.DER.integers(inSequence: der), ints.count >= 9 else { throw LoadError.damaged }
        return (SSHKeys.string("ssh-rsa") + SSHKeys.mpint(ints[2]) + SSHKeys.mpint(ints[1]), .rsa(der: der))
    }

    private static func pkcs8(_ der: Data) throws -> (Data, Material) {
        guard let top = SSHKeys.DER.children(of: der), top.count >= 3, top[1].tag == 0x30,
              let algorithm = SSHKeys.DER.children(of: top[1].whole)?.first, top[2].tag == 0x04
        else { throw LoadError.damaged }
        switch algorithm.content {
        case SSHKeys.rsaOID:
            return try rsa(pkcs1: top[2].content)
        case SSHKeys.ed25519OID:
            guard let inner = SSHKeys.DER.element(top[2].content), inner.content.count == 32,
                  let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: inner.content)
            else { throw LoadError.damaged }
            return (SSHKeys.string("ssh-ed25519") + SSHKeys.string(key.publicKey.rawRepresentation),
                    .ed25519(seed: inner.content))
        case SSHKeys.ecPublicKeyOID:
            guard let curveOID = SSHKeys.DER.children(of: top[1].whole).flatMap({ $0.count > 1 ? $0[1] : nil }),
                  curveOID.tag == 0x06, let curve = SSHKeys.curveOIDs[curveOID.content]
            else { throw LoadError.unsupported("This curve's") }
            return try ec(sec1: top[2].content, curve: curve)
        default:
            throw LoadError.unsupported("This kind of")
        }
    }

    private static func ec(sec1 der: Data, curve: String?) throws -> (Data, Material) {
        do {
            let key = try SSHKeys.ecBlob(sec1: der, curve: curve)
            return (key.blob, .ecdsa(curve: key.curve, scalar: key.scalar))
        } catch SSHKeys.Failure.unsupportedType {
            throw LoadError.unsupported("This curve's")
        } catch {
            throw LoadError.damaged
        }
    }

    /// The private scalar at the curve's full width (an mpint may drop or add a leading zero).
    private static func scalar(_ mpint: Data, curve: String) throws -> Data {
        guard ["nistp256", "nistp384", "nistp521"].contains(curve) else { throw LoadError.unsupported(curve) }
        guard let scalar = SSHKeys.ecdsaScalar(mpint, curve: curve) else { throw LoadError.damaged }
        return scalar
    }

    /// PKCS#1 RSAPrivateKey from OpenSSH's numbers, computing the CRT exponents d mod (p−1) and d mod (q−1).
    static func rsaDER(n: Data, e: Data, d: Data, p: Data, q: Data, iqmp: Data) -> Data {
        let dp = BigBytes.mod(d, BigBytes.minusOne(p))
        let dq = BigBytes.mod(d, BigBytes.minusOne(q))
        let body = [Data([0]), n, e, d, p, q, dp, dq, iqmp].map(DERWriter.integer).reduce(Data(), +)
        return DERWriter.tlv(0x30, body)
    }
}

/// Minimal DER output: INTEGER and SEQUENCE.
nonisolated enum DERWriter {
    static func integer(_ value: Data) -> Data {
        var digits = Data(value.drop(while: { $0 == 0 }))
        if digits.isEmpty { digits = Data([0]) }
        if digits.first! & 0x80 != 0 { digits.insert(0, at: 0) }
        return tlv(0x02, digits)
    }

    static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        let n = content.count
        if n < 0x80 {
            out.append(UInt8(n))
        } else {
            let bytes = withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) }.drop(while: { $0 == 0 })
            out.append(0x80 | UInt8(bytes.count))
            out.append(contentsOf: bytes)
        }
        return out + content
    }
}

/// Unsigned big-endian arithmetic, just enough for RSA's CRT exponents at key load (not timing-sensitive
/// beyond that, and run once per key).
nonisolated enum BigBytes {
    static func minusOne(_ value: Data) -> Data {
        var bytes = [UInt8](value)
        var i = bytes.count - 1
        while i >= 0 {
            if bytes[i] > 0 { bytes[i] -= 1; break }
            bytes[i] = 0xFF
            i -= 1
        }
        return Data(bytes)
    }

    /// a mod m by binary long division over 32-bit limbs.
    static func mod(_ a: Data, _ m: Data) -> Data {
        let modulus = limbs(m)
        var r = [UInt32](repeating: 0, count: modulus.count + 1)
        let mExt = modulus + [0]
        for byte in a {
            for bit in (0..<8).reversed() {
                // r = r << 1 | bit
                var carry = UInt32((byte >> UInt8(bit)) & 1)
                for i in 0..<r.count {
                    let next = r[i] >> 31
                    r[i] = r[i] << 1 | carry
                    carry = next
                }
                if !less(r, mExt) { subtract(&r, mExt) }
            }
        }
        return bytes(r)
    }

    /// Little-endian 32-bit limbs.
    private static func limbs(_ data: Data) -> [UInt32] {
        let b = [UInt8](data)
        var out: [UInt32] = []
        var i = b.count
        while i > 0 {
            var limb: UInt32 = 0
            for j in Swift.max(0, i - 4)..<i { limb = limb << 8 | UInt32(b[j]) }
            out.append(limb)
            i -= 4
        }
        return out.isEmpty ? [0] : out
    }

    private static func bytes(_ limbs: [UInt32]) -> Data {
        var out = Data()
        for limb in limbs.reversed() { out.append(contentsOf: withUnsafeBytes(of: limb.bigEndian) { Data($0) }) }
        return Data(out.drop(while: { $0 == 0 }))
    }

    private static func less(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        for i in (0..<a.count).reversed() where a[i] != b[i] { return a[i] < b[i] }
        return false
    }

    private static func subtract(_ a: inout [UInt32], _ b: [UInt32]) {
        var borrow: UInt64 = 0
        for i in 0..<a.count {
            let lhs = UInt64(a[i]), rhs = UInt64(b[i]) + borrow
            if lhs >= rhs { a[i] = UInt32(lhs - rhs); borrow = 0 } else { a[i] = UInt32(lhs + (1 << 32) - rhs); borrow = 1 }
        }
    }
}
