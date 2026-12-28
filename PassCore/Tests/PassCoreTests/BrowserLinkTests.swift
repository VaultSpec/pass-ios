#if os(macOS) // the vsp CLI, the importer's zip files and browser links are Mac-only
import CryptoKit
import Foundation
import Testing
@testable import PassCore

/// The browser extension ↔ app protocol (spec/browser-desktop.md), against spec/browser-unlock-vector.json, which
/// the extension's tests check too.
struct BrowserLinkTests {
    private static let vector: [String: Any] = {
        let url = URL(fileURLWithPath: hostPath(#filePath))
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "spec/browser-unlock-vector.json")
        let data = (try? Data(contentsOf: url)) ?? Data()
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }()

    private func bytes(_ key: String) throws -> Data {
        let text = try text(key)
        return try #require(Data(base64URL: text))
    }

    private func text(_ key: String) throws -> String { try #require(Self.vector[key] as? String) }

    @Test func pairingCode() throws {
        let key = try bytes("publicKey")
        #expect(BrowserLink.pairingCode(key) == (try text("pairingCode")))
        #expect(BrowserLink.displayedCode(key) == "WTH-55W")
        // Only the code's alphabet, never 0, 1, I or O.
        for _ in 0..<50 {
            let code = BrowserLink.pairingCode(Data.random(1216))
            #expect(code.count == 6 && code.allSatisfy { "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".contains($0) })
        }
    }

    @Test func vectorOpens() throws {
        let seed = try bytes("seed")
        let publicKey = try bytes("publicKey")
        let ciphertext = try bytes("ciphertext")
        let email = try text("email"), nonce = try text("nonce")
        let privateKey = try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil)
        #expect(privateKey.publicKey.rawRepresentation == publicKey)
        #expect(BrowserLink.publicKey(try text("publicKey")) == publicKey)
        #expect(ciphertext.count == 1120)

        let secret = try privateKey.decapsulate(ciphertext).withUnsafeBytes { Data($0) }
        #expect(secret == (try bytes("sharedSecret")))
        #expect(BrowserLink.aad(email: email, nonce: nonce) == (try text("aad")))

        let sealedJSON = try #require(Self.vector["sealed"])
        let sealed = try JSONDecoder().decode(VSP.Envelope.self, from: JSONSerialization.data(withJSONObject: sealedJSON))
        #expect(sealed.n == (try text("aesNonce")))
        let accountKey = try BrowserLink.open(ciphertext: ciphertext, sealed: sealed, seed: seed, email: email, nonce: nonce)
        #expect(accountKey == (try bytes("accountKey")))

        // Our seal of the same key with the vector's AES nonce gives the same envelope.
        let key = VSP.hkdf(secret, info: BrowserLink.unlockInfo)
        #expect(try VSP.seal(key, accountKey, aad: BrowserLink.aad(email: email, nonce: nonce), nonce: try bytes("aesNonce")) == sealed)

        // Bound to the account and the request.
        #expect(throws: (any Error).self) { try BrowserLink.open(ciphertext: ciphertext, sealed: sealed, seed: seed, email: "bob@example.com", nonce: nonce) }
        #expect(throws: (any Error).self) { try BrowserLink.open(ciphertext: ciphertext, sealed: sealed, seed: seed, email: email, nonce: "AAAAAAAAAAAAAAAAAAAAAA") }
    }

    /// CryptoKit's encapsulation can't be seeded, so: seal to a key, open with its seed.
    @Test func sealThenOpen() throws {
        let seed = Data.random(32)
        let publicKey = try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil).publicKey.rawRepresentation
        let accountKey = Data.random(32)
        let nonce = Data.random(16).base64URL
        let (ciphertext, sealed) = try BrowserLink.seal(accountKey: accountKey, to: publicKey, email: "alice@example.com", nonce: nonce)
        #expect(ciphertext.count == 1120)
        #expect(sealed.v == 1)
        #expect(try BrowserLink.open(ciphertext: ciphertext, sealed: sealed, seed: seed, email: "alice@example.com", nonce: nonce) == accountKey)
        // Another extension's key doesn't open it.
        #expect(throws: (any Error).self) {
            try BrowserLink.open(ciphertext: ciphertext, sealed: sealed, seed: Data.random(32), email: "alice@example.com", nonce: nonce)
        }
        #expect(BrowserLink.publicKey(Data.random(100).base64URL) == nil)
        #expect(BrowserLink.publicKey("not base64!") == nil)
    }

    // MARK: Messages

    @Test func extensionMessagesBecomeControlRequests() throws {
        let json = #"{"id":7,"method":"unlock","params":{"publicKey":"AAAA","email":"a@b.c","nonce":"Tk9OQ0U","browser":"Chrome","since":{"signedIn":true,"unlocked":true,"email":null}}}"#
        guard case .request(let request) = BrowserLink.incoming(Data(json.utf8)) else { Issue.record("not a request"); return }
        #expect(request.id == 7 && request.method == .browserUnlock)
        #expect(request.params.browser == BrowserLink.Params(browser: "Chrome", publicKey: "AAAA", email: "a@b.c", nonce: "Tk9OQ0U"))

        // Over the control socket (snake case) and back.
        let line = try Control.encode(request)
        #expect(String(decoding: line, as: UTF8.self).contains(#""public_key":"AAAA""#))
        let decoded = try Control.decode(Control.Request.self, from: line)
        #expect(decoded.method == .browserUnlock && decoded.params == request.params)

        for (name, method) in BrowserLink.methods {
            guard case .request(let r) = BrowserLink.incoming(Data(#"{"id":1,"method":"\#(name)"}"#.utf8)) else { Issue.record(Comment(rawValue: name)); continue }
            #expect(r.method == method && method.isBrowser)
        }
        // Nothing else gets through, not even a control method's name.
        for bad in [#"{"id":3,"method":"resolve","params":{}}"#, #"{"id":3,"method":"browser_unlock"}"#, #"{"id":3}"#, "nonsense"] {
            guard case .invalid(let response) = BrowserLink.incoming(Data(bad.utf8)) else { Issue.record(Comment(rawValue: bad)); continue }
            #expect(response.error?.code == .invalid)
        }
    }

    @Test func responsesAsTheExtensionReadsThem() throws {
        func object(_ data: Data) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]) }
        let state = BrowserLink.State(signedIn: false, unlocked: false, email: nil)
        let hello = try object(BrowserLink.outgoing(Control.Response(id: 4, result: Control.Result(browser:
            BrowserLink.Result(app: "VaultSpec Pass", version: "1.1", paired: false, state: state)))))
        #expect(hello["id"] as? Int == 4)
        let result = try #require(hello["result"] as? [String: Any])
        #expect(result["app"] as? String == "VaultSpec Pass" && result["paired"] as? Bool == false)
        let encodedState = try #require(result["state"] as? [String: Any])
        #expect(encodedState["signedIn"] as? Bool == false)
        #expect(encodedState.keys.contains("email") && encodedState["email"] is NSNull)

        let empty = try object(BrowserLink.outgoing(Control.Response(id: 5, result: Control.Result())))
        #expect((empty["result"] as? [String: Any])?.isEmpty == true)

        let failure = try object(BrowserLink.outgoing(Control.Response(id: 6, error: .init(.otherAccount, "Another account."))))
        #expect((failure["error"] as? [String: Any])?["code"] as? String == "other_account")
        #expect(failure["result"] == nil)

        let event = try object(BrowserLink.event(BrowserLink.State(signedIn: true, unlocked: true, email: "a@b.c")))
        #expect(event["event"] as? String == "state")
        #expect((event["state"] as? [String: Any])?["unlocked"] as? Bool == true)
    }

    // MARK: Who may ask what

    @Test func browserConnectionsAreKeptApart() throws {
        var connections = Control.Connections()
        let browser = UUID(), terminal = UUID(), agent = UUID(), fresh = UUID()

        try connections.admit(.browserHello, on: browser)
        try connections.admit(.browserUnlock, on: browser)
        #expect(throws: Control.Failure.self) { try connections.admit(.resolve, on: browser) }
        #expect(throws: Control.Failure.self) { try connections.admit(.agentHello, on: browser) }
        #expect(throws: Control.Failure.self) { try connections.admit(.agentResolve, on: browser) }

        try connections.admit(.status, on: terminal)
        #expect(throws: Control.Failure.self) { try connections.admit(.browserUnlock, on: terminal) }
        #expect(throws: Control.Failure.self) { try connections.admit(.agentHello, on: terminal) }

        try connections.admit(.agentHello, on: agent)
        try connections.admit(.agentResolve, on: agent)
        #expect(throws: Control.Failure.self) { try connections.admit(.browserStatus, on: agent) }
        #expect(throws: Control.Failure.self) { try connections.admit(.resolve, on: agent) }

        // Agent requests need agentHello first.
        #expect(throws: Control.Failure.self) { try connections.admit(.agentResolve, on: fresh) }
        #expect(connections.kind(of: fresh) == nil)

        connections.remove(browser)
        #expect(connections.kind(of: browser) == nil)
    }

    // MARK: Host manifests

    @Test func hostManifestsOnlyForInstalledBrowsers() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "manifests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appending(path: "Google/Chrome"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appending(path: "Mozilla"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appending(path: "Arc/User Data"), withIntermediateDirectories: true)

        let manifests = HostManifests(applicationSupport: folder, hostPath: "/Applications/VaultSpec Pass.app/Contents/MacOS/vsp")
        #expect(try manifests.install() == ["Chrome", "Arc", "Firefox"])
        #expect(manifests.installed == ["Chrome", "Arc", "Firefox"])
        #expect(!fm.fileExists(atPath: folder.appending(path: "Microsoft Edge").path))

        let chrome = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "Google/Chrome/NativeMessagingHosts/me.vaultspec.pass.json"))) as? [String: Any])
        #expect(chrome["name"] as? String == "me.vaultspec.pass")
        #expect(chrome["type"] as? String == "stdio")
        #expect(chrome["path"] as? String == "/Applications/VaultSpec Pass.app/Contents/MacOS/vsp")
        #expect(chrome["allowed_origins"] as? [String] == ["chrome-extension://ehnikmlkfjjnhpdpcgdbpeljepoolkai/"])
        #expect(chrome["allowed_extensions"] == nil)

        let firefox = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "Mozilla/NativeMessagingHosts/me.vaultspec.pass.json"))) as? [String: Any])
        #expect(firefox["allowed_extensions"] as? [String] == ["pass@vaultspec.me"])
        #expect(firefox["allowed_origins"] == nil)

        manifests.remove()
        #expect(manifests.installed.isEmpty)
        #expect(fm.fileExists(atPath: folder.appending(path: "Google/Chrome").path))
    }
}
#endif
