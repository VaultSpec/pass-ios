import Foundation
import Testing
@testable import PassCore

/// Organisations in the apps (business plan B2): work sites and grouping. pass-core checks their signed records.
struct OrgTests {
    private func remote(domains: [String] = []) -> APIClient.RemoteOrg {
        .init(id: "o", name: "Acme", logo: nil, domains: domains, role: "member", status: "active", log_seq: 1, log_head: "",
              recovery_epoch: 1, recovery_public: nil, frozen: false)
    }

    @Test func workSitesMatchDomainsSubdomainsAndUsernames() throws {
        let acme = OrgInfo(remote: remote(domains: ["acme.com"]))
        func found(_ urls: [String], _ username: String = "") -> Bool { Orgs.workSite([acme], urls: urls, username: username) != nil }
        #expect(found(["acme.com"]) && found(["https://mail.acme.com/login"]) && found([""], "priya@Acme.com"))
        #expect(!found(["notacme.com"]) && !found(["https://acme.com.evil.example"]) && !found([], "@acme.com") && !found([]))
    }

    @Test func vaultsAreGroupedPersonalFirst() throws {
        let acme = OrgInfo(remote: remote())
        let mine = VaultInfo(id: "1", name: "Personal", role: "owner", key: Data(), canDelete: true)
        let work = VaultInfo(id: "2", name: "Private", role: "admin", key: Data(), orgID: acme.id, isPrivateWork: true)
        let groups = Orgs.groups([mine, work], orgs: [acme])
        #expect(groups.map(\.title) == ["Personal", "Acme"] && groups.map { $0.vaults.count } == [1, 1])
        #expect(Orgs.groups([mine], orgs: [acme]).count == 1)
        #expect(!work.canShare && !work.canLeave && !work.canDelete && work.canEdit && work.canRename)
        let team = VaultInfo(id: "3", name: "", role: "editor", key: Data(), orgID: acme.id, through: ["Ops"], isDirect: false)
        #expect(!team.canLeave && team.canEdit && !team.canShare)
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
