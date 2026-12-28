import Foundation
import VaultSpecPassCore

/// Someone to share with, or a member: pass-core checks their keys and compares them with what this device remembered.
public nonisolated struct Person: Identifiable, Hashable, Sendable {
    /// new: never shared with from this device · same: the key seen before · changed: a different key, normal after
    /// they reset their account but also what an attack looks like, so it needs a fingerprint check.
    public enum KeyStatus: String, Sendable { case new, same, changed }

    public let id: String
    public let email: String
    public let fingerprint: String
    public let keyStatus: KeyStatus

    init(id: String, email: String, fingerprint: String, key: PersonKey) {
        self.id = id; self.email = email; self.fingerprint = fingerprint
        keyStatus = switch key { case .new: .new; case .same: .same; case .changed: .changed }
    }

    init(_ found: SharePerson) { self.init(id: found.userId, email: found.email, fingerprint: found.fingerprint, key: found.key) }
}

/// Whether whoever added a member signed this role for this vault key (protocol §8.3).
public nonisolated enum GrantStatus: Sendable {
    /// The owner has no grant.
    case owner, verified, unverified, failed

    init(_ check: GrantCheck) {
        self = switch check { case .owner: .owner; case .verified: .verified; case .unverified: .unverified; case .failed: .failed }
    }
}

public nonisolated struct MemberView: Identifiable, Sendable {
    public var id: String { userID }
    public let userID: String
    public let email: String
    public let role: String
    public let isMe: Bool
    public let addedByEmail: String?
    /// nil while their keys couldn't be fetched.
    public let person: Person?
    public let grant: GrantStatus
}

public nonisolated struct VaultMembers: Sendable {
    public var members: [MemberView]
    public var invites: [APIClient.RemoteInvite]
    public var teams: [VaultTeamView] = []
}

public nonisolated enum Sharing {
    public static let roles = ["viewer", "editor", "admin"]

    public static func roleName(_ role: String) -> String {
        switch role {
        case "owner": "Owner"
        case "admin": "Admin"
        case "editor": "Can edit"
        default: "Can view"
        }
    }

    public static func roleHint(_ role: String) -> String {
        switch role {
        case "admin": "Also shares the vault and manages people"
        case "editor": "Also adds, changes and deletes items"
        default: "Sees and copies items"
        }
    }
}

/// Sharing vaults with people (protocol §4, §8): pass-core checks keys and signs grants.
extension PassStore {
    /// Remembers their key as checked, so a later change is noticed.
    public func trust(_ person: Person) {
        try? app.confirmPerson(userId: person.id, fingerprint: person.fingerprint)
    }

    public var myFingerprint: String { fingerprint }

    /// Their checked keys, or nil when there's no Pass account for the email.
    public func findPerson(email: String, in vault: VaultInfo) async throws -> Person? {
        let app = app, email = email.trimmingCharacters(in: .whitespaces).lowercased()
        return try await core { try app.findPerson(vaultId: vault.id, email: email) }.map(Person.init)
    }

    private func sharing(_ vault: VaultInfo) async throws -> VaultSharing {
        let app = app
        return try await core { try app.vaultSharing(vaultId: vault.id) }
    }

    public func members(of vault: VaultInfo) async throws -> VaultMembers {
        let found = try await sharing(vault)
        let members = found.members.map { m in
            MemberView(userID: m.userId, email: m.email, role: m.role.wire, isMe: m.isMe, addedByEmail: m.addedBy,
                       person: zip(m.fingerprint, m.key).map { Person(id: m.userId, email: m.email, fingerprint: $0, key: $1) },
                       grant: GrantStatus(m.grant))
        }
        let invites = found.invites.map {
            APIClient.RemoteInvite(id: $0.id, email: $0.email, role: $0.role.wire, invited_by: $0.invitedBy, expires_at: $0.expiresAt,
                                   user_id: $0.hasPass ? $0.email : nil)
        }
        let teams = found.teams.map {
            VaultTeamView(id: $0.teamId, name: $0.name, role: $0.role.wire, addedByEmail: $0.addedBy, grant: GrantStatus($0.grant))
        }
        return VaultMembers(members: members, invites: invites, teams: teams)
    }

    /// - Parameter keyChecked: the fingerprint was compared with theirs; needed when their key changed.
    public func share(_ vault: VaultInfo, with person: Person, role: String, keyChecked: Bool = false) async throws {
        if person.keyStatus == .changed, !keyChecked {
            throw Failure.message("\(person.email)'s key has changed. Compare fingerprints with them before sharing.")
        }
        let app = app, compared = keyChecked ? person.fingerprint : nil, invite = invitedIDs[person.email]
        try await core {
            if let invite { try app.shareWithInvited(vaultId: vault.id, inviteId: invite, comparedFingerprint: compared) }
            else { try app.shareVault(vaultId: vault.id, email: person.email, role: VaultRole(wire: role), comparedFingerprint: compared) }
        }
        invitedIDs[person.email] = nil
        await syncAfterChange()
    }

    public func changeRole(_ vault: VaultInfo, member: MemberView, to role: String) async throws {
        let app = app
        try await core { try app.changeMemberRole(vaultId: vault.id, userId: member.userID, role: VaultRole(wire: role)) }
    }

    public func remove(_ member: MemberView, from vault: VaultInfo) async throws {
        let app = app
        try await core { try app.removeMember(vaultId: vault.id, userId: member.userID) }
        await syncAfterChange()
    }

    public func leave(_ vault: VaultInfo) async throws {
        let app = app
        try await core { try app.leaveVault(vaultId: vault.id) }
        if selectedVaultID == vault.id { selectVault(nil) }
        await syncAfterChange()
    }

    /// Someone without a Pass account yet: they get an email, and the vault is shared once they've set it up.
    public func invite(_ email: String, to vault: VaultInfo, role: String) async throws {
        let app = app, email = email.trimmingCharacters(in: .whitespaces).lowercased()
        try await core { try app.inviteToVault(vaultId: vault.id, email: email, role: VaultRole(wire: role)) }
    }

    public func cancel(_ invite: APIClient.RemoteInvite, in vault: VaultInfo) async throws {
        let app = app
        try await core { try app.cancelVaultInvite(vaultId: vault.id, inviteId: invite.id) }
    }

    /// Someone invited earlier who has set up Pass since: their keys, to confirm before sharing.
    public func invitedPerson(_ invite: APIClient.RemoteInvite, in vault: VaultInfo) async throws -> Person {
        guard let person = try await findPerson(email: invite.email, in: vault) else {
            throw Failure.message("\(invite.email) hasn't set up Pass yet.")
        }
        invitedIDs[person.email] = invite.id
        return person
    }

    /// Who shared a vault with you, and whether they signed exactly that.
    public func myGrant(_ vault: VaultInfo) async -> (by: Person?, status: GrantStatus) {
        guard let found = try? await sharing(vault) else { return (nil, .unverified) }
        let me = found.members.first(where: \.isMe)
        let by = me?.addedBy.flatMap { email in found.members.first { $0.email == email } }
        let person = by.flatMap { m in zip(m.fingerprint, m.key).map { Person(id: m.userId, email: m.email, fingerprint: $0, key: $1) } }
        return (person, GrantStatus(found.myGrant))
    }
}

private func zip<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
    guard let a, let b else { return nil }
    return (a, b)
}
