import CryptoKit
import Foundation
import Testing
@testable import PassCore

struct VaultHealthTests {
    private func item(_ id: String, _ type: ItemType, _ values: [String: String]) -> Item {
        var p = ItemPayload(type: type)
        p.title = id
        for (key, value) in values { p.setText(key, value) }
        return Item(id: id, vaultID: "v", version: 1, payload: p)
    }

    @Test func findsWeakReusedAndExpiring() {
        let now = VaultHealth.date("2026-12-01")!
        let items = [item("a", .login, ["password": "abc"]), item("b", .login, ["password": "kT9#vQ2!mZ7@xL4$w"]),
                     item("c", .wifi, ["password": "kT9#vQ2!mZ7@xL4$w"]), item("d", .login, [:]), item("e", .login, [:]),
                     item("soon", .apiCredential, ["expires": "2026-12-31"]), item("past", .apiCredential, ["expires": "2026-01-01"]),
                     item("later", .apiCredential, ["expires": "2027-01-01"]), item("odd", .apiCredential, ["expires": "12/2026"])]
        let health = VaultHealth(items, now: now)
        #expect(health.weak == ["a"] && health.reused == [["b", "c"]])
        #expect(health.expiring.map(\.id) == ["past", "soon"])
        #expect(health.count == 5)
        #expect(VaultHealth.date("2026-13-01") == nil && VaultHealth.date("") == nil)
    }

    /// Only five characters of a hash ever leave.
    @Test func theBreachCheckSendsOnlyAPrefix() async throws {
        let secret = "correct horse"
        let hash = Insecure.SHA1.hash(data: Data(secret.utf8)).map { String(format: "%02X", $0) }.joined()
        let sent = Sent()
        let found = try await BreachCheck.run([item("hit", .login, ["password": secret]), item("miss", .login, ["password": "padding!"]),
                                               item("key", .apiCredential, ["credential": secret])], fetch: { request in
            sent.add(request)
            let pad = Insecure.SHA1.hash(data: Data("padding!".utf8)).map { String(format: "%02X", $0) }.joined().dropFirst(5)
            let body = "0018A45C4D1DEF81644B54AB7F969B88D65:1\r\n\(hash.dropFirst(5)):42\r\n\(pad):0\r\n"
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        #expect(found == ["hit": 42], "a padding line isn't a breach")
        #expect(sent.all.count == 2)
        for request in sent.all {
            #expect(request.url!.path.split(separator: "/").last!.count == 5 && request.url!.query == nil && request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Add-Padding") == "true" && request.url!.scheme == "https")
            #expect(!request.url!.absoluteString.contains(hash.dropFirst(5)))
        }
        await #expect(throws: BreachCheck.Failure.self) {
            try await BreachCheck.run([item("x", .login, ["password": "p"])], fetch: { r in
                (Data(), HTTPURLResponse(url: r.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!)
            })
        }
    }
}

private nonisolated final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    func add(_ r: URLRequest) { lock.withLock { requests.append(r) } }
    var all: [URLRequest] { lock.withLock { requests } }
}
