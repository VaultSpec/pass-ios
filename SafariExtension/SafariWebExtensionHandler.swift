import Foundation
import SafariServices
#if os(macOS)
import Darwin
#endif

/// The Safari Web Extension's native side. The extension (SafariExtensionResources, built from the pass-extension
/// repository) asks VaultSpec Pass for Mac to unlock it, as in the extension's `docs/desktop-app.md`: each
/// `browser.runtime.sendNativeMessage` is one request, passed as it is to the app's socket in the App Group
/// container, and the app's answer comes back. The app checks that this is our signed extension.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let message = (context.inputItems.first as? NSExtensionItem)?.userInfo?[SFExtensionMessageKey]
        let id = (message as? [String: Any])?["id"] as? Int ?? 0
        // Approvals can take a while (Touch ID): answer off the calling thread.
        DispatchQueue.global(qos: .userInitiated).async {
            let reply = Self.forward(message) ?? Self.unavailable(id)
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: reply]
            context.completeRequest(returningItems: [response], completionHandler: nil)
        }
    }

    private static func unavailable(_ id: Int) -> [String: Any] {
        #if os(macOS)
        let message = "Open VaultSpec Pass, and turn on Settings ▸ Browser Extensions."
        #else
        let message = "Unlocking from the app is only on the Mac."
        #endif
        return ["id": id, "error": ["code": "unavailable", "message": message]]
    }

    #if os(macOS)
    /// The app's group, as in PassCore's `Shared.appGroup` (team-prefixed on the Mac).
    private static let appGroup = "K5KR26N33M.com.vaultspec.pass"

    private static var socketPath: String? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: "browser.sock").path
    }

    /// One JSON line to the app, one back.
    private static func forward(_ message: Any?) -> Any? {
        guard let message, JSONSerialization.isValidJSONObject(message),
              var line = try? JSONSerialization.data(withJSONObject: message),
              let path = socketPath, let fd = connect(path) else { return nil }
        defer { close(fd) }
        line.append(0x0A)
        // The app can refuse before the request is sent. Sending then fails, but the refusal is there to read.
        if !write(fd, line) { Darwin.shutdown(fd, SHUT_WR) }
        guard let answer = readLine(fd) else { return nil }
        return try? JSONSerialization.jsonObject(with: answer)
    }

    private static func connect(_ path: String) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        // The app only talks to a process that opened the connection itself, which it tells by this.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var nosigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { close(fd); return nil }
        return fd
    }

    private static func write(_ fd: Int32, _ data: Data) -> Bool {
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

    private static func readLine(_ fd: Int32) -> Data? {
        var line = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return nil }
            if let end = chunk[0..<n].firstIndex(of: 0x0A) {
                line.append(contentsOf: chunk[0..<end])
                return line
            }
            line.append(contentsOf: chunk[0..<n])
            if line.count > 1 << 20 { return nil }
        }
    }
    #else
    private static func forward(_ message: Any?) -> Any? { nil }
    #endif
}
