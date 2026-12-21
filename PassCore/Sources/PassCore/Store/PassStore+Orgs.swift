import Foundation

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

/// What this device remembers about an organisation: entry 1's hash from the invitation, and the last checked state.
nonisolated struct OrgPin: Codable, Sendable {
    var first: String?
    var state: VSPOrg.State?
}

public nonisolated enum Orgs {
    /// The record is wrong, not merely unreachable.
    struct LogProblem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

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

    /// Brings a trusted state up to the server's log. With none, the whole log is replayed and pinned to the
    /// invitation's first hash. Throws rather than skip anything.
    static func advance(_ known: VSPOrg.State?, log: APIClient.OrgLog, org: String, firstHash: String?) throws -> VSPOrg.State {
        var state: VSPOrg.State
        if let known {
            state = known
            let byHash = Dictionary(log.keys.values.map { (VSPOrg.keyHash($0), $0) }, uniquingKeysWith: { a, _ in a })
            for entry in log.entries { state = try VSPOrg.apply(entry, to: state, keys: byHash) }
        } else {
            state = try VSPOrg.verify(log.entries, keys: Array(log.keys.values), pin: firstHash.map { (1, $0) })
        }
        guard state.org == org else { throw LogProblem(message: "This log belongs to another organisation.") }
        return state
    }

    /// The server says where its log ends; it must never be behind, or differ from, what this device already checked.
    static func checkHead(_ state: VSPOrg.State, _ org: APIClient.RemoteOrg) throws {
        if org.log_seq < state.seq || (org.log_seq == state.seq && org.log_head != state.head) {
            throw LogProblem(message: "The organisation's record is older than the one this device already checked.")
        }
    }

    static func vaultBinding(_ vault: String, epoch: Int, user: String, keyVersion: Int) -> VSPOrg.Binding {
        .init(what: .vault, keyID: vault, epoch: epoch, kind: .user, recipientID: user, recipientEpoch: keyVersion)
    }

    /// The organisation's recovery key, if it's the one its signed record names.
    static func recoveryKey(_ org: APIClient.RemoteOrg, _ state: VSPOrg.State) throws -> (xwing: Data, epoch: Int) {
        guard let recovery = org.recovery_public.flatMap({ Data(base64URL: $0) }), let logged = state.recovery,
              logged.epoch == org.recovery_epoch, VSPOrg.xwingKeyHash(recovery) == logged.key_hash else {
            throw LogProblem(message: "The organisation's recovery key doesn't match its signed record.")
        }
        return (recovery, logged.epoch)
    }

    static func recoveryGrant(org: String, _ recovery: (xwing: Data, epoch: Int), vault: String, epoch: Int, key: Data,
                              signer: VaultKeys.Signer) throws -> APIClient.OrgVaultFields.Recovery {
        let to = VSPOrg.Binding(what: .vault, keyID: vault, epoch: epoch, kind: .recovery, recipientID: org, recipientEpoch: recovery.epoch)
        return .init(wrapped: try VSPOrg.wrap(key, forXwing: recovery.xwing, to), epoch: recovery.epoch, grant_signature: try VSP.sign(
            signer.keys, VSPOrg.grantMessage(org: org, to, role: .recovery, vaultKey: key, signer: signer.userID)))
    }

    /// A new organisation vault: its key wrapped for its maker and for the recovery key (checked against the log),
    /// both grants signed.
    static func vaultKeys(_ org: APIClient.RemoteOrg, _ state: VSPOrg.State, vault: String, key: Data, kind: String,
                          me: String, keyVersion: Int, keys: VSP.PrivateKeys) throws -> (wrapped: VSP.WrappedKey, fields: APIClient.OrgVaultFields) {
        let recovery = try recoveryKey(org, state)
        let mine = vaultBinding(vault, epoch: 1, user: me, keyVersion: keyVersion)
        let wrapped = try VSPOrg.wrap(key, forXwing: try keys.publicKeys().xwing, mine)
        return (wrapped, .init(
            org_id: org.id, kind: kind,
            grant_signature: try VSP.sign(keys, VSPOrg.grantMessage(org: org.id, mine, role: .admin, vaultKey: key, signer: me)),
            recovery_key: try recoveryGrant(org: org.id, recovery, vault: vault, epoch: 1, key: key, signer: .init(userID: me, keys: keys))))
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

extension PassStore {
    private static let orgsInfo = "vsp:apple:orgs"
    private func orgsDefaultsKey(_ userID: String) -> String { "orgs.\(userID)" }

    /// Personal vaults, then each organisation's.
    public var vaultGroups: [VaultGroup] { Orgs.groups(vaults, orgs: orgs) }

    public func org(of vault: VaultInfo?) -> OrgInfo? { vault?.orgID.flatMap { id in orgs.first { $0.id == id } } }

    /// The work vault to suggest for a new login: your private one first. nil when it isn't for a work site.
    public func workVault(urls: [String], username: String) -> (org: OrgInfo, vault: VaultInfo)? {
        guard let org = Orgs.workSite(orgs.filter(\.isActive), urls: urls, username: username) else { return nil }
        let editable = vaults.filter { $0.canEdit && $0.orgID == org.id }
        return (editable.first(where: \.isPrivateWork) ?? editable.first).map { (org, $0) }
    }

    // MARK: The signed record

    /// Sealed with the account key, so the record can't be swapped quietly on disk.
    private func loadOrgPins() -> [String: OrgPin] {
        if let orgPins { return orgPins }
        var pins: [String: OrgPin] = [:]
        if let accountKey, let userID = account?.keys.user_id,
           let raw = Shared.defaults.data(forKey: orgsDefaultsKey(userID)),
           let envelope = try? JSONDecoder().decode(VSP.Envelope.self, from: raw),
           let decoded = try? VSP.decryptJSON([String: OrgPin].self, VSP.hkdf(accountKey, info: Self.orgsInfo), envelope, aad: Self.orgsInfo) {
            pins = decoded
        }
        orgPins = pins
        return pins
    }

    private func pinOrg(_ id: String, _ change: (inout OrgPin) -> Void) {
        var pins = loadOrgPins()
        change(&pins[id, default: OrgPin()])
        orgPins = pins
        if let accountKey, let userID = account?.keys.user_id,
           let sealed = try? VSP.encryptJSON(VSP.hkdf(accountKey, info: Self.orgsInfo), pins, aad: Self.orgsInfo),
           let data = try? JSONEncoder().encode(sealed) {
            Shared.defaults.set(data, forKey: orgsDefaultsKey(userID))
        }
    }

    /// What they ask this app to do.
    public var rules: OrgRules { OrgRules(orgs.map(\.remote)) }

    /// An organisation holds its vaults back because this device signed in before two-step sign-in was on. Asks once per
    /// unlock whether it is now; true means sync again, to get the vaults.
    func twoStepIsOn() async -> Bool {
        guard !askedTwoStep, orgs.contains(where: { $0.withheld.contains("two_step") }) else { return false }
        askedTwoStep = true
        guard let access = try? await freshCloudAccess() else { return false }
        return (try? await api.checkTwoStep(cloudToken: access)) ?? false
    }

    /// Checks each organisation's record up to where the server says it ends. Never throws: problems are shown.
    func checkOrgs() async {
        for org in cache.orgs ?? [] where org.status == "active" {
            do {
                try await advance(org)
                orgProblems[org.id] = nil
            } catch is CancellationError {
                return
            } catch is APIClient.Failure {
                // Offline or a server error isn't evidence of anything; a record that fails its checks is
                orgProblems[org.id] = "Its signed record couldn't be checked. Sync to try again."
            } catch VSPOrg.LogError.unsupported {
                orgProblems[org.id] = "Update VaultSpec Pass to use this organisation."
            } catch {
                orgProblems[org.id] = "Its signed record doesn't check out. Don't use it until you've asked an owner and VaultSpec support."
            }
        }
    }

    private func advance(_ org: APIClient.RemoteOrg) async throws {
        let pin = loadOrgPins()[org.id] ?? OrgPin()
        if let state = pin.state {
            try Orgs.checkHead(state, org)
            if state.seq == org.log_seq { return }
        }
        let log = try await api.orgLog(org.id, after: pin.state?.seq ?? 0)
        guard let privateKeys, let me = account?.keys.user_id else { throw CancellationError() }   // locked meanwhile
        let state = try Orgs.advance(pin.state, log: log, org: org.id, firstHash: pin.first)
        if let mine = state.members[me], mine.key_hash != VSPOrg.keyHash(try privateKeys.publicKeys()) {
            throw Orgs.LogProblem(message: "It names other keys as yours.")
        }
        // It may have grown since the sync answered, but never be shorter than that answer said
        if state.seq < org.log_seq || (state.seq == org.log_seq && state.head != org.log_head) {
            throw Orgs.LogProblem(message: "Part of it is missing.")
        }
        pinOrg(org.id) { $0.state = state }
    }

    func checked(_ id: String) throws -> (org: OrgInfo, state: VSPOrg.State) {
        guard let org = orgs.first(where: { $0.id == id }), org.isActive else { throw Failure.message("You don't have access to this organisation.") }
        guard org.problem == nil, let state = loadOrgPins()[id]?.state else {
            throw Failure.message(org.problem ?? "Its signed record hasn't been checked yet. Sync and try again.")
        }
        return (org, state)
    }

    /// Inside an organisation, its signed record says which keys are someone's.
    func checkInLog(_ person: Person, org: String) throws {
        guard let entry = try checked(org).state.members[person.id] else {
            throw Failure.message("\(person.email) isn't confirmed in the organisation yet.")
        }
        guard entry.key_hash == person.keyHash else {
            throw Failure.message("\(person.email)'s key isn't the one the organisation confirmed. Don't share with them until an admin has checked.")
        }
    }

    // MARK: Work vaults

    /// A vault that belongs to the organisation. It isn't in `vaults` until the next sync.
    func postOrgVault(_ id: String, org: String, kind: String, name: String, icon: String) async throws {
        guard let privateKeys, let account else { throw Failure.message("Unlock first.") }
        let (info, state) = try checked(org)
        let key = Data.random(32)
        let (wrapped, fields) = try Orgs.vaultKeys(info.remote, state, vault: id, key: key, kind: kind, me: account.keys.user_id,
                                                   keyVersion: account.keys.key_version, keys: privateKeys)
        try await api.createVault(id: id, metadata: try vaultMetadata(key, id: id, name: name, icon: icon), wrappedKey: wrapped, org: fields)
    }

    /// Every active member has a private work vault; whichever of their devices syncs first makes it.
    /// - Returns: whether one was made, so it needs another sync.
    func makePrivateVaults() async -> Bool {
        var made = false
        for org in orgs where org.isActive && !org.remote.frozen && org.problem == nil {
            if cache.vaults.values.contains(where: { $0.org_id == org.id && $0.kind == "private" }) { continue }
            // Another device may have made it a moment ago: the server refuses a second, and the next sync brings the first
            if (try? await postOrgVault(UUID().uuidString.lowercased(), org: org.id, kind: "private", name: "Private", icon: "work")) != nil {
                made = true
            }
        }
        return made
    }

    // MARK: Invitations

    /// The invitation names the organisation's first log entry; from then on only that organisation's record is accepted.
    public func accept(_ invite: APIClient.OrgInvite) async throws {
        pinOrg(invite.org_id) { $0.first = invite.log_hash }
        try await api.answerOrgInvite(invite.id, accept: true)
        orgInvites.removeAll { $0.id == invite.id }
        await syncAfterChange()
    }

    public func decline(_ invite: APIClient.OrgInvite) async throws {
        try await api.answerOrgInvite(invite.id, accept: false)
        orgInvites.removeAll { $0.id == invite.id }
    }

    /// Colleagues a work vault can be shared with.
    public func colleagues(for vault: VaultInfo) async throws -> [APIClient.OrgPerson] {
        guard let org = vault.orgID else { return [] }
        let present = Set(try await api.members(vault: vault.id).members.map(\.user_id))
        return try await api.orgPeople(org).filter { $0.status == "active" && !present.contains($0.user_id) }
    }

    /// Fetched fresh; `share` checks the key against the signed record.
    public func share(_ vault: VaultInfo, withColleague id: String, role: String) async throws {
        fetchedKeys[id] = nil
        try await share(vault, with: try await keys(of: id), role: role)
    }
}
