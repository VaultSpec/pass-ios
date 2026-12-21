import Foundation

/// One of your links to an item. Without a title and url, it was made with an account key this one replaced.
public nonisolated struct ItemLink: Identifiable, Equatable, Sendable {
    public enum Status: String, Sendable { case active, opened, expired }
    public let id: String
    public let itemID: String
    public var title: String?
    public var type: ItemType?
    public var url: String?
    public let emails: [String]
    public var once: Bool
    public var views: Int
    public var expires: Date
    public var status: Status

    public init(id: String, itemID: String, title: String?, type: ItemType?, url: String?, emails: [String], once: Bool, views: Int, expires: Date, status: Status) {
        self.id = id; self.itemID = itemID; self.title = title; self.type = type; self.url = url
        self.emails = emails; self.once = once; self.views = views; self.expires = expires; self.status = status
    }

    public var isActive: Bool { status == .active }

    /// "Ends in 6 days · Not opened yet"
    public var summary: String {
        if status == .opened { return "Opened once, now ended" }
        if !isActive { return "Ended" }
        let end = "\(once ? "View once, ends" : "Ends") \(LinkPeriod.left(until: expires))"
        if once { return end }
        return end + (views == 0 ? " · Not opened yet" : views == 1 ? " · Opened once" : " · Opened \(views) times")
    }
}

extension PassStore {
    /// Anything to list under Shared.
    public var hasShared: Bool { !links.isEmpty || !sharedVaults.isEmpty }

    private func read(_ l: APIClient.RemoteLink, _ accountKey: Data) -> ItemLink {
        let owner = try? VSP.decryptJSON(ItemLinkCrypto.Owner.self, ItemLinkCrypto.ownerKey(accountKey), l.owner, aad: ItemLinkCrypto.ownerAAD(l.id))
        return ItemLink(id: l.id, itemID: l.item_id, title: owner?.title, type: owner.map { ItemType.of($0.type) },
                        url: owner.map { ItemLinkCrypto.url(l.id, $0.secret) }, emails: l.emails, once: l.once, views: l.views,
                        expires: Orgs.date(l.expires_at) ?? .distantPast, status: .init(rawValue: l.status) ?? .expired)
    }

    /// Servers without links answer 404: nothing is shared then.
    public func loadShared() async throws {
        guard phase == .unlocked, !isDemo else { return }
        let found = try await api.shared()
        guard phase == .unlocked, let accountKey else { return }
        links = found.links.map { read($0, accountKey) }
        sharedVaults = found.vaults
    }

    /// Editors can share an item with a link, unless its organisation keeps items in.
    public func canShare(_ item: Item) -> Bool {
        guard let vault = vaults.first(where: { $0.id == item.vaultID }), vault.canEdit else { return false }
        guard let org = org(of: vault) else { return true }
        return org.remote.policies?.move_out != "admins" || ["owner", "admin"].contains(org.remote.role)
    }

    public func share(_ item: Item, once: Bool, until end: Date, with emails: [String], codes: Bool) async throws -> ItemLink {
        guard let accountKey else { throw Failure.message("Unlock first.") }
        let id = UUID().uuidString.lowercased(), secret = Data.random(32), copy = item.payload.sharedCopy(codes: codes)
        let owner = ItemLinkCrypto.Owner(secret: secret.base64URL, title: copy.title, type: copy.typeWire)
        let made = try await api.createLink(.init(
            id: id, vault_id: item.vaultID, item_id: item.id, access_hash: ItemLinkCrypto.accessHash(secret).base64URL,
            data: try VSP.encryptJSON(ItemLinkCrypto.key(secret), copy, aad: ItemLinkCrypto.aad(id)),
            owner: try VSP.encryptJSON(ItemLinkCrypto.ownerKey(accountKey), owner, aad: ItemLinkCrypto.ownerAAD(id)),
            once: once, expires_at: end.ISO8601Format(), emails: emails))
        let link = read(made, accountKey)
        links.insert(link, at: 0)
        return link
    }

    public func change(_ link: ItemLink, once: Bool, until end: Date) async throws {
        let now = try await api.updateLink(link.id, once: once, expiresAt: end.ISO8601Format())
        guard let accountKey, let i = links.firstIndex(where: { $0.id == link.id }) else { return }
        links[i] = read(now, accountKey)
    }

    /// Ends a link, or clears one that has ended.
    public func revoke(_ link: ItemLink) async throws {
        if !isDemo {
            do { try await api.revokeLink(link.id) } catch let failure as APIClient.Failure where failure.code == "not_found" {}
        }
        links.removeAll { $0.id == link.id }
    }
}

extension PassStore {
    /// Item ID → how often its password was seen in breaches; nil until checked. A password changed since then isn't the one found.
    public var breached: [String: Int]? {
        breachCheck.map { check in check.found.filter { id, _ in items.first { $0.id == id }?.version == check.versions[id] } }
    }

    /// Asks Have I Been Pwned, for this session only.
    public func checkBreaches(progress: @Sendable (Double) async -> Void) async throws {
        let checking = items
        let found = try await BreachCheck.run(checking, progress: progress)
        guard phase == .unlocked else { return }
        breachCheck = (found, Dictionary(checking.map { ($0.id, $0.version) }, uniquingKeysWith: { a, _ in a }))
    }
}
