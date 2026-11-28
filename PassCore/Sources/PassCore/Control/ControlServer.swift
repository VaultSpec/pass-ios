#if os(macOS)
import Darwin
import Foundation

/// Who is on the other end of the control socket, worked out from the process, never from what it sends.
public nonisolated struct ControlPeer: Sendable, Hashable {
    public let pid: pid_t
    /// "zsh → vsp", "Cursor → vsp", like the SSH agent shows.
    public let name: String
    /// The connecting executable, for checking it's our own vsp.
    public let executablePath: String?
    /// The terminal session: its controlling terminal and session ID. Approvals are kept per session, so
    /// another terminal window, or a process outside any terminal, asks again.
    public let session: Session

    public struct Session: Sendable, Hashable, CustomStringConvertible {
        public let terminal: Int32?
        public let sessionID: pid_t
        public let terminalName: String?
        public var description: String { "\(terminalName ?? "no terminal") · session \(sessionID)" }
    }

    public init(pid: pid_t, name: String, executablePath: String?, session: Session) {
        self.pid = pid; self.name = name; self.executablePath = executablePath; self.session = session
    }

    static func of(_ pid: pid_t) -> ControlPeer {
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
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        let executable = length > 0 ? String(cString: path) : nil
        // Outside a terminal, the process itself is the session: each run asks again.
        let sid = terminal == nil ? pid : getsid(pid)
        return ControlPeer(pid: pid, name: SSHAgentServer.describe(pid), executablePath: executable,
                           session: Session(terminal: terminal, sessionID: sid, terminalName: terminalName))
    }
}

/// The app's end of the control socket: JSON lines, a thread per connection, same user only. `accept`
/// decides whether a process may talk to the app at all (the app checks it's our signed vsp).
public nonisolated final class ControlServer: @unchecked Sendable {
    public typealias Handler = @Sendable (Control.Request, ControlPeer) async -> Control.Response

    public let path: String
    private let accept: @Sendable (ControlPeer) -> Bool
    private let handle: Handler
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var clients: Set<Int32> = []

    public init(path: String = Control.socketPath, accept: @escaping @Sendable (ControlPeer) -> Bool,
                handle: @escaping Handler) {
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
            let peer = ControlPeer.of(pid)
            guard accept(peer) else {
                let refusal = Control.Response(id: 0, error: .init(.notAllowed, "Only the vsp that comes with VaultSpec Pass can use it."))
                if let data = try? Control.encode(refusal) { _ = SSHAgentServer.write(client, data) }
                close(client)
                continue
            }
            lock.withLock { _ = clients.insert(client) }
            let thread = Thread { [weak self] in
                self?.serve(client, peer)
                close(client)
                self?.lock.withLock { _ = self?.clients.remove(client) }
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
                if let request = try? Control.decode(Control.Request.self, from: Data(line)) {
                    let handle = handle
                    response = SSHAgentServer.await { await handle(request, peer) }
                } else {
                    response = Control.Response(id: 0, error: .init(.invalid, "That request couldn't be read."))
                }
                guard let data = try? Control.encode(response), SSHAgentServer.write(fd, data) else { return }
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
