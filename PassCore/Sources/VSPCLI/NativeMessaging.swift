#if os(macOS)
import Darwin
import Foundation
import PassCore

/// Requests to the app as they are, for the browser extension's host, which passes the app's errors on.
public protocol BrowserTransport: Sendable {
    func send(_ request: Control.Request) async throws -> Control.Response
    /// A separate connection, so a waiting browser_watch doesn't hold up other requests.
    func newConnection() -> BrowserTransport
}

/// Native messaging as Chrome-family browsers and Firefox speak it: a 32-bit length in native byte order
/// (little-endian on every Mac), then that many bytes of UTF-8 JSON, both ways.
public enum NativeMessaging {
    /// Browsers send at most this to a host; we never need more than a few KB.
    public static let maxMessage = 1 << 20

    /// Whether a browser started vsp: Chrome passes the caller's origin first, Firefox the host manifest's path
    /// and then the add-on's ID.
    public static func isInvocation(_ args: [String]) -> Bool {
        if let first = args.first, first.hasPrefix("chrome-extension://") { return true }
        return args.count >= 2 && args[1] == BrowserLink.firefoxExtensionID && args[0].hasSuffix(".json")
    }

    /// Whether the caller is our extension. The browser checks its host manifest too; this is the same list.
    public static func isAllowedCaller(_ args: [String]) -> Bool {
        if let first = args.first, first.hasPrefix("chrome-extension://") { return BrowserLink.chromeOrigins.contains(first) }
        return args.count >= 2 && args[1] == BrowserLink.firefoxExtensionID
    }

    public static func frame(_ json: Data) -> Data {
        var length = UInt32(json.count).littleEndian
        return Data(bytes: &length, count: 4) + json
    }

    /// Splits what a browser writes into messages.
    public struct Reader {
        private var buffer = Data()
        public init() {}

        public enum Failure: Error, Equatable { case tooLong(Int) }

        /// The whole messages in what has arrived so far.
        public mutating func feed(_ bytes: Data) throws -> [Data] {
            buffer.append(bytes)
            var messages: [Data] = []
            while buffer.count >= 4 {
                let length = Int(buffer.prefix(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) })
                guard length <= NativeMessaging.maxMessage else { throw Failure.tooLong(length) }
                guard buffer.count >= 4 + length else { break }
                messages.append(Data(buffer.dropFirst(4).prefix(length)))
                buffer = Data(buffer.dropFirst(4 + length))
            }
            return messages
        }
    }
}

/// vsp as the extension's native-messaging host: each message from the extension becomes a browser_* control
/// request to the app, and its response goes back. After `watch`, a second connection long-polls browser_watch
/// and pushes `{"event":"state"}` whenever the app's lock state changes.
public final class NativeHost: @unchecked Sendable {
    private let transport: BrowserTransport
    private let caller: [String]
    private let writeRaw: @Sendable (Data) -> Void
    private let ended: @Sendable () -> Void
    private let lock = NSLock()
    private var watching: Task<Void, Never>?
    /// Set when the app can't be reached any more: the host ends, which the extension sees as its port closing.
    private var lost = false
    /// The extension's key, from its requests: the watch stops if it's unpaired.
    private var publicKey: String?

    /// - Parameter ended: the watch stopped for good (the app went away, or turned this off): vsp exits, so the
    ///   extension sees its port close.
    public init(transport: BrowserTransport, caller: [String], write: @escaping @Sendable (Data) -> Void,
                ended: @escaping @Sendable () -> Void = { exit(ExitCode.unavailable) }) {
        self.ended = ended
        self.transport = transport
        self.caller = caller
        self.writeRaw = write
    }

    deinit { watching?.cancel() }

    /// Serves until the browser closes the port (or the app goes away). Returns the exit code.
    public func run(readingFrom input: Int32) async -> Int32 {
        guard NativeMessaging.isAllowedCaller(caller) else { return ExitCode.denied }
        let messages = AsyncThrowingStream<Data, Error> { continuation in
            let thread = Thread {
                var reader = NativeMessaging.Reader()
                var chunk = [UInt8](repeating: 0, count: 64 * 1024)
                while true {
                    let n = Darwin.read(input, &chunk, chunk.count)
                    if n < 0, errno == EINTR { continue }
                    if n <= 0 { break }
                    do {
                        for message in try reader.feed(Data(chunk[0..<n])) { continuation.yield(message) }
                    } catch {
                        continuation.finish(throwing: error)
                        return
                    }
                }
                continuation.finish()
            }
            thread.name = "vsp native messaging"
            thread.start()
        }
        do {
            for try await message in messages {
                await receive(message)
                if lock.withLock({ lost }) { break }
            }
        } catch {
            return ExitCode.usage
        }
        lock.withLock { watching?.cancel() }
        return ExitCode.ok
    }

    /// One message from the extension.
    public func receive(_ message: Data) async {
        let request: Control.Request
        switch BrowserLink.incoming(message) {
        case .invalid(let response): write(BrowserLink.outgoing(response)); return
        case .request(let incoming): request = incoming
        }
        if let key = request.params.browser?.publicKey { lock.withLock { publicKey = key } }
        guard request.method == .browserWatch else {
            write(BrowserLink.outgoing(await send(request, over: transport)))
            return
        }
        // watch: checked by the app, answered with {}, then the state comes as events.
        var watch = request
        var params = request.params.browser ?? BrowserLink.Params()
        params.publicKey = params.publicKey ?? lock.withLock { publicKey }
        watch.params.browser = params
        let response = await send(watch, over: transport)
        write(BrowserLink.outgoing(response.error == nil ? Control.Response(id: response.id, result: Control.Result()) : response))
        if response.error == nil { startWatching() }
    }

    private func send(_ request: Control.Request, over transport: BrowserTransport) async -> Control.Response {
        do {
            return try await transport.send(request)
        } catch {
            lock.withLock { lost = true }
            let message = (error as? VSPError)?.message ?? error.localizedDescription
            return Control.Response(id: request.id, error: .init(.unavailable, message))
        }
    }

    private func startWatching() {
        lock.withLock {
            guard watching == nil else { return }
            let connection = transport.newConnection()
            watching = Task { [weak self] in await self?.watch(over: connection) }
        }
    }

    /// The state now, then each change, until the port or the app goes away.
    private func watch(over connection: BrowserTransport) async {
        var last: BrowserLink.State?
        var id = 1
        while !Task.isCancelled {
            let key = lock.withLock { publicKey }
            let request = Control.Request(id: id, method: .browserWatch,
                                          params: Control.Params(browser: BrowserLink.Params(publicKey: key, since: last)))
            id += 1
            let response = await send(request, over: connection)
            // The app went away, or browser extensions were turned off or this one unpaired.
            guard let state = response.result?.browser?.state else {
                if !Task.isCancelled { ended() }
                return
            }
            if state != last {
                last = state
                write(BrowserLink.event(state))
            }
        }
    }

    private func write(_ json: Data) {
        lock.withLock { writeRaw(NativeMessaging.frame(json)) }
    }
}
#endif
