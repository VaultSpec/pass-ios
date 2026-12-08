import CryptoKit
import Foundation

/// Passkeys and website matching, used by the AutoFill extension (protocol §6, Passkeys).
public extension PassStore {
    /// Whether `host` is `domain` or one of its subdomains.
    nonisolated static func host(_ host: String, isWithin domain: String) -> Bool {
        let h = host.lowercased(), d = domain.lowercased()
        return !d.isEmpty && (h == d || h.hasSuffix("." + d))
    }

    /// The site part of a service identifier: a host for a domain, the URL's host for a URL.
    nonisolated static func serviceHost(_ identifier: String) -> String {
        ItemPayload.host(identifier) ?? identifier.lowercased()
    }

    /// Logins and one-time codes for `host`: any address on the same site, so an item for accounts.example.com is
    /// offered on example.com and login.example.com too.
    func items(matching host: String) -> [Item] {
        let host = ItemPayload.host(host) ?? host.lowercased()
        guard !host.isEmpty else { return [] }
        let site = CredentialIdentities.registrableDomain(host)
        return items.filter { item in
            item.payload.urls.compactMap(ItemPayload.host).contains { saved in
                Self.host(host, isWithin: saved) || Self.host(saved, isWithin: host) || CredentialIdentities.registrableDomain(saved) == site
            }
        }
    }

    /// Every passkey for `rpID`; with `allowed`, only those credential ids.
    func passkeys(for rpID: String, allowed: [Data] = []) -> [(item: Item, key: Passkey)] {
        let allowedIDs = Set(allowed.map(\.base64URL))
        return items.flatMap { item in
            item.payload.passkeys.filter { $0.rpID == rpID && (allowedIDs.isEmpty || allowedIDs.contains($0.credentialID)) }
                .map { (item, $0) }
        }
    }

    struct NewPasskey: Sendable {
        public let credentialID: Data
        public let attestationObject: Data
        public let item: Item
    }

    /// Makes a passkey and saves it to a login in `vaultID`: the login for this site and user name, else one for this
    /// site without a user name, else a new login. A passkey with the same site and user handle is replaced.
    func createPasskey(rpID: String, userName: String, userHandle: Data, vaultID: String) async throws -> NewPasskey {
        let privateKey = P256.Signing.PrivateKey()
        let credentialID = WebAuthn.newCredentialID()
        let passkey = Passkey(credentialID: credentialID, rpID: rpID, rpName: "", userHandle: userHandle,
                              userName: userName, userDisplayName: "", privateKey: privateKey.derRepresentation)
        let inVault = items.filter { $0.vaultID == vaultID && $0.payload.type == .login }
        let forSite = inVault.filter { item in
            item.payload.urls.compactMap(ItemPayload.host).contains { Self.host($0, isWithin: rpID) }
        }
        let existing = forSite.first { !userName.isEmpty && $0.payload.username.caseInsensitiveCompare(userName) == .orderedSame }
            ?? forSite.first { $0.payload.username.isEmpty && $0.payload.passkeys.isEmpty }
        var payload = existing?.payload ?? {
            var p = ItemPayload(type: .login)
            p.title = rpID
            p.urls = ["https://\(rpID)"]
            p.username = userName
            return p
        }()
        if payload.username.isEmpty, !userName.isEmpty { payload.username = userName }
        payload.passkeys = payload.passkeys.filter { !($0.rpID == rpID && $0.userHandle == userHandle.base64URL) } + [passkey]
        // The same user handle on another login is the same account: drop the old passkey there too
        for other in items where other.id != existing?.id
            && other.payload.passkeys.contains(where: { $0.rpID == rpID && $0.userHandle == userHandle.base64URL }) {
            var cleaned = other.payload
            cleaned.passkeys.removeAll { $0.rpID == rpID && $0.userHandle == userHandle.base64URL }
            _ = try? await save(cleaned, existing: other, vaultID: other.vaultID)
        }
        let saved = try await save(payload, existing: existing, vaultID: vaultID)
        let authData = WebAuthn.registrationAuthData(rpID: rpID, credentialID: credentialID, publicKey: privateKey.publicKey)
        return NewPasskey(credentialID: credentialID, attestationObject: WebAuthn.attestationObject(authData: authData), item: saved)
    }

    struct Assertion: Sendable {
        public let userHandle: Data
        public let rpID: String
        public let signature: Data
        public let authenticatorData: Data
        public let credentialID: Data
    }

    /// Signs `clientDataHash` with a stored passkey.
    nonisolated static func assert(_ key: Passkey, clientDataHash: Data) throws -> Assertion {
        guard let pkcs8 = Data(base64URL: key.key), let credentialID = Data(base64URL: key.credentialID),
              let userHandle = Data(base64URL: key.userHandle) else { throw WebAuthn.Failure.badKey }
        let privateKey = try WebAuthn.privateKey(pkcs8)
        let authData = WebAuthn.assertionAuthData(rpID: key.rpID)
        let signature = try WebAuthn.sign(privateKey, authData: authData, clientDataHash: clientDataHash)
        return Assertion(userHandle: userHandle, rpID: key.rpID, signature: signature, authenticatorData: authData,
                         credentialID: credentialID)
    }
}
