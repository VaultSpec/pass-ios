import Foundation
import Testing
@testable import PassCore

/// Organisations in the apps (business plan B2): following the signed record, work vault keys, work sites, grouping.
struct OrgTests {
    private struct Someone {
        let id = UUID().uuidString.lowercased()
        let keys = VSP.PrivateKeys(xwing: .random(32), ed25519: .random(32), mldsa65: .random(32))
        var pub: VSP.PublicKeys { try! keys.publicKeys() }
        var hash: String { VSPOrg.keyHash(pub) }
    }

    private struct Company {
        let id = UUID().uuidString.lowercased()
        let owner = Someone(), seed = Data.random(32)
        var recovery: Data { try! VSP.PrivateKeys(xwing: seed, ed25519: .random(32), mldsa65: .random(32)).publicKeys().xwing }
        var entries: [VSPOrg.Entry] = []
        var states: [VSPOrg.State] = []

        init() throws {
            try add(.create, ["1", owner.hash])
            try add(.recovery, ["1", VSPOrg.xwingKeyHash(recovery)])
        }

        mutating func add(_ type: VSPOrg.EntryType, _ args: [String]) throws {
            let entry = try VSPOrg.newEntry(owner.keys, org: id, after: states.last, signer: owner.id, type, args)
            states.append(try VSPOrg.apply(entry, to: states.last, keys: [owner.hash: owner.pub]))
            entries.append(entry)
        }

        func log(after seq: Int = 0) -> APIClient.OrgLog { .init(entries: Array(entries.dropFirst(seq)), keys: [owner.hash: owner.pub]) }

        func remote(seq: Int? = nil, head: String? = nil, recovery: Data? = nil, domains: [String] = [], status: String = "active") -> APIClient.RemoteOrg {
            .init(id: id, name: "Acme", logo: nil, domains: domains, role: "member", status: status, log_seq: seq ?? states.count,
                  log_head: head ?? states.last!.head, recovery_epoch: 1, recovery_public: (recovery ?? self.recovery).base64URL, frozen: false)
        }
    }

    @Test func theRecordIsPinnedToTheInvitationAndOnlyMovesForward() throws {
        var acme = try Company()
        let first = acme.entries[0].hash
        let state = try Orgs.advance(nil, log: acme.log(), org: acme.id, firstHash: first)
        #expect(state.seq == 2 && state.members[acme.owner.id]?.role == .owner)
        // Another record, even a valid one, isn't the one we were invited to
        #expect(throws: (any Error).self) { try Orgs.advance(nil, log: acme.log(), org: acme.id, firstHash: String(repeating: "a", count: 64)) }
        #expect(throws: (any Error).self) { try Orgs.advance(nil, log: acme.log(), org: UUID().uuidString.lowercased(), firstHash: first) }

        let bob = Someone()
        try acme.add(.member, [bob.id, "member", "1", bob.hash])
        let next = try Orgs.advance(state, log: acme.log(after: 2), org: acme.id, firstHash: first)
        #expect(next.members[bob.id]?.key_hash == bob.hash)
        // A gap, and a server that goes back or tells another story
        #expect(throws: (any Error).self) { try Orgs.advance(state, log: acme.log(after: 3), org: acme.id, firstHash: first).seq == 3 ? () : { throw VSPOrg.LogError.chain }() }
        #expect(throws: (any Error).self) { try Orgs.checkHead(next, acme.remote(seq: 2, head: state.head)) }
        #expect(throws: (any Error).self) { try Orgs.checkHead(next, acme.remote(seq: 3, head: state.head)) }
        try Orgs.checkHead(next, acme.remote())
        try Orgs.checkHead(state, acme.remote())
    }

    @Test func workVaultKeysOpenForTheirMakerAndTheRecoveryKeyOnly() throws {
        let acme = try Company(), me = Someone()
        let vault = UUID().uuidString.lowercased(), key = Data.random(32)
        let (wrapped, fields) = try Orgs.vaultKeys(acme.remote(), acme.states.last!, vault: vault, key: key, kind: "private",
                                                   me: me.id, keyVersion: 3, keys: me.keys)
        #expect(try VSPOrg.unwrap(wrapped, withXwingSeed: me.keys.xwing, Orgs.vaultBinding(vault, epoch: 1, user: me.id, keyVersion: 3)) == key)
        #expect(throws: (any Error).self) {
            try VSPOrg.unwrap(wrapped, withXwingSeed: me.keys.xwing, Orgs.vaultBinding(vault, epoch: 1, user: me.id, keyVersion: 2))
        }
        let recovery = VSPOrg.Binding(what: .vault, keyID: vault, epoch: 1, kind: .recovery, recipientID: acme.id, recipientEpoch: 1)
        #expect(try VSPOrg.unwrap(fields.recovery_key.wrapped, withXwingSeed: acme.seed, recovery) == key)
        #expect(Sharing.checkGrant(fields.grant_signature, signer: me.pub, vaultKey: key, vault: vault, epoch: 1, recipient: me.id,
                                   role: "admin", signerID: me.id, recipientKeyVersion: 3, org: acme.id) == .verified)
        // The same grant outside the organisation isn't the one that was signed
        #expect(Sharing.checkGrant(fields.grant_signature, signer: me.pub, vaultKey: key, vault: vault, epoch: 1, recipient: me.id,
                                   role: "admin", signerID: me.id, recipientKeyVersion: 3) == .failed)
        // A recovery key the record doesn't name, as a lying server would send
        #expect(throws: (any Error).self) {
            try Orgs.vaultKeys(acme.remote(recovery: Someone().pub.xwing), acme.states.last!, vault: vault, key: key, kind: "private",
                               me: me.id, keyVersion: 3, keys: me.keys)
        }
    }

    @Test func workSitesMatchDomainsSubdomainsAndUsernames() throws {
        let acme = OrgInfo(remote: try Company().remote(domains: ["acme.com"]))
        func found(_ urls: [String], _ username: String = "") -> Bool { Orgs.workSite([acme], urls: urls, username: username) != nil }
        #expect(found(["acme.com"]) && found(["https://mail.acme.com/login"]) && found([""], "priya@Acme.com"))
        #expect(!found(["notacme.com"]) && !found(["https://acme.com.evil.example"]) && !found([], "@acme.com") && !found([]))
    }

    @Test func vaultsAreGroupedPersonalFirstAndOldCachesStillOpen() throws {
        let acme = OrgInfo(remote: try Company().remote())
        let mine = VaultInfo(id: "1", name: "Personal", role: "owner", key: Data(), canDelete: true)
        let work = VaultInfo(id: "2", name: "Private", role: "admin", key: Data(), orgID: acme.id, isPrivateWork: true)
        let groups = Orgs.groups([mine, work], orgs: [acme])
        #expect(groups.map(\.title) == ["Personal", "Acme"] && groups.map { $0.vaults.count } == [1, 1])
        #expect(Orgs.groups([mine], orgs: [acme]).count == 1)
        #expect(!work.canShare && !work.canLeave && !work.canDelete && work.canEdit && work.canRename)
        let old = try JSONDecoder().decode(LocalStore.Cache.self, from: Data(#"{"revision":4,"vaults":{},"items":{}}"#.utf8))
        #expect(old.orgs == nil && old.revision == 4)
    }
}

struct OrgRulesTests {
    private func org(_ id: String, _ policies: String, status: String = "active", withheld: String = "[]") throws -> APIClient.RemoteOrg {
        try JSONDecoder().decode(APIClient.RemoteOrg.self, from: Data(#"{"id":"\#(id)","name":"Acme","logo":null,"domains":[],"role":"member","status":"\#(status)","log_seq":1,"log_head":"","recovery_epoch":1,"recovery_public":null,"frozen":false,"policies":\#(policies),"withheld":\#(withheld)}"#.utf8))
    }

    @Test func strictestOfEveryOrganisation() throws {
        let rules = OrgRules([
            try org("a", #"{"auto_lock":15,"export":false}"#),
            try org("b", #"{"auto_lock":5,"clear_clipboard":30,"second_password":true,"second_password_length":16,"later":1}"#),
            try org("c", #"{"auto_lock":1,"export":false}"#, status: "suspended"),
            try org("d", "null"),
        ])
        #expect(rules.autoLock == 5 && rules.clearClipboard == 30 && rules.secondPasswordLength == 16 && rules.noExport == ["a"])
        #expect(OrgRules([]).secondPasswordLength == 10)
    }

    @Test func neverLongerThanThePolicy() {
        #expect(OrgRules.within(0, 5, never: 0) == 5 && OrgRules.within(60, 5, never: 0) == 5 && OrgRules.within(1, 5, never: 0) == 1)
        #expect(OrgRules.within(0, 300) == 0 && OrgRules.within(0, nil, never: 0) == 0)
    }

    @Test func vaultsHeldBack() throws {
        let held = OrgInfo(remote: try org("a", #"{"create_vaults":"everyone"}"#, withheld: #"["two_step","app"]"#), problem: nil)
        #expect(!held.canCreateVaults && OrgRules.fix(held.withheld) == "turn on two-step sign-in and update VaultSpec Pass")
        #expect(OrgInfo(remote: try org("a", #"{"create_vaults":"everyone"}"#), problem: nil).canCreateVaults)
        #expect(!OrgInfo(remote: try org("a", #"{"create_vaults":"admins"}"#), problem: nil).canCreateVaults)
    }
}
