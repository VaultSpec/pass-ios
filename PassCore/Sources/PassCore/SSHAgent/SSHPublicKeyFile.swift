#if os(macOS)
import Foundation

/// Public keys saved for `IdentityFile`, so ssh offers one key to one host.
public nonisolated enum SSHPublicKeyFile {
    /// A file name from an item's title. Titles can be anything, and two items can share one.
    public static func name(title: String, publicKey: String) -> String {
        let kept = title.lowercased().unicodeScalars.map { "abcdefghijklmnopqrstuvwxyz0123456789".unicodeScalars.contains($0) ? Character($0) : "-" }
        let base = String(kept).split(separator: "-").joined(separator: "-").prefix(40)
        let mark = (SSHKeys.fingerprint(publicKey) ?? "").replacingOccurrences(of: "SHA256:", with: "")
            .filter { $0.isLetter || $0.isNumber }.prefix(6)
        return "\(base.isEmpty ? "key" : base)-\(mark).pub"
    }

    /// Writes the key to `folder`, replacing only a file it would have written itself.
    public static func save(title: String, publicKey: String, in folder: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appending(path: name(title: title, publicKey: publicKey))
        // One line: a title or comment can't add another key.
        let line = publicKey.components(separatedBy: .newlines).first { !$0.isEmpty } ?? ""
        try Data((line + "\n").utf8).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        return url
    }

    /// What to add to ~/.ssh/config. nil if that isn't a host name.
    public static func snippet(host: String, file: String, socket: String) -> String? {
        let host = host.trimmingCharacters(in: .whitespaces)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_:*")
        guard !host.isEmpty, host.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return "Host \(host)\n  IdentityAgent \(socket)\n  IdentityFile ~/.ssh/vaultspec/\(file)\n  IdentitiesOnly yes\n"
    }
}
#endif
