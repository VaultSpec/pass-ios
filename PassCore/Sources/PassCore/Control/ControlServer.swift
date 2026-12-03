#if os(macOS)
import Darwin
import Foundation

/// Who is on the other end of the control socket, worked out from the process, never from what it sends.
public nonisolated struct ControlPeer: Sendable, Hashable {
    public let pid: pid_t
    /// "zsh → vsp", "Cursor → vsp", like the SSH agent shows.
    public let name: String
    /// The connecting executable, for checking it's our own vsp. nil if the process has exec'd since it connected.
    public let executablePath: String?
    /// The kernel's token for the process when the connection was accepted. Unlike a PID it isn't reused, and it
    /// stops matching when the process execs. macOS works it out when asked, from the last process to use the
    /// socket, so on its own it doesn't show who made the connection: see `opened`.
    public let auditToken: Data?
    /// One per connection.
    public let connection = UUID()
    /// The terminal session: its controlling terminal and session ID. Approvals are kept per session, so
    /// another terminal window, or a process outside any terminal, asks again.
    public let session: Session

    public struct Session: Sendable, Hashable, CustomStringConvertible {
        public let terminal: Int32?
        public let sessionID: pid_t
        public let terminalName: String?
        public var description: String { "\(terminalName ?? "no terminal") · session \(sessionID)" }
    }

    public init(pid: pid_t, name: String, executablePath: String?, session: Session, auditToken: Data? = nil) {
        self.auditToken = auditToken
        self.pid = pid; self.name = name; self.executablePath = executablePath; self.session = session
    }

    /// Whether this process, as it is now, made the connection itself. A process could connect, fork and then exec
    /// vsp, leaving the fork to talk on a connection that looks like vsp's. But a descriptor that came through an
    /// exec can't be close-on-exec, or it would have been closed; vsp makes its own so, and never passes it on.
    func opened(_ socket: Int32) -> Bool {
        guard let auditToken, unchanged(auditToken), let ours = Self.socketInfo(getpid(), socket) else { return false }
        // Our end names the other end of the connection; look for that in the peer's own descriptors.
        let wanted = ours.psi.soi_proto.pri_un.unsi_conn_so
        guard wanted != 0 else { return false }
        let count = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard count > 0 else { return false }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(count) / MemoryLayout<proc_fdinfo>.stride + 16)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.stride))
        guard got > 0 else { return false }
        let held = fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.stride).filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) }
            .compactMap { Self.socketInfo(pid, $0.proc_fd) }
            .filter { $0.psi.soi_so == wanted }
        // PROC_FP_CLEXEC is 2. Every descriptor for it, so a duplicate can't hide an inherited one.
        guard !held.isEmpty, held.allSatisfy({ $0.pfi.fi_status & 2 != 0 }) else { return false }
        // Still the same program as when we started looking.
        return unchanged(auditToken)
    }

    /// The process hasn't exec'd or ended since the token was taken.
    private func unchanged(_ data: Data) -> Bool {
        guard data.count == MemoryLayout<audit_token_t>.size, let executablePath else { return false }
        var token = audit_token_t()
        _ = withUnsafeMutableBytes(of: &token) { data.copyBytes(to: $0) }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath_audittoken(&token, &path, UInt32(path.count))
        return length > 0 && String(cString: path) == executablePath
    }

    private static func socketInfo(_ pid: pid_t, _ fd: Int32) -> socket_fdinfo? {
        var info = socket_fdinfo()
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        guard proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
              info.psi.soi_kind == Int32(SOCKINFO_UN) else { return nil }
        return info
    }

    public struct Ancestor: Sendable {
        public let pid: pid_t
        public let name: String
        public let path: String?
        public init(pid: pid_t, name: String, path: String?) { self.pid = pid; self.name = name; self.path = path }
    }

    /// The processes that started this one, nearest first.
    public var ancestors: [Ancestor] { Self.chain(from: SSHAgentServer.process(pid)?.1 ?? 0) }

    /// `pid` and the processes above it.
    public static func chain(from pid: pid_t) -> [Ancestor] {
        var out: [Ancestor] = []
        var next = pid
        while next > 1, out.count < 64, let (name, parent) = SSHAgentServer.process(next) {
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = proc_pidpath(next, &buffer, UInt32(buffer.count))
            out.append(Ancestor(pid: next, name: name, path: length > 0 ? String(cString: buffer) : nil))
            next = parent
        }
        return out
    }

    /// The peer of a connected socket.
    static func of(socket: Int32, pid: pid_t) -> ControlPeer {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        let known = getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 && size == MemoryLayout<audit_token_t>.size
        return of(pid, token: known ? token : nil)
    }

    private static func of(_ pid: pid_t, token: audit_token_t?) -> ControlPeer {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var terminal: Int32?
        var terminalName: String?
        if sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_eproc.e_tdev != -1 {
            terminal = info.kp_eproc.e_tdev
            if let name = devname(info.kp_eproc.e_tdev, S_IFCHR) { terminalName = String(cString: name) }
        }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var length: Int32 = 0
        if var token { length = proc_pidpath_audittoken(&token, &path, UInt32(path.count)) }
        let executable = length > 0 ? String(cString: path) : nil
        // Outside a terminal, the process itself is the session: each run asks again.
        let sid = terminal == nil ? pid : getsid(pid)
        return ControlPeer(pid: pid, name: SSHAgentServer.describe(pid), executablePath: executable,
                           session: Session(terminal: terminal, sessionID: sid, terminalName: terminalName),
                           auditToken: token.map { withUnsafeBytes(of: $0) { Data($0) } })
    }
}

/// The app's end of the control socket: JSON lines, a thread per connection, same user only. `accept`
/// decides whether a process may talk to the app at all (the app checks it's our signed vsp).
public nonisolated final class ControlServer: @unchecked Sendable {
    public typealias Handler = @Sendable (Control.Request, ControlPeer) async -> Control.Response

    /// How lines are read and written: vsp's control JSON, or the browser extension's (BrowserLink), for the
    /// Safari extension's socket.
    public struct Codec: Sendable {
        /// A request, or the answer to a line that isn't one.
        public let decode: @Sendable (Data) -> BrowserLink.Incoming
        public let encode: @Sendable (Control.Response) -> Data?

        public static let control = Codec(decode: { line in
            (try? Control.decode(Control.Request.self, from: line)).map { .request($0) }
                ?? .invalid(Control.Response(id: 0, error: .init(.invalid, "That request couldn't be read.")))
        }, encode: { try? Control.encode($0) })

        public static let browser = Codec(decode: { BrowserLink.incoming($0) },
                                          encode: { BrowserLink.outgoing($0) + Data([0x0A]) })
    }

    public let path: String
    private let codec: Codec
    private let accept: @Sendable (ControlPeer) -> Bool
    private let handle: Handler
    private let closed: @Sendable (ControlPeer) -> Void
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var clients: Set<Int32> = []

    public init(path: String = Control.socketPath, codec: Codec = .control, accept: @escaping @Sendable (ControlPeer) -> Bool,
                closed: @escaping @Sendable (ControlPeer) -> Void = { _ in }, handle: @escaping Handler) {
        self.codec = codec
        self.closed = closed
        self.path = path
        self.accept = accept
        self.handle = handle
    }

    public var isRunning: Bool { lock.withLock { listener >= 0 } }

    public func start() throws {
        guard !isRunning else { return }
        let fd = try SSHAgentServer.listen(path: path)
        lock.withLock { listener = fd }
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "vsp control"
        thread.start()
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
        while let (client, pid) = SSHAgentServer.acceptSameUser(fd) {
            let peer = ControlPeer.of(socket: client, pid: pid)
            // The connection is the process's own, the process is allowed, and it was still itself after we looked.
            guard peer.opened(client), accept(peer), peer.opened(client) else {
                let refusal = Control.Response(id: 0, error: .init(.notAllowed, "Only the vsp that comes with VaultSpec Pass can use it."))
                if let data = codec.encode(refusal) { _ = SSHAgentServer.write(client, data) }
                close(client)
                continue
            }
            lock.withLock { _ = clients.insert(client) }
            let thread = Thread { [weak self] in
                self?.serve(client, peer)
                self?.closed(peer)
                // Before closing: the number may be reused at once.
                self?.lock.withLock { _ = self?.clients.remove(client) }
                close(client)
            }
            thread.name = "vsp control client"
            thread.start()
        }
    }

    private func serve(_ fd: Int32, _ peer: ControlPeer) {
        var buffer = Data()
        while true {
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[buffer.index(after: newline)...])
                let response: Control.Response
                switch codec.decode(Data(line)) {
                case .request(let request):
                    let handle = handle
                    response = SSHAgentServer.await { await handle(request, peer) }
                case .invalid(let refusal):
                    response = refusal
                }
                guard let data = codec.encode(response), SSHAgentServer.write(fd, data) else { return }
            }
            guard buffer.count < 1 << 20, let chunk = Self.readSome(fd) else { return }
            buffer.append(chunk)
        }
    }

    private static func readSome(_ fd: Int32) -> Data? {
        var bytes = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if n < 0, errno == EINTR { continue }
            return n > 0 ? Data(bytes[0..<n]) : nil
        }
    }
}
#endif
