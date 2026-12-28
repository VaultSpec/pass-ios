#if os(macOS)
import Foundation

/// Git signing's state as Settings shows it (pass-core does the signing), and running a command for its output.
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
