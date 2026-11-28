import Foundation
import Security

/// Values for configuration: passwords, tokens and keys. Used by `vsp generate`, `vsp env generate` and the
/// MCP `generate_secret` tool. Everything comes from the system's secure random generator.
public nonisolated enum SecretKind: String, CaseIterable, Sendable {
    /// Letters, digits and symbols (PasswordGenerator rules). Length: characters, default 24.
    case password
    /// Letters and digits only, for systems that choke on symbols. Length: characters, default 32.
    case alphanumeric
    /// Length: random bytes, default 32 (64 hex characters).
    case hex
    /// Standard base64 with padding. Length: random bytes, default 32.
    case base64
    /// URL-safe base64 without padding. Length: random bytes, default 32.
    case base64url
    /// A random UUID v4.
    case uuid
    /// An HS256/HS512 signing secret: 64 random bytes as URL-safe base64.
    case jwtSecret = "jwt-secret"

    public var defaultLength: Int {
        switch self {
        case .password: 24
        case .alphanumeric: 32
        case .hex, .base64, .base64url: 32
        case .uuid: 16
        case .jwtSecret: 64
        }
    }

    public var summary: String {
        switch self {
        case .password: "password with symbols (length = characters)"
        case .alphanumeric: "letters and digits (length = characters)"
        case .hex: "hex string (length = bytes)"
        case .base64: "base64 (length = bytes)"
        case .base64url: "URL-safe base64, no padding (length = bytes)"
        case .uuid: "UUID v4"
        case .jwtSecret: "JWT signing secret, 64 bytes base64url"
        }
    }

    public func generate(length: Int? = nil) -> String {
        let n = max(1, min(length ?? defaultLength, 4096))
        switch self {
        case .password:
            return PasswordGenerator(length: max(n, 4)).generate()
        case .alphanumeric:
            return PasswordGenerator(length: max(n, 3), symbols: false).generate()
        case .hex:
            return Self.bytes(n).map { String(format: "%02x", $0) }.joined()
        case .base64:
            return Self.bytes(n).base64EncodedString()
        case .base64url, .jwtSecret:
            return Self.bytes(self == .jwtSecret ? 64 : n).base64URL
        case .uuid:
            return UUID().uuidString.lowercased()
        }
    }

    static func bytes(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "No secure random bytes")
        return data
    }
}
