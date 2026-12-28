import Foundation
import VaultSpecPassCore

/// A team a vault is shared with.
public nonisolated struct VaultTeamView: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let role: String
    public let addedByEmail: String?
    public let grant: GrantStatus
}

/// Opening work vaults through teams (business plan B3). pass-core checks each team's key against the organisation's
/// signed record, and changes vault keys when people leave.
extension PassStore {
    /// Teams the vault can be shared with, besides those it already is.
    public func teams(for vault: VaultInfo) async throws -> [APIClient.RemoteTeam] {
        let app = app
        return try await core { try app.teamsFor(vaultId: vault.id) }.map {
            APIClient.RemoteTeam(id: $0.teamId, name: $0.name, epoch: 0, public: [:], members: [])
        }
    }

    public func share(_ vault: VaultInfo, withTeam team: String, role: String) async throws {
        let app = app
        try await core { try app.shareWithTeam(vaultId: vault.id, teamId: team, role: VaultRole(wire: role)) }
        await syncAfterChange()
    }

    public func remove(team: String, from vault: VaultInfo) async throws {
        let app = app
        try await core { try app.removeTeam(vaultId: vault.id, teamId: team) }
        await syncAfterChange()
    }
}
