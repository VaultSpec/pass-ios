import CArgon2
import Foundation

/// Argon2id from the vendored reference implementation (the CArgon2 target).
public nonisolated enum Argon2 {
    public enum Failure: Error { case code(Int32) }

    /// Slow and memory-hard on purpose: call off the main thread.
    public static func id(password: Data, salt: Data, iterations: Int, memoryKiB: Int, parallelism: Int,
                   length: Int = 32) throws -> Data {
        var output = Data(count: length)
        let status = output.withUnsafeMutableBytes { out in
            password.withUnsafeBytes { pwd in
                salt.withUnsafeBytes { saltBytes in
                    argon2id_hash_raw(
                        UInt32(iterations), UInt32(memoryKiB), UInt32(parallelism),
                        pwd.baseAddress, pwd.count, saltBytes.baseAddress, saltBytes.count,
                        out.baseAddress, length
                    )
                }
            }
        }
        guard status == ARGON2_OK.rawValue else { throw Failure.code(status) }
        return output
    }
}

public nonisolated extension Data {
    /// base64url without padding, the encoding of every binary field in the protocol.
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL text: String) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }

    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        self = data
    }

    var hex: String { map { String(format: "%02x", $0) }.joined() }

    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        precondition(SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess)
        return Data(bytes)
    }
}
