import SwiftUI
import PassCore

// MARK: - Vault icons

/// Icons a vault can have, stored by name in its encrypted metadata ("icon"). Same names as Android.
enum VaultIcon {
    static let all: [(name: String, symbol: String)] = [
        ("vault", "lock.fill"), ("personal", "person.fill"), ("home", "house.fill"), ("family", "person.3.fill"),
        ("work", "briefcase.fill"), ("finance", "building.columns.fill"), ("travel", "airplane"), ("shopping", "bag.fill"),
        ("code", "chevron.left.forwardslash.chevron.right"), ("shield", "shield.fill"), ("star", "star.fill"),
        ("folder", "folder.fill"),
    ]

    static func symbol(_ name: String) -> String { all.first { $0.name == name }?.symbol ?? "folder.fill" }
}

extension ItemType {
    var plural: String {
        switch self {
        case .identity: "Identities"
        case .wifi: "Wi-Fi Networks"
        default: label + "s"
        }
    }
}
