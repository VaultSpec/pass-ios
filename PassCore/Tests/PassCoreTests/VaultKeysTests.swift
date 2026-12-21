import Foundation
import Testing
@testable import PassCore

/// Changing a vault's key, and vaults opened through a team (business plan B3).
struct VaultKeysTests {
    private struct Someone {
        let id = UUID().uuidString.lowercased()
        let keys = VSP.PrivateKeys(xwing: .random(32), ed25519: .random(32), mldsa65: .random(32))
        var pub: VSP.PublicKeys { try! keys.publicKeys() }
    }
    private let vault = UUID().uuidString.lowercased(), org = UUID().uuidString.lowercased(), old = Data.random(32)

    private func item(_ text: String, v2: Bool) throws -> APIClient.RemoteItem {
        let id = UUID().uuidString.lowercased()
        let info = VaultInfo(id: vault, name: "", role: "admin", key: old, orgID: v2 ? org : nil)
        var payload = ItemPayload(type: .login)
        payload.title = text
        let data = try PassStore.sealItem(payload, vault: info, id: id, personalV2: false)
        #expect(data.v == (v2 ? 2 : 1) && data.e == (v2 ? 1 : nil))
        return .init(id: id, vault_id: vault, data: data, version: 4, revision: 1, deleted: false)
    }

    @Test func everythingOpensWithTheNewKeyAndNothingIsLost() throws {
        let me = Someone(), ann = Someone(), recovery = Data.random(32), teamSeed = Data.random(32), team = UUID().uuidString.lowercased()
        let items = [try item("one", v2: false), try item("two", v2: true)]
        let metadata = try VSP.seal(old, Data("{}".utf8), aad: VSP.AAD.vault(vault))
        let body = try VaultKeys.change(
            vault: vault, org: org, key: old, epoch: 1, metadata: metadata, items: items,
            members: [.init(userID: me.id, keyVersion: 1, xwing: me.pub.xwing, role: "owner"), .init(userID: ann.id, keyVersion: 2, xwing: ann.pub.xwing, role: "viewer")],
            teams: [.init(id: team, epoch: 3, xwing: try VSPOrg.xwingPublicKey(teamSeed), role: "editor")],
            recovery: (try VSPOrg.xwingPublicKey(recovery), 1), signer: .init(userID: me.id, keys: me.keys))

        let mine = try #require(body.members[ann.id])
        let key = try VSPOrg.unwrap(mine.wrapped_key, withXwingSeed: ann.keys.xwing, Orgs.vaultBinding(vault, epoch: 2, user: ann.id, keyVersion: 2))
        #expect(key != old)
        #expect(Sharing.checkGrant(mine.grant_signature, signer: me.pub, vaultKey: key, vault: vault, epoch: 2, recipient: ann.id, role: "viewer",
                                   signerID: me.id, recipientKeyVersion: 2, org: org) == .verified)
        // The owner of a vault signs "admin" for themselves
        #expect(Sharing.checkGrant(body.members[me.id]!.grant_signature, signer: me.pub, vaultKey: key, vault: vault, epoch: 2, recipient: me.id,
                                   role: "admin", signerID: me.id, recipientKeyVersion: 1, org: org) == .verified)
        let shared = try #require(body.teams[team])
        #expect(try VSPOrg.unwrap(shared.wrapped_key, withXwingSeed: teamSeed, VaultKeys.teamBinding(vault, epoch: 2, team: team, teamEpoch: 3)) == key)
        func grant(_ role: String, _ key: Data) -> GrantStatus {
            VaultKeys.checkTeamGrant(shared.grant_signature, signer: me.pub, signerID: me.id, team: team, teamEpoch: 3, role: role,
                                     vault: vault, org: org, key: key, epoch: 2)
        }
        #expect(grant("editor", key) == .verified && grant("admin", key) == .failed && grant("editor", .random(32)) == .failed)
        #expect(try VSPOrg.unwrap(try #require(body.recovery_key).wrapped, withXwingSeed: recovery, .init(
            what: .vault, keyID: vault, epoch: 2, kind: .recovery, recipientID: org, recipientEpoch: 1)) == key)

        // Version 1 is sealed again; version 2 sends only its re-wrapped key
        let one = try #require(body.items[items[0].id]), two = try #require(body.items[items[1].id])
        #expect(one.k == nil && one.version == 4 && two.data == nil)
        var kept = items[1].data!
        (kept.e, kept.k) = (2, two.k)
        for (data, id, title) in [(one.data!, items[0].id, "one"), (kept, items[1].id, "two")] {
            let plain = try VSPOrg.openItem(data, vaultKey: key, epoch: 2, vault: vault, item: id)
            #expect(try JSONDecoder().decode(ItemPayload.self, from: plain).title == title)
        }
    }

    @Test func anItemThatDoesNotOpenStopsTheChange() throws {
        let me = Someone(), broken = APIClient.RemoteItem(
            id: UUID().uuidString.lowercased(), vault_id: vault, data: try item("x", v2: true).data, version: 1, revision: 1, deleted: false)
        #expect(throws: VSP.Failure.self) {
            try VaultKeys.change(vault: vault, org: nil, key: old, epoch: 1, metadata: try VSP.seal(old, Data("{}".utf8), aad: VSP.AAD.vault(vault)),
                                 items: [broken], members: [], teams: [], recovery: nil, signer: .init(userID: me.id, keys: me.keys))
        }
    }

    @Test func theHighestRoleWinsAndOlderCachesOpen() throws {
        #expect(VaultKeys.highest(["viewer", "admin", "editor"]) == "admin" && VaultKeys.highest([]) == "viewer")
        let team = VaultInfo(id: vault, name: "", role: "editor", key: old, orgID: org, through: ["Ops"], isDirect: false)
        #expect(!team.canLeave && team.canEdit && !team.canShare)
        let cached = try JSONDecoder().decode(APIClient.RemoteVault.self, from: Data(#"{"id":"a","role":"editor","revision":1,"deleted":false}"#.utf8))
        #expect(cached.teams == nil && cached.needs_new_key == nil)
    }
}
