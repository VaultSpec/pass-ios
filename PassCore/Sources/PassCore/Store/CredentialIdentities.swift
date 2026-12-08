import AuthenticationServices
import Foundation

/// Tells iOS which sign-ins VaultSpec Pass can fill, so they're suggested above the keyboard and in passkey sheets.
///
/// Only names are shared with the system (website, username, passkey ids), never passwords, keys or codes; those
/// come from the vault when the AutoFill extension is unlocked.
public nonisolated enum CredentialIdentities {
    private static let queue = DispatchQueue(label: "vaultspec.credential-identities")
    nonisolated(unsafe) private static var lastHash: Int?

    /// Replaces what the system knows with what `items` hold. Cheap to call after every sync.
    public static func update(_ items: [Item]) {
        let identities = identities(for: items)
        queue.async {
            var hasher = Hasher()
            for identity in identities { hasher.combine(describe(identity)) }
            let hash = hasher.finalize()
            guard hash != lastHash else { return }
            let store = ASCredentialIdentityStore.shared
            store.getState { state in
                guard state.isEnabled else { return }
                store.replaceCredentialIdentities(identities) { ok, _ in
                    if ok { queue.async { lastHash = hash } }
                }
            }
        }
    }

    /// Signing out: the system forgets every VaultSpec sign-in.
    public static func clear() {
        queue.async { lastHash = nil }
        ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, _ in }
    }

    public static func identities(for items: [Item]) -> [any ASCredentialIdentity] {
        var out: [any ASCredentialIdentity] = []
        for item in items {
            let p = item.payload
            let hosts = suggestionDomains(p.urls)
            if p.type == .login, !p.password.isEmpty {
                for host in hosts {
                    out.append(ASPasswordCredentialIdentity(
                        serviceIdentifier: ASCredentialServiceIdentifier(identifier: host, type: .domain),
                        user: p.username, recordIdentifier: item.id))
                }
            }
            for key in p.passkeys {
                guard let credentialID = Data(base64URL: key.credentialID), let userHandle = Data(base64URL: key.userHandle)
                else { continue }
                out.append(ASPasskeyCredentialIdentity(
                    relyingPartyIdentifier: key.rpID, userName: key.userName, credentialID: credentialID,
                    userHandle: userHandle, recordIdentifier: "\(item.id)#\(key.id)"))
            }
            if !p.oneTimeCodes.isEmpty {
                let label = p.username.isEmpty ? p.displayTitle : "\(p.displayTitle) (\(p.username))"
                for host in hosts {
                    out.append(ASOneTimeCodeCredentialIdentity(
                        serviceIdentifier: ASCredentialServiceIdentifier(identifier: host, type: .domain),
                        label: label, recordIdentifier: item.id))
                }
            }
        }
        return out
    }

    /// The domains a login is suggested on above the keyboard. iOS matches an identity's domain against the website
    /// or the app's associated domains, so a login saved for accounts.example.com or www.example.com is also listed
    /// under example.com and www.example.com. App links (androidapp://) and other non-web addresses are left out.
    public static func suggestionDomains(_ urls: [String]) -> [String] {
        var out: [String] = []
        func add(_ host: String) { if !host.isEmpty, !out.contains(host) { out.append(host) } }
        for url in urls {
            let trimmed = url.trimmingCharacters(in: .whitespaces).lowercased()
            if let scheme = trimmed.range(of: "://").map({ String(trimmed[..<$0.lowerBound]) }), scheme != "http", scheme != "https" { continue }
            guard let host = ItemPayload.host(trimmed), host.contains("."), host.rangeOfCharacter(from: .letters) != nil else { continue }
            add(host)
            let site = registrableDomain(host)
            add(site)
            add("www." + site)
        }
        return out
    }

    /// "accounts.example.co.uk" → "example.co.uk". Covers the usual two-part endings; anything else keeps the last two labels.
    static func registrableDomain(_ host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        let take = twoPartSuffixes.contains(lastTwo) || (labels[labels.count - 2].count <= 3 && genericSecondLevel.contains(labels[labels.count - 2]) && labels.last!.count == 2) ? 3 : 2
        return labels.suffix(take).joined(separator: ".")
    }

    private static let genericSecondLevel: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "gen", "ind", "nic", "res", "firm"]
    private static let twoPartSuffixes: Set<String> = ["github.io", "gitlab.io", "pages.dev", "vercel.app", "netlify.app", "herokuapp.com",
                                                       "blogspot.com", "appspot.com", "azurewebsites.net", "cloudfront.net", "web.app", "firebaseapp.com"]

    private static func describe(_ identity: any ASCredentialIdentity) -> String {
        "\(type(of: identity))|\(identity.serviceIdentifier.identifier)|\(identity.user)|\(identity.recordIdentifier ?? "")"
    }
}
