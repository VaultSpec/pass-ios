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
            let hosts = Array(Set(p.urls.compactMap(ItemPayload.host)))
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

    private static func describe(_ identity: any ASCredentialIdentity) -> String {
        "\(type(of: identity))|\(identity.serviceIdentifier.identifier)|\(identity.user)|\(identity.recordIdentifier ?? "")"
    }
}
