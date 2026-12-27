import Foundation
import VaultSpecPassCore

/// Sharing and organisations (FE/spec/protocol.md §8, draft).
///
/// The rules are pass-core's (github.com/VaultSpec/pass-core), shared with the other apps; this is their Swift shape.
/// OrgVectorTests checks every value in spec/org-vectors.json through it.
public nonisolated enum VSPOrg {
    /// An id, version or role that can't go into a signed message or a binding.
    public enum Failure: Error { case badField }

    /// The core's error as ours: a field it refused is `badField`, the rest as in `VSP`.
    private static func core<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch ProtocolError.Invalid { throw Failure.badField } catch {
            return try VSP.core { throw error }
        }
    }

    private static func count(_ value: Int) throws -> UInt64 {
        guard let n = UInt64(exactly: value) else { throw Failure.badField }
        return n
    }

    private static func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(text.utf8))
    }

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

        func forCore() throws -> VspBinding {
            guard what.recipients.contains(kind) else { throw Failure.badField }
            return VspBinding(what: what.rawValue, keyId: keyID, epoch: try count(epoch), kind: kind.rawValue,
                              recipientId: recipientID, recipientEpoch: try count(recipientEpoch))
        }
    }

    /// `recipientXwing` is a person's, a team's or the recovery key's public key. Team and recovery private keys
    /// are 32-byte X-Wing seeds, wrapped like vault keys.
    public static func wrap(_ key: Data, forXwing recipientXwing: Data, _ binding: Binding) throws -> VSP.WrappedKey {
        let binding = try binding.forCore()
        guard key.count == 32 else { throw VSP.Failure.badKey }
        do {
            return VSP.WrappedKey(try core { try orgWrap(key: key, recipientXwing: recipientXwing, binding: binding) })
        } catch Failure.badField { throw VSP.Failure.badKey }
    }

    public static func unwrap(_ wrapped: VSP.WrappedKey, withXwingSeed seed: Data, _ binding: Binding) throws -> Data {
        let binding = try binding.forCore()
        let sealed = try wrapped.forCore()
        do {
            return try core { try orgUnwrap(wrapped: sealed, xwingSeed: seed, binding: binding) }
        } catch Failure.badField { throw VSP.Failure.decryption } catch VSP.Failure.badKey { throw VSP.Failure.decryption }
    }

    /// The public key of a team's or the recovery key's seed.
    static func xwingPublicKey(_ seed: Data) throws -> Data {
        try VSP.core { try vspXwingPublicKey(seed: seed) }
    }

    /// The printed kit holds `kitKey` (as text, like a personal recovery key), never the recovery key itself.
    public static func sealRecoveryKit(_ kitKey: Data, recoverySeed: Data, org: String, epoch: Int, nonce: Data? = nil) throws -> VSP.Envelope {
        let epoch = try count(epoch)
        return VSP.Envelope(try core {
            try orgSealRecoveryKit(kitKey: kitKey, recoverySeed: recoverySeed, orgId: org, epoch: epoch, nonce: nonce)
        })
    }

    public static func openRecoveryKit(_ kitKey: Data, _ envelope: VSP.Envelope, org: String, epoch: Int) throws -> Data {
        let epoch = try count(epoch), sealed = try envelope.forCore()
        do {
            return try core { try orgOpenRecoveryKit(kitKey: kitKey, envelope: sealed, orgId: org, epoch: epoch) }
        } catch VSP.Failure.badKey { throw VSP.Failure.decryption }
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

    /// The item key is new on every save. Keys and nonces are parameters for test vectors only.
    public static func sealItem(_ plaintext: Data, vaultKey: Data, epoch: Int, vault: String, item: String,
                                itemKey: Data? = nil, keyNonce: Data? = nil, nonce: Data? = nil) throws -> SealedItem {
        let epoch = try count(epoch)
        let sealed = try core {
            try orgSealItem(plaintext: plaintext, vaultKey: vaultKey, epoch: epoch, vault: vault, item: item,
                            itemKey: itemKey, keyNonce: keyNonce, nonce: nonce)
        }
        return try decode(SealedItem.self, sealed)
    }

    /// Opens both formats. Version 1 items exist only at epoch 1.
    public static func openItem(_ data: SealedItem, vaultKey: Data, epoch: Int, vault: String, item: String) throws -> Data {
        let epoch = try count(epoch), sealed = try json(data)
        do {
            return try core { try orgOpenItem(itemJson: sealed, vaultKey: vaultKey, epoch: epoch, vault: vault, item: item) }
        } catch VSP.Failure.badKey { throw VSP.Failure.decryption } catch VSP.Failure.unsupported { throw VSP.Failure.decryption }
    }

    /// The item under the vault's next key. Version 2 re-wraps the item key; version 1 is sealed again as 2.
    public static func rewrapItem(_ data: SealedItem, from oldKey: Data, epoch: Int, to newKey: Data, vault: String,
                                  item: String, keyNonce: Data? = nil) throws -> SealedItem {
        let epoch = try count(epoch), sealed = try json(data)
        let rewrapped: String
        do {
            rewrapped = try core {
                try orgRewrapItem(itemJson: sealed, oldKey: oldKey, epoch: epoch, newKey: newKey, vault: vault, item: item,
                                  keyNonce: keyNonce)
            }
        } catch VSP.Failure.badKey { throw VSP.Failure.decryption } catch VSP.Failure.unsupported { throw VSP.Failure.decryption }
        return try decode(SealedItem.self, rewrapped)
    }

    // MARK: Grants (§8.3)

    public enum GrantRole: String, Codable, Sendable { case viewer, editor, admin, recovery }

    /// Reveals nothing about a random 32-byte key, but lets a recipient check they got the signed one.
    public static func keyCommitment(_ key: Data) -> String { orgKeyCommitment(key: key) }

    /// `org` is nil for a vault that belongs to a person. `binding` is the wrapped vault key this grant goes with.
    public static func grantMessage(org: String?, _ binding: Binding, role: GrantRole, vaultKey: Data, signer: String) throws -> Data {
        guard binding.what == .vault, (binding.kind == .recovery) == (role == .recovery) else { throw Failure.badField }
        let binding = try binding.forCore()
        do {
            return try core {
                try orgGrantMessage(orgId: org, binding: binding, role: role.rawValue, vaultKey: vaultKey, signer: signer)
            }
        } catch VSP.Failure.badKey { throw Failure.badField }
    }

    // MARK: Organisation log (§8.4)

    public enum Role: String, Codable, Sendable { case owner, admin, billing, auditor, member }

    public enum TeamRole: String, Codable, Sendable { case member, manager }

    public enum EntryType: String, Sendable {
        case create, member, remove, team, recovery
        case teamMember = "team-member", teamRemove = "team-remove"
    }

    /// Apps must stop at one of these, never skip the entry.
    public enum LogError: String, Error, Sendable { case unsupported, invalid, chain, signature, forbidden, rollback }

    /// The core's verdict on a log as a `LogError`: anything it says that isn't one is `invalid`.
    private static func logged<T>(_ body: () throws -> T) throws(LogError) -> T {
        do { return try body() } catch let ProtocolError.Log(code, _) { throw LogError(rawValue: code) ?? .invalid } catch {
            throw .invalid
        }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public var v: Int
        public var org: String
        public var seq: Int
        public var prev: String
        public var signer: String
        public var type: String
        public var args: [String]
        public var sig: VSP.Signature?

        /// Leaves the signature out: ML-DSA signatures of one message differ each time.
        public var hash: String { (try? json(signedOrNot)).flatMap { try? orgEntryHash(entryJson: $0) } ?? "" }

        /// The core reads every entry with a signature; an unsigned one gets an empty one, which fails at the
        /// signature step as it should.
        fileprivate var signedOrNot: Entry {
            var entry = self
            entry.sig = entry.sig ?? VSP.Signature(v: VSP.version, ed25519: "", mldsa65: "")
            return entry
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

    public static func keyHash(_ keys: VSP.PublicKeys) -> String { (try? orgKeyHash(keys: keys.forCore)) ?? "" }
    /// The same for a team's or the recovery key, which have only an X-Wing key.
    public static func xwingKeyHash(_ xwing: Data) -> String { orgXwingKeyHash(xwing: xwing) }

    /// The next signed entry after `state` (nil to create the organisation).
    public static func newEntry(_ keys: VSP.PrivateKeys, org: String, after state: State?, signer: String, _ type: EntryType,
                                _ args: [String]) throws -> Entry {
        let before = try state.map(json)
        let entry = try logged { try orgNewEntry(keys: keys.forCore, orgId: org, stateJson: before, signer: signer, kind: type.rawValue, args: args) }
        return try decode(Entry.self, entry)
    }

    public static let genesis = String(repeating: "0", count: 64)

    /// Checks one entry against the state before it and returns the state after it. `keys` maps `keyHash` to the
    /// public keys the server supplied; they're trusted only because their hash is in the log. The order of checks
    /// is part of the protocol: format, chain, signer, signature, then the rules for the entry's type.
    public static func apply(_ entry: Entry, to before: State?, keys: [String: VSP.PublicKeys]) throws(LogError) -> State {
        try logged {
            let after = try orgApplyEntry(beforeJson: try before.map(json), entryJson: try json(entry.signedOrNot), keys: keys.values.map(\.forCore))
            return try decode(State.self, after)
        }
    }

    /// Replays the whole log. `pin` is an entry this device already trusts: the last one it saw, or entry 1 from the
    /// invite. A log that is shorter, or differs there, is a rollback or a fork.
    public static func verify(_ entries: [Entry], keys: [VSP.PublicKeys], pin: (seq: Int, hash: String)? = nil) throws(LogError) -> State {
        try logged {
            let pinSeq = try pin.map { try count($0.seq) }
            let after = try orgVerifyLog(entriesJson: try json(entries.map(\.signedOrNot)), keys: keys.map(\.forCore), pinSeq: pinSeq, pinHash: pin?.hash)
            return try decode(State.self, after)
        }
    }
}
