#if os(macOS) // the vsp CLI, the importer's zip files and browser links are Mac-only
import Foundation
import Testing
@testable import PassCore
@testable import VSPCLI

/// vsp as the browser extension's native-messaging host.
struct NativeMessagingTests {
    @Test func framing() throws {
        let json = Data(#"{"id":1,"method":"hello"}"#.utf8)
        let framed = NativeMessaging.frame(json)
        #expect(framed.prefix(4) == Data([UInt8(json.count), 0, 0, 0]))
        #expect(framed.dropFirst(4) == json)

        // Messages split anywhere, and several in one read.
        var reader = NativeMessaging.Reader()
        let two = framed + NativeMessaging.frame(Data("{}".utf8))
        #expect(try reader.feed(two.prefix(2)).isEmpty)
        #expect(try reader.feed(two.dropFirst(2).prefix(10)).isEmpty)
        #expect(try reader.feed(Data(two.dropFirst(12))) == [json, Data("{}".utf8)])

        // A longer length uses every byte, little-endian.
        let big = Data(repeating: 0x20, count: 70_000)
        #expect(NativeMessaging.frame(big).prefix(4) == Data([0x70, 0x11, 0x01, 0x00]))
        var reader2 = NativeMessaging.Reader()
        #expect(try reader2.feed(NativeMessaging.frame(big)) == [big])

        var reader3 = NativeMessaging.Reader()
        #expect(throws: NativeMessaging.Reader.Failure.self) { try reader3.feed(Data([0xFF, 0xFF, 0xFF, 0x7F])) }
    }

    @Test func recognisesBrowsers() {
        #expect(NativeMessaging.isInvocation(["chrome-extension://ehnikmlkfjjnhpdpcgdbpeljepoolkai/"]))
        #expect(NativeMessaging.isAllowedCaller(["chrome-extension://ehnikmlkfjjnhpdpcgdbpeljepoolkai/"]))
        #expect(NativeMessaging.isInvocation(["chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"]))
        #expect(!NativeMessaging.isAllowedCaller(["chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"]))
        let firefox = ["/Users/a/Library/Application Support/Mozilla/NativeMessagingHosts/me.vaultspec.pass.json", "pass@vaultspec.me"]
        #expect(NativeMessaging.isInvocation(firefox) && NativeMessaging.isAllowedCaller(firefox))
        #expect(!NativeMessaging.isInvocation(["status"]))
        #expect(!NativeMessaging.isInvocation(["read", "pass@vaultspec.me"]))
        #expect(!NativeMessaging.isInvocation([]))
    }

    @Test func passesRequestsAndPushesState() async throws {
        let app = FakeApp()
        let out = Output()
        let host = NativeHost(transport: app, caller: ["chrome-extension://ehnikmlkfjjnhpdpcgdbpeljepoolkai/"],
                              write: { out.add($0) }, ended: { out.end() })

        await host.receive(Data(#"{"id":1,"method":"hello","params":{"browser":"Chrome","publicKey":"KEY"}}"#.utf8))
        await host.receive(Data(#"{"id":2,"method":"unlock","params":{"publicKey":"KEY","email":"a@b.c","nonce":"N"}}"#.utf8))
        await host.receive(Data(#"{"id":3,"method":"nope"}"#.utf8))
        let first = try out.messages()
        #expect(first.count == 3)
        #expect(first[0]["id"] as? Int == 1 && (first[0]["result"] as? [String: Any])?["app"] as? String == "VaultSpec Pass")
        #expect((first[1]["error"] as? [String: Any])?["code"] as? String == "declined")
        #expect((first[2]["error"] as? [String: Any])?["code"] as? String == "invalid")
        #expect(app.methods.prefix(2) == [.browserHello, .browserUnlock])

        // watch: {} then the state now, then each change.
        await host.receive(Data(#"{"id":4,"method":"watch"}"#.utf8))
        try await out.wait(for: 5)
        app.lockApp()
        try await out.wait(for: 6)
        let all = try out.messages()
        #expect((all[3]["result"] as? [String: Any])?.isEmpty == true)
        #expect(all[4]["event"] as? String == "state" && (all[4]["state"] as? [String: Any])?["unlocked"] as? Bool == true)
        #expect(all[5]["event"] as? String == "state" && (all[5]["state"] as? [String: Any])?["unlocked"] as? Bool == false)
        // The watch passes the extension's key, so unpairing ends it.
        #expect(app.watchKeys.allSatisfy { $0 == "KEY" })
        app.unpair()
        try await out.waitForEnd()
    }
}

/// Answers like the app, without one.
private final class FakeApp: BrowserTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var state = BrowserLink.State(signedIn: true, unlocked: true, email: "a@b.c")
    private var paired = true
    private var changed: [CheckedContinuation<Void, Never>] = []
    private(set) var methods: [Control.Method] = []
    private(set) var watchKeys: [String?] = []

    func newConnection() -> BrowserTransport { self }

    func lockApp() { lock.withLock { state.unlocked = false }; wake() }
    func unpair() { lock.withLock { paired = false }; wake() }

    private func wake() {
        let waiting = lock.withLock { defer { changed = [] }; return changed }
        waiting.forEach { $0.resume() }
    }

    func send(_ request: Control.Request) async throws -> Control.Response {
        lock.withLock { methods.append(request.method) }
        let params = request.params.browser ?? BrowserLink.Params()
        switch request.method {
        case .browserHello:
            return Control.Response(id: request.id, result: Control.Result(browser:
                BrowserLink.Result(app: "VaultSpec Pass", version: "1", paired: true, state: lock.withLock { state })))
        case .browserWatch:
            lock.withLock { watchKeys.append(params.publicKey) }
            if let since = params.since, since == lock.withLock({ state }), lock.withLock({ paired }) {
                await withCheckedContinuation { c in lock.withLock { changed.append(c) } }
            }
            guard lock.withLock({ paired }) else { return Control.Response(id: request.id, error: .init(.notPaired, "Unpaired.")) }
            return Control.Response(id: request.id, result: Control.Result(browser: BrowserLink.Result(state: lock.withLock { state })))
        default:
            return Control.Response(id: request.id, error: .init(.declined, "Not unlocked."))
        }
    }
}

private final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var ended = false

    func add(_ bytes: Data) { lock.withLock { data.append(bytes) } }
    func end() { lock.withLock { ended = true } }

    func messages() throws -> [[String: Any]] {
        var reader = NativeMessaging.Reader()
        return try reader.feed(lock.withLock { data }).map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
    }

    func wait(for count: Int) async throws {
        for _ in 0..<200 where try messages().count < count { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try messages().count == count)
    }

    func waitForEnd() async throws {
        for _ in 0..<200 where !lock.withLock({ ended }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(lock.withLock { ended })
    }
}
#endif
