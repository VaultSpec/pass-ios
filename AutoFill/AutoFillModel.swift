import AuthenticationServices
import Observation
import SwiftUI
import PassCore

/// What iOS asked the extension for, and how to answer it.
@Observable
final class AutoFillModel {
    enum Request {
        /// The full list: logins for these sites, and passkeys when a site asked for one.
        case list(services: [ASCredentialServiceIdentifier], passkey: ASPasskeyCredentialRequestParameters?)
        /// One suggestion the user already tapped (QuickType bar or passkey sheet).
        case credential(any ASCredentialRequest)
        case register(ASPasskeyCredentialRequest)
        case oneTimeCodes(services: [ASCredentialServiceIdentifier])
        /// AutoFill ▸ VaultSpec Pass in a text field: a card, address or ID detail to type in.
        case text
        /// The user just turned VaultSpec Pass on in Settings.
        case configuration
    }

    let store = PassStore(migrate: false)
    var request: Request?
    private let context: ASCredentialProviderExtensionContext

    init(context: ASCredentialProviderExtensionContext) {
        self.context = context
    }

    /// The sites the request is for, as hosts.
    var hosts: [String] {
        switch request {
        case .list(let services, let passkey):
            var hosts = services.map { PassStore.serviceHost($0.identifier) }
            if let rp = passkey?.relyingPartyIdentifier { hosts.insert(rp, at: 0) }
            return Array(NSOrderedSet(array: hosts.filter { !$0.isEmpty })) as? [String] ?? hosts
        case .oneTimeCodes(let services): return services.map { PassStore.serviceHost($0.identifier) }
        case .register(let r): return [r.credentialIdentity.serviceIdentifier.identifier]
        default: return []
        }
    }

    // MARK: Answers

    func cancel() { context.cancelRequest(withError: ASExtensionError(.userCanceled)) }

    func fail(_ code: ASExtensionError.Code = .failed) { context.cancelRequest(withError: ASExtensionError(code)) }

    func fill(_ item: Item) {
        store.report(.used, item)
        context.completeRequest(withSelectedCredential: ASPasswordCredential(user: item.payload.username, password: item.payload.password))
    }

    /// Types one value into the field (iOS only: macOS has no text-to-insert AutoFill).
    func insert(_ text: String, from item: Item? = nil) {
        #if os(iOS)
        if let item { store.report(.used, item) }
        context.completeRequest(withTextToInsert: text)
        #endif
    }

    func fillCode(_ item: Item) {
        guard let code = item.payload.oneTimeCodes.first?.code.code() else { return fail(.credentialIdentityNotFound) }
        store.report(.used, item)
        context.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: code))
    }

    func sign(with key: Passkey, clientDataHash: Data) {
        do {
            let a = try PassStore.assert(key, clientDataHash: clientDataHash)
            if let item = store.items.first(where: { $0.payload.passkeys.contains { $0.id == key.id } }) { store.report(.used, item) }
            context.completeAssertionRequest(using: ASPasskeyAssertionCredential(
                userHandle: a.userHandle, relyingParty: a.rpID, signature: a.signature, clientDataHash: clientDataHash,
                authenticatorData: a.authenticatorData, credentialID: a.credentialID))
        } catch {
            fail()
        }
    }

    func registered(_ result: PassStore.NewPasskey, rpID: String, clientDataHash: Data) {
        context.completeRegistrationRequest(using: ASPasskeyRegistrationCredential(
            relyingParty: rpID, clientDataHash: clientDataHash, credentialID: result.credentialID,
            attestationObject: result.attestationObject))
    }

    func finishConfiguration() { context.completeExtensionConfigurationRequest() }

    /// After unlocking, a suggestion the user tapped is filled straight away.
    func fillTappedSuggestion(_ request: any ASCredentialRequest) {
        switch request {
        case let passkey as ASPasskeyCredentialRequest:
            let identity = passkey.credentialIdentity as? ASPasskeyCredentialIdentity
            let match = identity.flatMap { id in
                store.passkeys(for: id.relyingPartyIdentifier, allowed: [id.credentialID]).first
            }
            guard let match else { return fail(.credentialIdentityNotFound) }
            sign(with: match.key, clientDataHash: passkey.clientDataHash)
        case let code as ASOneTimeCodeCredentialRequest:
            guard let item = store.items.first(where: { $0.id == code.credentialIdentity.recordIdentifier }) else {
                return fail(.credentialIdentityNotFound)
            }
            fillCode(item)
        default:
            guard let id = request.credentialIdentity.recordIdentifier,
                  let item = store.items.first(where: { $0.id == id }) else { return fail(.credentialIdentityNotFound) }
            fill(item)
        }
    }
}
