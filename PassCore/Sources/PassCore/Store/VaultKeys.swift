import Foundation

/// Changing a vault's key, and teams (business plan B3; api.md "Changing a vault's key" and "Teams", protocol.md §8).
/// The same as the web app's lib/vaultKeys.ts and lib/teams.ts. Plain functions, so they can be tested without a
/// server; PassStore+Keys.swift does the calls.
nonisolated enum VaultKeys {
    /// What this device accepted as a vault's key: a server can't bring back an older one.
    struct Pin: Codable, Sendable { var epoch: Int; var key: String }

    struct Recipient: Sendable { let userID: String; let keyVersion: Int; let xwing: Data; let role: String }
    struct Team: Sendable { let id: String; let epoch: Int; let xwing: Data; let role: String }
    struct Signer: Sendable { let userID: String; let keys: VSP.PrivateKeys }

    private static let ranks = ["viewer", "editor", "admin", "owner"]
    /// Several routes to a vault: the highest role counts.
    static func highest(_ roles: [String]) -> String {
        roles.max { (ranks.firstIndex(of: $0) ?? -1) < (ranks.firstIndex(of: $1) ?? -1) } ?? "viewer"
    }

    /// The role a grant names: a personal vault's owner signs "admin" for themselves from epoch 2 on (§8.3).
    static func grantRole(_ role: String) -> String { role == "owner" ? "admin" : role }

    static func teamBinding(_ vault: String, epoch: Int, team: String, teamEpoch: Int) -> VSPOrg.Binding {
        .init(what: .vault, keyID: vault, epoch: epoch, kind: .team, recipientID: team, recipientEpoch: teamEpoch)
    }
    static func seedBinding(_ team: String, epoch: Int, _ kind: VSPOrg.RecipientKind, id: String, recipientEpoch: Int) -> VSPOrg.Binding {
        .init(what: .team, keyID: team, epoch: epoch, kind: kind, recipientID: id, recipientEpoch: recipientEpoch)
    }

    /// The team's current public key, if it's the one the signed record names; nil means don't use it.
    static func checkedPublic(_ team: APIClient.RemoteTeam, _ state: VSPOrg.State) -> Data? {
        guard let known = state.teams[team.id], known.epoch == team.epoch,
              let xwing = team.public[String(team.epoch)].flatMap({ Data(base64URL: $0) }),
              VSPOrg.xwingKeyHash(xwing) == known.key_hash else { return nil }
        return xwing
    }

    /// A vault's key for a team, with the signed grant.
    static func forTeam(_ team: Team, vault: String, org: String?, key: Data, epoch: Int, signer: Signer) throws -> APIClient.TeamVaultKey {
        guard let role = VSPOrg.GrantRole(rawValue: team.role) else { throw VSPOrg.Failure.badField }
        let binding = teamBinding(vault, epoch: epoch, team: team.id, teamEpoch: team.epoch)
        return .init(wrapped_key: try VSPOrg.wrap(key, forXwing: team.xwing, binding), team_epoch: team.epoch,
                     grant_signature: try VSP.sign(signer.keys, VSPOrg.grantMessage(org: org, binding, role: role, vaultKey: key, signer: signer.userID)))
    }

    static func checkTeamGrant(_ signature: VSP.Signature?, signer: VSP.PublicKeys, signerID: String, team: String, teamEpoch: Int,
                               role: String, vault: String, org: String?, key: Data, epoch: Int) -> GrantStatus {
        guard let signature, let role = VSPOrg.GrantRole(rawValue: role) else { return .unverified }
        guard let message = try? VSPOrg.grantMessage(org: org, teamBinding(vault, epoch: epoch, team: team, teamEpoch: teamEpoch),
                                                     role: role, vaultKey: key, signer: signerID) else { return .failed }
        return VSP.verify(signer, message, signature) ? .verified : .failed
    }

    /// Everything that used the vault's key, under a new one. Recipients' keys are already checked. Throws if any item
    /// doesn't open, rather than leave something behind that nobody can read again.
    static func change(vault: String, org: String?, key old: Data, epoch from: Int, metadata: VSP.Envelope, items: [APIClient.RemoteItem],
                       members: [Recipient], teams: [Team], recovery: (xwing: Data, epoch: Int)?, signer: Signer) throws -> APIClient.VaultKeyChange {
        let key = Data.random(32), epoch = from + 1, aad = VSP.AAD.vault(vault)
        var body = APIClient.VaultKeyChange(from_epoch: from, metadata: try VSP.seal(key, VSP.open(old, metadata, aad: aad), aad: aad))
        for m in members {
            let message = try Sharing.grantMessage(vault: vault, epoch: epoch, recipient: m.userID, recipientEpoch: m.keyVersion,
                                                   role: grantRole(m.role), vaultKey: key, signer: signer.userID, org: org)
            body.members[m.userID] = .init(
                wrapped_key: try VSPOrg.wrap(key, forXwing: m.xwing, Orgs.vaultBinding(vault, epoch: epoch, user: m.userID, keyVersion: m.keyVersion)),
                key_version: m.keyVersion, grant_signature: try VSP.sign(signer.keys, message))
        }
        for t in teams { body.teams[t.id] = try forTeam(t, vault: vault, org: org, key: key, epoch: epoch, signer: signer) }
        if let org, let recovery { body.recovery_key = try Orgs.recoveryGrant(org: org, recovery, vault: vault, epoch: epoch, key: key, signer: signer) }
        for item in items {
            guard let data = item.data else { continue }
            let next = try VSPOrg.rewrapItem(data, from: old, epoch: from, to: key, vault: vault, item: item.id)
            // A version 2 item's contents don't change, so only its key is sent
            body.items[item.id] = data.v == 2 ? .init(version: item.version, k: next.k, data: nil) : .init(version: item.version, k: nil, data: next)
        }
        return body
    }
}
