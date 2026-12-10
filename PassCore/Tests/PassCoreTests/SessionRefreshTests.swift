import Foundation
import Testing
@testable import PassCore

/// The server swaps the refresh token on every refresh and ends the session if an old one comes back. So a refresh
/// whose caller is cancelled (a screen closing, say) must still save the new token.
@Suite(.serialized)
struct SessionRefreshTests {
    nonisolated final class Saved: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        var token: String? { lock.withLock { value } }
        func set(_ token: String?) { lock.withLock { value = token } }
    }

    nonisolated final class SlowServer: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let path = request.url?.path ?? ""
            let body = path == "/auth/refresh"
                ? #"{"access_token":"access-2","refresh_token":"refresh-2","expires_in":900}"#
                : #"{"revision":1,"full":true,"vaults":[],"items":[]}"#
            // The refresh answers slowly, so the caller is cancelled while it's on its way
            DispatchQueue.global().asyncAfter(deadline: .now() + (path == "/auth/refresh" ? 0.4 : 0)) { [self] in
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                                                     headerFields: ["Content-Type": "application/json"])!,
                                    cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
        }
        override func stopLoading() {}
    }

    @Test func aCancelledCallerStillSavesTheNewRefreshToken() async throws {
        let api = APIClient(baseURL: URL(string: "https://pass.test")!, cloudURL: URL(string: "https://cloud.test")!,
                            protocolClasses: [SlowServer.self])
        let saved = Saved()
        await api.configure(refreshToken: "refresh-1") { saved.set($0) }
        let caller = Task { try await api.sync(since: 0) }
        try await Task.sleep(for: .milliseconds(100))
        caller.cancel()
        _ = await caller.result
        try await Task.sleep(for: .milliseconds(700))
        #expect(saved.token == "refresh-2")
    }

    @Test func aCancelledRequestIsNotReportedAsOffline() async throws {
        let api = APIClient(baseURL: URL(string: "https://pass.test")!, cloudURL: URL(string: "https://cloud.test")!,
                            protocolClasses: [SlowServer.self])
        await api.configure(refreshToken: "refresh-1") { _ in }
        let caller = Task { try await api.signIn(cloudToken: "c", device: "Mac") }
        caller.cancel()
        let result = await caller.result
        if case .failure(let error) = result {
            #expect(!(error is APIClient.Failure), "got \(error)")
        }
    }
}

extension SessionRefreshTests {
    nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.withLock { n } }
        func add() { lock.withLock { n += 1 } }
    }

    @Test func requestsThatAllNeedARefreshShareOne() async throws {
        let api = APIClient(baseURL: URL(string: "https://pass.test")!, cloudURL: URL(string: "https://cloud.test")!,
                            protocolClasses: [SlowServer.self])
        let rotations = Counter()
        await api.configure(refreshToken: "refresh-1") { _ in rotations.add() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { _ = try await api.sync(since: 0) } }
            try await group.waitForAll()
        }
        #expect(rotations.value == 1)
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
