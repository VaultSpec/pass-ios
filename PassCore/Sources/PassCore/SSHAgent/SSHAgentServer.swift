#if os(macOS)
import Darwin
import Foundation

/// The agent's Unix socket. Only processes of the same user may connect; each connection is served on its
/// own thread, and requests are answered by `handle` (which may wait for an approval).
public nonisolated final class SSHAgentServer: @unchecked Sendable {
    public enum Failure: LocalizedError {
        case path(String)
        case system(String, Int32)

        public var errorDescription: String? {
            switch self {
            case .path(let path): "The socket path is too long: \(path)"
            case .system(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
            }
        }
    }

    public typealias Handler = @Sendable (Data, SSHAgentClient) async -> Data

    public let path: String
    private let handle: Handler
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var clients: Set<Int32> = []

    public init(path: String, handle: @escaping Handler) {
        self.path = path
        self.handle = handle
    }

    public var isRunning: Bool { lock.withLock { listener >= 0 } }

    public func start() throws {
        guard !isRunning else { return }
        let fd = try Self.listen(path: path)
        lock.withLock { listener = fd }
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "SSH agent"
        thread.start()
    }

    /// A listening Unix socket at `path` (any old one is replaced), mode 0600, in a 0700 directory.
    static func listen(path: String) throws -> Int32 {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        unlink(path)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { throw Failure.path(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.system("socket", errno) }
        // Never inherited by the programs the app starts.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else { let code = errno; close(fd); throw Failure.system("bind", code) }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 16) == 0 else { let code = errno; close(fd); throw Failure.system("listen", code) }
        return fd
    }

    /// The next client of the same user, with SIGPIPE off, and its process ID. nil when the socket closed.
    static func acceptSameUser(_ fd: Int32) -> (Int32, pid_t)? {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                switch errno {
                case EINTR: continue
                case EMFILE, ENFILE, ENOBUFS, ENOMEM: usleep(100_000); continue // Room may come back.
                default: return nil
                }
            }
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); continue }
            var nosigpipe: Int32 = 1
            // This fails when the client has already hung up, and then a write would end the app.
            guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                close(client)
                continue
            }
            var pid: pid_t = 0
            var size = socklen_t(MemoryLayout<pid_t>.size)
            getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &size)
            return (client, pid)
        }
    }

    public func stop() {
        let (fd, open) = lock.withLock { () -> (Int32, Set<Int32>) in
            defer { listener = -1; clients = [] }
            return (listener, clients)
        }
        guard fd >= 0 else { return }
        Darwin.shutdown(fd, SHUT_RDWR)
        close(fd)
        for client in open { Darwin.shutdown(client, SHUT_RDWR) }
        unlink(path)
    }

    deinit { stop() }

    private func acceptLoop(_ fd: Int32) {
        while let (client, pid) = Self.acceptSameUser(fd) {
            lock.withLock { _ = clients.insert(client) }
            let peer = SSHAgentClient(pid: pid, name: Self.describe(pid))
            let thread = Thread { [weak self] in
                self?.serve(client, peer)
                // Before closing: the number may be reused at once.
                self?.lock.withLock { _ = self?.clients.remove(client) }
                close(client)
            }
            thread.name = "SSH agent client"
            thread.start()
        }
    }

    private func serve(_ fd: Int32, _ peer: SSHAgentClient) {
        while let header = Self.read(fd, 4) {
            let length = header.reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length <= 256 * 1024, let request = Self.read(fd, length) else { return }
            let reply = Self.await { await self.handle(request, peer) }
            guard Self.write(fd, SSHKeys.uint32(UInt32(reply.count)) + reply) else { return }
        }
    }

    /// Runs async work from a client thread and waits for it.
    static func await<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let box = AwaitBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await work()
            done.signal()
        }
        done.wait()
        return box.value!
    }

    static func read(_ fd: Int32, _ count: Int) -> Data? {
        var buffer = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, count - got) }
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return nil }
            got += n
        }
        return Data(buffer)
    }

    static func write(_ fd: Int32, _ data: Data) -> Bool {
        var sent = 0
        return data.withUnsafeBytes { raw in
            while sent < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    // MARK: Who is asking

    /// "ssh", or "git → ssh" when ssh was started by another tool (git, a deploy script, an IDE).
    static func describe(_ pid: pid_t) -> String {
        guard pid > 0, let (name, parent) = process(pid) else { return "Unknown app" }
        if let (parentName, _) = process(parent), !["zsh", "bash", "fish", "sh", "login", "launchd", "tmux"].contains(parentName) {
            return "\(parentName) → \(name)"
        }
        return name
    }

    static func process(_ pid: pid_t) -> (String, pid_t)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return (name, info.kp_eproc.e_ppid)
    }
}
/// Carries a result from a detached task back to the waiting thread.
nonisolated final class AwaitBox<T>: @unchecked Sendable {
    var value: T?
    init() {}
}
#endif
