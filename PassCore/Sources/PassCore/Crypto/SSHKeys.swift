import CryptoKit
import Foundation
import Security

/// SSH keys for `ssh_key` items (protocol §6; reference: BE/shared/vaultspec_shared/ssh.py).
/// Writes OpenSSH files exactly as `ssh-keygen` does, and reads OpenSSH, PKCS#1 and PKCS#8 keys.
/// VaultSpecPassTests checks it against FE/spec/ssh-vectors.json.
public nonisolated enum SSHKeys {
    public enum Algorithm: String, CaseIterable, Identifiable, Sendable {
        case ed25519 = "Ed25519"
        case ecdsaP256 = "ECDSA P-256"
        case ecdsaP384 = "ECDSA P-384"
        case ecdsaP521 = "ECDSA P-521"
        case rsa2048 = "RSA 2048"
        case rsa3072 = "RSA 3072"
        case rsa4096 = "RSA 4096"
        public var id: String { rawValue }

        /// The kinds a key picker offers first; each has one or more sizes.
        public enum Family: String, CaseIterable, Identifiable, Sendable {
            case ed25519 = "Ed25519", ecdsa = "ECDSA", rsa = "RSA"
            public var id: String { rawValue }
            public var sizes: [Algorithm] { Algorithm.allCases.filter { $0.family == self } }
            /// The size picked when switching to this kind.
            public var preferred: Algorithm {
                switch self {
                case .ed25519: .ed25519
                case .ecdsa: .ecdsaP256
                case .rsa: .rsa4096
                }
            }
        }

        public var family: Family {
            switch self {
            case .ed25519: .ed25519
            case .ecdsaP256, .ecdsaP384, .ecdsaP521: .ecdsa
            case .rsa2048, .rsa3072, .rsa4096: .rsa
            }
        }

        /// "P-384", "3072": the size within its family.
        public var size: String { String(rawValue.split(separator: " ").last ?? "") }

        /// The SSH key type name it makes.
        public var keyType: String {
            switch self {
            case .ed25519: "ssh-ed25519"
            case .ecdsaP256: "ecdsa-sha2-nistp256"
            case .ecdsaP384: "ecdsa-sha2-nistp384"
            case .ecdsaP521: "ecdsa-sha2-nistp521"
            case .rsa2048, .rsa3072, .rsa4096: "ssh-rsa"
            }
        }
    }

    /// A key pair ready to store: OpenSSH private key text and its authorized_keys line.
    public struct KeyPair: Equatable, Sendable {
        public let privateKey: String
        public let publicKey: String
        public let fingerprint: String
        public let keyType: String
    }

    /// What a pasted private key is. `publicKey` is nil when the file doesn't say (encrypted PEM).
    public struct Parsed: Equatable, Sendable {
        public let keyType: String?
        public let bits: Int?
        public let encrypted: Bool
        public let publicKey: String?
    }

    public enum Failure: LocalizedError, Equatable {
        case notAKey, damaged, multipleKeys, unsupportedType, putty, generation

        public var errorDescription: String? {
            switch self {
            case .notAKey: "That isn't a private key. Paste the whole file, including the BEGIN and END lines."
            case .damaged: "This key is damaged or incomplete."
            case .multipleKeys: "Files with more than one key aren't supported."
            case .unsupportedType: "Only RSA, ECDSA (P-256, P-384, P-521) and Ed25519 keys can be read from this format."
            case .putty: "PuTTY keys can't be read. Convert it first: puttygen key.ppk -O private-openssh -o key"
            case .generation: "Couldn't generate the key."
            }
        }
    }

    static let magic = Data("openssh-key-v1\u{0}".utf8)
    static let begin = "-----BEGIN OPENSSH PRIVATE KEY-----"
    private static let end = "-----END OPENSSH PRIVATE KEY-----"
    static let rsaOID = Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01])
    static let ed25519OID = Data([0x2B, 0x65, 0x70])
    /// id-ecPublicKey (1.2.840.10045.2.1) and the named curves OpenSSH supports.
    static let ecPublicKeyOID = Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01])
    static let curveOIDs: [Data: String] = [
        Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]): "nistp256",
        Data([0x2B, 0x81, 0x04, 0x00, 0x22]): "nistp384",
        Data([0x2B, 0x81, 0x04, 0x00, 0x23]): "nistp521",
    ]

    // MARK: Generating

    /// A new random key. RSA takes a second or two, so call this off the main actor.
    public static func generate(_ algorithm: Algorithm, comment: String) throws -> KeyPair {
        let checkint = UInt32.random(in: .min ... .max)
        switch algorithm {
        case .ed25519:
            return ed25519(seed: Curve25519.Signing.PrivateKey().rawRepresentation, comment: comment, checkint: checkint)
        case .ecdsaP256:
            return try ecdsa(curve: "nistp256", scalar: P256.Signing.PrivateKey().rawRepresentation, comment: comment, checkint: checkint)
        case .ecdsaP384:
            return try ecdsa(curve: "nistp384", scalar: P384.Signing.PrivateKey().rawRepresentation, comment: comment, checkint: checkint)
        case .ecdsaP521:
            return try ecdsa(curve: "nistp521", scalar: P521.Signing.PrivateKey().rawRepresentation, comment: comment, checkint: checkint)
        case .rsa2048, .rsa3072, .rsa4096:
            let size = algorithm == .rsa2048 ? 2048 : algorithm == .rsa3072 ? 3072 : 4096
            let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: size]
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
                  let der = SecKeyCopyExternalRepresentation(key, nil) as Data?,
                  let ints = DER.integers(inSequence: der), ints.count >= 9
            else { throw Failure.generation }
            // PKCS#1: version, n, e, d, p, q, dp, dq, qinv (= q⁻¹ mod p, OpenSSH's iqmp)
            return rsa(n: ints[1], e: ints[2], d: ints[3], p: ints[4], q: ints[5], iqmp: ints[8], comment: comment, checkint: checkint)
        }
    }

    public static func ed25519(seed: Data, comment: String, checkint: UInt32) -> KeyPair {
        // A 32-byte seed always makes a key
        let publicKey = (try! Curve25519.Signing.PrivateKey(rawRepresentation: seed)).publicKey.rawRepresentation
        let blob = string("ssh-ed25519") + string(publicKey)
        return pair(blob: blob, fields: blob + string(seed + publicKey), comment: comment, checkint: checkint)
    }

    /// A P-256 key from its 32-byte private scalar, as ssh-keygen -t ecdsa writes it.
    public static func ecdsaP256(scalar: Data, comment: String, checkint: UInt32) throws -> KeyPair {
        try ecdsa(curve: "nistp256", scalar: scalar, comment: comment, checkint: checkint)
    }

    /// An ECDSA key ("nistp256", "nistp384" or "nistp521") from its private scalar, as ssh-keygen -t ecdsa -b … writes it.
    public static func ecdsa(curve: String, scalar: Data, comment: String, checkint: UInt32) throws -> KeyPair {
        guard let point = ecdsaPoint(curve: curve, scalar: scalar) else { throw Failure.generation }
        let blob = string("ecdsa-sha2-\(curve)") + string(curve) + string(point)
        return pair(blob: blob, fields: blob + mpint(scalar), comment: comment, checkint: checkint)
    }

    /// The uncompressed public point for a private scalar, or nil if the scalar isn't a key on that curve.
    static func ecdsaPoint(curve: String, scalar: Data) -> Data? {
        switch curve {
        case "nistp256": (try? P256.Signing.PrivateKey(rawRepresentation: scalar))?.publicKey.x963Representation
        case "nistp384": (try? P384.Signing.PrivateKey(rawRepresentation: scalar))?.publicKey.x963Representation
        case "nistp521": (try? P521.Signing.PrivateKey(rawRepresentation: scalar))?.publicKey.x963Representation
        default: nil
        }
    }

    /// The private scalar at the curve's full width (an mpint or DER integer may drop or add leading zeros).
    static func ecdsaScalar(_ number: Data, curve: String) -> Data? {
        let width = switch curve {
        case "nistp256": 32
        case "nistp384": 48
        case "nistp521": 66
        default: 0
        }
        let digits = Data(number.drop(while: { $0 == 0 }))
        guard width > 0, digits.count <= width else { return nil }
        return Data(repeating: 0, count: width - digits.count) + digits
    }

    /// RSA numbers as unsigned big-endian bytes; `iqmp` is q⁻¹ mod p.
    public static func rsa(n: Data, e: Data, d: Data, p: Data, q: Data, iqmp: Data, comment: String, checkint: UInt32) -> KeyPair {
        let blob = string("ssh-rsa") + mpint(e) + mpint(n)
        let fields = string("ssh-rsa") + [n, e, d, iqmp, p, q].map(mpint).reduce(Data(), +)
        return pair(blob: blob, fields: fields, comment: comment, checkint: checkint)
    }

    private static func pair(blob: Data, fields: Data, comment: String, checkint: UInt32) -> KeyPair {
        var section = uint32(checkint) + uint32(checkint) + fields + string(Data(comment.utf8))
        let pad = (8 - section.count % 8) % 8
        if pad > 0 { section += Data((1...pad).map(UInt8.init)) }
        let body = magic + string("none") + string("none") + string(Data()) + uint32(1) + string(blob) + string(section)
        let encoded = body.base64EncodedString()
        let lines = stride(from: 0, to: encoded.count, by: 70).map { offset -> String in
            let start = encoded.index(encoded.startIndex, offsetBy: offset)
            return String(encoded[start..<(encoded.index(start, offsetBy: 70, limitedBy: encoded.endIndex) ?? encoded.endIndex)])
        }
        let text = ([begin] + lines + [end]).joined(separator: "\n") + "\n"
        return KeyPair(privateKey: text, publicKey: publicLine(blob, comment: comment), fingerprint: fingerprint(blob: blob),
                       keyType: (try? typeOf(blob)) ?? "")
    }

    // MARK: Reading

    /// Restores the line breaks of a key pasted on one line (single-line fields turn them into spaces), so it reads
    /// and exports like the original file: base64 wrapped at 70 characters for OpenSSH and 64 for PEM. Text that
    /// already has line breaks, or isn't a key, is returned unchanged.
    public static func normalize(_ text: String) -> String {
        let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = stripped.components(separatedBy: "-----")
        guard !stripped.contains(where: \.isNewline), stripped.hasPrefix("-----BEGIN "), parts.count == 5 else { return text }
        var tokens = parts[2].split(whereSeparator: \.isWhitespace).map(String.init)
        var headers: [String] = []
        while tokens.count >= 2, tokens[0].hasSuffix(":") {
            headers.append("\(tokens[0]) \(tokens[1])")
            tokens.removeFirst(2)
        }
        let data = tokens.joined()
        let width = parts[1] == "BEGIN OPENSSH PRIVATE KEY" ? 70 : 64
        let chunks = stride(from: 0, to: data.count, by: width).map { offset -> String in
            let start = data.index(data.startIndex, offsetBy: offset)
            return String(data[start..<(data.index(start, offsetBy: width, limitedBy: data.endIndex) ?? data.endIndex)])
        }
        let lines = ["-----\(parts[1])-----"] + headers + (headers.isEmpty ? [] : [""]) + chunks + ["-----\(parts[3])-----"]
        return lines.joined(separator: "\n") + "\n"
    }

    /// Reads a pasted private key; throws `Failure` for anything that isn't a whole, readable key.
    public static func parse(_ text: String) throws -> Parsed {
        let trimmed = normalize(text).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("PuTTY-User-Key-File") { throw Failure.putty }
        if trimmed.contains(begin) { return try parseOpenSSH(try pemBody(trimmed, label: "OPENSSH PRIVATE KEY").data) }
        for label in ["RSA PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY", "ENCRYPTED PRIVATE KEY"]
        where trimmed.contains("-----BEGIN \(label)-----") {
            let (der, headers) = try pemBody(trimmed, label: label)
            if label == "ENCRYPTED PRIVATE KEY" || headers.contains(where: { $0.hasPrefix("Proc-Type:") && $0.contains("ENCRYPTED") }) {
                return Parsed(keyType: label == "RSA PRIVATE KEY" ? "ssh-rsa" : nil, bits: nil, encrypted: true, publicKey: nil)
            }
            let blob = switch label {
            case "RSA PRIVATE KEY": try rsaBlob(pkcs1: der)
            case "EC PRIVATE KEY": try ecBlob(sec1: der, curve: nil).blob
            default: try pkcs8Blob(der)
            }
            return Parsed(keyType: try typeOf(blob), bits: bits(blob), encrypted: false, publicKey: publicLine(blob))
        }
        throw Failure.notAKey
    }

    /// Whether `publicKey` belongs to `parsed`; nil when the private key doesn't name its public key.
    public static func matches(_ parsed: Parsed, publicKey: String) -> Bool? {
        guard let own = parsed.publicKey, let a = publicBlob(own) else { return nil }
        guard let b = publicBlob(publicKey) else { return false }
        return a == b
    }

    /// "SHA256:…" as `ssh-keygen -l` prints it, for an authorized_keys line.
    public static func fingerprint(_ publicKey: String) -> String? { publicBlob(publicKey).map(fingerprint(blob:)) }

    /// The SSH type name of an authorized_keys line ("ssh-ed25519"), or nil.
    public static func keyType(_ publicKey: String) -> String? { publicBlob(publicKey).flatMap { try? typeOf($0) } }

    /// "Ed25519", "RSA 4096", "ECDSA P-256": for display.
    public static func describe(keyType: String?, bits: Int?) -> String? {
        guard let keyType else { return nil }
        if keyType == "ssh-ed25519" { return "Ed25519" }
        if keyType == "ssh-rsa" { return bits.map { "RSA \($0)" } ?? "RSA" }
        if keyType.hasPrefix("ecdsa-sha2-nistp") { return "ECDSA P-" + keyType.dropFirst("ecdsa-sha2-nistp".count) }
        if keyType.hasPrefix("sk-") { return "Security Key" }
        return keyType
    }

    /// The type and size of an authorized_keys line, for display.
    public static func describe(_ publicKey: String) -> String? {
        guard let blob = publicBlob(publicKey) else { return nil }
        return describe(keyType: try? typeOf(blob), bits: bits(blob))
    }

    /// The usual file name for a private key of this type: id_ed25519, id_rsa, id_ecdsa.
    public static func fileName(_ publicKey: String) -> String {
        switch keyType(publicKey) {
        case "ssh-rsa": "id_rsa"
        case let type? where type.hasPrefix("ecdsa"): "id_ecdsa"
        default: "id_ed25519"
        }
    }

    private static func parseOpenSSH(_ data: Data) throws -> Parsed {
        do {
            var r = Reader(data)
            guard try r.take(magic.count) == magic else { throw Failure.damaged }
            let cipher = String(decoding: try r.string(), as: UTF8.self)
            _ = try r.string(); _ = try r.string()
            guard try r.uint32() == 1 else { throw Failure.multipleKeys }
            let blob = try r.string()
            let type = try typeOf(blob)
            let section = try r.string()
            if cipher != "none" { return Parsed(keyType: type, bits: bits(blob), encrypted: true, publicKey: publicLine(blob)) }
            var p = Reader(section)
            guard try p.uint32() == p.uint32(), String(decoding: try p.string(), as: UTF8.self) == type else { throw Failure.damaged }
            if type == "ssh-ed25519" {
                let publicKey = try p.string(), secret = try p.string()
                guard secret.count == 64, secret.suffix(32) == publicKey, string("ssh-ed25519") + string(publicKey) == blob,
                      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: secret.prefix(32)),
                      key.publicKey.rawRepresentation == publicKey
                else { throw Failure.damaged }
            } else if type == "ssh-rsa" {
                let n = try p.string(), e = try p.string()
                for _ in 0..<4 { _ = try p.string() }
                guard string("ssh-rsa") + mpint(e) + mpint(n) == blob else { throw Failure.damaged }
            } else if type.hasPrefix("ecdsa-sha2-") {
                let curve = try p.string(), point = try p.string()
                _ = try p.string()
                guard string(type) + string(curve) + string(point) == blob else { throw Failure.damaged }
            } else {
                return Parsed(keyType: type, bits: bits(blob), encrypted: false, publicKey: publicLine(blob))
            }
            let comment = String(decoding: try p.string(), as: UTF8.self)
            return Parsed(keyType: type, bits: bits(blob), encrypted: false, publicKey: publicLine(blob, comment: comment))
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.damaged
        }
    }

    private static func rsaBlob(pkcs1 der: Data) throws -> Data {
        guard let ints = DER.integers(inSequence: der), ints.count >= 9 else { throw Failure.damaged }
        return string("ssh-rsa") + mpint(ints[2]) + mpint(ints[1])
    }

    /// PKCS#8: SEQUENCE { version, SEQUENCE { algorithm OID, … }, OCTET STRING key }
    private static func pkcs8Blob(_ der: Data) throws -> Data {
        guard let top = DER.children(of: der), top.count >= 3, top[1].tag == 0x30,
              let algorithm = DER.children(of: top[1].whole).flatMap({ $0.first }), algorithm.tag == 0x06, top[2].tag == 0x04
        else { throw Failure.damaged }
        switch algorithm.content {
        case rsaOID:
            return try rsaBlob(pkcs1: top[2].content)
        case ed25519OID:
            guard let inner = DER.element(top[2].content), inner.tag == 0x04, inner.content.count == 32,
                  let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: inner.content)
            else { throw Failure.damaged }
            return string("ssh-ed25519") + string(key.publicKey.rawRepresentation)
        case ecPublicKeyOID:
            // A named curve; keys that spell out the curve's parameters instead aren't supported
            guard let curveOID = DER.children(of: top[1].whole).flatMap({ $0.count > 1 ? $0[1] : nil }), curveOID.tag == 0x06,
                  let curve = curveOIDs[curveOID.content]
            else { throw Failure.unsupportedType }
            return try ecBlob(sec1: top[2].content, curve: curve).blob
        default:
            throw Failure.unsupportedType
        }
    }

    /// SEC1 ECPrivateKey: SEQUENCE { version 1, OCTET STRING scalar, [0] curve OID, [1] public point }.
    /// `curve` comes from PKCS#8 when the key itself leaves it out.
    static func ecBlob(sec1 der: Data, curve known: String?) throws -> (blob: Data, curve: String, scalar: Data) {
        guard let items = DER.children(of: der), items.count >= 2, items[1].tag == 0x04 else { throw Failure.damaged }
        var curve = known
        if let parameters = items.first(where: { $0.tag == 0xA0 }) {
            guard let oid = DER.element(parameters.content), oid.tag == 0x06, let named = curveOIDs[oid.content]
            else { throw Failure.unsupportedType }
            curve = named
        }
        guard let curve else { throw Failure.damaged }
        guard let scalar = ecdsaScalar(items[1].content, curve: curve), let point = ecdsaPoint(curve: curve, scalar: scalar)
        else { throw Failure.damaged }
        return (string("ecdsa-sha2-\(curve)") + string(curve) + string(point), curve, scalar)
    }

    static func pemBody(_ text: String, label: String) throws -> (data: Data, headers: [String]) {
        guard let start = text.range(of: "-----BEGIN \(label)-----"),
              let stop = text.range(of: "-----END \(label)-----", range: start.upperBound..<text.endIndex)
        else { throw Failure.damaged }
        let lines = text[start.upperBound..<stop.lowerBound].split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let body = lines.filter { !$0.isEmpty && !$0.contains(":") }.joined().filter { !$0.isWhitespace }
        guard let data = Data(base64Encoded: body), !data.isEmpty else { throw Failure.damaged }
        return (data, lines.filter { $0.contains(":") })
    }

    // MARK: Public keys

    public static func publicBlob(_ line: String) -> Data? {
        let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])),
              (try? typeOf(blob)) == String(parts[0])
        else { return nil }
        return blob
    }

    static func publicLine(_ blob: Data, comment: String = "") -> String {
        let line = "\((try? typeOf(blob)) ?? "") \(blob.base64EncodedString())"
        return comment.isEmpty ? line : "\(line) \(comment)"
    }

    public static func fingerprint(blob: Data) -> String {
        "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    static func typeOf(_ blob: Data) throws -> String {
        var r = Reader(blob)
        return String(decoding: try r.string(), as: UTF8.self)
    }

    static func bits(_ blob: Data) -> Int? {
        var r = Reader(blob)
        guard let type = try? r.string() else { return nil }
        switch String(decoding: type, as: UTF8.self) {
        case "ssh-ed25519": return 256
        case "ssh-rsa":
            guard (try? r.string()) != nil, let n = try? r.string() else { return nil }
            let digits = n.drop(while: { $0 == 0 })
            guard let first = digits.first else { return 0 }
            return (digits.count - 1) * 8 + (8 - first.leadingZeroBitCount)
        case let t where t.hasSuffix("nistp256"): return 256
        case let t where t.hasSuffix("nistp384"): return 384
        case let t where t.hasSuffix("nistp521"): return 521
        default: return nil
        }
    }

    // MARK: Wire encoding (RFC 4251)

    static func uint32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    static func string(_ data: Data) -> Data { uint32(UInt32(data.count)) + data }
    static func string(_ text: String) -> Data { string(Data(text.utf8)) }

    /// An unsigned big-endian number as an SSH mpint: no leading zeros, plus one if the top bit is set.
    static func mpint(_ value: Data) -> Data {
        let digits = Data(value.drop(while: { $0 == 0 }))
        guard let first = digits.first else { return string(Data()) }
        return string(first & 0x80 != 0 ? Data([0]) + digits : digits)
    }

    struct Reader {
        private let data: Data
        private var pos: Int

        init(_ data: Data) { self.data = Data(data); pos = 0 }

        mutating func take(_ n: Int) throws -> Data {
            guard n >= 0, pos + n <= data.count else { throw Failure.damaged }
            defer { pos += n }
            return data.subdata(in: pos..<(pos + n))
        }
        mutating func uint32() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
        mutating func string() throws -> Data { try take(Int(try uint32())) }
    }

    /// Just enough DER to read PKCS#1 and PKCS#8 private keys.
    enum DER {
        struct Element {
            let tag: UInt8
            let content: Data
            let whole: Data
        }

        static func element(_ data: Data) -> Element? { elements(data)?.first }

        static func children(of data: Data) -> [Element]? {
            guard let outer = element(data), outer.tag == 0x30 else { return nil }
            return elements(outer.content)
        }

        /// The INTEGERs of a SEQUENCE, as unsigned big-endian bytes.
        static func integers(inSequence data: Data) -> [Data]? {
            guard let items = children(of: data) else { return nil }
            let ints = items.filter { $0.tag == 0x02 }.map { Data($0.content.drop(while: { $0 == 0 })) }
            return ints.count == items.count ? ints : nil
        }

        private static func elements(_ data: Data) -> [Element]? {
            let bytes = [UInt8](data)
            var out: [Element] = []
            var i = 0
            while i < bytes.count {
                guard i + 2 <= bytes.count else { return nil }
                let tag = bytes[i]
                var length = Int(bytes[i + 1])
                var header = 2
                if length & 0x80 != 0 {
                    let count = length & 0x7F
                    guard count > 0, count <= 4, i + 2 + count <= bytes.count else { return nil }
                    length = bytes[(i + 2)..<(i + 2 + count)].reduce(0) { $0 << 8 | Int($1) }
                    header += count
                }
                guard i + header + length <= bytes.count else { return nil }
                out.append(Element(tag: tag, content: Data(bytes[(i + header)..<(i + header + length)]),
                                   whole: Data(bytes[i..<(i + header + length)])))
                i += header + length
            }
            return out
        }
    }
}
