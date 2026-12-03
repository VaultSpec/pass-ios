import CryptoKit
import Foundation

/// How the browser extension talks to the app on this computer, as in the extension's `docs/desktop-app.md`:
/// it pairs once (the user compares a code), then asks the app to unlock it, and hears when the app locks.
/// Chrome-family browsers and Firefox reach the app through `vsp` as a native-messaging host; Safari through its
/// extension's handler. Both speak the same JSON, which this turns into control requests (`browser_*`) and back.
public nonisolated enum BrowserLink {
    /// The native-messaging host name, in the host manifests.
    public static let hostName = "me.vaultspec.pass"
    /// Firefox's add-on ID.
    public static let firefoxExtensionID = "pass@vaultspec.me"
    /// Development builds of the Chrome-family extension, pinned by the `key` in the extension's manifest.
    public static let developmentOrigin = "chrome-extension://ehnikmlkfjjnhpdpcgdbpeljepoolkai/"
    /// The stores' builds, once they're published.
    public static let storeOrigins: [String] = []
    public static var chromeOrigins: [String] { [developmentOrigin] + storeOrigins }
    /// The Safari handler's socket, in the App Group container.
    public static let safariSocketName = "browser.sock"

    // MARK: Messages

    /// The app's account and lock state.
    public struct State: Codable, Sendable, Equatable {
        public var signedIn: Bool
        public var unlocked: Bool
        public var email: String?

        public init(signedIn: Bool, unlocked: Bool, email: String?) {
            self.signedIn = signedIn; self.unlocked = unlocked; self.email = email
        }

        enum CodingKeys: String, CodingKey { case signedIn, unlocked, email }

        // `email` is null, not missing, when signed out.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(signedIn, forKey: .signedIn)
            try c.encode(unlocked, forKey: .unlocked)
            try c.encode(email, forKey: .email)
        }
    }

    public struct Params: Codable, Sendable, Equatable {
        /// The browser's display name, "Chrome".
        public var browser: String?
        /// The extension's X-Wing public key, base64url.
        public var publicKey: String?
        /// The extension's account, lowercased.
        public var email: String?
        /// 16 random bytes, base64url: binds an unlock answer to one request.
        public var nonce: String?
        /// For browser_watch only (between vsp and the app): answer once the state differs from this.
        public var since: State?

        public init(browser: String? = nil, publicKey: String? = nil, email: String? = nil, nonce: String? = nil, since: State? = nil) {
            self.browser = browser; self.publicKey = publicKey; self.email = email; self.nonce = nonce; self.since = since
        }
    }

    public struct Result: Codable, Sendable, Equatable {
        public var app: String?
        public var version: String?
        public var paired: Bool?
        public var state: State?
        public var email: String?
        /// The X-Wing encapsulation, base64url (1120 bytes).
        public var ciphertext: String?
        public var sealed: VSP.Envelope?

        public init(app: String? = nil, version: String? = nil, paired: Bool? = nil, state: State? = nil,
                    email: String? = nil, ciphertext: String? = nil, sealed: VSP.Envelope? = nil) {
            self.app = app; self.version = version; self.paired = paired; self.state = state
            self.email = email; self.ciphertext = ciphertext; self.sealed = sealed
        }
    }

    /// The extension's method names.
    public static let methods: [String: Control.Method] = [
        "hello": .browserHello, "pair": .browserPair, "unlock": .browserUnlock,
        "status": .browserStatus, "watch": .browserWatch, "unpair": .browserUnpair,
    ]

    public enum Incoming: Sendable {
        case request(Control.Request)
        /// Couldn't be read, or isn't one of the extension's methods: answer this.
        case invalid(Control.Response)
    }

    private struct Message: Decodable {
        var id: Int?
        var method: String?
        var params: Params?
    }

    /// One message from the extension, as a control request.
    public static func incoming(_ json: Data) -> Incoming {
        guard let message = try? JSONDecoder().decode(Message.self, from: json) else {
            let id = (try? JSONSerialization.jsonObject(with: json) as? [String: Any])?["id"] as? Int ?? 0
            return .invalid(Control.Response(id: id, error: .init(.invalid, "That request couldn't be read.")))
        }
        let id = message.id ?? 0
        guard let name = message.method, let method = methods[name] else {
            return .invalid(Control.Response(id: id, error: .init(.invalid, "Unknown method “\(message.method ?? "")”.")))
        }
        var params = message.params ?? Params()
        params.since = nil // Only vsp's long poll sets it.
        return .request(Control.Request(id: id, method: method, params: Control.Params(browser: params)))
    }

    private struct Outgoing: Encodable {
        var id: Int
        var result: Result?
        var error: Control.Failure?
    }

    /// A control response, as the extension reads it.
    public static func outgoing(_ response: Control.Response) -> Data {
        let message = response.error.map { Outgoing(id: response.id, error: $0) }
            ?? Outgoing(id: response.id, result: response.result?.browser ?? Result())
        return (try? encoder.encode(message)) ?? Data(#"{"id":\#(response.id),"error":{"code":"failed","message":""}}"#.utf8)
    }

    private struct Event: Encodable {
        var event = "state"
        var state: State
    }

    /// `{"event":"state","state":…}`, after `watch`.
    public static func event(_ state: State) -> Data {
        (try? encoder.encode(Event(state: state))) ?? Data()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    // MARK: Pairing code

    private static let codeAlphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    /// SHA-256("vsp:v1:browser-pair:" ‖ publicKey), first 30 bits, 5 bits a character: "WTH55W".
    public static func pairingCode(_ publicKey: Data) -> String {
        let digest = Array(SHA256.hash(data: Data("vsp:v1:browser-pair:".utf8) + publicKey))
        let bits = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } >> 2
        return String((0..<6).map { codeAlphabet[Int(bits >> UInt32(25 - 5 * $0) & 31)] })
    }

    /// As both sides show it: "WTH-55W".
    public static func displayedCode(_ publicKey: Data) -> String {
        let code = pairingCode(publicKey)
        return "\(code.prefix(3))-\(code.suffix(3))"
    }

    // MARK: Unlock sealing

    public static let unlockInfo = "vsp:v1:browser-unlock"

    public static func aad(email: String, nonce: String) -> String { "\(unlockInfo):\(email):\(nonce)" }

    /// A public key the extension sent, if it is one.
    public static func publicKey(_ text: String?) -> Data? {
        guard let text, let data = Data(base64URL: text),
              (try? XWingMLKEM768X25519.PublicKey(rawRepresentation: data)) != nil else { return nil }
        return data
    }

    /// The account key for the paired extension: X-Wing to its key, HKDF, then a VSP envelope bound to the account
    /// and the request's nonce. Only the extension holding the private key can open it.
    public static func seal(accountKey: Data, to publicKey: Data, email: String, nonce: String) throws -> (ciphertext: Data, sealed: VSP.Envelope) {
        let encapsulation = try XWingMLKEM768X25519.PublicKey(rawRepresentation: publicKey).encapsulate()
        let key = VSP.hkdf(encapsulation.sharedSecret.withUnsafeBytes { Data($0) }, info: unlockInfo)
        let sealed = try VSP.seal(key, accountKey, aad: aad(email: email, nonce: nonce))
        return (encapsulation.encapsulated, sealed)
    }

    /// What the extension does with the answer, given its X-Wing seed.
    public static func open(ciphertext: Data, sealed: VSP.Envelope, seed: Data, email: String, nonce: String) throws -> Data {
        let secret = try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil).decapsulate(ciphertext)
        let key = VSP.hkdf(secret.withUnsafeBytes { Data($0) }, info: unlockInfo)
        return try VSP.open(key, sealed, aad: aad(email: email, nonce: nonce))
    }
}
