#if os(macOS)
import CryptoKit
import Foundation
import Security

/// Checks what `ssh` says about the server it's connecting to (session-bind@openssh.com), so a prompt only names
/// a host that has proved it holds the key.
public nonisolated enum SSHHostKey {
    /// Whether `signature` is the host key's, over the session ID.
    public static func verify(hostKey: Data, sessionID: Data, signature: Data) -> Bool {
        do {
            var key = SSHKeys.Reader(hostKey), sig = SSHKeys.Reader(signature)
            let type = String(decoding: try key.string(), as: UTF8.self)
            let algorithm = String(decoding: try sig.string(), as: UTF8.self)
            let raw = try sig.string()
            switch type {
            case "ssh-ed25519":
                guard algorithm == type else { return false }
                return try Curve25519.Signing.PublicKey(rawRepresentation: try key.string()).isValidSignature(raw, for: sessionID)
            case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
                guard algorithm == type else { return false }
                _ = try key.string()
                let point = try key.string()
                var rs = SSHKeys.Reader(raw)
                let r = try rs.string(), s = try rs.string()
                switch type {
                case "ecdsa-sha2-nistp256":
                    guard let joined = join(r, s, 32) else { return false }
                    return try P256.Signing.PublicKey(x963Representation: point)
                        .isValidSignature(.init(rawRepresentation: joined), for: SHA256.hash(data: sessionID))
                case "ecdsa-sha2-nistp384":
                    guard let joined = join(r, s, 48) else { return false }
                    return try P384.Signing.PublicKey(x963Representation: point)
                        .isValidSignature(.init(rawRepresentation: joined), for: SHA384.hash(data: sessionID))
                default:
                    guard let joined = join(r, s, 66) else { return false }
                    return try P521.Signing.PublicKey(x963Representation: point)
                        .isValidSignature(.init(rawRepresentation: joined), for: SHA512.hash(data: sessionID))
                }
            case "ssh-rsa":
                let e = try key.string(), n = try key.string()
                let algorithms: [String: SecKeyAlgorithm] = ["rsa-sha2-256": .rsaSignatureMessagePKCS1v15SHA256,
                                                             "rsa-sha2-512": .rsaSignatureMessagePKCS1v15SHA512]
                guard let chosen = algorithms[algorithm] else { return false }
                let der = derSequence(derInteger(n) + derInteger(e))
                let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
                guard let public_ = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil) else { return false }
                return SecKeyVerifySignature(public_, chosen, sessionID as CFData, raw as CFData, nil)
            default:
                return false
            }
        } catch { return false }
    }

    private static func join(_ r: Data, _ s: Data, _ size: Int) -> Data? {
        func fixed(_ n: Data) -> Data? {
            let trimmed = Data(n.drop { $0 == 0 })
            return trimmed.count <= size ? Data(count: size - trimmed.count) + trimmed : nil
        }
        guard let a = fixed(r), let b = fixed(s) else { return nil }
        return a + b
    }

    private static func length(_ n: Int) -> Data {
        if n < 128 { return Data([UInt8(n)]) }
        var bytes = Data(), rest = n
        while rest > 0 { bytes.insert(UInt8(rest & 0xff), at: 0); rest >>= 8 }
        return Data([0x80 | UInt8(bytes.count)]) + bytes
    }
    private static func derInteger(_ mpint: Data) -> Data {
        var n = Data(mpint.drop { $0 == 0 })
        if n.isEmpty || n[n.startIndex] & 0x80 != 0 { n = Data([0]) + n }
        return Data([0x02]) + length(n.count) + n
    }
    private static func derSequence(_ body: Data) -> Data { Data([0x30]) + length(body.count) + body }

    /// The name your known_hosts gives this key. Hashed names can't be read back, so those show as a fingerprint.
    public static func name(of hostKey: Data, knownHosts text: String) -> String {
        for line in text.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 3, !parts[0].hasPrefix("#"), !parts[0].hasPrefix("@"), !parts[0].hasPrefix("|"),
                  Data(base64Encoded: parts[2]) == hostKey else { continue }
            // The first plain name: patterns and negations aren't names.
            if let host = parts[0].split(separator: ",").map(String.init).first(where: { host in
                host.count <= 100 && host.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_:[]").contains($0) }
            }) { return host }
        }
        return "an unnamed host (\(SSHKeys.fingerprint(blob: hostKey)))"
    }
}
#endif
