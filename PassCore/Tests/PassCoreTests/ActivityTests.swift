import Foundation
import Testing
@testable import PassCore

/// Organisations' read-only vaults and deletion notices, and what programs are handed (business plan B5).
@MainActor
struct ActivityTests {
    private func org(readOnlyAt: String?, role: String = "owner") -> OrgInfo {
        .init(remote: .init(id: "o", name: "Acme", logo: nil, domains: [], role: role, status: "active", log_seq: 1, log_head: "", recovery_epoch: 1,
                            recovery_public: nil, frozen: false, read_only_at: readOnlyAt))
    }

    @Test func readOnlyStartsAtTheServersTime() {
        // The server sends microseconds, and none when they happen to be zero
        #expect(org(readOnlyAt: "2020-01-01T00:00:00.123456+00:00").isReadOnly)
        #expect(org(readOnlyAt: "2020-01-01T00:00:00+00:00").isReadOnly)
        #expect(!org(readOnlyAt: "2999-01-01T00:00:00.123456+00:00").isReadOnly)
        #expect(!org(readOnlyAt: nil).isReadOnly)
        #expect(org(readOnlyAt: nil).canCreateVaults && !org(readOnlyAt: "2020-01-01T00:00:00+00:00").canCreateVaults)
    }

    @Test func peopleAreToldWhenTheirOrganisationWillBeDeleted() {
        func org(_ status: String, _ at: String?) -> OrgInfo {
            .init(remote: .init(id: "o", name: "Acme", logo: nil, domains: [], role: "member", status: status, log_seq: 1, log_head: "",
                                recovery_epoch: 1, recovery_public: nil, frozen: false, delete_at: at))
        }
        let notice = org("active", "2027-03-15T12:00:00.123456+00:00").deletionNotice
        #expect(notice?.contains("2027") == true && notice?.contains("Acme will be deleted on") == true)
        #expect(org("active", nil).deletionNotice == nil)
        #expect(org("suspended", "2027-03-15T12:00:00+00:00").deletionNotice == nil)
        #expect(org("active", nil) != org("active", "2027-03-15T12:00:00+00:00"))
    }

    @Test func aReadOnlyVaultStillLetsPeopleBeRemoved() {
        var vault = VaultInfo(id: "v", name: "Servers", role: "admin", key: Data())
        #expect(vault.canEdit && vault.canRename && vault.canShare)
        vault.isReadOnly = true
        #expect(!vault.canEdit && !vault.canRename && vault.canShare && vault.writes)
    }

    @Test func aProgramThatGetsASecretIsReported() throws {
        var payload = ItemPayload(type: .login)
        payload.title = "Root"; payload.username = "root"; payload.password = "hunter2"
        let item = Item(id: "i", vaultID: "v", version: 1, payload: payload)
        let data = ControlData(vaults: [.init(id: "v", name: "Servers", role: "viewer", key: Data())], items: [item])
        func given(_ refs: [String]) -> [String] { data.handedOver(.init(), .init(resolved: data.resolve(refs))).map(\.id) }
        #expect(given(["vs://Servers/Root/password"]) == ["i"])
        #expect(given(["vs://Servers/Root/username", "vs://Servers/Nope/password"]).isEmpty)
    }
}
