import Foundation

/// Password-protected exports (spec/protocol.md, "Encrypted exports"), the same format as the web app
/// (FE/web/src/lib/exportCrypto.ts): a plain VaultSpec export sealed with a key from a password chosen when exporting,
/// so the file opens on any device or account.
public nonisolated enum EncryptedExport {
    public static let format = "vaultspec-pass-encrypted-export"
    public static let minPasswordLength = 10

    public enum Contents: String, Codable, Sendable { case json, zip }

    public struct File: Codable, Sendable {
        public var format: String
        public var version: Int
        public var kdf: VSP.KdfParams
        public var salt: String
        public var contents: Contents
        public var data: VSP.Envelope
    }

    public enum Failure: LocalizedError, Equatable {
        case wrongPassword, unsupported, notEncrypted
        public var errorDescription: String? {
            switch self {
            case .wrongPassword: "That password doesn’t open this export."
            case .unsupported: "This export was made by a newer version of VaultSpec Pass."
            case .notEncrypted: "This isn’t a password-protected VaultSpec Pass export."
            }
        }
    }

    static func aad(_ contents: Contents) -> String { "vsp:v1:export:\(contents.rawValue)" }

    private static func key(password: String, salt: Data, kdf: VSP.KdfParams) throws -> Data {
        VSP.hkdf(try VSP.masterKey(password: password, salt: salt, params: kdf), info: "vsp:v1:export")
    }

    /// "vaultspec-pass-2026-12-10-encrypted.json"
    public static func fileName(date: Date = .now) -> String {
        "vaultspec-pass-\(date.formatted(.iso8601.year().month().day()))-encrypted.json"
    }

    /// Slow on purpose (Argon2id): call off the main thread.
    public static func seal(_ plaintext: Data, contents: Contents, password: String, kdf: VSP.KdfParams = .default,
                            salt: Data? = nil, nonce: Data? = nil) throws -> Data {
        let salt = salt ?? Data.random(VSP.saltBytes)
        let key = try key(password: password, salt: salt, kdf: kdf)
        let file = File(format: format, version: 1, kdf: kdf, salt: salt.base64URL, contents: contents,
                        data: try VSP.seal(key, plaintext, aad: aad(contents), nonce: nonce))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(file)
    }

    /// True if the data is a password-protected VaultSpec export, by its contents (not its name).
    public static func isEncrypted(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Header.self, from: data))?.format == format
    }

    /// The plain export inside. Slow on purpose (Argon2id): call off the main thread.
    public static func open(_ data: Data, password: String) throws -> (contents: Contents, data: Data) {
        guard isEncrypted(data) else { throw Failure.notEncrypted }
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1 else { throw Failure.unsupported }
        // Only parameters a VaultSpec app could have written, so a crafted file can't stall the device
        let k = file.kdf
        guard k.alg == "argon2id", (1024...262_144).contains(k.m), (1...10).contains(k.t), (1...8).contains(k.p),
              let salt = Data(base64URL: file.salt) else { throw Failure.unsupported }
        let key = try key(password: password, salt: salt, kdf: k)
        do {
            return (file.contents, try VSP.open(key, file.data, aad: aad(file.contents)))
        } catch {
            throw Failure.wrongPassword
        }
    }

    private struct Header: Decodable { let format: String? }
}
