import CryptoKit
import Foundation

/// Sharing and organisations (FE/spec/protocol.md §8, draft).
///
/// Mirrors the reference in BE/shared/vaultspec_shared/orgs.py step by step; OrgVectorTests checks every
/// value in spec/org-vectors.json.
public nonisolated enum VSPOrg {
    /// An id, version or role that can't go into a signed message or a binding.
    public enum Failure: Error { case badField }

    // MARK: Field formats
    // Signed messages and AADs join fields with ":", so a field may never contain one.

    private static func isHex(_ text: some StringProtocol) -> Bool {
        text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func isUUID(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        return parts.map(\.utf8.count) == [8, 4, 4, 4, 12] && parts.allSatisfy { isHex($0) }
    }

    private static func isHash(_ text: String) -> Bool { text.utf8.count == 64 && isHex(text) }

    private static func isNumber(_ text: String) -> Bool {
        (1...9).contains(text.utf8.count) && text.utf8.first != 48 && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func uuid(_ value: String) throws -> String {
        guard isUUID(value) else { throw Failure.badField }
        return value
    }

    private static func number(_ value: Int) throws -> String {
        guard isNumber(String(value)) else { throw Failure.badField }
        return String(value)
    }

    private static func sha256(_ data: Data) -> String { Data(SHA256.hash(data: data)).hex }

    // MARK: Wrapped keys (§8.1)

    public enum KeyType: String, Codable, Sendable {
        case vault = "vault-key", team = "team-key", recovery = "org-recovery-key"

        var recipients: [RecipientKind] {
            switch self {
            case .vault: [.user, .team, .recovery]
            case .team: [.user, .recovery]
            case .recovery: [.user]
            }
        }
    }

    public enum RecipientKind: String, Codable, Sendable { case user, team, recovery }

    /// What a wrapped key is, its version, and exactly which recipient key it was made for.
    public struct Binding: Equatable, Sendable {
        public var what: KeyType
        public var keyID: String
        public var epoch: Int
        public var kind: RecipientKind
        public var recipientID: String
        public var recipientEpoch: Int

        public init(what: KeyType, keyID: String, epoch: Int, kind: RecipientKind, recipientID: String, recipientEpoch: Int) {
            self.what = what; self.keyID = keyID; self.epoch = epoch
            self.kind = kind; self.recipientID = recipientID; self.recipientEpoch = recipientEpoch
        }

        public func aad() throws -> String {
            guard what.recipients.contains(kind) else { throw Failure.badField }
            return "vsp:v1:\(what.rawValue):\(try uuid(keyID)):\(try number(epoch)):"
                + "\(kind.rawValue):\(try uuid(recipientID)):\(try number(recipientEpoch))"
        }
    }

    /// `recipientXwing` is a person's, a team's or the recovery key's public key. Team and recovery private keys
    /// are 32-byte X-Wing seeds, wrapped like vault keys.
    public static func wrap(_ key: Data, forXwing recipientXwing: Data, _ binding: Binding) throws -> VSP.WrappedKey {
        let aad = try binding.aad()
        guard key.count == 32 else { throw VSP.Failure.badKey }
        let result = try XWingMLKEM768X25519.PublicKey(rawRepresentation: recipientXwing).encapsulate()
        let kek = VSP.hkdf(result.sharedSecret.withUnsafeBytes { Data($0) }, info: "vsp:v1:\(binding.what.rawValue)")
        let sealed = try VSP.seal(kek, key, aad: aad)
        return VSP.WrappedKey(v: VSP.version, kem: result.encapsulated.base64URL, n: sealed.n, c: sealed.c)
    }

    public static func unwrap(_ wrapped: VSP.WrappedKey, withXwingSeed seed: Data, _ binding: Binding) throws -> Data {
        let aad = try binding.aad()
        guard let kem = Data(base64URL: wrapped.kem) else { throw VSP.Failure.decryption }
        let secret: SymmetricKey
        do {
            secret = try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil).decapsulate(kem)
        } catch { throw VSP.Failure.decryption }
        let kek = VSP.hkdf(secret.withUnsafeBytes { Data($0) }, info: "vsp:v1:\(binding.what.rawValue)")
        let key = try VSP.open(kek, VSP.Envelope(v: wrapped.v, n: wrapped.n, c: wrapped.c), aad: aad)
        guard key.count == 32 else { throw VSP.Failure.decryption }
        return key
    }

    /// The public key of a team's or the recovery key's seed.
    static func xwingPublicKey(_ seed: Data) throws -> Data {
        try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil).publicKey.rawRepresentation
    }

    private static func kitAAD(org: String, epoch: Int) throws -> String {
        "vsp:v1:org-recovery-kit:\(try uuid(org)):\(try number(epoch))"
    }

    /// The printed kit holds `kitKey` (as text, like a personal recovery key), never the recovery key itself.
    public static func sealRecoveryKit(_ kitKey: Data, recoverySeed: Data, org: String, epoch: Int, nonce: Data? = nil) throws -> VSP.Envelope {
        try VSP.seal(kitKey, recoverySeed, aad: kitAAD(org: org, epoch: epoch), nonce: nonce)
    }

    public static func openRecoveryKit(_ kitKey: Data, _ envelope: VSP.Envelope, org: String, epoch: Int) throws -> Data {
        try VSP.open(kitKey, envelope, aad: kitAAD(org: org, epoch: epoch))
    }

    // MARK: Items (§8.2)

    /// A stored item in either format: version 1 is sealed with the vault key; version 2 has its own key `k`,
    /// sealed with the vault key of epoch `e`.
    public struct SealedItem: Codable, Equatable, Sendable {
        public struct Key: Codable, Equatable, Sendable { public var n: String; public var c: String }
        public var v: Int
        public var e: Int?
        public var k: Key?
        public var n: String
        public var c: String
    }

    private static func itemKeyAAD(_ vault: String, _ item: String, _ epoch: Int) throws -> String {
        "vsp:v2:item-key:\(try uuid(vault)):\(try uuid(item)):\(try number(epoch))"
    }

    private static func itemAAD(_ vault: String, _ item: String) throws -> String {
        "vsp:v2:item:\(try uuid(vault)):\(try uuid(item))"
    }

    /// The item key is new on every save. Keys and nonces are parameters for test vectors only.
    public static func sealItem(_ plaintext: Data, vaultKey: Data, epoch: Int, vault: String, item: String,
                                itemKey: Data? = nil, keyNonce: Data? = nil, nonce: Data? = nil) throws -> SealedItem {
        let itemKey = itemKey ?? Data.random(32)
        let k = try VSP.seal(vaultKey, itemKey, aad: itemKeyAAD(vault, item, epoch), nonce: keyNonce)
        let body = try VSP.seal(itemKey, plaintext, aad: itemAAD(vault, item), nonce: nonce)
        return SealedItem(v: 2, e: epoch, k: .init(n: k.n, c: k.c), n: body.n, c: body.c)
    }

    private static func itemKey(_ data: SealedItem, vaultKey: Data, epoch: Int, vault: String, item: String) throws -> Data {
        guard data.v == 2, data.e == epoch, let k = data.k else { throw VSP.Failure.decryption }
        return try VSP.open(vaultKey, VSP.Envelope(v: VSP.version, n: k.n, c: k.c), aad: itemKeyAAD(vault, item, epoch))
    }

    /// Opens both formats. Version 1 items exist only at epoch 1.
    public static func openItem(_ data: SealedItem, vaultKey: Data, epoch: Int, vault: String, item: String) throws -> Data {
        if data.v == 1 {
            guard epoch == 1 else { throw VSP.Failure.decryption }
            return try VSP.open(vaultKey, VSP.Envelope(v: 1, n: data.n, c: data.c), aad: VSP.AAD.item(vault: vault, item: item))
        }
        let key = try itemKey(data, vaultKey: vaultKey, epoch: epoch, vault: vault, item: item)
        return try VSP.open(key, VSP.Envelope(v: VSP.version, n: data.n, c: data.c), aad: itemAAD(vault, item))
    }

    /// The item under the vault's next key. Version 2 re-wraps the item key; version 1 is sealed again as 2.
    public static func rewrapItem(_ data: SealedItem, from oldKey: Data, epoch: Int, to newKey: Data, vault: String,
                                  item: String, keyNonce: Data? = nil) throws -> SealedItem {
        if data.v == 1 {
            let plaintext = try openItem(data, vaultKey: oldKey, epoch: epoch, vault: vault, item: item)
            return try sealItem(plaintext, vaultKey: newKey, epoch: epoch + 1, vault: vault, item: item)
        }
        let key = try itemKey(data, vaultKey: oldKey, epoch: epoch, vault: vault, item: item)
        let k = try VSP.seal(newKey, key, aad: itemKeyAAD(vault, item, epoch + 1), nonce: keyNonce)
        return SealedItem(v: 2, e: epoch + 1, k: .init(n: k.n, c: k.c), n: data.n, c: data.c)
    }

    // MARK: Grants (§8.3)

    public enum GrantRole: String, Codable, Sendable { case viewer, editor, admin, recovery }

    /// Reveals nothing about a random 32-byte key, but lets a recipient check they got the signed one.
    public static func keyCommitment(_ key: Data) -> String { VSP.hkdf(key, info: "vsp:v1:key-commitment").hex }

    /// `org` is nil for a vault that belongs to a person. `binding` is the wrapped vault key this grant goes with.
    public static func grantMessage(org: String?, _ binding: Binding, role: GrantRole, vaultKey: Data, signer: String) throws -> Data {
        guard binding.what == .vault, (binding.kind == .recovery) == (role == .recovery) else { throw Failure.badField }
        return Data([
            "vsp:v1:grant", try org.map(uuid) ?? "personal", try uuid(binding.keyID), try number(binding.epoch),
            binding.kind.rawValue, try uuid(binding.recipientID), try number(binding.recipientEpoch),
            role.rawValue, keyCommitment(vaultKey), try uuid(signer),
        ].joined(separator: ":").utf8)
    }

    // MARK: Organisation log (§8.4)

    public enum Role: String, Codable, Sendable {
        case owner, admin, billing, auditor, member
        var managedByAdmins: Bool { self != .owner && self != .admin }
    }

    public enum TeamRole: String, Codable, Sendable { case member, manager }

    public enum EntryType: String, Sendable {
        case create, member, remove, team, recovery
        case teamMember = "team-member", teamRemove = "team-remove"

        fileprivate var fields: [Field] {
            switch self {
            case .create, .recovery: [.number, .hash]
            case .member: [.uuid, .role, .number, .hash]
            case .remove, .teamRemove: [.uuid]
            case .team: [.uuid, .number, .hash]
            case .teamMember: [.uuid, .uuid, .teamRole]
            }
        }
    }

    fileprivate enum Field { case uuid, number, hash, role, teamRole }

    /// Apps must stop at one of these, never skip the entry.
    public enum LogError: String, Error, Sendable { case unsupported, invalid, chain, signature, forbidden, rollback }

    public struct Entry: Codable, Equatable, Sendable {
        public var v: Int
        public var org: String
        public var seq: Int
        public var prev: String
        public var signer: String
        public var type: String
        public var args: [String]
        public var sig: VSP.Signature?

        fileprivate var message: Data {
            Data((["vsp:v1:org-log", org, String(seq), prev, signer, type] + args).joined(separator: ":").utf8)
        }

        /// Leaves the signature out: ML-DSA signatures of one message differ each time.
        public var hash: String { sha256(message) }

        fileprivate func checkedType() throws(LogError) -> EntryType {
            guard v == VSP.version, let type = EntryType(rawValue: type) else { throw .unsupported }
            guard args.count == type.fields.count, isUUID(org), isUUID(signer), isHash(prev), isNumber(String(seq)) else { throw .invalid }
            for (field, arg) in zip(type.fields, args) {
                let valid = switch field {
                case .uuid: isUUID(arg)
                case .number: isNumber(arg)
                case .hash: isHash(arg)
                case .role, .teamRole: true
                }
                guard valid else { throw .invalid }
            }
            for (field, arg) in zip(type.fields, args) {
                if field == .role, Role(rawValue: arg) == nil { throw .unsupported }
                if field == .teamRole, arg != "none", TeamRole(rawValue: arg) == nil { throw .unsupported }
            }
            return type
        }
    }

    public struct State: Codable, Equatable, Sendable {
        public struct Member: Codable, Equatable, Sendable { public var role: Role; public var key_version: Int; public var key_hash: String }
        public struct Team: Codable, Equatable, Sendable {
            public var epoch: Int
            public var key_hash: String
            /// Someone left since this key was made, so the team needs a new one.
            public var stale: Bool
            public var members: [String: TeamRole]

            fileprivate mutating func drop(_ user: String) { if members.removeValue(forKey: user) != nil { stale = true } }
        }
        public struct Recovery: Codable, Equatable, Sendable { public var epoch: Int; public var key_hash: String; public var stale: Bool }

        public var org: String
        public var seq: Int
        public var head: String
        public var members: [String: Member]
        public var teams: [String: Team]
        public var removed_teams: [String]
        public var recovery: Recovery?
    }

    public static func keyHash(_ keys: VSP.PublicKeys) -> String { sha256(keys.encoded) }
    /// The same for a team's or the recovery key, which have only an X-Wing key.
    public static func xwingKeyHash(_ xwing: Data) -> String { sha256(xwing) }

    /// The next signed entry after `state` (nil to create the organisation).
    public static func newEntry(_ keys: VSP.PrivateKeys, org: String, after state: State?, signer: String, _ type: EntryType,
                                _ args: [String]) throws -> Entry {
        var entry = Entry(v: VSP.version, org: org, seq: (state?.seq ?? 0) + 1, prev: state?.head ?? genesis,
                          signer: signer, type: type.rawValue, args: args, sig: nil)
        _ = try entry.checkedType()
        entry.sig = try VSP.sign(keys, entry.message)
        return entry
    }

    public static let genesis = String(repeating: "0", count: 64)

    /// Checks one entry against the state before it and returns the state after it. `keys` maps `keyHash` to the
    /// public keys the server supplied; they're trusted only because their hash is in the log. The order of checks
    /// is part of the protocol: format, chain, signer, signature, then the rules for the entry's type.
    public static func apply(_ entry: Entry, to before: State?, keys: [String: VSP.PublicKeys]) throws(LogError) -> State {
        let type = try entry.checkedType()
        let signerHash: String
        if let before {
            guard entry.org == before.org, entry.seq == before.seq + 1, entry.prev == before.head else { throw .chain }
            guard let signer = before.members[entry.signer] else { throw .forbidden }
            signerHash = signer.key_hash
        } else {
            guard type == .create, entry.seq == 1, entry.prev == genesis else { throw .chain }
            signerHash = entry.args[1]
        }
        guard let key = keys[signerHash], keyHash(key) == signerHash, let signature = entry.sig,
              VSP.verify(key, entry.message, signature) else { throw .signature }

        var state: State
        if let before {
            guard type != .create else { throw .invalid }
            state = before
            try rules(&state, type, entry.args, signer: entry.signer)
        } else {
            state = State(org: entry.org, seq: 1, head: "", members: [
                entry.signer: .init(role: .owner, key_version: Int(entry.args[0])!, key_hash: signerHash),
            ], teams: [:], removed_teams: [], recovery: nil)
        }
        state.seq = entry.seq
        state.head = entry.hash
        return state
    }

    private static func rules(_ state: inout State, _ type: EntryType, _ args: [String], signer: String) throws(LogError) {
        guard let signerRole = state.members[signer]?.role else { throw .forbidden }
        let isAdmin = signerRole == .owner || signerRole == .admin
        func mayManage(_ role: Role) -> Bool { signerRole == .owner || (signerRole == .admin && role.managedByAdmins) }
        func need(_ condition: Bool, _ error: LogError) throws(LogError) { if !condition { throw error } }
        /// An owner is leaving or stepping down: never the last one, and the recovery key they held must change.
        func loseOwner(_ state: inout State) throws(LogError) {
            try need(state.members.values.count { $0.role == .owner } > 1, .forbidden)
            state.recovery?.stale = true
        }

        switch type {
        case .create:
            throw .invalid

        case .member:
            let user = args[0], hash = args[3]
            guard let role = Role(rawValue: args[1]), let version = Int(args[2]) else { throw .invalid }
            let current = state.members[user]
            let sameKeys = current?.key_hash == hash
            let ownNewKeys = signer == user && role == current?.role && !sameKeys
            if !ownNewKeys { try need(mayManage(role) && (current.map { mayManage($0.role) } ?? true), .forbidden) }
            if let current {
                if sameKeys {
                    try need(version == current.key_version && role != current.role, .invalid)
                } else {
                    try need(version > current.key_version, .invalid)
                }
                if current.role == .owner, role != .owner { try loseOwner(&state) }
            }
            state.members[user] = .init(role: role, key_version: version, key_hash: hash)

        case .remove:
            let user = args[0]
            guard let current = state.members[user] else { throw .invalid }
            try need(signer == user || mayManage(current.role), .forbidden)
            if current.role == .owner { try loseOwner(&state) }
            state.members[user] = nil
            for id in state.teams.keys { state.teams[id]?.drop(user) }

        case .team:
            let id = args[0], hash = args[2], current = state.teams[id]
            try need(isAdmin || current?.members[signer] == .manager, .forbidden)
            try need(!state.removed_teams.contains(id), .invalid)
            guard let epoch = Int(args[1]), epoch == (current?.epoch ?? 0) + 1, current?.key_hash != hash else { throw .invalid }
            state.teams[id] = .init(epoch: epoch, key_hash: hash, stale: false, members: current?.members ?? [:])

        case .teamMember:
            let id = args[0], user = args[1], role = TeamRole(rawValue: args[2])
            guard let team = state.teams[id], state.members[user] != nil else { throw .invalid }
            let current = team.members[user]
            let manages = team.members[signer] == .manager && current != .manager && role != .manager
            try need(isAdmin || manages || (signer == user && role == nil), .forbidden)
            try need(role != current, .invalid)
            if let role { state.teams[id]?.members[user] = role } else { state.teams[id]?.drop(user) }

        case .teamRemove:
            try need(isAdmin, .forbidden)
            try need(state.teams.removeValue(forKey: args[0]) != nil, .invalid)
            state.removed_teams = (state.removed_teams + [args[0]]).sorted()

        case .recovery:
            try need(signerRole == .owner, .forbidden)
            guard let epoch = Int(args[0]), epoch == (state.recovery?.epoch ?? 0) + 1, state.recovery?.key_hash != args[1]
            else { throw .invalid }
            state.recovery = .init(epoch: epoch, key_hash: args[1], stale: false)
        }
    }

    /// Replays the whole log. `pin` is an entry this device already trusts: the last one it saw, or entry 1 from the
    /// invite. A log that is shorter, or differs there, is a rollback or a fork.
    public static func verify(_ entries: [Entry], keys: [VSP.PublicKeys], pin: (seq: Int, hash: String)? = nil) throws(LogError) -> State {
        let byHash = Dictionary(keys.map { (keyHash($0), $0) }, uniquingKeysWith: { first, _ in first })
        var state: State?
        var pinned = pin == nil
        for entry in entries {
            let next = try apply(entry, to: state, keys: byHash)
            if let pin, next.seq == pin.seq {
                guard next.head == pin.hash else { throw .rollback }
                pinned = true
            }
            state = next
        }
        guard let state else { throw .chain }
        guard pinned else { throw .rollback }
        return state
    }
}
