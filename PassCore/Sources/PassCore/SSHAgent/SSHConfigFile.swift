#if os(macOS)
import Foundation

/// The Pass block in ~/.ssh/config, and the agent ssh used before it.
public nonisolated struct SSHConfigFile: Sendable {
    public let url: URL
    /// The socket as written in the file: "~/.vaultspec/agent.sock".
    public let socketDisplayPath: String

    public init(url: URL = URL.homeDirectory.appending(path: ".ssh/config"), socketDisplayPath: String) {
        self.url = url
        self.socketDisplayPath = socketDisplayPath
    }

    static let marker = "# VaultSpec Pass SSH agent"
    static let endMarker = "# End VaultSpec Pass"

    public var block: String {
        """
        \(Self.marker)
        Host *
          IdentityAgent "\(socketDisplayPath)"
        \(Self.endMarker)
        """
    }

    var backupURL: URL { url.deletingLastPathComponent().appending(path: url.lastPathComponent + ".before-vaultspec") }

    private var text: String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    /// Whether ssh uses the Pass agent: the block is in the file.
    public var usesPass: Bool { text.contains(socketDisplayPath) }

    /// Another agent the file sends ssh to (the first `IdentityAgent` that isn't Pass's), e.g. 1Password's.
    public var otherAgent: String? {
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("identityagent") else { continue }
            var value = trimmed.dropFirst("identityagent".count).trimmingCharacters(in: CharacterSet(charactersIn: " \t="))
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard !value.isEmpty, value != socketDisplayPath, value.lowercased() != "none",
                  value != "SSH_AUTH_SOCK" else { continue }
            return value
        }
        return nil
    }

    /// A friendly name for a socket path.
    public static func agentName(_ path: String) -> String {
        if path.contains("1password") { return "1Password" }
        if path.lowercased().contains("secretive") { return "Secretive" }
        if path.contains("bitwarden") || path.contains("Bitwarden") { return "Bitwarden" }
        return "another SSH agent"
    }

    /// Puts the block at the top (the first IdentityAgent ssh finds wins), keeping a copy of the file.
    public func addBlock() throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let existing = text
        guard !existing.contains(socketDisplayPath) else { return }
        if !existing.isEmpty {
            try? fm.removeItem(at: backupURL)
            try fm.copyItem(at: url, to: backupURL)
        }
        try (block + "\n\n" + existing).write(to: url, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Takes the block out again, leaving the rest of the file as it is.
    public func removeBlock() throws {
        var lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(of: Self.marker) else {
            // Older block without an end marker: the marker, "Host *" and the IdentityAgent line.
            return try removeLegacyBlock(&lines)
        }
        var end = lines[start...].firstIndex(of: Self.endMarker) ?? min(start + 2, lines.count - 1)
        if end + 1 < lines.count, lines[end + 1].isEmpty { end += 1 }
        lines.removeSubrange(start...end)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func removeLegacyBlock(_ lines: inout [String]) throws {
        guard let agent = lines.firstIndex(where: { $0.contains(socketDisplayPath) }) else { return }
        var start = agent
        if start > 0, lines[start - 1].trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("host ") { start -= 1 }
        if start > 0, lines[start - 1].hasPrefix("# VaultSpec") { start -= 1 }
        var end = agent
        if end + 1 < lines.count, lines[end + 1].isEmpty { end += 1 }
        lines.removeSubrange(start...end)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// The public keys another agent holds (`ssh-add -L`), as authorized_keys lines. Public keys only.
    public static func publicKeys(inAgent socket: String) -> [String] {
        let path = (socket as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path),
              let (status, output) = try? GitSigning.run(URL(fileURLWithPath: "/usr/bin/ssh-add"), ["-L"],
                                                          environment: ["SSH_AUTH_SOCK": path]),
              status == 0 else { return [] }
        return output.components(separatedBy: .newlines).filter { SSHKeys.publicBlob($0) != nil }
    }
}
#endif
