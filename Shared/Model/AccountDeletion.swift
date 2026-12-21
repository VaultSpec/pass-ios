import Foundation

/// Deleting the whole VaultSpec account (and its Authenticator backups and Pass data) happens on the web: the
/// owner enters their email and confirms from an emailed link. "Delete Pass Data" in Settings removes only Pass data.
enum AccountDeletion {
    static let url = URL(string: "https://api.vaultspec.in/v1/account/delete")!
}

/// Pass's own policy. VaultSpec Authenticator has a separate one.
enum PrivacyPolicy {
    static let url = URL(string: "https://vaultspec.me/privacy/")!
}
