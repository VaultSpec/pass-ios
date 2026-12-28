import CryptoKit
import Foundation
import Testing
@testable import PassCore
import VaultSpecPassCore

/// Passkeys through pass-core (its own tests check every byte against `passkeys` in spec/test-vectors.json): keys
/// CryptoKit made before the move still sign, and keys the core makes are ones CryptoKit reads.
struct PasskeyTests {
    private static let vectors: [String: Any] = {
        let url = URL(fileURLWithPath: hostPath(#filePath)).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "spec/test-vectors.json")
        let all = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return all["passkeys"] as! [String: Any]
    }()

    private func hex(_ v: Any?) throws -> Data { try #require(Data(hex: v as? String ?? "")) }
    private func b64(_ v: Any?) throws -> Data { try #require(Data(base64URL: v as? String ?? "")) }

    @Test func storedKeysStillSign() throws {
        let list = try #require(Self.vectors["vectors"] as? [[String: Any]])
        #expect(list.count == 2)
        for v in list {
            let pkcs8 = try b64(v["private_key"])
            let rpID = try #require(v["rp_id"] as? String)
            let key = Passkey(credentialID: try b64(v["credential_id"]), rpID: rpID, rpName: "", userHandle: Data([1, 2, 3]),
                              userName: "alex", userDisplayName: "", privateKey: pkcs8)
            let cdh = try hex(v["client_data_hash"])
            let a = try PassStore.assert(key, clientDataHash: cdh)
            #expect(a.authenticatorData.hex == v["assertion_auth_data"] as? String)
            #expect(a.credentialID == (try b64(v["credential_id"])))
            #expect(a.userHandle == Data([1, 2, 3]))
            let publicKey = try P256.Signing.PrivateKey(derRepresentation: pkcs8).publicKey
            let sig = try P256.Signing.ECDSASignature(derRepresentation: a.signature)
            #expect(publicKey.isValidSignature(sig, for: a.authenticatorData + cdh))
            #expect(!publicKey.isValidSignature(sig, for: a.authenticatorData + Data(count: 32)))
        }
    }

    @Test func newKeysAreCryptoKitKeys() throws {
        let made = passkeyNew(rpId: "example.com")
        let key = try P256.Signing.PrivateKey(derRepresentation: made.privateKey)
        #expect(key.derRepresentation == made.privateKey)
        #expect(made.credentialId.count == 16)
        // The attestation carries this key's public half
        let raw = key.publicKey.rawRepresentation
        #expect(made.attestationObject.range(of: raw.prefix(32)) != nil && made.attestationObject.range(of: raw.suffix(32)) != nil)
    }

    @Test func damagedKeysFail() {
        let key = Passkey(credentialID: Data([1]), rpID: "example.com", rpName: "", userHandle: Data([1]), userName: "",
                          userDisplayName: "", privateKey: Data([1, 2, 3]))
        #expect(throws: (any Error).self) { try PassStore.assert(key, clientDataHash: Data(count: 32)) }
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
