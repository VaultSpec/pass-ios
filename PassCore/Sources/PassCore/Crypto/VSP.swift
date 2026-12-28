import Foundation
import VaultSpecPassCore

/// The few protocol v1 pieces the Apple apps still handle themselves, all done by pass-core (the same Rust code as
/// the Android, Linux and Windows apps, which checks every value in the shared test vectors): sealed envelopes, for the
/// browser link and for bringing over data an older app saved, and the wire shape of a wrapped key.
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

    /// HKDF-SHA256 with an empty salt, 32 bytes.
    public static func hkdf(_ ikm: Data, info: String) -> Data { vspHkdf(ikm: ikm, info: info) }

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

    public static func decryptJSON<T: Decodable>(_ type: T.Type, _ key: Data, _ envelope: Envelope, aad: String) throws -> T {
        try JSONDecoder().decode(type, from: open(key, envelope, aad: aad))
    }

    /// The biggest file attachment (protocol §6).
    public static let attachmentMaxBytes = 25 * 1024 * 1024

    // MARK: Vault keys

    public struct WrappedKey: Codable, Equatable, Sendable {
        public var v: Int
        public var kem: String
        public var n: String
        public var c: String

        init(v: Int, kem: String, n: String, c: String) { self.v = v; self.kem = kem; self.n = n; self.c = c }
        init(_ w: VspWrappedKey) { self.init(v: Int(w.v), kem: w.kem, n: w.n, c: w.c) }

    }
}
