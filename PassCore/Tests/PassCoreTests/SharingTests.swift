import Foundation
import Testing
@testable import PassCore

/// Sharing a vault (business plan B1): checking people's keys, grant signatures, and both item formats in sync.
struct SharingTests {
    private struct Someone {
        let id = UUID().uuidString.lowercased()
        let keys = VSP.PrivateKeys(xwing: .random(32), ed25519: .random(32), mldsa65: .random(32))
        var pub: VSP.PublicKeys { try! keys.publicKeys() }

        func found(keyVersion: Int = 1, signedBy signer: VSP.PrivateKeys? = nil) throws -> APIClient.UserKeys {
            let json: [String: Any] = [
                "user_id": id, "email": "bob@example.com", "key_version": keyVersion,
                "public_keys": try JSONSerialization.jsonObject(with: JSONEncoder().encode(pub)),
                "public_keys_signature": try JSONSerialization.jsonObject(with: JSONEncoder().encode(
                    VSP.sign(signer ?? keys, VSP.bundleMessage(pub)))),
            ]
            return try JSONDecoder().decode(APIClient.UserKeys.self, from: JSONSerialization.data(withJSONObject: json))
        }
    }

    @Test func peopleAreCheckedAndRemembered() throws {
        let alice = Someone(), bob = Someone()
        let first = try Sharing.person(try bob.found(), pins: [:])
        #expect(first.keyStatus == .new)
        #expect(first.fingerprint == bob.pub.fingerprint)
        #expect(try Sharing.person(try bob.found(), pins: [bob.id: KeyPin(hash: first.keyHash, email: "")]).keyStatus == .same)
        #expect(try Sharing.person(try bob.found(), pins: [bob.id: KeyPin(hash: String(repeating: "0", count: 64), email: "")]).keyStatus == .changed)
        #expect(throws: (any Error).self) { try Sharing.person(try bob.found(signedBy: alice.keys), pins: [:]) }
    }

    @Test func grantsVerifyAlsoAfterTheRecipientResetTheirKeys() throws {
        let alice = Someone(), bob = Someone()
        let vault = UUID().uuidString.lowercased(), key = Data.random(32)
        let message = try Sharing.grantMessage(vault: vault, epoch: 1, recipient: bob.id, recipientEpoch: 2, role: "editor",
                                               vaultKey: key, signer: alice.id)
        let signature = try VSP.sign(alice.keys, message)
        func check(_ sig: VSP.Signature?, signer: VSP.PublicKeys? = nil, key k: Data? = nil, role: String = "editor", version: Int = 2) -> GrantStatus {
            Sharing.checkGrant(sig, signer: signer ?? alice.pub, vaultKey: k ?? key, vault: vault, epoch: 1, recipient: bob.id,
                               role: role, signerID: alice.id, recipientKeyVersion: version)
        }
        #expect(check(signature) == .verified)
        #expect(check(signature, version: 5) == .verified)        // reset keys three times since
        #expect(check(signature, version: 1) == .failed)          // signed for a version they never had
        #expect(check(signature, role: "admin") == .failed)       // the server changed the role
        #expect(check(signature, key: .random(32)) == .failed)    // not the signed key
        #expect(check(signature, signer: bob.pub) == .failed)     // not signed by who the server says
        #expect(check(nil) == .unverified)
        #expect(check(signature, role: "owner") == .owner)
    }

    @Test func syncDecodesBothItemFormatsAndKeepsCachesReadable() throws {
        let vault = UUID().uuidString.lowercased(), item = UUID().uuidString.lowercased(), key = Data.random(32)
        let v1 = try VSP.encryptJSON(key, ["title": "one"], aad: VSP.AAD.item(vault: vault, item: item))
        let v2 = try VSPOrg.sealItem(Data(#"{"title":"two"}"#.utf8), vaultKey: key, epoch: 1, vault: vault, item: item)
        for (data, title) in [(try JSONEncoder().encode(v1), "one"), (try JSONEncoder().encode(v2), "two")] {
            let json = #"{"id":"\#(item)","vault_id":"\#(vault)","version":1,"revision":1,"deleted":false,"data":"# + String(decoding: data, as: UTF8.self) + "}"
            let remote = try JSONDecoder().decode(APIClient.RemoteItem.self, from: Data(json.utf8))
            // What LocalStore writes and reads back
            let cached = try JSONDecoder().decode(APIClient.RemoteItem.self, from: JSONEncoder().encode(remote))
            let opened = try VSPOrg.openItem(cached.data!, vaultKey: key, epoch: 1, vault: vault, item: item)
            #expect(try JSONDecoder().decode([String: String].self, from: opened)["title"] == title)
        }
        // A vault from an older server or cache has no key_epoch: epoch 1
        let vaultJSON = #"{"id":"\#(vault)","role":"viewer","metadata":null,"wrapped_key":null,"revision":1,"deleted":false}"#
        #expect(try JSONDecoder().decode(APIClient.RemoteVault.self, from: Data(vaultJSON.utf8)).key_epoch == nil)
    }
}
