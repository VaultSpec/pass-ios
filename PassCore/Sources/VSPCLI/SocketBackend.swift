#if os(macOS)
import Darwin
import Foundation
import PassCore

/// The real backend: the control socket of the running Mac app. If Pass isn't running, it's opened in the
/// background (as at login) and vsp waits for it.
public final class SocketBackend: VSPBackend, BrowserTransport, @unchecked Sendable {
    let path: String
    let bundleID: String
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var nextID = 1

    public init(path: String = Control.socketPath, bundleID: String = "com.vaultspec.pass.mac") {
        self.path = path
        self.bundleID = bundleID
    }

    deinit { if fd >= 0 { close(fd) } }

    public func call(_ method: Control.Method, _ params: Control.Params) async throws -> Control.Result {
        let path = path, bundleID = bundleID
        return try await Blocking.run { [self] in try self.callBlocking(method, params, path: path, bundleID: bundleID) }
    }

    private func callBlocking(_ method: Control.Method, _ params: Control.Params, path: String, bundleID: String) throws -> Control.Result {
        let id = lock.withLock { defer { nextID += 1 }; return nextID }
        let response = try sendBlocking(Control.Request(id: id, method: method, params: params))
        if let error = response.error { throw VSPError.from(error) }
        guard let result = response.result else { throw VSPError.failed("VaultSpec Pass sent an empty answer.") }
        return result
    }

    /// One request as it is, and the app's response, errors included.
    public func send(_ request: Control.Request) async throws -> Control.Response {
        try await Blocking.run { [self] in try self.sendBlocking(request) }
    }

    /// Another connection to the app, for requests that wait (browser_watch).
    public func newConnection() -> BrowserTransport { SocketBackend(path: path, bundleID: bundleID) }

    private func sendBlocking(_ request: Control.Request) throws -> Control.Response {
        try lock.withLock {
            if fd < 0 { fd = try Self.connectOrLaunch(path: path, bundleID: bundleID) }
            return try Self.exchange(fd, request)
        }
    }

    /// One request and its response on an open connection.
    static func exchange(_ fd: Int32, _ request: Control.Request) throws -> Control.Response {
        let sent = write(fd, try Control.encode(request))
        // Pass can refuse a connection before the request is sent. Sending then fails, but its reason is there to read.
        // Done sending either way, so reading ends if there isn't one.
        if !sent { Darwin.shutdown(fd, SHUT_WR) }
        guard let line = readLine(fd) else { throw lost() }
        let response = try Control.decode(Control.Response.self, from: line)
        guard sent || response.error != nil else { throw lost() }
        return response
    }

    private static func lost() -> VSPError {
        VSPError(ExitCode.unavailable, "Lost the connection to VaultSpec Pass.")
    }

    static func connect(_ path: String) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        // What `vsp run` starts must not inherit an approved connection.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var nosigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { close(fd); return nil }
        return fd
    }

    static func connectOrLaunch(path: String, bundleID: String) throws -> Int32 {
        if let fd = connect(path) { return fd }
        // Open Pass in the background, then wait for its socket.
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-b", bundleID, "--args", "-background"]
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        if (try? open.run()) != nil { open.waitUntilExit() }
        let launched = open.terminationStatus == 0
        for _ in 0..<(launched ? 60 : 0) {
            usleep(250_000)
            if let fd = connect(path) { return fd }
        }
        throw VSPError(ExitCode.unavailable, launched
            ? "VaultSpec Pass didn't start its command-line connection. Turn it on in Pass ▸ Settings ▸ Developer."
            : "VaultSpec Pass isn't installed or can't be opened. vsp needs the Mac app.")
    }

    static func write(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    /// One response line. Approvals can take a while (Touch ID), so there's no timeout.
    static func readLine(_ fd: Int32) -> Data? {
        var line = Data()
        var byte: UInt8 = 0
        while true {
            let n = Darwin.read(fd, &byte, 1)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return nil }
            if byte == 0x0A { return line }
            line.append(byte)
            if line.count > 32 << 20 { return nil }
        }
    }
}
#endif
