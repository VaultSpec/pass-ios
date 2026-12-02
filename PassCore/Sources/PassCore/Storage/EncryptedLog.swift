import CryptoKit
import Foundation

/// An activity log on disk. Item and host names are as private as the vault, so it's encrypted with a key only Pass can read.
public nonisolated enum EncryptedLog {
    private static func key() -> SymmetricKey? {
        if let data = Keychain.read(.agentLogKey) { return SymmetricKey(data: data) }
        let key = SymmetricKey(size: .bits256)
        do { try Keychain.save(key.withUnsafeBytes { Data($0) }, as: .agentLogKey) } catch { return nil }
        return key
    }

    public static func read<T: Codable>(_ name: String, as type: T.Type = T.self) -> T? {
        guard let key = key(), let data = try? Data(contentsOf: LocalStore.file(name)), let box = try? ChaChaPoly.SealedBox(combined: data),
              let plain = try? ChaChaPoly.open(box, using: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: plain)
    }

    public static func write<T: Codable>(_ value: T, _ name: String) {
        guard let key = key(), let plain = try? JSONEncoder().encode(value), let box = try? ChaChaPoly.seal(plain, using: key) else { return }
        try? box.combined.write(to: LocalStore.file(name), options: [.atomic, .completeFileProtection])
    }
}
