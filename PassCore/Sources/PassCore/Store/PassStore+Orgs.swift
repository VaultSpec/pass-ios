import Foundation
import VaultSpecPassCore

/// Organisations (business plan B2; api.md "Organisations", protocol.md §8). The same as the web app's lib/orgs.ts.
/// The apps accept invitations, keep the private work vault and share work vaults; people are managed in the
/// admin panel on the web.
public nonisolated struct OrgInfo: Identifiable, Hashable, Sendable {
    public let remote: APIClient.RemoteOrg
    /// Why its signed record can't be relied on; nil when it checks out (or hasn't been checked since unlocking).
    public var problem: String?

    public var id: String { remote.id }
    public var name: String { remote.name }
    public var isActive: Bool { remote.status == "active" }
    /// Why its vaults are held back from this device; empty when they aren't.
    public var withheld: [String] { isActive ? remote.withheld ?? [] : [] }
    /// Its plan isn't paid for, so its vaults can be opened and copied from but not changed (api.md "Billing").
    public var isReadOnly: Bool { isActive && remote.read_only_at.flatMap(Orgs.date).map { $0 <= .now } == true }
    /// Said when someone tries to change them.
    /// Says nothing about paying: the App Store doesn't allow apps to send people elsewhere to pay.
    public var readOnlyReason: String {
        "\(name)'s vaults are read-only right now. " + (["owner", "billing"].contains(remote.role) ? "See the email we sent you." : "Contact its owner.")
    }
    /// Said while it waits to be deleted (api.md "Organisations"); nil otherwise.
    public var deletionNotice: String? {
        guard isActive, let at = remote.delete_at.flatMap(Orgs.date) else { return nil }
        return "\(name) will be deleted on \(at.formatted(date: .long, time: .omitted)), with all its work vaults. Copy anything you need before then."
    }
    /// Owners and admins make shared work vaults, and everyone if its policies say so.
    public var canCreateVaults: Bool {
        isActive && !remote.frozen && problem == nil && withheld.isEmpty && !isReadOnly
            && (["owner", "admin"].contains(remote.role) || remote.policies?.create_vaults == "everyone")
    }
    /// Said wherever its vaults are listed.
    public var access: String { "\(name)'s owners can open these vaults" }

    public static func == (a: OrgInfo, b: OrgInfo) -> Bool {
        a.id == b.id && a.name == b.name && a.remote.status == b.remote.status && a.remote.role == b.remote.role
            && a.remote.frozen == b.remote.frozen && a.remote.domains == b.remote.domains && a.problem == b.problem
            && a.remote.policies == b.remote.policies && a.remote.withheld == b.remote.withheld
            && a.remote.read_only_at == b.remote.read_only_at && a.remote.delete_at == b.remote.delete_at
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Vaults as the apps list them: personal ones first, then each organisation's.
public nonisolated struct VaultGroup: Identifiable, Sendable {
    public let org: OrgInfo?
    public let vaults: [VaultInfo]
    public var id: String { org?.id ?? "personal" }
    public var title: String { org?.name ?? "Personal" }
    public var access: String { org?.access ?? "Only you, and people you share with" }
}

extension PassStore {
    /// Personal vaults, then each organisation's.
    public var vaultGroups: [VaultGroup] { Orgs.groups(vaults, orgs: orgs) }

    public func org(of vault: VaultInfo?) -> OrgInfo? { vault?.orgID.flatMap { id in orgs.first { $0.id == id } } }

    /// The work vault to suggest for a new login: your private one first. nil when it isn't for a work site.
    public func workVault(urls: [String], username: String) -> (org: OrgInfo, vault: VaultInfo)? {
        guard let org = Orgs.workSite(orgs.filter(\.isActive), urls: urls, username: username) else { return nil }
        let editable = vaults.filter { $0.canEdit && $0.orgID == org.id }
        return (editable.first(where: \.isPrivateWork) ?? editable.first).map { (org, $0) }
    }

    /// What they ask this app to do.
    public var rules: OrgRules { OrgRules(orgs.map(\.remote)) }

    /// An organisation holds its vaults back because this device signed in before two-step sign-in was on. Asks once per
    /// unlock whether it is now; true means sync again, to get the vaults.
    func twoStepIsOn() async -> Bool {
        guard !askedTwoStep, orgs.contains(where: { $0.withheld.contains("two_step") }) else { return false }
        askedTwoStep = true
        let app = app
        return (try? await core { try app.checkTwoStep() }) ?? false
    }

    // MARK: Invitations

    /// From then on only that organisation's signed record is accepted (pass-core pins the invitation's first entry).
    public func accept(_ invite: APIClient.OrgInvite) async throws {
        let app = app
        try await core { try app.acceptOrgInvite(inviteId: invite.id) }
        orgInvites.removeAll { $0.id == invite.id }
        await syncAfterChange()
    }

    public func decline(_ invite: APIClient.OrgInvite) async throws {
        let app = app
        try await core { try app.declineOrgInvite(inviteId: invite.id) }
        orgInvites.removeAll { $0.id == invite.id }
    }

    /// Colleagues a work vault can be shared with.
    public func colleagues(for vault: VaultInfo) async throws -> [APIClient.OrgPerson] {
        guard vault.orgID != nil else { return [] }
        let app = app
        return try await core { try app.colleagues(vaultId: vault.id) }.map {
            APIClient.OrgPerson(user_id: $0.userId, email: $0.email, role: $0.role, status: "active")
        }
    }

    /// pass-core checks their key against the organisation's signed record.
    public func share(_ vault: VaultInfo, withColleague id: String, role: String) async throws {
        let app = app
        guard let colleague = try await core({ try app.colleagues(vaultId: vault.id) }).first(where: { $0.userId == id }) else {
            throw Failure.message("They aren't in the organisation any more.")
        }
        try await core { try app.shareVault(vaultId: vault.id, email: colleague.email, role: VaultRole(wire: role), comparedFingerprint: nil) }
        await syncAfterChange()
    }
}

public nonisolated enum Orgs {
    /// The server's times, with or without fractions of a second.
    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    public static func roleName(_ role: String) -> String {
        switch role {
        case "owner": "Owner"
        case "admin": "Admin"
        case "billing": "Billing"
        case "auditor": "Auditor"
        default: "Member"
        }
    }

    static func groups(_ vaults: [VaultInfo], orgs: [OrgInfo]) -> [VaultGroup] {
        let work = orgs.map { org in VaultGroup(org: org, vaults: vaults.filter { $0.orgID == org.id }) }.filter { !$0.vaults.isEmpty }
        let known = Set(orgs.map(\.id))
        return [VaultGroup(org: nil, vaults: vaults.filter { $0.orgID.map { !known.contains($0) } ?? true })] + work
    }

    private static func host(_ url: String) -> String? {
        let text = url.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return URLComponents(string: text.contains("://") ? text : "https://\(text)")?.host?.lowercased()
    }

    /// The organisation a login belongs to: one of its domains (or a subdomain) is the site, or the username's domain.
    static func workSite(_ orgs: [OrgInfo], urls: [String], username: String) -> OrgInfo? {
        var hosts = urls.compactMap(host)
        if let at = username.lastIndex(of: "@"), at > username.startIndex {
            hosts.append(username[username.index(after: at)...].trimmingCharacters(in: .whitespaces).lowercased())
        }
        return orgs.first { org in org.remote.domains.contains { d in hosts.contains { $0 == d || $0.hasSuffix(".\(d)") } } }
    }
}
