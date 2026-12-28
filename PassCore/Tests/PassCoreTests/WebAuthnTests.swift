import CryptoKit
import Foundation
import Testing
@testable import PassCore

/// Passkey bytes against `passkeys` in spec/test-vectors.json.
struct WebAuthnTests {
    private static let vectors: [String: Any] = {
        let url = URL(fileURLWithPath: hostPath(#filePath)).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "spec/test-vectors.json")
        let all = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return all["passkeys"] as! [String: Any]
    }()

    private func hex(_ v: Any?) throws -> Data { try #require(Data(hex: v as? String ?? "")) }
    private func b64(_ v: Any?) throws -> Data { try #require(Data(base64URL: v as? String ?? "")) }

    @Test func aaguid() throws {
        #expect(WebAuthn.aaguid.hex == Self.vectors["aaguid"] as? String)
        #expect(withUnsafeBytes(of: WebAuthn.aaguidUUID.uuid) { Data($0) } == WebAuthn.aaguid)
    }

    @Test func passkeyVectors() throws {
        let list = try #require(Self.vectors["vectors"] as? [[String: Any]])
        #expect(list.count == 2)
        for v in list {
            let pkcs8 = try b64(v["private_key"])
            let credentialID = try b64(v["credential_id"])
            let rpID = try #require(v["rp_id"] as? String)
            let key = try WebAuthn.privateKey(pkcs8)
            #expect(key.publicKey.rawRepresentation == (try hex(v["public_x"])) + (try hex(v["public_y"])))
            #expect(WebAuthn.cosePublicKey(key.publicKey).hex == v["cose_public_key"] as? String)
            #expect(key.publicKey.derRepresentation.hex == v["spki_public_key"] as? String)
            let reg = WebAuthn.registrationAuthData(rpID: rpID, credentialID: credentialID, publicKey: key.publicKey)
            #expect(reg.hex == v["registration_auth_data"] as? String)
            #expect(WebAuthn.attestationObject(authData: reg).hex == v["attestation_object"] as? String)
            let assertion = WebAuthn.assertionAuthData(rpID: rpID)
            #expect(assertion.hex == v["assertion_auth_data"] as? String)
            let cdh = try hex(v["client_data_hash"])
            #expect(WebAuthn.verify(key.publicKey, authData: assertion, clientDataHash: cdh, signature: try hex(v["signature"])))
            let mine = try WebAuthn.sign(key, authData: assertion, clientDataHash: cdh)
            #expect(WebAuthn.verify(key.publicKey, authData: assertion, clientDataHash: cdh, signature: mine))
            #expect(!WebAuthn.verify(key.publicKey, authData: assertion, clientDataHash: Data(count: 32), signature: mine))
        }
    }

    @Test func newKeysRoundTrip() throws {
        let pkcs8 = WebAuthn.newPrivateKey()
        let key = try WebAuthn.privateKey(pkcs8)
        #expect(key.derRepresentation == pkcs8)
    }

    @Test func oneTimeCodeHelpers() {
        #expect(OneTimeCode.problem("otpauth://hotp/x?secret=JBSWY3DPEHPK3PXP") != nil)
        #expect(OneTimeCode.problem("otpauth-migration://offline?data=x") != nil)
        #expect(OneTimeCode.problem("JBSW Y3DP EHPK 3PXP") == nil)
        let label = OneTimeCode.label(of: "otpauth://totp/ACME%20Co:alex@acme.com?secret=JBSWY3DPEHPK3PXP&issuer=ACME%20Co")
        #expect(label.issuer == "ACME Co" && label.account == "alex@acme.com")
        var p = ItemPayload(type: .oneTimeCode)
        p.setText("issuer", "GitHub")
        p.totp = "JBSWY3DPEHPK3PXP"
        #expect(p.displayTitle == "GitHub")
        #expect(p.oneTimeCodes.count == 1)
    }
}
