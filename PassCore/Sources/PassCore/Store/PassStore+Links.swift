import Foundation
import VaultSpecPassCore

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

    private func read(_ l: ItemLinkInfo) -> ItemLink {
        ItemLink(id: l.id, itemID: l.itemId, title: l.title, type: l.itemType.map { ItemType.of($0) }, url: l.url, emails: l.emails,
                 once: l.once, views: Int(l.views), expires: Orgs.date(l.expiresAt) ?? .distantPast,
                 status: l.active ? .active : l.once && l.views > 0 ? .opened : .expired)
    }

    /// Servers without links answer 404: nothing is shared then.
    public func loadShared() async throws {
        guard phase == .unlocked, !isDemo else { return }
        let app = app
        let (found, vaults) = try await core { (try app.itemLinks(itemId: nil), try app.sharedVaults()) }
        guard phase == .unlocked else { return }
        links = found.map(read)
        sharedVaults = vaults.map { .init(id: $0.vaultId, people: Int($0.people), invites: Int($0.invites)) }
    }

    /// Whole days from now to `end`, as pass-core counts a link's life (at most 90).
    private func days(until end: Date) -> UInt32 {
        UInt32(min(90, max(1, (end.timeIntervalSinceNow / 86_400).rounded(.up))))
    }

    /// Editors can share an item with a link, unless its organisation keeps items in.
    public func canShare(_ item: Item) -> Bool {
        guard let vault = vaults.first(where: { $0.id == item.vaultID }), vault.canEdit else { return false }
        guard let org = org(of: vault) else { return true }
        return org.remote.policies?.move_out != "admins" || ["owner", "admin"].contains(org.remote.role)
    }

    public func share(_ item: Item, once: Bool, until end: Date, with emails: [String], codes: Bool) async throws -> ItemLink {
        let app = app, days = days(until: end), list = emails.joined(separator: ",")
        let link = read(try await core { try app.createItemLink(itemId: item.id, includeCodes: codes, once: once, days: days, emails: list) })
        links.insert(link, at: 0)
        return link
    }

    public func change(_ link: ItemLink, once: Bool, until end: Date) async throws {
        let app = app, days = days(until: end)
        try await core { try app.updateItemLink(linkId: link.id, once: once, days: days) }
        try await loadShared()
    }

    /// Ends a link, or clears one that has ended.
    public func revoke(_ link: ItemLink) async throws {
        if !isDemo {
            let app = app
            do { try await core { try app.revokeItemLink(linkId: link.id) } } catch let failure as APIClient.Failure where failure.code == "not_found" {}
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
