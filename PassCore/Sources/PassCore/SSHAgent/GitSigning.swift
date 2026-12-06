#if os(macOS)
import Foundation

/// Git commit and tag signing with an SSH key from Pass, through the Pass SSH agent.
///
/// Git signs by running `ssh-keygen -Y sign`, which finds keys through `SSH_AUTH_SOCK` only (not
/// `~/.ssh/config`), so `gpg.ssh.program` points at a two-line script that sets it to the Pass agent.
/// Everything goes in the global git config (`git config --global`), and a backup of the file is kept
/// the first time.
public nonisolated struct GitSigning: Sendable {
    public struct Status: Equatable, Sendable {
        /// commit.gpgsign is true and gpg.ssh.program is ours.
        public var enabled: Bool
        public var signsTags: Bool
        /// The authorized_keys line in user.signingkey ("key::…"), when it's a literal key.
        public var publicKey: String?
        public var email: String?
        /// Commits are signed, but with something else (GPG, 1Password, another SSH setup).
        public var otherSetup: String?
        /// Turning signing off puts that other setup back.
        public var restoresPrevious: Bool

        public static let off = Status(enabled: false, signsTags: false, publicKey: nil, email: nil,
                                       otherSetup: nil, restoresPrevious: false)
    }

    public enum Failure: LocalizedError, Equatable {
        case gitMissing
        case git(String)
        case signing(String)

        public var errorDescription: String? {
            switch self {
            case .gitMissing: "Git isn't installed. Install it with `xcode-select --install` or Homebrew."
            case .git(let message): "Git: \(message)"
            case .signing(let message): message
            }
        }
    }

    /// The agent socket the signing script uses.
    public let socketPath: String
    /// Where the signing script and the allowed signers file live.
    public let supportDirectory: URL
    /// Extra environment for git, e.g. GIT_CONFIG_GLOBAL and HOME in tests.
    public let environment: [String: String]

    public init(socketPath: String, supportDirectory: URL, environment: [String: String] = [:]) {
        self.socketPath = socketPath
        self.supportDirectory = supportDirectory
        self.environment = environment
    }

    public var programURL: URL { supportDirectory.appending(path: "ssh-keygen-vaultspec") }
    public var allowedSignersURL: URL { supportDirectory.appending(path: "allowed_signers") }

    /// The git people use in Terminal: Homebrew's if there is one, else Apple's.
    public static var gitURL: URL? {
        ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    // MARK: Status

    public func status() throws -> Status {
        let program = try get("gpg.ssh.program")
        let ours = program == programURL.path
        let commit = try get("commit.gpgsign")?.lowercased() == "true"
        let key = try get("user.signingkey")
        let format = try get("gpg.format") ?? "openpgp"
        var other: String?
        if commit, !ours {
            other = if program?.contains("op-ssh-sign") == true { "Git signs commits with 1Password." }
                else if format == "ssh" { "Git signs commits with another SSH key setup." }
                else { "Git signs commits with GPG." }
        }
        return Status(
            enabled: commit && ours,
            signsTags: try get("tag.gpgsign")?.lowercased() == "true",
            publicKey: key.flatMap { $0.hasPrefix("key::") ? String($0.dropFirst(5)) : nil },
            email: try get("user.email"),
            otherSetup: other,
            restoresPrevious: FileManager.default.fileExists(atPath: previousURL.path)
        )
    }

    // MARK: Turning it on and off

    /// Signs commits (and tags, if asked) with this key from now on, in every repository.
    public func enable(publicKey: String, signTags: Bool) throws {
        let key = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SSHKeys.publicBlob(key) != nil else { throw Failure.signing("That isn't an SSH public key.") }
        try backUpConfig()
        try rememberPrevious()
        try writeProgram()
        try set("gpg.format", "ssh")
        try set("user.signingkey", "key::" + key)
        try set("gpg.ssh.program", programURL.path)
        try set("commit.gpgsign", "true")
        if signTags { try set("tag.gpgsign", "true") } else { try unset("tag.gpgsign") }
        try trust(key)
    }

    /// Stops signing. Only undoes what `enable` set, and only while it's still ours. If git signed some
    /// other way before (GPG, 1Password), those settings are put back.
    public func disable() throws {
        guard try get("gpg.ssh.program") == programURL.path else { return }
        let previous = (try? Data(contentsOf: previousURL))
            .flatMap { try? JSONDecoder().decode([String: String?].self, from: $0) }
        for name in Self.signingSettings {
            if let value = previous?[name] ?? nil { try set(name, value) } else { try unset(name) }
        }
        if previous == nil, try get("gpg.ssh.allowedSignersFile") == allowedSignersURL.path {
            try unset("gpg.ssh.allowedSignersFile")
        }
        try? FileManager.default.removeItem(at: previousURL)
    }

    /// The settings `enable` changes, and `disable` restores.
    static let signingSettings = ["gpg.format", "user.signingkey", "gpg.ssh.program", "commit.gpgsign", "tag.gpgsign"]

    var previousURL: URL { supportDirectory.appending(path: "previous-git-signing.json") }

    /// Saves the signing settings Pass is about to replace, the first time it takes over.
    func rememberPrevious() throws {
        guard try get("gpg.ssh.program") != programURL.path else { return }
        var values: [String: String?] = [:]
        for name in Self.signingSettings { values[name] = try get(name) }
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        if values.values.contains(where: { $0 != nil }) {
            try JSONEncoder().encode(values).write(to: previousURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: previousURL)
        }
    }

    /// Lets `git log --show-signature` check signatures from this key: adds it, with the git email, to
    /// the allowed signers file (the user's own file if they already have one).
    func trust(_ publicKey: String) throws {
        let email = try get("user.email") ?? "*"
        let existing = try get("gpg.ssh.allowedSignersFile")
        let file = existing.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? allowedSignersURL
        let parts = publicKey.split(separator: " ")
        guard parts.count >= 2 else { return }
        let line = "\(email) namespaces=\"git\" \(parts[0]) \(parts[1])"
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if !text.contains("\(parts[0]) \(parts[1])") {
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            text += line + "\n"
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        if existing == nil { try set("gpg.ssh.allowedSignersFile", allowedSignersURL.path) }
    }

    // MARK: Testing

    /// Signs a test message the way git does and checks the signature. Asks for approval like a commit.
    public func test(publicKey: String) async throws {
        let key = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        try writeProgram()
        let dir = FileManager.default.temporaryDirectory.appending(path: "vsp-sign-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keyFile = dir.appending(path: "key.pub"), message = dir.appending(path: "message")
        try (key + "\n").write(to: keyFile, atomically: true, encoding: .utf8)
        try Data("VaultSpec Pass signing test\n".utf8).write(to: message)
        let program = programURL, socket = socketPath
        // ssh-keygen asks this app's own agent to sign: wait on a thread of our own.
        let (status, output) = try await Blocking.run {
            try Self.run(program, ["-Y", "sign", "-n", "git", "-U", "-f", keyFile.path, message.path],
                         environment: ["SSH_AUTH_SOCK": socket])
        }
        guard status == 0 else {
            throw Failure.signing(output.contains("agent refused") || output.contains("communication with agent failed")
                                  ? "The signature wasn't approved." : output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let signers = dir.appending(path: "signers")
        try "test \(key)\n".write(to: signers, atomically: true, encoding: .utf8)
        let signature = try Data(contentsOf: dir.appending(path: "message.sig"))
        let (verified, verifyOutput) = try Self.run(URL(fileURLWithPath: "/usr/bin/ssh-keygen"),
                                                    ["-Y", "verify", "-f", signers.path, "-I", "test", "-n", "git",
                                                     "-s", dir.appending(path: "message.sig").path],
                                                    input: try Data(contentsOf: message))
        guard verified == 0, !signature.isEmpty else { throw Failure.signing(verifyOutput) }
    }

    // MARK: Files

    /// The script git runs instead of ssh-keygen.
    public var programText: String {
        """
        #!/bin/sh
        # VaultSpec Pass: git signs commits and tags with SSH keys from Pass, through its SSH agent.
        SSH_AUTH_SOCK='\(socketPath)' exec /usr/bin/ssh-keygen "$@"

        """
    }

    func writeProgram() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        if (try? String(contentsOf: programURL, encoding: .utf8)) != programText {
            try programText.write(to: programURL, atomically: true, encoding: .utf8)
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: programURL.path)
    }

    /// The global config file git writes to.
    var configURL: URL {
        if let path = environment["GIT_CONFIG_GLOBAL"] { return URL(fileURLWithPath: path) }
        let home = environment["HOME"].map { URL(fileURLWithPath: $0) } ?? URL.homeDirectory
        return home.appending(path: ".gitconfig")
    }

    /// Keeps the config as it was before Pass first changed it.
    func backUpConfig() throws {
        let fm = FileManager.default
        let backup = configURL.deletingLastPathComponent().appending(path: configURL.lastPathComponent + ".before-vaultspec")
        guard fm.fileExists(atPath: configURL.path), !fm.fileExists(atPath: backup.path) else { return }
        try fm.copyItem(at: configURL, to: backup)
    }

    // MARK: git config

    func get(_ name: String) throws -> String? {
        let (status, output) = try git(["config", "--global", "--get", name])
        // 1: not set
        guard status == 0 else { return nil }
        let value = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    func set(_ name: String, _ value: String) throws {
        let (status, output) = try git(["config", "--global", name, value])
        guard status == 0 else { throw Failure.git(output.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    func unset(_ name: String) throws {
        let (status, output) = try git(["config", "--global", "--unset-all", name])
        // 5: wasn't set
        guard status == 0 || status == 5 else { throw Failure.git(output.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func git(_ arguments: [String]) throws -> (Int32, String) {
        guard let git = Self.gitURL else { throw Failure.gitMissing }
        return try Self.run(git, arguments, environment: environment)
    }

    /// Runs a command and returns its exit status and combined output.
    public static func run(_ executable: URL, _ arguments: [String], environment: [String: String] = [:],
                    input: Data? = nil) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        let inPipe = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : inPipe
        try process.run()
        if let input {
            inPipe.fileHandleForWriting.write(input)
            try inPipe.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
#endif
