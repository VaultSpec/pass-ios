#if os(macOS)
import Darwin
import Foundation

/// Runs a command for `vsp run`, with extra environment, and its output passed through maskers.
/// Ctrl-C reaches the child directly (same process group); vsp ignores it and waits, then exits with the
/// child's status (128 + signal if it was killed).
enum Runner {
    static func run(_ command: [String], environment: [String: String], cwd: URL,
                    mask: [String]?, out: @escaping @Sendable (Data) -> Void, err: @escaping @Sendable (Data) -> Void, input: Bool = true,
                    timeout: TimeInterval? = nil) throws -> Int32 {
        guard let program = command.first else { throw VSPError.usage("Give a command after --.") }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }

        // The child starts with default signal handling, whatever vsp does with SIGINT.
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var empty = sigset_t()
        sigemptyset(&empty)
        posix_spawnattr_setsigmask(&attributes, &empty)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | (timeout == nil ? 0 : POSIX_SPAWN_SETPGROUP)))
        posix_spawn_file_actions_addchdir_np(&actions, cwd.path)
        // `vsp mcp`: stdin is the client's connection, which the command mustn't read.
        if !input { posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) }

        var outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        if mask != nil {
            guard pipe(&outPipe) == 0, pipe(&errPipe) == 0 else { throw VSPError.failed("Couldn't create a pipe.") }
            posix_spawn_file_actions_adddup2(&actions, outPipe[1], STDOUT_FILENO)
            posix_spawn_file_actions_adddup2(&actions, errPipe[1], STDERR_FILENO)
            for fd in outPipe + errPipe { posix_spawn_file_actions_addclose(&actions, fd) }
        }

        let argv = command.map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        // Resolve the program with the child's PATH, as a shell would.
        let resolved = resolve(program, path: environment["PATH"] ?? "/usr/bin:/bin")
        var pid: pid_t = 0
        let previousInt = signal(SIGINT, SIG_IGN), previousQuit = signal(SIGQUIT, SIG_IGN)
        defer { signal(SIGINT, previousInt); signal(SIGQUIT, previousQuit) }
        let status = posix_spawn(&pid, resolved, &actions, &attributes, argv, envp)
        if mask != nil { close(outPipe[1]); close(errPipe[1]) }
        guard status == 0 else {
            if mask != nil { close(outPipe[0]); close(errPipe[0]) }
            throw VSPError.failed("Couldn't run \(program): \(String(cString: strerror(status))).")
        }

        let group = DispatchGroup()
        if let mask {
            for (fd, sink) in [(outPipe[0], out), (errPipe[0], err)] {
                group.enter()
                let thread = Thread {
                    pump(fd, masker: Masker(secrets: mask), sink: sink)
                    close(fd)
                    group.leave()
                }
                thread.start()
            }
        }

        var waitStatus: Int32 = 0
        if let timeout {
            // In a group of its own, so what the command started can be ended with it.
            let deadline = Date.now.addingTimeInterval(timeout)
            var ended: pid_t = 0
            repeat {
                ended = waitpid(pid, &waitStatus, WNOHANG)
                if ended == 0 { usleep(20_000) }
            } while (ended == 0 || (ended < 0 && errno == EINTR)) && Date.now < deadline
            let late = ended == 0
            if late {
                kill(-pid, SIGTERM)
                for _ in 0..<100 where ended == 0 { usleep(20_000); ended = waitpid(pid, &waitStatus, WNOHANG) }
                kill(-pid, SIGKILL)
                if ended == 0 { while waitpid(pid, &waitStatus, 0) < 0, errno == EINTR {} }
            } else {
                // Anything it left behind would hold the output open.
                if group.wait(timeout: .now() + 1) == .timedOut { kill(-pid, SIGKILL) }
            }
            _ = group.wait(timeout: .now() + 2)
            if late { return timedOut }
        } else {
            while waitpid(pid, &waitStatus, 0) < 0, errno == EINTR {}
            group.wait()
        }
        // WIFEXITED / WEXITSTATUS / WTERMSIG, which Swift doesn't import as functions.
        let signalNumber = waitStatus & 0x7f
        if signalNumber == 0 { return (waitStatus >> 8) & 0xff }
        return 128 + signalNumber
    }

    /// What a command that ran out of time returns, like timeout(1).
    static let timedOut: Int32 = 124

    private static func pump(_ fd: Int32, masker: Masker, sink: (Data) -> Void) {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            let safe = masker.feed(Data(buffer[0..<n]))
            if !safe.isEmpty { sink(safe) }
        }
        let rest = masker.finish()
        if !rest.isEmpty { sink(rest) }
    }

    static func resolve(_ program: String, path: String) -> String {
        if program.contains("/") { return program }
        for dir in path.split(separator: ":") {
            let candidate = "\(dir)/\(program)"
            if access(candidate, X_OK) == 0 { return candidate }
        }
        return program
    }
}
#endif
