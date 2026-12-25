import AppKit
import AuthenticationServices
import PassCore
import SwiftUI

/// VaultSpec Pass as the Mac's AutoFill provider. Every request shows UI: the vault is never open in the background.
final class CredentialProviderViewController: ASCredentialProviderViewController {
    private lazy var model = AutoFillModel(context: extensionContext)

    override func loadView() {
        view = NSHostingView(rootView: MacAutoFillRoot().font(.pass(.body)).environment(model).environment(model.store))
        preferredContentSize = NSSize(width: 420, height: 480)
    }

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        model.request = .list(services: serviceIdentifiers, passkey: nil)
    }

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier],
                                        requestParameters: ASPasskeyCredentialRequestParameters) {
        model.request = .list(services: serviceIdentifiers, passkey: requestParameters)
    }

    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        model.request = .oneTimeCodes(services: serviceIdentifiers)
    }

    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        extensionContext.cancelRequest(withError: ASExtensionError(.userInteractionRequired))
    }

    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        model.request = .credential(credentialRequest)
    }

    override func prepareInterface(forPasskeyRegistration registrationRequest: any ASCredentialRequest) {
        guard let request = registrationRequest as? ASPasskeyCredentialRequest else { return model.fail() }
        model.request = .register(request)
    }

    override func prepareInterfaceForExtensionConfiguration() {
        model.request = .configuration
    }
}
