import Foundation
import Network
import Testing
@testable import PassCore

/// The server swaps the refresh token on every refresh and ends the session if an old one comes back. So a refresh
/// whose caller is cancelled (a screen closing, say) must still save the new token, and the iPhone app and its
/// AutoFill extension, which share the session, must never both spend the same one.
@Suite(.serialized)
struct SessionRefreshTests {
    nonisolated final class Saved: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        init(_ token: String? = nil) { value = token }
        var token: String? { lock.withLock { value } }
        func set(_ token: String?) { lock.withLock { value = token } }
    }

    nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.withLock { n } }
        func add() { lock.withLock { n += 1 } }
    }

    /// A Pass API on localhost, the way the real one treats refresh tokens: each works once, and one that comes back
    /// ends the session. Refreshes answer slowly, so callers can be cancelled while one is on its way.
    nonisolated final class Server: @unchecked Sendable {
        private let listener: NWListener
        private let lock = NSLock()
        private var current = 1
        private var ended = false
        let refreshes = Counter()
        private(set) var url = URL(string: "http://127.0.0.1")!

        init() throws {
            listener = try NWListener(using: .tcp, on: .any)
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.newConnectionHandler = { [self] connection in
                connection.start(queue: .global())
                receive(connection, Data())
            }
            listener.start(queue: .global())
            ready.wait()
            url = URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
        }

        deinit { listener.cancel() }

        var sessionEnded: Bool { lock.withLock { ended } }
        var refreshToken: String { lock.withLock { "r\(current)" } }

        private func receive(_ connection: NWConnection, _ so: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, done, _ in
                let all = so + (data ?? Data())
                guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                    if !done { receive(connection, all) }
                    return
                }
                let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
                let length = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                let body = all[end.upperBound...]
                guard body.count >= length else { return receive(connection, all) }
                answer(connection, head: head, body: Data(body.prefix(length)))
            }
        }

        private func answer(_ connection: NWConnection, head: String, body: Data) {
            let line = head.split(separator: "\r\n").first.map(String.init) ?? ""
            let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let auth = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("authorization:") }.map(String.init) ?? ""
            var delay = 0.0
            let (status, json): (Int, String)
            if path == "/auth/refresh" {
                refreshes.add()
                delay = 0.4
                let sent = (try? JSONSerialization.jsonObject(with: body) as? [String: String])?["refresh_token"] ?? ""
                (status, json) = lock.withLock {
                    guard !ended, sent == "r\(current)" else {
                        ended = true
                        return (401, #"{"error":"unauthorized","message":"refresh token used twice"}"#)
                    }
                    current += 1
                    return (200, #"{"access_token":"a\#(current)","refresh_token":"r\#(current)","expires_in":900}"#)
                }
            } else if path == "/auth/cloud" {
                (status, json) = (200, #"{"status":"setup_required","email":"a@example.com"}"#)
            } else if auth.contains("Bearer a"), !sessionEnded {
                (status, json) = (200, #"{"revision":1,"full":true,"vaults":[],"items":[]}"#)
            } else {
                (status, json) = (401, #"{"error":"unauthorized","message":"no"}"#)
            }
            let response = "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(json.utf8.count)\r\n"
                + "Connection: close\r\n\r\n" + json
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    private func client(_ server: Server) -> APIClient {
        APIClient(baseURL: server.url, cloudURL: server.url)
    }

    @Test func aCancelledCallerStillSavesTheNewRefreshToken() async throws {
        let server = try Server(), api = client(server)
        let saved = Saved()
        await api.configure(refreshToken: "r1") { saved.set($0) }
        let caller = Task { try await api.sync(since: 0) }
        try await Task.sleep(for: .milliseconds(100))
        caller.cancel()
        _ = await caller.result
        try await Task.sleep(for: .milliseconds(700))
        #expect(saved.token == "r2")
    }

    @Test func aCancelledRequestIsNotReportedAsOffline() async throws {
        let server = try Server(), api = client(server)
        await api.configure(refreshToken: "r1") { _ in }
        let caller = Task { try await api.signIn(cloudToken: "c", device: "Mac") }
        caller.cancel()
        let result = await caller.result
        if case .failure(let error) = result {
            #expect(!(error is APIClient.Failure), "got \(error)")
        }
    }

    @Test func requestsThatAllNeedARefreshShareOne() async throws {
        let server = try Server(), api = client(server)
        let rotations = Counter()
        await api.configure(refreshToken: "r1") { _ in rotations.add() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { _ = try await api.sync(since: 0) } }
            try await group.waitForAll()
        }
        #expect(rotations.value == 1)
        #expect(server.refreshes.value == 1)
    }

    /// Two clients stand for the app and its AutoFill extension: the token one saves is the one the other spends.
    @Test func theAppSpendsTheTokenItsExtensionSaved() async throws {
        let server = try Server()
        let keychain = Saved("r1")
        let app = client(server), autofill = client(server)
        for api in [app, autofill] {
            await api.configure(refreshToken: "r1", saved: { keychain.token }) { keychain.set($0) }
        }
        _ = try await autofill.sync(since: 0)
        #expect(keychain.token == "r2")
        _ = try await app.sync(since: 0)
        #expect(!server.sessionEnded)
        #expect(keychain.token == "r3")
        #expect(keychain.token == server.refreshToken)
    }

    @Test func aRefreshTheServerRefusesSignsOut() async throws {
        let server = try Server(), api = client(server)
        let saved = Saved("old")
        await api.configure(refreshToken: "old") { saved.set($0) }
        await #expect(throws: APIClient.Failure.self) { try await api.sync(since: 0) }
        #expect(saved.token == nil)
        #expect(await !api.hasSession)
    }

    @Test func theSessionLockLetsSeveralWaitersThroughInTurn() async throws {
        let entered = Counter(), left = Counter(), overlaps = Counter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    try await Shared.withLock("test-lock") {
                        entered.add()
                        if entered.value - left.value > 1 { overlaps.add() }
                        try await Task.sleep(for: .milliseconds(5))
                        left.add()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(overlaps.value == 0)
        #expect(entered.value == 32)
    }
}
