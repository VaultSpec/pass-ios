import Foundation

/// What your organisations ask this app to do (business plan B4; api.md "Policies"). With several organisations, the
/// strictest of each applies. The server enforces the others, by holding the vaults back (`RemoteOrg.withheld`).
public nonisolated struct OrgRules: Equatable, Sendable {
    /// Minutes without use before locking, at most; nil leaves it to the person.
    public var autoLock: Int?
    /// Seconds a copied password stays on the clipboard, at most.
    public var clearClipboard: Int?
    public var secondPasswordLength = PassStore.minimumPasswordLength
    /// Organisations whose vaults can't be exported.
    public var noExport: Set<String> = []

    public init() {}

    public init(_ orgs: [APIClient.RemoteOrg]) {
        for org in orgs where org.status == "active" {
            guard let p = org.policies else { continue }
            if let minutes = p.auto_lock { autoLock = min(autoLock ?? minutes, minutes) }
            if let seconds = p.clear_clipboard { clearClipboard = min(clearClipboard ?? seconds, seconds) }
            if p.second_password == true, let length = p.second_password_length { secondPasswordLength = max(secondPasswordLength, length) }
            if p.export == false { noExport.insert(org.id) }
        }
    }

    /// The person's own choice, no longer than `limit`. `never` is their value for "never", if they can choose that.
    public static func within(_ chosen: Int, _ limit: Int?, never: Int? = nil) -> Int {
        guard let limit else { return chosen }
        return chosen == never ? limit : min(chosen, limit)
    }

    /// "turn on two-step sign-in and set a second password"
    public static func fix(_ withheld: [String]) -> String {
        withheld.map { ["two_step": "turn on two-step sign-in", "second_password": "set a second password"][$0] ?? "update VaultSpec Pass" }
            .joined(separator: " and ")
    }
}
