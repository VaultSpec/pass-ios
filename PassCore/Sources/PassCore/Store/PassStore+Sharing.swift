import Foundation

/// Someone to share with, or a member: their keys, checked (protocol §4), and how they compare with what this
/// device remembered.
public nonisolated struct Person: Identifiable, Hashable, Sendable {
    /// new: never shared with from this device · same: the key seen before · changed: a different key, normal after
    /// they reset their account but also what an attack looks like, so it needs a fingerprint check.
    public enum KeyStatus: String, Sendable { case new, same, changed }

    public let id: String
    public let email: String
    public let keys: VSP.PublicKeys
    public let keyVersion: Int
    public let keyHash: String
    public let keyStatus: KeyStatus
    public var fingerprint: String { keys.fingerprint }

    public static func == (a: Person, b: Person) -> Bool { a.id == b.id && a.keyHash == b.keyHash }
    public func hash(into hasher: inout Hasher) { hasher.combine(id); hasher.combine(keyHash) }
}

/// What this device remembers about someone's keys: the hash it saw first (protocol §8.4 key_hash).
public nonisolated struct KeyPin: Codable, Sendable {
    public var hash: String
    public var email: String
}

/// Whether whoever added a member signed this role for this vault key (protocol §8.3).
public nonisolated enum GrantStatus: Sendable {
    /// The owner has no grant.
    case owner, verified, unverified, failed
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

    /// Checks the bundle signs itself, then compares it with what this device remembered.
    public static func person(_ found: APIClient.UserKeys, pins: [String: KeyPin]) throws -> Person {
        guard VSP.verify(found.public_keys, VSP.bundleMessage(found.public_keys), found.public_keys_signature) else {
            throw PassStore.Failure.message("Their keys aren't signed correctly. Don't share with this account, and contact VaultSpec support.")
        }
        let hash = VSPOrg.keyHash(found.public_keys)
        let status: Person.KeyStatus = pins[found.user_id].map { $0.hash == hash ? .same : .changed } ?? .new
        return Person(id: found.user_id, email: found.email, keys: found.public_keys, keyVersion: found.key_version ?? 1,
                      keyHash: hash, keyStatus: status)
    }

    public static func grantMessage(vault: String, epoch: Int, recipient: String, recipientEpoch: Int, role: String,
                                    vaultKey: Data, signer: String, org: String? = nil) throws -> Data {
        guard let role = VSPOrg.GrantRole(rawValue: role), role != .recovery else { throw VSPOrg.Failure.badField }
        let binding = VSPOrg.Binding(what: .vault, keyID: vault, epoch: epoch, kind: .user, recipientID: recipient,
                                     recipientEpoch: recipientEpoch)
        return try VSPOrg.grantMessage(org: org, binding, role: role, vaultKey: vaultKey, signer: signer)
    }

    /// The server doesn't keep the recipient's key version from when the grant was signed, and people reset their
    /// keys, so every version up to the current one is tried, newest first. No signature is "unverified", not an error.
    public static func checkGrant(_ signature: VSP.Signature?, signer: VSP.PublicKeys, vaultKey: Data, vault: String, epoch: Int,
                                  recipient: String, role: String, signerID: String, recipientKeyVersion: Int,
                                  org: String? = nil) -> GrantStatus {
        if role == "owner" { return .owner }
        guard let signature, roles.contains(role) else { return .unverified }
        for version in stride(from: max(1, recipientKeyVersion), through: 1, by: -1) {
            if let message = try? grantMessage(vault: vault, epoch: epoch, recipient: recipient, recipientEpoch: version,
                                               role: role, vaultKey: vaultKey, signer: signerID, org: org),
               VSP.verify(signer, message, signature) { return .verified }
        }
        return .failed
    }
}

// MARK: - PassStore (api.md "Sharing")

extension PassStore {
    private static let pinsInfo = "vsp:apple:key-pins"
    private func pinsDefaultsKey(_ userID: String) -> String { "keyPins.\(userID)" }

    /// Sealed with the account key, so they can't be swapped quietly on disk.
    private func loadPins() -> [String: KeyPin] {
        if let keyPins { return keyPins }
        var pins: [String: KeyPin] = [:]
        if let accountKey, let userID = account?.keys.user_id,
           let raw = Shared.defaults.data(forKey: pinsDefaultsKey(userID)),
           let envelope = try? JSONDecoder().decode(VSP.Envelope.self, from: raw),
           let decoded = try? VSP.decryptJSON([String: KeyPin].self, VSP.hkdf(accountKey, info: Self.pinsInfo), envelope, aad: Self.pinsInfo) {
            pins = decoded
        }
        keyPins = pins
        return pins
    }

    /// Remembers this key for them: after sharing, or after comparing fingerprints.
    public func trust(_ person: Person) {
        var pins = loadPins()
        pins[person.id] = KeyPin(hash: person.keyHash, email: person.email)
        keyPins = pins
        fetchedKeys[person.id] = nil
        if let accountKey, let userID = account?.keys.user_id,
           let sealed = try? VSP.encryptJSON(VSP.hkdf(accountKey, info: Self.pinsInfo), pins, aad: Self.pinsInfo),
           let data = try? JSONEncoder().encode(sealed) {
            Shared.defaults.set(data, forKey: pinsDefaultsKey(userID))
        }
    }

    func keys(of userID: String) async throws -> Person {
        if let known = fetchedKeys[userID] { return known }
        let found = try Sharing.person(try await api.userKeys(userID), pins: loadPins())
        fetchedKeys[userID] = found
        return found
    }

    /// Your own fingerprint, to read out when someone compares.
    public var myFingerprint: String { account?.keys.public_keys.fingerprint ?? "" }

    /// Finds someone to share with. nil: no Pass account uses that email, so offer an invitation.
    public func findPerson(email: String) async throws -> Person? {
        do {
            let found = try Sharing.person(try await api.lookup(email: email.trimmingCharacters(in: .whitespaces)), pins: loadPins())
            if found.id == account?.keys.user_id { throw Failure.message("That's you. Enter someone else's email.") }
            return found
        } catch let failure as APIClient.Failure where failure.code == "not_found" {
            return nil
        }
    }

    public func members(of vault: VaultInfo) async throws -> VaultMembers {
        let result = try await api.members(vault: vault.id)
        let emails = Dictionary(result.members.map { ($0.user_id, $0.email) }, uniquingKeysWith: { a, _ in a })
        var members: [MemberView] = []
        for m in result.members {
            let person = try? await keys(of: m.user_id)
            var status = GrantStatus.owner
            if m.role != "owner" {
                if let person, let signer = try? await keys(of: m.added_by) {
                    status = Sharing.checkGrant(m.grant_signature, signer: signer.keys, vaultKey: vault.key, vault: vault.id,
                                                epoch: vault.epoch, recipient: m.user_id, role: m.role, signerID: m.added_by,
                                                recipientKeyVersion: person.keyVersion, org: vault.orgID)
                } else { status = .unverified }
            }
            members.append(MemberView(userID: m.user_id, email: m.email, role: m.role, isMe: m.user_id == account?.keys.user_id,
                                      addedByEmail: m.role == "owner" ? nil : emails[m.added_by], person: person, grant: status))
        }
        var teams: [VaultTeamView] = []
        for t in result.teams ?? [] {
            let signer = try? await keys(of: t.added_by)
            let status = signer.map { VaultKeys.checkTeamGrant(t.grant_signature, signer: $0.keys, signerID: t.added_by, team: t.team_id,
                                                               teamEpoch: t.team_epoch, role: t.role, vault: vault.id, org: vault.orgID,
                                                               key: vault.key, epoch: vault.epoch) }
            teams.append(VaultTeamView(id: t.team_id, name: t.name, role: t.role, addedByEmail: signer?.email, grant: status ?? .unverified))
        }
        return VaultMembers(members: members, invites: result.invites, teams: teams)
    }

    /// Wraps the vault key for their checked X-Wing key and signs the grant. A key that changed since this device
    /// last saw it needs `keyChecked` (they compared fingerprints) first.
    public func share(_ vault: VaultInfo, with person: Person, role: String, keyChecked: Bool = false) async throws {
        guard let privateKeys, let me = account?.keys.user_id else { throw Failure.message("Unlock first.") }
        guard vault.canShare else { throw Failure.message("Only the vault's owner and admins can share it.") }
        // Inside an organisation the signed record says which keys are theirs; outside, this device's memory does
        if let org = vault.orgID {
            try checkInLog(person, org: org)
        } else if person.keyStatus == .changed, !keyChecked {
            throw Failure.message("Their key changed. Compare fingerprints before sharing.")
        }
        do {
            try await withKey(vault.id) { v in
                let wrapped = v.orgID == nil && v.epoch == 1
                    ? try VSP.wrapVaultKey(v.key, for: person.keys, vault: v.id, user: person.id)
                    : try VSPOrg.wrap(v.key, forXwing: person.keys.xwing,
                                      Orgs.vaultBinding(v.id, epoch: v.epoch, user: person.id, keyVersion: person.keyVersion))
                let message = try Sharing.grantMessage(vault: v.id, epoch: v.epoch, recipient: person.id, recipientEpoch: person.keyVersion,
                                                       role: role, vaultKey: v.key, signer: me, org: v.orgID)
                try await api.addMember(vault: v.id, user: person.id, role: role, wrappedKey: wrapped,
                                        grantSignature: try VSP.sign(privateKeys, message), keyEpoch: v.epoch)
            }
        } catch let failure as APIClient.Failure where failure.code == "exists" {
            throw Failure.message("\(person.email) already has access.")
        }
        trust(person)
        await sync()
    }

    public func changeRole(_ vault: VaultInfo, member: MemberView, to role: String) async throws {
        guard let privateKeys, let me = account?.keys.user_id else { throw Failure.message("Unlock first.") }
        let person = if let p = member.person { p } else { try await keys(of: member.userID) }
        try await withKey(vault.id) { v in
            let message = try Sharing.grantMessage(vault: v.id, epoch: v.epoch, recipient: person.id, recipientEpoch: person.keyVersion,
                                                   role: role, vaultKey: v.key, signer: me, org: v.orgID)
            try await api.updateMember(vault: v.id, user: member.userID, role: role, grantSignature: try VSP.sign(privateKeys, message),
                                       keyEpoch: v.epoch)
        }
        await sync()
    }

    /// The server stops sending them the vault; their apps delete it on the next sync.
    public func remove(_ member: MemberView, from vault: VaultInfo) async throws {
        try await api.removeMember(vault: vault.id, user: member.userID)
        await sync()
    }

    /// Leaves a vault someone shared with you. It's deleted from this device straight away.
    public func leave(_ vault: VaultInfo) async throws {
        if vault.isPrivateWork { throw Failure.message("Your private work vault stays with you while you're in the organisation.") }
        guard !vault.isOwner, let me = account?.keys.user_id else { throw Failure.message("You own this vault. Delete it instead.") }
        try await api.removeMember(vault: vault.id, user: me)
        dropVault(vault.id)
        await sync()
    }

    public func invite(_ email: String, to vault: VaultInfo, role: String) async throws {
        do {
            _ = try await api.invite(vault: vault.id, email: email.trimmingCharacters(in: .whitespaces), role: role)
        } catch let failure as APIClient.Failure where failure.code == "exists" {
            throw Failure.message("They already use VaultSpec Pass. Share with them directly.")
        }
    }

    public func cancel(_ invite: APIClient.RemoteInvite, in vault: VaultInfo) async throws {
        try await api.cancelInvite(vault: vault.id, id: invite.id)
    }

    /// Someone you invited set up Pass: fetch their keys so you can compare fingerprints and share.
    public func invitedPerson(_ invite: APIClient.RemoteInvite) async throws -> Person {
        guard let user = invite.user_id else { throw Failure.message("They haven't set up VaultSpec Pass yet.") }
        return try await keys(of: user)
    }

    /// Checks the grant that gave you a shared vault: who signed it, for this key and your role.
    public func myGrant(_ vault: VaultInfo) async -> (by: Person?, status: GrantStatus) {
        guard !vault.isOwner, let addedBy = vault.addedBy, let me = account?.keys.user_id,
              let by = try? await keys(of: addedBy) else { return (nil, vault.isOwner ? .owner : .unverified) }
        let remote = cache.vaults[vault.id]
        if remote?.wrapped_key == nil, let route = remote?.teams?.first { return (by, teamGrant(vault, route, signer: by.keys)) }
        let signature = remote?.grant_signature
        return (by, Sharing.checkGrant(signature, signer: by.keys, vaultKey: vault.key, vault: vault.id, epoch: vault.epoch,
                                       recipient: me, role: remote?.role ?? vault.role, signerID: addedBy,
                                       recipientKeyVersion: account?.keys.key_version ?? 1, org: vault.orgID))
    }
}
