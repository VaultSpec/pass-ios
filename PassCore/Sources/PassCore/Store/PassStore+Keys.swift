import Foundation

/// A team a vault is shared with.
public nonisolated struct VaultTeamView: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let role: String
    public let addedByEmail: String?
    public let grant: GrantStatus
}

/// Using, checking and changing vault keys, and opening vaults through teams (business plan B3).
extension PassStore {
    private static let vaultPinsInfo = "vsp:apple:vault-keys"
    private func vaultPinsKey(_ userID: String) -> String { "vaultKeys.\(userID)" }
    static let keyUnchecked = "This vault's new key couldn't be checked, so nothing was saved. Sync and try again, or ask whoever manages the vault."

    private var signer: VaultKeys.Signer {
        get throws {
            guard let privateKeys, let me = account?.keys.user_id else { throw Failure.message("Unlock first.") }
            return .init(userID: me, keys: privateKeys)
        }
    }

    func forgetKeys() {
        vaultPins = nil
        keyProblems = [:]
        teamSeeds = [:]
    }

    // MARK: Opening

    /// A version of a team's key that was wrapped for you.
    private func teamSeed(_ team: APIClient.MyTeam, epoch: Int) -> Data? {
        guard let privateKeys, let account, let wrapped = team.keys[String(epoch)] else { return nil }
        let id = "\(team.id):\(epoch):\(wrapped.kem)"
        if let known = teamSeeds[id] { return known }
        let seed = try? VSPOrg.unwrap(wrapped, withXwingSeed: privateKeys.xwing, VaultKeys.seedBinding(
            team.id, epoch: epoch, .user, id: account.keys.user_id, recipientEpoch: account.keys.key_version))
        teamSeeds[id] = seed
        return seed
    }

    /// The vault's key, from your own copy or through any of your teams.
    func openKey(_ vault: APIClient.RemoteVault) -> Data? {
        guard let privateKeys, let account else { return nil }
        let epoch = vault.key_epoch ?? 1
        if let wrapped = vault.wrapped_key {
            // Organisation vaults, and personal ones whose key changed, use the §8.1 wrap, never §6
            return vault.org_id == nil && epoch == 1
                ? try? VSP.unwrapVaultKey(wrapped, with: privateKeys, vault: vault.id, user: account.keys.user_id)
                : try? VSPOrg.unwrap(wrapped, withXwingSeed: privateKeys.xwing, Orgs.vaultBinding(
                    vault.id, epoch: epoch, user: account.keys.user_id, keyVersion: account.keys.key_version))
        }
        let mine = cache.orgs?.first { $0.id == vault.org_id }?.teams ?? []
        for route in vault.teams ?? [] {
            guard let team = mine.first(where: { $0.id == route.team_id }), let seed = teamSeed(team, epoch: route.team_epoch) else { continue }
            if let key = try? VSPOrg.unwrap(route.wrapped_key, withXwingSeed: seed, VaultKeys.teamBinding(
                vault.id, epoch: epoch, team: team.id, teamEpoch: route.team_epoch)) { return key }
        }
        return nil
    }

    // MARK: Checking before writing

    private func readVaultPins() -> [String: VaultKeys.Pin] {
        guard let accountKey, let userID = account?.keys.user_id, let raw = Shared.defaults.data(forKey: vaultPinsKey(userID)),
              let envelope = try? JSONDecoder().decode(VSP.Envelope.self, from: raw) else { return [:] }
        return (try? VSP.decryptJSON([String: VaultKeys.Pin].self, VSP.hkdf(accountKey, info: Self.vaultPinsInfo), envelope, aad: Self.vaultPinsInfo)) ?? [:]
    }

    /// Sealed with the account key. Read again first: AutoFill may have accepted a newer key meanwhile.
    private func saveVaultPins(_ changed: [String: VaultKeys.Pin]) {
        guard !changed.isEmpty, let accountKey, let userID = account?.keys.user_id else { return }
        let pins = readVaultPins().merging(changed) { $1.epoch >= $0.epoch ? $1 : $0 }
        vaultPins = pins
        if let sealed = try? VSP.encryptJSON(VSP.hkdf(accountKey, info: Self.vaultPinsInfo), pins, aad: Self.vaultPinsInfo),
           let data = try? JSONEncoder().encode(sealed) { Shared.defaults.set(data, forKey: vaultPinsKey(userID)) }
    }

    /// Before writing with a key: someone entitled to give it must have signed it, and it can't be older than one this
    /// device already checked. Without this, the server could have us seal things with a key it knows.
    func checkKey(_ vault: VaultInfo) async throws {
        if let pin = try await newPin(vault) { saveVaultPins([vault.id: pin]) }
    }

    /// nil when there's nothing new to remember.
    private func newPin(_ vault: VaultInfo) async throws -> VaultKeys.Pin? {
        let pins = vaultPins ?? readVaultPins(), pin = pins[vault.id]
        vaultPins = pins
        guard vault.epoch >= pin?.epoch ?? 1 else { throw Failure.message(Self.keyUnchecked) }
        // Before its first change, a personal vault's key may come from an app that didn't sign grants yet
        if vault.epoch == 1, vault.orgID == nil { return nil }
        let commitment = VSPOrg.keyCommitment(vault.key)
        if let pin, pin.epoch == vault.epoch, pin.key == commitment { return nil }
        guard let remote = cache.vaults[vault.id], let account else { throw Failure.message(Self.keyUnchecked) }
        let me = account.keys.user_id
        var problem = Self.keyUnchecked
        var routes: [(by: String, team: APIClient.TeamRoute?)] = (remote.teams ?? []).map { ($0.added_by, $0) }
        if remote.wrapped_key != nil, let by = remote.added_by { routes.insert((by, nil), at: 0) }
        for (by, team) in routes {                                 // any one good grant for this key is enough
            let giver = by == me ? nil : try? await keys(of: by)
            guard let signerKeys = by == me ? account.keys.public_keys : giver?.keys else { continue }
            let status = if let team { teamGrant(vault, team, signer: signerKeys) } else {
                Sharing.checkGrant(remote.grant_signature, signer: signerKeys, vaultKey: vault.key, vault: vault.id, epoch: vault.epoch,
                                   recipient: me, role: VaultKeys.grantRole(remote.role), signerID: by,
                                   recipientKeyVersion: account.keys.key_version, org: vault.orgID)
            }
            guard case .verified = status else { continue }
            if let giver {
                if let org = vault.orgID {
                    guard (try? checkInLog(giver, org: org)) != nil else { continue }
                } else if giver.keyStatus == .changed {
                    problem = "\(giver.email)'s key changed. Compare fingerprints before saving to this vault."
                    continue
                }
            }
            return .init(epoch: vault.epoch, key: commitment)
        }
        throw Failure.message(problem)
    }

    /// Checked ahead of time, so AutoFill and saving don't have to wait for it. Problems are said when someone saves.
    private func checkNewKeys() async {
        var found: [String: VaultKeys.Pin] = [:]
        for vault in vaults where vault.writes { if let pin = try? await newPin(vault) { found[vault.id] = pin } }
        saveVaultPins(found)
    }

    func teamGrant(_ vault: VaultInfo, _ g: APIClient.TeamRoute, signer: VSP.PublicKeys) -> GrantStatus {
        VaultKeys.checkTeamGrant(g.grant_signature, signer: signer, signerID: g.added_by, team: g.team_id, teamEpoch: g.team_epoch, role: g.role,
                                 vault: vault.id, org: vault.orgID, key: vault.key, epoch: vault.epoch)
    }

    /// Does something with a vault's current key, whatever copy of the vault a screen is holding. If the key changed
    /// since this device last synced, it fetches the new one and tries once more; nothing was saved under the old one.
    func withKey<T>(_ vaultID: String, _ run: (VaultInfo) async throws -> T) async throws -> T {
        func once() async throws -> T {
            guard let current = vaults.first(where: { $0.id == vaultID }) else { throw Failure.message("You no longer have access to this vault.") }
            try await checkKey(current)
            return try await run(current)
        }
        do { return try await once() } catch let failure as APIClient.Failure where failure.code == "key_changed" {
            await syncAfterChange()
            do { return try await once() } catch let again as APIClient.Failure where again.code == "key_changed" { throw Failure.keyChanged }
        }
    }

    /// Seals an item with its vault's current key and sends it. Every item write goes through here.
    func sealAndSend<T>(_ payload: ItemPayload, vault vaultID: String, id: String,
                        _ send: (VaultInfo, VSPOrg.SealedItem) async throws -> T) async throws -> T {
        try await withKey(vaultID) { vault in
            guard vault.canEdit else { throw readOnly(vaultID) }
            do {
                return try await send(vault, try Self.sealItem(payload, vault: vault, id: id, personalV2: cache.personal_key_changes ?? false))
            } catch {
                await noticeReadOnly(error, vaultID)
                throw error
            }
        }
    }

    /// Version 2, except in personal vaults until everyone's apps can read it (the server says when).
    nonisolated static func sealItem(_ payload: ItemPayload, vault: VaultInfo, id: String, personalV2: Bool) throws -> VSPOrg.SealedItem {
        if vault.epoch == 1, vault.orgID == nil, !personalV2 {
            let sealed = try VSP.encryptJSON(vault.key, payload, aad: VSP.AAD.item(vault: vault.id, item: id))
            return .init(v: sealed.v, e: nil, k: nil, n: sealed.n, c: sealed.c)
        }
        return try VSPOrg.sealItem(try JSONEncoder().encode(payload), vaultKey: vault.key, epoch: vault.epoch, vault: vault.id, item: id)
    }

    // MARK: Changing keys

    /// Changes every key that needs it and that this app can change: teams' first, because a vault's new key is
    /// wrapped for them. Runs after each sync, one at a time.
    func changeStaleKeys() async {
        guard !changingKeys, phase == .unlocked else { return }
        changingKeys = true
        defer { changingKeys = false }
        await checkNewKeys()
        for org in orgs where org.isActive && org.problem == nil && !org.remote.frozen {
            guard let state = try? checked(org.id).state else { continue }
            for (id, team) in state.teams where team.stale {
                guard phase == .unlocked else { return }
                guard ["owner", "admin"].contains(org.remote.role) || team.members[account?.keys.user_id ?? ""] == .manager else { continue }
                try? await changeTeamKey(org.id, team: id)         // the next sync tries again; its vaults say what they wait for
            }
        }
        let problems = keyProblems
        var again = false
        for vault in vaults where vault.needsNewKey {
            guard phase == .unlocked else { return }
            do {
                try await changeKey(vault.id)
                keyProblems[vault.id] = nil
                again = true
            } catch is CancellationError { return
            } catch let failure as APIClient.Failure where failure.code == "offline" { return
            } catch { keyProblems[vault.id] = error.localizedDescription }
        }
        if again { await syncAfterChange() } else if keyProblems != problems { rebuild() }
    }

    /// One request, all or nothing: closing the app halfway changes nothing, and the next sync starts again.
    private func changeKey(_ vaultID: String, tries: Int = 3) async throws {
        guard let vault = vaults.first(where: { $0.id == vaultID }), vault.needsNewKey, let remote = cache.vaults[vaultID],
              let metadata = remote.metadata, let account else { return }   // another device was first
        let signer = try signer, me = account.keys.user_id
        let organisation = try vault.orgID.map { try checked($0) }
        let current = try await api.members(vault: vaultID)
        var teams: [VaultKeys.Team] = []
        if let shared = current.teams, !shared.isEmpty, let organisation {
            let all = try await api.orgTeams(organisation.org.id)
            for g in shared {
                guard let team = all.first(where: { $0.id == g.team_id }), let xwing = VaultKeys.checkedPublic(team, organisation.state) else {
                    throw Failure.message("The key of \(g.name) doesn't match the signed record. Sync and try again.")
                }
                if organisation.state.teams[team.id]?.stale != false {
                    throw Failure.message("Waiting for a new key for \(g.name). One of its managers, or an owner or admin, makes it by opening Pass.")
                }
                teams.append(.init(id: team.id, epoch: team.epoch, xwing: xwing, role: g.role))
            }
        }
        var members: [VaultKeys.Recipient] = []
        for m in current.members {
            if m.user_id == me {
                members.append(.init(userID: me, keyVersion: account.keys.key_version, xwing: account.keys.public_keys.xwing, role: m.role))
                continue
            }
            fetchedKeys[m.user_id] = nil
            let person = try await keys(of: m.user_id)
            if let org = vault.orgID { try checkInLog(person, org: org) } else if person.keyStatus == .changed {
                throw Failure.message("\(person.email)'s key changed. Compare fingerprints with them, or remove them, to finish changing this vault's key.")
            }
            members.append(.init(userID: person.id, keyVersion: person.keyVersion, xwing: person.keys.xwing, role: m.role))
        }
        let recovery = try organisation.map { try Orgs.recoveryKey($0.org.remote, $0.state) }
        let items = cache.items.values.filter { $0.vault_id == vaultID && $0.data != nil }
        let body: APIClient.VaultKeyChange
        do {
            body = try await Task.detached(priority: .utility) { [members, teams] in
                try VaultKeys.change(vault: vaultID, org: vault.orgID, key: vault.key, epoch: vault.epoch, metadata: metadata, items: items,
                                     members: members, teams: teams, recovery: recovery, signer: signer)
            }.value
        } catch VSP.Failure.decryption {
            throw Failure.message("An item in this vault can't be opened, so its key wasn't changed. Contact VaultSpec support.")
        }
        do { try await api.changeVaultKey(vaultID, body) } catch let failure as APIClient.Failure where failure.status == 409 && tries > 1 {
            await syncAfterChange()                                // something changed meanwhile
            try await changeKey(vaultID, tries: tries - 1)
        }
    }

    /// After someone left a team: a new key for it, for everyone still in it.
    private func changeTeamKey(_ orgID: String, team teamID: String, tries: Int = 2) async throws {
        let signer = try signer, (org, state) = try checked(orgID)
        guard let account, let known = state.teams[teamID], known.stale,
              let team = try await api.orgTeams(orgID).first(where: { $0.id == teamID }) else { return }
        let seed = Data.random(32), xwing = try VSPOrg.xwingPublicKey(seed), epoch = known.epoch + 1
        let recovery = try Orgs.recoveryKey(org.remote, state)
        var members: [String: APIClient.TeamKeyChange.Member] = [:]
        for m in team.members {
            guard known.members[m.user_id] != nil else { throw Failure.message("\(m.email) isn't in \(team.name) in the signed record.") }
            var version = account.keys.key_version, to = account.keys.public_keys.xwing
            if m.user_id != signer.userID {
                fetchedKeys[m.user_id] = nil
                let person = try await keys(of: m.user_id)
                try checkInLog(person, org: orgID)
                (version, to) = (person.keyVersion, person.keys.xwing)
            }
            members[m.user_id] = .init(wrapped: try VSPOrg.wrap(seed, forXwing: to, VaultKeys.seedBinding(
                teamID, epoch: epoch, .user, id: m.user_id, recipientEpoch: version)), key_version: version)
        }
        let body = APIClient.TeamKeyChange(
            entry: try VSPOrg.newEntry(signer.keys, org: orgID, after: state, signer: signer.userID, .team, [teamID, String(epoch), VSPOrg.xwingKeyHash(xwing)]),
            public: xwing.base64URL,
            recovery: .init(wrapped: try VSPOrg.wrap(seed, forXwing: recovery.xwing, VaultKeys.seedBinding(
                teamID, epoch: epoch, .recovery, id: orgID, recipientEpoch: recovery.epoch)), epoch: recovery.epoch),
            members: members)
        do { try await api.changeTeamKey(orgID, team: teamID, body) } catch let failure as APIClient.Failure where failure.status == 409 && tries > 1 {
            await syncAfterChange()
            return try await changeTeamKey(orgID, team: teamID, tries: tries - 1)
        }
        await syncAfterChange()
    }

    // MARK: Sharing with teams

    /// Teams a work vault can be shared with; only those whose key is the one the signed record names.
    public func teams(for vault: VaultInfo) async throws -> [APIClient.RemoteTeam] {
        guard let org = vault.orgID else { return [] }
        let state = try checked(org).state, present = Set(try await api.members(vault: vault.id).teams?.map(\.team_id) ?? [])
        return try await api.orgTeams(org).filter { !present.contains($0.id) && VaultKeys.checkedPublic($0, state) != nil }
    }

    /// Shares a work vault with a team, or changes the team's role.
    public func share(_ vault: VaultInfo, withTeam teamID: String, role: String) async throws {
        guard let orgID = vault.orgID, vault.canShare else { throw Failure.message("Only a work vault's admins can share it with a team.") }
        func send() async throws {
            try await withKey(vault.id) { v in
                let state = try checked(orgID).state
                guard let team = try await api.orgTeams(orgID).first(where: { $0.id == teamID }) else { throw Failure.message("That team was removed.") }
                guard let xwing = VaultKeys.checkedPublic(team, state) else {
                    throw Failure.message("This team's key doesn't match the signed record. Sync and try again.")
                }
                let sealed = try VaultKeys.forTeam(.init(id: teamID, epoch: team.epoch, xwing: xwing, role: role),
                                                   vault: v.id, org: orgID, key: v.key, epoch: v.epoch, signer: try signer)
                try await api.shareWithTeam(vault: v.id, team: teamID, role: role, key: sealed, keyEpoch: v.epoch)
            }
        }
        do { try await send() } catch let failure as APIClient.Failure where failure.code == "team_key_changed" {
            await syncAfterChange()
            try await send()
        }
        await syncAfterChange()
    }

    public func remove(team teamID: String, from vault: VaultInfo) async throws {
        try await api.unshareWithTeam(vault: vault.id, team: teamID)
        await syncAfterChange()
    }
}
